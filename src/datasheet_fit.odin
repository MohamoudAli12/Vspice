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

// Fitting a device's model to its datasheet (Datasheet), what every device shares: least
// squares (lsq_fit) of the model's parameters to the sheet's curves and values of some kinds,
// what the sheet gives, and the parts several devices have – a p-n diode (pn_diode.odin) with
// its recovery and avalanche, a thermal network (thermal.odin).

// Fits params to the sheet's curves and values of these kinds, the model being s.model (the
// parameters point into it); the final cost.
sheet_lsq :: proc(
	s: ^Datasheet, params: []Fit_Param, curves: bit_set[Curve_Kind], values: bit_set[Sheet_Value_Kind], max_iter := 120,
) -> f64 {
	Ctx :: struct {
		s:      ^Datasheet,
		curves: bit_set[Curve_Kind],
		values: bit_set[Sheet_Value_Kind],
	}
	c := Ctx{s, curves, values}
	res :: proc(data: rawptr, out: ^[dynamic]f64) {
		c := (^Ctx)(data)
		for &cv in c.s.curves do if cv.kind in c.curves do curve_res(c.s, &cv, out)
		for v in c.s.values do if v.kind in c.values do value_res(c.s, v, out)
	}
	return lsq_fit(params, res, &c, max_iter)
}

// A parameter, and the values it is started from.
Fit_Start :: struct {
	p:  ^f64,
	at: []f64,
}

// sheet_lsq from each combination of the starts (they find different valleys): the best is left
// in the model.
sheet_lsq_starts :: proc(
	s: ^Datasheet, params: []Fit_Param, curves: bit_set[Curve_Kind], values: bit_set[Sheet_Value_Kind],
	starts: []Fit_Start, max_iter := 120,
) -> f64 {
	start, best, cost := s.model, s.model, max(f64)
	n := 1
	for st in starts do n *= len(st.at)
	for i in 0 ..< n {
		s.model = start
		k := i
		#reverse for st in starts {
			st.p^ = st.at[k % len(st.at)]
			k /= len(st.at)
		}
		if c := sheet_lsq(s, params, curves, values, max_iter); c < cost do best, cost = s.model, c
	}
	s.model = best
	return cost
}

@(private = "file")
curve_res :: proc(s: ^Datasheet, cv: ^Curve, out: ^[dynamic]f64) {
	if len(cv.points) == 0 do return
	w := 1 / math.sqrt(f64(len(cv.points)))
	if !curve_log_err(cv.kind) do w *= 3
	from := len(out)
	curve_point_errs(s, cv, out)
	for &e in out[from:] do e *= w
}

// A row's residuals: the model from its target (value_target), and from its min and max
// (nothing while the model keeps them, or where the datasheet's own curve is past them).
@(private = "file")
value_res :: proc(s: ^Datasheet, v: Sheet_Value, out: ^[dynamic]f64) {
	x, ok := device_def(s.device).value_y(s, v)
	if !ok do return
	res :: proc(k: Sheet_Value_Kind, x, d: f64) -> f64 {
		W :: 3.0 // a value counts as a whole curve, and more
		#partial switch k {
		case .Vth, .Vsd, .Vf, .Vbe, .Vbesat: return W * (x - abs(d)) / abs(d) * 4
		case .Gfs: return 0.5 * W * math.ln(max(x, 1e-9) / abs(d))
		}
		return W * math.ln(max(x, 1e-18) / abs(d))
	}
	if t, has := value_target(s, v); has do append(out, res(v.kind, x, t))
	for l in VALUE_BOUNDS {
		if value_has(v, l) && !limit_broken(s, v, l) {
			append(out, 0 if within_limit(v, l, x) else res(v.kind, x, v.value[l]))
		}
	}
}

// ---------------------------------------------------------------------------
// What the sheet gives

// A condition the value or curve has (sheet_fit uses only those that have theirs).
cond_need :: proc(c: [Sheet_Cond]f64, k: Sheet_Cond) -> f64 {return cond_or(c, k, nan())}

