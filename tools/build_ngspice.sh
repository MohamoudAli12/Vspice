#!/usr/bin/env bash
# CI: builds ngspice from its source release and installs it into PREFIX, for the
# command-line tests where the system's ngspice is missing or too old (Lua blocks need
# 44 or later, which loads OSDI 0.4). Linux and the BSDs; needs curl, bison, flex, a C
# compiler and make (gmake when there is one).
#
#   tools/build_ngspice.sh VERSION SHA256 PREFIX
set -euo pipefail

version=${1:?usage: tools/build_ngspice.sh VERSION SHA256 PREFIX}
sum=${2:?usage: tools/build_ngspice.sh VERSION SHA256 PREFIX}
prefix=${3:?usage: tools/build_ngspice.sh VERSION SHA256 PREFIX}

# the BSDs have no sha256sum or nproc
sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
	else openssl dgst -sha256 -r "$1" | cut -d' ' -f1; fi
}
jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)
make=make
command -v gmake >/dev/null 2>&1 && make=gmake

work=$(mktemp -d)
cd "$work"
curl -fsSL -o ngspice.tar.gz "https://sourceforge.net/projects/ngspice/files/ng-spice-rework/$version/ngspice-$version.tar.gz/download"
got=$(sha256_of ngspice.tar.gz)
if [ "$got" != "$sum" ]; then
	echo "build_ngspice: ngspice-$version.tar.gz has SHA-256 $got, expected $sum" >&2
	exit 1
fi
tar xzf ngspice.tar.gz
cd "ngspice-$version"
./configure --prefix="$prefix" --with-x=no --with-readline=no --disable-debug >configure.log ||
	{ tail -40 configure.log; exit 1; }
$make -j"$jobs" >make.log 2>&1 || { tail -40 make.log; exit 1; }
$make install >/dev/null
"$prefix/bin/ngspice" --version | head -2
