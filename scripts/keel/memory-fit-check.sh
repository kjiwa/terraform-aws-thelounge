#!/bin/sh
# Read-only decision on whether an instance's memory floor should move.
# Usage: memory-fit-check.sh STATE_DIR CGROUP RAM_MIB FLOOR_MIB MIN_MIB MAX_MIB
# Prints exactly one line: up MIB, down MIB, at-max, or stay. The caller owns
# the resize; the only side effect here is the sample history in STATE_DIR.
#
# An Auto Scaling group has no vertical resize and scales out on memory, which
# a single-node app cannot use. The floor of the group's memory requirement is
# the lever instead: raise it on OOM kills or sustained pressure, lower it
# after a long quiet stretch.
#
#   up: oom_kill grew, or PSI is at least PSI_UP on the last 3 samples, or use
#       is over USE_UP_PCT of RAM on the last 3. Target is the next power of
#       two above the floor, capped at MAX.
#   at-max: up is warranted and the floor is already MAX.
#   down: every day from QUIET_DAYS ago through today has a daily line, each maximum
#       is under USE_DOWN_PCT of RAM, no day had OOM growth, PSI at PSI_UP or
#       swap in use, and the floor is above MIN. Target is half the floor,
#       floored at MIN.
#   stay: anything else. Any unreadable input stays, so a broken read never
#       causes churn, and records no sample; the reason goes to stderr.
#
# History describes one RAM size. When RAM_MIB differs from the size last
# seen, the history is dropped, so a resize starts a fresh quiet window and
# the trigger that caused it cannot repeat.
set -eu

readonly PSI_FILE="${PSI_FILE:-/proc/pressure/memory}"
readonly SWAP_FILE="${SWAP_FILE:-/proc/meminfo}"
readonly NOW="${NOW:-$(date +%s)}"
# Below this stall average the instance is not waiting on memory.
readonly PSI_UP=10
# Above this share of RAM the page cache is already squeezed.
readonly USE_UP_PCT=85
# Three samples ride out a spike without waiting for a long window.
readonly SAMPLES_KEPT=3
# A weekly job and a deploy must both have passed within the window.
readonly QUIET_DAYS=14
# Half the RAM must still sit under 50% use after a shrink.
readonly USE_DOWN_PCT=25
readonly DAILY_KEPT=30

usage() {
  echo "Usage: memory-fit-check.sh STATE_DIR CGROUP RAM_MIB FLOOR_MIB MIN_MIB MAX_MIB" >&2
  exit 2
}

# $1 = file, $2 = key. Prints the integer after the key on its line.
event_count() {
  awk -v key="$2" '$1 == key && $2 ~ /^[0-9]+$/ { print $2; found = 1 } END { exit !found }' "$1"
}

# $1 = cgroup directory. Prints memory.current in MiB.
read_current() {
  read -r _read_current_bytes <"$1/memory.current" || return 1
  case "$_read_current_bytes" in
  '' | *[!0-9]*) return 1 ;;
  esac
  printf '%s\n' $((_read_current_bytes / 1048576))
}

# Prints the integer part of the "some" line's avg300.
read_psi() {
  awk '$1 == "some" { for (i = 2; i <= NF; i++) if ($i ~ /^avg300=[0-9]+(\.[0-9]*)?$/) { sub(/^avg300=/, "", $i); sub(/\..*/, "", $i); print $i; found = 1 } } END { exit !found }' "$PSI_FILE"
}

# Prints swap in use in MiB from a meminfo-format file.
read_swap() {
  awk '$1 == "SwapTotal:" { t = $2 } $1 == "SwapFree:" { f = $2; got = 1 } END { if (!got || t == "" || t !~ /^[0-9]+$/ || f !~ /^[0-9]+$/) exit 1; print int((t - f) / 1024) }' "$SWAP_FILE"
}

