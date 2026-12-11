#!/usr/bin/env bash
# Vspice
# Copyright (C) 2026 Mohamoud Ali
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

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
