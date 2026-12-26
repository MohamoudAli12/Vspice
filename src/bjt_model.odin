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

// A bipolar transistor's model made from its datasheet (datasheet_model.odin, bjt_fit.odin), as
// Gummel and Poon's: a subcircuit of elements ngspice, Xyce and VACASK all have,
//
//   B ─ Rb ─ bi ─┬─ base-collector: IR/BR, Cjc, TR, the avalanche, ICBO ─ ci ─ Rc ─ C
//                └─ base-emitter: IF/BF and the leakage ILE, Cje, TF ─ ei ─ Re ─ E
//   ci ─ transport (IF - IR)/qb ─ ei
//
// IF and IR, the two junctions' currents, are those of p-n diodes (pn_diode.odin) beside the
// transistor, at copies of its junction voltages; what flows in it is made of them:
//
//   IC  = (IF - IR)/qb - IR/BR(T)        IB = IF/BF(T) + ILE/(T/T0)^XTB + IR/BR(T)
//   qb  = q1/2·(1 + (1 + 4·(IF + IR)/IK)^NK)      q1 = 1/(1 - VBC/VAF)      IK = IKF(T)·(1 + VCB/0.7 V)^PKF
//
// BF and BR rise as (T/T0)^XTB, IKF as (T/T0)^TIKF; the gain's fall at large currents sets in later with
// more voltage across the collector junction, and earlier towards saturation (PKF; 0.7 V + VCB
// kept above 0). The base's stored charge is TF·IF·(1 + IF/ITF)
// + TR·IR. With the open base's breakdown below the collector-base junction's (V(BR)CEO <
// V(BR)CBO) the transport current is multiplied near it, by 1/(1 - (VCB/BV)^AVN).
//
// Vspice evaluates the same equations here to fit the datasheet.

Bjt_Model :: struct {
	pnp:                      bool,
	f, le:                    Pn_Diode, // the transport's IS, N and temperature; the base leakage's IS and N
	be, bc:                   Pn_Diode, // the junctions' capacitances and avalanches
	bf, br, xtb:              f64, // br 0: no base current for IR
	ikf, nk, tikf, pkf:       f64, // ikf 0: no high-level injection; pkf 0: the same at every VCB
	vaf:                      f64, // 0: no Early effect
	rb, re, rc, rc_tc1:       f64,
	avn:                      f64, // 0: no multiplication
	tf, itf, tr:              f64, // itf 0: tf at every current
	using leak:               Leak, // ICBO, collector to base
	using foster:             Foster,
}

bjt_model_default :: proc() -> Bjt_Model {return Bjt_Model{f = {n = 1}, le = {n = 2}, nk = 0.5}}

// The sheet's transistor model, of the sheet's polarity.
bjt_of :: proc(s: ^Datasheet) -> ^Bjt_Model {
	if _, ok := s.model.(Bjt_Model); !ok do s.model = bjt_model_default()
	m := &s.model.(Bjt_Model)
	m.pnp = s.p_type
	return m
}

// The base leakage's diode, its temperature as the transport's.
@(private = "file")
leak_diode :: proc(m: ^Bjt_Model) -> Pn_Diode {
	d := m.le
	d.eg, d.xti = m.f.eg, m.f.xti
	return d
}

// ---------------------------------------------------------------------------
// The currents (an NPN's sense; a PNP by magnitudes)

// The values at a junction temperature.
Bjt_At :: struct {
	tj:                f64,
	f, le, bc:         Pn_At,
	ibf, ibr, il, ikf: f64, // 1/BF, 1/BR, the leakage's factor
	rc:                f64,
}

