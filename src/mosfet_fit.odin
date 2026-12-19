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

import "core:fmt"
import "core:math"
import "core:slice"

// The model fitted to a datasheet (Datasheet), part by part, each by Levenberg–Marquardt on
// the logarithms of the errors – from the datasheet alone. A part the datasheet does not give
// is not in the model (named in the report), and in a part only what its data determines is
// fitted, the rest left out (no mobility reduction, DIBL, velocity saturation, subthreshold
// slope, series resistance, voltage dependence or temperature dependence without data that
// shows it):
//   the channel – VGS(th), RDS(on), gfs, transfer, output and RDS(on) curves (the only part
//     a model needs: without it there is none);
//   its temperature – the same at other temperatures, Vth and RDS(on) against Tj;
//   the capacitances – Ciss, Coss, Crss (values or curves), the gate charge (its curve, Qg,
//     Qgs, Qgd: the test as mos_gate_charge works it out);
//   the body diode – VSD, its forward curve (at other temperatures: its temperature);
//   its recovery – Qrr and trr at their IF and di/dt (diode_recovery);
//   the avalanche – V(BR)DSS at its ID, against Tj;
//   the leakage – IDSS (at a second temperature: its temperature);
//   RG; the thermal network – RthJC or RthJA, Zth.

// ---------------------------------------------------------------------------
// Model quantities the datasheet gives

mos_gfs :: proc(m: ^Mos_Model, vds, id, tj: f64) -> f64 {
	v := mos_vgs_at(m, vds, id, tj)
	h := 1e-4
	return (mos_dc(m, v + h, vds, tj) - mos_dc(m, v - h, vds, tj)) / (2 * h)
}

// What a test measures at gate vg and x (VDS, or ID) with the leads r in series with the drain,
// and the power in the junction.
Mos_Measure :: proc(m: ^Mos_Model, vg, x, tj, r: f64) -> (y, power: f64)

mos_test_id :: proc(m: ^Mos_Model, vg, vds, tj, r: f64) -> (y, power: f64) {
	if r <= 0 {
		i := mos_dc(m, vg, vds, tj)
		return i, i * vds
	}
	with := m^
	with.rd, with.rd_tc1, with.rd_tc2 = 0, 0, 0
	with.rd = mos_at(m, tj).rd + r // (the leads stay cold)
	i := mos_dc(&with, vg, vds, tj)
	return i, i * (vds - i * r)
}

mos_test_rdson :: proc(m: ^Mos_Model, vg, id, tj, r: f64) -> (y, power: f64) {
	on := mos_rdson(m, vg, id, tj)
	return on + r, id * id * on
}

// A measurement in the datasheet's pulse: the junction test.zp warmer per watt.
mos_tested :: proc(m: ^Mos_Model, vg, x, tj, r: f64, measure: Mos_Measure) -> f64 {
	y, p := measure(m, vg, x, tj, r)
	if m.test.zp > 0 do for _ in 0 ..< 3 do y, p = measure(m, vg, x, min(tj + m.test.zp * max(p, 0), 250), r)
	return y
}

// The model's y for a curve's point x (and the value at 25 °C a normalized curve divides by).
curve_model_y :: proc(s: ^Datasheet, m: ^Mos_Model, c: ^Curve, x: f64) -> f64 {
	if curve_missing(c) != {} do return nan()
	tj := cond_or(c.cond, .Tj, T_REF)
	#partial switch c.kind {
	// (as the graph was measured: its leads, the junction warmed by the test's pulse)
	case .Transfer: return mos_tested(m, x, cond_need(c.cond, .Vds), tj, 0, mos_test_id)
	case .Output: return mos_tested(m, cond_need(c.cond, .Vgs), x, tj, m.test.r_out, mos_test_id)
	case .Rdson_Id: return mos_tested(m, cond_need(c.cond, .Vgs), max(x, 1e-6), tj, 0, mos_test_rdson)
	case .Rdson_Vgs: return mos_tested(m, x, cond_need(c.cond, .Id), tj, m.test.r_vgs, mos_test_rdson)
	case .Rdson_Tj:
		vgs, id := cond_need(c.cond, .Vgs), cond_need(c.cond, .Id)
		r := mos_rdson(m, vgs, id, x)
		return r / mos_rdson(m, vgs, id, T_REF) if c.normalized else r
	case .Vth_Tj:
		id := cond_need(c.cond, .Id)
		v := mos_vth(m, id, x)
		return v / mos_vth(m, id, T_REF) if c.normalized else v
	case .Ciss, .Coss, .Crss:
		ci, co, cr := mos_caps(m, x)
		return ci if c.kind == .Ciss else co if c.kind == .Coss else cr
	case .Diode: return mos_diode(m, x, tj)
	case .Bv_Tj:
		bv := m.bv * (1 + m.tbv * (x - T_REF))
		return bv / m.bv if c.normalized else bv
	case .Zth:
		z := foster_zth(&m.foster, x, cond_or(c.cond, .Duty, 0))
		return z / foster_rth(&m.foster) if c.normalized else z
	case .Gate_Charge:
		top := 0.0
		for p in c.points do top = max(top, abs(p[1]))
		g := mos_gate_charge(m, cond_need(c.cond, .Vdd), cond_need(c.cond, .Id), tj, gate_charge_top(1.05 * top))
		return gate_charge_vg(&g, x)
	}
	return nan()
}

