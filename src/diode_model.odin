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
import "core:strings"

// A diode's model made from its datasheet (datasheet_model.odin): a subcircuit of a p-n diode
// (pn_diode.odin: the forward characteristic, the capacitance, the reverse recovery and the
// avalanche) and the reverse current the datasheet gives,
//
//   IR(VR, T) = (IL·exp(EAL/k·(1/298.15 K - 1/T)) + ILS·exp(ALS·(T - 25 °C)))·(1 + VR/1 V)^PL·exp(GL·VR)
//
// (the junction's, of activation energy EAL eV, and the surface's, which rises more slowly and
// is the larger one in the cold) from a source across it: what it is beyond the diode's own IS (which the forward
// characteristic sets, and may be many times the reverse current or a small part of it).

Diode_Model :: struct {
	using pn:       Pn_Diode,
	il, eal:        f64, // the reverse current; il 0: the diode's own IS
	ils, als:       f64,
	pl, gl:         f64, // its rise with VR
	using foster:   Foster, // junction to case or ambient
}

// The sheet's diode model.
diode_of :: proc(s: ^Datasheet) -> ^Diode_Model {
	if _, ok := s.model.(Diode_Model); !ok do s.model = Diode_Model{n = 1}
	return &s.model.(Diode_Model)
}

// Its current at v (anode to cathode) and junction temperature tj.
diode_dc :: proc(m: ^Diode_Model, v, tj: f64) -> f64 {
	a := pn_at(&m.pn, tj)
	i := pn_i(&m.pn, &a, v)
	if m.il <= 0 || v >= 0 do return i
	ir := (m.il * math.exp(m.eal / K_OVER_Q * (1 / T0_K - 1 / (tj + T0_K - T_REF))) + m.ils * math.exp(m.als * (tj - T_REF))) * math.pow(1 - v, m.pl) * math.exp(-m.gl * v)
	return i - (ir - a.is) * (1 - math.exp(v / (a.n * K_OVER_Q * T_SIM)))
}

// ---------------------------------------------------------------------------
// The fit

@(private = "file")
DIODE_SHEET := Pn_Sheet {
	name       = "the diode",
	forward    = .Forward,
	vf         = .Vf,
	trr        = .Trr_D,
	qrr        = .Qrr_D,
	vbr        = .Vbr,
	leak       = .Ir,
	leak_curve = {.Reverse},
	if_        = .If,
	ibr        = .Ir,
	vr         = .Vr,
}

// Fits the model to the sheet (its usable values and curves: sheet_fit), part by part: the
// forward characteristic (the only part it needs), the reverse current, the avalanche, the
// capacitance, the recovery, the thermal network. What the datasheet does not give is left out.
diode_fit :: proc(s: ^Datasheet) -> Fit_Result {
	s.model = Diode_Model{n = 1}
	m := diode_of(s)
	res: Fit_Result
	res.lines = make([dynamic]string, context.temp_allocator)
	res.left = make([dynamic]string, context.temp_allocator)
	res.notes = make([dynamic]string, context.temp_allocator)
	left := &res.left
	if !fit_pn_forward(s, &m.pn, DIODE_SHEET, left) {
		res.err = "The diode needs the datasheet's forward voltage: VF at its IF, or the forward characteristic."
		return res
	}
	fit_leakage(s, m, left)
	fit_pn_avalanche(s, &m.pn, DIODE_SHEET, left)
	fit_capacitance(s, m, left)
	fit_pn_recovery(s, &m.pn, DIODE_SHEET, left)
	fit_thermal(s, &m.foster, left, &res.notes)
	return res
}