bjt_at :: proc(m: ^Bjt_Model, tj: f64) -> Bjt_At {
	t := (tj + T0_K - T_REF) / T0_K
	tb := math.pow(t, -m.xtb)
	le := leak_diode(m)
	return {
		tj = tj,
		f = pn_at(&m.f, tj),
		le = pn_at(&le, tj),
		bc = pn_at(&m.bc, tj),
		ibf = tb / m.bf if m.bf > 0 else 0,
		ibr = tb / m.br if m.br > 0 else 0,
		il = tb,
		ikf = m.ikf * math.pow(t, m.tikf),
		rc = m.rc * (1 + m.rc_tc1 * (tj - T_REF)),
	}
}

// The multiplication's largest VCB over the breakdown voltage (the avalanche diode takes over).
BJT_AV_TOP :: 0.98

// N of its junctions' avalanche diodes: at the volt they see forward they still carry nothing
// (with pn_diode.odin's BV_N, for larger ones, ngspice can stop when the transistor switches).
BJT_BV_N :: 1.0

// The terminal currents IC and IB for the junctions' voltages (inside RB, RC and RE), and the
// junctions' own currents.
Bjt_I :: struct {
	ic, ib, i_f, i_r: f64,
}

bjt_i :: proc(m: ^Bjt_Model, a: ^Bjt_At, vbe, vbc: f64) -> Bjt_I {
	i_f := diode_ij(a.f.is, a.f.n, 0, 0, vbe)
	i_r := diode_ij(a.f.is, a.f.n, 0, 0, vbc)
	ile := diode_ij(a.le.is, a.le.n, 0, 0, vbe) if a.le.is > 0 else 0
	ict := (i_f - i_r) / bjt_qb(m, a, vbc, i_f + i_r)
	ibe := i_f * a.ibf + ile * a.il
	ibc := i_r * a.ibr
	// collector to base: the leakage, the avalanche
	icb := leak_i(&m.leak, -vbc, a.tj)
	if m.bc.bv > 0 do icb -= diode_i(BV_IS, BJT_BV_N, 0, a.bc.bv, m.bc.ibv, vbc)
	if m.avn > 0 && vbc < 0 {
		p := math.pow(min(-vbc / a.bc.bv, BJT_AV_TOP), m.avn)
		icb += ict * p / (1 - p)
	}
	return {ict - ibc + icb, ibe + ibc - icb, i_f, i_r}
}

@(private = "file")
bjt_qb :: proc(m: ^Bjt_Model, a: ^Bjt_At, vbc, i: f64) -> f64 {
	qb := 1.0
	if m.ikf > 0 {
		ik := a.ikf
		if m.pkf > 0 do ik *= math.pow(soft_plus(BJT_VKF - vbc, BJT_VKF_SOFT) / BJT_VKF, m.pkf)
		qb = 0.5 * (1 + math.pow(1 + 4 * max(i, 0) / ik, m.nk))
	}
	if m.vaf > 0 do qb /= max(1 - vbc / m.vaf, BJT_Q1_MIN)
	return qb
}

// The voltage VCB counts from there, and how softly their sum is kept above 0, V.
BJT_VKF :: 0.7
BJT_VKF_SOFT :: 0.1

// 1 - VBC/VAF is kept above it (a simulator's first guesses).
BJT_Q1_MIN :: 0.05

// What a test sets, two of these: the collector and base currents, the collector-emitter and
// base-emitter voltages.
Bjt_Set :: enum u8 {Ic_Vce, Ic_Ib, Ib_Vce, Vbe_Vce}

// A solved operating point: the junctions' voltages and currents, the terminals' voltages.
Bjt_Op :: struct {
	using i:  Bjt_I,
	be, bc:   f64, // the junctions' voltages
	vbe, vce: f64, // the terminals'
}

// How far a current is from the one wanted: from a tenth of it on nearly by their logarithms,
// straight through 0.
@(private = "file")
cur :: proc(i, want: f64) -> f64 {
	s := 0.1 * max(abs(want), 1e-15)
	return math.asinh(i / s) - math.asinh(want / s)
}

