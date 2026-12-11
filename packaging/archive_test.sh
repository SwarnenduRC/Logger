#!/usr/bin/env bash
# T7/T9: CPack TGZ/ZIP archives are usable after extraction; the source package is exactly
# `git ls-files` and builds from the extracted copy.
# usage: archive_test.sh <logger-source-dir> <work-dir>   env: CXX, GENERATOR, SHARED=0|1
# Works in <work-dir>/logger-archtest (created and wiped by this script only).
# LOGGER_TEST_SOURCE=1 also runs the test suite from the extracted source (needs GTest).
set -euo pipefail

SRC="$(cd "$1" && pwd -P)"; SHARED="${SHARED:-0}"
# Only ever delete a directory this script created (marker file), never the path as given.
PARENT="$2"; mkdir -p "$PARENT"; WORK="$(cd "$PARENT" && pwd -P)/logger-archtest"
if [ -e "$WORK" ] && [ ! -f "$WORK/.logger-test-dir" ]; then echo "refusing to reuse $WORK (not created by this script)" >&2; exit 2; fi
rm -rf "$WORK"; mkdir -p "$WORK"; touch "$WORK/.logger-test-dir"; WORK="$(cd "$WORK" && pwd -P)"
EXTRA=(${CXX:+-DCMAKE_CXX_COMPILER="$CXX"} ${GENERATOR:+-G "$GENERATOR"})

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

cmake -S "$SRC" -B "$WORK/b" -DCMAKE_BUILD_TYPE=Release -DLOGGER_WARNINGS_AS_ERRORS=ON \
    -DBUILD_SHARED_LIBS=$([ "$SHARED" = 1 ] && echo ON || echo OFF) ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
cmake --build "$WORK/b" >/dev/null

