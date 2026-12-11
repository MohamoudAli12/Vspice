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
