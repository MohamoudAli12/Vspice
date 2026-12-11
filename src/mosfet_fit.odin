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
//   its recovery – Qrr and trr at their IF and di/dt (mos_recovery);
//   the avalanche – V(BR)DSS at its ID, against Tj;
//   the leakage – IDSS (at a second temperature: its temperature);
//   RG; the thermal network – RthJC, Zth.

@(private = "file")
Fit_Ctx :: struct {
	s:      ^Datasheet,
	m:      ^Mos_Model,
	params: []Fit_Param,
	res:    proc(c: ^Fit_Ctx, out: ^[dynamic]f64),
}

// Levenberg–Marquardt over c.params (lsq_fit) with c's residuals; the final cost.
@(private = "file")
lm :: proc(c: ^Fit_Ctx, max_iter := 120) -> f64 {
	res :: proc(data: rawptr, out: ^[dynamic]f64) {
		c := (^Fit_Ctx)(data)
		c.res(c, out)
	}
	return lsq_fit(c.params, res, c, max_iter)
}

// ---------------------------------------------------------------------------
// Model quantities the datasheet gives

mos_gfs :: proc(m: ^Mos_Model, vds, id, tj: f64) -> f64 {
	v := mos_vgs_at(m, vds, id, tj)
	h := 1e-4
	return (mos_dc(m, v + h, vds, tj) - mos_dc(m, v - h, vds, tj)) / (2 * h)
}

// A condition the value or curve has (sheet_fit uses only those that have theirs).
@(private = "file")
need :: proc(c: [Sheet_Cond]f64, k: Sheet_Cond) -> f64 {return cond_or(c, k, nan())}

// The model's y for a curve's point x (and the value at 25 °C a normalized curve divides by).
curve_model_y :: proc(s: ^Datasheet, m: ^Mos_Model, c: ^Curve, x: f64) -> f64 {
	if curve_missing(c) != {} do return nan()
	tj := cond_or(c.cond, .Tj, T_REF)
	#partial switch c.kind {
	case .Transfer: return mos_dc(m, x, need(c.cond, .Vds), tj)
	case .Output: return mos_dc(m, need(c.cond, .Vgs), x, tj)
	case .Rdson_Id: return mos_rdson(m, need(c.cond, .Vgs), max(x, 1e-6), tj)
	case .Rdson_Vgs: return mos_rdson(m, x, need(c.cond, .Id), tj)
	case .Rdson_Tj:
		vgs, id := need(c.cond, .Vgs), need(c.cond, .Id)
		r := mos_rdson(m, vgs, id, x)
		return r / mos_rdson(m, vgs, id, T_REF) if c.normalized else r
	case .Vth_Tj:
		id := need(c.cond, .Id)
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
		z := mos_zth(m, x, cond_or(c.cond, .Duty, 0))
		return z / mos_rthjc(m) if c.normalized else z
	case .Gate_Charge:
		top := 0.0
		for p in c.points do top = max(top, abs(p[1]))
		g := mos_gate_charge(m, need(c.cond, .Vdd), need(c.cond, .Id), tj, gate_charge_top(1.05 * top))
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
		if given(v.cond[.Vds]) do return mos_vgs_at(m, abs(v.cond[.Vds]), need(v.cond, .Id), tj), true
		return mos_vth(m, need(v.cond, .Id), tj), true
	case .Rdson: return mos_rdson(m, need(v.cond, .Vgs), need(v.cond, .Id), tj), true
	case .Gfs: return mos_gfs(m, need(v.cond, .Vds), need(v.cond, .Id), tj), true
	case .Ciss, .Coss, .Crss:
		ci, co, cr := mos_caps(m, need(v.cond, .Vds))
		return ci if v.kind == .Ciss else co if v.kind == .Coss else cr, true
	case .Vsd: return mos_vsd(m, need(v.cond, .Id), tj), true
	case .Rg: return m.rg, true
	case .Bvdss: return m.bv * (1 + m.tbv * (tj - T_REF)), true
	case .Rthjc: return mos_rthjc(m), true
	case .Idss: return mos_dc(m, 0, need(v.cond, .Vds), tj), true
	case .Qg, .Qgs, .Qgd:
		vgs := need(v.cond, .Vgs) if v.kind == .Qg else 0
		g := mos_gate_charge(m, need(v.cond, .Vdd), need(v.cond, .Id), tj, gate_charge_top(vgs))
		if v.kind == .Qgs do return g.qgs, true
		if v.kind == .Qgd do return g.qgd, true
		return gate_charge_q(&g, vgs), true
	case .Qrr, .Trr:
		q, t, _ := mos_recovery(m.tt, m.tm, need(v.cond, .Id), need(v.cond, .Didt))
		return q if v.kind == .Qrr else t, true
	}
	return 0, false
}

