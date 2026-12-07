#!/bin/sh
# Memory fit, on thelounge-fit-watchdog.timer. keel-memory-fit-check (vendored
# from keel) decides whether the ASG's memory floor should move; this script
# only actuates. For up and down it asks the memory-floor Lambda to write the
# new floor into the group's mixed-instances policy (the instance role may
# only invoke it), tells the alarms topic, stops thelounge cleanly, syncs, and
# terminates the instance directly (see thelounge-health-watchdog for why), so
# the ASG relaunches on the cheapest type that meets the floor.
# Down also waits out the rightsize uptime window, so a failed replacement
# cannot make resizes churn. At the ceiling it tells the topic once per
# episode that memory_mib.max needs raising.
#
# THELOUNGE_FIT_DRY_RUN=1 runs the check and logs what each command would be,
# changing nothing but the check's own sample history.
#
# Installed by boot as /usr/local/bin/thelounge-fit-watchdog.
set -eu

readonly IMDS="http://169.254.169.254/latest"
readonly INSTANCE_ENV="${INSTANCE_ENV:-/etc/thelounge/instance.env}"
readonly STATE_DIR="${STATE_DIR:-/srv/thelounge/.fit}"
readonly CGROUP="${CGROUP:-/sys/fs/cgroup/system.slice/thelounge.service}"
readonly MEMINFO_FILE="${MEMINFO_FILE:-/proc/meminfo}"
readonly UPTIME_FILE="${UPTIME_FILE:-/proc/uptime}"
readonly DRY_RUN="${THELOUNGE_FIT_DRY_RUN:-0}"
readonly AT_MAX_MARKER="$STATE_DIR/at-max-notified"
readonly RESIZE_FAILED_MARKER="$STATE_DIR/resize-failed-notified"

AWS_USE_DUALSTACK_ENDPOINT=true
export AWS_USE_DUALSTACK_ENDPOINT

log() {
  echo "[fit-watchdog] $*"
}

# Boot not finished, or a setting missing: skip quietly.
load_env() {
  [ -f "$INSTANCE_ENV" ] || exit 0
  # shellcheck disable=SC1090
  . "$INSTANCE_ENV"
  if [ -z "${REGION:-}" ] || [ -z "${ASG_NAME:-}" ] || [ -z "${MEMORY_FLOOR_FUNCTION:-}" ] ||
    [ -z "${MEMORY_MIB_MIN:-}" ] || [ -z "${MEMORY_MIB_MAX:-}" ] ||
    [ -z "${ALARM_TOPIC_ARN:-}" ]; then
    log "REGION, ASG_NAME, MEMORY_FLOOR_FUNCTION, MEMORY_MIB_MIN, MEMORY_MIB_MAX or ALARM_TOPIC_ARN not in $INSTANCE_ENV; skipping."
    exit 0
  fi
}

# Runs the command, or only logs it under THELOUNGE_FIT_DRY_RUN=1. The log goes
# to stderr so a caller can capture the command's own output.
act() {
  if [ "$DRY_RUN" = "1" ]; then
    log "dry run: would run: $*" >&2
    return 0
  fi
  "$@"
}

# $1 = path under meta-data.
imds() {
  curl -sf -m 2 -H "X-aws-ec2-metadata-token: $TOKEN" "$IMDS/meta-data/$1"
}

# Prints the group's mixed-instances policy as JSON.
asg_policy() {
  aws autoscaling describe-auto-scaling-groups --region "$REGION" \
    --auto-scaling-group-names "$ASG_NAME" \
    --query 'AutoScalingGroups[0].MixedInstancesPolicy' --output json
}

# $1 = policy JSON. Prints the first override's memory floor in MiB.
policy_floor() {
  printf '%s\n' "$1" | jq -er '.LaunchTemplate.Overrides[0].InstanceRequirements.MemoryMiB.Min'
}

# Prints the instance's total memory in MiB.
ram_mib() {
  awk '$1 == "MemTotal:" { print int($2 / 1024) }' "$MEMINFO_FILE"
}

# Succeeds once the instance is older than the rightsize window.
uptime_ok() {
  _uptime_ok_min_s=$((${RIGHTSIZE_MIN_UPTIME_HOURS:-3} * 3600))
  read -r _uptime_ok_s _ <"$UPTIME_FILE"
  _uptime_ok_s="${_uptime_ok_s%.*}"
  [ "$_uptime_ok_s" -ge "$_uptime_ok_min_s" ] && return 0
  log "Uptime (${_uptime_ok_s}s) is inside the ${RIGHTSIZE_MIN_UPTIME_HOURS:-3}h window; not shrinking."
  return 1
}

# $1 = subject, $2 = message.
notify() {
  act aws sns publish --region "$REGION" --topic-arn "$ALARM_TOPIC_ARN" \
    --subject "$1" --message "$2"
}

