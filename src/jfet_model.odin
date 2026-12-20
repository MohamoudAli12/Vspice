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

import "core:strings"

// A junction field-effect transistor's model made from its datasheet (datasheet_model.odin): the
// channel of fet_channel.odin with a threshold below 0 (VTO = -VGS(off)), and the gate's two
// junctions, of p-n diodes (pn_diode.odin), to the drain and to the source,
//
//   D ─ Rd ─ d1 ─ channel ─ s1 ─ Rs ─ S       G ─|>─ d1, s1: half the gate each, with its
//                                              capacitance (Cgd, Cgs), avalanche and IGSS
//
// The gate's reverse voltage is given by its magnitude, as a datasheet's value (VGS 2 V is -2 V
// on an N-channel part's gate).

Jfet_Model :: struct {
	pchan:        bool,
	using fet:    Fet,
	gate:         Pn_Diode, // both junctions together: forward and avalanche
	gs, gd:       Pn_Diode, // each one's capacitance
	using leak:   Leak, // IGSS: both junctions together
	using foster: Foster,
}

jfet_model_default :: proc() -> Jfet_Model {return Jfet_Model{fet = {ch = CHANNEL_EMPTY}, gate = {n = 1}}}

// The sheet's JFET model, of the sheet's polarity.
jfet_of :: proc(s: ^Datasheet) -> ^Jfet_Model {
	if _, ok := s.model.(Jfet_Model); !ok do s.model = jfet_model_default()
	m := &s.model.(Jfet_Model)
	m.pchan = s.p_type
	return m
}

// One of the gate's junctions: half the gate's current, its own capacitance.
@(private = "file")
junction :: proc(m: ^Jfet_Model, c: ^Pn_Diode) -> Pn_Diode {
	d := m.gate
	d.is, d.rsd, d.ibv = 0.5 * d.is, 2 * d.rsd, 0.5 * d.ibv
	d.cjo, d.vj, d.m = c.cjo, c.vj, c.m
	return d
}

// Drain current (N-channel sense) for the gate at vg and the drain at vd: the channel, and the
// gate-drain junction's.
jfet_dc :: proc(m: ^Jfet_Model, vg, vd, tj: f64) -> f64 {
	a := fet_at(&m.fet, tj)
	d := junction(m, &m.gd)
	g := pn_at(&d, tj)
	return fet_id(&m.fet, &a, vg, vd) - pn_i(&d, &g, vg - vd) - 0.5 * leak_i(&m.leak, vg - vd, tj)
}

// gfs and gos at gate vg and drain vd.
jfet_gfs :: proc(m: ^Jfet_Model, vg, vd, tj: f64) -> f64 {
	H :: 1e-4
	return (jfet_dc(m, vg + H, vd, tj) - jfet_dc(m, vg - H, vd, tj)) / (2 * H)
}
jfet_gos :: proc(m: ^Jfet_Model, vg, vd, tj: f64) -> f64 {
	H :: 1e-3
	return (jfet_dc(m, vg, vd + H, tj) - jfet_dc(m, vg, vd - H, tj)) / (2 * H)
}

// Ciss and Crss with the gate vr in reverse and the drain at vds.
jfet_caps :: proc(m: ^Jfet_Model, vr, vds: f64) -> (ciss, crss: f64) {
	crss = junction_c(m.gd.cjo, m.gd.vj, m.gd.m, vr + vds)
	return junction_c(m.gs.cjo, m.gs.vj, m.gs.m, vr) + crss, crss
}

// ---------------------------------------------------------------------------
// The fit

@(private = "file")
JFET_GATE := Pn_Sheet {
	name    = "the gate's forward conduction",
	forward = .Forward, // (none on a JFET's sheet)
	vf      = .Vgsf,
	vbr     = .Bvgss,
	leak    = {.Igss},
	if_     = .Ig,
	ibr     = .Ig,
	vr      = .Vgs,
}

