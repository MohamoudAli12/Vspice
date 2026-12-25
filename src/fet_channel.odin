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

// A field-effect channel fitted to a datasheet, as one smooth equation of its gate and drain
// voltages (a behavioural source in the library: SPICE's level-1 to 3 cores turn from off to
// saturation to the on state at corners, where a real part, thousands of cells in parallel,
// does not):
//
//   S    = XN·kT/q                                    the subthreshold slope
//   Vov  = 2S·ln(1 + exp((VGS - Vth(T) + DIBL·VDS)/2S))    the gate's drive, e-fold per S below Vth
//   Vsat = VC·(√(1 + 2·Vov/VC) - 1)                   where ID is largest (VC: velocity saturation)
//   Ve   = VDS/(1 + (VDS/Vsat)^KNEE)^(1/KNEE)         VDS, held at Vsat past it
//   ID   = KP(T)·(Vov - Ve/2)·Ve / ((1 + THETA·Vov)·(1 + Ve/VC))
//
//   Vth(T) = VTO - TCV·(T - 25 °C)      KP(T) = KP·(T/298.15 K)^-BEX
//
// With VDS below 0 the drain is the source (its gate drive VGD).
Channel :: struct {
	vto, kp, theta, dibl: f64, // dibl: V/V of VDS
	vc:                   f64, // velocity saturation, V; 0 none
	xn:                   f64, // the subthreshold slope over kT/q (≥ 1)
	knee:                 f64, // how sharply the on state turns to saturation
	tcv, bex:             f64, // Vth falls tcv V/K, KP ∝ T^-bex
}

// The channel before its fit: an ideal slope, a square corner's usual softness.
CHANNEL_EMPTY :: Channel{xn = 1, knee = 2}

// Its values at a junction temperature.
Channel_At :: struct {
	vto, kp, s: f64,
}

// A drain's smallest saturation voltage: the channel off (Vov 0) divides by it.
CHANNEL_VSAT_MIN :: 1e-9
// The largest exponent asked of exp (ngspice's goes straight from 228 on): past it ln(1 + exp(x))
// is x.
SOFT_MAX :: 200.0

channel_at :: proc(c: ^Channel, tj: f64) -> Channel_At {
	T := tj + T0_K - T_REF
	return {c.vto - c.tcv * (tj - T_REF), c.kp * math.pow(T / T0_K, -c.bex), max(c.xn, 1) * K_OVER_Q * T}
}

// max(x, 0) with its corner rounded over a few w: w·ln(1 + exp(x/w)).
soft_plus :: proc(x, w: f64) -> f64 {return x if x > SOFT_MAX * w else w * math.ln(1 + math.exp(x / w))}

channel_vsat :: proc(c: ^Channel, ov: f64) -> f64 {
	return (c.vc * (math.sqrt(1 + 2 * ov / c.vc) - 1) if c.vc > 0 else ov) + CHANNEL_VSAT_MIN
}

channel_id :: proc(c: ^Channel, a: ^Channel_At, vgs, vds: f64) -> f64 {
	v := abs(vds)
	ov := soft_plus(vgs + max(-vds, 0) - a.vto + c.dibl * v, 2 * a.s)
	ve := vds / math.pow(1 + math.pow(v / channel_vsat(c, ov), c.knee), 1 / c.knee)
	i := a.kp * (ov - 0.5 * abs(ve)) * ve / (1 + c.theta * ov)
	return i / (1 + abs(ve) / c.vc) if c.vc > 0 else i
}

// How far the drain vds is above the channel's saturation (below 0: its on state).
channel_saturated :: proc(c: ^Channel, a: ^Channel_At, vgs, vds: f64) -> f64 {
	return vds - channel_vsat(c, soft_plus(vgs - a.vto + c.dibl * vds, 2 * a.s))
}

// soft_plus in a library's expression.
soft_plus_text :: proc(x, w: string) -> string {
	u, top := tcat("(", x, ")/(", w, ")"), num(SOFT_MAX)
	return tcat("(", w, ")*(ln(1+exp(min(", u, ",", top, ")))+max(", u, "-", top, ",0))")
}

