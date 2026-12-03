package spicy

import "core:fmt"
import "core:strings"
import "core:time"

// A device model made from its datasheet, checked on the simulators: netlist lines (sources,
// the part, an analysis) run on each simulator spicy knows, their results compared with
// spicy's own (Check_Row, a line of the check's report). The devices' benches use these.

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
	for run.state == .Running {
		time.sleep(2 * time.Millisecond)
		run_poll(&run)
	}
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
	p := &run.plots[len(run.plots) - 1]
	if len(p.vecs) > 0 {
		out.x = make([]f64, p.npoints, context.temp_allocator)
		copy(out.x, p.vecs[0].re)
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
			strings.write_string(&b, fmt.tprintf("%-8s %-28s %.3g %% from spicy's\n", r.sim, r.what, r.err))
		} else {
			strings.write_string(&b, fmt.tprintf("%-8s %-28s %.3g %s from spicy's\n", r.sim, r.what, r.err, r.unit))
		}
	}
	return strings.to_string(b)
}