# $1 = file of samples. Prints the last sample's oom_kill count, or -1 for none.
previous_oom() {
  _previous_oom_last=""
  if [ -s "$1" ]; then
    _previous_oom_last="$(tail -n 1 "$1")"
  fi
  if [ -z "$_previous_oom_last" ]; then
    printf '%s\n' -1
    return 0
  fi
  read -r _previous_oom_t _previous_oom_c _previous_oom_k _previous_oom_p _previous_oom_s _previous_oom_g _previous_oom_x <<EOF
$_previous_oom_last
EOF
  [ -z "$_previous_oom_x" ] && [ -n "$_previous_oom_g" ] || return 1
  case "$_previous_oom_t$_previous_oom_c$_previous_oom_k$_previous_oom_p$_previous_oom_s$_previous_oom_g" in
  *[!0-9.]*) return 1 ;;
  esac
  printf '%s\n' "$_previous_oom_k"
}

# Sample line: EPOCH CURRENT_MIB OOM_KILL PSI SWAP_MIB PRESSURE.
# $1 = samples file, $2 = line. Keeps the last SAMPLES_KEPT lines.
append_sample() {
  { [ ! -s "$1" ] || cat "$1"; printf '%s\n' "$2"; } | tail -n "$SAMPLES_KEPT" >"$1.tmp.$$"
  mv -f "$1.tmp.$$" "$1"
}

# Daily line: DAY MAX_MIB PRESSURE. $1 = daily file, $2 = day, $3 = current MiB,
# $4 = pressure flag. Merges into today's line and drops lines past DAILY_KEPT.
update_daily() {
  : >"$1.tmp.$$"
  _update_daily_max="$3"
  _update_daily_flag="$4"
  if [ -s "$1" ]; then
    while read -r _update_daily_day _update_daily_m _update_daily_f _update_daily_extra; do
      case "$_update_daily_day$_update_daily_m$_update_daily_f" in
      '' | *[!0-9]*)
        rm -f "$1.tmp.$$"
        return 1
        ;;
      esac
      if [ -n "$_update_daily_extra" ]; then
        rm -f "$1.tmp.$$"
        return 1
      fi
      if [ "$_update_daily_day" -eq "$2" ]; then
        [ "$_update_daily_m" -le "$_update_daily_max" ] || _update_daily_max="$_update_daily_m"
        [ "$_update_daily_f" -eq 0 ] || _update_daily_flag=1
      elif [ "$_update_daily_day" -gt $(($2 - DAILY_KEPT)) ]; then
        printf '%s %s %s\n' "$_update_daily_day" "$_update_daily_m" "$_update_daily_f" >>"$1.tmp.$$"
      fi
    done <"$1"
  fi
  printf '%s %s %s\n' "$2" "$_update_daily_max" "$_update_daily_flag" >>"$1.tmp.$$"
  mv -f "$1.tmp.$$" "$1"
}

# $1 = samples file, $2 = RAM MiB. Succeeds when pressure or use is sustained
# on SAMPLES_KEPT samples, or the newest sample saw oom_kill grow.
up_warranted() {
  awk -v psi="$PSI_UP" -v pct="$USE_UP_PCT" -v ram="$2" -v want="$SAMPLES_KEPT" 'NF == 6 { n++; if ($4 >= psi) p++; if ($2 * 100 > pct * ram) u++; grew = $6 } END { exit !(grew == 1 || (n >= want && (p >= want || u >= want))) }' "$1"
}

# $1 = daily file, $2 = today, $3 = RAM MiB. Succeeds when every day from
# QUIET_DAYS ago through today was sampled and none held pressure or high use.
quiet_window() {
  awk -v today="$2" -v days="$QUIET_DAYS" -v pct="$USE_DOWN_PCT" -v ram="$3" 'NF == 3 && $1 >= today - days { seen[$1] = 1; if ($3 != 0 || $2 * 100 >= pct * ram) bad = 1 } END { for (d = today - days; d <= today; d++) if (!(d in seen)) exit 1; exit bad }' "$1"
}

# $1 = floor. Prints the next power of two above it.
next_power() {
  _next_power_p=1
  while [ "$_next_power_p" -le "$1" ]; do
    _next_power_p=$((_next_power_p * 2))
  done
  printf '%s\n' "$_next_power_p"
}