drain() {
  log "Stopping thelounge before replacement..."
  act systemctl stop thelounge || log "systemctl stop failed; syncing anyway"
  act sync || log "sync failed; terminating anyway"
}

replace_instance() {
  _replace_instance_instance_id="$(imds instance-id)"
  log "Replacing $_replace_instance_instance_id."
  drain
  act aws ec2 terminate-instances \
    --instance-ids "$_replace_instance_instance_id" \
    --region "$REGION" || {
    log "terminate failed; restarting thelounge."
    act systemctl start thelounge
    return 1
  }
  log "Terminated; the ASG relaunches on the cheapest type that meets the new floor."
}

# $1 = floor the function was asked for. Tells the topic once per episode, so
# a refused resize cannot pass unseen while The Lounge is under pressure.
announce_resize_failed() {
  [ -e "$RESIZE_FAILED_MARKER" ] && return 0
  notify "The Lounge fit watchdog could not resize" \
    "The fit watchdog asked the memory-floor function $MEMORY_FLOOR_FUNCTION to move the memory floor of $ASG_NAME to $1 MiB and it refused or could not be invoked. See its log group /aws/lambda/$MEMORY_FLOOR_FUNCTION." ||
    return 0
  act touch "$RESIZE_FAILED_MARKER"
}

# $1 = verdict (up or down), $2 = new floor, $3 = old floor.
resize() {
  _resize_error="$(act aws lambda invoke --region "$REGION" \
    --function-name "$MEMORY_FLOOR_FUNCTION" --cli-binary-format raw-in-base64-out \
    --payload "{\"floor\":$2}" --query FunctionError --output text \
    /dev/null)" || {
    log "Invoking $MEMORY_FLOOR_FUNCTION failed; staying."
    announce_resize_failed "$2"
    return 1
  }
  if [ "$DRY_RUN" != "1" ] && [ "$_resize_error" != None ]; then
    log "$MEMORY_FLOOR_FUNCTION refused the floor ($_resize_error); staying."
    announce_resize_failed "$2"
    return 1
  fi
  act rm -f "$RESIZE_FAILED_MARKER"
  # Failing to tell the topic must not strand a floor that is already moved.
  notify "The Lounge memory floor $1: $3 to $2 MiB" \
    "The fit watchdog moved the memory floor of $ASG_NAME from $3 to $2 MiB ($1) and is replacing the instance." ||
    log "sns publish failed; replacing anyway."
  # A move that leaves the instance's RAM unchanged would otherwise repeat; a
  # shrink must also earn a fresh quiet window.
  act rm -f "$STATE_DIR/samples"
  [ "$1" != down ] || act rm -f "$STATE_DIR/daily"
  replace_instance
}

# Publishes once per episode: the marker lasts until the verdict changes.
announce_at_max() {
  [ -e "$AT_MAX_MARKER" ] && return 0
  notify "The Lounge needs more memory than memory_mib.max allows" \
    "The Lounge of $ASG_NAME is under memory pressure at the ceiling of ${MEMORY_MIB_MAX} MiB. Raise memory_mib.max to let the fit watchdog grow the instance." ||
    {
      log "sns publish failed; will retry next tick."
      return 1
    }
  act touch "$AT_MAX_MARKER"
}

# $1 = verdict line, $2 = current floor.
act_on_verdict() {
  case "$1" in
  at-max) announce_at_max ;;
  "up "*) resize up "${1#up }" "$2" ;;
  "down "*)
    uptime_ok || return 0
    resize down "${1#down }" "$2"
    ;;
  stay) log "Memory fits; staying." ;;
  *)
    log "keel-memory-fit-check printed '$1'; staying."
    ;;
  esac
}

main() {
  load_env
  mkdir -p "$STATE_DIR"

  _main_policy="$(asg_policy)" || {
    log "Could not read the group's policy; staying."
    exit 1
  }
  _main_floor="$(policy_floor "$_main_policy")" || {
    log "Could not read the memory floor from the policy; staying."
    exit 1
  }
  _main_ram="$(ram_mib)"
  _main_verdict="$(keel-memory-fit-check "$STATE_DIR" "$CGROUP" "$_main_ram" \
    "$_main_floor" "$MEMORY_MIB_MIN" "$MEMORY_MIB_MAX")" || {
    log "keel-memory-fit-check failed; staying."
    exit 1
  }
  log "RAM ${_main_ram} MiB, floor ${_main_floor} MiB: $_main_verdict"

  [ "$_main_verdict" = "at-max" ] || rm -f "$AT_MAX_MARKER"

  TOKEN="$(curl -sf -m 2 -X PUT "$IMDS/api/token" \
    -H "X-aws-ec2-metadata-token-ttl-seconds: 60")"
  readonly TOKEN

  act_on_verdict "$_main_verdict" "$_main_floor"
}

main "$@"
