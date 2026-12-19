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

// A diode's made model checked on the simulators (model_bench.odin): the forward
// characteristic and the reverse current at 25 °C and hot, the capacitance, the reverse
// recovery, the breakdown, and the self-heating variant – its junction held hot, and its
// temperature at a forward current – each compared with what Vspice computed when fitting.
diode_check :: proc(sh: ^Datasheet, lib: string, work: string) -> [dynamic]Check_Row {
	rows := make([dynamic]Check_Row, context.temp_allocator)
	m := diode_of(sh)
	name := sh.name
	v :: proc(x: f64) -> string {return fmt.tprintf("%.9g", x)}
	// the ranges of the datasheet's curves and values, the hottest they are given at
	i_max, vr_max, t_hot := 0.0, 0.0, T_REF
	see :: proc(cond: [Sheet_Cond]f64, t_hot: ^f64) {t_hot^ = max(t_hot^, cond_or(cond, .Tj, T_REF))}
	for &c in sh.curves {
		#partial switch c.kind {
		case .Forward: for p in c.points do i_max = max(i_max, abs(p[1]))
		case .Reverse: for p in c.points do vr_max = max(vr_max, abs(p[0]))
		}
		see(c.cond, &t_hot)
	}
	for x in sh.values {
		#partial switch x.kind {
		case .Vf: i_max = max(i_max, cond_or(x.cond, .If, 0))
		case .Ir: vr_max = max(vr_max, cond_or(x.cond, .Vr, 0))
		}
		see(x.cond, &t_hot)
	}
	if t_hot < T_REF + 10 do t_hot = 125
	if vr_max == 0 do vr_max = 0.8 * m.bv if m.bv > 0 else 10
	Point :: struct {
		m:  ^Diode_Model,
		tj: f64,
	}
	current :: proc(data: rawptr, x: f64) -> f64 {
		p := (^Point)(data)
		return diode_dc(p.m, x, p.tj)
	}
	N :: 40
	for sim in check_sims(&rows, lib, work) {
		for tj in ([]f64{T_REF, t_hot}) {
			vf := pn_vf(&m.pn, i_max, tj)
			pt := Point{m, tj}
			part := fmt.tprintf("X1 a 0 %s TJ=%s", name, v(tj))
			out := bench_run(sim.def, sim.dir, lib, {"VA a 0 0", part, fmt.tprintf(".dc VA 0 %s %s", v(vf), v(vf / N))}, {"I(VA)"})
			check_sweep(&rows, sim.def.name, fmt.tprintf("forward %s °C", v(tj)), out, -1, &pt, current, 1e-3)
			out = bench_run(sim.def, sim.dir, lib, {"VA a 0 0", part, fmt.tprintf(".dc VA 0 %s %s", v(-vr_max), v(-vr_max / N))}, {"I(VA)"})
			check_sweep(&rows, sim.def.name, fmt.tprintf("reverse %s °C", v(tj)), out, -1, &pt, current, 1e-3)
		}
		if m.cjo > 0 {
			worst := 0.0
			last: Bench_Out
			for vr in ([]f64{0, 0.2 * vr_max, 0.8 * vr_max}) {
				last = bench_run(sim.def, sim.dir, lib, {fmt.tprintf("VA a 0 DC %s AC 1", v(-vr)), tcat("X1 a 0 ", name), ".ac lin 1 1e6 1e6"}, {"I(VA)"})
				if len(last.err) > 0 || last.ims[0] == nil || len(last.ims[0]) == 0 do break
				// (at 0 V the diffusion capacitance too: TT·dI/dV)
				want := junction_c(m.cjo, m.vj, m.m, vr)
				if vr == 0 && m.tm == 0 do want += m.tt * m.is / (m.n * K_OVER_Q * T0_K)
				if vr == 0 && m.tm > 0 do continue
				worst = max(worst, 100 * abs(abs(last.ims[0][0]) / (2 * math.PI * 1e6) / want - 1))
			}
			check_row(&rows, sim.def.name, "capacitance", last, worst)
		}
		if m.tt > 0 {
			bare := m^
			bare.cjo, bare.nth = 0, 0
			bare_lib := path_join(work, "recovery.lib")
			write_text(bare_lib, diode_lib_text(&bare, Lib_Info{name = name}))
			for x in sh.values do if x.kind == .Trr_D || x.kind == .Qrr_D do if value_usable(x) {
				check_recovery(&rows, sim, bare_lib, tcat("X1 an 0 ", name), &m.pn, recovery_test(x, .If))
				break
			}
		}
		if m.bv > 0 {
			// (from its voltage on, the current e times as large every 26 mV)
			pt := Point{m, T_REF}
			out := bench_run(sim.def, sim.dir, lib, {"VA a 0 0", tcat("X1 a 0 ", name), fmt.tprintf(".dc VA %s %s -0.01", v(-m.bv), v(-m.bv - 0.1))}, {"I(VA)"})
			check_sweep(&rows, sim.def.name, "breakdown", out, -1, &pt, current)
		}
		if m.nth > 0 {
			th := tcat(name, "_TH")
			vf := pn_vf(&m.pn, i_max, t_hot)
			pt := Point{m, t_hot}
			out := bench_run(sim.def, sim.dir, lib, {"VA a 0 0", tcat("X1 a 0 tj 0 ", th), tcat("VTJ tj 0 ", v(t_hot)), fmt.tprintf(".dc VA %s %s %s", v(-vf), v(vf), v(vf / N))}, {"I(VA)"})
			check_sweep(&rows, sim.def.name, fmt.tprintf("%s held at %s °C", "self-heating,", v(t_hot)), out, -1, &pt, current, 1e-3)
			// a rise of some 50 K
			Load :: struct {
				m: ^Diode_Model,
				i: f64,
			}
			load := Load{m, min(i_max, 50 / (max(foster_rth(&m.foster), 1e-3) * 0.8))}
			tj, ok := tj_steady(foster_rth(&m.foster), &load, proc(data: rawptr, tj: f64) -> f64 {
				l := (^Load)(data)
				return l.i * pn_vf(&l.m.pn, l.i, tj)
			})
			if !ok do continue
			out = bench_run(sim.def, sim.dir, lib, {tcat("IA 0 a ", v(load.i)), tcat("X1 a 0 tj tc ", th), "VTC tc 0 25", ".op"}, {"V(tj)"})
			got := out.ys[0][0] if len(out.ys) > 0 && len(out.ys[0]) > 0 else 0
			check_row(&rows, sim.def.name, fmt.tprintf("self-heating Tj (%s °C)", v(math.round(tj))), out, abs(got - tj), "°C")
		}
	}
	return rows
}