# $1 = floor, $2 = max. Prints the verdict for a warranted up.
up_verdict() {
  if [ "$1" -ge "$2" ]; then
    printf '%s\n' "at-max"
    return 0
  fi
  _up_verdict_target="$(next_power "$1")"
  [ "$_up_verdict_target" -le "$2" ] || _up_verdict_target="$2"
  printf 'up %s\n' "$_up_verdict_target"
}

# $1 = floor, $2 = min. Prints the verdict for a warranted down.
down_verdict() {
  _down_verdict_target=$(($1 / 2))
  [ "$_down_verdict_target" -ge "$2" ] || _down_verdict_target="$2"
  printf 'down %s\n' "$_down_verdict_target"
}

# $1 = state dir, $2 = RAM MiB. Drops the history when RAM changed.
reset_on_resize() {
  if [ -s "$1/ram" ]; then
    read -r _reset_on_resize_seen <"$1/ram" || _reset_on_resize_seen=""
    [ "$_reset_on_resize_seen" = "$2" ] || rm -f "$1/samples" "$1/daily"
  fi
  printf '%s\n' "$2" >"$1/ram"
}

# $1 = state dir. A history file that does not parse is dropped, so one bad
# write cannot pin the check on stay forever; this run records nothing.
drop_history() {
  rm -f "$1/samples" "$1/daily"
  echo "memory-fit-check: unreadable history in $1 dropped" >&2
  return 1
}

# $1 = what could not be read.
unreadable() {
  echo "memory-fit-check: cannot read $1" >&2
  return 1
}

# $1 = state dir, $2 = cgroup, $3 = RAM MiB. Reads every input, then records
# the sample and prints nothing; a failed read records nothing.
record() {
  reset_on_resize "$1" "$3"
  _record_cur="$(read_current "$2")" || { unreadable "$2/memory.current"; return 1; }
  _record_oom="$(event_count "$2/memory.events" oom_kill)" || { unreadable "oom_kill in $2/memory.events"; return 1; }
  _record_psi="$(read_psi)" || { unreadable "$PSI_FILE"; return 1; }
  _record_swap="$(read_swap)" || { unreadable "$SWAP_FILE"; return 1; }
  _record_prev="$(previous_oom "$1/samples")" || { drop_history "$1"; return 1; }
  _record_grew=0
  [ "$_record_prev" -lt 0 ] || [ "$_record_oom" -le "$_record_prev" ] || _record_grew=1
  _record_pressure=0
  if [ "$_record_grew" -eq 1 ] || [ "$_record_psi" -ge "$PSI_UP" ] || [ "$_record_swap" -gt 0 ]; then
    _record_pressure=1
  fi
  update_daily "$1/daily" $((NOW / 86400)) "$_record_cur" "$_record_pressure" || { drop_history "$1"; return 1; }
  append_sample "$1/samples" \
    "$NOW $_record_cur $_record_oom $_record_psi $_record_swap $_record_grew"
}

# $1 = state dir, $2 = RAM, $3 = floor, $4 = min, $5 = max.
decide() {
  if up_warranted "$1/samples" "$2"; then
    up_verdict "$3" "$5"
  elif [ "$3" -gt "$4" ] && quiet_window "$1/daily" $((NOW / 86400)) "$2"; then
    down_verdict "$3" "$4"
  else
    printf '%s\n' "stay"
  fi
}

main() {
  [ "$#" -eq 6 ] || usage
  for _main_n in "$3" "$4" "$5" "$6"; do
    case "$_main_n" in
    '' | *[!0-9]*) usage ;;
    esac
  done
  [ "$3" -gt 0 ] && [ "$5" -le "$4" ] && [ "$4" -le "$6" ] || usage
  if mkdir -p "$1" && record "$1" "$2" "$3"; then
    decide "$1" "$3" "$4" "$5" "$6"
  else
    printf '%s\n' "stay"
  fi
}

main "$@"
# Vendored from terraform-aws-keel v0.14.0, scripts/memory-fit-check.sh. Do not edit here: change
# keel and re-vendor. scripts/check-keel-drift.sh fails when this copy differs.
