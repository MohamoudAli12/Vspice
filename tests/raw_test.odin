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

package vspice_tests

import "core:fmt"
import os "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import C "../src"

// Raw files are read in two steps: the headers when a run finishes, a vector's values when they
// are first needed, after a check of the free memory (VSPICE_FREE_MEMORY stands for it here).

// A binary raw file of a transient: time, v(out), i(v1), v(in) at 4 points (v(out) = 10 i,
// i(v1) = -i, v(in) = 5), then an operating point (one point: v(out) = 7).
@(private = "file")
raw_binary :: proc() -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(
		&b,
		"Title: test\nDate: today\nPlotname: Transient Analysis\nFlags: real\nNo. Variables: 4\nNo. Points: 4\n" +
		"Variables:\n\t0\ttime\ttime\n\t1\tv(out)\tvoltage\n\t2\ti(v1)\tcurrent\n\t3\tv(in)\tvoltage\nBinary:\n",
	)
	put :: proc(b: ^strings.Builder, x: f64) {
		x := x
		strings.write_bytes(b, (cast([^]u8)&x)[:8])
	}
	for i in 0 ..< 4 {
		put(&b, f64(i) * 1e-3)
		put(&b, f64(i) * 10)
		put(&b, -f64(i))
		put(&b, 5)
	}
	strings.write_string(
		&b,
		"Title: test\nDate: today\nPlotname: Operating Point\nFlags: real\nNo. Variables: 2\nNo. Points: 1\n" +
		"Variables:\n\t0\tv(out)\tvoltage\n\t1\tv(in)\tvoltage\nBinary:\n",
	)
	put(&b, 7)
	put(&b, 5)
	return b.buf[:]
}

@(private = "file")
RAW_PATH :: "build/raw_test.raw"

@(private = "file")
read_fresh :: proc(t: ^testing.T, data: []u8) -> [dynamic]C.Plot {
	testing.expect(t, os.write_entire_file_from_bytes(RAW_PATH, data) == nil, "cannot write the test raw file")
	plots, err := C.raw_read(RAW_PATH)
	testing.expect_value(t, err, "")
	return plots
}

@(test)
raw_values_read_when_needed :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	plots := read_fresh(t, raw_binary())
	testing.expect_value(t, len(plots), 2)
	p := &plots[0]
	testing.expect_value(t, p.npoints, 4)
	// the headers only: no values yet
	for v in p.vecs do testing.expect(t, v.pending && v.re == nil, "a vector's values were read with the headers")
	// the vectors of the traces, and the sweep, in one pass; the others stay unread
	ng := C.simulator_def("ngspice")
	testing.expect(t, C.plot_load_for(p, []string{"V(out)*2"}, nil, ng, {}))
	testing.expect(t, !p.vecs[0].pending && !p.vecs[1].pending, "the sweep and v(out) are not read")
	testing.expect(t, p.vecs[2].pending && p.vecs[3].pending, "vectors no trace uses were read")
	testing.expect_value(t, p.vecs[1].re[3], 30)
	// an expression reads what it needs itself
	r := C.expr_eval("V(out)*I(V1)", p, nil, ng, {})
	testing.expect_value(t, r.err, "")
	testing.expect_value(t, r.re[2], -40)
	testing.expect(t, !p.vecs[2].pending && p.vecs[3].pending, "i(v1) is not read, or v(in) is")
	// the second plot, after the first's values
	op := &plots[1]
	testing.expect(t, C.plot_load_all(op))
	testing.expect_value(t, op.vecs[0].re[0], 7)
	// a .plot check needs the names only
	testing.expect_value(t, C.plot_expr_error("V(in)", p, nil, ng, {}), "")
	testing.expect(t, p.vecs[3].pending, "checking a .plot read the values")
	testing.expect_value(t, len(C.raw_notes_take()), 0)
}

