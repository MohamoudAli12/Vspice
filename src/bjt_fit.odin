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

package vspice

import "core:math"

// A bipolar transistor's model (bjt_model.odin) fitted to its datasheet, part by part, from the
// datasheet alone: what it does not give is not in the model, and is named in the report.
//   the currents – hFE, VBE(on), VBE(sat), VCE(sat), the output and transfer characteristics
//     (the only part a model needs: hFE and a base-emitter voltage);
//   their temperature – the same at other temperatures;
//   the breakdown – V(BR)CBO, V(BR)CEO, V(BR)EBO; the leakage – ICBO;
//   the capacitances – Cob, Cib; the stored charge – fT, the storage time;
//   the thermal network – RthJC or RthJA, Zth.

@(private = "file")
VBE_CURVES :: bit_set[Curve_Kind]{.Vbe_Ic, .Vbesat_Ic, .Transfer_B}
@(private = "file")
SAT_CURVES :: bit_set[Curve_Kind]{.Vcesat_Ic, .Vcesat_Ib, .Output_B}
BJT_DC_CURVES :: VBE_CURVES + SAT_CURVES + bit_set[Curve_Kind]{.Hfe_Ic}
@(private = "file")
DC_VALUES :: bit_set[Sheet_Value_Kind]{.Hfe, .Vcesat, .Vbesat, .Vbe}

// A breakdown on the sheet.
@(private = "file")
breakdown :: proc(value: Sheet_Value_Kind, at: Sheet_Cond, leak: bit_set[Sheet_Value_Kind]) -> Pn_Sheet {
	return {vbr = value, ibr = at, leak = leak, vr = .Vcb}
}

// Fits the model to the sheet (its usable values and curves: sheet_fit).
bjt_fit :: proc(s: ^Datasheet) -> Fit_Result {
	s.model = bjt_model_default()
	m := bjt_of(s)
	res := fit_result()
	left := &res.left
	gain := sheet_has_value(s, {.Hfe}) || sheet_has_curve(s, {.Hfe_Ic}, false)
	vbe := sheet_has_value(s, {.Vbe, .Vbesat}) || sheet_has_curve(s, VBE_CURVES, false)
	if !gain || !vbe {
		res.err = "The transistor needs the datasheet's current gain (hFE at its IC and VCE, or its curve) and a " +
			"base-emitter voltage (VBE(on) or VBE(sat), or a curve), with their conditions, at 25 °C."
		return res
	}
	fit_thermal(s, &m.foster, left, &res.notes)
	// (before the gain: at small currents the leakage is a part of it)
	fit_leak(
		s, &m.leak, .Icbo, .Vcb, "the collector-base leakage", left, proc(s: ^Datasheet, v, tj: f64) -> f64 {return 0},
	)
	leak_within_gain(s, m, &res.notes)
	fit_currents(s, m, left)
	fit_breakdown(s, m, left)
	fit_junction_c(s, &m.bc, .Cob, .Cob, .Vcb, "the collector-base capacitance", left)
	fit_junction_c(s, &m.be, .Cib, .Cib, .Veb, "the base-emitter capacitance", left)
	fit_charge(s, m, left)
	return res
}

// A leakage given by its max alone is the worst part's: kept to a twentieth of the base current
// the typical part's gain curves leave it, where it would be more.
@(private = "file")
leak_within_gain :: proc(s: ^Datasheet, m: ^Bjt_Model, notes: ^[dynamic]string) {
	if m.rleak <= 0 do return
	for v in s.values do if v.kind == .Icbo && value_has(v, .Typ) do return
	was := m.leak
	for hot in ([]bool{false, true}) do for &c in s.curves do if c.kind == .Hfe_Ic && cond_hot(c.cond) == hot {
		scale := 1.0
		if c.normalized do scale, _ = sheet_hfe_ref(s, &c)
		tj := cond_or(c.cond, .Tj, T_REF)
		vcb := max(abs(c.cond[.Vce]) - 0.5, 0.1)
		for p in c.points do if p[0] != 0 && p[1] != 0 {
			r := vcb / (0.05 * abs(p[0] / (p[1] * scale))) // the least resistance there
			if !hot do m.rleak = max(m.rleak, r)
			else if tj > T_REF do m.eal = min(m.eal, math.ln(m.rleak / r) / math.ln(arrhenius(1, tj)))
		}
	}
	if m.leak != was do append(notes, "the leakage is below ICBO's max: the gain curves show the part has less")
}