// The same of a voltage, from 10 mV on (the drops of a junction's exponential currents).
@(private = "file")
volt :: proc(v, want: f64) -> f64 {return math.asinh((v - want) / 0.01)}

@(private = "file")
op_at :: proc(m: ^Bjt_Model, a: ^Bjt_At, be, bc: f64) -> Bjt_Op {
	i := bjt_i(m, a, be, bc)
	ve := (i.ic + i.ib) * m.re
	return {i, be, bc, be + i.ib * m.rb + ve, be - bc + i.ic * a.rc + ve}
}

// The point where the two quantities of set are x and y, between brackets: each quantity rises
// or falls one way with one junction's voltage while the other junction's holds the other.
@(private = "file")
op_nested :: proc(m: ^Bjt_Model, a: ^Bjt_At, set: Bjt_Set, x, y: f64) -> Bjt_Op {
	At :: struct {
		m:       ^Bjt_Model,
		a:       ^Bjt_At,
		set:     Bjt_Set,
		x, y, v: f64,
	}
	at := At{m, a, set, x, y, 0}
	V_TOP :: 2.0
	if set == .Ic_Ib {
		// the base-collector's voltage, the base-emitter's making IC
		on :: proc(at: ^At, bc: f64) -> Bjt_Op {
			at.v = bc
			return op_at(at.m, at.a, rising_root(at, 0, V_TOP, proc(at: ^At, be: f64) -> f64 {
					return cur(bjt_i(at.m, at.a, be, at.v).ic, at.x)
				}), bc)
		}
		low := -a.bc.bv if a.bc.bv > 0 else -200.0
		return on(&at, rising_root(&at, low, V_TOP, proc(at: ^At, bc: f64) -> f64 {return cur(on(at, bc).ib, at.y)}))
	}
	// the base-emitter's voltage, the base-collector's making VCE
	on :: proc(at: ^At, be: f64) -> Bjt_Op {
		at.v = be
		return op_at(
			at.m, at.a, be,
			rising_root(
				at, -at.y - V_TOP, V_TOP,
				proc(at: ^At, bc: f64) -> f64 {return volt(at.y, op_at(at.m, at.a, at.v, bc).vce)},
			),
		)
	}
	return on(&at, rising_root(&at, 0, V_TOP, proc(at: ^At, be: f64) -> f64 {
		o := on(at, be)
		#partial switch at.set {
		case .Ic_Vce: return cur(o.ic, at.x)
		case .Ib_Vce: return cur(o.ib, at.x)
		}
		return volt(o.vbe, at.x)
	}))
}

