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

# CI: builds ngspice from its source release and installs it into PREFIX, for the
# command-line tests where the system's ngspice is missing or too old (Lua blocks need
# 44 or later, which loads OSDI 0.4). Linux and the BSDs; needs curl, bison, flex, a C
# compiler and make (gmake when there is one).
#
#   tools/build_ngspice.sh VERSION SHA256 PREFIX
set -euo pipefail
. "$(dirname "$0")/lib.sh"

usage="usage: tools/build_ngspice.sh VERSION SHA256 PREFIX"
version=${1:?$usage}
sum=${2:?$usage}
prefix=${3:?$usage}
make=$(gnu_make)

tools=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
cd "$work"
# its link asks for -ldl, which NetBSD has not (dlopen is in its libc): an empty one
if ! ls /usr/lib/libdl.* >/dev/null 2>&1; then
	"$tools/libdl_stub.sh" "$work/stub"
	export LDFLAGS="${LDFLAGS:-} -L$work/stub"
fi
fetch "https://sourceforge.net/projects/ngspice/files/ng-spice-rework/$version/ngspice-$version.tar.gz/download" \
	"$sum" ngspice.tar.gz
tar xzf ngspice.tar.gz
cd "ngspice-$version"
# no OpenMP: OpenBSD's clang takes -fopenmp but the system has no omp.h, and the tests'
# circuits are too small to gain from it
./configure --prefix="$prefix" --with-x=no --with-readline=no --disable-debug --disable-openmp >configure.log ||
	{ tail -40 configure.log; exit 1; }
$make -j"$(cpu_count)" >make.log 2>&1 || { tail -40 make.log; exit 1; }
$make install >/dev/null
"$prefix/bin/ngspice" --version | head -2