// How many different currents the sheet gives a quantity at, a curve as many.
@(private = "file")
currents :: proc(s: ^Datasheet, k: Sheet_Value_Kind, curves: bit_set[Curve_Kind]) -> int {
	return 8 if sheet_has_curve(s, curves, false) else sheet_distinct(s, k, .Ic)
}

// The voltage (V) a series resistance drops at the largest current of the sheet for the model to
// have it: less does not show in the datasheet, and ngspice can fail to find the operating point
// of a transistor with a resistance that small.
BJT_RES_MIN_V :: 1e-3

@(private = "file")
fit_currents :: proc(s: ^Datasheet, m: ^Bjt_Model, left: ^[dynamic]string) {
	// the starts: the largest gain, the current it is at, the top current; IS from a VBE
	ic_mid, ic_top, ic_low := 1e-2, 0.0, max(f64)
	see :: proc(ic: f64, top, low: ^f64) {
		if ic > 0 do top^, low^ = max(top^, ic), min(low^, ic)
	}
	for v in s.values do if v.kind == .Hfe && !cond_hot(v.cond) {
		ic := abs(v.cond[.Ic])
		see(ic, &ic_top, &ic_low)
		if h := value_nominal(v); h > m.bf do m.bf, ic_mid = h, ic
	}
	for &c in s.curves do if c.kind == .Hfe_Ic {
		scale := 1.0
		if c.normalized do scale, _ = sheet_hfe_ref(s, &c)
		for p in c.points {
			see(abs(p[0]), &ic_top, &ic_low)
			if h := scale * abs(p[1]); !cond_hot(c.cond) && h > m.bf do m.bf, ic_mid = h, abs(p[0])
		}
	}
	at := [2]f64{0.65, ic_mid} // VBE and IC
	near := max(f64)
	point :: proc(v, i, mid: f64, at: ^[2]f64, near: ^f64) {
		if v <= 0 || i <= 0 do return
		if d := abs(math.ln(i / mid)); d < near^ do at^, near^ = {v, i}, d
	}
	for v in s.values {
		if (v.kind == .Vbe || v.kind == .Vbesat) && !cond_hot(v.cond) {
			point(abs(value_nominal(v)), abs(v.cond[.Ic]), ic_mid, &at, &near)
		}
	}
	for &c in s.curves do if c.kind in VBE_CURVES && !cond_hot(c.cond) do for p in c.points {
		q := curve_point(&c, p)
		if c.kind == .Transfer_B do point(q[0], q[1], ic_mid, &at, &near)
		else do point(q[1], q[0], ic_mid, &at, &near)
	}
	m.f.is = clamp(at[1] * math.exp(-(at[0] - 0.02) / (K_OVER_Q * T0_K)), 1e-28, 1e-3)

	// --- each quantity's parameters, fitted to its own data first: the starts of the fit of all
	gain, drive, sat: [dynamic]Fit_Param
	for l in ([]^[dynamic]Fit_Param{&gain, &drive, &sat}) do l^ = make([dynamic]Fit_Param, context.temp_allocator)
	// the gain: BF, its fall at small currents and at large ones
	append(&gain, Fit_Param{&m.bf, 1, 1e5, true})
	starts := make([dynamic]Fit_Start, context.temp_allocator)
	gains := currents(s, .Hfe, {.Hfe_Ic})
	if gains >= 3 {
		// (the leakage a tenth of the base current at the geometric middle of the low currents)
		i := math.sqrt(ic_low * ic_mid) / m.bf
		m.le.is = 0.1 * i * math.pow(m.f.is / (i * m.bf), 1 / m.le.n)
		append(&gain, Fit_Param{&m.le.is, 1e-30, 1e-3, true})
		if gains >= 4 do append(&gain, Fit_Param{&m.le.n, 1.1, 4, false})
	} else do append(left, "the gain's fall at small currents (hFE at fewer than three currents)")
	if gains >= 2 {
		append(&gain, Fit_Param{&m.ikf, 1e-6, 1e4, true})
		append(&starts, Fit_Start{&m.ikf, slice_temp(ic_mid, ic_top, 5 * ic_top)})
		if gains >= 4 {
			append(&gain, Fit_Param{&m.nk, 0.3, 0.85, false})
			append(&starts, Fit_Start{&m.nk, slice_temp(0.5, 0.65)})
		}
	} else do append(left, "the gain's fall at large currents (hFE at one current)")
	if sheet_has_curve(s, {.Hfe_Ic}, true) || sheet_has_value(s, {.Hfe}, true) {
		append(&gain, Fit_Param{&m.xtb, -5, 8, false})
		if sheet_has_curve(s, {.Hfe_Ic}, true) && gains >= 2 do append(&gain, Fit_Param{&m.tikf, -8, 8, false})
	} else do append(left, "the gain's temperature dependence (no hFE at another Tj)")
	// the base-emitter voltage: RB apart from RE where it is given both saturated and not
	append(&drive, Fit_Param{&m.f.is, 1e-30, 1e-2, true})
	if sheet_has_curve(s, VBE_CURVES, false) do append(&drive, Fit_Param{&m.f.n, 0.95, 2, false})
	if max(currents(s, .Vbesat, {.Vbesat_Ic}), currents(s, .Vbe, {.Vbe_Ic, .Transfer_B})) >= 2 {
		m.rb = 0.01 / ic_top
		append(&drive, Fit_Param{&m.rb, 1e-5, 1e5, true})
	} else do append(left, "RB (a base-emitter voltage at one current)")
	if sheet_has_curve(s, {.Vbesat_Ic}, false) && sheet_has_curve(s, {.Vbe_Ic, .Transfer_B}, false) {
		m.re = 1e-3 / ic_top
		append(&drive, Fit_Param{&m.re, 1e-6, 1e4, true})
	}
	if sheet_has_curve(s, VBE_CURVES, true) || sheet_has_value(s, {.Vbe, .Vbesat}, true) {
		m.f.eg, m.f.xti = 1.11, 3 // silicon's XTI; EG fitted
		append(&drive, Fit_Param{&m.f.eg, 0.6, 2, false})
	} else do append(left, "the base-emitter voltage's temperature dependence (no VBE at another Tj)")
	// saturation, the Early effect and the knee's rise with VCE
	sats := currents(s, .Vcesat, SAT_CURVES)
	if sats > 0 {
		m.br = 2
		append(&sat, Fit_Param{&m.br, 1e-2, 1e3, true})
		if sats >= 2 {
			m.rc = 0.01 / ic_top
			append(&sat, Fit_Param{&m.rc, 1e-6, 1e4, true})
			if sheet_has_curve(s, {.Vcesat_Ic}, true) do append(&sat, Fit_Param{&m.rc_tc1, TC1_LO, TC1_HI, false})
		} else do append(left, "RC (VCE(sat) at one current)")
	} else do append(left, "the saturation voltage (no VCE(sat): an ideal one)")
	sheet_lsq_starts(s, gain[:], {.Hfe_Ic}, {.Hfe}, starts[:], 25)
	sheet_lsq(s, drive[:], VBE_CURVES, {.Vbe, .Vbesat}, 40)
	if sheet_has_curve(s, {.Output_B}, false) {
		m.vaf = 50
		append(&sat, Fit_Param{&m.vaf, 1, 1e4, true})
	} else do append(left, "the Early effect (no output characteristics)")
	if sheet_has_curve(s, {.Output_B, .Vcesat_Ib}, false) && gains >= 2 {
		m.pkf = 0.5
		append(&sat, Fit_Param{&m.pkf, 0, 2, false})
	}
	sheet_lsq(s, sat[:], SAT_CURVES, {.Vcesat}, 40)
	// --- all of it
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	for l in ([][dynamic]Fit_Param{gain, drive, sat}) do append(&ps, ..l[:])
	sheet_lsq(s, ps[:], BJT_DC_CURVES, DC_VALUES)
	// (what the fit drove out of the data's reach is not there)
	if m.ikf > 1e3 * ic_top do m.ikf, m.tikf = 0, 0
	if m.vaf > 5e3 do m.vaf = 0
	if m.ikf == 0 do m.pkf = 0
	if m.le.is < 2e-30 do m.le.is = 0
	for r in ([]^f64{&m.rb, &m.rc, &m.re}) do if r^ * ic_top < BJT_RES_MIN_V do r^ = 0
	if m.rc == 0 do m.rc_tc1 = 0
}

