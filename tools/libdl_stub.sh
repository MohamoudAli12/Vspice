#!/bin/sh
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

# Writes an empty DIR/libdl.a, for systems whose dlopen is in libc and that have no libdl
# (NetBSD) when a program's link asks for -ldl anyway: Odin's core:sys/posix (the
# Makefile) and ngspice's own (tools/build_ngspice.sh). Link with -LDIR.
#
#   tools/libdl_stub.sh DIR
set -eu
dir=${1:?usage: tools/libdl_stub.sh DIR}
mkdir -p "$dir"
echo 'static int vspice_no_libdl;' | cc -x c -c -o "$dir/no_libdl.o" -
ar rcs "$dir/libdl.a" "$dir/no_libdl.o"