@(private = "file")
curve_res :: proc(c: ^Fit_Ctx, cv: ^Curve, out: ^[dynamic]f64, weight := 1.0) {
	if len(cv.points) == 0 do return
	w := weight / math.sqrt(f64(len(cv.points)))
	if !curve_log_err(cv.kind) do w *= 3
	from := len(out)
	curve_point_errs(c.s, cv, out) // (c.m is the sheet's model, the one being fitted)
	for &e in out[from:] do e *= w
}

// A row's residuals: the model from its target (value_target), and from its min and max
// (nothing while the model keeps them).
@(private = "file")
value_res :: proc(c: ^Fit_Ctx, v: Sheet_Value, out: ^[dynamic]f64) {
	x, ok := mos_value_model(c.m, v)
	if !ok do return
	res :: proc(k: Sheet_Value_Kind, x, d: f64) -> f64 {
		W :: 3.0 // a value counts as a whole curve, and more
		#partial switch k {
		case .Vth, .Vsd: return W * (x - abs(d)) / abs(d) * 4
		case .Gfs: return 0.5 * W * math.ln(max(x, 1e-9) / abs(d))
		}
		return W * math.ln(max(x, 1e-18) / abs(d))
	}
	if t, has := value_target(c.s, v); has do append(out, res(v.kind, x, t))
	for l in VALUE_BOUNDS do if value_has(v, l) do append(out, 0 if within_limit(v, l, x) else res(v.kind, x, v.value[l]))
}

// ---------------------------------------------------------------------------
// What the datasheet gives

@(private = "file")
is_hot :: proc(cond: [Sheet_Cond]f64) -> bool {return abs(cond_or(cond, .Tj, T_REF) - T_REF) > 10}

@(private = "file")
has_curve :: proc(s: ^Datasheet, kinds: bit_set[Curve_Kind], hot: bool) -> bool {
	for &c in s.curves {
		if c.kind not_in kinds || len(c.points) == 0 do continue
		if !hot || is_hot(c.cond) || c.kind in TJ_CURVES do return true
	}
	return false
}

@(private = "file")
count_curves :: proc(s: ^Datasheet, k: Curve_Kind, hot: bool) -> int {
	n := 0
	for &c in s.curves do if c.kind == k && len(c.points) > 0 && is_hot(c.cond) == hot do n += 1
	return n
}

@(private = "file")
value_of :: proc(s: ^Datasheet, k: Sheet_Value_Kind, hot := false) -> (Sheet_Value, bool) {
	for v in s.values do if v.kind == k && is_hot(v.cond) == hot do return v, true
	return {}, false
}

@(private = "file")
has_value :: proc(s: ^Datasheet, ks: bit_set[Sheet_Value_Kind], hot := false) -> bool {
	for v in s.values do if v.kind in ks && is_hot(v.cond) == hot do return true
	return false
}

// How many different values of condition k the values of kind vk are given at.
@(private = "file")
distinct_conds :: proc(s: ^Datasheet, vk: Sheet_Value_Kind, k: Sheet_Cond) -> int {
	seen: [8]f64
	n := 0
	for v in s.values {
		if v.kind != vk || is_hot(v.cond) do continue
		x := abs(v.cond[k])
		dup := false
		for i in 0 ..< n do if abs(seen[i] - x) <= 1e-9 * max(x, 1) do dup = true
		if !dup && n < len(seen) {
			seen[n] = x
			n += 1
		}
	}
	return n
}