// The reverse current: its rise with VR (a curve, or IR at two voltages and one temperature)
// and with the temperature (at one other: the junction's alone; at more: the surface's too).
@(private = "file")
fit_leakage :: proc(s: ^Datasheet, m: ^Diode_Model, left: ^[dynamic]string) {
	if !sheet_has_curve(s, {.Reverse}, false) && !sheet_has_value(s, {.Ir}) && !sheet_has_value(s, {.Ir}, true) {
		append(left, "the reverse current (no IR: the forward characteristic's IS)")
		return
	}
	temps := sheet_temps(s, {.Reverse}, {.Ir})
	hottest := T_REF
	curve := false
	for &c in s.curves do if c.kind == .Reverse {
		hottest = max(hottest, cond_or(c.cond, .Tj, T_REF))
		curve = true
		for p in c.points do m.il = max(m.il, abs(p[1]))
	}
	at_voltages := curve
	for v, i in s.values do if v.kind == .Ir {
		tj := cond_or(v.cond, .Tj, T_REF)
		hottest = max(hottest, tj)
		m.il = max(m.il, abs(value_nominal(v)))
		for w in s.values[:i] do if w.kind == .Ir && abs(cond_or(w.cond, .Tj, T_REF) - tj) < 5 && abs(w.cond[.Vr]) != abs(v.cond[.Vr]) do at_voltages = true
	}
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&m.il, 1e-18, 1, true})
	if at_voltages {
		m.pl = 0.3
		append(&ps, Fit_Param{&m.pl, 0, 4, false})
		if curve do append(&ps, Fit_Param{&m.gl, 0, 0.1, false})
	} else do append(left, "the reverse current's rise with VR (IR at one voltage)")
	if temps >= 2 {
		m.eal = 0.6
		append(&ps, Fit_Param{&m.eal, 0, 2, false})
	} else do append(left, "the reverse current's temperature dependence (IR at one Tj)")
	// the start: the largest reverse current is the hottest one's
	m.il *= math.exp(-m.eal / K_OVER_Q * (1 / T0_K - 1 / (hottest + T0_K - T_REF)))
	if temps >= 3 {
		m.ils, m.als = 0.3 * m.il, 0.02
		append(&ps, Fit_Param{&m.ils, 1e-18, 1, true}, Fit_Param{&m.als, 0, 0.1, false})
	}
	sheet_lsq(s, ps[:], {.Reverse}, {.Ir})
}

// The junction's capacitance: CJO, VJ and M from its curve (or CT at three voltages; CJO and M
// from two), a constant one from a single value.
@(private = "file")
fit_capacitance :: proc(s: ^Datasheet, m: ^Diode_Model, left: ^[dynamic]string) {
	curve := sheet_has_curve(s, {.Cj}, false)
	if !curve && !sheet_has_value(s, {.Cj}) {
		append(left, "the capacitance (no CT)")
		return
	}
	for &c in s.curves do if c.kind == .Cj do for p in c.points do m.cjo = max(m.cjo, abs(p[1]))
	if !curve do for v in s.values do if v.kind == .Cj do m.cjo = max(m.cjo, abs(value_nominal(v)))
	m.vj, m.m = 1, 0
	voltages := sheet_distinct(s, .Cj, .Vr)
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&m.cjo, 1e-16, 1e-5, true})
	if curve || voltages >= 2 {
		m.vj, m.m = 0.7, 0.3
		append(&ps, Fit_Param{&m.m, 0.01, 2, false})
	} else do append(left, "the capacitance's fall with VR (CT at one VR: a constant one)")
	if curve || voltages >= 3 do append(&ps, Fit_Param{&m.vj, 0.05, 20, true})
	sheet_lsq(s, ps[:], {.Cj}, {.Cj})
}

// The model's y at a curve's x, and its value for a datasheet's.
diode_curve_y :: proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64 {
	m := diode_of(s)
	tj := cond_or(c.cond, .Tj, T_REF)
	#partial switch c.kind {
	case .Forward: return diode_dc(m, x, tj)
	case .Reverse: return -diode_dc(m, -x, tj)
	case .Cj: return junction_c(m.cjo, m.vj, m.m, x)
	case .Zth:
		z := foster_zth(&m.foster, x, cond_or(c.cond, .Duty, 0))
		return z / foster_rth(&m.foster) if c.normalized else z
	}
	return nan()
}

