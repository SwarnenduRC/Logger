#!/usr/bin/env bash
# Package tests: install trees, consumers (installed / moved / add_subdirectory / pkg-config).
# usage: run.sh <logger-source-dir> <work-dir>      env: CXX (compiler), SHARED=0|1, GENERATOR
# Works in <work-dir>/logger-pkgtest (created and wiped by this script only).
set -euo pipefail

SRC="$(cd "$1" && pwd -P)"; SHARED="${SHARED:-0}"
SMOKE="$SRC/packaging"
# Only ever delete a directory this script created (marker file), never the path as given.
PARENT="$2"; mkdir -p "$PARENT"; WORK="$(cd "$PARENT" && pwd -P)/logger-pkgtest"
if [ -e "$WORK" ] && [ ! -f "$WORK/.logger-test-dir" ]; then echo "refusing to reuse $WORK (not created by this script)" >&2; exit 2; fi
rm -rf "$WORK"; mkdir -p "$WORK"; touch "$WORK/.logger-test-dir"; WORK="$(cd "$WORK" && pwd -P)"
LOG="$WORK/commands.log"; : >"$LOG"
trap 'rc=$?; [ $rc -ne 0 ] && { echo "---- last commands.log lines ----"; tail -60 "$LOG"; }' EXIT
CMAKE_ARGS=(-DBUILD_SHARED_LIBS=$([ "$SHARED" = 1 ] && echo ON || echo OFF) -DLOGGER_WARNINGS_AS_ERRORS=ON)
[ -n "${CXX:-}" ] && CMAKE_ARGS+=(-DCMAKE_CXX_COMPILER="$CXX")
[ -n "${GENERATOR:-}" ] && CMAKE_ARGS+=(-G "$GENERATOR")

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }
norm() { if command -v cygpath >>"$LOG" 2>&1; then cygpath -m "$1"; else echo "$1"; fi; }   # MSYS2: /c/x -> C:/x
resolve() { norm "$(cd "$(dirname "$1")" && echo "$(pwd -P)/$(basename "$1")")"; }

# install_logger <name> <config> [extra cmake args]: build+install into $WORK/prefix-<name>
install_logger() {
    local name=$1 cfg=$2; shift 2
    local b="$WORK/b-$name" p="$WORK/prefix-$name"
    cmake -S "$SRC" -B "$b" -DCMAKE_BUILD_TYPE="$cfg" "${CMAKE_ARGS[@]}" "$@" >>"$LOG" 2>&1
    cmake --build "$b" -j4 >>"$LOG" 2>&1
    cmake --install "$b" --prefix "$p" >>"$LOG" 2>&1
}

