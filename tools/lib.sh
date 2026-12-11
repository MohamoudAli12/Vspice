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

# Shared helpers for the scripts in tools/ that build a library or program from its
# source release (build_ngspice.sh, build_raylib.sh). Source it, don't run it:
#   . "$(dirname "$0")/lib.sh"
# Works on Linux, macOS and the BSDs (which have no sha256sum or nproc).

# The SHA-256 of a file, in hex.
sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
	else openssl dgst -sha256 -r "$1" | cut -d' ' -f1; fi
}

# The number of processors, for make -j.
cpu_count() {
	getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2
}

# GNU make: gmake where make is another one (the BSDs).
gnu_make() {
	if command -v gmake >/dev/null 2>&1; then echo gmake; else echo make; fi
}

# fetch URL SHA256 FILE: downloads URL to FILE and stops the script unless its SHA-256
# is the one given.
fetch() {
	curl -fsSL -o "$3" "$1"
	local got
	got=$(sha256_of "$3")
	if [ "$got" != "$2" ]; then
		echo "$(basename "$0"): $1 has SHA-256 $got, expected $2" >&2
		exit 1
	fi
}
