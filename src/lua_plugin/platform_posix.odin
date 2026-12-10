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