DC_CURVES :: bit_set[Curve_Kind]{.Transfer, .Output, .Rdson_Id, .Rdson_Vgs, .Rdson_Tj, .Vth_Tj}

@(private = "file")
dc_res :: proc(c: ^Fit_Ctx, out: ^[dynamic]f64) {
	for &cv in c.s.curves do if cv.kind in DC_CURVES do curve_res(c, &cv, out)
	for v in c.s.values do #partial switch v.kind {
	case .Vth, .Rdson, .Gfs: value_res(c, v, out)
	}
}

@(private = "file")
cap_res :: proc(c: ^Fit_Ctx, out: ^[dynamic]f64) {
	for &cv in c.s.curves do if cv.kind in CAP_CURVES || cv.kind == .Gate_Charge do curve_res(c, &cv, out)
	for v in c.s.values do #partial switch v.kind {
	case .Ciss, .Coss, .Crss, .Qg, .Qgs, .Qgd: value_res(c, v, out)
	}
}

@(private = "file")
diode_res :: proc(c: ^Fit_Ctx, out: ^[dynamic]f64) {
	for &cv in c.s.curves do if cv.kind == .Diode do curve_res(c, &cv, out)
	for v in c.s.values do if v.kind == .Vsd do value_res(c, v, out)
}

@(private = "file")
zth_res :: proc(c: ^Fit_Ctx, out: ^[dynamic]f64) {
	for &cv in c.s.curves do if cv.kind == .Zth do curve_res(c, &cv, out)
	for v in c.s.values do if v.kind == .Rthjc do value_res(c, v, out)
}

