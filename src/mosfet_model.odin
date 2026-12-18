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
import "core:strings"
import "core:time"

// A power MOSFET model made from its datasheet (see datasheet_model.odin, mosfet_fit.odin): a
// subcircuit of elements ngspice, Xyce and VACASK all have, so one model runs on each alike:
//
//   G ─ Rg ─ g1 ──┬── Cgs ── s1 ── Rs ── S         the channel: a level-3 MOSFET (VTO, KP, THETA
//                 ├── Cox ─ x ─|<─ d1 ── Rd ── D    mobility reduction, ETA drain-induced
//                 │  (Rx 100M) Dgd                  barrier lowering, VMAX velocity saturation,
//                 └─ M1 (d1 g1 s1) ─┘               NFS subthreshold) between d1 and s1
//   S ─|>─ D  body diode Db (IS N RS, CJO VJ M: Cds), its avalanche Dbv beside it (BV IBV), and
//              its reverse recovery: TT, or with TM a soft one (see mos_recovery)
//   D ─ Rleak ─ S  drain leakage (IDSS), when the datasheet gives it
//
// Cgd is the oxide capacitance Cox in series with the depletion capacitance of Dgd: large
// while the gate is above the drain, falling as the drain rises above it (Crss).
// Temperature: the subcircuit parameter TJ (°C). The netlist computes each value at TJ, the
// simulator's own temperature left at its 27 °C (= TNOM: it changes nothing itself).
// The self-heating variant <name>_TH has two more pins: TJ, whose voltage is the junction
// temperature in °C, and TC, the case, through the Foster network of Zth(j-c). There the
// values that follow the temperature are behavioural sources of V(TJ); the body diode follows
// it by a voltage in series (its forward voltage's temperature coefficient).
//
// Vspice evaluates the same equations here (mos_dc, mos_caps, diode_*) to fit the datasheet:
// the level-3 channel's are ngspice's MOS3 (src/spicelib/devices/mos3/mos3load.c) with
// GAMMA=0, no NSUB (no channel-length modulation but ETA), as are the diode's.

MOS_L :: 1e-6 // channel length and width of the core: KP is its Beta
BV_IS :: 1e-30 // the avalanche diode's IS: it carries nothing forward
MOS_TOX :: 1e-7
MOS_U0 :: 600.0
K_OVER_Q :: 1.38064852e-23 / 1.6021766208e-19
Q_E :: 1.6021766208e-19
T_SIM :: 300.15 // the simulators' default temperature (27 °C), = TNOM
T_REF :: 25.0 // datasheet values are at 25 °C
FOSTER_MAX :: 4

Mos_Model :: struct {
	pchan:                          bool,
	// channel
	vto, kp, theta, dibl, vmax, xn: f64, // dibl: V/V of Vds; xn: subthreshold slope factor (≥ 1, 1 = none)
	rg, rd, rs:                     f64,
	// temperature: Vth falls tcv V/K, KP ∝ (T/298.15)^-bex, Rd and Rs rise
	tcv, bex, rd_tc1, rd_tc2, rs_tc1: f64,
	// capacitances
	cgs, cox, cjgd, vjgd, mgd, cds: f64,
	// body diode
	is, n, rsd, cjo, vj, m, tt, bv, ibv, tbv, xti, eg: f64,
	tm:                             f64, // the recovery's transit time (0: SPICE's abrupt TT)
	// drain leakage (IDSS beyond the channel's and the diode's): a resistance D–S, 0 none, its
	// current rising e-fold every 1/tleak K
	rleak, tleak:                   f64,
	// thermal (Foster, junction to case)
	nth:                            int,
	rth, tau:                       [FOSTER_MAX]f64,
}

// The empty model: nothing in it until the datasheet gives it (mos_fit). A part left at its
// zero is not in the model: no RG, RD, RS, capacitance, body diode (IS 0), avalanche (BV 0),
// recovery (TT 0), leakage, temperature dependence or thermal network (nth 0); XN 1 is no
// subthreshold conduction, VMAX 0 no velocity saturation, CJGD 0 a constant Cgd (= COX).
mos_model_default :: proc() -> Mos_Model {
	return Mos_Model{xn = 1}
}

// ---------------------------------------------------------------------------
// The channel: ngspice MOS3 (GAMMA=0, no NSUB), L = W = MOS_L, at the simulator's 27 °C.

@(private = "file")
cox_area :: proc() -> f64 {return 3.9 * 8.854214871e-12 / MOS_TOX}

// ETA of the .model card for a DIBL of dibl V/V (MOS3 scales it by 8.15e-22/(Cox·L³)).
mos_eta :: proc(dibl: f64) -> f64 {return dibl * cox_area() * MOS_L * MOS_L * MOS_L / 8.15e-22}
// NFS for a subthreshold slope factor xn (xn = 1 + q·NFS·1e4/Cox).
mos_nfs :: proc(xn: f64) -> f64 {return max(0, xn - 1) * cox_area() / (Q_E * 1e4)}

// The level-3 core's operating point for vgs, vds ≥ 0 (N-channel): its threshold, the gate
// drive it uses, mobility factor and saturation voltage.
@(private = "file")
Mos3_Op :: struct {
	vth, von, xn, vgsx, fgate, vdsat, vdsc: f64,
	nfs:                                    bool, // subthreshold conduction (else off below von)
}