// The model's value for a datasheet value (false: one it does not compute, or without its
// conditions).
mos_value_model :: proc(m: ^Mos_Model, v: Sheet_Value) -> (f64, bool) {
	if value_missing(v) != {} do return 0, false
	tj := cond_or(v.cond, .Tj, T_REF)
	#partial switch v.kind {
	case .Vth:
		if given(v.cond[.Vds]) do return mos_vgs_at(m, abs(v.cond[.Vds]), cond_need(v.cond, .Id), tj), true
		return mos_vth(m, cond_need(v.cond, .Id), tj), true
	case .Rdson: return mos_rdson(m, cond_need(v.cond, .Vgs), cond_need(v.cond, .Id), tj), true
	case .Gfs: return mos_gfs(m, cond_need(v.cond, .Vds), cond_need(v.cond, .Id), tj), true
	case .Ciss, .Coss, .Crss:
		ci, co, cr := mos_caps(m, cond_need(v.cond, .Vds))
		return ci if v.kind == .Ciss else co if v.kind == .Coss else cr, true
	case .Vsd: return mos_vsd(m, cond_need(v.cond, .Id), tj), true
	case .Rg: return m.rg, true
	case .Bvdss: return m.bv * (1 + m.tbv * (tj - T_REF)), true
	case .Rthjc, .Rthja: return foster_value(&m.foster, v.kind)
	case .Idss: return mos_dc(m, 0, cond_need(v.cond, .Vds), tj), true
	case .Qg, .Qgs, .Qgd:
		vgs := cond_need(v.cond, .Vgs) if v.kind == .Qg else 0
		g := mos_gate_charge(m, cond_need(v.cond, .Vdd), cond_need(v.cond, .Id), tj, gate_charge_top(vgs))
		if v.kind == .Qgs do return g.qgs, true
		if v.kind == .Qgd do return g.qgd, true
		return gate_charge_q(&g, vgs), true
	case .Qrr, .Trr:
		return pn_recovery_value(&m.body, v, .Id, v.kind == .Qrr), true
	}
	return 0, false
}

// The body diode on a MOSFET's sheet.
MOS_BODY := Pn_Sheet {
	name       = "the body diode",
	forward    = .Diode,
	vf         = .Vsd,
	trr        = .Trr,
	qrr        = .Qrr,
	vbr        = .Bvdss,
	leak       = .Idss,
	bv_curve   = {.Bv_Tj},
	if_        = .Id,
	ibr        = .Id,
	vr         = .Vds,
}

DC_CURVES :: bit_set[Curve_Kind]{.Transfer, .Output, .Rdson_Id, .Rdson_Vgs, .Rdson_Tj, .Vth_Tj}