// A channel between its drain and source resistances, which rise with the temperature: a
// field-effect transistor without its junctions and capacitances.
Fet :: struct {
	using ch:               Channel,
	rd, rs:                 f64,
	rd_tc1, rd_tc2, rs_tc1: f64,
}

Fet_At :: struct {
	using ch: Channel_At,
	rd, rs:   f64,
}

fet_at :: proc(f: ^Fet, tj: f64) -> Fet_At {
	dt := tj - T_REF
	return {channel_at(&f.ch, tj), f.rd * (1 + f.rd_tc1 * dt + f.rd_tc2 * dt * dt), f.rs * (1 + f.rs_tc1 * dt)}
}

// Its current (Rd, the channel, Rs in series) for drain vd and gate vg (source 0).
fet_id :: proc(f: ^Fet, a: ^Fet_At, vg, vd: f64) -> f64 {
	r := a.rd + a.rs
	if r <= 0 do return channel_id(&f.ch, &a.ch, vg, vd)
	At :: struct {
		f:      ^Fet,
		a:      ^Fet_At,
		vg, vd: f64,
	}
	at := At{f, a, vg, vd}
	lo, hi := 0.0, vd / r
	if vd < 0 do lo, hi = vd / r, 0
	return rising_root(&at, lo, hi, proc(at: ^At, i: f64) -> f64 {
		return i - channel_id(&at.f.ch, &at.a.ch, at.vg - i * at.a.rs, at.vd - i * (at.a.rd + at.a.rs))
	})
}

// The channel's gate voltage for drain current id, its drain dv above the gate or at vds. In
// the logarithm of the current, nearly straight over the subthreshold region's decades.
@(private = "file")
channel_vgs :: proc(f: ^Fet, a: ^Fet_At, id, dv: f64, fixed_vds := false, vds := 0.0) -> f64 {
	At :: struct {
		f:           ^Fet,
		a:           ^Fet_At,
		id, dv, vds: f64,
		fixed:       bool,
	}
	at := At{f, a, id, dv, vds, fixed_vds}
	return rising_root(&at, a.vto - 10, a.vto + 60, proc(at: ^At, v: f64) -> f64 {
		d := at.vds if at.fixed else v + at.dv
		return math.ln(max(channel_id(&at.f.ch, &at.a.ch, v, max(d, 0)) / at.id, 1e-300))
	})
}

// The gate voltage at which the drain current is id with the drain at the gate (a MOSFET's
// Vth test).
fet_vth :: proc(f: ^Fet, id, tj: f64) -> f64 {
	a := fet_at(f, tj)
	// core: vgs_c = Vg - id·rs, vds_c = Vg - id·(rd+rs) = vgs_c - id·rd
	return channel_vgs(f, &a, id, -id * a.rd) + id * a.rs
}

// The gate voltage at which the drain current is id with drain vds.
fet_vgs_at :: proc(f: ^Fet, vds, id, tj: f64) -> f64 {
	a := fet_at(f, tj)
	return channel_vgs(f, &a, id, 0, true, vds - id * (a.rd + a.rs)) + id * a.rs
}

// RDS(on): VDS/id at gate vgs.
fet_rdson :: proc(f: ^Fet, vgs, id, tj: f64) -> f64 {
	a := fet_at(f, tj)
	// the channel's drain voltage for id
	At :: struct {
		f:      ^Fet,
		a:      ^Fet_At,
		vg, id: f64,
	}
	at := At{f, &a, vgs - id * a.rs, id}
	short :: proc(at: ^At, v: f64) -> f64 {return channel_id(&at.f.ch, &at.a.ch, at.vg, v) - at.id}
	hi := 1.0
	for short(&at, hi) < 0 && hi < 1e4 do hi *= 4
	return rising_root(&at, 0, hi, short) / id + a.rd + a.rs
}

