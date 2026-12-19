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

// A power MOSFET model made from its datasheet (see datasheet_model.odin, mosfet_fit.odin): a
// subcircuit of elements ngspice, Xyce and VACASK all have, so one model runs on each alike:
//
//   G ─ Rg ─ g1 ──┬── Cgs ── s1 ── Rs ── S         the channel (mos_channel.odin) between d1
//                 ├── Cgd ── d1 ── Rd ── D         and s1, a source of V(g1,s1) and V(d1,s1)
//                 └── channel (d1 g1 s1)
//   S ─|>─ D  body diode (pn_diode.odin: IS N RS, CJO VJ M: Cds), its avalanche (BV IBV) and
//              its reverse recovery
//   D ─ Rleak ─ S  drain leakage (IDSS), when the datasheet gives it
//
// Cgd is a depletion capacitance (CGD0, VJGD, MGD: Crss against VDS) and, with the gate above
// the drain, COX more (from VDG -VFGD on, over a few WGD): the accumulated oxide of the on
// state. Cgs is a constant one (Ciss, the channel off) and CGI more where the channel conducts
// (its own charge, CGI·Vov). Each is the derivative of a charge (cgd_q, cgs_q), so that the
// capacitances and the gate charge are of one model.
// Temperature: the subcircuit parameter TJ (°C). The netlist computes each value at TJ, the
// simulator's own temperature left at its 27 °C (= TNOM: it changes nothing itself).
// The self-heating variant <name>_TH has two more pins: TJ, whose voltage is the junction
// temperature in °C, and TC, the case (TA, the ambient, from RthJA), through the Foster network of Zth. There the
// values that follow the temperature are behavioural sources of V(TJ).
//
// Vspice evaluates the same equations here (mos_dc, mos_caps) to fit the datasheet.

Mos_Model :: struct {
	pchan:                          bool,
	using ch:                       Channel,
	rg, rd, rs:                     f64,
	rd_tc1, rd_tc2, rs_tc1:         f64, // Rd and Rs rise with the temperature
	// capacitances
	cgs, cgi, cds:                  f64, // cgi: more of Cgs where the channel conducts
	cgd0, vjgd, mgd:                f64, // Cgd (cgd_c); vjgd 0: a constant one
	cox, vfgd, wgd:                 f64, // more of it with the gate above the drain; cox 0: none
	using body:                     Pn_Diode,
	// drain leakage (IDSS beyond the channel's and the diode's): a resistance D–S, 0 none, its
	// current rising e-fold every 1/tleak K
	rleak, tleak:                   f64,
	using foster:                   Foster, // thermal, junction to case or ambient
	test:                           Mos_Test,
}

// How the datasheet's graphs were measured, found by the fit where they differ from its table:
// not in the library. Leads in series with the drain in the output characteristics and in
// RDS(on) against VGS, and the junction's rise in the test's pulse, °C/W.
Mos_Test :: struct {
	r_out, r_vgs, zp: f64,
}

// The empty model: nothing in it until the datasheet gives it (mos_fit). A part left at its
// zero is not in the model: no RG, RD, RS, capacitance, body diode (IS 0), avalanche (BV 0),
// recovery (TT 0), leakage, temperature dependence or thermal network (nth 0); VC 0 is no
// velocity saturation, VJGD 0 a constant Cgd.
mos_model_default :: proc() -> Mos_Model {
	return Mos_Model{ch = {xn = 1, knee = 2}}
}

// ---------------------------------------------------------------------------
// The currents

// The values at junction temperature tj (°C).
Mos_At :: struct {
	using ch: Channel_At,
	rd, rs:   f64,
	body:     Pn_At,
}

mos_at :: proc(m: ^Mos_Model, tj: f64) -> Mos_At {
	dt := tj - T_REF
	a: Mos_At
	a.ch = channel_at(&m.ch, tj)
	a.rd = m.rd * (1 + m.rd_tc1 * dt + m.rd_tc2 * dt * dt)
	a.rs = m.rs * (1 + m.rs_tc1 * dt)
	a.body = pn_at(&m.body, tj)
	return a
}