// At how many junction temperatures the sheet has these curves and values.
sheet_temps :: proc(s: ^Datasheet, curves: bit_set[Curve_Kind], values: bit_set[Sheet_Value_Kind]) -> int {
	temps := make([dynamic]f64, context.temp_allocator)
	see :: proc(temps: ^[dynamic]f64, tj: f64) {
		for x in temps do if abs(x - tj) < 5 do return
		append(temps, tj)
	}
	for &c in s.curves do if c.kind in curves do see(&temps, cond_or(c.cond, .Tj, T_REF))
	for v in s.values do if v.kind in values do see(&temps, cond_or(v.cond, .Tj, T_REF))
	return len(temps)
}

cond_hot :: proc(cond: [Sheet_Cond]f64) -> bool {return abs(cond_or(cond, .Tj, T_REF) - T_REF) > 10}

// Whether it has a curve of these kinds (hot: at another temperature than 25 °C).
sheet_has_curve :: proc(s: ^Datasheet, kinds: bit_set[Curve_Kind], hot: bool) -> bool {
	for &c in s.curves {
		if c.kind not_in kinds || len(c.points) == 0 do continue
		if !hot || cond_hot(c.cond) || c.kind in TJ_CURVES do return true
	}
	return false
}

sheet_count_curves :: proc(s: ^Datasheet, k: Curve_Kind, hot: bool) -> int {
	n := 0
	for &c in s.curves do if c.kind == k && len(c.points) > 0 && cond_hot(c.cond) == hot do n += 1
	return n
}

sheet_value :: proc(s: ^Datasheet, k: Sheet_Value_Kind, hot := false) -> (Sheet_Value, bool) {
	for v in s.values do if v.kind == k && cond_hot(v.cond) == hot do return v, true
	return {}, false
}

sheet_has_value :: proc(s: ^Datasheet, ks: bit_set[Sheet_Value_Kind], hot := false) -> bool {
	for v in s.values do if v.kind in ks && cond_hot(v.cond) == hot do return true
	return false
}

