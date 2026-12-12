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

import "core:strings"
import "core:testing"
import C "../src"

// The waveform tabs (wave_tabs.odin) and deleting a pane.

@(private = "file")
tab_doc :: proc() -> ^C.Doc {
	d := new(C.Doc)
	C.wave_init(&d.wave)
	return d
}

@(private = "file")
tab_doc_free :: proc(d: ^C.Doc) {
	C.wave_free(&d.wave)
	C.wave_tabs_free(d)
	free(d)
}

@(test)
wave_tabs_probe_into_shown_and_round_trip :: proc(t: ^testing.T) {
	d := tab_doc()
	defer tab_doc_free(d)
	C.wave_add_trace(&d.wave, "V(out)", false)
	C.wave_add_trace(&d.wave, "I(R1)", true)
	C.wave_tab_new(d)
	testing.expect_value(t, C.wave_tab_count(d), 2)
	testing.expect_value(t, d.wave_tab, 1)
	testing.expect_value(t, C.wave_trace_count(&d.wave), 0) // a new tab is empty
	C.wave_add_trace(&d.wave, "V(in)", false) // what a probe does: into the shown tab
	C.wave_tab_show(d, 0)
	testing.expect_value(t, len(d.wave.panes), 2)
	testing.expect_value(t, d.wave.panes[1].traces[0].expr, "I(R1)")
	C.wave_tab_show(d, 1)
	testing.expect_value(t, d.wave.panes[0].traces[0].expr, "V(in)")

	text := strings.clone(C.doc_waves_save(d), context.temp_allocator)
	testing.expect(t, strings.has_prefix(text, "{:tabs ["), text)
	e := tab_doc()
	defer tab_doc_free(e)
	C.doc_waves_load(e, text)
	testing.expect_value(t, C.wave_tab_count(e), 2)
	testing.expect_value(t, e.wave_tab, 1)
	testing.expect_value(t, e.wave.panes[0].traces[0].expr, "V(in)")
	testing.expect_value(t, len(e.wave_tabs[0].view.panes), 2)
	testing.expect_value(t, e.wave_tabs[1].name, "Plot 2")
	testing.expect_value(t, C.doc_waves_save(e), text)
}

@(test)
wave_tabs_close_and_old_setups :: proc(t: ^testing.T) {
	d := tab_doc()
	defer tab_doc_free(d)
	C.wave_add_trace(&d.wave, "V(out)", false)
	C.wave_tab_new(d)
	C.wave_add_trace(&d.wave, "V(in)", false)
	// closing the shown tab shows the other; one tab left: saved as before tabs
	C.wave_tab_close(d, 1)
	testing.expect_value(t, C.wave_tab_count(d), 1)
	testing.expect_value(t, d.wave.panes[0].traces[0].expr, "V(out)")
	testing.expect(t, strings.has_prefix(C.doc_waves_save(d), "{:plot"), C.doc_waves_save(d))
	// the last one, as the last schematic: an empty Plot 1 in its place
	C.wave_tab_close(d, 0)
	testing.expect_value(t, C.wave_tab_count(d), 1)
	testing.expect_value(t, C.wave_trace_count(&d.wave), 0)
	// a schematic saved before tabs: one tab
	C.doc_waves_load(d, `{:plot "tran" :panes [["V(a)" "V(b)"] ["I(R1)"]]}`)
	testing.expect_value(t, len(d.wave_tabs), 0)
	testing.expect_value(t, len(d.wave.panes), 2)
}

@(test)
wave_delete_pane_fixes_markers_and_cursors :: proc(t: ^testing.T) {
	d := tab_doc()
	defer tab_doc_free(d)
	w := &d.wave
	C.wave_add_trace(w, "V(a)", false)
	C.wave_add_trace(w, "V(b)", true)
	C.wave_add_trace(w, "V(c)", true)
	append(&w.markers, C.Marker{pane = 1, trace = 0}, C.Marker{pane = 2, trace = 0})
	w.cursors[0] = {on = true, pane = 2, trace = 0}
	C.wave_delete_pane(w, 1)
	testing.expect_value(t, len(w.panes), 2)
	testing.expect_value(t, w.panes[1].traces[0].expr, "V(c)")
	testing.expect_value(t, len(w.markers), 1)
	testing.expect_value(t, w.markers[0].pane, 1)
	testing.expect_value(t, w.cursors[0].pane, 1)
	// the last pane: an empty one in its place
	C.wave_delete_pane(w, 0)
	C.wave_delete_pane(w, 0)
	testing.expect_value(t, len(w.panes), 1)
	testing.expect_value(t, C.wave_trace_count(w), 0)
}