// The first guesses of the channel (where the fit starts; it ends where the data says).
@(private = "file")
dc_start :: proc(s: ^Datasheet, m: ^Mos_Model) {
	m.vto, m.kp = 2, 1
	if v, ok := sheet_value(s, .Vth); ok do m.vto = abs(value_nominal(v))
	else {
		lowest := f64(1e9)
		for &c in s.curves do if c.kind == .Transfer do for p in c.points do lowest = min(lowest, abs(p[0]))
		if lowest < 1e8 do m.vto = lowest
	}
	// output curves (no Vth nor transfer curve): the threshold below their lowest VGS, the
	// channel's gain from their saturation (ID = KP/2·(VGS - VTO)²)
	low_vgs := f64(1e9)
	for &c in s.curves do if c.kind == .Output do low_vgs = min(low_vgs, abs(c.cond[.Vgs]))
	if low_vgs < 1e8 && m.vto > 0.8 * low_vgs {
		_, has_vth := sheet_value(s, .Vth)
		if !has_vth do m.vto = 0.6 * low_vgs
	}
	for &c in s.curves {
		if c.kind != .Output || abs(c.cond[.Vgs]) - m.vto < 0.2 do continue
		top := 0.0
		for p in c.points do top = max(top, abs(p[1]))
		ov := abs(c.cond[.Vgs]) - m.vto
		if abs(c.cond[.Vgs]) == low_vgs do m.kp = max(m.kp, 2 * top / (ov * ov))
	}
	if v, ok := sheet_value(s, .Rdson); ok {
		m.rd, m.rs = 0.5 * value_nominal(v), 0.1 * value_nominal(v)
		m.kp = 1 / (0.4 * value_nominal(v) * max(abs(v.cond[.Vgs]) - m.vto, 0.5))
	}
	// the transfer curve's top point: saturation
	for &c in s.curves {
		if c.kind != .Transfer || cond_hot(c.cond) do continue
		best := [2]f64{}
		for p in c.points do if abs(p[1]) > best[1] do best = {abs(p[0]), abs(p[1])}
		if best[0] > m.vto + 0.2 do m.kp = max(m.kp, 2 * best[1] / ((best[0] - m.vto) * (best[0] - m.vto)))
	}
	if m.rd == 0 do m.rd, m.rs = 0.3 / max(m.kp, 1e-3), 0.05 / max(m.kp, 1e-3)
}