// How many different values of condition k the values of kind vk are given at.
sheet_distinct :: proc(s: ^Datasheet, vk: Sheet_Value_Kind, k: Sheet_Cond) -> int {
	seen: [8]f64
	n := 0
	for v in s.values {
		if v.kind != vk || cond_hot(v.cond) do continue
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

// ---------------------------------------------------------------------------
// A p-n diode: what its forward voltage, recovery and breakdown are called on the sheet

Pn_Sheet :: struct {
	name:                       string, // "the body diode", for the report
	forward:                    Curve_Kind,
	vf, trr, qrr, vbr:          Sheet_Value_Kind,
	leak:                       bit_set[Sheet_Value_Kind], // the reverse currents that pass its breakdown by
	bv_curve, leak_curve:       bit_set[Curve_Kind], // V(BR) against Tj; the reverse current
	if_, ibr, vr:               Sheet_Cond, // its current, V(BR)'s, the leakage's voltage
}

// The limits of a resistance's temperature coefficients: it stays above 0 from -55 to 175 °C.
TC1_LO :: -0.004
TC1_HI :: 0.0115
TC2_LO :: -1e-5
TC2_HI :: 1e-4

// The forward characteristic: IS, and as far as the sheet shows them N, RS and the temperature
// (false: no forward data).
fit_pn_forward :: proc(s: ^Datasheet, d: ^Pn_Diode, p: Pn_Sheet, left: ^[dynamic]string) -> bool {
	curves, values := bit_set[Curve_Kind]{p.forward}, bit_set[Sheet_Value_Kind]{p.vf}
	curve := sheet_has_curve(s, curves, false)
	if !curve && !sheet_has_value(s, values) do return false
	// N: a curve, or VF at two currents; RS: a curve, or three
	currents := sheet_distinct(s, p.vf, p.if_)
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&d.is, 1e-30, 1, true})
	if curve || currents >= 2 do append(&ps, Fit_Param{&d.n, 1, 8, false})
	if curve || currents >= 3 do append(&ps, Fit_Param{&d.rsd, 1e-7, 1e4, true})
	if len(ps) == 1 {
		append(
			left, tcat(p.name, "'s N and RS (", SHEET_VALUE_INFO[p.vf].label, " at one current: an ideal diode, N 1)"),
		)
	} else if len(ps) == 2 do append(left, tcat(p.name, "'s RS (", SHEET_VALUE_INFO[p.vf].label, " at two currents)"))
	shows_n, shows_rs := len(ps) > 1, len(ps) > 2
	hot := sheet_has_curve(s, curves, true)
	if hot || sheet_has_value(s, values, true) {
		d.eg, d.xti = 1.11, 3 // silicon's XTI; EG fitted (a Schottky diode's is about 0.7)
		append(&ps, Fit_Param{&d.eg, 0.1, 4, false})
		// three temperatures or more: how VF bends with it
		if sheet_temps(s, curves, values) >= 3 do append(&ps, Fit_Param{&d.xti, -20, 20, false})
		if hot && shows_rs do append(&ps, Fit_Param{&d.trs, TC1_LO, TC1_HI, false})
	} else {
		append(left, tcat(
			p.name, "'s temperature dependence (no ", SHEET_VALUE_INFO[p.vf].label, " or forward curve at another Tj)",
		))
	}
	// high-level injection: the bend of a curve over decades of current
	i_top, i_low := 0.0, max(f64)
	for &c in s.curves {
		if c.kind == p.forward {
			for q in c.points do if abs(q[1]) > 0 do i_top, i_low = max(i_top, abs(q[1])), min(i_low, abs(q[1]))
		}
	}
	bend := curve && i_top > 100 * i_low
	if bend do append(&ps, Fit_Param{&d.ikf, 0.1 * i_low, 1e3 * i_top, true})
	// a point of the characteristic, at the geometric middle of the currents: where IS starts
	at := [2]f64{0.7, 1e-2}
	{
		lnv, lni, n := 0.0, 0.0, 0.0
		add :: proc(v, i: f64, sv, si, n: ^f64) {
			if v <= 0 || i <= 0 do return
			sv^ += v
			si^ += math.ln(i)
			n^ += 1
		}
		for &c in s.curves {
			if c.kind == p.forward && (!cond_hot(c.cond) || sheet_count_curves(s, p.forward, false) == 0) {
				for q in c.points do add(abs(q[0]), abs(q[1]), &lnv, &lni, &n)
			}
		}
		if n == 0 {
			for v in s.values {
				if v.kind == p.vf && !cond_hot(v.cond) do add(abs(value_nominal(v)), abs(v.cond[p.if_]), &lnv, &lni, &n)
			}
		}
		if n > 0 do at = {lnv / n, math.exp(lni / n)}
	}
	start, best, cost := d^, d^, max(f64)
	for n in ([]f64{1, 1.5, 2, 3} if shows_n else []f64{1}) {
		d^ = start
		d.n = n
		d.rsd = 0.1 * at[0] / at[1] if shows_rs else 0
		if bend do d.ikf = at[1] if n < 2 else i_top
		d.is = clamp(at[1] * math.exp(-at[0] / (n * K_OVER_Q * T0_K)), 1e-30, 1)
		if c := sheet_lsq(s, ps[:], curves, values); c < cost do best, cost = d^, c
	}
	d^ = best
	if d.ikf > 100 * i_top do d.ikf = 0 // none within the curves
	return true
}

// The reverse recovery: Qrr and trr in their tests.
fit_pn_recovery :: proc(s: ^Datasheet, d: ^Pn_Diode, p: Pn_Sheet, left: ^[dynamic]string) {
	if d.is <= 0 do return
	q, has_q := sheet_value(s, p.qrr)
	t, has_t := sheet_value(s, p.trr)
	if !has_q && !has_t {
		append(left, "reverse recovery (no Qrr or trr)")
		return
	}
	d.tt, d.tm = diode_recovery_fit(
		abs(value_nominal(q)) if has_q else 0, recovery_test(q, p.if_), abs(value_nominal(t)) if has_t else 0,
		recovery_test(t, p.if_),
	)
	if !has_q || !has_t {
		append(left, "a soft recovery (needs both Qrr and trr: an abrupt one, SPICE's TT, from the one given)")
	}
}

// The recovery test of a trr or Qrr row; if_: the condition that is its forward current. (A
// ramp's when it has di/dt, else switched to IR.)
recovery_test :: proc(v: Sheet_Value, if_: Sheet_Cond) -> Recovery_Test {
	t := Recovery_Test{if_ = cond_or(v.cond, if_, 0), didt = cond_or(v.cond, .Didt, 0)}
	if t.didt == 0 do t.ir, t.irr = cond_or(v.cond, .Ir, 0), cond_or(v.cond, .Irr, 0)
	return t
}

