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
bjt_truth :: proc() -> C.Bjt_Model {
	m := C.bjt_model_default()
	m.f.is, m.f.n, m.f.eg, m.f.xti = 2e-14, 1.0, 1.11, 3
	m.le.is, m.le.n = 1e-13, 1.8
	m.bf, m.br, m.xtb = 220, 4, 1.4
	m.ikf, m.nk, m.vaf = 0.08, 0.5, 80
	m.rb, m.re, m.rc = 4, 0.2, 0.5
	m.be.cjo, m.be.vj, m.be.m = 9e-12, 0.7, 0.35
	m.bc.cjo, m.bc.vj, m.bc.m = 5e-12, 0.6, 0.4
	m.tf = 4e-10
	m.nth, m.rth, m.ambient = 1, {350, 0, 0, 0, 0, 0}, true
	return m
}

// The operating point is found whatever two quantities a test sets, from a trace of current to
// deep saturation and far past the gain's knee.
@(test)
bjt_operating_point_is_what_was_set :: proc(t: ^testing.T) {
	setup()
	m := bjt_truth()
	for tj in ([]f64{-55, 25, 150}) {
		a := C.bjt_at(&m, tj)
		for ic in ([]f64{1e-6, 1e-4, 1e-2, 0.2}) {
			for vce in ([]f64{1, 5, 40}) {
				o := C.bjt_op(&m, &a, .Ic_Vce, ic, vce)
				testing.expectf(
					t, abs(o.ic / ic - 1) < 1e-6 && abs(o.vce - vce) < 1e-6, "IC %g VCE %g Tj %g: %v", ic, vce, tj, o,
				)
				// the same point from its base current, and from its base-emitter voltage
				p, q := C.bjt_op(&m, &a, .Ib_Vce, o.ib, vce), C.bjt_op(&m, &a, .Vbe_Vce, o.vbe, vce)
				testing.expectf(
					t, abs(p.ic / ic - 1) < 1e-4 && abs(q.ic / ic - 1) < 1e-4,
					"IC %g VCE %g Tj %g: %g from IB, %g from VBE", ic, vce, tj, p.ic, q.ic,
				)
			}
			for gain in ([]f64{5, 10, 20}) {
				o := C.bjt_op(&m, &a, .Ic_Ib, ic, ic / gain)
				testing.expectf(
					t, abs(o.ic / ic - 1) < 1e-6 && abs(o.ib * gain / ic - 1) < 1e-6 && o.vce > 0 && o.vce < 1,
					"IC %g IC/IB %g Tj %g: %v", ic, gain, tj, o,
				)
			}
		}
	}
}

// The storage time takes out the charge that the base current had stored, at more than IB2 and
// less than IB1 + IB2 – with a reverse gain below 1 too, where the junction's exponential is steep.
@(test)
bjt_storage_time_is_its_charges :: proc(t: ^testing.T) {
	setup()
	m := bjt_truth()
	m.f.is, m.f.n, m.tr = 1e-15, 0.944, 2e-6
	m.bf, m.ikf, m.nk, m.vaf, m.br = 1700, 0.0455, 0.66, 0, 0.1
	m.le.is, m.le.n = 2.8e-14, 1.3
	ic, ib := 0.01, 0.001
	a := C.bjt_at(&m, 25)
	q := m.tr * C.bjt_op(&m, &a, .Ic_Ib, ic, ib).i_r
	ts := C.bjt_ts(&m, ic, ib, ib, 25)
	testing.expectf(t, ts > q / (2 * ib) && ts < 1.05 * q / ib, "ts %g s, stored charge %g C", ts, q)
}