@(private = "file")
DC_CURVES :: bit_set[Curve_Kind]{.Transfer, .Output, .Rdson_Id, .Rdson_Vgs, .Rdson_Tj, .Gfs_Id, .Gfs_Vgs}
@(private = "file")
DC_VALUES :: bit_set[Sheet_Value_Kind]{.Vgsoff, .Idss_J, .Rdson, .Gfs_J, .Gos}
@(private = "file")
GATE_CAPS :: bit_set[Curve_Kind]{.Ciss_Vgs, .Crss_Vgs, .Cgs_Vr, .Cgd_Vr}

// Fits the model to the sheet (its usable values and curves: sheet_fit), part by part; what the
// datasheet does not give is left out.
jfet_fit :: proc(s: ^Datasheet) -> Fit_Result {
	s.model = jfet_model_default()
	m := jfet_of(s)
	res := fit_result()
	left := &res.left
	// --- the channel
	transfer := sheet_has_curve(s, {.Transfer}, false)
	output := sheet_has_curve(s, {.Output}, false)
	off, has_off := sheet_value(s, .Vgsoff)
	idss, has_idss := sheet_value(s, .Idss_J)
	ron, has_ron := sheet_value(s, .Rdson)
	shape := sheet_has_curve(s, {.Gfs_Id, .Gfs_Vgs, .Rdson_Vgs}, false)
	if !(has_off || transfer || sheet_count_curves(s, .Output, false) >= 2) || !(has_idss || has_ron || transfer || output || shape) {
		res.err = "The channel needs the datasheet's cut-off voltage (VGS(off), a transfer curve, or output curves at two VGS) and its current (IDSS, RDS(on), gfs, a transfer or output curve), with their conditions, at 25 °C."
		return res
	}
	fit_thermal(s, &m.foster, left, &res.notes)
	// the starts: VGS(off), and the quadratic channel's KP
	vp, top := abs(value_nominal(off)) if has_off else 0, abs(value_nominal(idss)) if has_idss else 0
	for &c in s.curves do if (c.kind == .Transfer || c.kind == .Output) && !cond_hot(c.cond) {
		for p in c.points {
			if !has_off do vp = max(vp, 1.2 * abs(p[0] if c.kind == .Transfer else c.cond[.Vgs]))
			if !has_idss do top = max(top, abs(p[1]))
		}
	}
	if vp == 0 do vp = 2
	m.vto = -vp
	m.kp = 2 * top / (vp * vp) if top > 0 else 1 / (abs(value_nominal(ron)) * vp) if has_ron else 1e-3
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	append(&ps, Fit_Param{&m.vto, -60, -0.02, false}, Fit_Param{&m.kp, 1e-8, 1e4, true})
	starts := make([dynamic]Fit_Start, context.temp_allocator)
	// the on state apart from the saturation: a series resistance, or velocity saturation
	on := has_ron || output || sheet_has_curve(s, {.Rdson_Id, .Rdson_Vgs}, false)
	saturated := has_idss || transfer || output
	if on && saturated {
		@(static) vcs := []f64{1, 100}
		m.rd = 0.05 / (m.kp * vp)
		append(&ps, Fit_Param{&m.rd, 1e-5, 1e5, true}, Fit_Param{&m.vc, 0.02, 1e3, true})
		append(&starts, Fit_Start{&m.vc, vcs})
	} else do append(left, "the on state apart from the saturation (needs RDS(on) and IDSS, or output curves)")
	if transfer || shape {
		m.rs = 0.02 / (m.kp * vp)
		@(static) thetas := []f64{0.01, 0.2}
		append(&ps, Fit_Param{&m.rs, 1e-5, 1e5, true}, Fit_Param{&m.theta, 1e-5, 5, true})
		append(&starts, Fit_Start{&m.theta, thetas})
	}
	if transfer {
		m.xn = 1.5
		append(&ps, Fit_Param{&m.xn, 1, 12, false})
	}
	if output do append(&ps, Fit_Param{&m.knee, 1, 12, true})
	if output || sheet_has_value(s, {.Gos}) {
		m.dibl = 1e-3
		append(&ps, Fit_Param{&m.dibl, 1e-7, 0.2, true})
	} else do append(left, "the output conductance (no gos or output curves)")
	// temperature
	if sheet_has_value(s, {.Vgsoff}, true) || sheet_has_curve(s, {.Transfer}, true) do append(&ps, Fit_Param{&m.tcv, -0.05, 0.05, false})
	else do append(left, "VGS(off)'s temperature dependence (no VGS(off) or transfer data at another Tj)")
	if sheet_has_curve(s, {.Rdson_Tj, .Transfer, .Output}, true) || sheet_has_value(s, {.Rdson, .Idss_J}, true) do append(&ps, Fit_Param{&m.bex, -1, 4, false})
	else do append(left, "the channel's temperature dependence (no RDS(on) or drain current at another Tj)")
	sheet_lsq_starts(s, ps[:], DC_CURVES, DC_VALUES, starts[:], 25)
	sheet_lsq(s, ps[:], DC_CURVES, DC_VALUES)
	if m.vc > 200 do m.vc = 0
	if m.theta < 1e-4 do m.theta = 0
	for r in ([]^f64{&m.rd, &m.rs}) do if r^ * m.kp * vp < 1e-4 do r^ = 0

	// --- the gate: IGSS, the avalanche, its forward voltage, the capacitances
	fit_leak(s, &m.leak, .Igss, .Vgs, "the gate's leakage", left, proc(s: ^Datasheet, v, tj: f64) -> f64 {return 0})
	fit_pn_avalanche(s, &m.gate, JFET_GATE, left)
	if !fit_pn_forward(s, &m.gate, JFET_GATE, left) do append(left, "the gate's forward conduction (no VGS(f))")
	fit_gate_caps(s, m, left)
	return res
}