@(test)
raw_memory_check :: proc(t: ^testing.T) {
	setup()
	defer os.unset_env("VSPICE_FREE_MEMORY")
	ng := C.simulator_def("ngspice")
	// v(out) and the time: 2 × 4 points × 8 bytes = 64 bytes
	os.set_env("VSPICE_FREE_MEMORY", "40")
	plots := read_fresh(t, raw_binary())
	p := &plots[0]
	testing.expect(t, !C.plot_load_for(p, []string{"V(out)"}, nil, ng, {}), "64 bytes were read with 40 free")
	testing.expect(t, p.vecs[1].re == nil, "values were read with too little memory")
	notes := C.raw_notes_take()
	testing.expect_value(t, len(notes), 1)
	if len(notes) == 1 {
		testing.expect(
			t,
			strings.has_prefix(
				notes[0], "Not loaded: time, v(out) of raw_test.raw need 64 B of memory, and 40 B is free",
			),
			notes[0],
		)
	}
	// the trace says why, and the refusal is not repeated
	r := C.expr_eval("V(out)", p, nil, ng, {})
	testing.expect(t, strings.has_prefix(r.err, "Not loaded:"), r.err)
	testing.expect_value(t, len(C.raw_notes_take()), 0)
	// more than half of the free memory: read, with a warning
	os.set_env("VSPICE_FREE_MEMORY", "100")
	plots = read_fresh(t, raw_binary())
	p = &plots[0]
	testing.expect(t, C.plot_load_for(p, []string{"V(out)"}, nil, ng, {}))
	testing.expect_value(t, p.vecs[1].re[2], 20)
	notes = C.raw_notes_take()
	testing.expect_value(t, len(notes), 1)
	if len(notes) == 1 {
		testing.expect(
			t,
			strings.has_prefix(
				notes[0], "Loaded time, v(out) of raw_test.raw: 64 B of memory, more than half of the 100 B",
			),
			notes[0],
		)
	}
	// half or less: no warning
	os.set_env("VSPICE_FREE_MEMORY", "1000")
	testing.expect(t, C.plot_load_all(p))
	testing.expect_value(t, len(C.raw_notes_take()), 0)
}

// A raw file written again (the next run) after its headers were read is not read.
@(test)
raw_file_rewritten :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	plots := read_fresh(t, raw_binary())
	data := raw_binary()
	testing.expect(t, os.write_entire_file_from_bytes(RAW_PATH, data[:len(data) - 8]) == nil)
	testing.expect(t, !C.plot_load_all(&plots[0]), "a file written again was read")
	notes := C.raw_notes_take()
	testing.expect(t, len(notes) == 1 && strings.contains(notes[0], "written again"), "no note that the file changed")
}

// An ASCII file of two plots, from a file: the second plot's header is found past the first's values.
@(test)
raw_ascii_file :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	text := strings.concatenate({RAW_ASCII, "\n", RAW_ASCII}, context.temp_allocator)
	plots := read_fresh(t, transmute([]u8)text)
	testing.expect_value(t, len(plots), 2)
	if len(plots) < 2 do return
	v := C.vec_find(&plots[1], "i(v1)")
	testing.expect(t, v != nil && v.re[2] == -0.003, "the second plot's i(v1) is wrong")
	testing.expect(t, plots[1].vecs[1].pending, "v(out) was read")
}

// A run Xyce aborted: "No. Points:" left blank (written when it ends). The points the file has.
@(test)
raw_points_not_said :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	text := string(raw_binary())
	text = text[:strings.index(text[1:], "Title:") + 1] // the transient alone
	text, _ = strings.replace(text, "No. Points: 4\n", "No. Points:                   \n", 1, context.temp_allocator)
	plots := read_fresh(t, transmute([]u8)text)
	testing.expect_value(t, len(plots), 1)
	if len(plots) < 1 do return
	testing.expect_value(t, plots[0].npoints, 4)
	v := C.vec_find(&plots[0], "v(out)")
	testing.expect(t, v != nil && v.re[3] == 30, "the values are not read")
}

