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

// The operating point: its values on the schematic and in the table of values.

// An RC low-pass with a diode at 1 V in, its operating point as ngspice names it.
@(private = "file")
op_run :: proc(s: ^C.Schematic) -> C.Run {
	r: C.Run
	r.state = .Done
	op := C.Plot{name = "Operating Point", npoints = 1}
	v :: proc(name, unit: string, x: f64) -> C.Vec {return {name = name, unit = unit, re = f64s(x)}}
	ni := C.nets_build(s)
	for n in ni.names do if n != "0" do append(&op.vecs, v(C.tcat("v(", C.lower(n), ")"), "V", 0.5 if n == "out" else 1))
	append(&op.vecs, v("i(v1)", "A", -0.5e-3), v("i(@r1[i])", "A", 0.5e-3), v("v(x1.inner)", "V", 7), v("@m1[gm]", "S", 2e-3))
	append(&r.plots, op)
	return r
}

@(test)
op_values_of_the_schematic :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	s := rc_with_plot(".op")
	r := op_run(&s)
	C.op_values_build(&r, &s, ng)
	defer C.op_values_free(&r)
	out, ok := C.op_voltage(&r, "OUT")
	testing.expect(t, ok && out.value == 0.5 && out.expr == "V(out)", "V(out)")
	_, none := C.op_voltage(&r, "0")
	testing.expect(t, !none, "ground is not listed")
	amps := 0
	for o in r.op_values do if o.ref == "R1" || o.ref == "V1" {
		amps += 1
		testing.expect_value(t, o.unit, "A")
		testing.expect_value(t, o.value, 0.5e-3 if o.ref == "R1" else -0.5e-3)
	}
	testing.expect_value(t, amps, 2)
	// the table: the nets and parts by the names they are plotted with, a quantity the run saved
	// of a part, and no node inside one
	gm, inner, r1 := false, false, false
	for row in C.wave_value_rows(&r) {
		if row.name == "@m1[gm]" do gm = true
		if row.name == "v(x1.inner)" do inner = true
		if row.name == "I(R1)" do r1 = row.measure == "current" && row.result == "500 µA"
	}
	testing.expect(t, gm && !inner && r1, "the rows of the table")
	// again: not twice
	n := len(r.op_values)
	C.op_values_build(&r, &s, ng)
	testing.expect_value(t, len(r.op_values), n)
}

// A run with nothing to draw opens as the table of values; one with a plot, as its plot.
@(test)
op_run_opens_as_a_table :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	s := rc_with_plot(".op")
	r := op_run(&s)
	w: C.Wave_View
	C.wave_init(&w)
	C.wave_new_run(&w, &r, &s, ng)
	testing.expect_value(t, w.table, C.TABLE_VALUES)
	both := two_plots()
	both.state = .Done
	C.wave_new_run(&w, &both, &s, ng)
	testing.expect_value(t, w.table, C.TABLE_NONE)
}

@(test)
pin_current_names :: proc(t: ^testing.T) {
	setup()
	q := C.Comp{sym = "npn", ref = "Q1"}
	res := C.Comp{sym = "res", ref = "R1"}
	testing.expect_value(t, C.comp_current_expr(&q, C.symbol_find("npn"), 0), "Ic(Q1)")
	testing.expect_value(t, C.comp_current_expr(&res, C.symbol_find("res"), 0), "I(R1)")
}