// Qrr or trr as the diode's model gives it, in the row's test.
pn_recovery_value :: proc(d: ^Pn_Diode, v: Sheet_Value, if_: Sheet_Cond, charge: bool) -> f64 {
	q, t, _ := diode_recovery(d.tt, d.tm, recovery_test(v, if_))
	return q if charge else t
}

// The avalanche: V(BR) at its current, and its rise with Tj (a curve, or the value at other
// temperatures). One given by its min alone is raised where the sheet's leakage needs it
// (pn_bv_clear).
fit_pn_avalanche :: proc(s: ^Datasheet, d: ^Pn_Diode, p: Pn_Sheet, left: ^[dynamic]string) {
	label := SHEET_VALUE_INFO[p.vbr].label
	v, ok := sheet_value(s, p.vbr)
	if !ok {
		append(left, tcat("avalanche (no ", label, ")"))
		return
	}
	d.bv, d.ibv = abs(value_nominal(v)), abs(v.cond[p.ibr])
	// least squares of BV/BV25 - 1 = tbv·(Tj - 25)
	sxy, sxx := 0.0, 0.0
	add :: proc(x, y: f64, sxy, sxx: ^f64) {
		sxy^ += x * y
		sxx^ += x * x
	}
	for &cv in s.curves {
		if cv.kind in p.bv_curve && len(cv.points) >= 2 {
			for q in cv.points do add(q[0] - T_REF, abs(q[1]) / (1 if cv.normalized else d.bv) - 1, &sxy, &sxx)
		}
	}
	for w in s.values {
		if w.kind == p.vbr && cond_hot(w.cond) do add(w.cond[.Tj] - T_REF, abs(value_nominal(w)) / d.bv - 1, &sxy, &sxx)
	}
	if sxx > 0 do d.tbv = sxy / sxx
	if d.tbv == 0 do append(left, tcat(label, "'s temperature dependence (no breakdown data at another Tj)"))
	if value_has(v, .Typ) do return
	for w in s.values {
		if w.kind in p.leak && !cond_hot(w.cond) do pn_bv_clear(d, abs(w.cond[p.vr]), abs(value_nominal(w)))
	}
	for &c in s.curves {
		if c.kind in p.leak_curve && !cond_hot(c.cond) do for q in c.points do pn_bv_clear(d, abs(q[0]), abs(q[1]))
	}
}

// A junction's capacitance: CJO, VJ and M from its curve (or the value at three voltages; CJO
// and M from two), a constant one from a single value. vr: the value's reverse voltage.
fit_junction_c :: proc(
	s: ^Datasheet, d: ^Pn_Diode, curve: Curve_Kind, value: Sheet_Value_Kind, vr: Sheet_Cond, name: string,
	left: ^[dynamic]string,
) {
	label := SHEET_VALUE_INFO[value].label
	has_curve := sheet_has_curve(s, {curve}, false)
	if !has_curve && !sheet_has_value(s, {value}) {
		append(left, tcat(name, " (no ", label, ")"))
		return
	}
	for &c in s.curves do if c.kind == curve do for p in c.points do d.cjo = max(d.cjo, abs(p[1]))
	if !has_curve do for v in s.values do if v.kind == value do d.cjo = max(d.cjo, abs(value_nominal(v)))
	d.vj, d.m = 1, 0
	voltages := sheet_distinct(s, value, vr)
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&d.cjo, 1e-16, 1e-5, true})
	if has_curve || voltages >= 2 {
		d.vj, d.m = 0.7, 0.3
		append(&ps, Fit_Param{&d.m, 0.01, 2, false})
	} else {
		append(left, tcat(
			name, "'s fall with ", SHEET_COND_LABELS[vr], " (", label, " at one ", SHEET_COND_LABELS[vr],
			": a constant one)",
		))
	}
	if has_curve || voltages >= 3 do append(&ps, Fit_Param{&d.vj, 0.05, 20, true})
	sheet_lsq(s, ps[:], {curve}, {value})
}

