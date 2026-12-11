#+build !windows
package vspice

import "core:c/libc"
import "core:sys/posix"

// The few C runtime functions Vspice calls directly, on Linux, macOS and the BSDs
// (crt_windows.odin says why Windows needs its own).

crt_time :: proc "contextless" () -> libc.time_t {return libc.time(nil)}

// The local time of t, in result (the caller's, so safe from any thread); false when
// there is none. localtime_r rather than localtime: Odin links it by each system's real
// name, while its core:c/libc misspells NetBSD's 64-bit localtime ("__localtime50" for
// the libc's "__locatime50", sic).
crt_localtime :: proc "contextless" (t: ^libc.time_t, result: ^libc.tm) -> bool {return posix.localtime_r(t, result) != nil}

crt_vsnprintf :: proc "contextless" (buf: []u8, format: cstring, args: ^libc.va_list) -> int {
	return int(libc.vsnprintf(raw_data(buf), len(buf), format, args))
}