// A run of ngspice stopped (by hand, its timeout): "No. Points: 0", written until it ends, and
// its points after the header: those are read, from a binary file and an ASCII one. A plot that
// ended with no points has the next plot's header after its own: none, and the next one read.
@(test)
raw_stopped_ngspice :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	full := string(raw_binary())
	tran := full[:strings.index(full[1:], "Title:") + 1]
	op := full[len(tran):]
	stopped, _ := strings.replace(tran, "No. Points: 4\n", "No. Points: 0\n", 1, context.temp_allocator)
	plots := read_fresh(t, transmute([]u8)stopped)
	testing.expect(t, len(plots) == 1 && plots[0].npoints == 4, "a stopped run's points are not read")
	if len(plots) == 1 {
		v := C.vec_find(&plots[0], "v(out)")
		testing.expect(t, v != nil && v.re[3] == 30, "the values are not read")
	}
	// no points, then the operating point
	header := stopped[:strings.index(stopped, "Binary:\n") + 8]
	plots = read_fresh(t, transmute([]u8)strings.concatenate({header, op}, context.temp_allocator))
	testing.expect_value(t, len(plots), 2)
	if len(plots) == 2 {
		testing.expect_value(t, plots[0].npoints, 0)
		testing.expect(
			t, plots[1].npoints == 1 && C.plot_load_all(&plots[1]) && plots[1].vecs[0].re[0] == 7,
			"the plot after one with no points is wrong",
		)
	}
	// ASCII: read up to the end
	text, _ := strings.replace(RAW_ASCII, "No. Points: 3", "No. Points: 0", 1, context.temp_allocator)
	plots = read_fresh(t, transmute([]u8)text)
	testing.expect(t, len(plots) == 1 && plots[0].npoints == 3, "a stopped ASCII run's points are not read")
}

// The GUI's background reading (raw_background): plot_load queues the vectors and returns false;
// raw_poll starts the thread, and gives them their values when it is done.
@(test)
raw_background_read :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	C.raw_background, C.raw_quick = true, 0
	defer {
		// no reading left running (its arrays are this test's)
		C.raw_stop()
		raw_wait()
		C.raw_background, C.raw_quick = false, 32 << 20
	}
	ng := C.simulator_def("ngspice")
	plots := read_fresh(t, raw_binary())
	p := &plots[0]
	testing.expect(t, !C.plot_load_for(p, []string{"V(out)"}, nil, ng, {}), "read straight away")
	testing.expect(t, p.vecs[1].loading && p.vecs[1].re == nil && C.raw_busy(), "not queued")
	r := C.expr_eval("V(out)", p, nil, ng, {})
	testing.expect_value(t, r.err, C.RAW_LOADING)
	// asked again while it waits: not queued twice
	testing.expect(t, !C.plot_load_for(p, []string{"V(out)"}, nil, ng, {}))
	testing.expect(t, raw_wait(), "the reading did not end")
	testing.expect(t, !p.vecs[1].pending && !p.vecs[1].loading && p.vecs[2].pending, "v(out) not read, or i(v1) read")
	testing.expect_value(t, p.vecs[1].re[3], 30)
	testing.expect_value(t, p.load_err, "")
	r = C.expr_eval("V(out)", p, nil, ng, {})
	testing.expect_value(t, r.err, "")
	// the plot's others asked for while some are read (a second trace): "loading …" until theirs is done
	plots = read_fresh(t, raw_binary())
	p = &plots[0]
	testing.expect(t, !C.plot_load_for(p, []string{"V(out)"}, nil, ng, {}))
	C.raw_poll() // starts it
	testing.expect(t, !C.plot_load_for(p, []string{"I(V1)"}, nil, ng, {}))
	for p.vecs[1].pending do C.raw_poll()
	if p.vecs[2].pending && p.vecs[2].re == nil {
		r = C.expr_eval("I(V1)", p, nil, ng, {})
		testing.expect_value(t, r.err, C.RAW_LOADING)
	}
	testing.expect(t, raw_wait(), "the second reading did not end")
	testing.expect_value(t, p.load_err, "")
	plots = read_fresh(t, raw_binary())
	p = &plots[0]
	// a run freed while its vectors wait: no longer waited for
	testing.expect(t, !C.plot_load_for(p, []string{"I(V1)"}, nil, ng, {}))
	C.raw_drop(plots[:])
	testing.expect(t, !C.raw_busy(), "a freed plot's vectors still wait")
	// stopped: not read, and not asked for again
	testing.expect(t, !C.plot_load_for(p, []string{"V(in)"}, nil, ng, {}))
	C.raw_poll() // starts it
	C.raw_stop()
	raw_wait()
	// (unless it was read before the stop came)
	if p.vecs[3].pending do testing.expect(t, p.vecs[3].refused && strings.contains(p.load_err, "stopped"), p.load_err)
	testing.expect_value(t, len(C.raw_notes_take()), 0)
	// stopped while it waits in the queue: not read
	plots = read_fresh(t, raw_binary())
	p = &plots[0]
	testing.expect(t, !C.plot_load_for(p, []string{"I(V1)"}, nil, ng, {}))
	C.raw_stop()
	testing.expect(
		t, !C.raw_busy() && p.vecs[2].refused && p.vecs[2].re == nil, "a queued vector was read after the stop",
	)
}