// Fits the model to the sheet (its usable values and curves: sheet_fit), from them alone.
mos_fit :: proc(s: ^Datasheet) -> Fit_Result {
	s.model = mos_model_default()
	m := &s.model.(Mos_Model)
	m.pchan = s.p_type
	res: Fit_Result
	res.lines = make([dynamic]string, context.temp_allocator)
	res.left = make([dynamic]string, context.temp_allocator)
	res.notes = make([dynamic]string, context.temp_allocator)
	left := &res.left
	// (first: how much a test pulse may warm the junction)
	fit_thermal(s, &m.foster, left, &res.notes)
	// --- the channel: what it needs, then what its data shows
	transfer := sheet_count_curves(s, .Transfer, false)
	outputs := sheet_count_curves(s, .Output, false)
	rdson_curves := sheet_has_curve(s, {.Rdson_Id, .Rdson_Vgs}, false)
	// RDS(on) at three VGS or more shows the threshold too (VTO, KP and RD from them)
	threshold := sheet_has_value(s, {.Vth}) || transfer > 0 || outputs >= 2 || sheet_has_curve(s, {.Vth_Tj, .Rdson_Vgs}, false) || sheet_distinct(s, .Rdson, .Vgs) >= 3
	on_state := sheet_has_value(s, {.Rdson, .Gfs}) || transfer > 0 || outputs > 0 || rdson_curves
	if !threshold || !on_state {
		res.err = "The channel needs the datasheet's threshold (VGS(th), or a transfer curve, or output curves at two VGS) and its on state (RDS(on), gfs, a transfer, output or RDS(on) curve), with their conditions."
		return res
	}
	dc_start(s, m)
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&m.vto, 0.05, 20, false}, Fit_Param{&m.kp, 1e-4, 1e6, true})
	// the series resistance and mobility reduction: RDS(on) at more than one VGS
	multi_vgs := sheet_distinct(s, .Rdson, .Vgs) >= 2 || sheet_has_curve(s, {.Rdson_Vgs}, false) || outputs >= 2 || transfer > 0
	if multi_vgs do append(&ps, Fit_Param{&m.rd, 1e-7, 1e3, true})
	else do m.rd = 0
	shape := transfer > 0 || outputs >= 2 || sheet_has_curve(s, {.Rdson_Vgs}, false)
	if !shape do m.theta = 0
	// the subthreshold slope: a transfer curve; DIBL and velocity saturation: output curves
	if transfer > 0 do append(&ps, Fit_Param{&m.xn, 1, 6, false})
	if outputs > 0 do append(&ps, Fit_Param{&m.dibl, 1e-7, 0.05, true})
	// RS apart from RD: the transfer curve's top (the drive the current takes from the gate)
	if transfer > 0 && multi_vgs do append(&ps, Fit_Param{&m.rs, 1e-7, 1e3, true})
	else do m.rs = 0
	if !multi_vgs do append(left, "RD, RS (RDS(on) at one VGS only: the channel's)")
	// temperature: Vth and RDS(on) elsewhere than 25 °C
	hot_vth := sheet_has_curve(s, {.Vth_Tj}, true) || sheet_has_value(s, {.Vth}, true) || sheet_count_curves(s, .Transfer, true) > 0
	hot_on := sheet_has_curve(s, {.Rdson_Tj}, true) || sheet_has_value(s, {.Rdson}, true) || sheet_count_curves(s, .Transfer, true) > 0 || sheet_count_curves(s, .Output, true) > 0
	if hot_vth do append(&ps, Fit_Param{&m.tcv, -0.05, 0.05, false})
	else do append(left, "Vth's temperature dependence (no Vth or transfer data at another Tj)")
	if hot_on {
		append(&ps, Fit_Param{&m.bex, -1, 4, false})
		if multi_vgs && sheet_has_curve(s, {.Rdson_Tj}, true) do append(&ps, Fit_Param{&m.rd_tc1, TC1_LO, TC1_HI, false}, Fit_Param{&m.rd_tc2, TC2_LO, TC2_HI, false})
	} else do append(left, "RDS(on)'s temperature dependence (no RDS(on) or on-state data at another Tj)")
	// a few starts where the mobility and velocity terms are free: they find different valleys
	thetas := []f64{0.02, 0.2} if shape else []f64{0}
	vcs := []f64{1, 100} if outputs > 0 else []f64{0}
	if shape do append(&ps, Fit_Param{&m.theta, 1e-5, 5, true})
	if outputs > 0 do append(&ps, Fit_Param{&m.vc, 0.02, 1e3, true}, Fit_Param{&m.knee, 1, 12, true})
	if transfer > 0 do m.xn = 1.5
	if outputs > 0 do m.dibl = 1e-3
	// how the graphs were measured, where the sheet's RDS(on) (a typical one, or against ID)
	// shows it apart from them
	{
		table := f64(max(f64))
		for v in s.values do if v.kind == .Rdson && value_has(v, .Typ) do table = min(table, abs(v.value[.Typ]))
		for &c in s.curves do if c.kind == .Rdson_Id && !cond_hot(c.cond) do for p in c.points do table = min(table, abs(p[1]))
		lead :: proc(ps: ^[dynamic]Fit_Param, r: ^f64, table: f64) {
			r^ = 0.1 * table
			append(ps, Fit_Param{r, 0, table, false})
		}
		if table < max(f64) && multi_vgs {
			if outputs > 0 do lead(&ps, &m.test.r_out, table)
			if sheet_has_curve(s, {.Rdson_Vgs}, false) do lead(&ps, &m.test.r_vgs, table)
		}
		// the pulse: within what the part's thermal impedance lets it rise by in a millisecond
		if m.nth > 0 && hot_on && (outputs > 0 || transfer > 0 || sheet_has_curve(s, {.Rdson_Id}, false)) {
			top := foster_zth(&m.foster, 1e-3) if sheet_has_curve(s, {.Zth}, false) else 0.1 * foster_rth(&m.foster)
			m.test.zp = 0.1 * top
			append(&ps, Fit_Param{&m.test.zp, 0, top, false})
		}
	}
	// (the starts without the pulse's heat, the last parameter: many times the work)
	zp := m.test.zp
	starting := ps[:len(ps) - 1] if zp > 0 else ps[:]
	m.test.zp = 0
	start := m^
	best, best_cost := m^, max(f64)
	for th in thetas do for vc in vcs {
		m^ = start
		m.theta, m.vc = th, vc
		cst := sheet_lsq(s, starting, DC_CURVES, {.Vth, .Rdson, .Gfs}, 25)
		if cst < best_cost do best, best_cost = m^, cst
	}
	m^ = best
	m.test.zp = zp
	sheet_lsq(s, ps[:], DC_CURVES, {.Vth, .Rdson, .Gfs})
	// (what the fit drove out of the curves' reach is not there)
	if m.vc > 200 do m.vc = 0
	if m.theta < 1e-4 do m.theta = 0
	for r in ([]^f64{&m.rd, &m.rs}) do if r^ < 2e-7 do r^ = 0
	mos_test_text(s, m, &res.notes)

	// --- RG
	if v, ok := sheet_value(s, .Rg); ok do m.rg = value_nominal(v)
	else do append(left, "RG")

	// --- avalanche: V(BR)DSS at its ID, against Tj
	fit_pn_avalanche(s, &m.body, MOS_BODY, left)

	// --- capacitances: what each datasheet item shows
	{
		crss_curve := sheet_has_curve(s, {.Crss}, false) || sheet_distinct(s, .Crss, .Vds) >= 2
		gc_curve := sheet_has_curve(s, {.Gate_Charge}, false)
		has_cgd := crss_curve || gc_curve || sheet_has_value(s, {.Crss, .Qgd, .Qg})
		has_cgs := sheet_has_curve(s, {.Ciss}, false) || gc_curve || sheet_has_value(s, {.Ciss, .Qgs, .Qg})
		coss_curve := sheet_has_curve(s, {.Coss}, false) || sheet_distinct(s, .Coss, .Vds) >= 2
		has_cds := coss_curve || sheet_has_value(s, {.Coss})
		if has_cgd || has_cgs || has_cds {
			cap_start(s, m)
			qs := make([dynamic]Fit_Param, context.temp_allocator)
			if has_cgs do append(&qs, Fit_Param{&m.cgs, 1e-15, 1e-5, true})
			else do m.cgs = 0
			// CGI apart from CGS: Ciss has the channel off, the gate charge has it on
			gate := gc_curve || sheet_has_value(s, {.Qg, .Qgs})
			if has_cgs && gate && (sheet_has_curve(s, {.Ciss}, false) || sheet_has_value(s, {.Ciss})) do append(&qs, Fit_Param{&m.cgi, 1e-18, 1e-5, true})
			else do m.cgi = 0
			if has_cgd do append(&qs, Fit_Param{&m.cgd0, 1e-16, 1e-5, true})
			else do m.cgd0 = 0
			// Cgd's fall with VDS: a Crss or gate charge curve shows it; else a constant Cgd
			if has_cgd && (crss_curve || gc_curve) do append(&qs, Fit_Param{&m.vjgd, 1e-3, 50, true}, Fit_Param{&m.mgd, 0.05, 2, false})
			else do m.vjgd, m.mgd = 0, 0
			// COX: the gate above the drain, in the gate charge past its plateau. Where it starts
			// and how softly: a gate charge curve, or Crss near 0 V
			if has_cgd && gate do append(&qs, Fit_Param{&m.cox, 1e-18, 1e-5, true})
			else do m.cox = 0
			if m.cox > 0 && gc_curve do append(&qs, Fit_Param{&m.vfgd, -2, 10, false}, Fit_Param{&m.wgd, 0.05, 3, true})
			if has_cds do append(&qs, Fit_Param{&m.cjo, 1e-15, 1e-5, true})
			else do m.cjo = 0
			if has_cds && coss_curve do append(&qs, Fit_Param{&m.vj, 0.05, 20, true}, Fit_Param{&m.m, 0.05, 2, false})
			else do m.vj, m.m = 1, 0 // a constant Cds
			// Crss near 0 V: the depletion's own steepness, or COX's end just there
			at := m^
			best, best_cost = m^, max(f64)
			for near in ([]bool{false, true} if m.cox > 0 && gc_curve else []bool{false}) {
				m^ = at
				if near do m.cgd0, m.cox, m.vfgd = 0.5 * at.cgd0, 0.6 * at.cgd0, -0.3
				cst := sheet_lsq(s, qs[:], CAP_CURVES + {.Gate_Charge}, {.Ciss, .Coss, .Crss, .Qg, .Qgs, .Qgd})
				if cst < best_cost do best, best_cost = m^, cst
			}
			m^ = best
			if !has_cgs do append(left, "Cgs (no Ciss or gate charge)")
			if !has_cgd do append(left, "Cgd (no Crss or gate charge)")
			else if m.vjgd == 0 do append(left, "Cgd's fall with VDS (Crss at one VDS, no Crss or gate charge curve: a constant Cgd)")
			if !has_cds do append(left, "Cds (no Coss)")
			else if !coss_curve do append(left, "Cds's fall with VDS (Coss at one VDS: a constant Cds)")
		} else do append(left, "capacitances (no Ciss, Coss, Crss or gate charge)")
	}

	// --- body diode: VSD, its forward curve, at other temperatures; its reverse recovery
	if !fit_pn_forward(s, &m.body, MOS_BODY, left) do append(left, "body diode (no VSD or forward curve)")
	fit_pn_recovery(s, &m.body, MOS_BODY, left)

	// --- drain leakage: what IDSS has beyond the channel's and the diode's
	{
		extra :: proc(m: ^Mos_Model, v: Sheet_Value) -> (vds, tj, i: f64) {
			vds, tj = abs(v.cond[.Vds]), cond_or(v.cond, .Tj, T_REF)
			return vds, tj, abs(value_nominal(v)) - (mos_dc(m, 0, vds, tj) - mos_leak(m, vds, tj))
		}
		cold, has_cold := sheet_value(s, .Idss)
		hot, has_hot := sheet_value(s, .Idss, true)
		if has_cold {
			vds, _, i := extra(m, cold)
			if i > 0 do m.rleak = vds / i
		}
		if has_hot {
			vds, tj, i := extra(m, hot)
			if i > 0 && m.rleak > 0 do m.tleak = math.ln(i * m.rleak / vds) / (tj - T_REF)
			else if i > 0 && !has_cold do m.rleak = vds / i
		}
		if !has_cold && !has_hot do append(left, "drain leakage (no IDSS)")
		else if !(has_cold && has_hot) do append(left, "the leakage's temperature dependence (IDSS at one Tj)")
	}

	return res
}

