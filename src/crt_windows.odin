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

package vspice

import "core:c/libc"

// The few C runtime functions Vspice calls directly (ported from loomer, src/crt.odin):
// here for Windows, in crt_other.odin for the other systems.
//
// Windows: Odin's core:c/libc links the *static* C runtime (libucrt.lib), but the
// raylib.lib shipped with Odin is built against the *DLL* runtime (ucrt.lib).
// Calling anything from core:c/libc puts both in one link and MSVC fails with
// LNK2005 "already defined" errors. So on Windows these go to ucrt.lib, the same
// runtime raylib uses, and no core:c/libc procedure may be called anywhere.
// (Odin only links a foreign library when one of its procedures is called, so
// using libc types and constants is fine.)

foreign import ucrt {
	"system:ucrt.lib",
	"system:legacy_stdio_definitions.lib", // vsnprintf is inline in the UCRT headers
}

@(default_calling_convention = "c", private = "file")
foreign ucrt {
	@(link_name = "_time64") _crt_time :: proc(timer: ^libc.time_t) -> libc.time_t ---
	@(link_name = "_localtime64_s") _crt_localtime :: proc(result: ^libc.tm, timer: ^libc.time_t) -> i32 --- // errno_t
	@(link_name = "vsnprintf") _crt_vsnprintf :: proc(s: [^]u8, n: uint, format: cstring, arg: ^libc.va_list) -> i32 --- // size_t, int
}

crt_time :: proc "contextless" () -> libc.time_t {return _crt_time(nil)}

// The local time of t, in result (the caller's, so safe from any thread); false when
// there is none.
crt_localtime :: proc "contextless" (t: ^libc.time_t, result: ^libc.tm) -> bool {return _crt_localtime(result, t) == 0}

crt_vsnprintf :: proc "contextless" (buf: []u8, format: cstring, args: ^libc.va_list) -> int {
	return int(_crt_vsnprintf(raw_data(buf), uint(len(buf)), format, args))
}