# consume <label> <prefix> <consumer-cfg> <expected-basename-glob> [debug-define ON|OFF]
consume() {
    local label=$1 prefix=$2 cfg=$3 want=$4 dbg=${5:-OFF}
    local b="$WORK/c-$label"
    rm -rf "$b"
    cmake -S "$SMOKE" -B "$b" -DCMAKE_BUILD_TYPE="$cfg" -DCMAKE_PREFIX_PATH="$(norm "$prefix")" \
        -DSMOKE_DEFINE_DEBUG="$dbg" ${CXX:+-DCMAKE_CXX_COMPILER="$CXX"} ${GENERATOR:+-G "$GENERATOR"} >>"$LOG" 2>&1
    cmake --build "$b" >>"$LOG" 2>&1
    local linked; linked="$(resolve "$(cat "$b/linked-$cfg.txt")")"
    case "$linked" in "$(norm "$prefix")"/*) ;; *) fail "$label: linked $linked, not under $prefix";; esac
    # shellcheck disable=SC2254
    case "$(basename "$linked")" in $want) ;; *) fail "$label: linked $linked, wanted $want";; esac
    local out; out="$("$(cat "$b/exe-$cfg.txt")" 2>&1)" || fail "$label: smoke exited non-zero: $out"
    grep -q "smoke-info" <<<"$out" || fail "$label: LOG_INFO output missing"
    if [ "$dbg" = ON ]; then
        grep -q "DEBUG_DEFINED=1" <<<"$out" && grep -q "smoke-dbg" <<<"$out" || fail "$label: DEBUG consumer lost LOG_DBG"
    else
        grep -q "DEBUG_DEFINED=0" <<<"$out" && ! grep -q "smoke-dbg" <<<"$out" || fail "$label: non-DEBUG consumer shows LOG_DBG"
    fi
    pass "$label -> $(basename "$linked")"
}

# ---- T3: install tree contents (Release) ----
install_logger rel Release
P="$WORK/prefix-rel"
for h in Clock ConsoleOps FileOps LOGGER_MACROS LogHelper Logger LoggingOps; do
    [ -f "$P/include/logger/$h.hpp" ] || fail "missing header $h.hpp"
done
[ ! -e "$P/include/logger/ENV_VARS.hpp" ] || fail "ENV_VARS.hpp must not be installed"
ls "$P"/lib/liblogger.* >>"$LOG" 2>&1 2>&1 || fail "missing liblogger.*"
for f in LoggerConfig.cmake LoggerConfigVersion.cmake LoggerTargets.cmake; do
    [ -f "$P/lib/cmake/Logger/$f" ] || fail "missing $f"
done
[ -f "$P/lib/pkgconfig/logger.pc" ] || fail "missing logger.pc"
grep -q '\${pcfiledir}' "$P/lib/pkgconfig/logger.pc" || fail "logger.pc lost the literal \${pcfiledir}"
[ -f "$P/share/doc/logger/LICENSE" ] || fail "missing LICENSE"
pass "install tree"

# ---- T4/T6: single-config prefixes x consumer configs; DEBUG is the consumer's choice ----
install_logger dbg Debug
[ ! -e "$WORK/prefix-dbg/lib/pkgconfig/logger.pc" ] || fail "Debug-only prefix must not contain logger.pc"
install_logger rwdi RelWithDebInfo
install_logger msr MinSizeRel   # MinGW GCC 16+ builds the library at -O2 for this config, see CMakeLists.txt
consume rel-rel   "$P" Release          'liblogger.*'
consume rel-dbg   "$P" Debug            'liblogger.*' ON
consume rel-rwdi  "$P" RelWithDebInfo   'liblogger.*'
consume rel-rel-d "$P" Release          'liblogger.*' ON    # Release consumer that defines DEBUG
consume rel-dbg-n "$P" Debug            'liblogger.*' OFF   # Debug consumer that does not
consume dbg-dbg   "$WORK/prefix-dbg" Debug   'liblogger_d.*' ON
consume dbg-rel   "$WORK/prefix-dbg" Release 'liblogger_d.*'
consume rwdi-dbg  "$WORK/prefix-rwdi" Debug  'liblogger.*' ON
consume msr-rwdi  "$WORK/prefix-msr" RelWithDebInfo 'liblogger.*'
# combined prefix (Release + Debug installed side by side)
cmake --install "$WORK/b-dbg" --prefix "$P" >>"$LOG" 2>&1
consume both-dbg  "$P" Debug   'liblogger_d.*' ON
consume both-rel  "$P" Release 'liblogger.*'

# ---- T4: moved prefix (the extracted-archive scenario) ----
MOVED="$WORK/moved/deeper"; mkdir -p "$MOVED"; MOVED="$(cd "$MOVED" && pwd -P)/rel"
cp -R "$WORK/prefix-rwdi" "$MOVED"; rm -rf "$WORK/prefix-rwdi"
consume moved "$MOVED" Release 'liblogger.*'   # relocated RelWithDebInfo prefix, Release consumer

# ---- add_subdirectory (public <logger/...> spelling, tree-built library) ----
b="$WORK/c-subdir"
cmake -S "$SMOKE" -B "$b" -DCMAKE_BUILD_TYPE=Release -DLOGGER_SMOKE_MODE=subdir -DLOGGER_SOURCE_DIR="$SRC" \
    "${CMAKE_ARGS[@]}" >>"$LOG" 2>&1
cmake --build "$b" >>"$LOG" 2>&1
case "$(resolve "$(cat "$b/linked-Release.txt")")" in "$(norm "$WORK")"/c-subdir/*) ;; *) fail "subdir: not the tree-built library";; esac
out="$("$(cat "$b/exe-Release.txt")" 2>&1)"; grep -q smoke-info <<<"$out" || fail "subdir consumer"
pass "add_subdirectory"

# ---- install dirs that escape the prefix (or are absolute) are refused at configure time ----
for bad in ../lib lib/../../lib .. /abs/lib; do
    if cmake -S "$SRC" -B "$WORK/b-bad" "${CMAKE_ARGS[@]}" "-DCMAKE_INSTALL_LIBDIR=$bad" >"$WORK/bad.log" 2>&1; then fail "LIBDIR '$bad' must be refused"; fi
    grep -q "Logger: CMAKE_INSTALL_LIBDIR must" "$WORK/bad.log" || fail "LIBDIR '$bad' refused for the wrong reason"
done
pass "escaping and absolute install dirs are refused"

# a non-normalised but safe libdir installs to the normalised place and still works (incl. pkg-config)
install_logger denorm Release -DCMAKE_INSTALL_LIBDIR=unused/../lib -DCMAKE_INSTALL_INCLUDEDIR=unused2/../include
[ -f "$WORK/prefix-denorm/lib/liblogger.a" ] || ls "$WORK"/prefix-denorm/lib/liblogger.* >/dev/null 2>&1 || fail "denormalised libdir: library not in lib/"
[ ! -e "$WORK/prefix-denorm/unused" ] || fail "denormalised libdir created the 'unused' directory"
! grep -q 'unused' "$WORK/prefix-denorm/lib/pkgconfig/logger.pc" || fail "logger.pc kept the raw libdir"
[ -f "$WORK/prefix-denorm/include/logger/Logger.hpp" ] && [ ! -e "$WORK/prefix-denorm/unused2" ] || fail "denormalised includedir: headers not in include/"
! grep -q 'unused2' "$WORK"/prefix-denorm/lib/cmake/Logger/LoggerTargets.cmake || fail "export kept the raw include dir"
consume denorm "$WORK/prefix-denorm" Release 'liblogger.*'

# ---- unset CMAKE_BUILD_TYPE defaults to Release (single-config generators) ----
cmake -S "$SRC" -B "$WORK/b-unset" "${CMAKE_ARGS[@]}" >>"$LOG" 2>&1
cmake --build "$WORK/b-unset" >>"$LOG" 2>&1
cmake --install "$WORK/b-unset" --prefix "$WORK/prefix-unset" >>"$LOG" 2>&1
[ -f "$WORK/prefix-unset/lib/pkgconfig/logger.pc" ] || fail "unset build type lost logger.pc"
ls "$WORK"/prefix-unset/lib/liblogger.* >>"$LOG" 2>&1 2>&1 || fail "unset build type: no Release library"
pass "unset CMAKE_BUILD_TYPE"

# ---- pkg-config (also nested libdir after a move), shared runtime lookup ----
if command -v pkg-config >>"$LOG" 2>&1; then
    CXXBIN="${CXX:-c++}"
    STATIC_FLAG=""; [ "$SHARED" = 1 ] || STATIC_FLAG="--static"
    # pkg-config shell-escapes (backslash) spaces and quotes in paths; xargs undoes exactly that,
    # so the output becomes an argument vector without ever being evaluated as shell code.
    pc_words() { printf '%s' "$1" | xargs -n1 printf '%s\0'; }   # NUL-separated words
    pc_consume() {   # <label> <prefix> <pcdir-rel>
        local label=$1 prefix=$2 pcdir=$3 libdir raw
        local root; root="$(dirname "$pcdir")"          # "lib", "lib/x86_64-linux-gnu" or "." (libdir=.)
        export PKG_CONFIG_PATH="$prefix/$pcdir"
        raw="$(pkg-config --variable=libdir logger)"
        libdir="$(pc_words "$raw" | tr -d '\0')"
        [ "$(resolve "$libdir/x")" = "$(resolve "$prefix/$root/x")" ] || fail "$label: pkg-config libdir '$libdir' wrong for '$prefix'"
        local exe="$WORK/pc-$label" w; local -a args=()
        while IFS= read -r -d '' w; do args+=("$w"); done < <(pc_words "$(pkg-config --cflags --libs $STATIC_FLAG logger)")
        local -a rp=(); [ "$SHARED" = 1 ] && rp=("-Wl,-rpath,$libdir")
        "$CXXBIN" "$SMOKE/main.cpp" -o "$exe" "${args[@]}" ${rp[@]+"${rp[@]}"} || fail "$label: pkg-config build failed"
        local out; out="$("$exe" 2>&1)"; grep -q smoke-info <<<"$out" || fail "$label: pkg-config consumer"
        if [ "$SHARED" = 1 ]; then   # loader lookup without rpath
            local var=LD_LIBRARY_PATH; [ "$(uname)" = Darwin ] && var=DYLD_LIBRARY_PATH
            "$CXXBIN" "$SMOKE/main.cpp" -o "$exe-norpath" "${args[@]}" || fail "$label: norpath build"
            out="$(env "$var=$libdir" "$exe-norpath" 2>&1)"; grep -q smoke-info <<<"$out" || fail "$label: $var lookup"
        fi
        unset PKG_CONFIG_PATH
        pass "pkg-config $label"
    }
    pc_consume plain "$WORK/prefix-rel" lib/pkgconfig
    pc_consume denorm "$WORK/prefix-denorm" lib/pkgconfig
    install_logger nested Release -DCMAKE_INSTALL_LIBDIR=lib/x86_64-linux-gnu
    mkdir -p "$WORK/moved2" && mv "$WORK/prefix-nested" "$WORK/moved2/nested"
    pc_consume nested "$WORK/moved2/nested" lib/x86_64-linux-gnu/pkgconfig
    install_logger dot Release -DCMAKE_INSTALL_LIBDIR=.
    mkdir -p "$WORK/moved3" && mv "$WORK/prefix-dot" "$WORK/moved3/dot"
    pc_consume dotlibdir "$WORK/moved3/dot" pkgconfig
    install_logger spaced Release
    mkdir -p "$WORK/moved 4" && cp -R "$WORK/prefix-spaced" "$WORK/moved 4/pre fix's"
    mv "$WORK/prefix-spaced" "$WORK/moved 4/pre fix"
    pc_consume spaced "$WORK/moved 4/pre fix" lib/pkgconfig                       # space: escaped by pkg-config, parsed by xargs
    consume quoted-prefix "$WORK/moved 4/pre fix's" Release 'liblogger.*'          # apostrophe: pkgconf drops the flags, CMake route works
    install_logger slash Release "-DCMAKE_INSTALL_LIBDIR:PATH=lib/sub/"
    mkdir -p "$WORK/moved5" && mv "$WORK/prefix-slash" "$WORK/moved5/slash"
    pc_consume trailing-slash "$WORK/moved5/slash" lib/sub/pkgconfig
else
    echo "skip: pkg-config not installed"
fi
echo "ALL PACKAGE TESTS PASSED"