// The channel branch's current (Rd, core, Rs in series) for drain vd and gate vg (source 0).
@(private = "file")
channel_current :: proc(m: ^Mos_Model, a: ^Mos_At, vg, vd: f64) -> f64 {
	r := a.rd + a.rs
	if r <= 0 do return channel_id(&m.ch, &a.ch, vg, vd)
	At :: struct {
		m:      ^Mos_Model,
		a:      ^Mos_At,
		vg, vd: f64,
	}
	at := At{m, a, vg, vd}
	lo, hi := 0.0, vd / r
	if vd < 0 do lo, hi = vd / r, 0
	return rising_root(&at, lo, hi, proc(at: ^At, i: f64) -> f64 {
		return i - channel_id(&at.m.ch, &at.a.ch, at.vg - i * at.a.rs, at.vd - i * (at.a.rd + at.a.rs))
	})
}

// Drain current into D (N-channel sense; a P-channel part by magnitudes) for gate vg and drain
// vd, source 0, at junction temperature tj: the channel and the body diode.
mos_dc :: proc(m: ^Mos_Model, vg, vd, tj: f64) -> f64 {
	a := mos_at(m, tj)
	ich := channel_current(m, &a, vg, vd)
	idb := pn_i(&m.body, &a.body, -vd) // the body diode, S to D, and its avalanche
	return ich - idb + mos_leak(m, vd, tj)
}

// The leakage element's current at vd (rleak, tleak).
mos_leak :: proc(m: ^Mos_Model, vd, tj: f64) -> f64 {
	if m.rleak <= 0 do return 0
	return vd / m.rleak * math.exp(m.tleak * (tj - T_REF))
}

// Body diode current (source to drain) for vsd, gate off.
mos_diode :: proc(m: ^Mos_Model, vsd, tj: f64) -> f64 {return -mos_dc(m, 0, -vsd, tj)}

// Cgd with the drain u above the gate, and its charge, the integral (0 at u 0 but for COX's).
cgd_c :: proc(m: ^Mos_Model, u: f64) -> f64 {
	c := junction_c(m.cgd0, m.vjgd, m.mgd, max(u, 0)) if m.vjgd > 0 else m.cgd0
	if m.cox > 0 do c += m.cox / (1 + math.exp(min((u + m.vfgd) / m.wgd, SOFT_MAX)))
	return c
}

cgd_q :: proc(m: ^Mos_Model, u: f64) -> f64 {
	q := m.cgd0 * u
	if m.vjgd > 0 && u > 0 {
		k := cgd_k(m)
		q = m.cgd0 * m.vjgd / k * (math.pow(1 + u / m.vjgd, k) - 1)
	}
	if m.cox > 0 do q -= m.cox * soft_plus(-(u + m.vfgd), m.wgd)
	return q
}

// 1 - MGD, kept off 0 (the integral is a logarithm there).
@(private = "file")
cgd_k :: proc(m: ^Mos_Model) -> f64 {
	k := 1 - m.mgd
	return k if abs(k) > 1e-3 else 1e-3
}

// The gate-source charge at v.
cgs_q :: proc(m: ^Mos_Model, v: f64) -> f64 {
	q := m.cgs * v
	if m.cgi > 0 do q += m.cgi * soft_plus(v - m.vto, cgs_w(m))
	return q
}

// How softly CGI comes in with the gate: as the channel does.
@(private = "file")
cgs_w :: proc(m: ^Mos_Model) -> f64 {return 2 * max(m.xn, 1) * K_OVER_Q * T0_K}

// Small-signal capacitances at vds, gate at the source (as datasheets measure them).
mos_caps :: proc(m: ^Mos_Model, vds: f64) -> (ciss, coss, crss: f64) {
	cgd := cgd_c(m, vds)
	cds := junction_c(m.cjo, m.vj, m.m, vds) + m.cds
	return m.cgs + cgd, cds + cgd, cgd
}

