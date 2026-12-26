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

// The p-n diode of the models made from datasheets – a diode's, a MOSFET's body diode – as
// Vspice evaluates it to fit the datasheet (ngspice's level-1 diode) and as a library writes
// it, of elements ngspice, Xyce and VACASK all have:
//
//   A ─|>─ K  Db (IS N RS, CJO VJ M) with its reverse recovery: TT, or with TM a soft one
//             (diode_recovery), and its avalanche Dbv beside it (BV IBV)
//
// The simulator's own temperature stays at its 27 °C (= TNOM: it changes nothing itself); the
// junction's is the subcircuit's parameter TJ or its node TJ (Tj_From).

BV_IS :: 1e-30 // the avalanche diode's IS and N: it carries nothing forward
BV_N :: 10.0
K_OVER_Q :: 1.38064852e-23 / 1.6021766208e-19
T_SIM :: 300.15 // the simulators' default temperature (27 °C), = TNOM
T_REF :: 25.0 // datasheet values are at 25 °C
T0_K :: T_REF + 273.15

// A part left at 0 is not in the model: no diode (IS), series resistance, capacitance,
// recovery (TT), avalanche (BV) or temperature dependence.
Pn_Diode :: struct {
	is, n, rsd:   f64,
	ikf:          f64, // high-level injection: N doubles past it (SPICE's IKF); 0 none
	eg, xti, trs: f64, // temperature: IS by EG and XTI (SPICE's), RS rises trs per K
	cjo, vj, m:   f64,
	tt, tm:       f64, // tm: the recovery's transit time (0: SPICE's abrupt TT)
	bv, ibv, tbv: f64, // BV rises tbv per K
}

// The values at a junction temperature.
Pn_At :: struct {
	is, n, rs, bv: f64, // N for the 27 °C simulator
}

pn_at :: proc(d: ^Pn_Diode, tj: f64) -> Pn_At {
	dt := tj - T_REF
	T := tj + 273.15
	a := Pn_At{n = 1, rs = d.rsd * (1 + d.trs * dt), bv = d.bv * (1 + d.tbv * dt)}
	// SPICE's IS(T) with N·vt(T), written for a simulator at 27 °C: N scaled by T/300.15
	// (EG 0: no temperature dependence in the model)
	if d.is > 0 && d.n > 0 {
		if d.eg <= 0 do T = T0_K
		a.is = d.is * math.exp((T / T0_K - 1) * d.eg / (d.n * K_OVER_Q * T)) * math.pow(T / T0_K, d.xti / d.n)
		a.n = d.n * T / T_SIM
	}
	return a
}

// Its current at v (anode to cathode): the diode and its avalanche.
pn_i :: proc(d: ^Pn_Diode, a: ^Pn_At, v: f64) -> f64 {
	i := diode_i(a.is, a.n, a.rs, 0, 0, v, d.ikf) if a.is > 0 else 0
	if a.bv > 0 do i += diode_i(BV_IS, BV_N, d.rsd, a.bv, d.ibv, v)
	return i
}

// Its forward voltage at current i (NaN: no diode).
pn_vf :: proc(d: ^Pn_Diode, i, tj: f64) -> f64 {
	a := pn_at(d, tj)
	if a.is <= 0 do return nan()
	return a.n * K_OVER_Q * T_SIM * math.ln(i / a.is + 1) + i * a.rs + pn_injection_v(a.n, d.ikf, i)
}

// The voltage more that high-level injection takes at current i: the junction's
// current divided by √(1 + I/IKF) (PSpice's and Xyce's IKF; ngspice's is another law), solved for
// its voltage. The library has the current at that voltage: 2·IKF·sinh(V/(N·vt)).
pn_injection_v :: proc(n, ikf, i: f64) -> f64 {
	return n * K_OVER_Q * T_SIM * math.asinh(max(i, 0) / (2 * ikf)) if ikf > 0 else 0
}

