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

// A device model made from its datasheet, checked on the simulators: netlist lines (sources,
// the part, an analysis) run on each simulator Vspice knows, their results compared with
// Vspice's own (Check_Row, a line of the check's report). The devices' benches use these.

Bench_Out :: struct {
	x:      []f64,
	ys:     [][]f64, // one per expression asked
	ims:    [][]f64, // imaginary parts (AC)
	err:    string,
	tool:   bool, // the simulator could not be started
}

// Runs netlist lines (sources, the part, an analysis) on sim; the vectors of exprs.
bench_run :: proc(sim: ^Simulator_Def, dir, lib: string, lines: []string, exprs: []string) -> Bench_Out {
	s: Schematic
	// one part: a schematic needs one (a resistor across ground)
	r := Comp{sym = strings.clone("res"), ref = strings.clone("R99"), value = strings.clone("1k"), pos = {0, 0}}
	append(&s.comps, r)
	if sym := symbol_find("res"); sym != nil do for i in 0 ..< len(sym.pins) do append(&s.flags, Flag{name = strings.clone("0"), pos = comp_pin(&s.comps[0], sym, i)})
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, tcat(".include \"", lib, "\"\n"))
	for l in lines {
		strings.write_string(&b, l)
		strings.write_byte(&b, '\n')
	}
	append(&s.texts, Text{pos = {0, 200}, text = strings.clone(strings.to_string(b)), directive = true})
	defer sch_free(&s)
	run: Run
	defer run_free(&run)
	run_start(&run, &s, path_join(dir, "bench.edn"), 0, sim)
	run_wait(&run)
	out: Bench_Out
	if run.state == .Failed {
		out.err = strings.clone(one_line(run.message), context.temp_allocator)
		out.tool = strings.has_prefix(run.message, "Could not start")
		return out
	}
	if len(run.plots) == 0 {
		out.err = "no results"
		return out
	}
	// (what it wrote before it gave up is not the bench's result)
	for st in run.steps do if st.exit_code != 0 {
		out.err = "the simulator stopped before the end"
		return out
	}
	p := &run.plots[len(run.plots) - 1]
	if len(p.vecs) > 0 {
		out.x = make([]f64, p.npoints, context.temp_allocator)
		copy(out.x, plot_scale(p))
	}
	out.ys = make([][]f64, len(exprs), context.temp_allocator)
	out.ims = make([][]f64, len(exprs), context.temp_allocator)
	for e, i in exprs {
		res := expr_eval(e, p, &s, sim)
		defer {delete(res.re); delete(res.im); delete(res.unit); delete(res.err)}
		if len(res.err) > 0 {
			out.err = tcat(e, ": ", res.err)
			return out
		}
		out.ys[i] = make([]f64, len(res.re), context.temp_allocator)
		copy(out.ys[i], res.re)
		if res.im != nil {
			out.ims[i] = make([]f64, len(res.im), context.temp_allocator)
			copy(out.ims[i], res.im)
		}
	}
	return out
}

Check_Row :: struct {
	sim:   string,
	what:  string,
	err:   f64, // largest difference, % (or °C for the junction temperature)
	unit:  string,
	fail:  string, // why there is no number
}

// The largest relative difference of got from want, %, with a floor of floor_rel of the
// largest |want| (tiny currents below it count by their absolute difference).
max_rel :: proc(got, want: []f64, floor_rel := 1e-4) -> f64 {
	big := 0.0
	for w in want do big = max(big, abs(w))
	worst := 0.0
	for w, i in want {
		if i >= len(got) do break
		worst = max(worst, abs(got[i] - w) / max(abs(w), floor_rel * big, 1e-15))
	}
	return 100 * worst
}

sweep :: proc(a, b: f64, n: int) -> []f64 {
	out := make([]f64, n + 1, context.temp_allocator)
	for i in 0 ..= n do out[i] = a + (b - a) * f64(i) / f64(n)
	return out
}

