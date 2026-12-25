// Vspice
// Copyright (C) 2026 Mohamoud Ali
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

package lua_plugin

import "core:strings"
import win "core:sys/windows"

// What the plugin asks of the system, on Windows (platform_posix.odin elsewhere). Paths go in
// and out with '/' between folders ("C:/Users/…"), which Windows also reads, so the sandbox
// compares and joins them as on the other systems.

// The real path of a file or folder (symbolic links and junctions followed), "" when it is
// not there.
real_path :: proc(p: string) -> string {
	if len(p) == 0 do return ""
	h := win.CreateFileW(
		win.utf8_to_wstring(p), 0, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil,
		win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil,
	)
	if h == win.INVALID_HANDLE_VALUE do return ""
	defer win.CloseHandle(h)
	buf: [1024]u16
	n := win.GetFinalPathNameByHandleW(h, cstring16(&buf[0]), u32(len(buf)), 0)
	if n == 0 || int(n) >= len(buf) do return ""
	s, err := win.wstring_to_utf8(cstring16(&buf[0]), int(n), context.temp_allocator)
	if err != nil do return ""
	// "\\?\C:\x" → "C:/x"; "\\?\UNC\server\share" → "//server/share"
	if strings.has_prefix(s, `\\?\UNC\`) do s = strings.concatenate({`\\`, s[8:]}, context.temp_allocator)
	else if strings.has_prefix(s, `\\?\`) do s = s[4:]
	return strings.clone(slashes(s)) // the caller's, as on the other systems
}

// Whether a path is absolute: "C:\x", "C:/x", "\\server\share" or "/x".
path_is_abs :: proc(p: string) -> bool {
	if len(p) >= 3 && p[1] == ':' && (p[2] == '/' || p[2] == '\\') do return true
	return strings.has_prefix(p, "/") || strings.has_prefix(p, `\`)
}

// The file of the library that holds addr (this plugin), "" when the system does not say.
library_file :: proc(addr: rawptr) -> string {
	m: win.HMODULE
	if !GetModuleHandleExW(
		GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, addr, &m,
	) {
		return ""
	}
	buf: [1024]u16
	n := win.GetModuleFileNameW(m, &buf[0], u32(len(buf)))
	if n == 0 || int(n) >= len(buf) do return ""
	s, err := win.wstring_to_utf8(cstring16(&buf[0]), int(n), context.temp_allocator)
	return slashes(s) if err == nil else ""
}

@(private = "file")
slashes :: proc(s: string) -> string {
	r, _ := strings.replace_all(s, `\`, "/")
	return r
}

@(private = "file")
GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT :: 0x2
@(private = "file")
GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS :: 0x4

foreign import kernel32 "system:Kernel32.lib"
@(private = "file", default_calling_convention = "system")
foreign kernel32 {
	GetModuleHandleExW :: proc(dwFlags: win.DWORD, lpModuleName: rawptr, phModule: ^win.HMODULE) -> win.BOOL ---
}
