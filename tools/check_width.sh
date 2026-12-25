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

# The source's lines are at most 120 columns, a tab counted as 4: lists the longer ones, and
# fails when there are any (make vet).
#
#   tools/check_width.sh [file…]     the project's own code, scripts and documents by default
#
# Not checked: Markdown tables (a row is one line) and, in the test scripts, the lines of
# schematics written out as they are (" :texts [...", "SYMATTR ..."). Left out: models/ (Vspice
# compares its text with the copies in schematics), .edn files, tests/spice_cases.txt and Lua's
# own source.
set -u
max=120
if [ $# = 0 ]; then
	cd "$(dirname "$0")/.." || exit 1
	set -- Makefile ./*.md docs/*.md .github/workflows/*.yml src/*.odin src/lua_plugin/*.odin \
		src/lua_plugin/*/*.odin src/lua_plugin/*.c tests/*.odin tests/*.sh tools/*.sh tools/*.py
fi

# The long lines of a file. Characters, not bytes, in any awk: UTF-8's continuation bytes are
# taken out first (and Windows' \r).
long_lines() {
	LC_ALL=C tr -d '\200-\277\r' <"$1" | LC_ALL=C expand -t 4 | LC_ALL=C awk -v f="${1#./}" -v max="$max" '
		f ~ /\.md$/ && /^ *\|/ { next }
		f ~ /^tests\/.*\.sh$/ && /^( :[a-z]+ |SYMATTR )/ { next }
		length($0) > max { print f ":" NR ": " length($0) " columns" }'
}

long=$(for f in "$@"; do
	if [ -r "$f" ]; then long_lines "$f"; else echo "$f: cannot read it"; fi
done)
[ -z "$long" ] && exit 0
printf '%s\n' "$long" "check_width: lines are at most $max columns" >&2
exit 1