// The point where the two quantities of set are x and y: Newton on the two junction voltages,
// the currents compared by their logarithms (their sign kept), the steps held to a few kT/q;
// where it does not end, between brackets.
bjt_op :: proc(m: ^Bjt_Model, a: ^Bjt_At, set: Bjt_Set, x, y: f64) -> Bjt_Op {
	vt := a.f.n * K_OVER_Q * T_SIM
	res :: proc(o: ^Bjt_Op, set: Bjt_Set, x, y, vt: f64) -> [2]f64 {
		switch set {
		case .Ic_Vce: return {cur(o.ic, x), (o.vce - y) / vt}
		case .Ic_Ib: return {cur(o.ic, x), cur(o.ib, y)}
		case .Ib_Vce: return {cur(o.ib, x), (o.vce - y) / vt}
		case .Vbe_Vce: return {(o.vbe - x) / vt, (o.vce - y) / vt}
		}
		return {}
	}
	// the start: an ideal transistor's
	v: [2]f64
	on :: proc(a: ^Bjt_At, vt, i: f64) -> f64 {return vt * math.ln(max(i, 0) / a.f.is + 1)}
	switch set {
	case .Ic_Vce: v[0] = on(a, vt, x)
	case .Ic_Ib:
		// (in saturation the rest of the base current is IR's)
		v = {on(a, vt, x + y), on(a, vt, max(y - x * a.ibf, 1e-3 * y) / max(a.ibr, 0.1 * a.ibf + 1e-6))}
		v[1] = min(v[1], v[0] - 0.5 * vt)
	case .Ib_Vce: v[0] = on(a, vt, x / max(a.ibf, 1e-9))
	case .Vbe_Vce: v[0] = min(x, 0.9)
	}
	if set != .Ic_Ib do v[1] = min(v[0] - y, v[0] - 0.5 * vt)
	o := op_at(m, a, v[0], v[1])
	r := res(&o, set, x, y, vt)
	norm :: proc(r: [2]f64) -> f64 {return r[0] * r[0] + r[1] * r[1]}
	for _ in 0 ..< 60 {
		n := norm(r)
		if n < 1e-20 do break
		H :: 1e-7
		oa, ob := op_at(m, a, v[0] + H, v[1]), op_at(m, a, v[0], v[1] + H)
		ra, rb := (res(&oa, set, x, y, vt) - r) / H, (res(&ob, set, x, y, vt) - r) / H
		det := ra[0] * rb[1] - ra[1] * rb[0]
		if det == 0 || math.is_nan(det) do break
		d := [2]f64{-(r[0] * rb[1] - r[1] * rb[0]), -(ra[0] * r[1] - ra[1] * r[0])} / det
		// a junction that conducts by a few kT/q; one that blocks freely
		for &s, k in d do if v[k] + s > 0 do s = clamp(s, -20 * vt - max(-v[k], 0), 4 * vt + max(-v[k], 0))
		moved := false
		for step := 1.0; step > 1e-4; step *= 0.5 {
			w := v + step * d
			p := op_at(m, a, w[0], w[1])
			q := res(&p, set, x, y, vt)
			if nq := norm(q); nq < n && !math.is_nan(nq) {
				v, o, r, moved = w, p, q, true
				break
			}
		}
		if !moved do break
	}
	if norm(r) > 1e-12 {
		p := op_nested(m, a, set, x, y)
		// (else none: more current than flows at 2 V of junction voltage, or through RC)
		if norm(res(&p, set, x, y, vt)) < norm(r) do return p
	}
	return o
}

// The collector-emitter voltage at which the open base's collector current is ic: V(BR)CEO.
bjt_bvceo :: proc(m: ^Bjt_Model, ic, tj: f64) -> f64 {
	a := bjt_at(m, tj)
	if a.bc.bv <= 0 do return nan()
	At :: struct {
		m:        ^Bjt_Model,
		a:        ^Bjt_At,
		ic, vcb:  f64,
	}
	at := At{m, &a, ic, 0}
	vbe :: proc(at: ^At) -> f64 {
		return rising_root(at, 0, 1.5, proc(at: ^At, v: f64) -> f64 {
			i := bjt_i(at.m, at.a, v, -at.vcb)
			return cur(i.ic, at.ic)
		})
	}
	vcb := rising_root(&at, 0, a.bc.bv + 1, proc(at: ^At, v: f64) -> f64 {
		at.vcb = v
		i := bjt_i(at.m, at.a, vbe(at), -v)
		return -i.ib / at.ic
	})
	at.vcb = vcb
	return vcb + vbe(&at) + ic * (a.rc + m.re)
}

// ---------------------------------------------------------------------------
// Its charges

// The charge the base holds at an operating point: both junctions' and the stored one.
@(private = "file")
bjt_charge :: proc(m: ^Bjt_Model, be, bc, i_f, i_r: f64) -> f64 {
	q := m.tf * i_f + m.tr * i_r + junction_q(m.be.cjo, m.be.vj, m.be.m, be) + junction_q(m.bc.cjo, m.bc.vj, m.bc.m, bc)
	if m.itf > 0 do q += m.tf * i_f * i_f / m.itf
	return q
}

