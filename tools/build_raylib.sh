#!/usr/bin/env bash
# Builds raylib from its source release into OUTDIR/libraylib.a: static, with its own GLFW
# compiled in (X11), as the library Odin ships for Linux, macOS and Windows. The Makefile
# runs it on FreeBSD, OpenBSD and NetBSD, for which Odin ships none: the systems' raylib
# packages are another version than Odin's binding, and keep GLFW to themselves, which
# Vspice calls too (src/idle.odin, src/popout.odin).
# Needs curl, clang, GNU make and the X11 headers.
#
#   tools/build_raylib.sh VERSION SHA256 OUTDIR
set -euo pipefail
. "$(dirname "$0")/lib.sh"

usage="usage: tools/build_raylib.sh VERSION SHA256 OUTDIR"
version=${1:?$usage}
sum=${2:?$usage}
out=${3:?$usage}
make=$(gnu_make)
mkdir -p "$out"
out=$(cd "$out" && pwd)

work=$(mktemp -d)
cd "$work"
fetch "https://github.com/raysan5/raylib/archive/refs/tags/$version.tar.gz" "$sum" raylib.tar.gz
tar xzf raylib.tar.gz
cd "raylib-$version/src"
# -fPIC: Odin links a position-independent program. OpenBSD keeps the X11 headers in
# /usr/X11R6 (raylib's Makefile looks in the other BSDs' folders itself)
$make -j"$(cpu_count)" PLATFORM=PLATFORM_DESKTOP RAYLIB_LIBTYPE=STATIC \
	CUSTOM_CFLAGS="-fPIC -I/usr/X11R6/include" >make.log 2>&1 || { tail -40 make.log; exit 1; }
cp libraylib.a "$out/libraylib.a"
echo "build_raylib: $out/libraylib.a (raylib $version)"