// The channel's gate voltage for drain current id, its drain dv above the gate or at vds. In
// the logarithm of the current, nearly straight over the subthreshold region's decades.
@(private = "file")
core_vgs :: proc(m: ^Mos_Model, a: ^Mos_At, id, dv: f64, fixed_vds := false, vds := 0.0) -> f64 {
	At :: struct {
		m:           ^Mos_Model,
		a:           ^Mos_At,
		id, dv, vds: f64,
		fixed:       bool,
	}
	at := At{m, a, id, dv, vds, fixed_vds}
	return rising_root(&at, a.vto - 10, a.vto + 60, proc(at: ^At, v: f64) -> f64 {
		d := at.vds if at.fixed else v + at.dv
		return math.ln(max(channel_id(&at.m.ch, &at.a.ch, v, max(d, 0)) / at.id, 1e-300))
	})
}

// The gate voltage at which the drain current is id with vds = vgs (the Vth test). The body
// diode is off there.
mos_vth :: proc(m: ^Mos_Model, id, tj: f64) -> f64 {
	a := mos_at(m, tj)
	// core: vgs_c = Vg - id·rs, vds_c = Vg - id·(rd+rs) = vgs_c - id·rd
	return core_vgs(m, &a, id, -id * a.rd) + id * a.rs
}

// The gate voltage at which the drain current is id with drain vds.
mos_vgs_at :: proc(m: ^Mos_Model, vds, id, tj: f64) -> f64 {
	a := mos_at(m, tj)
	return core_vgs(m, &a, id, 0, true, vds - id * (a.rd + a.rs)) + id * a.rs
}

// RDS(on): VDS/id at gate vgs (the body diode off).
mos_rdson :: proc(m: ^Mos_Model, vgs, id, tj: f64) -> f64 {
	a := mos_at(m, tj)
	// the channel's drain voltage for id
	At :: struct {
		m:      ^Mos_Model,
		a:      ^Mos_At,
		vg, id: f64,
	}
	at := At{m, &a, vgs - id * a.rs, id}
	short :: proc(at: ^At, v: f64) -> f64 {return channel_id(&at.m.ch, &at.a.ch, at.vg, v) - at.id}
	hi := 1.0
	for short(&at, hi) < 0 && hi < 1e4 do hi *= 4
	return rising_root(&at, 0, hi, short) / id + a.rd + a.rs
}

// VSD: the source-to-drain voltage at current i with the gate at the source. The body diode's,
// less where the channel carries some of it (a low threshold: its drain, below the gate,
// turns it on).
mos_vsd :: proc(m: ^Mos_Model, i, tj: f64) -> f64 {
	top := pn_vf(&m.body, i, tj)
	if math.is_nan(top) do return top // no body diode
	At :: struct {
		m:     ^Mos_Model,
		i, tj: f64,
	}
	at := At{m, i, tj}
	return rising_root(&at, 0, top, proc(at: ^At, v: f64) -> f64 {return mos_diode(at.m, v, at.tj) - at.i})
}

// ---------------------------------------------------------------------------
// Gate charge

GC_N :: 64

// The gate charge test: the gate driven by a small constant current, the drain held at VDD
// by a clamped load of ID until the part takes ID (VGS rises to the plateau), then falling
// (the plateau, the Miller charge), then on (VGS rising to vg_top). Quasi-static: the gate's
// voltage against the charge into it (Cgs and the Cgd branch), and the datasheet's Qgs (to
// the plateau) and Qgd (the plateau, until the channel leaves saturation).
Gate_Charge :: struct {
	n:        int,
	q, vg:    [GC_N]f64,
	qgs, qgd: f64,
}

@(private = "file")
Gc_Key :: struct {
	m:                   Mos_Model,
	vdd, id, tj, vg_top: f64,
}

mos_gate_charge :: proc(m: ^Mos_Model, vdd, id, tj, vg_top: f64) -> Gate_Charge {
	// a few kept: the fit and the drawing ask for the same many times
	@(static) keys: [4]Gc_Key
	@(static) vals: [4]Gate_Charge
	@(static) used: [4]bool
	@(static) next: int
	key := Gc_Key{m^, vdd, id, tj, vg_top}
	for i in 0 ..< 4 do if used[i] && keys[i] == key do return vals[i]
	g := gate_charge_calc(m, vdd, id, tj, vg_top)
	keys[next], vals[next], used[next] = key, g, true
	next = (next + 1) % 4
	return g
}