// Cgs and Cgd: their size from a value each, their fall with the reverse voltage from curves.
@(private = "file")
fit_gate_caps :: proc(s: ^Datasheet, m: ^Jfet_Model, left: ^[dynamic]string) {
	has_gd := sheet_has_curve(s, {.Crss_Vgs, .Cgd_Vr}, false) || sheet_has_value(s, {.Crss_J})
	has_gs := sheet_has_curve(s, {.Ciss_Vgs, .Cgs_Vr}, false) || sheet_has_value(s, {.Ciss_J})
	if !has_gd && !has_gs {
		append(left, "capacitances (no Ciss or Crss)")
		return
	}
	// the largest of each
	ciss, crss := 0.0, 0.0
	for v in s.values {
		if v.kind == .Ciss_J do ciss = max(ciss, abs(value_nominal(v)))
		if v.kind == .Crss_J do crss = max(crss, abs(value_nominal(v)))
	}
	for &c in s.curves do for p in c.points {
		if c.kind == .Ciss_Vgs || c.kind == .Cgs_Vr do ciss = max(ciss, abs(p[1]))
		if c.kind == .Crss_Vgs || c.kind == .Cgd_Vr do crss = max(crss, abs(p[1]))
	}
	ps := make([dynamic]Fit_Param, context.temp_allocator)
	one :: proc(ps: ^[dynamic]Fit_Param, d: ^Pn_Diode, c: f64, curve: bool) {
		d.cjo, d.vj, d.m = c, 1, 0
		append(ps, Fit_Param{&d.cjo, 1e-16, 1e-6, true})
		if !curve do return
		d.vj, d.m = 0.7, 0.4
		append(ps, Fit_Param{&d.vj, 0.05, 20, true}, Fit_Param{&d.m, 0.01, 2, false})
	}
	gd_curve, gs_curve := sheet_has_curve(s, {.Crss_Vgs, .Cgd_Vr}, false), sheet_has_curve(s, {.Ciss_Vgs, .Cgs_Vr}, false)
	if has_gd do one(&ps, &m.gd, crss, gd_curve)
	else do append(left, "Cgd (no Crss: all of Ciss is Cgs)")
	if has_gs do one(&ps, &m.gs, max(ciss - crss, 0.2 * ciss), gs_curve)
	else do append(left, "Cgs (no Ciss)")
	if has_gd && !gd_curve || has_gs && !gs_curve do append(left, "the capacitances' fall with the reverse voltage (no curve of them: constant ones)")
	sheet_lsq(s, ps[:], GATE_CAPS, {.Ciss_J, .Crss_J})
}