// A transistor's datasheet made from a known model: the fit finds its curves and values again,
// and keeps the model through the sheet's file; as an NPN and as a PNP.
@(test)
bjt_fit_finds_a_known_model :: proc(t: ^testing.T) {
	setup()
	for pnp in ([]bool{false, true}) {
		m := bjt_truth()
		s := C.Datasheet{device = .Bjt, name = "TEST", p_type = pnp}
		ics := []f64{1e-5, 1e-4, 1e-3, 3e-3, 1e-2, 3e-2, 0.1, 0.2}
		for tj in ([]f64{25, 125, -55}) do add_curve(&s, &m, .Hfe_Ic, ics, cond({.Vce, 1}, {.Tj, tj}))
		add_curve(&s, &m, .Vcesat_Ic, ics[2:], cond({.Ic_Ib, 10}, {.Tj, 25}))
		for tj in ([]f64{25, 125}) do add_curve(&s, &m, .Vbesat_Ic, ics[2:], cond({.Ic_Ib, 10}, {.Tj, tj}))
		add_curve(&s, &m, .Transfer_B, range_of(0.55, 0.85, 12), cond({.Vce, 1}, {.Tj, 25}))
		for ib in ([]f64{50e-6, 200e-6, 500e-6}) {
			add_curve(&s, &m, .Output_B, range_of(0.1, 20, 15), cond({.Ib, ib}, {.Tj, 25}))
		}
		add_curve(&s, &m, .Cob, []f64{0.1, 0.5, 2, 5, 20}, C.no_conds())
		add_curve(&s, &m, .Cib, []f64{0.1, 0.5, 2, 5}, C.no_conds())
		add_value(&s, &m, .Ft, cond({.Ic, 1e-2}, {.Vce, 10}))
		add_value(&s, &m, .Rthja, C.no_conds())
		append(&s.values, C.Sheet_Value{kind = .Bvcbo, value = column(.Min, 60), cond = cond({.Ic, 1e-5})})
		append(&s.values, C.Sheet_Value{kind = .Bvceo, value = column(.Min, 40), cond = cond({.Ic, 1e-3})})
		append(&s.values, C.Sheet_Value{
			kind = .Ts, value = column(.Max, 200e-9), cond = cond({.Ic, 1e-2}, {.Ib, 1e-3}, {.Ib2, 1e-3}),
		})
		res := C.sheet_fit(&s)
		testing.expectf(t, res.err == "" && res.worst < 5, "%q, worst curve %.2f %% RMS", res.err, res.worst)
		for v in s.values {
			x, ok := C.bjt_value_y(&s, v)
			testing.expectf(
				t, ok && abs(x / C.value_nominal(v) - 1) < 0.03, "%v: datasheet %g, model %g", v.kind,
				C.value_nominal(v), x,
			)
		}
		s.fitted = true
		s2, err := C.sheet_from_edn(C.sheet_to_edn(&s))
		a, b := C.bjt_of(&s), C.bjt_of(&s2)
		testing.expectf(
			t, err == "" && s2.fitted && s2.p_type == pnp && abs(a.bf / b.bf - 1) < 1e-6 && abs(a.avn - b.avn) < 1e-6,
			"the model kept: %q %v", err, b^,
		)
		// the library, and the device its import takes it for
		text := C.sheet_lib_text(&s, "t.edn", nil)
		for want in ([]string{
			".subckt TEST C B E params: TJ=25", ".subckt TEST_TH C B E TJ TA",
			"Bct ei ci I=" if pnp else "Bct ci ei I=", "Bav ",
		}) {
			testing.expectf(t, strings.contains(text, want), "%s in the library:\n%s", want, text)
		}
		e: C.Lib_Entry
		e.text = strings.clone(text[strings.index(text, ".subckt"):])
		C.subckt_info(&e, C.split_lines(e.text), 0)
		testing.expectf(t, e.dev == ("PNP" if pnp else "NPN"), "imported as %q", e.dev)
	}
}

// A series resistance too small for the datasheet to show is not in the model.
@(test)
bjt_fit_drops_tiny_resistances :: proc(t: ^testing.T) {
	setup()
	IC_TOP :: 0.2
	for rc in ([]f64{2e-4, 5e-4, 1e-3}) {
		m := bjt_truth()
		m.rc, m.re = rc, 0
		s := C.Datasheet{device = .Bjt, name = "TEST"}
		ics := []f64{1e-5, 1e-4, 1e-3, 1e-2, 0.1, IC_TOP}
		add_curve(&s, &m, .Hfe_Ic, ics, cond({.Vce, 1}, {.Tj, 25}))
		add_curve(&s, &m, .Vcesat_Ic, ics[2:], cond({.Ic_Ib, 10}, {.Tj, 25}))
		add_curve(&s, &m, .Vbesat_Ic, ics[2:], cond({.Ic_Ib, 10}, {.Tj, 25}))
		res := C.sheet_fit(&s)
		got := C.bjt_of(&s)
		testing.expectf(t, res.err == "" && got.rc == 0, "RC %g: %q, fitted as %g", rc, res.err, got.rc)
		for r in ([]f64{got.rb, got.re}) {
			testing.expectf(t, r == 0 || r * IC_TOP >= C.BJT_RES_MIN_V, "RC %g: a resistance of %g", rc, r)
		}
	}
}

// A datasheet of a few values: what it does not give is left out of the model and named, and a
// gain's min at another current is taken as below the part's as the one with a range is.
@(test)
bjt_fit_from_a_table :: proc(t: ^testing.T) {
	setup()
	s := C.Datasheet{device = .Bjt, name = "TEST"}
	append(&s.values, C.Sheet_Value{
		kind = .Hfe, value = {.Min = 100, .Typ = C.nan(), .Max = 300}, cond = cond({.Ic, 1e-2}, {.Vce, 1}),
	})
	append(&s.values, C.Sheet_Value{kind = .Hfe, value = column(.Min, 30), cond = cond({.Ic, 0.1}, {.Vce, 1})})
	append(&s.values, C.Sheet_Value{
		kind = .Vbesat, value = {.Min = 0.65, .Typ = C.nan(), .Max = 0.85}, cond = cond({.Ic, 1e-2}, {.Ib, 1e-3}),
	})
	res := C.sheet_fit(&s)
	low, _ := C.bjt_value_y(&s, s.values[0])
	high, _ := C.bjt_value_y(&s, s.values[1])
	testing.expectf(
		t, res.err == "" && abs(low - 200) < 10 && abs(high - 60) < 5, "%q: hFE %g at 10 mA, %g at 100 mA", res.err,
		low, high,
	)
	m := C.bjt_of(&s)
	testing.expectf(t, m.vaf == 0 && m.bc.cjo == 0 && m.tf == 0 && m.bc.bv == 0 && m.nth == 0, "made up: %v", m^)
	all := strings.join(res.left[:], "; ", context.temp_allocator)
	for want in ([]string{"Early effect", "fT", "breakdown", "collector-base capacitance", "storage time"}) {
		testing.expectf(t, strings.contains(all, want), "%s not named as left out: %s", want, all)
	}
	// no base-emitter voltage: no model
	ordered_remove(&s.values, 2)
	testing.expect(
		t, strings.contains(C.sheet_fit(&s).err, "needs the datasheet's current gain"),
		"a model without a base-emitter voltage",
	)
}