// The transition frequency: the collector current's change for the base charge's, the
// collector's voltage held.
bjt_ft :: proc(m: ^Bjt_Model, ic, vce, tj: f64) -> f64 {
	a := bjt_at(m, tj)
	lo, hi := bjt_op(m, &a, .Ic_Vce, ic * 0.999, vce), bjt_op(m, &a, .Ic_Vce, ic * 1.001, vce)
	dq := bjt_charge(m, hi.be, hi.bc, hi.i_f, hi.i_r) - bjt_charge(m, lo.be, lo.bc, lo.i_f, lo.i_r)
	return (hi.ic - lo.ic) / (2 * math.PI * dq)
}

// The storage time: the collector carries ic, the base ib1 until it is at rest, then -ib2; until
// the base-collector junction no longer conducts. The charge over the current that takes it out.
bjt_ts :: proc(m: ^Bjt_Model, ic, ib1, ib2, tj: f64) -> f64 {
	a := bjt_at(m, tj)
	At :: struct {
		m:       ^Bjt_Model,
		a:       ^Bjt_At,
		ic, ib1: f64,
	}
	at := At{m, &a, ic, ib1}
	vt := a.f.n * K_OVER_Q * T_SIM
	// the base-emitter voltage at which the collector carries ic, for the base-collector's
	on :: proc(at: ^At, bc: f64) -> Bjt_Op {
		c := struct {
			at: ^At,
			bc: f64,
		}{at, bc}
		be := rising_root(&c, 0, 2, proc(c: ^struct {
				at: ^At,
				bc: f64,
			}, v: f64) -> f64 {
			return cur(bjt_i(c.at.m, c.at.a, v, c.bc).ic, c.at.ic)
		})
		return {i = bjt_i(at.m, at.a, be, bc), be = be, bc = bc}
	}
	top := rising_root(&at, 0, 2, proc(at: ^At, v: f64) -> f64 {o := on(at, v); return cur(o.ib, at.ib1)})
	if top <= 0 do return 0 // not in saturation
	N :: 48
	t := 0.0
	prev := on(&at, top)
	for k in 1 ..= N {
		// evenly in IR at first, then in the voltage
		i := prev.i_r * 0.8 if k < N else 0
		o := on(&at, vt * math.ln(i / a.f.is + 1))
		dq := bjt_charge(m, prev.be, prev.bc, prev.i_f, prev.i_r) - bjt_charge(m, o.be, o.bc, o.i_f, o.i_r)
		t += dq / (ib2 + 0.5 * (prev.ib + o.ib))
		prev = o
	}
	return t
}

// ---------------------------------------------------------------------------
// The library: the subcircuit <name> (C B E, parameter TJ) and <name>_TH (C B E TJ TC, or TA)

bjt_lib_text :: proc(m: ^Bjt_Model, info: Lib_Info) -> string {
	return device_lib_text(info, tcat("PNP" if m.pnp else "NPN", " transistor"), "C B E", &m.foster, m, proc(
		b: ^strings.Builder, m: ^Bjt_Model, name: string, tj: Tj_From,
	) {
		c := vsense(b, tj, "Vpc", "C", "cp")
		base := vsense(b, tj, "Vpb", "B", "bp")
		write_bjt(b, m, name, c, base, tj)
		if tj == .Node do write_foster(b, &m.foster, "V(C,E)*I(Vpc)+V(B,E)*I(Vpb)")
	})
}

// The name of the transport's source, by which an imported library's transistor is known
// (bjt_type).
BJT_TRANSPORT :: "ct"

// The type of the transistor whose transport a subcircuit's line is, "NPN" or "PNP" ("" for any
// other line).
bjt_type :: proc(l: string) -> string {
	low := lower(l)
	if strings.has_prefix(low, tcat("b", BJT_TRANSPORT, " ci ei ")) do return "NPN"
	if strings.has_prefix(low, tcat("b", BJT_TRANSPORT, " ei ci ")) do return "PNP"
	return ""
}