fet_fields :: proc(f: ^Fet, fs: ^[dynamic]Model_Field) {
	append(
		fs,
		..[]Model_Field {
			{"vto", &f.vto}, {"kp", &f.kp}, {
				"theta", &f.theta,
			}, {"dibl", &f.dibl}, {"vc", &f.vc}, {"xn", &f.xn}, {"knee", &f.knee},
			{"rd", &f.rd}, {"rs", &f.rs},
			{"tcv", &f.tcv}, {"bex", &f.bex}, {"rd-tc1", &f.rd_tc1}, {"rd-tc2", &f.rd_tc2}, {"rs-tc1", &f.rs_tc1},
		},
	)
}

// The transistor between d and s, the gate at g: its resistances to the nodes d1 and s1, and
// the channel <name> between them.
write_fet :: proc(b: ^strings.Builder, f: ^Fet, name, d, g, s: string, p: bool, tj: Tj_From) {
	write_series(b, "d" if tj == .Param else "rd", d, "d1", f.rd, f.rd_tc1, f.rd_tc2, tj)
	write_series(b, "s" if tj == .Param else "rs", "s1", s, f.rs, f.rs_tc1, 0, tj)
	write_channel(b, &f.ch, name, "d1", g, "s1", p, tj)
}

// The channel between d and s with the gate g (p: P-channel, its voltages the other way round):
// its gate drive on the node <name>o (kept from below 0, where a simulator's guess may have it),
// its current from that and VDS.
write_channel :: proc(b: ^strings.Builder, c: ^Channel, name, d, g, s: string, p: bool, tj: Tj_From) {
	hi, lo, gp, gm := d, s, g, s
	if p do hi, lo, gp, gm = s, d, s, g
	vds := tcat("V(", hi, ",", lo, ")")
	T := TJ_K[tj]
	vto := num(c.vto)
	if c.tcv != 0 do vto = tcat(vto, "+", num(c.tcv), "*", TJ_DT[tj])
	drive := tcat(name, "o")
	put_line(
		b, "B", drive, " ", drive, " 0 V=",
		soft_plus_text(
			tcat("V(", gp, ",", gm, ")+max(-", vds, ",0)-", vto, "+", num(c.dibl), "*abs(", vds, ")"),
			tcat(num(2 * max(c.xn, 1) * K_OVER_Q), "*", T),
		),
	)
	ov := tcat("max(V(", drive, "),0)")
	sat := tcat(
		"(", num(c.vc), "*(sqrt(1+", num(2 / c.vc), "*", ov, ")-1)+", num(CHANNEL_VSAT_MIN), ")",
	) if c.vc > 0 else tcat("(", ov, "+", num(CHANNEL_VSAT_MIN), ")")
	// Ve over VDS (of VDS over Vsat, kept where its power is a number)
	h := tcat("pow(1+pow(min(abs(", vds, ")/", sat, ",1e9),", num(c.knee), "),", num(-1 / c.knee), ")")
	i := num(c.kp)
	if c.bex != 0 do i = tcat(i, "*pow(", T, "/", num(T0_K), ",", num(-c.bex), ")")
	i = tcat(i, "*(", ov, "-0.5*abs(", vds, ")*", h, ")*", vds, "*", h)
	if c.theta > 0 do i = tcat(i, "/(1+", num(c.theta), "*", ov, ")")
	if c.vc > 0 do i = tcat(i, "/(1+abs(", vds, ")*", h, "/", num(c.vc), ")")
	put_line(b, "B", name, " ", hi, " ", lo, " I=", i)
}

// The type of the transistor whose channel a subcircuit's line is, "NMOS", "PMOS", "NJF" or
// "PJF" ("" for any other line): write_fet's source, named by the device (MOS_CHANNEL,
// JFET_CHANNEL).
channel_type :: proc(l: string) -> string {
	low := lower(l)
	is :: proc(low, name, hi, lo: string) -> bool {
		return strings.has_prefix(low, tcat("b", name, " ", hi, " ", lo, " "))
	}
	if is(low, MOS_CHANNEL, "d1", "s1") do return "NMOS"
	if is(low, MOS_CHANNEL, "s1", "d1") do return "PMOS"
	if is(low, JFET_CHANNEL, "d1", "s1") do return "NJF"
	if is(low, JFET_CHANNEL, "s1", "d1") do return "PJF"
	return ""
}

MOS_CHANNEL :: "ch"
JFET_CHANNEL :: "jch"
