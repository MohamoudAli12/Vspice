#!/bin/sh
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
