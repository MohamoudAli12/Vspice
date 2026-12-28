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

# CI: the version and file names a build uses, added to $GITHUB_ENV.
#   VERSION  the tag on a release tag, $NIGHTLY for a nightly, else dev-<short commit>
#   EXE      .exe on Windows, else empty
#   PKG      vspice-VERSION-PLATFORM, the package's name (tools/package.sh)
#
#   tools/ci_names.sh PLATFORM    e.g. linux-x86_64, freebsd-x86_64
set -euo pipefail

platform=${1:?usage: tools/ci_names.sh PLATFORM}
if [[ "$GITHUB_REF" == refs/tags/* ]]; then
	version="$GITHUB_REF_NAME"
elif [[ -n "${NIGHTLY:-}" ]]; then
	version="$NIGHTLY"
else
	version="dev-${GITHUB_SHA::7}"
fi
exe=""
[[ "${RUNNER_OS:-}" == "Windows" ]] && exe=".exe"
{
	echo "VERSION=$version"
	echo "EXE=$exe"
	echo "PKG=vspice-$version-$platform"
} >>"$GITHUB_ENV"