@(private = "file")
cap_start :: proc(s: ^Datasheet, m: ^Mos_Model) {
	// the values at the highest and lowest VDS of each curve
	lo_v, hi_v: [3]f64 // Ciss Coss Crss at the low and high end
	lo_x, hi_x := [3]f64{1e9, 1e9, 1e9}, [3]f64{-1, -1, -1}
	for &c in s.curves {
		i := -1
		#partial switch c.kind {
		case .Ciss: i = 0
		case .Coss: i = 1
		case .Crss: i = 2
		}
		if i < 0 do continue
		for p in c.points {
			x, y := abs(p[0]), abs(p[1])
			if x < lo_x[i] do lo_x[i], lo_v[i] = x, y
			if x > hi_x[i] do hi_x[i], hi_v[i] = x, y
		}
	}
	for v in s.values {
		i := -1
		#partial switch v.kind {
		case .Ciss: i = 0
		case .Coss: i = 1
		case .Crss: i = 2
		}
		if i < 0 do continue
		x := abs(v.cond[.Vds])
		if x > hi_x[i] do hi_x[i], hi_v[i] = x, abs(value_nominal(v))
		if x < lo_x[i] do lo_x[i], lo_v[i] = x, abs(value_nominal(v))
	}
	crss_hi := hi_v[2] if hi_v[2] > 0 else 0.05 * max(hi_v[0], 1e-10)
	crss_lo := lo_v[2] if lo_v[2] > 0 else 5 * crss_hi
	m.cgd0 = crss_lo if lo_x[2] < hi_x[2] else crss_hi
	m.vjgd, m.mgd = 0.7, 0.5
	m.cox, m.vfgd, m.wgd = 2 * crss_lo, 0.5, 0.2
	ciss := hi_v[0] if hi_v[0] > 0 else 20 * crss_hi
	m.cgs = max(ciss - crss_hi, 0.5 * ciss)
	m.cgi = 0.1 * m.cgs
	coss_lo := lo_v[1] if lo_v[1] > 0 else 0.3 * ciss
	m.cjo = max(coss_lo - crss_lo, 0.1 * coss_lo)
	m.vj, m.m = 0.7, 0.5
	if hi_v[0] == 0 && hi_v[2] == 0 do gate_charge_start(s, m)
}