// Polls until the background reading is done (5 s at most).
@(private = "file")
raw_wait :: proc() -> bool {
	for _ in 0 ..< 5000 {
		C.raw_poll()
		if !C.raw_busy() do return true
		time.sleep(time.Millisecond)
	}
	return false
}

// A raw file the simulator is still writing (a run that is going): ngspice says "No. Points: 0"
// until it ends. The plot grows as rows are written, the vectors asked for only; the values read
// go to the finished plot; a run stopped keeps what it has.
@(test)
raw_growing_file :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	full := string(raw_binary())
	full = full[:strings.index(full[1:], "Title:") + 1] // the transient alone
	header := full[:strings.index(full, "Binary:\n") + 8]
	row := 4 * 8
	writing, _ := strings.replace(header, "No. Points: 4\n", "No. Points: 0\n", 1, context.temp_allocator)
	write :: proc(t: ^testing.T, s: string) {
		testing.expect(t, os.write_entire_file_from_bytes(RAW_PATH, transmute([]u8)s) == nil)
	}
	write(t, strings.concatenate({writing, full[len(header):len(header) + 2 * row]}, context.temp_allocator))
	plots, err := C.raw_read(RAW_PATH)
	testing.expect_value(t, err, "")
	if len(plots) != 1 do return
	p := &plots[0]
	defer C.plot_free(p)
	testing.expect_value(t, p.npoints, 2)
	C.plot_live_start(p)
	ng := C.simulator_def("ngspice")
	// asked for: read with the next growth, not from the file now
	testing.expect(t, !C.plot_load_for(p, []string{"V(out)"}, nil, ng, {}))
	testing.expect_value(t, C.expr_eval("V(out)", p, nil, ng, {}).err, C.RAW_LOADING)
	testing.expect(t, C.plot_grow(p, 1 << 20))
	testing.expect_value(t, C.plot_points(p), 2)
	testing.expect_value(t, C.expr_eval("V(out)", p, nil, ng, {}).re[1], 10)
	testing.expect(t, p.vecs[2].re == nil, "i(v1) was read")
	// two more rows: one a time with a budget of one row
	write(t, strings.concatenate({writing, full[len(header):]}, context.temp_allocator))
	testing.expect(t, C.plot_grow(p, i64(row)))
	testing.expect_value(t, C.plot_points(p), 3)
	testing.expect(t, C.plot_grow(p, i64(row)))
	testing.expect_value(t, C.plot_points(p), 4)
	testing.expect(t, !C.plot_grow(p, i64(row)), "grew with nothing new")
	// done: the header says 4; the finished plot takes the values read
	write(t, full)
	fin, ferr := C.raw_read(RAW_PATH)
	testing.expect_value(t, ferr, "")
	if len(fin) != 1 do return
	defer C.plot_free(&fin[0])
	testing.expect(t, C.plot_live_give(p, &fin[0]))
	v := &fin[0].vecs[1]
	testing.expect(t, !v.pending && len(v.re) == 4 && v.re[3] == 30, "v(out) not given")
	testing.expect(t, fin[0].vecs[2].pending, "i(v1) given")
	testing.expect(t, p.vecs[1].re == nil, "v(out) kept by both")
	// stopped after two rows: those are all; another vector is read from the file as it is
	write(t, strings.concatenate({writing, full[len(header):len(header) + 2 * row]}, context.temp_allocator))
	stopped, _ := C.raw_read(RAW_PATH)
	if len(stopped) != 1 do return
	q := &stopped[0]
	defer C.plot_free(q)
	C.plot_live_start(q)
	C.plot_load_for(q, []string{"V(out)"}, nil, ng, {})
	C.plot_live_end(q)
	testing.expect(
		t, q.live == nil && q.npoints == 2 && !q.vecs[1].pending && q.vecs[1].re[1] == 10,
		"the values read are not kept",
	)
	r := C.expr_eval("I(V1)", q, nil, ng, {})
	testing.expect_value(t, r.err, "")
	if len(r.re) == 2 do testing.expect_value(t, r.re[1], -1)
	testing.expect_value(t, len(C.raw_notes_take()), 0)
}

