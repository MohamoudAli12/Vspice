#!/usr/bin/env bash
# Packages a built Vspice for a release: dist/NAME.zip on Windows, dist/NAME.tar.gz
# elsewhere, holding the binary, README.md and examples/ (symbols, models and default
# settings are built into the binary). CI runs it on every platform.
#
#   tools/package.sh NAME [BINARY]    BINARY defaults to vspice (vspice.exe on Windows)
set -euo pipefail
cd "$(dirname "$0")/.."

name=${1:?usage: tools/package.sh NAME [BINARY]}
windows=
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) windows=yes ;; esac
bin=${2:-vspice${windows:+.exe}}

mkdir -p "dist/$name"
cp "$bin" README.md "dist/$name/"
cp -r examples "dist/$name/"
cd dist
if [ -n "$windows" ]; then
	7z a -tzip "$name.zip" "$name" >/dev/null
else
	tar -czf "$name.tar.gz" "$name"
fi
rm -r "$name"
ls -l
