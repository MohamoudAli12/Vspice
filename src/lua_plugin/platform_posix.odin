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

#+build !windows
package lua_plugin

import "core:c"
import "core:c/libc"
import "core:strings"
import "core:sys/posix"

// What the plugin asks of the system, on Linux and macOS (platform_windows.odin on Windows).
// Paths go in and out with '/' between folders.

// The real path of a file or folder (symbolic links followed), "" when it is not there.
real_path :: proc(p: string) -> string {
	if len(p) == 0 do return ""
	r := posix.realpath(strings.clone_to_cstring(p, context.temp_allocator))
	if r == nil do return ""
	defer libc.free(rawptr(r))
	return strings.clone(string(r))
}

// Whether a path is absolute.
path_is_abs :: proc(p: string) -> bool {return strings.has_prefix(p, "/")}

// The file of the library that holds addr (this plugin), "" when the system does not say.
library_file :: proc(addr: rawptr) -> string {
	info: Dl_info
	if dladdr(addr, &info) != 0 && info.dli_fname != nil do return string(info.dli_fname)
	return ""
}

foreign import libc_dl "system:c"
@(private = "file")
Dl_info :: struct {
	dli_fname: cstring,
	dli_fbase: rawptr,
	dli_sname: cstring,
	dli_saddr: rawptr,
}
@(private = "file", default_calling_convention = "c")
foreign libc_dl {
	dladdr :: proc(addr: rawptr, info: ^Dl_info) -> c.int ---
}
