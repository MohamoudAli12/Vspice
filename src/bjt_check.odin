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

// A bipolar transistor's made model checked on the simulators (model_bench.odin): the collector
// current against the base-emitter voltage and the output characteristic at 25 °C and hot, the
// saturation voltages, Cob and Cib, fT, the open base's breakdown, the storage time, and the
// self-heating variant – its junction held hot, and its temperature at a collector current –
// each compared with what Vspice computed when fitting.
bjt_check :: proc(sh: ^Datasheet, lib: string, work: string) -> [dynamic]Check_Row {
	rows := make([dynamic]Check_Row, context.temp_allocator)
	m := bjt_of(sh)
	name := sh.name
	sg := -1.0 if sh.p_type else 1.0
	v :: proc(x: f64) -> string {return fmt.tprintf("%.9g", x)}
	// the ranges of the datasheet's curves and values
	ic_max, vce_max, t_hot := 0.0, 0.0, check_hot(sh)
	for &c in sh.curves {
		#partial switch c.kind {
		case .Hfe_Ic, .Vcesat_Ic, .Vbesat_Ic, .Vbe_Ic: for p in c.points do ic_max = max(ic_max, abs(p[0]))
		case .Output_B: for p in c.points do vce_max, ic_max = max(vce_max, abs(p[0])), max(ic_max, abs(p[1]))
		case .Transfer_B: for p in c.points do ic_max = max(ic_max, abs(p[1]))
		}
	}
	for x in sh.values do if x.kind == .Hfe || x.kind == .Vcesat {
		ic_max, vce_max = max(ic_max, abs(cond_or(x.cond, .Ic, 0))), max(vce_max, abs(cond_or(x.cond, .Vce, 0)))
	}
	if ic_max == 0 do ic_max = 0.01
	vce_max = max(vce_max, 5)
	ceo := bjt_bvceo(m, 1e-3, T_REF) if m.bc.bv > 0 else 2 * vce_max
	vce_max = min(vce_max, 0.5 * ceo)
	// a sweep's point: the base-emitter voltage swept, or the collector-emitter voltage
	Point :: struct {
		m:         ^Bjt_Model,
		a:         Bjt_At,
		vce, ib:   f64,
	}
	transfer :: proc(data: rawptr, x: f64) -> f64 {
		p := (^Point)(data)
		return bjt_op(p.m, &p.a, .Vbe_Vce, abs(x), p.vce).ic
	}
	output :: proc(data: rawptr, x: f64) -> f64 {
		p := (^Point)(data)
		return bjt_op(p.m, &p.a, .Ib_Vce, p.ib, abs(x)).ic
	}
	// the collector's current from a supply through a resistor, at the collector voltage vce
	LOAD_V :: 20.0
	load :: proc(ic, vce: f64) -> string {return fmt.tprintf("RL vcc c %.9g", (LOAD_V - vce) / ic)}
	N :: 40
	for sim in check_sims(&rows, lib, work) {
		run :: proc(
			sim: Check_Sim, lib: string, lines: []string, exprs: []string,
		) -> Bench_Out {return bench_run(sim.def, sim.dir, lib, lines, exprs)}
		for tj in ([]f64{T_REF, t_hot}) {
			a := bjt_at(m, tj)
			pt := Point{m = m, a = a, vce = vce_max}
			o := bjt_op(m, &a, .Ic_Vce, 0.5 * ic_max, vce_max)
			part := fmt.tprintf("X1 c b 0 %s TJ=%s", name, v(tj))
			out := run(
				sim, lib,
				{
					tcat("VC c 0 ", v(sg * vce_max)), "VB b 0 0", part,
					fmt.tprintf(".dc VB %s %s %s", v(0.3 * sg * o.vbe), v(sg * o.vbe), v(0.7 * sg * o.vbe / N)),
				},
				{"I(VC)"},
			)
			check_sweep(&rows, sim.def.name, fmt.tprintf("IC against VBE, %s °C", v(tj)), out, -sg, &pt, transfer)
			// (its base current from the gain: hFE and VCE(sat) are in it)
			pt.ib = o.ib
			out = run(
				sim, lib,
				{
					tcat("VC c 0 ", v(sg * vce_max)), tcat("IB 0 b ", v(sg * o.ib)), part,
					fmt.tprintf(".dc VC %s %s %s", v(0.02 * sg * vce_max), v(sg * vce_max), v(0.98 * sg * vce_max / N)),
				},
				{"I(VC)"},
			)
			check_sweep(&rows, sim.def.name, fmt.tprintf("output, %s °C", v(tj)), out, -sg, &pt, output)
		}
		a := bjt_at(m, T_REF)
		// saturated at a forced gain of 10
		{
			worst := 0.0
			last: Bench_Out
			for ic in ([]f64{0.01 * ic_max, 0.1 * ic_max, 0.5 * ic_max}) {
				o := bjt_op(m, &a, .Ic_Ib, ic, ic / 10)
				last = run(
					sim, lib,
					{
						tcat("VCC vcc 0 ", v(sg * LOAD_V)), load(ic, o.vce), tcat("IB 0 b ", v(sg * ic / 10)),
						tcat("X1 c b 0 ", name), ".op",
					},
					{"V(c)", "V(b)"},
				)
				if len(last.err) > 0 do break
				worst = max(worst, max_rel({sg * bench_one(last), sg * bench_one(last, 1)}, {o.vce, o.vbe}))
			}
			check_row(&rows, sim.def.name, "VCE(sat), VBE(sat)", last, worst)
		}
		// Cob: the collector driven, the base and the emitter at 0; Cib: the emitter driven
		if m.bc.cjo > 0 || m.be.cjo > 0 {
			F :: 1e6
			im :: proc(o: Bench_Out, k: int) -> f64 {
				return abs(o.ims[k][0]) / (2 * math.PI * F) if o.ims[k] != nil && len(o.ims[k]) > 0 else 0
			}
			worst := 0.0
			last: Bench_Out
			for vr in ([]f64{0.5, 2, 4}) {
				last = run(sim, lib, {
						fmt.tprintf("VC c1 0 DC %s AC 1", v(sg * vr)), tcat("X1 c1 0 0 ", name),
						fmt.tprintf("VE e2 0 DC %s AC 1", v(sg * vr)), tcat("X2 0 0 e2 ", name), ".ac lin 1 1e6 1e6",
					}, {"I(VC)", "I(VE)"})
				if len(last.err) > 0 do break
				worst = max(worst, max_rel(
					{im(last, 0), im(last, 1)},
					{junction_c(m.bc.cjo, m.bc.vj, m.bc.m, vr), junction_c(m.be.cjo, m.be.vj, m.be.m, vr)}, 0,
				))
			}
			check_row(&rows, sim.def.name, "Cob, Cib", last, worst)
		}
		// fT: from the current gain's phase well below it, f/fT = Im(ib/ic)
		if m.tf > 0 {
			ic := 0.1 * ic_max
			o := bjt_op(m, &a, .Ic_Vce, ic, vce_max)
			ft := bjt_ft(m, ic, vce_max, T_REF)
			f := ft / 50
			out := run(
				sim, lib,
				{
					tcat("VC c 0 ", v(sg * vce_max)), fmt.tprintf("IB 0 b DC %s AC 1", v(sg * o.ib)),
					tcat("X1 c b 0 ", name), fmt.tprintf(".ac lin 1 %s %s", v(f), v(f)),
				},
				{"I(VC)"},
			)
			got := 0.0
			if len(out.err) == 0 && out.ims[0] != nil && len(out.ims[0]) > 0 {
				re, im := out.ys[0][0], out.ims[0][0]
				got = f * (re * re + im * im) / max(abs(im), 1e-30)
			}
			check_row(&rows, sim.def.name, "fT", out, 100 * abs(got / ft - 1))
		}
		// the open base's breakdown, its current swept up to 1 mA
		if m.bc.bv > 0 {
			out := run(
				sim, lib,
				{
					"IC 0 c 0", tcat("X1 c b 0 ", name), "RB b 0 1e12",
					fmt.tprintf(".dc IC %s %s %s", v(0), v(sg * 1e-3), v(sg * 2e-5)),
				},
				{"V(c)"},
			)
			got := sg * out.ys[0][len(out.ys[0]) - 1] if len(out.ys) > 0 && len(out.ys[0]) > 0 else 0
			check_row(&rows, sim.def.name, "V(BR)CEO", out, 100 * abs(got / ceo - 1))
		}
		// the storage time: from the base current's turn until the base-collector junction is at 0
		if m.tr > 0 do for x in sh.values do if x.kind == .Ts && value_usable(x) {
			ic, ib1, ib2 := abs(x.cond[.Ic]), abs(x.cond[.Ib]), abs(x.cond[.Ib2])
			ts := bjt_ts(m, ic, ib1, ib2, T_REF)
			t1 := 0.1 * ts
			step := ts / 1000
			out := run(sim, lib, {
					tcat("VCC vcc 0 ", v(sg * LOAD_V)), load(ic, bjt_op(m, &a, .Ic_Ib, ic, ib1).vce), fmt.tprintf(
						"IB 0 b PWL(0 %s %s %s %s %s)", v(sg * ib1), v(t1), v(sg * ib1), v(t1 + step), v(-sg * ib2),
					),
					tcat("X1 c b 0 ", name), fmt.tprintf(".tran %s %s 0 %s", v(step), v(t1 + 1.5 * ts), v(step)),
				}, {"V(c)", "V(b)"})
			got := 0.0
			if len(out.err) == 0 {
				// (the drops across RC and RB there)
				level := ic * m.rc + ib2 * m.rb
				for t, k in out.x do if t > t1 + step && sg * (out.ys[0][k] - out.ys[1][k]) >= level {
					got = t - t1 - 0.5 * step
					break
				}
			}
			check_row(&rows, sim.def.name, "storage time", out, 100 * abs(got / ts - 1))
			break
		}
		if m.nth > 0 {
			th := tcat(name, "_TH")
			hot := bjt_at(m, t_hot)
			pt := Point{m = m, a = hot, vce = vce_max, ib = bjt_op(m, &hot, .Ic_Vce, 0.5 * ic_max, vce_max).ib}
			out := run(
				sim, lib,
				{
					tcat("VC c 0 ", v(sg * vce_max)), tcat("IB 0 b ", v(sg * pt.ib)), tcat("X1 c b 0 tj 0 ", th),
					tcat("VTJ tj 0 ", v(t_hot)),
					fmt.tprintf(".dc VC %s %s %s", v(0.02 * sg * vce_max), v(sg * vce_max), v(0.98 * sg * vce_max / N)),
				},
				{"I(VC)"},
			)
			check_sweep(
				&rows, sim.def.name, fmt.tprintf("self-heating, held at %s °C", v(t_hot)), out, -sg, &pt, output,
			)
			// (its base current held)
			Held :: struct {
				m:           ^Bjt_Model,
				th:          string,
				vce, ib, sg: f64,
			}
			held := Held{m = m, th = th, sg = sg}
			check_tj(&rows, sim, lib, foster_rth(&m.foster), &held, {vce_max, 1}, proc(
				data: rawptr, p, v: f64,
			) -> bool {
				h := (^Held)(data)
				a := bjt_at(h.m, T_REF)
				h.vce, h.ib = v, bjt_op(h.m, &a, .Ic_Vce, p / v, v).ib
				return h.ib > 0
			}, proc(data: rawptr, tj: f64) -> f64 {
				h := (^Held)(data)
				a := bjt_at(h.m, tj)
				o := bjt_op(h.m, &a, .Ib_Vce, h.ib, h.vce)
				return o.ic * o.vce + o.ib * o.vbe
			}, proc(data: rawptr) -> [dynamic]string {
				h := (^Held)(data)
				l := make([dynamic]string, context.temp_allocator)
				append(
					&l, fmt.tprintf("VC c 0 %.9g", h.sg * h.vce), fmt.tprintf("IB 0 b %.9g", h.sg * h.ib),
					tcat("X1 c b 0 tj tc ", h.th),
				)
				return l
			})
		}
	}
	return rows
}