// The model's y at a curve's x, and its value for a datasheet's.
jfet_curve_y :: proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64 {
	m := jfet_of(s)
	tj := cond_or(c.cond, .Tj, T_REF)
	of :: proc(c: ^Curve, k: Sheet_Cond) -> f64 {return abs(cond_need(c.cond, k))}
	#partial switch c.kind {
	case .Transfer: return jfet_dc(m, -x, of(c, .Vds), tj)
	case .Output: return jfet_dc(m, -of(c, .Vgs), x, tj)
	case .Rdson_Id: return fet_rdson(&m.fet, -of(c, .Vgs), max(x, 1e-9), tj)
	case .Rdson_Vgs: return fet_rdson(&m.fet, -x, of(c, .Id), tj)
	case .Rdson_Tj:
		r := fet_rdson(&m.fet, -of(c, .Vgs), of(c, .Id), x)
		return r / fet_rdson(&m.fet, -of(c, .Vgs), of(c, .Id), T_REF) if c.normalized else r
	case .Gfs_Vgs: return jfet_gfs(m, -x, of(c, .Vds), tj)
	case .Gfs_Id: return jfet_gfs(m, fet_vgs_at(&m.fet, of(c, .Vds), x, tj), of(c, .Vds), tj)
	case .Ciss_Vgs, .Crss_Vgs:
		ciss, crss := jfet_caps(m, x, of(c, .Vds))
		return ciss if c.kind == .Ciss_Vgs else crss
	case .Cgs_Vr: return junction_c(m.gs.cjo, m.gs.vj, m.gs.m, x)
	case .Cgd_Vr: return junction_c(m.gd.cjo, m.gd.vj, m.gd.m, x)
	case .Zth: return zth_curve_y(&m.foster, c, x)
	}
	return nan()
}

jfet_value_y :: proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {
	if value_missing(v) != {} do return 0, false
	m := jfet_of(s)
	tj := cond_or(v.cond, .Tj, T_REF)
	of :: proc(v: Sheet_Value, k: Sheet_Cond) -> f64 {return abs(cond_need(v.cond, k))}
	#partial switch v.kind {
	// (the channel's: the gate's leakage apart)
	case .Vgsoff: return -fet_vgs_at(&m.fet, of(v, .Vds), of(v, .Id), tj), true
	case .Idss_J: return jfet_dc(m, 0, of(v, .Vds), tj), true
	case .Rdson: return fet_rdson(&m.fet, -of(v, .Vgs), of(v, .Id), tj), true
	case .Gfs_J: return jfet_gfs(m, -of(v, .Vgs), of(v, .Vds), tj), true
	case .Gos: return jfet_gos(m, -of(v, .Vgs), of(v, .Vds), tj), true
	case .Igss: return leak_i(&m.leak, of(v, .Vgs), tj), true
	case .Bvgss: return m.gate.bv * (1 + m.gate.tbv * (tj - T_REF)), true
	case .Vgsf: return pn_vf(&m.gate, of(v, .Ig), tj), true
	case .Ciss_J, .Crss_J:
		ciss, crss := jfet_caps(m, of(v, .Vgs), of(v, .Vds))
		return ciss if v.kind == .Ciss_J else crss, true
	case .Rthjc, .Rthja: return foster_value(&m.foster, v.kind)
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// The library: the subcircuit <name> (D G S, parameter TJ) and <name>_TH (D G S TJ TC, or TA)

jfet_lib_text :: proc(m: ^Jfet_Model, info: Lib_Info) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_lib_header(&b, info, tcat("P" if m.pchan else "N", "-channel JFET"), "D G S", &m.foster)
	put_line(&b, ".subckt ", info.name, " D G S params: TJ=25")
	write_jfet(&b, m, info.name, "D", .Param)
	put_line(&b, ".ends ", info.name)
	// self-heating (with the datasheet's RthJC, RthJA or Zth): TJ a node
	if m.nth == 0 do return strings.to_string(b)
	nm := tcat(info.name, "_TH")
	put_line(&b)
	put_line(&b, ".subckt ", nm, " D G S TJ ", foster_pin(&m.foster))
	put_line(&b, "Vpw D dp 0")
	write_jfet(&b, m, nm, "dp", .Node)
	write_foster(&b, &m.foster, "V(D,S)*I(Vpw)")
	put_line(&b, ".ends ", nm)
	return strings.to_string(b)
}

