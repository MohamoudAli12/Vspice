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

import "core:testing"
import C "../src"

// The runs of a .step in the waveform viewer: which run a marker or cursor is on, their
// order, their labels, and Split by trace.

// A trace that shows the run of plot `own` and has the runs of the other plots.
@(private = "file")
stepped :: proc(expr: string, own: int, others: []int, labels: []string) -> C.Trace {
	// (the values on the temp allocator: a literal's would not outlive this proc)
	two :: proc(a, b: f64) -> []f64 {
		s := make([]f64, 2, context.temp_allocator)
		s[0], s[1] = a, b
		return s
	}
	t := C.Trace{expr = expr, y = two(1, 2), label = labels[own], plot = own, varies = true}
	for p in others do append(&t.runs, C.Run_Curve{x = two(0, 1), y = two(f64(p), f64(p)), label = labels[p], plot = p})
	return t
}

@(test)
runs_by_value_and_label :: proc(t: ^testing.T) {
	labels := []string{"vgs=3", "vgs=3.5", "vgs=4"}
	tr := stepped("Id(M1)", 1, {0, 2}, labels)
	defer delete(tr.runs)
	// run 0 is the trace's own (vgs=3.5), run k its other run k-1: ranked by the step's value
	testing.expect_value(t, C.run_rank(&tr, 0), 1)
	testing.expect_value(t, C.run_rank(&tr, 1), 0)
	testing.expect_value(t, C.run_rank(&tr, 2), 2)
	w: C.Wave_View
	C.wave_init(&w)
	defer C.wave_free(&w)
	xs := []f64{0, 1}
	w.x = xs
	testing.expect_value(t, C.trace_run_at(&w, &tr, 2, 0.5), 2) // vgs=4's curve
	testing.expect_value(t, C.trace_run_name(&w, &tr, 1), "Id(M1) · vgs=3")
	testing.expect_value(t, C.trace_run_at(&w, &tr, 9, 0), 1) // a run it no longer has: its own
	w.x = nil

	p, v := C.run_label_parts("vgs=4.5")
	testing.expect_value(t, p, "vgs")
	testing.expect_value(t, v, "4.5")
	keys := []C.Run_Key{{label = "vgs=3"}, {label = "vgs=4"}}
	testing.expect_value(t, C.runs_param(keys), "vgs")
	testing.expect_value(t, C.runs_param([]C.Run_Key{{label = "vgs=3"}, {label = "temp=27"}}), "")

	// hiding a value's runs
	testing.expect(t, C.wave_run_shown(&w, "vgs=4"))
	C.wave_run_toggle(&w, "vgs=4")
	testing.expect(t, !C.wave_run_shown(&w, "vgs=4"))
	C.wave_run_toggle(&w, "vgs=4")
	testing.expect(t, C.wave_run_shown(&w, "vgs=4"))
}

// Previous zoom on a logarithmic axis, to a range from before it was one: from the first point above 0.
@(test)
zoom_back_on_a_log_axis :: proc(t: ^testing.T) {
	w: C.Wave_View
	C.wave_init(&w)
	defer C.wave_free(&w)
	xs := []f64{0, 1e-11, 1e-6, 2e-5}
	w.x = xs
	defer w.x = nil // (not the view's to free)
	back :: proc(w: ^C.Wave_View, x0, x1: f64, log: bool) -> [2]f64 {
		append(&w.history, [6]f64{x0, x1, -1, 2, 0, 0})
		w.log_x = log
		C.wave_zoom_back(w)
		return {w.x0, w.x1}
	}
	testing.expect_value(t, back(&w, 0, 2e-5, true), [2]f64{1e-11, 2e-5})
	testing.expect(t, !w.auto_x && w.panes[0].y0 == -1 && w.panes[0].y1 == 2, "the rest of the zoom")
	testing.expect_value(t, back(&w, -1e-6, 1e-6, true), [2]f64{1e-11, 1e-6})
	testing.expect_value(t, back(&w, 1e-6, 1e-5, true), [2]f64{1e-6, 1e-5}) // above 0: as it was
	testing.expect_value(t, back(&w, 0, 2e-5, false), [2]f64{0, 2e-5}) // a linear axis has a 0
	testing.expect_value(t, back(&w, 0, 1e-12, true), [2]f64{1e-15, 1e-12}) // no point in it
	back(&w, -2, -1, true)
	testing.expect(t, w.auto_x, "nothing above 0: all of it")
}

