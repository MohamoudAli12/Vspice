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

// The operating point: its values on the schematic and in the table of values.

// An RC low-pass with a diode at 1 V in, its operating point as ngspice names it.
@(private = "file")
op_run :: proc(s: ^C.Schematic) -> C.Run {
	r: C.Run
	r.state = .Done
	op := C.Plot{name = "Operating Point", npoints = 1}
	v :: proc(name, unit: string, x: f64) -> C.Vec {return {name = name, unit = unit, re = f64s(x)}}
	ni := C.nets_build(s)
	for n in ni.names {
		if n != "0" do append(&op.vecs, v(C.tcat("v(", C.lower(n), ")"), "V", 0.5 if n == "out" else 1))
	}
	append(
		&op.vecs, v("i(v1)", "A", -0.5e-3), v("i(@r1[i])", "A", 0.5e-3), v("v(x1.inner)", "V", 7),
		v("@m1[gm]", "S", 2e-3),
	)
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
	out, ok := C.op_voltage(r.op_values[:], "OUT")
	testing.expect(t, ok && out.value == 0.5 && out.expr == "V(out)", "V(out)")
	_, none := C.op_voltage(r.op_values[:], "0")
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

// A self-heating part's thermal pins: in °C, the junction's net named after the part, open
// without a warning; a label of the user's wins.
@(test)
thermal_pins_in_celsius :: proc(t: ^testing.T) {
	setup()
	C.parse_symbols(`[{:name "q_th" :prefix "Q" :spice "X{ref} {C} {TJ} {TA} q_th"
		:graphics [[:circle 0 0 4 :fill :color "#FF7043"]]
		:pins [{:name "C" :at [0 0]} {:name "TJ" :at [64 0]} {:name "TA" :at [64 32]}]}]`, "test")
	sym := C.symbol_find("q_th")
	testing.expect(
		t, sym.pins[0].unit == "" && sym.pins[1].unit == "°C" && sym.pins[2].unit == "°C", "the units of the pins",
	)
	testing.expect(t, sym.pins[1].optional && !sym.pins[2].optional, "TJ may be open, TA not")
	written := C.symbol_to_edn(sym)
	testing.expect(t, strings.contains(written, `:fill :color "#ff7043"]`), written)

	s: C.Schematic
	append(
		&s.comps, C.Comp{sym = "q_th", ref = "Q1"},
		C.Comp{sym = "temperature", ref = "TA1", value = "25", pos = {64, -16}},
	)
	ni := C.nets_build(&s)
	tj, ta := ni.pin_net[0][1], ni.pin_net[0][2]
	testing.expect_value(t, ni.names[tj], "TJ_Q1")
	testing.expect(
		t, ni.pin_net[1][0] == ta && ni.units[tj] == "°C" && ni.units[ta] == "°C" && ni.units[ni.pin_net[0][0]] == "",
		"the units of the nets",
	)
	testing.expect_value(t, len(ni.open_pins), 1) // C
	// the open pin's label is drawn, to the right of the part; not with a label of the user's
	testing.expect(
		t, len(ni.pin_flags) == 1 && ni.pin_flags[0].name == "TJ_Q1" && ni.pin_flags[0].rot == 0, "the label at TJ",
	)
	append(&s.flags, C.Flag{name = "hot", pos = {64, 0}})
	ni = C.nets_build(&s)
	testing.expect_value(t, ni.names[ni.pin_net[0][1]], "hot")
	testing.expect_value(t, len(ni.pin_flags), 0)

	testing.expect_value(t, C.fmt_eng(0.5, "°C"), "0.5 °C")
	for v in ([]string{"25", "25 °C", "25°C", "25C"}) {
		testing.expect_value(t, C.value_without_unit(v, "°C"), "25")
		testing.expect_value(t, C.value_with_unit(v, "°C"), "25 °C")
	}
	testing.expect_value(t, C.value_with_unit("{tamb}", "°C"), "{tamb} °C")
	testing.expect_value(t, C.value_with_unit("PWL(0 25 1 85)", "°C"), "PWL(0 25 1 85)")
	testing.expect_value(t, C.value_with_unit("1k", ""), "1k")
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
	d: C.Doc // (not a block's schematic)
	q := C.Comp{sym = "npn", ref = "Q1"}
	res := C.Comp{sym = "res", ref = "R1"}
	testing.expect_value(t, C.comp_current_expr(&q, C.symbol_find("npn"), 0), "Ic(Q1)")
	testing.expect_value(t, C.comp_current_expr(&res, C.symbol_find("res"), 0), "I(R1)")
	// a probe: the terminal nearest the mouse, also of a part turned and mirrored
	m := C.Comp{sym = "nmos", ref = "M1", pos = {160, 320}, rot = 1, mirror = true}
	for c in ([]^C.Comp{&q, &m}) {
		sym := C.symbol_find(c.sym)
		for name, k in ([]string{"Ic(Q1)", "Ib(Q1)", "Ie(Q1)"} if c == &q else []string{"Id(M1)", "Ig(M1)", "Is(M1)"}) {
			testing.expect_value(t, C.probe_current_name(&d, c, C.pf(C.comp_pin(c, sym, k)) + 5), name)
		}
	}
	// the bar of a base or gate divides the part, however it is turned
	Spot :: struct {
		sym:  string,
		at:   [2]f32,
		name: string,
	}
	for s in ([]Spot{
		{"npn", {20, 46}, "Ic(X)"}, {"npn", {20, 50}, "Ie(X)"}, {"npn", {12, 18}, "Ib(X)"}, {"npn", {12, 78}, "Ib(X)"},
		{"pnp", {20, 46}, "Ie(X)"}, {"pnp", {20, 50}, "Ic(X)"}, {"pnp", {8, 48}, "Ib(X)"},
		{"nmos", {20, 78}, "Is(X)"}, {"nmos", {20, 40}, "Id(X)"}, {"nmos", {10, 34}, "Ig(X)"},
		{"pmos", {20, 18}, "Is(X)"}, {"pmos", {20, 60}, "Id(X)"}, {"pmos", {10, 60}, "Ig(X)"},
		{"nmos4", {20, 78}, "Is(X)"}, {"nmos4", {70, 48}, "Ib(X)"}, {"nmos4", {10, 30}, "Ig(X)"},
		{"njf", {28, 60}, "Is(X)"}, {"njf", {28, 30}, "Id(X)"}, {"njf", {10, 30}, "Ig(X)"},
	}) {
		for rot in u8(0) ..< 4 do for mirror in ([]bool{false, true}) {
			c := C.Comp{sym = s.sym, ref = "X", pos = {160, -320}, rot = rot, mirror = mirror}
			got := C.probe_current_name(&d, &c, C.comp_xf(&c, s.at))
			testing.expectf(
				t, got == s.name, "%s at %v, rot %d, mirror %v: %s, not %s", s.sym, s.at, rot, mirror, got, s.name,
			)
		}
	}
	// (only gates, bases and a diode's cathode have one)
	for &sym in C.symbols do if len(sym.pins) > 2 do for pin, k in sym.pins {
		if _, bar := C.pin_bar(&sym, k); bar {
			testing.expectf(
				t, pin.name == "G" || pin.name == "B" || pin.name == "K", "%s: a bar at pin %s", sym.name, pin.name,
			)
		}
	}
	testing.expect_value(t, C.probe_current_name(&d, &res, {0, 90}), "I(R1)")
	unknown := C.Comp{sym = "no such part", ref = "X1"}
	testing.expect_value(t, C.probe_current_name(&d, &unknown, {}), "I(X1)")
}
