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

import "core:os"
import "core:strings"
import "core:testing"
import C "../src"

// A message far bigger than a pipe holds is queued at once, nobody reading yet (a blocking write
// would hang here), and arrives whole, in order, once the other side reads.
@(test)
link_writer_never_blocks :: proc(t: ^testing.T) {
	r, w, err := os.pipe()
	testing.expect(t, err == nil)
	lw := C.link_writer_start(w)
	big := strings.repeat("x", 1 << 20, context.temp_allocator)
	testing.expect(t, C.link_send(lw, "open", big))
	testing.expect(t, C.link_send(lw, "trace", "V(out)"))
	rd: C.Link_Reader
	got := make([dynamic]string, context.temp_allocator)
	for len(got) < 2 {
		testing.expect(t, C.link_read(&rd, r))
		for {
			name, payload, ok := C.link_next(&rd)
			if !ok do break
			append(&got, name)
			if name == "open" do testing.expect_value(t, len(payload), 1 << 20)
			if name == "trace" do testing.expect_value(t, payload, "V(out)")
		}
	}
	testing.expect_value(t, got[0], "open")
	testing.expect_value(t, got[1], "trace")
	C.link_writer_free(lw) // closes the pipe
	os.close(r)
	delete(rd.buf)
}
