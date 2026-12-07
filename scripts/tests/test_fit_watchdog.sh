#!/bin/sh
# Tests for thelounge-fit-watchdog.sh with stub systemctl, aws, sync, curl and
# keel-memory-fit-check on PATH, a stub instance.env and a real jq.
set -eu

TESTS_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly TESTS_DIR
readonly SCRIPT="$TESTS_DIR/../../build/app/instance/thelounge-fit-watchdog.sh"
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/thelounge-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
CALLS="$WORK/calls"
export CALLS

for _stub in systemctl sync; do
  cat >"$WORK/bin/$_stub" <<'STUB'
#!/bin/sh
echo "$(basename "$0")${*:+ $*}" >>"$CALLS"
STUB
  chmod +x "$WORK/bin/$_stub"
done
cat >"$WORK/bin/aws" <<'STUB'
#!/bin/sh
echo "aws $*" >>"$CALLS"
[ -z "${AWS_FAIL:-}" ] || case "$*" in *"$AWS_FAIL"*) exit 1 ;; esac
case "$*" in
*describe-auto-scaling-groups*) cat "$POLICY_FILE" ;;
*"lambda invoke"*) echo "${FUNCTION_ERROR:-None}" ;;
esac
STUB
cat >"$WORK/bin/keel-memory-fit-check" <<'STUB'
#!/bin/sh
echo "keel-memory-fit-check $*" >>"$CALLS"
[ -z "${CHECK_FAIL:-}" ] || exit 1
echo "$VERDICT"
STUB
cat >"$WORK/bin/curl" <<'STUB'
#!/bin/sh
case "$*" in
*api/token*) echo token ;;
*instance-id) echo i-0123456789abcdef0 ;;
esac
STUB
chmod +x "$WORK/bin/aws" "$WORK/bin/keel-memory-fit-check" "$WORK/bin/curl"

cat >"$WORK/policy.json" <<'JSON'
{"LaunchTemplate":{"LaunchTemplateSpecification":{"LaunchTemplateId":"lt-1","LaunchTemplateName":"cp-1","Version":"3"},"Overrides":[{"InstanceRequirements":{"VCpuCount":{"Min":1},"MemoryMiB":{"Min":1024,"Max":2048},"CpuManufacturers":["amazon-web-services"]},"LaunchTemplateSpecification":{"LaunchTemplateId":"lt-1","LaunchTemplateName":"cp-1","Version":"3"}},{"InstanceRequirements":{"VCpuCount":{"Min":1},"MemoryMiB":{"Min":1024,"Max":2048},"CpuManufacturers":["intel","amd"]},"LaunchTemplateSpecification":{"LaunchTemplateId":"lt-1","LaunchTemplateName":"cp-1","Version":"3"}}]},"InstancesDistribution":{"OnDemandBaseCapacity":0}}
JSON
printf 'MemTotal:        1900544 kB\n' >"$WORK/meminfo"
printf '4000.12 100.00\n' >"$WORK/uptime"

readonly FULL_ENV='REGION=eu-west-1
ASG_NAME=thelounge-prod
MEMORY_FLOOR_FUNCTION=thelounge-memory-floor
MEMORY_MIB_MIN=512
MEMORY_MIB_MAX=2048
ALARM_TOPIC_ARN=arn:aws:sns:eu-west-1:test:alarms
RIGHTSIZE_MIN_UPTIME_HOURS=1'
readonly FLOOR_ARGS="$WORK/state /sys/fs/cgroup/system.slice/thelounge.service 1856 1024 512 2048"

# run_script ENV_CONTENT VERDICT [VAR=value ...]: prints "exit=N"; calls land
# in $CALLS and output in $WORK/out.
run_script() {
  printf '%s\n' "$1" >"$WORK/instance.env"
  _run_script_verdict="$2"
  shift 2
  : >"$CALLS"
  _run_script_status=0
  env "$@" VERDICT="$_run_script_verdict" POLICY_FILE="$WORK/policy.json" \
    PATH="$WORK/bin:$PATH" INSTANCE_ENV="$WORK/instance.env" STATE_DIR="$WORK/state" \
    MEMINFO_FILE="$WORK/meminfo" UPTIME_FILE="$WORK/uptime" \
    sh "$SCRIPT" >"$WORK/out" 2>&1 || _run_script_status=$?
  echo "exit=$_run_script_status"
}