// Breakdown raised, where the datasheet gives only its min, until the avalanche leaves the
// reverse current i it gives at v (V(BR) ≥ 100 V at 100 µA beside IR ≤ 1 µA at 100 V).
pn_bv_clear :: proc(d: ^Pn_Diode, v, i: f64) {
	if d.bv <= 0 || i <= 0 || d.ibv <= 0 do return
	d.bv = max(d.bv, v + K_OVER_Q * T_SIM * math.ln(d.ibv / (0.01 * i)))
}

// The diode's current at junction voltage vd (ngspice's level-1 diode, at 27 °C; NBV 1).
diode_ij :: proc(is, n, bv, ibv, vd: f64) -> f64 {
	vt := K_OVER_Q * T_SIM
	vte := n * vt
	if vd >= -3 * vte do return is * (math.exp(min(vd / vte, 700)) - 1)
	xbv := diode_xbv(is, bv, ibv)
	if bv <= 0 || vd >= -xbv {
		arg := 3 * vte / (vd * math.E)
		arg = arg * arg * arg
		return -is * (1 + arg)
	}
	return -is * math.exp(min(-(xbv + vd) / vt, 700))
}

// The breakdown voltage ngspice uses (NBV 1), so that the current at -bv is ibv.
diode_xbv :: proc(is, bv, ibv: f64) -> f64 {
	if bv <= 0 do return 0
	vt := K_OVER_Q * T_SIM
	if ibv < is * bv / vt do return bv
	tol := 1e-3 * ibv
	xbv := bv - vt * math.ln(1 + ibv / is)
	for _ in 0 ..< 25 {
		xbv = bv - vt * math.ln(ibv / is + 1 - xbv / vt)
		xcbv := is * (math.exp((bv - xbv) / vt) - 1 + xbv / vt)
		if abs(xcbv - ibv) <= tol do break
	}
	return xbv
}

// The diode's current at terminal voltage v with series resistance rs: Newton on the
// junction voltage, kept inside a bracket.
diode_i :: proc(is, n, rs, bv, ibv, v: f64, ikf := 0.0) -> f64 {
	if rs <= 0 && ikf <= 0 do return diode_ij(is, n, bv, ibv, v)
	// vj + rs·i(vj) = v, increasing in vj
	lo := min(v, -abs(bv) - 50) if bv > 0 else min(v, -50)
	hi := max(v, 0)
	// forward: most of v on rs when large
	vj := min(v, n * K_OVER_Q * T_SIM * math.ln(max(v, 0) / (max(rs, 1e-9) * is) + 1))
	for _ in 0 ..< 100 {
		i := diode_ij(is, n, bv, ibv, vj)
		f := vj + rs * i + pn_injection_v(n, ikf, i) - v
		if f > 0 do hi = vj
		else do lo = vj
		if abs(f) < 1e-12 * max(abs(v), 1) do break
		h := 1e-6
		di := diode_ij(is, n, bv, ibv, vj + h) - i
		g := 1 + (rs * di + pn_injection_v(n, ikf, i + di) - pn_injection_v(n, ikf, i)) / h
		nx := vj - f / g
		if nx <= lo || nx >= hi || g <= 0 do nx = 0.5 * (lo + hi)
		if hi - lo < 1e-14 do break
		vj = nx
	}
	return diode_ij(is, n, bv, ibv, vj)
}

// Depletion capacitance of a junction reverse-biased by vr (SPICE, FC 0.5).
junction_c :: proc(cj, vj, mj, vr: f64) -> f64 {
	if cj <= 0 do return 0
	vd := -vr
	FC :: 0.5
	if vd < FC * vj do return cj * math.pow(1 - vd / vj, -mj)
	return cj / math.pow(1 - FC, 1 + mj) * (1 - FC * (1 + mj) + mj * vd / vj)
}

