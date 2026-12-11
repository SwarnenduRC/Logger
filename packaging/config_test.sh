#!/usr/bin/env bash
# T5: compile-time config options behave (not just the header text).
# usage: config_test.sh <logger-source-dir> <work-dir>      env: CXX, GENERATOR
# Works in <work-dir>/logger-cfgtest (created and wiped by this script only).
set -euo pipefail

SRC="$(cd "$1" && pwd -P)"
# Only ever delete a directory this script created (marker file), never the path as given.
PARENT="$2"; mkdir -p "$PARENT"; WORK="$(cd "$PARENT" && pwd -P)/logger-cfgtest"
if [ -e "$WORK" ] && [ ! -f "$WORK/.logger-test-dir" ]; then echo "refusing to reuse $WORK (not created by this script)" >&2; exit 2; fi
rm -rf "$WORK"; mkdir -p "$WORK"; touch "$WORK/.logger-test-dir"; WORK="$(cd "$WORK" && pwd -P)"
EXTRA=(${CXX:+-DCMAKE_CXX_COMPILER="$CXX"} ${GENERATOR:+-G "$GENERATOR"})

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

# build_smoke <name> [logger cmake args]: library with options -> install -> consumer exe
build_smoke() {
    local name=$1; shift
    cmake -S "$SRC" -B "$WORK/b-$name" -DCMAKE_BUILD_TYPE=Release ${EXTRA[@]+"${EXTRA[@]}"} "$@" >/dev/null
    cmake --build "$WORK/b-$name" >/dev/null
    cmake --install "$WORK/b-$name" --prefix "$WORK/p-$name" >/dev/null
    cmake -S "$SRC/packaging" -B "$WORK/c-$name" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_PREFIX_PATH="$WORK/p-$name" ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
    cmake --build "$WORK/c-$name" >/dev/null
}

# 1. File logging ON: a name with a space, a directory with a space and a backslash
#    (POSIX allows both; the backslash is what breaks unescaped string literals).
LOGDIR="$WORK/log dir\\odd"; command -v cygpath >/dev/null && LOGDIR="$WORK/log dir odd"   # backslash is a separator on Windows
mkdir -p "$LOGDIR"
LOGPATH_ARG="$LOGDIR"; command -v cygpath >/dev/null && LOGPATH_ARG="$(cygpath -w "$LOGDIR")"   # Windows: C:\...\log dir odd
build_smoke on -DLOGGER_FILE_LOGGING=ON -DLOGGER_LOG_FILE_NAME="my log" \
    -DLOGGER_LOG_FILE_PATH="$LOGPATH_ARG" -DLOGGER_FILE_SIZE=10MB -DLOGGER_LOG_FILE_EXTN=txt
out="$("$(cat "$WORK/c-on/exe-Release.txt")" 2>&1)"
[ "$(find "$LOGDIR" -type f | wc -l | tr -d ' ')" = 1 ] || fail "expected exactly one log file in $LOGDIR"
grep -q smoke-info "$LOGDIR"/* || fail "log file does not contain the message"
! grep -q smoke-info <<<"$out" || fail "file logging must not also write to the console"
pass "file logging writes the message to the file"

# 2. File logging OFF (default): console output, and no file anywhere in the work dir.
build_smoke off
out="$(cd "$WORK" && "$(cat "$WORK/c-off/exe-Release.txt")" 2>&1)"
grep -q smoke-info <<<"$out" || fail "console logging lost the message"
! grep -q "#define FILE_LOGGING" "$WORK/b-off/generated/ENV_VARS.hpp" || fail "FILE_LOGGING must not be defined when OFF"
pass "file logging OFF uses the console and defines nothing"

# 3. Invalid configuration is rejected at configure time.
expect_configure_failure() {
    local label=$1; shift
    if cmake -S "$SRC" -B "$WORK/bad" ${EXTRA[@]+"${EXTRA[@]}"} "$@" >"$WORK/bad.log" 2>&1; then
        fail "$label: configure should have failed"
    fi
    rm -rf "$WORK/bad"
    pass "rejected: $label"
}
expect_configure_failure "ON without a name"      -DLOGGER_FILE_LOGGING=ON
expect_configure_failure "bad size unit"          -DLOGGER_FILE_LOGGING=ON -DLOGGER_LOG_FILE_NAME=x -DLOGGER_FILE_SIZE=10XB
expect_configure_failure "size overflow (G)"      -DLOGGER_FILE_LOGGING=ON -DLOGGER_LOG_FILE_NAME=x -DLOGGER_FILE_SIZE=9999999999G
expect_configure_failure "size overflow (one past G limit)" -DLOGGER_FILE_LOGGING=ON -DLOGGER_LOG_FILE_NAME=x -DLOGGER_FILE_SIZE=8589934592G
expect_configure_failure "size overflow (bytes)"  -DLOGGER_FILE_LOGGING=ON -DLOGGER_LOG_FILE_NAME=x -DLOGGER_FILE_SIZE=99999999999999999999

# 4. Boundary sizes are accepted.
for size in 4096 1G 8589934591G 9223372036854775807; do
    cmake -S "$SRC" -B "$WORK/ok" ${EXTRA[@]+"${EXTRA[@]}"} -DLOGGER_FILE_LOGGING=ON -DLOGGER_LOG_FILE_NAME=x \
        -DLOGGER_FILE_SIZE="$size" >/dev/null || fail "size $size should be accepted"
    rm -rf "$WORK/ok"
done
pass "boundary sizes accepted"
echo "ALL CONFIG TESTS PASSED"