// What is hidden goes with the traces: into the waveforms' own window and back, and into the file.
@(test)
hidden_runs_and_traces_round_trip :: proc(t: ^testing.T) {
	w, w2: C.Wave_View
	C.wave_init(&w)
	defer C.wave_free(&w)
	C.wave_init(&w2)
	defer C.wave_free(&w2)
	C.wave_add_trace(&w, "V(out)", false)
	C.wave_add_trace(&w, "V(in)", false)
	C.wave_add_fft(&w, "V(a)")
	w.panes[0].traces[0].hidden = true
	w.panes[1].traces[0].hidden = true
	w.panes[0].y0, w.panes[0].y1, w.panes[0].y_fixed, w.panes[0].auto_y = -1, 2, true, false
	C.wave_run_toggle(&w, "R=1k")
	C.wave_run_toggle(&w, `name="a b"`)
	text := C.wave_save_setup(&w)
	C.wave_run_toggle(&w2, "R=9k") // (what was hidden there before is not kept)
	C.wave_load_setup(&w2, text)
	testing.expect_value(t, C.wave_save_setup(&w2), text)
	testing.expect(t, !C.wave_run_shown(&w2, "R=1k") && !C.wave_run_shown(&w2, `name="a b"`), "hidden runs lost")
	testing.expect(t, C.wave_run_shown(&w2, "R=9k") && C.wave_run_shown(&w2, "R=2.2k"), "a run hidden by itself")
	testing.expect(t, w2.panes[0].traces[0].hidden && !w2.panes[0].traces[1].hidden, "the hidden trace")
	testing.expect(t, w2.panes[1].fft != nil && w2.panes[1].traces[0].hidden, "the spectrum's hidden trace")
	// a run shown again in the other window is shown here
	C.wave_run_toggle(&w2, "R=1k")
	C.wave_load_setup(&w, C.wave_save_setup(&w2))
	testing.expect(t, C.wave_run_shown(&w, "R=1k") && !C.wave_run_shown(&w, `name="a b"`), "shown again")
	// a setup of before
	C.wave_load_setup(&w2, `{:plot "tran" :panes [["V(out)" "I(R1)"]]}`)
	testing.expect(t, len(w2.run_hidden) == 0 && !w2.panes[0].traces[0].hidden, "nothing hidden")
}

@(test)
split_by_trace_keeps_markers_and_cursors :: proc(t: ^testing.T) {
	w: C.Wave_View
	C.wave_init(&w)
	defer C.wave_free(&w)
	C.wave_add_trace(&w, "Id(M1)", false)
	C.wave_add_trace(&w, "Id(M2)", false)
	C.wave_add_trace(&w, "Id(M3)", false)
	C.wave_add_trace(&w, "V(in)", true) // a later pane
	append(&w.markers, C.Marker{pane = 0, trace = 2, run = 3}, C.Marker{pane = 1, trace = 0})
	w.cursors[0] = {on = true, pane = 0, trace = 1, run = 2}
	C.wave_split_pane(&w, 0)
	testing.expect_value(t, len(w.panes), 4)
	testing.expect_value(t, w.panes[0].traces[0].expr, "Id(M1)")
	testing.expect_value(t, w.panes[1].traces[0].expr, "Id(M2)")
	testing.expect_value(t, w.panes[2].traces[0].expr, "Id(M3)")
	testing.expect_value(t, w.panes[3].traces[0].expr, "V(in)")
	testing.expect_value(t, w.markers[0], C.Marker{pane = 2, trace = 0, run = 3})
	testing.expect_value(t, w.markers[1].pane, 3)
	testing.expect_value(t, w.cursors[0].pane, 1)
	testing.expect_value(t, w.cursors[0].trace, 0)
	testing.expect_value(t, w.cursors[0].run, 2)
}