// Its charge at the junction voltage vd, junction_c's integral (0 at 0 V).
junction_q :: proc(cj, vj, mj, vd: f64) -> f64 {
	if cj <= 0 do return 0
	FC :: 0.5
	k := 1 - mj if abs(1 - mj) > 1e-3 else 1e-3
	q :: proc(cj, vj, k, vd: f64) -> f64 {return cj * vj / k * (1 - math.pow(1 - vd / vj, k))}
	if vd < FC * vj do return q(cj, vj, k, vd)
	u0 := FC * vj
	return q(cj, vj, k, u0) + cj / math.pow(1 - FC, 1 + mj) * ((1 - FC * (1 + mj)) * (vd - u0) +
		mj * (vd * vd - u0 * u0) / (2 * vj))
}

// ---------------------------------------------------------------------------
// Reverse recovery

// The datasheet's test: the diode carries if_, then its current is ramped down at didt (a
// clamped inductive load), or switched at once to the reverse current ir (a resistive load, as
// small diodes are tested), trr then ending where the reverse current has fallen to irr.
Recovery_Test :: struct {
	if_, didt, ir, irr: f64,
}

// The charge, time and peak reverse current in a test, by Lauritzen's charge control, as
// write_pn_diode puts it: with r = TT/TM, the diode's own current is i = (i_ext + r·p)/(1 + r),
// p following i_ext with the time constant TT. The junction recovers when i reaches 0 (i_ext =
// -r·p); then i stays 0 and the reverse current r·p decays with TT·TM/(TT + TM): the soft
// tail. TM 0: SPICE's abrupt TT (no tail). Qrr is all the reverse charge. A ramp's trr ends
// where the line through the tail's 90 % and 25 % points reaches 0 (JEDEC). (The junction
// capacitance's charge is not in it.)
diode_recovery :: proc(tt, tm: f64, test: Recovery_Test) -> (qrr, trr, irm: f64) {
	if_ := test.if_
	if tt <= 0 || if_ <= 0 || (test.didt <= 0 && test.ir <= 0) do return 0, 0, 0
	r := tt / tm if tm > 0 else 1e12
	tau := tt * tm / (tt + tm) if tm > 0 else 0
	if test.ir > 0 {
		// p = -IR + (IF + IR)·exp(-t/TT), until r·p = IR
		irm = min(test.ir, r * if_)
		ts := max(0, tt * math.ln((if_ + test.ir) / (test.ir * (1 + 1 / r))))
		trr = ts
		if test.irr > 0 && test.irr < irm do trr += tau * math.ln(irm / test.irr)
		return irm * (ts + tau), trr, irm
	}
	// p = IF - a·t + a·TT·(1 - exp(-t/TT)); the zero crossing at IF/a, the recovery ta after it
	a := test.didt
	tz := if_ / a
	At :: struct {
		if_, a, tt, r: f64,
	}
	at := At{if_, a, tt, r}
	// rises through 0 after tz (p > 0 there, < 0 by tz + TT)
	f :: proc(at: ^At, t: f64) -> f64 {
		i := at.if_ - at.a * t
		return -i - at.r * (i + at.a * at.tt * (1 - math.exp(-t / at.tt)))
	}
	hi := tz + tt
	for f(&at, hi) < 0 do hi += tt
	ta := rising_root(&at, tz, hi, f) - tz
	irm = a * ta
	// the tail Irm·exp(-t/tau): its 90 % at tau·ln(1/0.9), 25 % at tau·ln 4
	t90, t25 := tau * math.ln(1 / 0.9), tau * math.ln(f64(4))
	tb := t25 + 0.25 * (t25 - t90) / 0.65
	return 0.5 * irm * ta + irm * tau, ta + tb, irm
}