@(private = "file")
mos3_op :: proc(m: ^Mos_Model, vto, vgs, vds: f64) -> Mos3_Op {
	o: Mos3_Op
	vt := K_OVER_Q * T_SIM
	o.vth = vto - m.dibl * vds
	o.von = o.vth
	o.xn = 1
	o.nfs = mos_nfs(m.xn) != 0
	if o.nfs {
		o.xn = 1 + Q_E * mos_nfs(m.xn) * 1e4 / cox_area()
		o.von = o.vth + vt * o.xn
	}
	o.vgsx = max(vgs, o.von)
	o.fgate = 1 / (1 + m.theta * (o.vgsx - o.vth))
	o.vdsat = o.vgsx - o.vth
	if m.vmax > 0 {
		us := MOS_U0 * 1e-4 * o.fgate
		o.vdsc = MOS_L * m.vmax / us
		arga := o.vgsx - o.vth
		argb := math.sqrt(arga * arga + o.vdsc * o.vdsc)
		o.vdsat = arga + o.vdsc - argb
	}
	return o
}

// The core's saturation voltage at vgs, vds (it is saturated while vds is above it).
mos3_vdsat :: proc(m: ^Mos_Model, vto, vgs, vds: f64) -> f64 {return mos3_op(m, vto, vgs, vds).vdsat}

// Drain current of the level-3 core (N-channel), kp its Beta, vto its threshold.
mos3_id :: proc(m: ^Mos_Model, vto, kp, vgs_in, vds_in: f64) -> f64 {
	vgs, vds := vgs_in, vds_in
	mode := 1.0
	if vds < 0 {
		mode = -1
		vgs = vgs - vds // vgd
		vds = -vds
	}
	o := mos3_op(m, vto, vgs, vds)
	if !o.nfs && vgs <= o.von do return 0
	vdsx := min(vds, o.vdsat)
	if vdsx == 0 do return 0
	cd := kp * o.fgate * (o.vgsx - o.vth - 0.5 * vdsx) * vdsx
	if m.vmax > 0 do cd /= 1 + vdsx / o.vdsc
	if o.nfs && vgs < o.von do cd *= math.exp((vgs - o.von) / (K_OVER_Q * T_SIM * o.xn))
	return mode * cd
}

// The values at junction temperature tj (°C).
Mos_At :: struct {
	vto, kp, rd, rs:              f64,
	is, n, bv:                    f64, // the body diode's .model values (N for the 27 °C simulator)
}

mos_at :: proc(m: ^Mos_Model, tj: f64) -> Mos_At {
	dt := tj - T_REF
	T := tj + 273.15
	T0 := T_REF + 273.15
	a: Mos_At
	a.vto = m.vto - m.tcv * dt
	a.kp = m.kp * math.pow(T / T0, -m.bex)
	a.rd = m.rd * (1 + m.rd_tc1 * dt + m.rd_tc2 * dt * dt)
	a.rs = m.rs * (1 + m.rs_tc1 * dt)
	// SPICE's IS(T) with N·vt(T), written for a simulator at 27 °C: N scaled by T/300.15
	if m.is > 0 && m.n > 0 {
		a.is = m.is * math.exp((T / T0 - 1) * m.eg / (m.n * K_OVER_Q * T)) * math.pow(T / T0, m.xti / m.n)
		a.n = m.n * T / T_SIM
	} else do a.n = 1 // no body diode

	a.bv = m.bv * (1 + m.tbv * dt)
	return a
}