@(private = "file")
slice_temp :: proc(xs: ..f64) -> []f64 {
	out := make([]f64, len(xs), context.temp_allocator)
	copy(out, xs)
	return out
}

// The breakdowns: each junction's avalanche, and where the open base's is below the collector
// junction's, the multiplication that makes it so.
@(private = "file")
fit_breakdown :: proc(s: ^Datasheet, m: ^Bjt_Model, left: ^[dynamic]string) {
	fit_pn_avalanche(s, &m.be, breakdown(.Bvebo, .Ie, {}), left)
	ceo, has_ceo := sheet_value(s, .Bvceo)
	_, has_cbo := sheet_value(s, .Bvcbo)
	want := abs(value_nominal(ceo))
	if !has_cbo && !has_ceo {
		append(left, "the collector's breakdown (no V(BR)CBO or V(BR)CEO)")
		return
	}
	ic := abs(ceo.cond[.Ic])
	if !has_cbo {
		append(left, "the collector-base breakdown apart from the open base's (no V(BR)CBO: V(BR)CEO)")
		m.bc.bv, m.bc.ibv = want, ic / m.bf
		return
	}
	fit_pn_avalanche(s, &m.bc, breakdown(.Bvcbo, .Ic, {.Icbo}), left)
	if !has_ceo {
		append(left, "the open base's breakdown (no V(BR)CEO)")
		return
	}
	if want >= 0.99 * m.bc.bv do return
	At :: struct {
		m:        ^Bjt_Model,
		want, ic: f64,
	}
	at := At{m, want, ic}
	n := rising_root(&at, 1, 200, proc(at: ^At, n: f64) -> f64 {
		at.m.avn = n
		return bjt_bvceo(at.m, at.ic, T_REF) - at.want
	})
	m.avn = n
}

