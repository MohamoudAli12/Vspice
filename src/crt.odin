package spicy

import "core:c/libc"

// The few C runtime functions spicy calls directly (ported from loomer, src/crt.odin).
//
// Windows: Odin's core:c/libc links the *static* C runtime (libucrt.lib), but the
// raylib.lib shipped with Odin is built against the *DLL* runtime (ucrt.lib).
// Calling anything from core:c/libc puts both in one link and MSVC fails with
// LNK2005 "already defined" errors. So on Windows these go to ucrt.lib, the same
// runtime raylib uses, and no core:c/libc procedure may be called anywhere.
// (Odin only links a foreign library when one of its procedures is called, so
// using libc types and constants is fine.)

when ODIN_OS == .Windows {
	foreign import ucrt {
		"system:ucrt.lib",
		"system:legacy_stdio_definitions.lib", // vsnprintf is inline in the UCRT headers
	}

	// the same type as core:c/libc's vsnprintf (Odin refuses two of one name that differ): on
	// Windows the va_list is passed as it is
	@(default_calling_convention = "c")
	foreign ucrt {
		@(link_name = "_time64") _crt_time :: proc(timer: ^libc.time_t) -> libc.time_t ---
		@(link_name = "_localtime64") _crt_localtime :: proc(timer: ^libc.time_t) -> ^libc.tm ---
		@(link_name = "vsnprintf") _crt_vsnprintf :: proc(s: [^]libc.char, n: libc.size_t, format: cstring, arg: libc.va_list) -> libc.int ---
	}

	crt_time :: proc "contextless" () -> libc.time_t {return _crt_time(nil)}
	crt_localtime :: proc "contextless" (t: ^libc.time_t) -> ^libc.tm {return _crt_localtime(t)}
	crt_vsnprintf :: proc "contextless" (buf: []u8, format: cstring, args: ^libc.va_list) -> int {
		return int(_crt_vsnprintf(raw_data(buf), len(buf), format, args^))
	}
} else {
	crt_time :: proc "contextless" () -> libc.time_t {return libc.time(nil)}
	crt_localtime :: proc "contextless" (t: ^libc.time_t) -> ^libc.tm {return libc.localtime(t)}
	crt_vsnprintf :: proc "contextless" (buf: []u8, format: cstring, args: ^libc.va_list) -> int {
		return int(libc.vsnprintf(raw_data(buf), len(buf), format, args))
	}
}

// A va_list a C function hands an Odin callback, as crt_vsnprintf takes it (as core:c/libc's
// v* procedures do: a pointer to the va_list). The callback's ^va_list parameter holds what C
// passed: on x86-64 (not Windows) a pointer to it and on arm64 Linux a pointer to a copy, as
// crt_vsnprintf takes it; where C passes the va_list itself (a char* on Windows and Apple's
// arm64), that value, which crt_vsnprintf takes from a variable.
crt_va_list :: #force_inline proc "contextless" (from_c: ^libc.va_list, v: ^libc.va_list) -> ^libc.va_list {
	when !(ODIN_ARCH == .amd64 && ODIN_OS != .Windows) && size_of(libc.va_list) == size_of(rawptr) {
		v^ = transmute(libc.va_list)from_c
		return v
	} else {
		return from_c
	}
}