check_rows_text :: proc(rows: []Check_Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in rows {
		if len(r.fail) > 0 {
			strings.write_string(&b, fmt.tprintf("%-8s %-28s %s\n", r.sim, r.what, r.fail))
		} else if r.unit == "%" {
			strings.write_string(&b, fmt.tprintf("%-8s %-28s %.3g %% from Vspice's\n", r.sim, r.what, r.err))
		} else {
			strings.write_string(&b, fmt.tprintf("%-8s %-28s %.3g %s from Vspice's\n", r.sim, r.what, r.err, r.unit))
		}
	}
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// The checks the devices share

// Adds a bench's row to the report: its error, or why it has none (false).
check_row :: proc(rows: ^[dynamic]Check_Row, sim, what: string, out: Bench_Out, err: f64, unit := "%") -> bool {
	if len(out.err) > 0 {
		append(rows, Check_Row{sim = sim, what = what, fail = out.err})
		return false
	}
	append(rows, Check_Row{sim = sim, what = what, err = err, unit = unit})
	return true
}

// A sweep's first result (sg: its sign) against Vspice's y at each point.
check_sweep :: proc(rows: ^[dynamic]Check_Row, sim, what: string, out: Bench_Out, sg: f64, data: rawptr, y: proc(data: rawptr, x: f64) -> f64, floor_rel := 1e-4) {
	want := make([]f64, len(out.x), context.temp_allocator)
	got := make([]f64, len(out.x), context.temp_allocator)
	for x, i in out.x {
		want[i] = y(data, x)
		if len(out.ys) > 0 && i < len(out.ys[0]) do got[i] = sg * out.ys[0][i]
	}
	check_row(rows, sim, what, out, max_rel(got, want, floor_rel))
}

// The hottest junction temperature the sheet gives something at, for the checks' hot benches
// (125 °C where it gives nothing hot).
check_hot :: proc(sh: ^Datasheet) -> f64 {
	hot := T_REF
	for &c in sh.curves do hot = max(hot, cond_or(c.cond, .Tj, T_REF))
	for x in sh.values do hot = max(hot, cond_or(x.cond, .Tj, T_REF))
	return hot if hot >= T_REF + 10 else 125
}

// A bench's only result ("": a missing one counts as 0).
bench_one :: proc(out: Bench_Out, k := 0) -> f64 {
	return out.ys[k][0] if len(out.ys) > k && len(out.ys[k]) > 0 else 0
}

// The self-heating variant's junction temperature against Vspice's: a rise of about 50 K; less,
// at a lower one of the voltages, where the part would run away. set makes data's operating
// point for a power and a voltage (false: not one the part is driven at), power is what it takes
// at a junction temperature, and lines its sources and the part, the junction at node tj and the
// case (or ambient) at tc, here 25 °C.
check_tj :: proc(
	rows: ^[dynamic]Check_Row, sim: Check_Sim, lib: string, rth: f64, data: rawptr, volts: []f64,
	set: proc(data: rawptr, p, v: f64) -> bool, power: proc(data: rawptr, tj: f64) -> f64, lines: proc(data: rawptr) -> [dynamic]string,
) {
	for rise in ([]f64{50, 20, 5}) do for v in volts {
		if !set(data, rise / max(rth, 1e-3), v) do continue
		tj, state := tj_steady(rth, data, power)
		// (a simulator finds the cooler of two from a small rise)
		if state == .None || state == .Hotter && rise > 5 do continue
		all := lines(data)
		append(&all, "VTC tc 0 25", ".op")
		out := bench_run(sim.def, sim.dir, lib, all[:], {"V(tj)"})
		check_row(rows, sim.def.name, fmt.tprintf("self-heating Tj (%.6g °C)", math.round(tj)), out, abs(bench_one(out) - tj), "°C")
		return
	}
	append(rows, Check_Row{sim = sim.def.name, what = "self-heating Tj", fail = "runs away at every power tried"})
}

// The same of a field-effect transistor (its pins D G S TJ TC) with the drain current id of model
// m, at a drain voltage up to vd_top and a gate voltage up to vg_top.
check_fet_tj :: proc(rows: ^[dynamic]Check_Row, sim: Check_Sim, lib, name: string, f: ^Fet, rth, vd_top, vg_top, sg: f64, m: rawptr, id: proc(m: rawptr, vg, vd, tj: f64) -> f64) {
	Bias :: struct {
		f:                  ^Fet,
		name:               string,
		vg, vd, vg_top, sg: f64,
		m:                  rawptr,
		id:                 proc(m: rawptr, vg, vd, tj: f64) -> f64,
	}
	b := Bias{f = f, name = name, vg_top = vg_top, sg = sg, m = m, id = id}
	check_tj(rows, sim, lib, rth, &b, {vd_top, 1, 0.2}, proc(data: rawptr, p, v: f64) -> bool {
		b := (^Bias)(data)
		b.vd, b.vg = v, fet_vgs_at(b.f, v, p / v, T_REF)
		return b.vg <= b.vg_top
	}, proc(data: rawptr, tj: f64) -> f64 {
		b := (^Bias)(data)
		return b.vd * b.id(b.m, b.vg, b.vd, tj)
	}, proc(data: rawptr) -> [dynamic]string {
		b := (^Bias)(data)
		l := make([dynamic]string, context.temp_allocator)
		append(&l, fmt.tprintf("VD d 0 %.6g", b.sg * b.vd), fmt.tprintf("VG g 0 %.6g", b.sg * b.vg), tcat("X1 d g 0 tj tc ", b.name, "_TH"))
		return l
	})
}

// The simulators a library is checked on, and the folder each works in (VACASK …: the ones
// installed; a row says which is not).
Check_Sim :: struct {
	def: ^Simulator_Def,
	dir: string,
}

check_sims :: proc(rows: ^[dynamic]Check_Row, lib, work: string) -> []Check_Sim {
	sims := make([dynamic]Check_Sim, context.temp_allocator)
	for id in ([]string{"ngspice", "xyce", "vacask"}) {
		sim := simulator_def(id)
		if sim == nil do continue
		dir := path_join(work, id)
		if bench_run(sim, dir, lib, {"V1 a 0 1", "R1 a 0 1", ".op"}, {"I(V1)"}).tool {
			append(rows, Check_Row{sim = sim.name, what = "all", fail = "not installed"})
			continue
		}
		append(&sims, Check_Sim{sim, dir})
	}
	return sims[:]
}

// A diode's reverse recovery in a datasheet's test, against the charge control's Qrr and trr
// (diode_recovery). part: the part's line, its anode at node a and its cathode at ground (sg
// -1: the other way round); lib: its library without its capacitances, whose charge is not in
// Qrr. A source drives the current; the recovered diode is clamped at 1 V of reverse voltage.
check_recovery :: proc(rows: ^[dynamic]Check_Row, sim: Check_Sim, lib, part: string, d: ^Pn_Diode, test: Recovery_Test, sg := 1.0) {
	q, trr, irm := diode_recovery(d.tt, d.tm, test)
	if q <= 0 || trr <= 0 do return
	ramp := test.didt > 0
	// the switching at t1; the zero crossing at tz
	step := trr / 1000
	t1 := trr / 10
	tz := t1 + test.if_ / test.didt if ramp else t1
	stop := tz + 4 * trr
	last := fmt.tprintf("%.9g %.9g", stop, -sg * test.didt * (stop - tz)) if ramp else fmt.tprintf("%.9g %.9g", t1 + step, -sg * test.ir)
	v :: proc(x: f64) -> string {return fmt.tprintf("%.9g", x)}
	lines := []string {
		tcat("IT 0 a PWL(0 ", v(sg * test.if_), " ", v(t1), " ", v(sg * test.if_), " ", last, ")"),
		"VS a an 0",
		part,
		"DCL cl a DCLAMP" if sg > 0 else "DCL a cl DCLAMP",
		tcat("VCL cl 0 ", v(-sg)),
		// (a thousandth of Qrr, damped by the clamp: the current snaps off, and a simulator
		// needs a capacitance there)
		tcat("CA a 0 ", v(q / 1000)),
		tcat(".model DCLAMP D(IS=1e-14 N=0.05 RS=", v(1 / irm), ")"),
		// (the trapezoidal rule rings where the current snaps off)
		".options method=gear",
		tcat(".tran ", v(step), " ", v(stop), " 0 ", v(step)),
	}
	out := bench_run(sim.def, sim.dir, lib, lines, {"I(VS)"})
	worst := 0.0
	if len(out.err) == 0 && len(out.ys) > 0 {
		i := out.ys[0]
		n := min(len(i), len(out.x))
		// the charge, the peak, and when the current after it last passes a level
		charge, peak, at := 0.0, 0.0, 0
		for k in 1 ..< n {
			if out.x[k] < tz do continue
			charge += 0.5 * (max(0, -sg * i[k]) + max(0, -sg * i[k - 1])) * (out.x[k] - out.x[k - 1])
			if -sg * i[k] > peak * (1 + 1e-6) do peak, at = -sg * i[k], k
		}
		falls :: proc(x, i: []f64, sg, level: f64, from, n: int) -> f64 {
			#reverse for _, k in i[:n - 1] {
				if k < from do break
				a, b := -sg * i[k], -sg * i[k + 1]
				if a >= level && b < level do return x[k] + (a - level) / (a - b) * (x[k + 1] - x[k])
			}
			return x[n - 1]
		}
		t_end: f64
		if ramp {
			t90, t25 := falls(out.x, i, sg, 0.9 * peak, at, n), falls(out.x, i, sg, 0.25 * peak, at, n)
			t_end = t25 + (t25 - t90) * 0.25 / 0.65
		} else do t_end = falls(out.x, i, sg, test.irr if test.irr > 0 else 0.1 * peak, 0, n)
		worst = 100 * abs(charge / q - 1)
		if ramp || test.irr > 0 do worst = max(worst, 100 * abs((t_end - tz) / trr - 1))
	}
	check_row(rows, sim.def.name, "reverse recovery", out, worst)
}
