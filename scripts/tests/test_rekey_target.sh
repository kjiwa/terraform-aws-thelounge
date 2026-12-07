#!/bin/sh
# rekey looks the key up by its alias, and -target follows dependencies, not
# dependents: an instruction that targets the key alone never creates the alias.
set -eu

TESTS_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly TESTS_DIR
readonly ROOT="$TESTS_DIR/../.."
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

main() {
  assert_status "no instruction targets the data key without its alias" 1 \
    grep -rq -e '-target[= ].*aws_kms_key\.data' "$ROOT/README.md" "$ROOT/docs" \
    "$ROOT"/scripts/*.sh
  finish
}

main "$@"
