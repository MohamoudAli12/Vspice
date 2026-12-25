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

package vspice_tests

import "core:strconv"
import "core:strings"
import "core:testing"
import C "../src"

// The PDF writer: text widths of its fonts, wrapping in them, and a file whose cross-reference
// table points at its objects.
@(test)
pdf_writer :: proc(t: ^testing.T) {
	// Courier: 600/1000 em a character; a text size is 0.859 em
	testing.expect(t, abs(C.pdf_text_w("Hello", 10, .Mono) - 5 * 0.6 * 10 * 0.859) < 1e-3)
	testing.expect(t, C.pdf_text_w("W", 10, .Sans) > C.pdf_text_w("i", 10, .Sans))

	pg := C.pdf_page_new(595, 842)
	C.pdf_out = pg
	defer C.pdf_out = nil
	// words wrap between them; a mono text anywhere, its indent kept
	w := C.text_w("aaa bbb", 10) + 0.5
	lines := C.wrap_text("aaa bbb ccc", w, 10)
	testing.expectf(t, len(lines) == 2 && lines[0] == "aaa bbb" && lines[1] == "ccc", "wrapped: %v", lines)
	m := C.wrap_text("  abcdef", C.mono_w("abcd", 10) + 0.1, 10, true)
	testing.expectf(t, len(m) == 2 && m[0] == "  ab" && m[1] == "cdef", "mono: %v", m)
	// a word longer than the line is cut where it fills it
	long := C.wrap_text("abcdefghij", C.text_w("abcd", 10) + 0.1, 10)
	testing.expectf(
		t, len(long) >= 2 && strings.concatenate(long, context.temp_allocator) == "abcdefghij", "long word: %v", long,
	)

	C.draw_text("µs (Ω)", 40, 40, {0, 0, 0, 255}, 10)
	C.fill({10, 10, 20, 20}, {255, 0, 0, 128})
	C.pdf_finish_page(pg)
	data := string(C.pdf_write({pg}, "test", ""))
	testing.expect(t, strings.has_prefix(data, "%PDF-1.4"))
	testing.expect(t, strings.has_suffix(data, "%%EOF\n"))
	testing.expect(t, strings.contains(data, "/GA502"), "half-transparent fill: an ExtGState")
	// every entry of the cross-reference table starts its object
	start, _ := strconv.parse_int(
		strings.trim_space(data[strings.last_index(data, "startxref") + 9:strings.last_index(data, "%%EOF")]),
	)
	xref := data[start:]
	testing.expect(t, strings.has_prefix(xref, "xref\n"))
	n := 0
	for l, i in strings.split_lines(xref[5:strings.index(xref, "trailer")], context.temp_allocator) {
		if i == 0 || len(l) < 18 || strings.has_suffix(strings.trim_space(l), "f") do continue
		off, _ := strconv.parse_int(l[:10])
		testing.expectf(
			t,
			strings.has_prefix(
				data[off:], C.tcat(strconv.itoa(make([]u8, 20, context.temp_allocator), n + 1), " 0 obj"),
			),
			"object %d at %d", n + 1, off,
		)
		n += 1
	}
	testing.expect(t, n == 9, "seven objects and a page with its content")
}