readonly DESCRIBE="aws autoscaling describe-auto-scaling-groups --region eu-west-1 --auto-scaling-group-names thelounge-prod --query AutoScalingGroups[0].MixedInstancesPolicy --output json"
readonly CHECK="keel-memory-fit-check $FLOOR_ARGS"
readonly TERMINATE="systemctl stop thelounge
sync
aws ec2 terminate-instances --instance-ids i-0123456789abcdef0 --region eu-west-1"

# $1 = new floor. The invoke the watchdog must send.
invoke_call() {
  printf '%s\n' "aws lambda invoke --region eu-west-1 --function-name thelounge-memory-floor --cli-binary-format raw-in-base64-out --payload {\"floor\":$1} --query FunctionError --output text /dev/null"
}

# $1 = verdict word, $2 = old floor, $3 = new floor.
publish_call() {
  printf '%s\n' "aws sns publish --region eu-west-1 --topic-arn arn:aws:sns:eu-west-1:test:alarms --subject The Lounge memory floor $1: $2 to $3 MiB --message The fit watchdog moved the memory floor of thelounge-prod from $2 to $3 MiB ($1) and is replacing the instance."
}

reset_state() {
  rm -rf "$WORK/state"
  printf '4000.12 100.00\n' >"$WORK/uptime"
}

test_missing_setting_does_nothing() {
  reset_state
  assert_eq "exit status" "exit=0" "$(run_script 'REGION=eu-west-1
ASG_NAME=thelounge-prod' stay)"
  assert_eq "no call at all" "0" "$(wc -l <"$CALLS" | tr -d ' ')"
}

test_stay_changes_nothing() {
  reset_state
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" stay)"
  assert_eq "only the read and the check ran" "$DESCRIBE
$CHECK" "$(cat "$CALLS")"
}

test_up_moves_the_floor_notifies_drains_and_terminates() {
  reset_state
  mkdir -p "$WORK/state"
  : >"$WORK/state/samples"
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" 'up 2048')"
  assert_eq "call order" "$DESCRIBE
$CHECK
$(invoke_call 2048)
$(publish_call up 1024 2048)
$TERMINATE" "$(cat "$CALLS")"
  assert_eq "samples dropped" "no" "$([ -e "$WORK/state/samples" ] && echo yes || echo no)"
}

test_down_inside_the_window_does_nothing() {
  reset_state
  printf '600.00 100.00\n' >"$WORK/uptime"
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" 'down 512')"
  assert_eq "only the read and the check ran" "$DESCRIBE
$CHECK" "$(cat "$CALLS")"
}

test_down_after_the_window_acts() {
  reset_state
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" 'down 512')"
  assert_eq "call order" "$DESCRIBE
$CHECK
$(invoke_call 512)
$(publish_call down 1024 512)
$TERMINATE" "$(cat "$CALLS")"
}

test_at_max_publishes_once_per_episode() {
  reset_state
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" at-max)"
  assert_eq "first tick publishes" "1" "$(grep -c 'sns publish.*memory_mib.max' "$CALLS")"
  assert_eq "nothing else runs" "0" "$(grep -c 'lambda\|terminate' "$CALLS")"
  assert_eq "second tick" "exit=0" "$(run_script "$FULL_ENV" at-max)"
  assert_eq "second tick is quiet" "0" "$(grep -c 'sns publish' "$CALLS")"
  assert_eq "episode ends" "exit=0" "$(run_script "$FULL_ENV" stay)"
  assert_eq "a new episode publishes again" "exit=0" "$(run_script "$FULL_ENV" at-max)"
  assert_eq "third episode publishes" "1" "$(grep -c 'sns publish' "$CALLS")"
}

test_at_max_retries_when_publish_fails() {
  reset_state
  assert_eq "a failed publish fails the tick" "exit=1" "$(run_script "$FULL_ENV" at-max AWS_FAIL=sns)"
  assert_eq "retry on the next tick" "exit=0" "$(run_script "$FULL_ENV" at-max)"
  assert_eq "publishes again" "1" "$(grep -c 'sns publish' "$CALLS")"
}

test_failing_aws_read_stays_and_fails() {
  reset_state
  assert_eq "exit status" "exit=1" "$(run_script "$FULL_ENV" 'up 2048' AWS_FAIL=describe)"
  assert_eq "no check, no action" "aws autoscaling describe-auto-scaling-groups --region eu-west-1 --auto-scaling-group-names thelounge-prod --query AutoScalingGroups[0].MixedInstancesPolicy --output json" "$(cat "$CALLS")"
}