@(private = "file")
gate_charge_calc :: proc(m: ^Mos_Model, vdd, id, tj, vg_top: f64) -> Gate_Charge {
	g: Gate_Charge
	a := mos_at(m, tj)
	q0 := cgs_q(m, 0) // (a little at 0 V)
	charge :: proc(m: ^Mos_Model, a: ^Mos_At, q0, vdd, vg, vd, i: f64) -> f64 {
		vs1, vd1 := i * a.rs, vd - i * a.rd
		return cgs_q(m, vg - vs1) - q0 + cgd_q(m, vdd) - cgd_q(m, vd1 - vg)
	}
	add :: proc(g: ^Gate_Charge, q, vg: f64) {
		if g.n < GC_N {
			g.q[g.n], g.vg[g.n] = q, vg
			g.n += 1
		}
	}
	// up to the plateau, the drain at VDD
	vpl := mos_vgs_at(m, vdd, id, tj)
	NA :: 16
	top_a := min(vpl, vg_top)
	for k in 0 ..< NA {
		vg := top_a * f64(k) / f64(NA - 1)
		i := clamp(mos_dc(m, vg, vdd, tj) - mos_leak(m, vdd, tj), 0, id)
		add(&g, charge(m, &a, q0, vdd, vg, vdd, i), vg)
	}
	g.qgs = g.q[g.n - 1]
	if vg_top <= vpl do return g
	// the drain falling, ID flowing: to where the gate is at vg_top
	vd_end := id * mos_rdson(m, vg_top, id, tj)
	if vd_end >= vdd do return g
	NB :: GC_N - NA
	prev_q, prev_d := g.qgs, 1.0
	for j in 1 ..= NB {
		vd := vdd * math.pow(vd_end / vdd, f64(j) / f64(NB))
		vg := mos_vgs_at(m, vd, id, tj)
		q := charge(m, &a, q0, vdd, vg, vd, id)
		add(&g, q, vg)
		// the plateau's end: the core's drain at its saturation voltage
		if g.qgd == 0 {
			vgc, vdc := vg - id * a.rs, vd - id * (a.rd + a.rs)
			d := channel_saturated(&m.ch, &a.ch, vgc, vdc) // < 0 once out of saturation
			if j == 1 do prev_d = max(d, 1e-12)
			if d < 0 {
				f := prev_d / (prev_d - d)
				g.qgd = prev_q + clamp(f, 0, 1) * (q - prev_q) - g.qgs
			}
			prev_q, prev_d = q, d
		}
	}
	if g.qgd == 0 do g.qgd = g.q[g.n - 1] - g.qgs
	return g
}

// The gate's voltage at charge q (beyond the ends: their slope).
gate_charge_vg :: proc(g: ^Gate_Charge, q: f64) -> f64 {
	if g.n < 2 do return 0
	k := 1
	for k < g.n - 1 && g.q[k] < q do k += 1
	dq := g.q[k] - g.q[k - 1]
	if dq <= 0 do return g.vg[k]
	return g.vg[k - 1] + (q - g.q[k - 1]) / dq * (g.vg[k] - g.vg[k - 1])
}

// The charge at which the gate first reaches vg (beyond the end: the last slope).
gate_charge_q :: proc(g: ^Gate_Charge, vg: f64) -> f64 {
	if g.n < 2 do return 0
	k := 1
	for k < g.n - 1 && g.vg[k] < vg do k += 1
	dv := g.vg[k] - g.vg[k - 1]
	if dv <= 0 do return g.q[k]
	return g.q[k - 1] + (vg - g.vg[k - 1]) / dv * (g.q[k] - g.q[k - 1])
}

// The gate voltage the gate charge is computed to (and checked at): 20 V, or more if asked.
gate_charge_top :: proc(want: f64) -> f64 {return max(20, want)}

// ---------------------------------------------------------------------------
// The SPICE library

