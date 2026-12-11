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
