#!/usr/bin/env bash
# Builds and runs the userspace unit tests for kernel/kernel_nexussu_state.c.
#
# These tests exercise the pure allowlist/denylist/stealth logic in that file
# by compiling it as-is against minimal stub kernel headers (tests/stubs/)
# instead of booting a real patched kernel. They catch logic regressions in
# seconds, in plain gcc, with no kernel build or device involved.
#
# Usage: kernel/tests/run_tests.sh   (run from anywhere; paths are relative
# to this script's own location, so it also works from CI).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KERNEL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="${TMPDIR:-/tmp}/nexussu_test_nexussu_state"

echo "==> Compiling kernel_nexussu_state.c against test stubs..."
gcc -I "$SCRIPT_DIR/stubs" -Wall -Wextra -Wno-unused-parameter \
    -o "$OUT" \
    "$KERNEL_DIR/kernel_nexussu_state.c" \
    "$SCRIPT_DIR/test_support.c" \
    "$SCRIPT_DIR/test_nexussu_state.c"

echo "==> Running tests..."
"$OUT"
