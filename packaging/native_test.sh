#!/usr/bin/env bash
# T10: build a native static dev package in one container, install it into a CLEAN container
# of the same image and use it with no CMAKE_PREFIX_PATH / PKG_CONFIG_PATH.
# usage: native_test.sh <logger-source-dir> <out-dir> <image>     e.g. ubuntu:24.04 | fedora:latest
# Needs docker. Uses <out-dir>/logger-native (created and wiped by this script only).
set -euo pipefail

SRC="$(cd "$1" && pwd -P)"; IMAGE="$3"
PARENT="$2"; mkdir -p "$PARENT"; OUT="$(cd "$PARENT" && pwd -P)/logger-native"
if [ -e "$OUT" ] && [ ! -f "$OUT/.logger-test-dir" ]; then echo "refusing to reuse $OUT" >&2; exit 2; fi
rm -rf "$OUT"; mkdir -p "$OUT"; touch "$OUT/.logger-test-dir"

case "$IMAGE" in
    ubuntu*|debian*) FAMILY=deb
        TOOLS='export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq g++ cmake make pkg-config rpm >/dev/null' ;;
    fedora*)         FAMILY=rpm
        TOOLS='dnf install -y -q gcc-c++ cmake make pkgconf-pkg-config rpm-build >/dev/null' ;;
    *) echo "unsupported image $IMAGE" >&2; exit 2 ;;
esac

echo "== build $FAMILY in $IMAGE"
docker run --rm -v "$SRC":/src:ro -v "$OUT":/out "$IMAGE" bash -euo pipefail -c "
    $TOOLS
    cmake -S /src -B /tmp/b -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DLOGGER_NATIVE_PACKAGE=ON -DLOGGER_WARNINGS_AS_ERRORS=ON >/dev/null
    cmake --build /tmp/b -j4 >/dev/null
    (cd /tmp/b && cpack -G $(echo $FAMILY | tr a-z A-Z) >/dev/null)
    cp /tmp/b/*.$FAMILY /out/
    g++ --version | head -1 > /out/compiler.txt
"
PKG="$(ls "$OUT"/*."$FAMILY")"; echo "built: $(basename "$PKG")  ($(cat "$OUT/compiler.txt"))"

echo "== install + use in a clean $IMAGE"
if [ "$FAMILY" = deb ]; then
    INSTALL='export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq /out/'"$(basename "$PKG")"' >/dev/null && '"$TOOLS"
    LIST='dpkg -L logger-dev'
else
    INSTALL='dnf install -y -q /out/'"$(basename "$PKG")"' >/dev/null && '"$TOOLS"
    LIST='rpm -ql logger-devel'
fi
docker run --rm -v "$OUT":/out:ro -v "$SRC/packaging":/smoke:ro "$IMAGE" bash -euo pipefail -c "
    $INSTALL
    echo \"compiler in clean image: \$(g++ --version | head -1)\"
    [ \"\$(g++ --version | head -1)\" = \"\$(cat /out/compiler.txt)\" ] || { echo 'FAIL: compiler differs between build and clean image'; exit 1; }
    files=\$($LIST)
    echo \"\$files\" | grep -q '^/usr/include/logger/Logger.hpp\$' || { echo 'FAIL: header not under /usr/include/logger'; exit 1; }
    echo \"\$files\" | grep -Eq '^/usr/lib(64|/[a-z0-9_-]+-linux-gnu)?/liblogger\.a\$' || { echo 'FAIL: liblogger.a not in the distro libdir'; echo \"\$files\"; exit 1; }
    echo \"\$files\" | grep -q '/pkgconfig/logger.pc\$' || { echo 'FAIL: logger.pc missing'; exit 1; }
    ! echo \"\$files\" | grep -q '^/usr/local' || { echo 'FAIL: package installs under /usr/local'; exit 1; }
    ! echo \"\$files\" | grep -q 'ENV_VARS.hpp' || { echo 'FAIL: ENV_VARS.hpp shipped'; exit 1; }
    unset CMAKE_PREFIX_PATH PKG_CONFIG_PATH
    cmake -S /smoke -B /tmp/c -DCMAKE_BUILD_TYPE=Release >/dev/null
    cmake --build /tmp/c >/dev/null
    linked=\$(cat /tmp/c/linked-Release.txt); case \"\$linked\" in /usr/*) ;; *) echo \"FAIL: linked \$linked\"; exit 1;; esac
    \$(cat /tmp/c/exe-Release.txt) | grep -q DEBUG_DEFINED=0
    g++ /smoke/main.cpp -o /tmp/pc \$(pkg-config --cflags --libs logger)
    /tmp/pc | grep -q DEBUG_DEFINED=0
    echo 'clean-image consumers (find_package + pkg-config) OK'
"
echo "NATIVE $FAMILY TEST PASSED ($IMAGE)"
