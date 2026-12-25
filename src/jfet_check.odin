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

// A JFET's made model checked on the simulators (model_bench.odin): the transfer and output
// curves at 25 °C and hot, IGSS, Ciss and Crss, and the self-heating variant – its junction held
// hot, and its temperature at a drain current – each compared with what Vspice computed when
// fitting.
jfet_check :: proc(sh: ^Datasheet, lib: string, work: string) -> [dynamic]Check_Row {
	rows := make([dynamic]Check_Row, context.temp_allocator)
	m := jfet_of(sh)
	name := sh.name
	sg := -1.0 if sh.p_type else 1.0
	v :: proc(x: f64) -> string {return fmt.tprintf("%.9g", x)}
	// the ranges: the gate to past its cut-off, the drain to the datasheet's voltages
	vp, t_hot := abs(m.vto), check_hot(sh)
	vd_max, vr := 0.0, 0.0
	for &c in sh.curves {
		vd_max = max(vd_max, abs(cond_or(c.cond, .Vds, 0)))
		if c.kind == .Output do for p in c.points do vd_max = max(vd_max, abs(p[0]))
	}
	for x in sh.values {
		if x.kind == .Idss_J || x.kind == .Vgsoff do vd_max = max(vd_max, abs(cond_or(x.cond, .Vds, 0)))
		if x.kind == .Igss do vr = max(vr, abs(cond_or(x.cond, .Vgs, 0)))
	}
	if vd_max == 0 do vd_max = 10
	if vr == 0 do vr = vd_max
	if m.gate.bv > 0 {
		vd_max, vr = min(
			vd_max, 0.9 * m.gate.bv - 1.1 * vp,
		) if 0.9 * m.gate.bv > 1.2 * vp else min(vd_max, 0.5 * m.gate.bv), min(vr, 0.9 * m.gate.bv)
	}
	// a sweep's point: the gate or the drain swept
	Point :: struct {
		m:      ^Jfet_Model,
		vd, tj: f64,
		p:      bool,
	}
	transfer :: proc(data: rawptr, x: f64) -> f64 {
		p := (^Point)(data)
		return jfet_dc(p.m, -x if p.p else x, p.vd, p.tj)
	}
	output :: proc(data: rawptr, x: f64) -> f64 {p := (^Point)(data); return jfet_dc(p.m, 0, abs(x), p.tj)}
	N :: 40
	for sim in check_sims(&rows, lib, work) {
		run :: proc(
			sim: Check_Sim, lib: string, lines: []string, exprs: []string,
		) -> Bench_Out {return bench_run(sim.def, sim.dir, lib, lines, exprs)}
		out_line := fmt.tprintf(".dc VD 0 %s %s", v(sg * vd_max), v(sg * vd_max / N))
		for tj in ([]f64{T_REF, t_hot}) {
			pt := Point{m, vd_max, tj, sh.p_type}
			part := fmt.tprintf("X1 d g 0 %s TJ=%s", name, v(tj))
			out := run(
				sim, lib,
				{
					tcat("VD d 0 ", v(sg * vd_max)), "VG g 0 0", part,
					fmt.tprintf(".dc VG %s 0 %s", v(-1.1 * sg * vp), v(1.1 * sg * vp / N)),
				},
				{"I(VD)"},
			)
			check_sweep(&rows, sim.def.name, fmt.tprintf("transfer, %s °C", v(tj)), out, -sg, &pt, transfer)
			out = run(sim, lib, {"VD d 0 0", "VG g 0 0", part, out_line}, {"I(VD)"})
			check_sweep(&rows, sim.def.name, fmt.tprintf("output, %s °C", v(tj)), out, -sg, &pt, output)
		}
		if m.rleak > 0 {
			worst := 0.0
			last: Bench_Out
			for tj in ([]f64{T_REF, t_hot}) {
				last = run(
					sim, lib,
					{
						tcat("VG g 0 ", v(-sg * vr)), fmt.tprintf("X1 0 g 0 %s TJ=%s", name, v(tj)),
						".options gmin=1e-16", ".op",
					},
					{"I(VG)"},
				)
				if len(last.err) > 0 do break
				worst = max(worst, max_rel({sg * bench_one(last)}, {leak_i(&m.leak, vr, tj)}))
			}
			check_row(&rows, sim.def.name, "IGSS", last, worst)
		}
		if m.gs.cjo > 0 || m.gd.cjo > 0 {
			worst := 0.0
			last: Bench_Out
			// the gate driven, past the cut-off: Ciss in it, Crss in the drain
			for vds in ([]f64{0, 0.5 * vd_max}) {
				vgs := 1.2 * vp
				last = run(
					sim, lib,
					{
						fmt.tprintf("VG g 0 DC %s AC 1", v(-sg * vgs)), tcat("VD d 0 ", v(sg * vds)),
						tcat("X1 d g 0 ", name), ".ac lin 1 1e6 1e6",
					},
					{"I(VG)", "I(VD)"},
				)
				if len(last.err) > 0 || last.ims[0] == nil || last.ims[1] == nil do break
				ciss, crss := jfet_caps(m, vgs, vds)
				w := 2 * math.PI * 1e6
				worst = max(worst, max_rel({abs(last.ims[0][0]) / w, abs(last.ims[1][0]) / w}, {ciss, crss}, 0))
			}
			check_row(&rows, sim.def.name, "Ciss, Crss", last, worst)
		}
		if m.nth > 0 {
			pt := Point{m, vd_max, t_hot, sh.p_type}
			out := run(
				sim, lib,
				{"VD d 0 0", "VG g 0 0", tcat("X1 d g 0 tj 0 ", name, "_TH"), tcat("VTJ tj 0 ", v(t_hot)), out_line},
				{"I(VD)"},
			)
			check_sweep(
				&rows, sim.def.name, fmt.tprintf("self-heating, held at %s °C", v(t_hot)), out, -sg, &pt, output,
			)
			check_fet_tj(
				&rows, sim, lib, name, &m.fet, foster_rth(&m.foster), vd_max, 0, sg, m,
				proc(m: rawptr, vg, vd, tj: f64) -> f64 {return jfet_dc((^Jfet_Model)(m), vg, vd, tj)},
			)
		}
	}
	return rows
}