diode_value_y :: proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {
	if value_missing(v) != {} do return 0, false
	m := diode_of(s)
	tj := cond_or(v.cond, .Tj, T_REF)
	#partial switch v.kind {
	case .Vf: return pn_vf(&m.pn, cond_need(v.cond, .If), tj), true
	case .Ir: return -diode_dc(m, -cond_need(v.cond, .Vr), tj), true
	case .Vbr: return m.bv * (1 + m.tbv * (tj - T_REF)), true
	case .Cj: return junction_c(m.cjo, m.vj, m.m, cond_need(v.cond, .Vr)), true
	case .Trr_D, .Qrr_D: return pn_recovery_value(&m.pn, v, .If, v.kind == .Qrr_D), true
	case .Rthjc, .Rthja: return foster_value(&m.foster, v.kind)
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// The library: the subcircuit <name> (A K, parameter TJ) and <name>_TH (A K TJ TC, or TA)

diode_lib_text :: proc(m: ^Diode_Model, info: Lib_Info) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_lib_header(&b, info, "diode", "A K", &m.foster)
	put_line(&b, ".subckt ", info.name, " A K params: TJ=25")
	write_pn_diode(&b, &m.pn, tcat(info.name, "_d"), "A", "K", .Param)
	write_leakage(&b, m, "A", .Param)
	put_line(&b, ".ends ", info.name)
	// self-heating (with the datasheet's RthJC, RthJA or Zth): TJ a node
	if m.nth == 0 do return strings.to_string(b)
	nm := tcat(info.name, "_TH")
	put_line(&b)
	put_line(&b, ".subckt ", nm, " A K TJ ", foster_pin(&m.foster))
	put_line(&b, "Vpw A ap 0")
	write_pn_diode(&b, &m.pn, tcat(nm, "_d"), "ap", "K", .Node)
	write_leakage(&b, m, "ap", .Node)
	write_foster(&b, &m.foster, "V(A,K)*I(Vpw)")
	put_line(&b, ".ends ", nm)
	return strings.to_string(b)
}

// The reverse current beyond the diode's own (diode_dc).
@(private = "file")
write_leakage :: proc(b: ^strings.Builder, m: ^Diode_Model, a: string, tj: Tj_From) {
	if m.il <= 0 do return
	vr := tcat("max(V(K,", a, "),0)")
	ir := num(m.il)
	if m.eal != 0 do ir = tcat(ir, "*exp(", num(m.eal / K_OVER_Q), "*(1/", num(T0_K), "-1/", TJ_K[tj], "))")
	if m.ils > 0 do ir = tcat("(", ir, "+", num(m.ils), "*exp(", num(m.als), "*", TJ_DT[tj], "))")
	if m.pl != 0 do ir = tcat(ir, "*pow(1+", vr, ",", num(m.pl), ")")
	if m.gl != 0 do ir = tcat(ir, "*exp(", num(m.gl), "*", vr, ")")
	is, T := num(m.is), num(T0_K)
	if m.eg > 0 do is, T = tcat(is, "*", pn_is_ratio(&m.pn, tj)), TJ_K[tj]
	put_line(b, "Blk K ", a, " I=(", ir, "-", is, ")*(1-exp(-", vr, "/(", num(m.n * K_OVER_Q), "*", T, ")))")
}

// ---------------------------------------------------------------------------
// The diode as a datasheet's device

@(private = "file")
diode_fields :: proc(m: ^Diode_Model) -> []Model_Field {
	fs := make([dynamic]Model_Field, context.temp_allocator)
	pn_fields(&m.pn, &fs)
	append(&fs, ..[]Model_Field{{"il", &m.il}, {"eal", &m.eal}, {"ils", &m.ils}, {"als", &m.als}, {"pl", &m.pl}, {"gl", &m.gl}})
	return fs[:]
}

diode_device :: proc() -> Device_Def {
	@(static) values := []Sheet_Value_Kind{.Vf, .Ir, .Vbr, .Cj, .Trr_D, .Qrr_D, .Rthjc, .Rthja}
	return Device_Def {
		name = "diode",
		title = "Diode",
		part = "MYDIODE",
		values = values,
		curves = {.Forward, .Reverse, .Cj, .Zth},
		model_default = proc(s: ^Datasheet) {s.model = Diode_Model{n = 1}},
		model_to_edn = proc(s: ^Datasheet) -> Edn {m := diode_of(s); return model_to_edn(diode_fields(m), &m.foster)},
		model_from_edn = proc(s: ^Datasheet, e: Edn) -> bool {m := diode_of(s); return model_from_edn(e, diode_fields(m), &m.foster)},
		fit = diode_fit,
		curve_y = diode_curve_y,
		value_y = diode_value_y,
		lib_text = proc(s: ^Datasheet, info: Lib_Info) -> string {return diode_lib_text(diode_of(s), info)},
		check = diode_check,
	}
}