// The stored charge: TF and its rise with the current (fT), TR (the storage time).
@(private = "file")
fit_charge :: proc(s: ^Datasheet, m: ^Bjt_Model, left: ^[dynamic]string) {
	curve := sheet_has_curve(s, {.Ft_Ic}, false)
	if curve || sheet_has_value(s, {.Ft}) {
		top, ic := 0.0, 0.0
		for &c in s.curves {
			if c.kind == .Ft_Ic do for p in c.points do top, ic = max(top, abs(p[1])), max(ic, abs(p[0]))
		}
		if !curve do for v in s.values do if v.kind == .Ft do top = max(top, abs(value_nominal(v)))
		m.tf = 0.5 / (2 * math.PI * top)
		ps := make([dynamic]Fit_Param, context.temp_allocator)
		append(&ps, Fit_Param{&m.tf, 1e-14, 1e-5, true})
		if curve {
			m.itf = ic
			append(&ps, Fit_Param{&m.itf, 1e-6, 1e4, true})
		} else do append(left, "fT's fall at large currents (no fT curve)")
		sheet_lsq(s, ps[:], {.Ft_Ic}, {.Ft})
		if m.itf > 1e3 * ic do m.itf = 0
	} else do append(left, "the base's charge in the active region (no fT)")
	ts, has_ts := sheet_value(s, .Ts)
	if !has_ts {
		append(left, "the charge stored in saturation (no storage time ts)")
		return
	}
	At :: struct {
		s:    ^Datasheet,
		m:    ^Bjt_Model,
		v:    Sheet_Value,
		want: f64,
	}
	at := At{s, m, ts, abs(value_nominal(ts))}
	tr := rising_root(&at, 0, 1e-4, proc(at: ^At, tr: f64) -> f64 {
		at.m.tr = tr
		t, _ := bjt_value_y(at.s, at.v)
		return t - at.want
	})
	m.tr = tr
}