// The library text: the subcircuit <name> (D G S, parameter TJ) and <name>_TH (D G S TJ TC, or TA).
mos_lib_text :: proc(m: ^Mos_Model, info: Lib_Info) -> string {
	b := strings.builder_make(context.temp_allocator)
	w :: put_line
	name := info.name
	write_lib_header(&b, info, tcat("P" if m.pchan else "N", "-channel power MOSFET"), "D G S", &m.foster)
	// --- static: TJ a parameter
	bd := tcat(name, "_bd")
	// the body diode: from the source to the drain (P-channel: from the drain to the source)
	anode, cathode := "S", "D"
	if m.pchan do anode, cathode = "D", "S"
	w(&b, ".subckt ", name, " D G S params: TJ=25")
	write_series(&b, "rg", "G", "g1", m.rg)
	write_series(&b, "d", "D", "d1", m.rd, m.rd_tc1, m.rd_tc2)
	write_series(&b, "s", "s1", "S", m.rs, m.rs_tc1)
	write_channel(&b, &m.ch, "ch", "d1", "g1", "s1", m.pchan, .Param)
	write_caps(&b, m)
	if m.rleak > 0 {
		if m.tleak != 0 do w(&b, "Rleak D S {", num(m.rleak), "*exp(", num(-m.tleak), "*(TJ-25))}")
		else do w(&b, "Rleak D S ", num(m.rleak))
	}
	write_pn_diode(&b, &m.body, bd, anode, cathode, .Param)
	w(&b, ".ends ", name)
	// --- self-heating (with the datasheet's RthJC, RthJA or Zth): TJ a node
	if m.nth == 0 do return strings.to_string(b)
	w(&b, "")
	nm := tcat(name, "_TH")
	bd = tcat(nm, "_bd")
	if m.pchan do anode = "dp"
	else do cathode = "dp"
	w(&b, ".subckt ", nm, " D G S TJ ", foster_pin(&m.foster))
	w(&b, "Vpw D dp 0")
	write_series(&b, "rg", "G", "g1", m.rg)
	write_series(&b, "rd", "dp", "d1", m.rd, m.rd_tc1, m.rd_tc2, .Node)
	write_series(&b, "rs", "s1", "S", m.rs, m.rs_tc1, 0, .Node)
	write_channel(&b, &m.ch, "ch", "d1", "g1", "s1", m.pchan, .Node)
	write_caps(&b, m, "dp")
	if m.rleak > 0 do w(&b, "Bleak dp S I=V(dp,S)/", num(m.rleak), "*exp(", num(m.tleak), "*", TJ_DT[.Node], ")")
	write_pn_diode(&b, &m.body, bd, anode, cathode, .Node)
	write_foster(&b, &m.foster, "V(D,S)*I(Vpw)")
	w(&b, ".ends ", nm)
	return strings.to_string(b)
}

@(private = "file")
write_caps :: proc(b: ^strings.Builder, m: ^Mos_Model, drain := "D") {
	if m.cgs > 0 do put_line(b, "Cgs g1 s1 ", num(m.cgs))
	// a charge of the voltage V(hi,lo) (a P-channel's the other way round), over the capacitance c
	charge :: proc(b: ^strings.Builder, p: bool, name, hi, lo, q: string, c: f64) {
		hi, lo := hi, lo
		if p do hi, lo = lo, hi
		write_charge_sense(b, name, tcat(name, "q"), tcat(name, "i"), q, c)
		put_line(b, "F", name, " ", hi, " ", lo, " V", name, " 1")
	}
	volts :: proc(p: bool, hi, lo: string) -> string {return tcat("V(", lo if p else hi, ",", hi if p else lo, ")")}
	if m.cgi > 0 do charge(b, m.pchan, "gi", "g1", "s1", soft_plus_text(tcat(volts(m.pchan, "g1", "s1"), "-", num(m.vto)), num(cgs_w(m))), m.cgi)
	if c := m.cgd0 + m.cox; c > 0 && (m.vjgd > 0 || m.cox > 0) {
		// Cgd by its charge (cgd_q), the drain above the gate positive
		u := volts(m.pchan, "d1", "g1")
		q := tcat(num(m.cgd0 / c), "*", u)
		if m.vjgd > 0 {
			k := cgd_k(m)
			q = tcat(num(m.cgd0 / c), "*(min(", u, ",0)+", num(m.vjgd / k), "*(pow(1+max(", u, ",0)/", num(m.vjgd), ",", num(k), ")-1))")
		}
		if m.cox > 0 do q = tcat(q, "-", num(m.cox / c), "*", soft_plus_text(tcat("-(", u, "+", num(m.vfgd), ")"), num(m.wgd)))
		charge(b, m.pchan, "gd", "d1", "g1", q, c)
	} else if c > 0 do put_line(b, "Cgd g1 d1 ", num(c))
	if m.cds > 0 do put_line(b, "Cds ", drain, " S ", num(m.cds))
}

