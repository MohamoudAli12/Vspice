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

# Builds the Lua blocks' plugin, build/vspice_lua.osdi: the OSDI library that ngspice and VACASK
# load (src/lua_plugin) with Lua (src/lua_plugin/lua-5.4.9) compiled in, which Vspice embeds.
# make runs it, and so does CI on each platform.
#
#   tools/build_plugin.sh             for this computer (macOS: both chips, one universal file)
#   tools/build_plugin.sh TARGET …    linux_amd64 linux_arm64 darwin_arm64 darwin_amd64 windows_amd64
#                                     freebsd_amd64 freebsd_arm64 openbsd_amd64 netbsd_amd64 netbsd_arm64
#
# Linux, the BSDs, macOS: clang and ar. Windows: MSVC's cl and lib on PATH (a Developer prompt, or
# ilammy/msvc-dev-cmd in CI), from Git Bash.
set -euo pipefail
[ -z "${VERBOSE:-}" ] || set -x # each command shown (make install, make VERBOSE=1)
cd "$(dirname "$0")/.."

LUA=src/lua_plugin/lua-5.4.9/src
OUT=build/vspice_lua.osdi
MACOS_MIN=11.0
# Lua's own build defines, as its Makefile's per platform
LUA_DEFS="-DLUA_COMPAT_5_3"

if [ $# -eq 0 ]; then
	case "$(uname -s)" in
	Linux | FreeBSD | OpenBSD | NetBSD)
		os=$(uname -s | tr '[:upper:]' '[:lower:]')
		case "$(uname -m)" in
		x86_64 | amd64) set -- "${os}_amd64" ;;
		aarch64 | arm64 | evbarm) set -- "${os}_arm64" ;;
		*) echo "build_plugin: no target for $(uname -m)" >&2; exit 1 ;;
		esac ;;
	Darwin) set -- darwin_arm64 darwin_amd64 ;;
	MINGW* | MSYS* | CYGWIN*) set -- windows_amd64 ;;
	*) echo "build_plugin: no target for $(uname -s)" >&2; exit 1 ;;
	esac
fi

# Lua's library files: its .c files but lua.c and luac.c (its own programs)
lua_sources() {
	for f in "$LUA"/*.c; do
		case "$(basename "$f")" in lua.c | luac.c) ;; *) echo "$f" ;; esac
	done
}

built=()
for target in "$@"; do
	os=${target%_*}
	dir=build/plugin/$target
	mkdir -p "$dir/lua" build/lua
	echo "build_plugin: $target"
	case $os in
	linux | freebsd | openbsd | netbsd | darwin)
		cflags="-O2 -fPIC $LUA_DEFS"
		if [ "$os" != darwin ]; then
			# POSIX with dlopen: what Lua's Makefile gives Linux and the BSDs
			cflags="$cflags -DLUA_USE_LINUX"
		else
			arch=arm64
			[ "$target" = darwin_amd64 ] && arch=x86_64
			cflags="$cflags -DLUA_USE_MACOSX -arch $arch -mmacosx-version-min=$MACOS_MIN"
		fi
		objs=()
		for f in $(lua_sources); do
			o="$dir/lua/$(basename "${f%.c}").o"
			clang $cflags -c "$f" -o "$o" &
			objs+=("$o")
		done
		wait
		rm -f "$dir/liblua.a"
		ar rcs "$dir/liblua.a" "${objs[@]}"
		# the binding (src/lua_plugin/lua) links build/lua/liblua.a: this target's
		cp "$dir/liblua.a" build/lua/liblua.a
		odinflags=()
		[ "$os" = darwin ] && odinflags+=("-minimum-os-version:$MACOS_MIN")
		# OpenBSD's loader cannot dlopen a library with thread-local storage (its own clang
		# emulates it); Odin's runtime and core have some, which become plain globals here.
		# The plugin keeps no threads of its own, and is called from one thread at a time
		[ "$os" = openbsd ] && odinflags+=("-no-thread-local")
		# Odin's object file is what counts: its own link (which loses the start-up, see
		# start.c) may also fail, and is redone below
		rm -f "$dir"/vspice_lua_odin*.o
		odin build src/lua_plugin -build-mode:shared -use-single-module -keep-temp-files -o:speed \
			-target:"$target" "${odinflags[@]}" -out:"$dir/vspice_lua_odin.osdi" ||
			echo "build_plugin: odin's own link failed; linking its object file here"
		obj=$(ls "$dir"/vspice_lua_odin*.o 2>/dev/null | head -1)
		[ -n "$obj" ] || { echo "build_plugin: odin wrote no object file" >&2; exit 1; }
		clang $([ "$os" = darwin ] && echo "-arch $arch -mmacosx-version-min=$MACOS_MIN") -fPIC -c \
			src/lua_plugin/start.c -o "$dir/start.o"
		if [ "$os" != darwin ]; then
			clang -shared -o "$dir/vspice_lua.osdi" "$obj" "$dir/start.o" "$dir/liblua.a" -Wl,-z,now -lm -lc
		else
			clang -dynamiclib -arch "$arch" -mmacosx-version-min=$MACOS_MIN -o "$dir/vspice_lua.osdi" "$obj" \
				"$dir/start.o" "$dir/liblua.a"
		fi
		;;
	windows)
		objs=()
		for f in $(lua_sources); do
			o="$dir/lua/$(basename "${f%.c}").obj"
			# dashes, not slashes: Git Bash would take /c for a path. -MT: the static C
			# runtime, which Odin's libc links (libucrt.lib)
			cl -nologo -c -O2 -MT $LUA_DEFS -DLUA_USE_WINDOWS -D_CRT_SECURE_NO_WARNINGS "$f" -Fo"$o" >"$o.log" ||
				{ cat "$o.log"; exit 1; }
			objs+=("$o")
		done
		lib -nologo -OUT:"$dir/lua.lib" "${objs[@]}"
		cp "$dir/lua.lib" build/lua/lua.lib
		# Odin's link is the final one here: its DllMain starts the runtime
		odin build src/lua_plugin -build-mode:shared -use-single-module -o:speed \
			-target:"$target" -out:"$dir/vspice_lua.dll"
		cp "$dir/vspice_lua.dll" "$dir/vspice_lua.osdi"
		;;
	*) echo "build_plugin: unknown target $target" >&2; exit 1 ;;
	esac
	built+=("$dir/vspice_lua.osdi")
done

if [ ${#built[@]} -gt 1 ]; then
	lipo -create -output "$OUT" "${built[@]}"
else
	cp "${built[0]}" "$OUT"
fi
echo "build_plugin: $OUT"