@(private = "file")
write_bjt :: proc(b: ^strings.Builder, m: ^Bjt_Model, name, c, base: string, tj: Tj_From) {
	w :: put_line
	p := m.pnp
	write_series(b, "rb", base, "bi", m.rb)
	write_series(b, "rc", c, "ci", m.rc, m.rc_tc1, 0, tj)
	write_series(b, "re", "ei", "E", m.re)
	// the junctions' currents: diodes at copies of their voltages (V(jf), V(jr)), sensed
	sensed :: proc(b: ^strings.Builder, p: bool, d: ^Pn_Diode, name, id, of: string, tj: Tj_From, copied: string) {
		if len(copied) > 0 {
			hi, lo := by_polarity(p, "bi", copied)
			put_line(b, "E", of, " ", of, " 0 ", hi, " ", lo, " 1")
		}
		write_pn_diode(b, d, tcat(name, "_", id), of, tcat("s", id), tj, id)
		put_line(b, "Vs", id, " s", id, " 0 0")
	}
	f := m.f
	sensed(b, p, &f, name, "f", "jf", tj, "ei")
	sensed(b, p, &f, name, "r", "jr", tj, "ci")
	le := leak_diode(m)
	if le.is > 0 do sensed(b, p, &le, name, "l", "jf", tj, "")
	T := tcat("(", TJ_K[tj], "/", num(T0_K), ")")
	power :: proc(T: string, x: f64) -> string {return tcat("*pow(", T, ",", num(x), ")") if x != 0 else ""}
	tb := power(T, -m.xtb)
	// 1/qb, from q1 and the injection
	if m.ikf > 0 || m.vaf > 0 {
		q := "1"
		if m.vaf > 0 do q = tcat("max(1-V(jr)/", num(m.vaf), ",", num(BJT_Q1_MIN), ")")
		if m.ikf > 0 {
			later := tcat(
				"*pow((", soft_plus_text(tcat(num(BJT_VKF), "-V(jr)"), num(BJT_VKF_SOFT)), ")/", num(BJT_VKF), ",",
				num(-m.pkf), ")",
			) if m.pkf > 0 else ""
			q = tcat(
				q, "*2/(1+pow(1+max(I(Vsf)+I(Vsr),0)*", num(4 / m.ikf), power(T, -m.tikf), later, ",", num(m.nk), "))",
			)
		}
		w(b, "Bq q 0 V=", q)
	}
	ict := "(I(Vsf)-I(Vsr))"
	if m.ikf > 0 || m.vaf > 0 do ict = tcat(ict, "*V(q)")
	ci, ei := by_polarity(p, "ci", "ei")
	w(b, "B", BJT_TRANSPORT, " ", ci, " ", ei, " I=", ict)
	b1, e1 := by_polarity(p, "bi", "ei")
	ibe := tcat("I(Vsf)*", num(1 / m.bf))
	if le.is > 0 do ibe = tcat("(", ibe, "+I(Vsl))")
	// (less what the diodes of the stored charge carry)
	share :: proc(t: f64, i: string) -> string {return tcat("-", num(CHARGE_SHARE), "*", i) if t > 0 else ""}
	w(b, "Bbe ", b1, " ", e1, " I=", ibe, tb, share(m.tf, "I(Vsf)"))
	b2, c2 := by_polarity(p, "bi", "ci")
	if m.br > 0 || m.tr > 0 {
		ibc := num(1 / m.br) if m.br > 0 else "0"
		w(b, "Bbc ", b2, " ", c2, " I=I(Vsr)*", ibc, tb, share(m.tr, "I(Vsr)"))
	}
	// the collector-base leakage and multiplication
	write_leak(b, &m.leak, "cb", "ci", "bi", tj)
	if m.avn > 0 {
		bv := num(m.bc.bv)
		if m.bc.tbv != 0 do bv = tcat("(", bv, "*(1+", num(m.bc.tbv), "*", TJ_DT[tj], "))")
		x := tcat("pow(min(max(-V(jr),0)/", bv, ",", num(BJT_AV_TOP), "),", num(m.avn), ")")
		w(b, "Bav ", c2, " ", b2, " I=", ict, "*", x, "/(1-", x, ")")
	}
	// the junctions' capacitances and avalanches, the stored charge
	if m.be.cjo > 0 || m.be.bv > 0 do write_pn_diode(b, &m.be, tcat(name, "_be"), b1, e1, tj, "e", BJT_BV_N)
	if m.bc.cjo > 0 || m.bc.bv > 0 do write_pn_diode(b, &m.bc, tcat(name, "_bc"), b2, c2, tj, "c", BJT_BV_N)
	if m.tf > 0 {
		write_junction_charge(b, &m.f, m.tf, tcat(name, "_qf"), b1, e1, tj, "qf")
		K :: 100.0 // a volt at 10 mA
		if m.itf > 0 {
			write_charge(b, p, "qi", "bi", "ei", tcat(num(K), "*I(Vsf)*I(Vsf)*", num(1 / m.itf)), m.tf / K)
		}
	}
	if m.tr > 0 do write_junction_charge(b, &m.f, m.tr, tcat(name, "_qr"), b2, c2, tj, "qr")
}