// The phase option reverses the secondary: its two ends trade nodes in the netlist, its dot is
// drawn at the other end, and its pin currents are still the current into each pin.
@(test)
transformer_out_of_phase :: proc(t: ^testing.T) {
	setup()
	s, _ := C.sch_from_edn(`{:vspice-schematic 1
		:components [{:symbol "xfmr" :ref "T1" :value "Lp=1m Ls=4m k=1" :at [0 0] :attrs {"phase" "on"}}]
		:flags [{:name "p1" :at [0 0]} {:name "p2" :at [0 96]} {:name "s1" :at [96 0]} {:name "s2" :at [96 96]}]}`)
	defer C.sch_free(&s)
	ng := C.simulator_def("ngspice")
	nl := C.netlist_build(&s, ng, "x")
	testing.expect(t, strings.contains(nl.text, "LT1_P p1 p2 1m"), nl.text)
	testing.expect(t, strings.contains(nl.text, "LT1_S s2 s1 4m"), nl.text)
	// SPICE's secondary current, into its first node (now S2): -1 A, so 1 A into S1
	raw := "Title: t\nDate: d\nPlotname: Transient Analysis\nFlags: real\nNo. Variables: 3\nNo. Points: 1\n" +
		"Variables:\n\t0\ttime\ttime\n\t1\ti(@lt1_p[i])\tcurrent\n\t2\ti(@lt1_s[i])\tcurrent\nValues:\n0\t0\n\t2\n" +
		"\t-1\n"
	plots := read_fresh(t, transmute([]u8)raw)
	if len(plots) != 1 do return
	p := &plots[0]
	defer C.plot_free(p)
	for e in ([?]struct {x: string, want: f64}{{"IP1(T1)", 2}, {"IP2(T1)", -2}, {"IS1(T1)", 1}, {"IS2(T1)", -1}}) {
		r := C.expr_eval(e.x, p, &s, ng, {})
		testing.expectf(
			t, r.err == "" && len(r.re) == 1 && r.re[0] == e.want, "%s: %v %s, want %v", e.x, r.re, r.err, e.want,
		)
	}
}

// A transformer's pin currents are the current into the pin on every simulator: SPICE gives
// the winding's (into P1, out of P2), VACASK the sense source's at each pin.
@(test)
transformer_pin_currents :: proc(t: ^testing.T) {
	setup()
	s, _ := C.sch_from_edn(
		`{:vspice-schematic 1 :components [{:symbol "xfmr" :ref "T1" :value "Lp=1m Ls=4m k=1" :at [0 0]}]}`,
	)
	defer C.sch_free(&s)
	// each simulator's vectors (after time) and their values: 2 A into P1, 1 A out of S1
	cases := [?]struct {sim, vars, vals: string} {
		{"ngspice", "\t1\ti(@lt1_p[i])\tcurrent\n\t2\ti(@lt1_s[i])\tcurrent\n", "\t2\n\t-1\n"},
		{"xyce", "\t1\tI(LT1_P)\tcurrent\n\t2\tI(LT1_S)\tcurrent\n", "\t2\n\t-1\n"},
		{
			"vacask",
			"\t1\tvsns_t1_p1:flow(br)\tcurrent\n\t2\tvsns_t1_p2:flow(br)\tcurrent\n" +
			"\t3\tvsns_t1_s1:flow(br)\tcurrent\n\t4\tvsns_t1_s2:flow(br)\tcurrent\n",
			"\t2\n\t-2\n\t-1\n\t1\n",
		},
	}
	for c in cases {
		nv := strings.count(c.vars, "\n") + 1
		raw := fmt.tprintf(
			"Title: t\nDate: d\nPlotname: Transient Analysis\nFlags: real\nNo. Variables: %d\nNo. Points: 1\n" +
			"Variables:\n\t0\ttime\ttime\n%sValues:\n0\t0\n%s",
			nv, c.vars, c.vals,
		)
		plots := read_fresh(t, transmute([]u8)raw)
		if len(plots) != 1 do continue
		p := &plots[0]
		defer C.plot_free(p)
		sim := C.simulator_def(c.sim)
		for e in ([?]struct {x: string, want: f64}{
			{"I(T1)", 2}, {"IP1(T1)", 2}, {"IP2(T1)", -2}, {"IS1(T1)", -1}, {"IS2(T1)", 1},
		}) {
			r := C.expr_eval(e.x, p, &s, sim, {})
			testing.expectf(
				t, r.err == "" && len(r.re) == 1 && r.re[0] == e.want, "%s %s: %v %s, want %v", c.sim, e.x, r.re, r.err,
				e.want,
			)
		}
	}
}