// TT and TM for the datasheet's Qrr and trr (either may be 0: not given), each in its test.
// Both: a soft recovery (TM from them). One: SPICE's abrupt TT from it (TM 0), as nothing
// gives the softness.
diode_recovery_fit :: proc(qrr: f64, q_test: Recovery_Test, trr: f64, t_test: Recovery_Test) -> (tt, tm: f64) {
	// TT for one of them; soft: TM = TT (the least-squares start), else TM 0
	one :: proc(want: f64, test: Recovery_Test, by_trr: bool, soft := false) -> f64 {
		At :: struct {
			want:         f64,
			test:         Recovery_Test,
			by_trr, soft: bool,
		}
		at := At{want, test, by_trr, soft}
		return math.exp(rising_root(&at, math.ln(f64(1e-12)), math.ln(f64(1e-3)), proc(at: ^At, x: f64) -> f64 {
			tt := math.exp(x)
			q, t, _ := diode_recovery(tt, tt if at.soft else 0, at.test)
			return math.ln(max(t if at.by_trr else q, 1e-300) / at.want)
		}))
	}
	if qrr <= 0 && trr <= 0 do return 0, 0
	if trr <= 0 do return one(qrr, q_test, false), 0
	if qrr <= 0 do return one(trr, t_test, true), 0
	// both: TT and TM by least squares on their logarithms (TM within TT/100 … 100·TT)
	Ctx :: struct {
		qrr, trr:       f64,
		q_test, t_test: Recovery_Test,
		ltt, ltm:       f64,
	}
	c := Ctx{qrr, trr, q_test, t_test, math.ln(one(qrr, q_test, false, true)), 0}
	c.ltm = c.ltt
	res :: proc(data: rawptr, out: ^[dynamic]f64) {
		c := (^Ctx)(data)
		tt, tm := math.exp(c.ltt), math.exp(c.ltm)
		q, _, _ := diode_recovery(tt, tm, c.q_test)
		_, t, _ := diode_recovery(tt, tm, c.t_test)
		append(out, math.ln(max(q, 1e-30) / c.qrr), math.ln(max(t, 1e-30) / c.trr))
	}
	params := []Fit_Param{
		{&c.ltt, math.ln(f64(1e-12)), math.ln(f64(1e-3)), false},
		{&c.ltm, math.ln(f64(1e-14)), math.ln(f64(1e-1)), false},
	}
	lsq_fit(params, res, &c)
	tt, tm = math.exp(c.ltt), math.exp(c.ltm)
	return tt, clamp(tm, tt / 100, 100 * tt)
}

// ---------------------------------------------------------------------------
// In a library

// Where a subcircuit's junction temperature is: its parameter TJ (values computed in the
// netlist) or its node TJ, whose voltage is the temperature in °C (self-heating: the values
// that follow it are behavioural sources).
Tj_From :: enum u8 {Param, Node}

// The junction temperature in an expression: in kelvin, and above 25 °C. (A node's is kept
// above 50 K: where a simulator's iteration may take it, the expressions still have a value.)
TJ_K := [Tj_From]string{.Param = "(TJ+273.15)", .Node = "max(min(V(TJ),427)+273.15,50)"}
TJ_DT := [Tj_From]string{.Param = "(TJ-25)", .Node = "(max(min(V(TJ),427),-223)-25)"}

// A line of a library from its parts.
put_line :: proc(b: ^strings.Builder, parts: ..string) {
	for p in parts do strings.write_string(b, p)
	strings.write_byte(b, '\n')
}

// The current of a capacitance whose charge is an expression: the charge over c as a voltage
// on node nx, across the capacitance c beside the sense source V<name>, whose current is the
// charge's derivative (an F source on V<name> takes it where it flows).
// tau: the current lags by it (R<name>), which keeps the solver's own small errors in the voltage
// from becoming large currents at its smallest time steps.
write_charge_sense :: proc(b: ^strings.Builder, name, nx, ndx, voltage: string, c: f64, digits := 6, tau := 0.0) {
	put_line(b, "B", name, " ", nx, " 0 V=", voltage)
	to := tcat(ndx, "r") if tau > 0 else ndx
	put_line(b, "V", name, " ", nx, " ", to, " 0")
	if tau > 0 do put_line(b, "R", name, " ", to, " ", ndx, " ", num(tau / max(c, 1e-15)))
	put_line(b, "C", name, " ", ndx, " 0 ", num(c, digits))
}

// Two nodes as they are, or the other way round for a part of the second polarity (P-channel,
// PNP), whose voltages and currents are.
by_polarity :: proc(p: bool, hi, lo: string) -> (string, string) {
	if p do return lo, hi
	return hi, lo
}