// A leakage from the sheet's current of kind k at its voltage vc, at 25 °C and at another
// temperature: what it has beyond model's current without the leakage (l empty).
fit_leak :: proc(
	s: ^Datasheet, l: ^Leak, k: Sheet_Value_Kind, vc: Sheet_Cond, name: string, left: ^[dynamic]string,
	model: proc(s: ^Datasheet, v, tj: f64) -> f64,
) {
	label := SHEET_VALUE_INFO[k].label
	cold, has_cold := sheet_value(s, k)
	hot, has_hot := sheet_value(s, k, true)
	l^ = {}
	v_hot, tj := abs(hot.cond[vc]), cond_or(hot.cond, .Tj, T_REF)
	i_hot := abs(value_nominal(hot)) - model(s, v_hot, tj) if has_hot else 0
	if has_cold {
		v := abs(cold.cond[vc])
		if i := abs(value_nominal(cold)) - model(s, v, T_REF); i > 0 do l.rleak = v / i
	}
	if i_hot > 0 && l.rleak > 0 do l.eal = math.ln(i_hot * l.rleak / v_hot) / math.ln(arrhenius(1, tj))
	else if i_hot > 0 && !has_cold do l.rleak = v_hot / i_hot
	if !has_cold && !has_hot do append(left, tcat(name, " (no ", label, ")"))
	else if !(has_cold && has_hot) do append(left, tcat("the leakage's temperature dependence (", label, " at one Tj)"))
}

// ---------------------------------------------------------------------------
// The thermal network: Zth, RthJC or RthJA

// A Zth curve's y at pulse length x.
zth_curve_y :: proc(f: ^Foster, c: ^Curve, x: f64) -> f64 {
	z := foster_zth(f, x, cond_or(c.cond, .Duty, 0))
	return z / foster_rth(f) if c.normalized else z
}

fit_thermal :: proc(s: ^Datasheet, f: ^Foster, left, notes: ^[dynamic]string) {
	f.ambient = sheet_ambient(s)
	rth, has_rth := sheet_value(s, .Rthja if f.ambient else .Rthjc)
	// the other resistance: in the circuit, or not at all
	if !f.ambient do if ja, ok := sheet_value(s, .Rthja); ok && has_rth && value_nominal(ja) > value_nominal(rth) {
		unit := SHEET_VALUE_INFO[.Rthja].unit
		append(notes, fmt.tprintf(
			"RthJA is %s: for the datasheet's board, connect TC through %s to the ambient temperature",
			show_quantity(value_nominal(ja), unit), show_quantity(value_nominal(ja) - value_nominal(rth), unit),
		))
	}
	if f.ambient {
		if _, ok := sheet_value(s, .Rthjc); ok {
			append(notes, "RthJC is not used: the thermal impedance is to the ambient, so the model is too")
		}
	}
	if !sheet_has_curve(s, {.Zth}, false) {
		if has_rth {
			f.nth = 1
			f.rth[0], f.tau[0] = value_nominal(rth), 0
			append(left, tcat(
				"the thermal capacity (", SHEET_VALUE_INFO[rth.kind].label,
				" alone, no Zth curve: the junction follows the power at once)",
			))
		} else do append(left, "self-heating (no RthJC, RthJA or usable Zth curve: no <name>_TH)")
		return
	}
	tmin, tmax, zmax := f64(1e9), 0.0, 0.0
	for &c in s.curves do if c.kind == .Zth do for p in c.points {
		if p[0] > 0 {tmin = min(tmin, p[0]); tmax = max(tmax, p[0])}
		if !c.normalized do zmax = max(zmax, abs(p[1])) // (a normalized one's: a ratio; the Rth below)
	}
	lt0, lt1 := math.ln(max(tmin, 1e-9)), math.ln(max(tmax, 2 * tmin))
	f.nth = clamp(int(math.ceil((lt1 - lt0) / (1.5 * math.LN10))), 3, FOSTER_MAX) // a stage to 1.5 decades of time
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	for i in 0 ..< f.nth {
		f.tau[i] = math.exp(lt0 + (lt1 - lt0) * (f64(i) + 0.5) / f64(f.nth))
		f.rth[i] = (value_nominal(rth) if has_rth else max(zmax, 1e-6)) / f64(f.nth)
		append(&ps, Fit_Param{&f.rth[i], 1e-6, 1e4, true}, Fit_Param{&f.tau[i], 1e-9, 1e4, true})
	}
	sheet_lsq(s, ps[:], {.Zth}, {.Rthjc, .Rthja})
}
