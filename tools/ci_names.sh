#!/usr/bin/env bash
# CI: the version and file names a build uses, added to $GITHUB_ENV.
#   VERSION  the tag on a release tag, else dev-<short commit>
#   EXE      .exe on Windows, else empty
#   PKG      vspice-VERSION-PLATFORM, the package's name (tools/package.sh)
#
#   tools/ci_names.sh PLATFORM    e.g. linux-x86_64, freebsd-x86_64
set -euo pipefail

platform=${1:?usage: tools/ci_names.sh PLATFORM}
if [[ "$GITHUB_REF" == refs/tags/* ]]; then
	version="$GITHUB_REF_NAME"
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