// A device's charge follows its voltages by this (s; write_charge_sense's tau): far under any
// device's own times.
CHARGE_LAG :: 1e-11

// A charge between hi and lo (the other way round in a part of the second polarity, p), given as
// a voltage over the capacitance c.
write_charge :: proc(b: ^strings.Builder, p: bool, name, hi, lo, voltage: string, c: f64) {
	a, k := by_polarity(p, hi, lo)
	write_charge_sense(b, name, tcat(name, "q"), tcat(name, "i"), voltage, c, tau = CHARGE_LAG)
	put_line(b, "F", name, " ", a, " ", k, " V", name, " 1")
}

// The charge a junction's current stores, t·i(d): a diode beside it with the transit time, which
// carries CHARGE_SHARE of the current itself, for the caller to take off (a smaller share needs a
// longer transit time, which the simulators' GMIN makes a capacitance of). A capacitance driven by
// the sensed current, as write_charge's, stops ngspice at the end of a switched-off transistor's
// charge.
CHARGE_SHARE :: 1e-3
write_junction_charge :: proc(b: ^strings.Builder, d: ^Pn_Diode, t: f64, name, a, k: string, tj: Tj_From, id: string) {
	q := Pn_Diode{is = d.is * CHARGE_SHARE, n = d.n, eg = d.eg, xti = d.xti, tt = t / CHARGE_SHARE}
	write_pn_diode(b, &q, name, a, k, tj, id)
}

// A series resistance between a and k: R<name>; with tc its resistance follows the junction
// temperature by the factor (1 + tc·dT + tc2·dT²); a 0-V source V<name> when the datasheet gives
// none (r 0: no made-up 1e-9 Ω).
write_series :: proc(b: ^strings.Builder, name, a, k: string, r: f64, tc := 0.0, tc2 := 0.0, tj := Tj_From.Param) {
	if r <= 0 {
		put_line(b, "V", name, " ", a, " ", k, " 0")
		return
	}
	if tc == 0 && tc2 == 0 {
		put_line(b, "R", name, " ", a, " ", k, " ", num(r))
		return
	}
	dt := TJ_DT[tj]
	f := tcat(num(r), "*(1+", num(tc), "*", dt)
	if tc2 != 0 do f = tcat(f, "+", num(tc2), "*", dt, "*", dt)
	if tj == .Param do put_line(b, "R", name, " ", a, " ", k, " {", f, ")}")
	else do put_line(b, "B", name, " ", a, " ", k, " I=V(", a, ",", k, ")/(", f, "))")
}

// How a leakage rises from 25 °C to tj by its activation energy ea (eV).
arrhenius :: proc(ea, tj: f64) -> f64 {return math.exp(ea / K_OVER_Q * (1 / T0_K - 1 / (tj + T0_K - T_REF)))}
// (the factor with its "*", "" for none)
arrhenius_text :: proc(ea: f64, tj: Tj_From) -> string {
	return tcat("*exp(", num(ea / K_OVER_Q), "*(1/", num(T0_K), "-1/", TJ_K[tj], "))") if ea != 0 else ""
}

// A leakage: a resistance, rleak 0 none, its current rising with the temperature by the
// activation energy eal.
Leak :: struct {
	rleak, eal: f64,
}

leak_i :: proc(l: ^Leak, v, tj: f64) -> f64 {
	if l.rleak <= 0 do return 0
	return v / l.rleak * arrhenius(l.eal, tj)
}

write_leak :: proc(b: ^strings.Builder, l: ^Leak, name, a, k: string, tj: Tj_From) {
	if l.rleak <= 0 do return
	switch {
	case tj == .Node:
		put_line(b, "B", name, " ", a, " ", k, " I=V(", a, ",", k, ")/", num(l.rleak), arrhenius_text(l.eal, tj))
	case l.eal != 0: put_line(b, "R", name, " ", a, " ", k, " {", num(l.rleak), arrhenius_text(-l.eal, tj), "}")
	case: put_line(b, "R", name, " ", a, " ", k, " ", num(l.rleak))
	}
}

