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
	has_caps := m.cgs > 0 || m.cox > 0 || m.cjo > 0
	for id in ([]string{"ngspice", "xyce", "vacask"}) {
		sim := simulator_def(id)
		if sim == nil do continue
		dir := path_join(work, id)
		row :: proc(rows: ^[dynamic]Check_Row, sim, what: string, out: Bench_Out, err: f64, unit := "%") -> bool {
			if len(out.err) > 0 {
				append(rows, Check_Row{sim = sim, what = what, fail = out.err})
				return false
			}
			append(rows, Check_Row{sim = sim, what = what, err = err, unit = unit})
			return true
		}
		n := 40
		// transfer at 25 °C and hot
		for tj in ([]f64{T_REF, t_hot}) {
			lines := []string{fmt.tprintf("VD d 0 %s", v(sg * vds_tr)), "VG g 0 0", fmt.tprintf("X1 d g 0 %s TJ=%s", name, v(tj)), fmt.tprintf(".dc VG 0 %s %s", v(sg * vg_max), v(sg * vg_max / f64(n)))}
			out := bench_run(sim, dir, lib, lines, {"I(VD)"})
			if out.tool {
				append(&rows, Check_Row{sim = sim.name, what = "all", fail = "not installed"})
				break
			}
			want := make([]f64, len(out.x), context.temp_allocator)
			got := make([]f64, len(out.x), context.temp_allocator)
			for x, i in out.x {
				want[i] = mos_dc(m, abs(x), vds_tr, tj)
				if len(out.ys) > 0 && i < len(out.ys[0]) do got[i] = -sg * out.ys[0][i]
			}
			row(&rows, sim.name, fmt.tprintf("transfer %s °C", v(tj)), out, max_rel(got, want))
		}
		if len(rows) > 0 && rows[len(rows) - 1].fail == "not installed" do continue
		// output at 25 °C
		{
			lines := []string{"VD d 0 0", fmt.tprintf("VG g 0 %s", v(sg * vgs_out)), fmt.tprintf("X1 d g 0 %s", name), fmt.tprintf(".dc VD 0 %s %s", v(sg * vd_max), v(sg * vd_max / f64(n)))}
			out := bench_run(sim, dir, lib, lines, {"I(VD)"})
			want := make([]f64, len(out.x), context.temp_allocator)
			got := make([]f64, len(out.x), context.temp_allocator)
			for x, i in out.x {
				want[i] = mos_dc(m, vgs_out, abs(x), T_REF)
				if len(out.ys) > 0 && i < len(out.ys[0]) do got[i] = -sg * out.ys[0][i]
			}
			row(&rows, sim.name, "output 25 °C", out, max_rel(got, want))
		}
		// body diode
		if m.is > 0 {
			lines := []string{"VD d 0 0", "VG g 0 0", fmt.tprintf("X1 d g 0 %s", name), fmt.tprintf(".dc VD 0 %s %s", v(-sg * 1.2), v(-sg * 1.2 / f64(n)))}
			out := bench_run(sim, dir, lib, lines, {"I(VD)"})
			want := make([]f64, len(out.x), context.temp_allocator)
			got := make([]f64, len(out.x), context.temp_allocator)
			for x, i in out.x {
				want[i] = mos_diode(m, abs(x), T_REF)
				if len(out.ys) > 0 && i < len(out.ys[0]) do got[i] = sg * out.ys[0][i]
			}
			row(&rows, sim.name, "body diode 25 °C", out, max_rel(got, want, 1e-3))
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
			row(&rows, sim.name, "Ciss Coss Crss", last, worst)
		}
		// gate charge: a constant gate current; the load ID from VDD, clamped there by a diode
		// (its drop taken off VDD); the charge where the gate crosses four voltages
		if gc.n > NA_MIN && m.cgs + m.cox > 0 {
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
			row(&rows, sim.name, fmt.tprintf("gate charge (VDD %s V, ID %s A)", v(gc_vd), v(gc_id)), out, worst)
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
			row(&rows, sim.name, "IDSS", last, worst)
		}
		// self-heating: the junction temperature at a moderate power, the case at 25 °C
		if m.nth > 0 {
			// a rise of about 50 K
			vd := min(5, 0.2 * bv)
			vg := mos_vgs_at(m, vd, 50 / (max(mos_rthjc(m), 1e-3) * vd), T_REF)
			tj, ok := mos_tj_steady(m, vg, vd)
			if !ok do continue
			lines := []string{fmt.tprintf("VD d 0 %s", v(sg * vd)), fmt.tprintf("VG g 0 %s", v(sg * vg)), fmt.tprintf("X1 d g 0 tj tc %s_TH", name), "VTC tc 0 25", ".op"}
			out := bench_run(sim, dir, lib, lines, {"V(tj)"})
			got := 0.0
			if len(out.ys) > 0 && len(out.ys[0]) > 0 do got = out.ys[0][0]
			row(&rows, sim.name, fmt.tprintf("self-heating Tj (%s °C)", v(math.round(tj))), out, abs(got - tj), "°C")
		}
	}
	return rows
}

// The steady junction temperature with the case at 25 °C (false: thermal runaway).
mos_tj_steady :: proc(m: ^Mos_Model, vg, vd: f64) -> (f64, bool) {
	rth := mos_rthjc(m)
	f :: proc(m: ^Mos_Model, vg, vd, rth, t: f64) -> f64 {return T_REF + rth * vd * mos_dc(m, vg, vd, t) - t}
	lo, hi := T_REF, T_REF + 1.0
	for f(m, vg, vd, rth, hi) > 0 {
		hi += 50
		if hi > 1000 do return 0, false
	}
	for _ in 0 ..< 60 {
		mid := 0.5 * (lo + hi)
		if f(m, vg, vd, rth, mid) > 0 do lo = mid
		else do hi = mid
	}
	return 0.5 * (lo + hi), true
}

// The gate charge's points below the plateau (the check needs it past them).
@(private = "file")
NA_MIN :: 16
