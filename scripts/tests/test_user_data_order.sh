#!/bin/sh
# Tests for the boot order in modules/compute/user_data.sh.tftpl: jq is
# installed before converge starts, and converge starts as soon as
# instance.env exists. Functions are extracted from the template; every step
# but the one under test is a stub that records its name.
set -eu

TESTS_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly TESTS_DIR
readonly TEMPLATE="$TESTS_DIR/../../modules/compute/user_data.sh.tftpl"
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/thelounge-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
CALLS="$WORK/calls"
export CALLS WORK

cat >"$WORK/bin/systemctl" <<'STUB'
#!/bin/sh
echo "systemctl $*" >>"$CALLS"
STUB
cat >"$WORK/bin/dnf" <<'STUB'
#!/bin/sh
echo "dnf $*" >>"$CALLS"
STUB
chmod +x "$WORK/bin/systemctl" "$WORK/bin/dnf"

extract() {
  for _extract_fn in "$@"; do
    sed -n "/^$_extract_fn() {\$/,/^}\$/p" "$TEMPLATE"
  done
}

# run_function SNIPPET: runs SNIPPET with the extracted functions loaded.
run_function() {
  : >"$CALLS"
  {
    echo 'set -eu'
    echo 'log() { :; }'
    extract install_jq start_converge
    echo "$1"
  } >"$WORK/run.sh"
  PATH="$WORK/bin:$PATH" sh "$WORK/run.sh"
}

test_main_order() {
  : >"$CALLS"
  {
    echo 'set -eu'
    echo 'log() { :; }'
    for _step in attach_volume mount_data_volume setup_swap associate_eip install_jq \
      fetch_instance_files install_instance_files configure_rightsize_timer \
      write_instance_env start_converge; do
      echo "$_step() { echo $_step >>\"\$CALLS\"; }"
    done
    extract main
    echo 'INSTANCE_ID=i-0abc'
    echo 'main'
  } >"$WORK/main.sh"
  PATH="$WORK/bin:$PATH" sh "$WORK/main.sh"
  assert_eq "boot order" "attach_volume
mount_data_volume
setup_swap
associate_eip
install_jq
fetch_instance_files
install_instance_files
configure_rightsize_timer
write_instance_env
start_converge" "$(cat "$CALLS")"
}

test_converge_starts_without_blocking() {
  run_function start_converge
  assert_eq "start call" "systemctl start --no-block thelounge-converge.service" "$(cat "$CALLS")"
}

test_install_jq_skips_when_present() {
  printf '#!/bin/sh\n' >"$WORK/bin/jq"
  chmod +x "$WORK/bin/jq"
  run_function install_jq
  rm -f "$WORK/bin/jq"
  assert_eq "no dnf call" "" "$(cat "$CALLS")"
}

test_install_jq_installs_when_missing() {
  run_function 'command() { return 1; }; install_jq'
  assert_eq "dnf call" "dnf install -y jq" "$(cat "$CALLS")"
}

main() {
  test_main_order
  test_converge_starts_without_blocking
  test_install_jq_skips_when_present
  test_install_jq_installs_when_missing
  finish
}

main "$@"