// A raw file's one plot of these columns, in ASCII.
@(private = "file")
raw_ascii :: proc(name: string, vars: []string, rows: [][]f64) -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b, "Title: t\nDate: d\nPlotname: %s\nFlags: real\nNo. Variables: %d\nNo. Points: %d\nVariables:\n", name,
		len(vars), len(rows),
	)
	for v, i in vars do fmt.sbprintf(&b, "\t%d\t%s\tvoltage\n", i, v)
	strings.write_string(&b, "Values:\n")
	for r, i in rows {
		fmt.sbprintf(&b, "%d", i)
		for v in r do fmt.sbprintf(&b, "\t%v\n", v)
	}
	return b.buf[:]
}

// A .dc of two sources is a plot per value of the second, whichever source the simulator writes
// first; a sweep of one source stays as it is.
@(test)
raw_sweep_curves :: proc(t: ^testing.T) {
	setup()
	os.unset_env("VSPICE_FREE_MEMORY")
	outers := []C.Dc_Outer{{"VG", 1, 0.5}}
	inner, outer := make([dynamic][]f64, context.temp_allocator), make([dynamic][]f64, context.temp_allocator)
	for g in ([?]f64{1, 1.5, 2}) do for d in 0 ..< 4 {
		append(&inner, slice.clone([]f64{f64(d), f64(d) * g}, context.temp_allocator))
		append(&outer, slice.clone([]f64{g, f64(d), f64(d) * g}, context.temp_allocator))
	}
	files := [?][]u8{
		raw_ascii("DC transfer characteristic", {"v(v-sweep)", "v(o)"}, inner[:]),
		raw_ascii("DC transfer characteristic", {"vg", "vd", "v(o)"}, outer[:]),
	}
	for data, k in files {
		for named in ([?]bool{true, false}) {
			plots := read_fresh(t, data)
			C.plots_split_sweeps(&plots, outers if named else nil)
			testing.expect_value(t, len(plots), 3)
			if len(plots) != 3 do continue
			p := &plots[1]
			want := "DC transfer characteristic [VG=1.5]" if named else
				"DC transfer characteristic [sweep=2]" if k == 0 else "DC transfer characteristic [vg=1.5]"
			testing.expect_value(t, p.name, want)
			testing.expect_value(t, p.npoints, 4)
			testing.expect_value(t, C.plot_scale(p)[3], 3)
			v := C.vec_find(p, "v(o)")
			testing.expect(t, v != nil && len(v.re) == 4 && v.re[2] == 3, "v(o) of the second curve")
			testing.expect_value(t, len(C.plot_parts(plots[:], 2)), 3)
			// a .step's value goes in front
			C.plot_label(p, "R=2k")
			testing.expect(t, strings.has_prefix(C.plot_step_label(p), "R=2k "), p.name)
			for &q in plots do C.plot_free(&q)
			delete(plots)
		}
	}
	one := read_fresh(t, raw_ascii("DC transfer characteristic", {"v(v-sweep)", "v(o)"}, inner[:4]))
	C.plots_split_sweeps(&one, outers)
	testing.expect(t, len(one) == 1 && one[0].name == "DC transfer characteristic", "a sweep of one source was split")
}