// The channel branch's current (Rd, core, Rs in series) for drain vd and gate vg (source 0).
@(private = "file")
channel_current :: proc(m: ^Mos_Model, a: ^Mos_At, vg, vd: f64) -> f64 {
	r := a.rd + a.rs
	if r <= 0 do return mos3_id(m, a.vto, a.kp, vg, vd)
	g :: proc(m: ^Mos_Model, a: ^Mos_At, vg, vd, i: f64) -> f64 {
		return i - mos3_id(m, a.vto, a.kp, vg - i * a.rs, vd - i * (a.rd + a.rs))
	}
	lo, hi := 0.0, vd / r
	if vd < 0 do lo, hi = vd / r, 0
	flo, fhi := g(m, a, vg, vd, lo), g(m, a, vg, vd, hi)
	if flo >= 0 do return lo
	if fhi <= 0 do return hi
	// Illinois (regula falsi that keeps both ends moving)
	side := 0
	x := lo
	for _ in 0 ..< 100 {
		x = (lo * fhi - hi * flo) / (fhi - flo)
		fx := g(m, a, vg, vd, x)
		if abs(fx) <= 1e-12 * max(abs(x), 1e-9) || hi - lo <= 1e-15 * max(abs(hi), 1e-9) do break
		if fx > 0 {
			hi, fhi = x, fx
			if side == 1 do flo *= 0.5
			side = 1
		} else {
			lo, flo = x, fx
			if side == -1 do fhi *= 0.5
			side = -1
		}
	}
	return x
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
diode_i :: proc(is, n, rs, bv, ibv, v: f64) -> f64 {
	if rs <= 0 do return diode_ij(is, n, bv, ibv, v)
	// vj + rs·i(vj) = v, increasing in vj
	lo := min(v, -abs(bv) - 50) if bv > 0 else min(v, -50)
	hi := max(v, 0)
	vj := min(v, n * K_OVER_Q * T_SIM * math.ln(max(v, 0) / (rs * is) + 1)) // forward: most of v on rs when large
	for _ in 0 ..< 100 {
		i := diode_ij(is, n, bv, ibv, vj)
		f := vj + rs * i - v
		if f > 0 do hi = vj
		else do lo = vj
		if abs(f) < 1e-12 * max(abs(v), 1) do break
		h := 1e-6
		g := 1 + rs * (diode_ij(is, n, bv, ibv, vj + h) - i) / h
		nx := vj - f / g
		if nx <= lo || nx >= hi || g <= 0 do nx = 0.5 * (lo + hi)
		if hi - lo < 1e-14 do break
		vj = nx
	}
	return diode_ij(is, n, bv, ibv, vj)
}

// Drain current into D (N-channel sense; a P-channel part by magnitudes) for gate vg and drain
// vd, source 0, at junction temperature tj: the channel and the body diode.
mos_dc :: proc(m: ^Mos_Model, vg, vd, tj: f64) -> f64 {
	a := mos_at(m, tj)
	ich := channel_current(m, &a, vg, vd)
	idb := diode_i(a.is, a.n, m.rsd, 0, 0, -vd) // the body diode, S to D
	if a.bv > 0 do idb += diode_i(BV_IS, 1, m.rsd, a.bv, m.ibv, -vd) // its avalanche
	return ich - idb + mos_leak(m, vd, tj)
}

// The leakage element's current at vd (rleak, tleak).
mos_leak :: proc(m: ^Mos_Model, vd, tj: f64) -> f64 {
	if m.rleak <= 0 do return 0
	return vd / m.rleak * math.exp(m.tleak * (tj - T_REF))
}

// Body diode current (source to drain) for vsd, gate off.
mos_diode :: proc(m: ^Mos_Model, vsd, tj: f64) -> f64 {return -mos_dc(m, 0, -vsd, tj)}

// Depletion capacitance of a junction reverse-biased by vr (SPICE, FC 0.5).
junction_c :: proc(cj, vj, mj, vr: f64) -> f64 {
	if cj <= 0 do return 0
	vd := -vr
	FC :: 0.5
	if vd < FC * vj do return cj * math.pow(1 - vd / vj, -mj)
	return cj / math.pow(1 - FC, 1 + mj) * (1 - FC * (1 + mj) + mj * vd / vj)
}

// Small-signal capacitances at vds, gate at the source (as datasheets measure them).
mos_caps :: proc(m: ^Mos_Model, vds: f64) -> (ciss, coss, crss: f64) {
	cgd := m.cox // no junction: constant
	if m.cox > 0 && m.cjgd > 0 {
		cdep := junction_c(m.cjgd, m.vjgd, m.mgd, vds)
		cgd = 1 / (1 / m.cox + 1 / cdep) if cdep > 0 else 0
	}
	cds := junction_c(m.cjo, m.vj, m.m, vds) + m.cds
	return m.cgs + cgd, cds + cgd, cgd
}

// Zth(j-c) of the Foster network after a power step of duration t.
mos_zth :: proc(m: ^Mos_Model, t: f64, duty := 0.0) -> f64 {return foster_zth(m.rth[:m.nth], m.tau[:m.nth], t, duty)}

mos_rthjc :: proc(m: ^Mos_Model) -> f64 {
	r := 0.0
	for i in 0 ..< m.nth do r += m.rth[i]
	return r
}

// The core's gate voltage for drain current id with the core's drain at vgs + dv (bisection;
// the channel's current rises with it).
@(private = "file")
core_vgs :: proc(m: ^Mos_Model, a: ^Mos_At, id, dv: f64, fixed_vds := false, vds := 0.0) -> f64 {
	lo, hi := a.vto - 10, a.vto + 60
	for _ in 0 ..< 64 {
		mid := 0.5 * (lo + hi)
		d := vds if fixed_vds else mid + dv
		if mos3_id(m, a.vto, a.kp, mid, max(d, 0)) > id do hi = mid
		else do lo = mid
	}
	return 0.5 * (lo + hi)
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
	vg := vgs - id * a.rs
	// the core's drain voltage for id
	lo, hi := 0.0, 1.0
	for mos3_id(m, a.vto, a.kp, vg, hi) < id && hi < 1e4 do hi *= 4
	for _ in 0 ..< 64 {
		mid := 0.5 * (lo + hi)
		if mos3_id(m, a.vto, a.kp, vg, mid) > id do hi = mid
		else do lo = mid
	}
	return (0.5 * (lo + hi) + id * (a.rd + a.rs)) / id
}

// Forward voltage of the body diode at current i (the channel off).
mos_vsd :: proc(m: ^Mos_Model, i, tj: f64) -> f64 {
	a := mos_at(m, tj)
	if a.is <= 0 do return nan() // no body diode
	return a.n * K_OVER_Q * T_SIM * math.ln(i / a.is + 1) + i * m.rsd
}

// ---------------------------------------------------------------------------
// Gate charge

// Depletion charge of a junction reverse-biased by vr, 0 at 0 V: the integral of junction_c.
junction_q :: proc(cj, vj, mj, vr: f64) -> f64 {
	if cj <= 0 do return 0
	FC :: 0.5
	q_rev :: proc(cj, vj, mj, vr: f64) -> f64 {
		x := 1 + vr / vj
		if abs(1 - mj) < 1e-6 do return cj * vj * math.ln(x)
		return cj * vj / (1 - mj) * (math.pow(x, 1 - mj) - 1)
	}
	if vr >= -FC * vj do return q_rev(cj, vj, mj, vr)
	// forward past FC·VJ: SPICE's linear capacitance
	k := cj / math.pow(1 - FC, 1 + mj)
	v0, vd := FC * vj, -vr
	return q_rev(cj, vj, mj, -v0) - k * ((1 - FC * (1 + mj)) * (vd - v0) + mj / (2 * vj) * (vd * vd - v0 * v0))
}

// The charge into the gate through the Cgd branch – Cox in series with the depletion of Dgd –
// as its drain–gate voltage goes from u0 to u (falling, as in a switching on). The node
// between them floats (Rx, 100 MΩ, is slow against a switching): Cox's charge is the
// junction's change, until Dgd conducts.
cgd_charge :: proc(m: ^Mos_Model, u0, u: f64) -> f64 {
	if m.cox <= 0 do return 0
	if m.cjgd <= 0 do return m.cox * (u0 - u) // a constant Cgd
	q0 := junction_q(m.cjgd, m.vjgd, m.mgd, u0)
	// y = V(x) - V(gate): cox·y - q(u - y) + q(u0) = 0, rising in y
	h :: proc(m: ^Mos_Model, q0, u, y: f64) -> f64 {return m.cox * y - junction_q(m.cjgd, m.vjgd, m.mgd, u - y) + q0}
	lo, hi := -1.0, 1.0
	for h(m, q0, u, lo) > 0 && lo > -1e7 do lo *= 4
	for h(m, q0, u, hi) < 0 && hi < 1e7 do hi *= 4
	for _ in 0 ..< 80 {
		mid := 0.5 * (lo + hi)
		if h(m, q0, u, mid) > 0 do hi = mid
		else do lo = mid
	}
	y := 0.5 * (lo + hi)
	// the gate well above the drain: Dgd conducts (IS 1e-20, at a gate current of some mA),
	// holding the node a diode drop above the drain; the rest goes into Cox alone
	DGD_ON :: 1.0 // V: K/q·300 K·ln(1 mA / 1e-20 A)
	if u - y < -DGD_ON do y = u + DGD_ON
	return -m.cox * y
}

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
	charge :: proc(m: ^Mos_Model, a: ^Mos_At, vdd, vg, vd, i: f64) -> f64 {
		vs1, vd1 := i * a.rs, vd - i * a.rd
		return m.cgs * (vg - vs1) + cgd_charge(m, vdd, vd1 - vg)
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
		add(&g, charge(m, &a, vdd, vg, vdd, i), vg)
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
		q := charge(m, &a, vdd, vg, vd, id)
		add(&g, q, vg)
		// the plateau's end: the core's drain at its saturation voltage
		if g.qgd == 0 {
			vgc, vdc := vg - id * a.rs, vd - id * (a.rd + a.rs)
			d := vdc - mos3_vdsat(m, a.vto, vgc, vdc) // < 0 once out of saturation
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
// Reverse recovery of the body diode

// The datasheet's test: the diode carries if_, then its current is ramped down at didt
// (a clamped inductive load). Lauritzen's charge control, as write_body_diode puts it: with
// r = TT/TM, the diode's own current is i = (i_ext + r·p)/(1 + r), p following i_ext with the
// time constant TT: p = IF - a·t + a·TT·(1 - exp(-t/TT)). The junction recovers at t0, when
// i reaches 0 (i_ext = -r·p): the reverse current's peak Irm, ta = t0 - IF/a after the zero
// crossing. Then i stays 0 and the reverse current r·p decays with TT·TM/(TT + TM): the
// soft tail. trr ends where the line through its 90 % and 25 % points reaches 0 (JEDEC);
// Qrr is all the reverse charge. TM 0: SPICE's abrupt TT (no tail).
mos_recovery :: proc(tt, tm, if_, didt: f64) -> (qrr, trr, irm: f64) {
	if tt <= 0 || if_ <= 0 || didt <= 0 do return 0, 0, 0
	a := didt
	tz := if_ / a
	r := tt / tm if tm > 0 else 1e12
	p :: proc(if_, a, tt, t: f64) -> f64 {return if_ - a * t + a * tt * (1 - math.exp(-t / tt))}
	f :: proc(if_, a, tt, r, t: f64) -> f64 {return (if_ - a * t) + r * p(if_, a, tt, t)}
	// f falls through 0 after tz (p > 0 there, < 0 by tz + TT)
	lo, hi := tz, tz + tt
	for f(if_, a, tt, r, hi) > 0 do hi += tt
	for _ in 0 ..< 100 {
		mid := 0.5 * (lo + hi)
		if f(if_, a, tt, r, mid) > 0 do lo = mid
		else do hi = mid
	}
	ta := 0.5 * (lo + hi) - tz
	irm = a * ta
	tau := tt * tm / (tt + tm) if tm > 0 else 0
	// the tail Irm·exp(-t/tau): its 90 % at tau·ln(1/0.9), 25 % at tau·ln 4
	t90, t25 := tau * math.ln(1 / 0.9), tau * math.ln(f64(4))
	tb := t25 + 0.25 * (t25 - t90) / 0.65
	return 0.5 * irm * ta + irm * tau, ta + tb, irm
}

// TT and TM for the datasheet's Qrr and trr (either may be 0: not given) at if_ and didt.
// Both: a soft recovery (TM from them). One: SPICE's abrupt TT from it (TM 0), as nothing
// gives the softness.
mos_recovery_fit :: proc(qrr, trr, if_, didt: f64) -> (tt, tm: f64) {
	// TT by bisection for one of them; soft: TM = TT (the least-squares start), else TM 0
	one :: proc(want, if_, didt: f64, by_trr: bool, soft := false) -> f64 {
		lo, hi := math.ln(f64(1e-12)), math.ln(f64(1e-3))
		for _ in 0 ..< 80 {
			mid := 0.5 * (lo + hi)
			q, t, _ := mos_recovery(math.exp(mid), math.exp(mid) if soft else 0, if_, didt)
			if (t if by_trr else q) < want do lo = mid
			else do hi = mid
		}
		return math.exp(0.5 * (lo + hi))
	}
	if qrr <= 0 && trr <= 0 do return 0, 0
	if trr <= 0 do return one(qrr, if_, didt, false), 0
	if qrr <= 0 do return one(trr, if_, didt, true), 0
	// both: TT and TM by least squares on their logarithms (TM within TT/100 … 100·TT)
	Ctx :: struct {
		qrr, trr, if_, didt: f64,
		ltt, ltm:            f64,
	}
	c := Ctx{qrr, trr, if_, didt, math.ln(one(qrr, if_, didt, false, true)), 0}
	c.ltm = c.ltt
	res :: proc(data: rawptr, out: ^[dynamic]f64) {
		c := (^Ctx)(data)
		q, t, _ := mos_recovery(math.exp(c.ltt), math.exp(c.ltm), c.if_, c.didt)
		append(out, math.ln(max(q, 1e-30) / c.qrr), math.ln(max(t, 1e-30) / c.trr))
	}
	params := []Fit_Param{{&c.ltt, math.ln(f64(1e-12)), math.ln(f64(1e-3)), false}, {&c.ltm, math.ln(f64(1e-14)), math.ln(f64(1e-1)), false}}
	lsq_fit(params, res, &c)
	tt, tm = math.exp(c.ltt), math.exp(c.ltm)
	return tt, clamp(tm, tt / 100, 100 * tt)
}

// ---------------------------------------------------------------------------
// The SPICE library

// A number as SPICE reads it.
num :: proc(v: f64, digits := 6) -> string {return fmt.tprintf("%.*g", digits, v)}

// "x*(1+a*dt+b*dt*dt)" with dt the subcircuit's
@(private = "file")
poly_t :: proc(x, a, b: f64) -> string {
	s := num(x)
	if a == 0 && b == 0 do return s
	t := tcat("{", s, "*(1")
	if a != 0 do t = tcat(t, "+", num(a), "*(TJ-25)")
	if b != 0 do t = tcat(t, "+", num(b), "*(TJ-25)*(TJ-25)")
	return tcat(t, ")}")
}

Mos_Lib_Info :: struct {
	name, desc, made_from: string,
	fit_report:            []string, // lines of the fit's errors, as comments
}

// The library text: the subcircuit <name> (D G S, parameter TJ) and <name>_TH (D G S TJ TC).
mos_lib_text :: proc(m: ^Mos_Model, info: Mos_Lib_Info) -> string {
	b := strings.builder_make(context.temp_allocator)
	w :: proc(b: ^strings.Builder, parts: ..string) {
		for p in parts do strings.write_string(b, p)
		strings.write_byte(b, '\n')
	}
	name := info.name
	chan := "P" if m.pchan else "N"
	sgn := "-" if m.pchan else ""
	now := time.now()
	y, mo, d := time.date(now)
	w(&b, "* ", name, ": ", chan, "-channel power MOSFET", tcat(" – ", info.desc) if len(info.desc) > 0 else "")
	strings.write_string(&b, generated_line("*"))
	w(&b, "* From its datasheet values (", fmt.tprintf("%04d-%02d-%02d", y, int(mo), d), ")", tcat(", ", info.made_from) if len(info.made_from) > 0 else "", ".")
	w(&b, "* Runs on ngspice, Xyce and VACASK. Pins D G S; TJ = junction temperature in °C")
	w(&b, "* (default 25): X1 d g s ", name, " TJ=100. Leave the simulator's temperature at 27 °C.")
	if m.nth > 0 {
		w(&b, "* ", name, "_TH: self-heating, pins D G S TJ TC: the voltage of TJ is the junction")
		w(&b, "* temperature in °C; connect TC to the case (a source of the case temperature, or a heat")
		w(&b, "* sink's thermal network: 1 V = 1 °C, 1 A = 1 W).")
	}
	if len(info.fit_report) > 0 {
		w(&b, "*")
		for l in info.fit_report do w(&b, "* ", l)
	}
	w(&b, "")
	// --- static: TJ a parameter
	ch, bd := tcat(name, "_ch"), tcat(name, "_bd")
	w(&b, ".subckt ", name, " D G S params: TJ=25")
	write_rg(&b, m)
	write_series(&b, "d", "D", "d1", m.rd, poly_t(m.rd, m.rd_tc1, m.rd_tc2))
	write_series(&b, "s", "s1", "S", m.rs, poly_t(m.rs, m.rs_tc1, 0))
	w(&b, "M1 d1 g1 s1 s1 ", ch, " L=1u W=1u")
	w(&b, mos_core_card(m, ch, true))
	write_caps(&b, m, name)
	if m.rleak > 0 {
		if m.tleak != 0 do w(&b, "Rleak D S {", num(m.rleak), "*exp(", num(-m.tleak), "*(TJ-25))}")
		else do w(&b, "Rleak D S ", num(m.rleak))
	}
	if m.pchan do write_body_diode(&b, m, bd, "D", "S", "D", "S", true)
	else do write_body_diode(&b, m, bd, "S", "D", "S", "D", true)
	w(&b, ".ends ", name)
	// --- self-heating (with the datasheet's RthJC or Zth): TJ a node
	if m.nth == 0 do return strings.to_string(b)
	w(&b, "")
	nm := tcat(name, "_TH")
	ch, bd = tcat(nm, "_ch"), tcat(nm, "_bd")
	w(&b, ".subckt ", nm, " D G S TJ TC")
	w(&b, "Vpw D dp 0")
	write_rg(&b, m)
	w(&b, "Vtref tref 0 25")
	// Vth falls tcv V/K: the gate's drive rises as much
	w(&b, "Et g2 g1 TJ tref ", sgn, num(m.tcv))
	write_series(&b, "rd", "dp", "d1", m.rd, "", tcat("V(dp,d1)/(", num(m.rd), "*(1+", num(m.rd_tc1), "*(V(TJ)-25)+", num(m.rd_tc2), "*(V(TJ)-25)*(V(TJ)-25)))"))
	write_series(&b, "rs", "s1", "S", m.rs, "", tcat("V(s1,S)/(", num(m.rs), "*(1+", num(m.rs_tc1), "*(V(TJ)-25)))"))
	w(&b, "Vsen d1 d2 0")
	w(&b, "M1 d2 g2 s1 s1 ", ch, " L=1u W=1u")
	// KP follows (T/298.15)^-bex: the channel's current scaled
	w(&b, "Bkp d1 s1 I=I(Vsen)*(pow((V(TJ)+273.15)/298.15,", num(-m.bex), ")-1)")
	w(&b, mos_core_card(m, ch, false))
	write_caps(&b, m, nm, "dp")
	if m.rleak > 0 do w(&b, "Bleak dp S I=V(dp,S)/", num(m.rleak), "*exp(", num(m.tleak), "*(V(TJ)-25))")
	// the body diode's forward voltage falls tcvf V/K: a voltage in series
	tcvf := mos_diode_tcv(m)
	if m.pchan {
		w(&b, "Ed db S TJ tref ", num(-tcvf))
		write_body_diode(&b, m, bd, "dp", "db", "dp", "S", false)
	} else {
		w(&b, "Ed db S TJ tref ", num(tcvf))
		write_body_diode(&b, m, bd, "db", "dp", "S", "dp", false)
	}
	// the power into the junction, through Zth to the case
	w(&b, "Bp TC TJ I=V(D,S)*I(Vpw)")
	prev := "TJ"
	for i in 0 ..< m.nth {
		next := "TC" if i == m.nth - 1 else fmt.tprintf("t%d", i + 1)
		w(&b, fmt.tprintf("Rth%d ", i + 1), prev, " ", next, " ", num(m.rth[i]))
		if m.tau[i] > 0 do w(&b, fmt.tprintf("Cth%d ", i + 1), prev, " ", next, " ", num(m.tau[i] / max(m.rth[i], 1e-12)))
		prev = next
	}
	w(&b, ".ends ", nm)
	return strings.to_string(b)
}

// RG, or the gate straight through (the datasheet gives none)
@(private = "file")
// A series resistance between a and k: R<name> with `value`, or B<name> with the current
// b_current (a resistance that follows the node TJ), or a 0-V source V<name> when the
// datasheet gives none (r 0: no made-up 1e-9 Ω).
write_series :: proc(b: ^strings.Builder, name, a, k: string, r: f64, value: string, b_current := "") {
	if r <= 0 do strings.write_string(b, tcat("V", name, " ", a, " ", k, " 0\n"))
	else if len(b_current) > 0 do strings.write_string(b, tcat("B", name, " ", a, " ", k, " I=", b_current, "\n"))
	else do strings.write_string(b, tcat("R", name, " ", a, " ", k, " ", value, "\n"))
}

// The body diode's RS: none when the datasheet gives none.
@(private = "file")
diode_rs :: proc(m: ^Mos_Model) -> string {
	return tcat(" RS=", num(m.rsd)) if m.rsd > 0 else ""
}

write_rg :: proc(b: ^strings.Builder, m: ^Mos_Model) {
	write_series(b, "rg", "G", "g1", m.rg, num(m.rg))
}

@(private = "file")
write_caps :: proc(b: ^strings.Builder, m: ^Mos_Model, name: string, drain := "D") {
	df := tcat(name, "_gd")
	if m.cgs > 0 do strings.write_string(b, tcat("Cgs g1 s1 ", num(m.cgs), "\n"))
	if m.cox > 0 && m.cjgd > 0 {
		strings.write_string(b, tcat("Cox g1 x ", num(m.cox), "\n"))
		strings.write_string(b, "Rx g1 x 1e8\n")
		// OFF: started without bias. From a forward start, ngspice and Xyce settle on a false
		// solution above some 25 V (the diode's node held only by Rx)
		if m.pchan do strings.write_string(b, tcat("Dgd d1 x ", df, " OFF\n"))
		else do strings.write_string(b, tcat("Dgd x d1 ", df, " OFF\n"))
		strings.write_string(b, tcat(".model ", df, " D(IS=1e-20 CJO=", num(m.cjgd), " VJ=", num(m.vjgd), " M=", num(m.mgd), ")\n"))
	} else if m.cox > 0 do strings.write_string(b, tcat("Cgd g1 d1 ", num(m.cox), "\n"))
	if m.cds > 0 do strings.write_string(b, tcat("Cds ", drain, " S ", num(m.cds), "\n"))
}

// The body diode from anode a to cathode k, its avalanche from bv_a to bv_k; at_tj: its values
// follow the parameter TJ. With TM the recovery is soft (Lauritzen's charge control): the
// diode's current i is sensed (Vbs), lagged by TM·TT/(TM+TT) (Rq, Cq: V(qm) = its lagged
// copy p), and TT/TM·(i - p) more flows – i - p being Cq's current, at DC nothing more.
@(private = "file")
write_body_diode :: proc(b: ^strings.Builder, m: ^Mos_Model, name, a, k, bv_a, bv_k: string, at_tj: bool) {
	w :: proc(b: ^strings.Builder, parts: ..string) {
		for p in parts do strings.write_string(b, p)
		strings.write_byte(b, '\n')
	}
	if m.is <= 0 && m.cjo <= 0 {
		// no body diode (the datasheet gives none); its avalanche alone
	} else if m.tm > 0 && m.tt > 0 && m.is > 0 {
		w(b, "Db ", a, " dbs ", name)
		w(b, "Vbs dbs ", k, " 0")
		w(b, "Bpq 0 qm I=I(Vbs)")
		w(b, "Rq qm 0 1")
		// i - p is Cq's current (Vcq): exactly 0 at DC, not a difference of two currents
		w(b, "Cq qm qc ", num(m.tt * m.tm / (m.tt + m.tm)))
		w(b, "Vcq qc 0 0")
		w(b, "Brr ", a, " ", k, " I=", num(m.tt / m.tm), "*I(Vcq)")
	} else do w(b, "Db ", a, " ", k, " ", name)
	if m.is > 0 || m.cjo > 0 do w(b, mos_diode_card(m, name, at_tj))
	if m.bv > 0 {
		w(b, "Dbv ", bv_a, " ", bv_k, " ", name, "v")
		bv := tcat("{", num(m.bv), "*(1+", num(m.tbv), "*(TJ-25))}") if at_tj else num(m.bv)
		w(b, ".model ", name, "v D(IS=", num(BV_IS), diode_rs(m), " BV=", bv, " IBV=", num(m.ibv), " NBV=1)")
	}
}

// The core's .model card; at_tj: VTO and KP follow the parameter TJ.
mos_core_card :: proc(m: ^Mos_Model, name: string, at_tj: bool) -> string {
	typ := "PMOS" if m.pchan else "NMOS"
	vto, kp: string
	sgn := "-" if m.pchan else ""
	if at_tj {
		vto = tcat("{", sgn, "(", num(m.vto), "-", num(m.tcv), "*(TJ-25))}")
		kp = tcat("{", num(m.kp), "*pow((TJ+273.15)/298.15,", num(-m.bex), ")}")
	} else {
		vto = tcat(sgn, num(m.vto))
		kp = num(m.kp)
	}
	s := tcat(".model ", name, " ", typ, "(LEVEL=3 VTO=", vto, " KP=", kp, " THETA=", num(m.theta), " ETA=", num(mos_eta(m.dibl)))
	if m.vmax > 0 do s = tcat(s, " VMAX=", num(m.vmax))
	if m.xn > 1 do s = tcat(s, " NFS=", num(mos_nfs(m.xn)))
	return tcat(s, " U0=600 TOX=1e-7 IS=0)") // the core's own junctions: none (the body diode is Db)
}

// The body diode's .model card (its avalanche apart); at_tj: IS and N follow the parameter TJ.
mos_diode_card :: proc(m: ^Mos_Model, name: string, at_tj: bool) -> string {
	if m.is <= 0 {
		// its capacitance only (Coss given, no forward data): a junction that conducts nothing
		return tcat(".model ", name, " D(IS=", num(BV_IS), " CJO=", num(m.cjo), " VJ=", num(m.vj), " M=", num(m.m), ")")
	}
	is, n: string
	if at_tj {
		// mos_at's formulas, dt = TJ-25
		T := "(TJ+273.15)"
		is = tcat("{", num(m.is), "*exp((", T, "/298.15-1)*", num(m.eg), "/(", num(m.n), "*", num(K_OVER_Q), "*", T, "))*pow(", T, "/298.15,", num(m.xti / m.n), ")}")
		n = tcat("{", num(m.n), "*", T, "/", num(T_SIM), "}")
	} else {
		is = num(m.is)
		n = num(m.n * (T_REF + 273.15) / T_SIM)
	}
	tt := 0.0 if m.tm > 0 else m.tt // a soft recovery: the subcircuit's (write_body_diode)
	cj := tcat(" CJO=", num(m.cjo), " VJ=", num(m.vj), " M=", num(m.m)) if m.cjo > 0 else ""
	return tcat(".model ", name, " D(IS=", is, " N=", n, diode_rs(m), cj, " TT=", num(tt), ")")
}

// The body diode's forward voltage temperature coefficient (V/K, > 0 when it falls), at a
// tenth of an ampere per mΩ of its resistance … at a current where it conducts well.
mos_diode_tcv :: proc(m: ^Mos_Model) -> f64 {
	if m.is <= 0 do return 0
	i := clamp(0.05 / max(m.rsd, 1e-4), 0.1, 50)
	return (mos_vsd(m, i, T_REF) - mos_vsd(m, i, 125)) / 100
}

// The symbol of a self-heating MOSFET subcircuit (pins D G S TJ TC, as <name>_TH): the MOSFET's
// with the two thermal pins on a block at its right.
mos_th_symbol :: proc(name, file: string, pchan: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " {:name ")
	edn_quote(&b, name)
	strings.write_string(&b, " :desc ")
	edn_quote(&b, fmt.tprintf("%s – %s-channel MOSFET, self-heating (%s)", name, "P" if pchan else "N", file))
	strings.write_string(&b, " :category \"Imported\" :prefix \"M\" :editor :text :value ")
	edn_quote(&b, name)
	if pchan {
		strings.write_string(&b, "\n  :pins [{:name \"D\" :at [48 96]} {:name \"G\" :at [0 16]} {:name \"S\" :at [48 0]} {:name \"TJ\" :at [112 32]} {:name \"TC\" :at [112 64]}]")
	} else {
		strings.write_string(&b, "\n  :pins [{:name \"D\" :at [48 0]} {:name \"G\" :at [0 80]} {:name \"S\" :at [48 96]} {:name \"TJ\" :at [112 32]} {:name \"TC\" :at [112 64]}]")
	}
	strings.write_string(&b, "\n  :spice \"X{ref} {D} {G} {S} {TJ} {TC} {value}\" :vacask {:line \"{ref} ({D} {G} {S} {TJ} {TC}) {value}\"}")
	strings.write_string(&b, "\n  :ref-at [120 8] :value-at [120 96]")
	if pchan {
		strings.write_string(&b, "\n  :graphics [[:line 0 16 16 16] [:line 16 16 16 64] [:line 24 12 24 26] [:line 24 34 24 46] [:line 24 54 24 68] [:line 24 20 48 20 48 0] [:line 24 60 48 60 48 96] [:line 24 40 48 40 48 20] [:poly 37 40 26 35 26 45 :fill]")
	} else {
		strings.write_string(&b, "\n  :graphics [[:line 0 80 16 80] [:line 16 32 16 80] [:line 24 28 24 42] [:line 24 50 24 62] [:line 24 70 24 84] [:line 24 36 48 36 48 0] [:line 24 76 48 76 48 96] [:line 24 56 48 56 48 76] [:poly 25 56 36 51 36 61 :fill]")
	}
	strings.write_string(&b, "\n             [:rect 64 20 92 76 :body] [:line 92 32 112 32] [:line 92 64 112 64] [:text 67 26 \"TJ\" :size 8] [:text 67 58 \"TC\" :size 8]]}")
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// The model in a datasheet file (:model {…})

// The model's numbers by name (MODEL_FIELD_NAMES).
@(private = "file")
fields_of :: proc(m: ^Mos_Model) -> [35]^f64 {
	return [35]^f64{&m.vto, &m.kp, &m.theta, &m.dibl, &m.vmax, &m.xn, &m.rg, &m.rd, &m.rs, &m.tcv, &m.bex, &m.rd_tc1, &m.rd_tc2, &m.rs_tc1, &m.cgs, &m.cox, &m.cjgd, &m.vjgd, &m.mgd, &m.cds, &m.is, &m.n, &m.rsd, &m.cjo, &m.vj, &m.m, &m.tt, &m.bv, &m.ibv, &m.tbv, &m.xti, &m.eg, &m.rleak, &m.tleak, &m.tm}
}

MODEL_FIELD_NAMES := []string{"vto", "kp", "theta", "dibl", "vmax", "xn", "rg", "rd", "rs", "tcv", "bex", "rd-tc1", "rd-tc2", "rs-tc1", "cgs", "cox", "cjgd", "vjgd", "mgd", "cds", "is", "n", "rsd", "cjo", "vj", "m", "tt", "bv", "ibv", "tbv", "xti", "eg", "rleak", "tleak", "tm"}

mos_model_to_edn :: proc(m: ^Mos_Model) -> Edn {
	x := emap()
	fs := fields_of(m)
	for p, i in fs do emap_put(&x, MODEL_FIELD_NAMES[i], ef(p^))
	th := evec()
	for i in 0 ..< m.nth do append(&th.items, evec(ef(m.rth[i]), ef(m.tau[i])))
	emap_put(&x, "foster", th)
	return x
}

mos_model_from_edn :: proc(e: Edn) -> Mos_Model {
	m := mos_model_default()
	fs := fields_of(&m)
	for p, i in fs {
		if v, ok := edn_get(e, MODEL_FIELD_NAMES[i]); ok && edn_is_num(v) do p^ = edn_num(v)
	}
	if th, ok := edn_get(e, "foster"); ok && edn_is_coll(th) {
		for r in th.items {
			if m.nth >= FOSTER_MAX || !edn_is_coll(r) || len(r.items) < 2 do continue
			m.rth[m.nth], m.tau[m.nth] = edn_num(r.items[0]), edn_num(r.items[1])
			m.nth += 1
		}
	}
	return m
}

mos_model_field :: proc(m: ^Mos_Model, name: string) -> ^f64 {
	fs := fields_of(m)
	for n, i in MODEL_FIELD_NAMES do if n == name do return fs[i]
	return nil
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

mosfet_device :: proc() -> Device_Def {
	@(static) values := []Sheet_Value_Kind{.Vth, .Rdson, .Gfs, .Bvdss, .Idss, .Rg, .Ciss, .Coss, .Crss, .Qg, .Qgs, .Qgd, .Vsd, .Trr, .Qrr, .Rthjc}
	return Device_Def {
		name = "mosfet",
		title = "MOSFET",
		part = "MYFET",
		polarity = {"N-channel", "P-channel"},
		values = values,
		common = ~bit_set[Sheet_Value_Kind]{}, // all: each is modelled
		curves = ~bit_set[Curve_Kind]{},
		model_default = proc(s: ^Datasheet) {s.model = mos_model_default(); mos_of(s)},
		model_to_edn = proc(s: ^Datasheet) -> Edn {return mos_model_to_edn(mos_of(s))},
		model_from_edn = proc(s: ^Datasheet, e: Edn) {s.model = mos_model_from_edn(e); mos_of(s)},
		fit = mos_fit,
		curve_y = proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64 {return curve_model_y(s, mos_of(s), c, x)},
		value_y = proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {return mos_value_model(mos_of(s), v)},
		lib_text = proc(s: ^Datasheet, made_from: string, report: []string) -> string {
			return mos_lib_text(mos_of(s), Mos_Lib_Info{name = s.name, desc = s.desc, made_from = made_from, fit_report = report})
		},
		check = mos_check,
	}
}