// No Ciss or Crss: Cgs and Cgd from the gate charge – below the plateau the gate charges
// Cgs + Cgd at VDD (q/VGS), above it Cgs + Cox (its slope).
@(private = "file")
gate_charge_start :: proc(s: ^Datasheet, m: ^Mos_Model) {
	c_below, c_above := 0.0, 0.0
	for &c in s.curves {
		if c.kind != .Gate_Charge || len(c.points) < 3 do continue
		vpl := mos_vgs_at(m, abs(c.cond[.Vdd]), abs(c.cond[.Id]), cond_or(c.cond, .Tj, T_REF))
		pts := make([][2]f64, len(c.points), context.temp_allocator)
		for p, i in c.points do pts[i] = curve_point(&c, p)
		slice.sort_by(pts, proc(a, b: [2]f64) -> bool {return a[0] < b[0]})
		for p in pts do if p[1] < 0.8 * vpl && p[1] > 0.2 * vpl do c_below = p[0] / p[1]
		a, b := pts[len(pts) - 2], pts[len(pts) - 1]
		if a[1] > 1.15 * vpl && b[1] > a[1] do c_above = (b[0] - a[0]) / (b[1] - a[1])
	}
	qg, qgs, qgd, vgs, vpl := 0.0, 0.0, 0.0, 0.0, 0.0
	for v in s.values {
		#partial switch v.kind {
		case .Qg: qg, vgs = abs(value_nominal(v)), abs(v.cond[.Vgs])
		case .Qgs:
			qgs = abs(value_nominal(v))
			vpl = mos_vgs_at(m, abs(v.cond[.Vdd]), abs(v.cond[.Id]), T_REF)
		case .Qgd: qgd = abs(value_nominal(v))
		}
	}
	if c_below == 0 && qgs > 0 && vpl > 0 do c_below = qgs / vpl
	if c_above == 0 && qg > qgs + qgd && vgs > vpl && vpl > 0 do c_above = (qg - qgs - qgd) / (vgs - vpl)
	if c_below == 0 && qg > 0 && vgs > 0 do c_below = 0.5 * qg / vgs
	if c_below == 0 do return
	m.cgs = 0.9 * c_below
	m.cgd0 = 0.1 * c_below
	m.cox = max(c_above - m.cgs, 0.2 * c_below) if c_above > 0 else 0.5 * c_below
}