@(private = "file")
write_jfet :: proc(b: ^strings.Builder, m: ^Jfet_Model, name, d: string, tj: Tj_From) {
	write_fet(b, &m.fet, JFET_CHANNEL, d, "G", "S", m.pchan, tj)
	half := m.leak
	half.rleak *= 2
	one :: proc(b: ^strings.Builder, m: ^Jfet_Model, c: ^Pn_Diode, half: ^Leak, name, node, id: string, tj: Tj_From) {
		j := junction(m, c)
		a, k := by_polarity(m.pchan, "G", node)
		write_pn_diode(b, &j, tcat(name, "_g", id), a, k, tj, id)
		write_leak(b, half, tcat("leak", id), "G", node, tj)
	}
	one(b, m, &m.gs, &half, name, "s1", "s", tj)
	one(b, m, &m.gd, &half, name, "d1", "d", tj)
}

// ---------------------------------------------------------------------------
// The JFET as a datasheet's device

@(private = "file")
jfet_fields :: proc(m: ^Jfet_Model) -> []Model_Field {
	fs := make([dynamic]Model_Field, context.temp_allocator)
	fet_fields(&m.fet, &fs)
	append(&fs, ..[]Model_Field{{"rleak", &m.rleak}, {"eal", &m.eal}})
	pn_fields(&m.gate, &fs, "g-")
	pn_fields(&m.gs, &fs, "gs-")
	pn_fields(&m.gd, &fs, "gd-")
	return fs[:]
}

jfet_device :: proc() -> Device_Def {
	@(static) values := []Sheet_Value_Kind{.Vgsoff, .Idss_J, .Rdson, .Gfs_J, .Gos, .Igss, .Bvgss, .Vgsf, .Ciss_J, .Crss_J, .Rthjc, .Rthja}
	return Device_Def {
		name = "jfet",
		title = "JFET",
		part = "MYJFET",
		polarity = {"N-channel", "P-channel"},
		values = values,
		curves = DC_CURVES + GATE_CAPS + {.Zth},
		model_default = proc(s: ^Datasheet) {s.model = jfet_model_default(); jfet_of(s)},
		model_to_edn = proc(s: ^Datasheet) -> Edn {m := jfet_of(s); return model_to_edn(jfet_fields(m), &m.foster)},
		model_from_edn = proc(s: ^Datasheet, e: Edn) -> bool {m := jfet_of(s); return model_from_edn(e, jfet_fields(m), &m.foster)},
		fit = jfet_fit,
		curve_y = jfet_curve_y,
		value_y = jfet_value_y,
		lib_text = proc(s: ^Datasheet, info: Lib_Info) -> string {return jfet_lib_text(jfet_of(s), info)},
		check = jfet_check,
	}
}
