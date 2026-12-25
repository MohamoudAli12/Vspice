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

@(private = "file")
diode_truth :: proc() -> C.Diode_Model {
	m: C.Diode_Model
	m.is, m.n, m.rsd, m.eg, m.xti, m.trs = 3e-9, 1.8, 0.4, 1.12, 3, 2e-3
	m.cjo, m.vj, m.m = 2e-12, 0.6, 0.4
	m.tt, m.tm = 8e-9, 4e-9
	m.bv, m.ibv = 100, 100e-6
	m.il, m.eal, m.ils, m.als, m.pl, m.gl = 2e-9, 0.6, 1e-9, 0.02, 0.4, 5e-3
	m.nth, m.rth, m.tau = 2, {50, 150, 0, 0, 0, 0}, {1e-3, 0.1, 0, 0, 0, 0}
	return m
}

// A diode's datasheet made from a known model: the fit finds it again, curves and values, and
// keeps it through the sheet's file.
@(test)
diode_fit_finds_a_known_model :: proc(t: ^testing.T) {
	setup()
	m := diode_truth()
	s := C.Datasheet{device = .Diode, name = "TEST"}
	for tj in ([]f64{25, 125, -40}) do add_curve(&s, &m, .Forward, range_of(0.3, 1.0, 15), cond({.Tj, tj}))
	for tj in ([]f64{25, 85, 150}) do add_curve(&s, &m, .Reverse, range_of(2, 80, 10), cond({.Tj, tj}))
	add_curve(&s, &m, .Cj, []f64{0, 0.5, 1, 2, 5, 10, 40}, C.no_conds())
	add_curve(&s, &m, .Zth, []f64{1e-5, 1e-4, 1e-3, 1e-2, 0.1, 1}, C.no_conds())
	add_value(&s, &m, .Vf, cond({.If, 10e-3}))
	add_value(&s, &m, .Ir, cond({.Vr, 50}))
	add_value(&s, &m, .Vbr, cond({.Ir, 100e-6}))
	// its recovery as a switching diode's datasheet tests it: from IF to IR, until Irr
	step := cond({.If, 10e-3}, {.Ir, 10e-3}, {.Irr, 1e-3})
	add_value(&s, &m, .Trr_D, step)
	add_value(&s, &m, .Qrr_D, step)
	add_value(&s, &m, .Rthjc, C.no_conds())
	s.values[len(s.values) - 1].value[.Typ] = 200
	res := C.sheet_fit(&s)
	testing.expectf(t, res.err == "" && res.worst < 2, "%q, worst curve %.2f %% RMS", res.err, res.worst)
	fm := C.diode_of(&s)
	for v in s.values {
		x, ok := C.device_def(.Diode).value_y(&s, v)
		testing.expectf(
			t, ok && abs(x / v.value[.Typ] - 1) < 0.03, "%v: datasheet %g, model %g", v.kind, v.value[.Typ], x,
		)
	}
	s.fitted = true
	s2, err := C.sheet_from_edn(C.sheet_to_edn(&s))
	m2 := C.diode_of(&s2)
	testing.expectf(
		t,
		err == "" && s2.device == .Diode && s2.fitted && len(s2.values) == len(s.values) &&
		len(s2.curves) == len(s.curves),
		"%q %v", err, s2.device,
	)
	testing.expectf(
		t, abs(m2.il / fm.il - 1) < 1e-6 && abs(m2.trs - fm.trs) < 1e-9 && m2.nth == fm.nth, "the model kept: %v", m2^,
	)
	text := C.sheet_lib_text(&s, "t.edn", nil)
	for want in ([]string{
		".subckt TEST A K params: TJ=25", ".subckt TEST_TH A K TJ TC", "Blk K A I=", "Brr A K I=", "BV=10",
	}) {
		testing.expectf(t, strings.contains(text, want), "%s in the library:\n%s", want, text)
	}
}

// The reverse current is the datasheet's, whatever IS the forward characteristic gives: one
// far above it, and one far below.
@(test)
diode_reverse_current_apart_from_is :: proc(t: ^testing.T) {
	setup()
	for ir in ([]f64{1e-13, 1e-6}) {
		m := diode_truth()
		s := C.Datasheet{device = .Diode, name = "R"}
		add_curve(&s, &m, .Forward, range_of(0.3, 1.0, 15), cond({.Tj, 25}))
		v := C.Sheet_Value{kind = .Ir, value = column(.Max, ir), cond = cond({.Vr, 50})}
		append(&s.values, v)
		C.sheet_fit(&s)
		x, _ := C.device_def(.Diode).value_y(&s, v)
		testing.expectf(t, abs(x / ir - 1) < 0.05, "IR %g, model %g", ir, x)
	}
}

// A row is used in either of the two recovery tests, and not with neither's conditions.
@(test)
diode_recovery_conditions_of_either_test :: proc(t: ^testing.T) {
	row :: proc(c: [C.Sheet_Cond]f64) -> bool {
		return C.value_usable(C.Sheet_Value{kind = .Trr_D, value = column(.Typ, 5e-9), cond = c})
	}
	testing.expect(t, row(cond({.If, 1}, {.Didt, 100e6})), "di/dt")
	testing.expect(t, row(cond({.If, 10e-3}, {.Ir, 10e-3}, {.Irr, 1e-3})), "IF to IR")
	testing.expect(t, !row(cond({.If, 10e-3})), "IF alone")
	testing.expect(t, !row(cond({.If, 10e-3}, {.Ir, 10e-3})), "no Irr")
}

// V(BR)'s min at the very current and voltage IR is given at (a rectifier's VRRM): the reverse
// current there is the IR, not twice it.
@(test)
diode_breakdown_at_the_rated_voltage :: proc(t: ^testing.T) {
	setup()
	m := diode_truth()
	s := C.Datasheet{device = .Diode, name = "V"}
	add_curve(&s, &m, .Forward, range_of(0.3, 1.0, 15), cond({.Tj, 25}))
	ir := C.Sheet_Value{kind = .Ir, value = column(.Max, 5e-6), cond = cond({.Vr, 400})}
	append(&s.values, C.Sheet_Value{kind = .Vbr, value = column(.Min, 400), cond = cond({.Ir, 5e-6})}, ir)
	C.sheet_fit(&s)
	x, _ := C.device_def(.Diode).value_y(&s, ir)
	testing.expectf(t, abs(x / 5e-6 - 1) < 0.02, "IR %g", x)
}

// High-level injection (a rectifier's forward curve bends over decades of current), with a VF
// max the datasheet's own curve is past: the curve is fitted, not bent to the max.
@(test)
diode_forward_bend_and_a_max_its_curve_passes :: proc(t: ^testing.T) {
	setup()
	m := diode_truth()
	m.ikf = 0.05
	s := C.Datasheet{device = .Diode, name = "B"}
	add_curve(&s, &m, .Forward, range_of(0.4, 1.8, 24), cond({.Tj, 25}))
	vf := C.pn_vf(&m.pn, 1, 25)
	append(&s.values, C.Sheet_Value{kind = .Vf, value = column(.Max, 0.97 * vf), cond = cond({.If, 1})})
	res := C.sheet_fit(&s)
	fm := C.diode_of(&s)
	testing.expectf(t, res.worst < 1 && abs(fm.ikf / m.ikf - 1) < 0.2, "worst %.2f %%, IKF %g", res.worst, fm.ikf)
	testing.expect(
		t, strings.contains(strings.join(res.lines[:], "\n", context.temp_allocator), "as the datasheet's curve"),
		"the max reported as passed",
	)
}