// The model's y at a curve's x, and its value for a datasheet's.
bjt_curve_y :: proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64 {
	m := bjt_of(s)
	a := bjt_at(m, cond_or(c.cond, .Tj, T_REF))
	of :: proc(c: ^Curve, k: Sheet_Cond) -> f64 {return abs(cond_need(c.cond, k))}
	#partial switch c.kind {
	case .Hfe_Ic:
		o := bjt_op(m, &a, .Ic_Vce, x, of(c, .Vce))
		if !c.normalized do return o.ic / o.ib
		ref, _ := sheet_hfe_ref(s, c)
		return o.ic / o.ib / ref
	case .Vbe_Ic: return bjt_op(m, &a, .Ic_Vce, x, of(c, .Vce)).vbe
	case .Vcesat_Ic: return bjt_op(m, &a, .Ic_Ib, x, x / of(c, .Ic_Ib)).vce
	case .Vbesat_Ic: return bjt_op(m, &a, .Ic_Ib, x, x / of(c, .Ic_Ib)).vbe
	case .Vcesat_Ib: return bjt_op(m, &a, .Ic_Ib, of(c, .Ic), x).vce
	case .Transfer_B: return bjt_op(m, &a, .Vbe_Vce, x, of(c, .Vce)).ic
	case .Output_B: return bjt_op(m, &a, .Ib_Vce, of(c, .Ib), x).ic
	case .Cob: return junction_c(m.bc.cjo, m.bc.vj, m.bc.m, x)
	case .Cib: return junction_c(m.be.cjo, m.be.vj, m.be.m, x)
	case .Ft_Ic: return bjt_ft(m, x, of(c, .Vce), a.tj)
	case .Zth: return zth_curve_y(&m.foster, c, x)
	}
	return nan()
}

// The base current at which a Vcesat_Ib curve's transistor has the collector-emitter voltage y.
bjt_curve_x :: proc(s: ^Datasheet, c: ^Curve, y: f64) -> f64 {
	if c.kind != .Vcesat_Ib do return nan()
	m := bjt_of(s)
	a := bjt_at(m, cond_or(c.cond, .Tj, T_REF))
	return bjt_op(m, &a, .Ic_Vce, abs(cond_need(c.cond, .Ic)), y).ib
}

bjt_value_y :: proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {
	if value_missing(v) != {} do return 0, false
	m := bjt_of(s)
	a := bjt_at(m, cond_or(v.cond, .Tj, T_REF))
	of :: proc(v: Sheet_Value, k: Sheet_Cond) -> f64 {return abs(cond_need(v.cond, k))}
	#partial switch v.kind {
	case .Hfe:
		o := bjt_op(m, &a, .Ic_Vce, of(v, .Ic), of(v, .Vce))
		return o.ic / o.ib, true
	case .Vbe: return bjt_op(m, &a, .Ic_Vce, of(v, .Ic), of(v, .Vce)).vbe, true
	case .Vcesat: return bjt_op(m, &a, .Ic_Ib, of(v, .Ic), of(v, .Ib)).vce, true
	case .Vbesat: return bjt_op(m, &a, .Ic_Ib, of(v, .Ic), of(v, .Ib)).vbe, true
	case .Bvceo: return bjt_bvceo(m, of(v, .Ic), a.tj), true
	case .Bvcbo: return a.bc.bv, true
	case .Bvebo: return m.be.bv * (1 + m.be.tbv * (a.tj - T_REF)), true
	case .Icbo: return leak_i(&m.leak, of(v, .Vcb), a.tj), true
	case .Ft: return bjt_ft(m, of(v, .Ic), of(v, .Vce), a.tj), true
	case .Cob: return junction_c(m.bc.cjo, m.bc.vj, m.bc.m, of(v, .Vcb)), true
	case .Cib: return junction_c(m.be.cjo, m.be.vj, m.be.m, of(v, .Veb)), true
	case .Ts: return bjt_ts(m, of(v, .Ic), of(v, .Ib), of(v, .Ib2), a.tj), true
	case .Rthjc, .Rthja: return foster_value(&m.foster, v.kind)
	}
	return 0, false
}
