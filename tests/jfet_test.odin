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
jfet_truth :: proc() -> C.Jfet_Model {
	m := C.jfet_model_default()
	m.vto, m.kp, m.rd, m.rs, m.dibl, m.tcv, m.bex = -3, 4e-3, 12, 5, 2e-3, -2e-3, 1.4
	m.gs.cjo, m.gs.vj, m.gs.m = 6e-12, 0.8, 0.4
	m.gd.cjo, m.gd.vj, m.gd.m = 4e-12, 0.8, 0.4
	m.nth, m.rth, m.ambient = 1, {400, 0, 0, 0, 0, 0}, true
	return m
}

// A JFET's datasheet made from a known model: the fit finds its curves and values again, keeps
// the model through the sheet's file, and its library is imported as the JFET it is; of both
// polarities.
@(test)
jfet_fit_finds_a_known_model :: proc(t: ^testing.T) {
	setup()
	for p in ([]bool{false, true}) {
		m := jfet_truth()
		s := C.Datasheet{device = .Jfet, name = "TEST", p_type = p}
		for tj in ([]f64{25, 125}) do add_curve(&s, &m, .Transfer, range_of(0, 2.7, 14), cond({.Vds, 15}, {.Tj, tj}))
		for vg in ([]f64{0, 1, 2}) do add_curve(&s, &m, .Output, range_of(0.2, 15, 15), cond({.Vgs, vg}, {.Tj, 25}))
		add_curve(&s, &m, .Rdson_Vgs, range_of(0, 2.5, 10), cond({.Id, 1e-4}, {.Tj, 25}))
		add_curve(&s, &m, .Ciss_Vgs, []f64{0, 0.5, 1, 3, 10, 20}, cond({.Vds, 0}))
		add_curve(&s, &m, .Crss_Vgs, []f64{0, 0.5, 1, 3, 10, 20}, cond({.Vds, 0}))
		add_value(&s, &m, .Idss_J, cond({.Vds, 15}))
		add_value(&s, &m, .Gfs_J, cond({.Vgs, 0}, {.Vds, 15}))
		add_value(&s, &m, .Rdson, cond({.Vgs, 0}, {.Id, 1e-4}))
		add_value(&s, &m, .Rthja, C.no_conds())
		append(&s.values, C.Sheet_Value{kind = .Igss, value = column(.Max, 1e-9), cond = cond({.Vgs, 15})})
		append(&s.values, C.Sheet_Value{kind = .Igss, value = column(.Max, 2e-7), cond = cond({.Vgs, 15}, {.Tj, 100})})
		append(&s.values, C.Sheet_Value{kind = .Bvgss, value = column(.Min, 30), cond = cond({.Ig, 1e-6})})
		res := C.sheet_fit(&s)
		testing.expectf(t, res.err == "" && res.worst < 3, "%q, worst curve %.2f %% RMS", res.err, res.worst)
		for v in s.values {
			x, ok := C.jfet_value_y(&s, v)
			testing.expectf(
				t, ok && abs(x / C.value_nominal(v) - 1) < 0.05, "%v: datasheet %g, model %g", v.kind,
				C.value_nominal(v), x,
			)
		}
		s.fitted = true
		s2, err := C.sheet_from_edn(C.sheet_to_edn(&s))
		a, b := C.jfet_of(&s), C.jfet_of(&s2)
		testing.expectf(
			t,
			err == "" && s2.fitted && s2.p_type == p && abs(a.vto - b.vto) < 1e-6 &&
			abs(a.gs.cjo / b.gs.cjo - 1) < 1e-6,
			"the model kept: %q %v", err, b^,
		)
		text := C.sheet_lib_text(&s, "t.edn", nil)
		for want in ([]string{".subckt TEST D G S params: TJ=25", ".subckt TEST_TH D G S TJ TA"}) {
			testing.expectf(t, strings.contains(text, want), "%s in the library:\n%s", want, text)
		}
		e: C.Lib_Entry
		e.text = strings.clone(text[strings.index(text, ".subckt"):])
		C.subckt_info(&e, C.split_lines(e.text), 0)
		testing.expectf(t, e.dev == ("PJF" if p else "NJF"), "imported as %q", e.dev)
	}
}

// A leakage that rises with the temperature as a datasheet's does reaches its hot value, and
// does not run away past it: at 250 °C far less than doubling every 10 K goes on to.
@(test)
leakage_rises_by_an_activation_energy :: proc(t: ^testing.T) {
	setup()
	s := C.Datasheet{device = .Jfet, name = "TEST"}
	append(&s.values, C.Sheet_Value{kind = .Vgsoff, value = column(.Typ, 5), cond = cond({.Vds, 15}, {.Id, 1e-8})})
	append(&s.values, C.Sheet_Value{kind = .Idss_J, value = column(.Typ, 0.1), cond = cond({.Vds, 15})})
	append(&s.values, C.Sheet_Value{kind = .Igss, value = column(.Max, 1e-9), cond = cond({.Vgs, 15})})
	append(&s.values, C.Sheet_Value{kind = .Igss, value = column(.Max, 2e-7), cond = cond({.Vgs, 15}, {.Tj, 100})})
	res := C.sheet_fit(&s)
	m := C.jfet_of(&s)
	hot, hotter := C.leak_i(&m.leak, 15, 100), C.leak_i(&m.leak, 15, 250)
	testing.expectf(
		t, res.err == "" && abs(hot / 2e-7 - 1) < 1e-6 && hotter < 1e-3, "%q: %g A at 100 °C, %g A at 250 °C", res.err,
		hot, hotter,
	)
}
