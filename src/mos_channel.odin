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
	put_line(b, "B", drive, " ", drive, " 0 V=", soft_plus_text(tcat("V(", gp, ",", gm, ")+max(-", vds, ",0)-", vto, "+", num(c.dibl), "*abs(", vds, ")"), tcat(num(2 * max(c.xn, 1) * K_OVER_Q), "*", T)))
	ov := tcat("max(V(", drive, "),0)")
	sat := tcat("(", num(c.vc), "*(sqrt(1+", num(2 / c.vc), "*", ov, ")-1)+", num(CHANNEL_VSAT_MIN), ")") if c.vc > 0 else tcat("(", ov, "+", num(CHANNEL_VSAT_MIN), ")")
	// Ve over VDS (of VDS over Vsat, kept where its power is a number)
	h := tcat("pow(1+pow(min(abs(", vds, ")/", sat, ",1e9),", num(c.knee), "),", num(-1 / c.knee), ")")
	i := num(c.kp)
	if c.bex != 0 do i = tcat(i, "*pow(", T, "/", num(T0_K), ",", num(-c.bex), ")")
	i = tcat(i, "*(", ov, "-0.5*abs(", vds, ")*", h, ")*", vds, "*", h)
	if c.theta > 0 do i = tcat(i, "/(1+", num(c.theta), "*", ov, ")")
	if c.vc > 0 do i = tcat(i, "/(1+abs(", vds, ")*", h, "/", num(c.vc), ")")
	put_line(b, "B", name, " ", hi, " ", lo, " I=", i)
}

// The type of the MOSFET whose channel a subcircuit's line is, "NMOS" or "PMOS" ("" for any
// other line): write_channel's source as mos_lib_text has it, between d1 and s1.
channel_type :: proc(l: string) -> string {
	low := lower(l)
	if strings.has_prefix(low, "bch d1 s1 ") do return "NMOS"
	if strings.has_prefix(low, "bch s1 d1 ") do return "PMOS"
	return ""
}