// ---------------------------------------------------------------------------
// The transistor as a datasheet's device

@(private = "file")
bjt_fields :: proc(m: ^Bjt_Model) -> []Model_Field {
	fs := make([dynamic]Model_Field, context.temp_allocator)
	append(
		&fs,
		..[]Model_Field {
			{"bf", &m.bf}, {"br", &m.br}, {"xtb", &m.xtb}, {"ikf", &m.ikf}, {"nk", &m.nk}, {
				"tikf", &m.tikf,
			}, {"pkf", &m.pkf}, {"vaf", &m.vaf},
			{"rb", &m.rb}, {"re", &m.re}, {"rc", &m.rc}, {"rc-tc1", &m.rc_tc1}, {"avn", &m.avn},
			{"tf", &m.tf}, {"itf", &m.itf}, {"tr", &m.tr}, {"rleak", &m.rleak}, {"eal", &m.eal},
		},
	)
	pn_fields(&m.f, &fs)
	pn_fields(&m.le, &fs, "le-")
	pn_fields(&m.be, &fs, "be-")
	pn_fields(&m.bc, &fs, "bc-")
	return fs[:]
}

bjt_device :: proc() -> Device_Def {
	@(static) values := []Sheet_Value_Kind{
		.Hfe, .Vcesat, .Vbesat, .Vbe, .Bvceo, .Bvcbo, .Bvebo, .Icbo, .Ft, .Cob, .Cib, .Ts, .Rthjc, .Rthja,
	}
	return Device_Def {
		name = "bjt",
		title = "BJT",
		part = "MYBJT",
		polarity = {"NPN", "PNP"},
		values = values,
		curves = BJT_DC_CURVES + {.Cob, .Cib, .Ft_Ic, .Zth},
		model_default = proc(s: ^Datasheet) {s.model = bjt_model_default(); bjt_of(s)},
		model_to_edn = proc(s: ^Datasheet) -> Edn {m := bjt_of(s); return model_to_edn(bjt_fields(m), &m.foster)},
		model_from_edn = proc(s: ^Datasheet, e: Edn) -> bool {
			m := bjt_of(s)
			return model_from_edn(e, bjt_fields(m), &m.foster)
		},
		fit = bjt_fit,
		curve_y = bjt_curve_y,
		curve_x = bjt_curve_x,
		value_y = bjt_value_y,
		lib_text = proc(s: ^Datasheet, info: Lib_Info) -> string {return bjt_lib_text(bjt_of(s), info)},
		check = bjt_check,
	}
}