// The first guesses of the channel (where the fit starts; it ends where the data says).
@(private = "file")
dc_start :: proc(s: ^Datasheet, m: ^Mos_Model) {
	m.vto, m.kp = 2, 1
	if v, ok := value_of(s, .Vth); ok do m.vto = abs(value_nominal(v))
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
		_, has_vth := value_of(s, .Vth)
		if !has_vth do m.vto = 0.6 * low_vgs
	}
	for &c in s.curves {
		if c.kind != .Output || abs(c.cond[.Vgs]) - m.vto < 0.2 do continue
		top := 0.0
		for p in c.points do top = max(top, abs(p[1]))
		ov := abs(c.cond[.Vgs]) - m.vto
		if abs(c.cond[.Vgs]) == low_vgs do m.kp = max(m.kp, 2 * top / (ov * ov))
	}
	if v, ok := value_of(s, .Rdson); ok {
		m.rd, m.rs = 0.5 * value_nominal(v), 0.1 * value_nominal(v)
		m.kp = 1 / (0.4 * value_nominal(v) * max(abs(v.cond[.Vgs]) - m.vto, 0.5))
	}
	// the transfer curve's top point: saturation
	for &c in s.curves {
		if c.kind != .Transfer || is_hot(c.cond) do continue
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
	left := &res.left
	c := Fit_Ctx{s = s, m = m}
	fit :: proc(c: ^Fit_Ctx, ps: []Fit_Param, r: proc(c: ^Fit_Ctx, out: ^[dynamic]f64)) -> f64 {
		c.params, c.res = ps, r
		return lm(c)
	}

	// --- the channel: what it needs, then what its data shows
	transfer := count_curves(s, .Transfer, false)
	outputs := count_curves(s, .Output, false)
	rdson_curves := has_curve(s, {.Rdson_Id, .Rdson_Vgs}, false)
	// RDS(on) at three VGS or more shows the threshold too (VTO, KP and RD from them)
	threshold := has_value(s, {.Vth}) || transfer > 0 || outputs >= 2 || has_curve(s, {.Vth_Tj, .Rdson_Vgs}, false) || distinct_conds(s, .Rdson, .Vgs) >= 3
	on_state := has_value(s, {.Rdson, .Gfs}) || transfer > 0 || outputs > 0 || rdson_curves
	if !threshold || !on_state {
		res.err = "The channel needs the datasheet's threshold (VGS(th), or a transfer curve, or output curves at two VGS) and its on state (RDS(on), gfs, a transfer, output or RDS(on) curve), with their conditions."
		return res
	}
	dc_start(s, m)
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&m.vto, 0.05, 20, false}, Fit_Param{&m.kp, 1e-4, 1e6, true})
	// the series resistance and mobility reduction: RDS(on) at more than one VGS
	multi_vgs := distinct_conds(s, .Rdson, .Vgs) >= 2 || has_curve(s, {.Rdson_Vgs}, false) || outputs >= 2 || transfer > 0
	if multi_vgs do append(&ps, Fit_Param{&m.rd, 1e-7, 1e3, true})
	else do m.rd = 0
	shape := transfer > 0 || outputs >= 2 || has_curve(s, {.Rdson_Vgs}, false)
	if !shape do m.theta = 0
	// the subthreshold slope: a transfer curve; DIBL and velocity saturation: output curves
	if transfer > 0 do append(&ps, Fit_Param{&m.xn, 1, 6, false})
	if outputs > 0 do append(&ps, Fit_Param{&m.dibl, 1e-7, 0.05, true})
	// RS apart from RD: the transfer curve's top (the drive the current takes from the gate)
	if transfer > 0 && multi_vgs do append(&ps, Fit_Param{&m.rs, 1e-7, 1e3, true})
	else do m.rs = 0
	if !multi_vgs do append(left, "RD, RS (RDS(on) at one VGS only: the channel's)")
	// temperature: Vth and RDS(on) elsewhere than 25 °C
	hot_vth := has_curve(s, {.Vth_Tj}, true) || has_value(s, {.Vth}, true) || count_curves(s, .Transfer, true) > 0
	hot_on := has_curve(s, {.Rdson_Tj}, true) || has_value(s, {.Rdson}, true) || count_curves(s, .Transfer, true) > 0 || count_curves(s, .Output, true) > 0
	if hot_vth do append(&ps, Fit_Param{&m.tcv, -0.05, 0.05, false})
	else do append(left, "Vth's temperature dependence (no Vth or transfer data at another Tj)")
	if hot_on {
		append(&ps, Fit_Param{&m.bex, -1, 4, false})
		if multi_vgs && has_curve(s, {.Rdson_Tj}, true) do append(&ps, Fit_Param{&m.rd_tc1, -0.02, 0.05, false}, Fit_Param{&m.rd_tc2, -1e-4, 1e-4, false})
	} else do append(left, "RDS(on)'s temperature dependence (no RDS(on) or on-state data at another Tj)")
	// a few starts where the mobility and velocity terms are free: they find different valleys
	thetas := []f64{0.02, 0.2} if shape else []f64{0}
	vmaxes := []f64{3e4, 1e7} if outputs > 0 else []f64{0}
	if shape do append(&ps, Fit_Param{&m.theta, 1e-5, 5, true})
	if outputs > 0 do append(&ps, Fit_Param{&m.vmax, 1e3, 1e9, true})
	if transfer > 0 do m.xn = 1.5
	if outputs > 0 do m.dibl = 1e-3
	start := m^
	best, best_cost := m^, max(f64)
	for th in thetas do for vm in vmaxes {
		m^ = start
		m.theta, m.vmax = th, vm
		cst := fit(&c, ps[:], dc_res)
		if cst < best_cost do best, best_cost = m^, cst
	}
	m^ = best

	// --- RG
	if v, ok := value_of(s, .Rg); ok do m.rg = value_nominal(v)
	else do append(left, "RG")

	// --- avalanche: V(BR)DSS at its ID, against Tj
	if v, ok := value_of(s, .Bvdss); ok {
		m.bv, m.ibv = abs(value_nominal(v)), abs(v.cond[.Id])
		for &cv in s.curves do if cv.kind == .Bv_Tj && len(cv.points) >= 2 {
			// least squares of BV/BV25 - 1 = tbv·(Tj - 25)
			sxy, sxx := 0.0, 0.0
			for p in cv.points {
				x := p[0] - T_REF
				y := abs(p[1]) / (1 if cv.normalized else m.bv) - 1
				sxy += x * y
				sxx += x * x
			}
			if sxx > 0 do m.tbv = sxy / sxx
		}
		if m.tbv == 0 do append(left, "V(BR)DSS's temperature dependence (no breakdown curve against Tj)")
	} else do append(left, "avalanche (no V(BR)DSS)")

	// --- capacitances: what each datasheet item shows
	{
		crss_curve := has_curve(s, {.Crss}, false) || distinct_conds(s, .Crss, .Vds) >= 2
		gc_curve := has_curve(s, {.Gate_Charge}, false)
		has_cgd := crss_curve || gc_curve || has_value(s, {.Crss, .Qgd, .Qg})
		has_cgs := has_curve(s, {.Ciss}, false) || gc_curve || has_value(s, {.Ciss, .Qgs, .Qg})
		coss_curve := has_curve(s, {.Coss}, false) || distinct_conds(s, .Coss, .Vds) >= 2
		has_cds := coss_curve || has_value(s, {.Coss})
		if has_cgd || has_cgs || has_cds {
			cap_start(s, m)
			qs := make([dynamic]Fit_Param, context.temp_allocator)
			if has_cgs do append(&qs, Fit_Param{&m.cgs, 1e-15, 1e-5, true})
			else do m.cgs = 0
			if has_cgd do append(&qs, Fit_Param{&m.cox, 1e-15, 1e-5, true})
			else do m.cox = 0
			// Cgd's fall with VDS: a Crss or gate charge curve shows it; else a constant Cgd
			if has_cgd && (crss_curve || gc_curve) do append(&qs, Fit_Param{&m.cjgd, 1e-15, 1e-5, true}, Fit_Param{&m.vjgd, 0.05, 20, true}, Fit_Param{&m.mgd, 0.05, 2, false})
			else do m.cjgd = 0
			if has_cds do append(&qs, Fit_Param{&m.cjo, 1e-15, 1e-5, true})
			else do m.cjo = 0
			if has_cds && coss_curve do append(&qs, Fit_Param{&m.vj, 0.05, 20, true}, Fit_Param{&m.m, 0.05, 2, false})
			else do m.vj, m.m = 1, 0 // a constant Cds
			fit(&c, qs[:], cap_res)
			if !has_cgs do append(left, "Cgs (no Ciss or gate charge)")
			if !has_cgd do append(left, "Cgd (no Crss or gate charge)")
			else if m.cjgd == 0 do append(left, "Cgd's fall with VDS (Crss at one VDS, no Crss or gate charge curve: a constant Cgd)")
			if !has_cds do append(left, "Cds (no Coss)")
			else if !coss_curve do append(left, "Cds's fall with VDS (Coss at one VDS: a constant Cds)")
		} else do append(left, "capacitances (no Ciss, Coss, Crss or gate charge)")
	}

	// --- body diode: VSD, its forward curve; at other temperatures, its temperature
	diode_curve := has_curve(s, {.Diode}, false)
	if diode_curve || has_value(s, {.Vsd}) {
		m.is, m.n, m.rsd = 1e-12, 1, 0
		qs := make([dynamic]Fit_Param, context.temp_allocator)
		append(&qs, Fit_Param{&m.is, 1e-30, 1, true})
		// N and RS: a curve (or VSD at two currents) shows them
		if diode_curve || distinct_conds(s, .Vsd, .Id) >= 2 {
			m.rsd = 1e-3
			append(&qs, Fit_Param{&m.n, 0.5, 4, false}, Fit_Param{&m.rsd, 1e-7, 100, true})
		} else do append(left, "the body diode's N and RS (VSD at one current: an ideal diode, N 1)")
		if has_curve(s, {.Diode}, true) || has_value(s, {.Vsd}, true) {
			m.eg, m.xti = 1.11, 3 // silicon; XTI fitted
			append(&qs, Fit_Param{&m.xti, -20, 60, false})
		} else do append(left, "the body diode's temperature dependence (no VSD or forward curve at another Tj)")
		fit(&c, qs[:], diode_res)
	} else do append(left, "body diode (no VSD or forward curve)")

	// --- reverse recovery: Qrr and trr at their IF and di/dt
	{
		q, has_q := value_of(s, .Qrr)
		t, has_t := value_of(s, .Trr)
		if m.is > 0 && (has_q || has_t) {
			cnd := q.cond if has_q else t.cond
			m.tt, m.tm = mos_recovery_fit(abs(value_nominal(q)) if has_q else 0, abs(value_nominal(t)) if has_t else 0, abs(cnd[.Id]), abs(cnd[.Didt]))
			if !has_q || !has_t do append(left, "a soft recovery (needs both Qrr and trr: an abrupt one, SPICE's TT, from the one given)")
		} else if m.is > 0 do append(left, "reverse recovery (no Qrr or trr)")
	}

	// --- drain leakage: what IDSS has beyond the channel's and the diode's
	{
		extra :: proc(m: ^Mos_Model, v: Sheet_Value) -> (vds, tj, i: f64) {
			vds, tj = abs(v.cond[.Vds]), cond_or(v.cond, .Tj, T_REF)
			return vds, tj, abs(value_nominal(v)) - (mos_dc(m, 0, vds, tj) - mos_leak(m, vds, tj))
		}
		cold, has_cold := value_of(s, .Idss)
		hot, has_hot := value_of(s, .Idss, true)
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

	// --- thermal: Zth, RthJC
	if has_curve(s, {.Zth}, false) {
		zth_start(s, m)
		qs := make([dynamic]Fit_Param, context.temp_allocator)
		for i in 0 ..< m.nth do append(&qs, Fit_Param{&m.rth[i], 1e-6, 1e4, true}, Fit_Param{&m.tau[i], 1e-9, 1e4, true})
		fit(&c, qs[:], zth_res)
	} else if v, ok := value_of(s, .Rthjc); ok {
		m.nth = 1
		m.rth[0], m.tau[0] = value_nominal(v), 0
		append(left, "the thermal capacity (RthJC alone, no Zth curve: the junction follows the power at once)")
	} else do append(left, "self-heating (no RthJC or usable Zth curve: no <name>_TH)")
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
	m.cox = 3 * crss_lo if lo_x[2] < hi_x[2] else crss_hi
	m.cjgd = 1.5 * crss_lo
	m.vjgd, m.mgd = 0.7, 0.7
	ciss := hi_v[0] if hi_v[0] > 0 else 20 * crss_hi
	m.cgs = max(ciss - crss_hi, 0.5 * ciss)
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
	m.cox = max(c_above - m.cgs, 0.2 * c_below) if c_above > 0 else 0.5 * c_below
	m.cjgd = m.cox
	m.vjgd, m.mgd = 0.7, 0.7
}

@(private = "file")
zth_start :: proc(s: ^Datasheet, m: ^Mos_Model) {
	tmin, tmax, zmax := f64(1e9), 0.0, 0.0
	for &c in s.curves do if c.kind == .Zth do for p in c.points {
		if p[0] > 0 {tmin = min(tmin, p[0]); tmax = max(tmax, p[0])}
		if !c.normalized do zmax = max(zmax, abs(p[1])) // (a normalized one's: a ratio; RthJC below)
	}
	m.nth = 4
	lt0, lt1 := math.ln(max(tmin, 1e-9)), math.ln(max(tmax, 2 * tmin))
	for i in 0 ..< 4 {
		m.tau[i] = math.exp(lt0 + (lt1 - lt0) * (f64(i) + 0.5) / 4)
		m.rth[i] = max(zmax, 1e-6) / 4
	}
	if v, ok := value_of(s, .Rthjc); ok do for i in 0 ..< 4 do m.rth[i] = value_nominal(v) / 4
}