# ---- T7: binary archives ----
(cd "$WORK/b" && cpack -G TGZ >/dev/null && cpack -G ZIP >/dev/null)
for ext in tar.gz zip; do
    archive="$(ls "$WORK"/b/logger-*."$ext")"
    x="$WORK/x-$ext"; mkdir -p "$x"; (cd "$x" && cmake -E tar xf "$archive")
    [ "$(ls "$x" | wc -l | tr -d ' ')" = 1 ] || fail "$ext: expected a single top-level directory"
    prefix="$(cd "$x"/* && pwd -P)"
    [ -d "$prefix/include/logger" ] && [ -f "$prefix/lib/pkgconfig/logger.pc" ] && [ -d "$prefix/lib/cmake/Logger" ] \
        || fail "$ext: archive layout incomplete"
    ls "$prefix"/lib/liblogger.* >/dev/null 2>&1 || fail "$ext: no library in archive"
    # use it from the extracted location, fresh build dir
    c="$WORK/c-$ext"
    cmake -S "$SRC/packaging" -B "$c" -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$prefix" ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
    cmake --build "$c" >/dev/null
    linked="$(cat "$c/linked-Release.txt")"
    norm() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
    case "$linked" in "$(norm "$prefix")"/*|"$(norm "$x")"/*) ;; *) fail "$ext: linked $linked, not from the extracted archive";; esac
    out="$("$(cat "$c/exe-Release.txt")" 2>&1)"
    grep -q smoke-info <<<"$out" || fail "$ext: consumer output missing"
    pass "$ext archive extracts and works ($(basename "$linked"))"
done

# ---- Debug builds must not produce binary packages (D14) ----
cmake -S "$SRC" -B "$WORK/b-dbg" -DCMAKE_BUILD_TYPE=Debug ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
cmake --build "$WORK/b-dbg" >/dev/null
if (cd "$WORK/b-dbg" && cpack -G TGZ >"$WORK/dbgpack.log" 2>&1); then fail "cpack must refuse a Debug build"; fi
grep -q "Release only" "$WORK/dbgpack.log" || fail "Debug cpack failed for the wrong reason: $(tail -3 "$WORK/dbgpack.log")"
# `cpack -C Release` must not bypass a Debug build, and RelWithDebInfo is not a package config
if (cd "$WORK/b-dbg" && cpack -C Release -G TGZ >"$WORK/dbgpack2.log" 2>&1); then fail "cpack -C Release must not bypass a Debug build"; fi
cmake -S "$SRC" -B "$WORK/b-rwdi" -DCMAKE_BUILD_TYPE=RelWithDebInfo ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
if (cd "$WORK/b-rwdi" && cpack -G TGZ >"$WORK/rwdipack.log" 2>&1); then fail "cpack must refuse RelWithDebInfo"; fi
# a Release tree must not accept -C Debug either (it would change CPack's install config and drop logger.pc)
if (cd "$WORK/b" && cpack -C Debug -G TGZ >"$WORK/relpack.log" 2>&1); then fail "cpack -C Debug must be refused for a Release tree"; fi
for bogus in OFF 0 NO; do   # CMake-falsy strings are still non-empty configurations to CPack
    if (cd "$WORK/b" && cpack -C "$bogus" -G TGZ >"$WORK/relpack2.log" 2>&1); then fail "cpack -C $bogus must be refused"; fi
done
# multi-config: Ninja Multi-Config configured with a build type must still demand -C Release
if command -v ninja >/dev/null; then
    cmake -S "$SRC" -B "$WORK/b-multi" -G "Ninja Multi-Config" -DCMAKE_BUILD_TYPE=Release ${CXX:+-DCMAKE_CXX_COMPILER="$CXX"} >/dev/null
    cmake --build "$WORK/b-multi" --config Debug >/dev/null
    if (cd "$WORK/b-multi" && cpack -C Debug -G TGZ >"$WORK/multipack.log" 2>&1); then fail "multi-config cpack -C Debug must be refused"; fi
    (cd "$WORK/b-multi" && cmake --build . --config Release >/dev/null && cpack -C Release -G TGZ >/dev/null) || fail "multi-config cpack -C Release should work"
fi
pass "Debug build is refused by cpack, also with -C Release; RelWithDebInfo refused (install still works)"

# CPack's own source packaging (working tree) must be refused before it stages anything.
# The untracked sentinel lives in a throwaway clone, never in the caller's checkout.
git clone -q "$SRC" "$WORK/clone"
cmake -S "$WORK/clone" -B "$WORK/clone-b" -DCMAKE_BUILD_TYPE=Release ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
touch "$WORK/clone/untracked-sentinel.local"
if (cd "$WORK/clone-b" && cpack --config CPackSourceConfig.cmake >"$WORK/srcpack.log" 2>&1); then fail "CPack source packaging must be refused"; fi
[ -z "$(find "$WORK/clone-b" -name untracked-sentinel.local 2>/dev/null)" ] || fail "refused source packaging still staged untracked files"
grep -q "source_archive" "$WORK/srcpack.log" || fail "source cpack refused for the wrong reason: $(tail -3 "$WORK/srcpack.log")"
pass "CPack working-tree source packaging is refused"

# ---- T9: source package = tracked files at HEAD (git archive), and it builds ----
cmake --build "$WORK/b" --target source_archive >/dev/null
src_archive="$(ls "$WORK"/b/logger-*-Source.tar.gz)"
sx="$WORK/src-x"; mkdir -p "$sx"; (cd "$sx" && cmake -E tar xf "$src_archive")
top="$(ls "$sx")"
(cd "$sx/$top" && find . -type f | sed 's#^\./##' | LC_ALL=C sort) > "$WORK/archive-files.txt"
(cd "$SRC" && git ls-tree -r --name-only HEAD | LC_ALL=C sort) > "$WORK/git-files.txt"
diff "$WORK/git-files.txt" "$WORK/archive-files.txt" >"$WORK/diff.txt" || { cat "$WORK/diff.txt"; fail "source archive != tracked files at HEAD"; }
pass "source archive equals tracked files at HEAD ($(wc -l < "$WORK/git-files.txt" | tr -d ' ') files)"
TESTARGS=(); [ "${LOGGER_TEST_SOURCE:-0}" = 1 ] && TESTARGS=(-DLOGGER_BUILD_TESTS=ON)
cmake -S "$sx/$top" -B "$WORK/src-b" -DCMAKE_BUILD_TYPE=Release ${TESTARGS[@]+"${TESTARGS[@]}"} ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null
cmake --build "$WORK/src-b" >/dev/null
[ "${LOGGER_TEST_SOURCE:-0}" = 1 ] && { (cd "$WORK/src-b" && ctest --output-on-failure >/dev/null) || fail "tests from extracted source failed"; pass "tests pass from the extracted source"; }
pass "source archive builds"
echo "ALL ARCHIVE TESTS PASSED"