// IS at the junction temperature over IS at 25 °C (pn_at's formula).
pn_is_ratio :: proc(d: ^Pn_Diode, tj: Tj_From) -> string {
	T := TJ_K[tj]
	return tcat(
		"exp((", T, "/298.15-1)*", num(d.eg), "/(", num(d.n), "*", num(K_OVER_Q), "*", T, "))*pow(", T, "/298.15,",
		num(d.xti / d.n), ")",
	)
}

// The diode from anode a to cathode k, its .model cards <name> and <name>v (its avalanche).
// With the temperature a node, the diode itself stays at 25 °C, and a voltage in series and a
// current across it make it one at T: V = (T/T0)·V0 - (T/T0 - 1)·EG - kT/q·XTI·ln(T/T0) at the
// same current, and IS(T) - IS the reverse current (which also makes it none at 0 V).
// id: for its nodes and elements, where a subcircuit has more than one diode.
// With TM the recovery is soft (Lauritzen's charge control): the diode's current i is sensed
// (Vbs), lagged by TM·TT/(TM+TT) (Rq, Cq: V(qm) = its lagged copy p), and TT/TM·(i - p) more
// flows – i - p being Cq's current, at DC nothing more.
// bv_n: the avalanche diode's N.
write_pn_diode :: proc(
	b: ^strings.Builder, d: ^Pn_Diode, name, a, k: string, tj: Tj_From, id := "", bv_n := BV_N,
) {
	dr, dj, dh, dbs, dbx := tcat("dr", id), tcat("dj", id), tcat("dh", id), tcat("dbs", id), tcat("dbx", id)
	on := d.is > 0
	if on || d.cjo > 0 {
		da := a
		varies := tj == .Node && on && d.eg > 0
		if varies && d.rsd > 0 {
			write_series(b, tcat("sd", id), a, dr, d.rsd, d.trs, 0, tj)
			da = dr
		}
		if varies {
			T := TJ_K[tj]
			put_line(
				b, "Bvt", id, " ", da, " ", dj, " V=(", T, "/298.15-1)*(max(V(", dj, ",", k, "),0)-", num(d.eg), ")-",
				num(K_OVER_Q * d.xti), "*", T, "*ln(", T, "/298.15)",
			)
			put_line(b, "Bis", id, " ", k, " ", da, " I=", num(d.is), "*(", pn_is_ratio(d, tj), "-1)")
			da = dj
		}
		if d.ikf > 0 && on {
			// (SINH_MAX: beyond it a straight line, for the simulator's first guesses)
			SINH_MAX :: 10.0
			_, n := pn_card_is_n(d, tj)
			u := tcat("V(", da, ",", dh, ")/(", num(K_OVER_Q * T_SIM), "*", strings.trim(n, "{}"), ")")
			near := tcat("max(min(", u, ",", num(SINH_MAX), "),", num(-SINH_MAX), ")")
			put_line(
				b, "Bhi", id, " ", da, " ", dh, " I=", num(2 * d.ikf), "*(sinh(", near, ")+", num(math.cosh(SINH_MAX)),
				"*(", u, "-", near, "))",
			)
			da = dh
		}
		card := d^
		if d.tm > 0 && d.tt > 0 && on {
			// (the junction's capacitance beside it: its current is not the diode's)
			if d.cjo > 0 {
				cap := Pn_Diode{cjo = d.cjo, vj = d.vj, m = d.m}
				put_line(b, "Dbj", id, " ", a, " ", k, " ", name, "j")
				put_line(b, pn_card(&cap, tcat(name, "j"), tj, with_rs = false))
				card.cjo = 0
			}
			put_line(b, "Db", id, " ", da, " ", dbs, " ", name)
			put_line(b, "Vbs", id, " ", dbs, " ", k, " 0")
			put_line(b, "Bpq", id, " 0 qm", id, " I=I(Vbs", id, ")")
			put_line(b, "Rq", id, " qm", id, " 0 1")
			// i - p is Cq's current (Vcq): exactly 0 at DC, not a difference of two currents
			put_line(b, "Cq", id, " qm", id, " qc", id, " ", num(d.tt * d.tm / (d.tt + d.tm)))
			put_line(b, "Vcq", id, " qc", id, " 0 0")
			put_line(b, "Brr", id, " ", a, " ", k, " I=", num(d.tt / d.tm), "*I(Vcq", id, ")")
		} else do put_line(b, "Db", id, " ", da, " ", k, " ", name)
		put_line(b, pn_card(&card, name, tj, with_rs = !varies))
	}
	if d.bv <= 0 do return
	bv, bk := num(d.bv), k
	if d.tbv != 0 do switch tj {
	case .Param: bv = tcat("{", num(d.bv), "*(1+", num(d.tbv), "*", TJ_DT[tj], ")}")
	case .Node:
		// BV(T): the voltage across it is (1 + TBV·dT) times the avalanche diode's
		bk = dbx
		put_line(b, "Bbv", id, " ", dbx, " ", k, " V=", num(d.tbv), "*", TJ_DT[tj], "*V(", a, ",", dbx, ")")
	}
	put_line(b, "Dbv", id, " ", a, " ", bk, " ", name, "v")
	put_line(
		b, ".model ", name, "v D(IS=", num(BV_IS), " N=", num(bv_n), tcat(" RS=", num(d.rsd)) if d.rsd > 0 else "",
		" BV=", bv, " IBV=", num(d.ibv), " NBV=1)",
	)
}

