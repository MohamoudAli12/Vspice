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

// A MOSFET's made model checked on the simulators (model_bench.odin): the library run on each
// (ngspice, Xyce, VACASK, the ones installed) on the benches of a datasheet – transfer and
// output curves, the body diode, the capacitances at three voltages, the gate charge (a
// transient), IDSS, a hot transfer curve and the self-heating variant's junction
// temperature – each compared with what Vspice computed when fitting.
// They should agree within a fraction of a percent: what differs is a simulator's own.

// Checks the library (made from the sheet's model) on each simulator Vspice knows.
mos_check :: proc(sh: ^Datasheet, lib: string, work: string) -> [dynamic]Check_Row {
	rows := make([dynamic]Check_Row, context.temp_allocator)
	m := mos_of(sh)
	name := sh.name
	sg := -1.0 if sh.p_type else 1.0
	v :: proc(x: f64) -> string {return fmt.tprintf("%.6g", x)}
	// the ranges of the datasheet's curves, else typical ones
	vg_max, vd_max, vds_tr, vgs_out := 10.0, 10.0, 10.0, 10.0
	for &c in sh.curves {
		#partial switch c.kind {
		case .Transfer:
			for p in c.points do vg_max = max(vg_max, abs(p[0]))
			if given(c.cond[.Vds]) do vds_tr = abs(c.cond[.Vds])
		case .Output:
			for p in c.points do vd_max = max(vd_max, abs(p[0]))
			if given(c.cond[.Vgs]) do vgs_out = abs(c.cond[.Vgs])
		}
	}
	vg_max = min(vg_max, 20)
	t_hot := 125.0
	for &c in sh.curves do if c.kind == .Transfer && given(c.cond[.Tj]) && abs(c.cond[.Tj] - T_REF) > 10 do t_hot = c.cond[.Tj]
	bv := m.bv if m.bv > 0 else 100
	cap_v := []f64{1, 0.1 * bv, 0.75 * bv}
	// The benches' test points (they compare Vspice's model with the simulators', not with the
	// datasheet): the datasheet's conditions where it gives them, else the bench's own – the
	// gate charge at half the breakdown voltage (else 10 V) and the current at which the
	// channel's resistance is a tenth of a volt's drop at 10 V of gate (any point does).
	gc_vd, gc_id := 0.5 * bv if m.bv > 0 else 10, 0.1 / max(mos_rdson(m, 10, 1, T_REF), 1e-6)
	for &c in sh.curves do if c.kind == .Gate_Charge && curve_usable(sh, &c) do gc_vd, gc_id = abs(c.cond[.Vdd]), abs(c.cond[.Id])
	for x in sh.values do if x.kind == .Qg && value_usable(x) do gc_vd, gc_id = abs(x.cond[.Vdd]), abs(x.cond[.Id])
	gc := mos_gate_charge(m, gc_vd, gc_id, T_REF, gate_charge_top(10))
	gc_top := gc.vg[gc.n - 1]
	gc_vpl := mos_vgs_at(m, gc_vd, gc_id, T_REF)
	idss_v := 0.8 * bv
	for x in sh.values do if x.kind == .Idss && value_usable(x) do idss_v = abs(x.cond[.Vds])
	has_caps := m.cgs > 0 || m.cgd0 > 0 || m.cox > 0 || m.cjo > 0
	// a sweep's point: the gate or the drain swept (its source or drain-source voltages by magnitude)
	Point :: struct {
		m:          ^Mos_Model,
		vg, vd, tj: f64,
		diode:      bool, // the body diode: from the source to the drain
	}
	transfer :: proc(data: rawptr, x: f64) -> f64 {p := (^Point)(data); return mos_dc(p.m, abs(x), p.vd, p.tj)}
	output :: proc(data: rawptr, x: f64) -> f64 {
		p := (^Point)(data)
		return mos_diode(p.m, abs(x), p.tj) if p.diode else mos_dc(p.m, p.vg, abs(x), p.tj)
	}
	for cs in check_sims(&rows, lib, work) {
		sim, dir := cs.def, cs.dir
		N :: 40
		// transfer at 25 °C and hot
		for tj in ([]f64{T_REF, t_hot}) {
			lines := []string{fmt.tprintf("VD d 0 %s", v(sg * vds_tr)), "VG g 0 0", fmt.tprintf("X1 d g 0 %s TJ=%s", name, v(tj)), fmt.tprintf(".dc VG 0 %s %s", v(sg * vg_max), v(sg * vg_max / N))}
			pt := Point{m = m, vd = vds_tr, tj = tj}
			check_sweep(&rows, sim.name, fmt.tprintf("transfer %s °C", v(tj)), bench_run(sim, dir, lib, lines, {"I(VD)"}), -sg, &pt, transfer)
		}
		// output at 25 °C, the body diode, and both with the self-heating variant's junction held hot
		dc :: proc(rows: ^[dynamic]Check_Row, sim: Check_Sim, lib, what, part: string, pt: Point, vd_max, sg: f64) {
			pt := pt
			top := -sg * vd_max if pt.diode else sg * vd_max
			v :: proc(x: f64) -> string {return fmt.tprintf("%.6g", x)}
			lines := []string{"VD d 0 0", tcat("VG g 0 ", v(sg * pt.vg)), part, tcat("VTJ tj 0 ", v(pt.tj)), "RTJ tj 0 1k", fmt.tprintf(".dc VD 0 %s %s", v(top), v(top / N))}
			check_sweep(rows, sim.def.name, what, bench_run(sim.def, sim.dir, lib, lines, {"I(VD)"}), sg if pt.diode else -sg, &pt, output, 1e-3 if pt.diode else 1e-4)
		}
		x1 := tcat("X1 d g 0 ", name)
		th := tcat("X1 d g 0 tj 0 ", name, "_TH")
		dc(&rows, cs, lib, "output 25 °C", x1, {m = m, vg = vgs_out, tj = T_REF}, vd_max, sg)
		if m.is > 0 do dc(&rows, cs, lib, "body diode 25 °C", x1, {m = m, tj = T_REF, diode = true}, 1.2, sg)
		if m.nth > 0 {
			dc(&rows, cs, lib, fmt.tprintf("self-heating, output %s °C", v(t_hot)), th, {m = m, vg = vgs_out, tj = t_hot}, vd_max, sg)
			if m.is > 0 do dc(&rows, cs, lib, fmt.tprintf("self-heating, diode %s °C", v(t_hot)), th, {m = m, tj = t_hot, diode = true}, 1, sg)
		}
		// capacitances: copy 1 driven at the drain (Coss from its current, Crss from the gate's),
		// copy 2 at the gate (Ciss)
		if has_caps {
			worst := 0.0
			last: Bench_Out
			for vb in cap_v {
				lines := []string {
					fmt.tprintf("VD1 d1 0 DC %s AC 1", v(sg * vb)),
					"VG1 g1 0 0",
					fmt.tprintf("X1 d1 g1 0 %s", name),
					fmt.tprintf("VD2 d2 0 DC %s", v(sg * vb)),
					"VG2 g2 0 DC 0 AC 1",
					fmt.tprintf("X2 d2 g2 0 %s", name),
					".ac lin 1 1e6 1e6",
				}
				last = bench_run(sim, dir, lib, lines, {"I(VD1)", "I(VG1)", "I(VG2)"})
				if len(last.err) > 0 do break
				w := 2 * math.PI * 1e6
				im := proc(o: Bench_Out, k: int) -> f64 {return abs(o.ims[k][0]) if o.ims[k] != nil && len(o.ims[k]) > 0 else 0}
				ci, co, cr := mos_caps(m, vb)
				worst = max(worst, max_rel([]f64{im(last, 0) / w, im(last, 1) / w, im(last, 2) / w}, []f64{co, cr, ci}, 0))
			}
			check_row(&rows, sim.name, "Ciss Coss Crss", last, worst)
		}
		// gate charge: a constant gate current; the load ID from VDD, clamped there by a diode
		// (its drop taken off VDD); the charge where the gate crosses four voltages
		if gc.n > NA_MIN && m.cgs + m.cgd0 + m.cox > 0 {
			qtop := gc.q[gc.n - 1]
			ig := clamp(qtop / 50e-6, 1e-5, 0.1)
			tstop := 1.1 * qtop / ig
			vf := 0.05 * K_OVER_Q * T_SIM * math.ln(gc_id / 1e-14 + 1)
			lines := []string {
				fmt.tprintf("VDD vdd 0 %s", v(sg * (gc_vd - vf))),
				fmt.tprintf("IL vdd d %s", v(sg * gc_id)),
				"DCL d vdd DCLAMP" if sg > 0 else "DCL vdd d DCLAMP",
				".model DCLAMP D(IS=1e-14 N=0.05)",
				fmt.tprintf("IG 0 g PULSE(0 %s 0 1n 1n 1 2)", v(sg * ig)),
				"RGG g 0 1e9",
				fmt.tprintf("X1 d g 0 %s", name),
				fmt.tprintf(".tran %s %s 0 %s", v(tstop / 4000), v(tstop), v(tstop / 4000)),
			}
			out := bench_run(sim, dir, lib, lines, {"V(g)"})
			worst := 0.0
			if len(out.err) == 0 && len(out.ys) > 0 {
				levels := []f64{0.5 * gc_vpl, 0.9 * gc_vpl, gc_vpl + 0.3 * (gc_top - gc_vpl), 0.9 * gc_top}
				for lv in levels {
					want := gate_charge_q(&gc, lv)
					got := -1.0
					ys := out.ys[0]
					for i in 1 ..< min(len(ys), len(out.x)) {
						a, b := sg * ys[i - 1], sg * ys[i]
						if a < lv && b >= lv {
							t := out.x[i - 1] + (lv - a) / (b - a) * (out.x[i] - out.x[i - 1])
							got = ig * t
							break
						}
					}
					worst = max(worst, 100 * abs(got / want - 1) if got >= 0 else 100)
				}
			}
			check_row(&rows, sim.name, fmt.tprintf("gate charge (VDD %s V, ID %s A)", v(gc_vd), v(gc_id)), out, worst)
		}
		// the body diode's recovery, the capacitances left out
		if m.tt > 0 {
			bare := m^
			bare.cgs, bare.cgi, bare.cgd0, bare.cox, bare.cds, bare.cjo, bare.nth = 0, 0, 0, 0, 0, 0, 0
			bare_lib := path_join(work, "recovery.lib")
			write_text(bare_lib, mos_lib_text(&bare, Lib_Info{name = name}))
			for x in sh.values do if (x.kind == .Trr || x.kind == .Qrr) && value_usable(x) {
				check_recovery(&rows, cs, bare_lib, tcat("X1 0 an an ", name), &m.body, recovery_test(x, .Id), sg)
				break
			}
		}
		// IDSS: the gate at 0, the drain at its VDS, at 25 °C and hot
		if m.rleak > 0 {
			worst := 0.0
			last: Bench_Out
			for tj in ([]f64{T_REF, t_hot}) {
				lines := []string{fmt.tprintf("VD d 0 %s", v(sg * idss_v)), "VG g 0 0", fmt.tprintf("X1 d g 0 %s TJ=%s", name, v(tj)), ".op"}
				last = bench_run(sim, dir, lib, lines, {"I(VD)"})
				if len(last.err) > 0 || len(last.ys) == 0 || len(last.ys[0]) == 0 do break
				worst = max(worst, max_rel([]f64{-sg * last.ys[0][0]}, []f64{mos_dc(m, 0, idss_v, tj)}))
			}
			check_row(&rows, sim.name, "IDSS", last, worst)
		}
		// self-heating: the junction temperature at a moderate power, the case at 25 °C
		if m.nth > 0 {
			// a rise of about 50 K; less, at a lower voltage, where the part would run away
			rth := foster_rth(&m.foster)
			vg, vd, tj: f64
			ok := false
			for rise in ([]f64{50, 20, 5}) {
				for x in ([]f64{min(5, 0.2 * bv), 1, 0.2}) {
					vd = x
					vg = mos_vgs_at(m, vd, rise / (max(rth, 1e-3) * vd), T_REF)
					pt := Point{m = m, vg = vg, vd = vd}
					tj, ok = tj_steady(rth, &pt, proc(data: rawptr, tj: f64) -> f64 {
						p := (^Point)(data)
						return p.vd * mos_dc(p.m, p.vg, p.vd, tj)
					})
					// (the gate within what the part is driven at)
					ok = ok && vg <= 20
					if ok do break
				}
				if ok do break
			}
			if !ok {
				append(&rows, Check_Row{sim = sim.name, what = "self-heating Tj", fail = "runs away at every power tried"})
				continue
			}
			lines := []string{fmt.tprintf("VD d 0 %s", v(sg * vd)), fmt.tprintf("VG g 0 %s", v(sg * vg)), fmt.tprintf("X1 d g 0 tj tc %s_TH", name), "VTC tc 0 25", ".op"}
			out := bench_run(sim, dir, lib, lines, {"V(tj)"})
			got := 0.0
			if len(out.ys) > 0 && len(out.ys[0]) > 0 do got = out.ys[0][0]
			check_row(&rows, sim.name, fmt.tprintf("self-heating Tj (%s °C)", v(math.round(tj))), out, abs(got - tj), "°C")
		}
	}
	return rows
}

// The gate charge's points below the plateau (the check needs it past them).
@(private = "file")
NA_MIN :: 16