// ---------------------------------------------------------------------------
// The model in a datasheet file (:model {…})

@(private = "file")
mos_fields :: proc(m: ^Mos_Model) -> []Model_Field {
	fs := make([dynamic]Model_Field, context.temp_allocator)
	append(
		&fs,
		..[]Model_Field {
			{"vto", &m.vto}, {"kp", &m.kp}, {"theta", &m.theta}, {"dibl", &m.dibl}, {"vc", &m.vc}, {"xn", &m.xn}, {"knee", &m.knee},
			{"rg", &m.rg}, {"rd", &m.rd}, {"rs", &m.rs},
			{"tcv", &m.tcv}, {"bex", &m.bex}, {"rd-tc1", &m.rd_tc1}, {"rd-tc2", &m.rd_tc2}, {"rs-tc1", &m.rs_tc1},
			{"cgs", &m.cgs}, {"cgi", &m.cgi}, {"cds", &m.cds},
			{"cgd0", &m.cgd0}, {"vjgd", &m.vjgd}, {"mgd", &m.mgd}, {"cox", &m.cox}, {"vfgd", &m.vfgd}, {"wgd", &m.wgd},
			{"rleak", &m.rleak}, {"tleak", &m.tleak},
			{"test-r-out", &m.test.r_out}, {"test-r-vgs", &m.test.r_vgs}, {"test-zp", &m.test.zp},
		},
	)
	pn_fields(&m.body, &fs)
	return fs[:]
}

// ---------------------------------------------------------------------------
// The MOSFET as a datasheet's device (datasheet.odin)

// The sheet's MOSFET model, of the sheet's polarity.
mos_of :: proc(s: ^Datasheet) -> ^Mos_Model {
	if _, ok := s.model.(Mos_Model); !ok do s.model = mos_model_default()
	m := &s.model.(Mos_Model)
	m.pchan = s.p_type
	return m
}

MOS_CURVES :: DC_CURVES + CAP_CURVES + bit_set[Curve_Kind]{.Diode, .Bv_Tj, .Gate_Charge, .Zth}

mosfet_device :: proc() -> Device_Def {
	@(static) values := []Sheet_Value_Kind{.Vth, .Rdson, .Gfs, .Bvdss, .Idss, .Rg, .Ciss, .Coss, .Crss, .Qg, .Qgs, .Qgd, .Vsd, .Trr, .Qrr, .Rthjc, .Rthja}
	return Device_Def {
		name = "mosfet",
		title = "MOSFET",
		part = "MYFET",
		polarity = {"N-channel", "P-channel"},
		values = values,
		curves = MOS_CURVES,
		model_default = proc(s: ^Datasheet) {s.model = mos_model_default(); mos_of(s)},
		model_to_edn = proc(s: ^Datasheet) -> Edn {m := mos_of(s); return model_to_edn(mos_fields(m), &m.foster)},
		model_from_edn = proc(s: ^Datasheet, e: Edn) -> bool {m := mos_of(s); return model_from_edn(e, mos_fields(m), &m.foster)},
		fit = mos_fit,
		curve_y = proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64 {return curve_model_y(s, mos_of(s), c, x)},
		value_y = proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {return mos_value_model(mos_of(s), v)},
		lib_text = proc(s: ^Datasheet, info: Lib_Info) -> string {return mos_lib_text(mos_of(s), info)},
		check = mos_check,
	}
}