// The diode's .model card (its avalanche apart); with the temperature a parameter IS, N and RS
// follow it.
@(private = "file")
pn_card :: proc(d: ^Pn_Diode, name: string, tj: Tj_From, with_rs: bool) -> string {
	cj := tcat(" CJO=", num(d.cjo), " VJ=", num(d.vj), " M=", num(d.m)) if d.cjo > 0 else ""
	// (Xyce leaves TT out of a diode without CJO)
	if d.cjo <= 0 && d.tt > 0 && d.tm <= 0 do cj = " CJO=1e-18"
	// its capacitance only (no forward data): a junction that conducts nothing
	if d.is <= 0 do return tcat(".model ", name, " D(IS=", num(BV_IS), cj, ")")
	is, n := pn_card_is_n(d, tj)
	rs := num(d.rsd)
	if tj == .Param {
		if d.trs != 0 do rs = tcat("{", rs, "*(1+", num(d.trs), "*", TJ_DT[tj], ")}")
	}
	tt := 0.0 if d.tm > 0 else d.tt // a soft recovery: the subcircuit's (write_pn_diode)
	return tcat(
		".model ", name, " D(IS=", is, " N=", n, tcat(" RS=", rs) if with_rs && d.rsd > 0 else "", cj, " TT=", num(tt),
		")",
	)
}

// A card's IS and N: at 25 °C, or following the parameter TJ.
@(private = "file")
pn_card_is_n :: proc(d: ^Pn_Diode, tj: Tj_From) -> (is, n: string) {
	is, n = num(d.is), num(d.n * T0_K / T_SIM)
	if tj == .Node || d.eg <= 0 do return
	return tcat("{", is, "*", pn_is_ratio(d, tj), "}"), tcat("{", num(d.n), "*", TJ_K[tj], "/", num(T_SIM), "}")
}

// Its numbers in a datasheet file's :model (prefix: before their names, where a model has
// more than one diode).
pn_fields :: proc(d: ^Pn_Diode, fs: ^[dynamic]Model_Field, prefix := "") {
	for f in ([]Model_Field{
			{"is", &d.is}, {"n", &d.n}, {"rsd", &d.rsd}, {"ikf", &d.ikf}, {"eg", &d.eg}, {"xti", &d.xti}, {
				"trs", &d.trs,
			},
			{"cjo", &d.cjo}, {"vj", &d.vj}, {"m", &d.m}, {"tt", &d.tt}, {"tm", &d.tm},
			{"bv", &d.bv}, {"ibv", &d.ibv}, {"tbv", &d.tbv},
	}) {
		append(fs, Model_Field{tcat(prefix, f.name), f.p})
	}
}