// What the fit found of how the graphs were measured, and where the sheet's graphs give one
// quantity twice and differ.
@(private = "file")
mos_test_text :: proc(s: ^Datasheet, m: ^Mos_Model, notes: ^[dynamic]string) {
	if m.test.r_out > 1e-3 * m.rd do append(notes, fmt.tprintf("the output characteristics have %s more than RDS(on) (the test's leads: drawn with it, not in the model)", show_quantity(m.test.r_out, "Ω")))
	else do m.test.r_out = 0
	if m.test.r_vgs > 1e-3 * m.rd do append(notes, fmt.tprintf("RDS(on) against VGS has %s more than RDS(on) (the test's leads: drawn with it, not in the model)", show_quantity(m.test.r_vgs, "Ω")))
	else do m.test.r_vgs = 0
	if m.test.zp > 1e-4 * foster_rth(&m.foster) do append(notes, fmt.tprintf("the graphs' test pulse warms the junction by %s per watt (drawn with it, not in the model)", show_quantity(m.test.zp, "°C")))
	else do m.test.zp = 0
	// ID at one VGS and VDS: in the output characteristics and the transfer characteristic
	for &o in s.curves do if o.kind == .Output {
		vgs, tj := abs(o.cond[.Vgs]), cond_or(o.cond, .Tj, T_REF)
		for &c in s.curves do if c.kind == .Transfer && abs(cond_or(c.cond, .Tj, T_REF) - tj) < 5 {
			vds := abs(c.cond[.Vds])
			// (an output curve often ends a little before the transfer's VDS)
			end := 0.0
			for p in o.points do end = max(end, abs(p[0]))
			a, oka := curve_at(&o, min(vds, end) if end > 0.95 * vds else vds)
			b, okb := curve_at(&c, vgs)
			if !oka || !okb || min(a, b) < 0.1 * curve_scale(&c).ymax || abs(a / b - 1) < 0.08 do continue
			line := fmt.tprintf("the datasheet's graphs differ: ID at VGS %s, VDS %s is %s in the output characteristics, %s in the transfer characteristic", show_quantity(vgs, "V"), show_quantity(vds, "V"), show_quantity(a, "A"), show_quantity(b, "A"))
			// another temperature's line has it: the lines cross, and were followed to the other
			for &h in s.curves do if h.kind == .Transfer && abs(cond_or(h.cond, .Tj, T_REF) - tj) >= 5 {
				if x, ok := curve_at(&h, vgs); ok && abs(abs(h.cond[.Vds]) - vds) < 1e-6 && abs(x / a - 1) < 0.25 * abs(b / a - 1) do line = fmt.tprintf("%s (its %s line has %s: check that the lines are not swapped where they cross)", line, show_quantity(cond_or(h.cond, .Tj, T_REF), "°C"), show_quantity(x, "A"))
			}
			append(notes, line)
		}
	}
}
