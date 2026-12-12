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