test_refused_invoke_does_not_drain() {
  reset_state
  assert_eq "exit status" "exit=1" "$(run_script "$FULL_ENV" 'up 2048' FUNCTION_ERROR=Unhandled)"
  assert_eq "no drain or terminate" "0" "$(grep -c 'systemctl\|terminate' "$CALLS")"
  assert_eq "the refusal is announced" "1" "$(grep -c 'sns publish.*memory-floor function' "$CALLS")"
  assert_eq "second tick fails again" "exit=1" "$(run_script "$FULL_ENV" 'up 2048' FUNCTION_ERROR=Unhandled)"
  assert_eq "the refusal is announced once" "0" "$(grep -c 'sns publish' "$CALLS")"
}

test_failing_invoke_does_not_drain() {
  reset_state
  assert_eq "exit status" "exit=1" "$(run_script "$FULL_ENV" 'up 2048' AWS_FAIL=lambda)"
  assert_eq "no drain or terminate" "0" "$(grep -c 'systemctl\|terminate' "$CALLS")"
  assert_eq "the failure is announced" "1" "$(grep -c 'sns publish.*memory-floor function' "$CALLS")"
}

test_failing_terminate_restarts_thelounge() {
  reset_state
  assert_eq "exit status" "exit=1" "$(run_script "$FULL_ENV" 'up 2048' AWS_FAIL=terminate-instances)"
  assert_eq "thelounge is stopped, then started again" "systemctl stop thelounge
systemctl start thelounge" "$(grep '^systemctl' "$CALLS")"
}

test_down_restarts_the_quiet_window_and_up_keeps_it() {
  reset_state
  mkdir -p "$WORK/state"
  : >"$WORK/state/samples"
  : >"$WORK/state/daily"
  run_script "$FULL_ENV" 'down 512' >/dev/null
  assert_eq "down drops the daily history" "no" "$([ -e "$WORK/state/daily" ] && echo yes || echo no)"
  mkdir -p "$WORK/state"
  : >"$WORK/state/daily"
  run_script "$FULL_ENV" 'up 2048' >/dev/null
  assert_eq "up keeps the daily history" "yes" "$([ -e "$WORK/state/daily" ] && echo yes || echo no)"
}

test_failing_publish_still_replaces() {
  reset_state
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" 'up 2048' AWS_FAIL=sns)"
  assert_eq "terminated" "1" "$(grep -c 'terminate-instances' "$CALLS")"
}

test_failing_check_stays_and_fails() {
  reset_state
  assert_eq "exit status" "exit=1" "$(run_script "$FULL_ENV" 'up 2048' CHECK_FAIL=1)"
  assert_eq "no action" "0" "$(grep -c 'lambda\|sns\|systemctl\|terminate' "$CALLS")"
}

test_unknown_verdict_stays() {
  reset_state
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" 'sideways 9')"
  assert_eq "no action" "0" "$(grep -c 'lambda\|sns\|systemctl\|terminate' "$CALLS")"
}

test_dry_run_logs_and_changes_nothing() {
  reset_state
  mkdir -p "$WORK/state"
  : >"$WORK/state/samples"
  assert_eq "exit status" "exit=0" "$(run_script "$FULL_ENV" 'up 2048' THELOUNGE_FIT_DRY_RUN=1)"
  assert_eq "only the reads ran" "$DESCRIBE
$CHECK" "$(cat "$CALLS")"
  assert_eq "samples kept" "yes" "$([ -e "$WORK/state/samples" ] && echo yes || echo no)"
  assert_eq "invoke is logged" "1" "$(grep -c 'dry run: would run: aws lambda invoke' "$WORK/out")"
  assert_eq "terminate is logged" "1" "$(grep -c 'dry run: would run: aws ec2 terminate-instances' "$WORK/out")"
}

main() {
  test_missing_setting_does_nothing
  test_stay_changes_nothing
  test_up_moves_the_floor_notifies_drains_and_terminates
  test_down_inside_the_window_does_nothing
  test_down_after_the_window_acts
  test_at_max_publishes_once_per_episode
  test_at_max_retries_when_publish_fails
  test_failing_aws_read_stays_and_fails
  test_refused_invoke_does_not_drain
  test_failing_invoke_does_not_drain
  test_failing_terminate_restarts_thelounge
  test_down_restarts_the_quiet_window_and_up_keeps_it
  test_failing_publish_still_replaces
  test_failing_check_stays_and_fails
  test_unknown_verdict_stays
  test_dry_run_logs_and_changes_nothing
  finish
}

main "$@"
