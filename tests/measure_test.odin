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

import "core:math"
import "core:strings"
import "core:testing"
import C "../src"

// .meas, .step and the measurements of a run, on a waveform whose answers are known.

@(test)
meas_parsing :: proc(t: ^testing.T) {
	m, err := C.meas_parse("tran vmax MAX V(out) FROM=1u TO=2u")
	testing.expect_value(t, err, "")
	testing.expect_value(t, m.op, "MAX")
	testing.expect_value(t, m.expr, "V(out)")
	testing.expect(t, m.has_from && m.has_to && m.from == 1e-6 && m.to == 2e-6)

	m2, err2 := C.meas_parse("tran tr TRIG V(in) VAL=0.5 RISE=1 TARG V(out) VAL=0.9 FALL=2")
	testing.expect_value(t, err2, "")
	testing.expect_value(t, m2.expr, "V(in)")
	testing.expect_value(t, m2.targ, "V(out)")
	testing.expect(t, m2.val == 0.5 && m2.edge == .Rise && m2.n == 1)
	testing.expect(t, m2.targ_val == 0.9 && m2.targ_edge == .Fall && m2.targ_n == 2)

	m3, err3 := C.meas_parse("tran x FIND V(a, b) * 2 AT=3m")
	testing.expect_value(t, err3, "")
	testing.expect_value(t, m3.expr, "V(a, b) * 2")
	testing.expect(t, m3.at == 3e-3)

	bad := [?]string{
		"", "tran x", "xx x MAX V(out)", "tran 9x MAX V(out)", "tran x MEDIAN V(out)", "tran x FIND V(out)",
		"tran x MAX V(out) FOO=1", "tran x TRIG V(in) TARG V(out) VAL=1",
		"tran x TRIG V(in) VAL=0.5 TARG V(out) VAL=0.9 CROSS=0", "tran x MAX V(out) +",
	}
	for b in bad {
		_, e := C.meas_parse(b)
		testing.expectf(
			t, len(e) > 0 && strings.contains(e, "Correct:"), "%q: want an error with the correct syntax, got %q", b, e,
		)
	}
}

@(test)
step_forms :: proc(t: ^testing.T) {
	vals, err := C.step_values("param R list 1k 2k 4.7k")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(vals), 3)
	if len(vals) == 3 {
		testing.expect_value(t, vals[1].label, "R=2k")
		testing.expect_value(t, vals[2].assign, "R=4.7k")
	}
	r, err2 := C.step_values("param R 1k 3k 1k")
	testing.expect_value(t, err2, "")
	testing.expect_value(t, len(r), 3)
	if len(r) == 3 {
		testing.expect_value(t, r[2].assign, "R=3000")
	}
	bad := [?]string{
		"param 9x list 1k", "list 1k", "param R 1k 3k 0", "param R 3k 1k 1k", "param R 1k 1000k 1k",
		"param R list 1k abc",
	}
	for b in bad {
		_, e := C.step_values(b)
		testing.expectf(
			t, len(e) > 0 && strings.contains(e, "Correct:"), "%q: want an error with the correct syntax, got %q", b, e,
		)
	}
	// an existing definition is changed in place (Xyce keeps the first one, VACASK refuses a second)
	out := C.step_netlist("* t\nR1 a b 1k\n.param R=1k\n.end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\nR1 a b 1k\n.param R=2k\n.end\n")
	// no definition: one is added before .end (SPICE) or before control (VACASK)
	out = C.step_netlist("* t\nR1 a b 1k\n.end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\nR1 a b 1k\n.param R=2k\n.end\n")
	out = C.step_netlist("parameters R=1k\nr1 (a b) vspice_r r=R\ncontrol\nendc\n", "R=2k", true)
	testing.expect_value(t, out, "parameters R=2k\nr1 (a b) vspice_r r=R\ncontrol\nendc\n")
	out = C.step_netlist("r1 (a b) vspice_r r=R\ncontrol\nendc\n", "R=2k", true)
	testing.expect_value(t, out, "r1 (a b) vspice_r r=R\nparameters R=2k\ncontrol\nendc\n")
	// VACASK: a parameter an analysis uses is a control block variable too: both change
	out = C.step_netlist(
		"parameters ts=20u\ncontrol\n  var ts=20u\n  analysis tran1 tran step=(ts)/1000 stop=ts\nendc\n", "ts=40u",
		true,
	)
	testing.expect_value(
		t, out, "parameters ts=40u\ncontrol\n  var ts=40u\n  analysis tran1 tran step=(ts)/1000 stop=ts\nendc\n",
	)
	// LTspice's spaced form, and an expression with spaces: changed in place, not a second line
	out = C.step_netlist("* t\n.param R = 1k C=1n\n.end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\n.param R = 2k C=1n\n.end\n")
	out = C.step_netlist("* t\n.param C=1n R={a + b} L = 1u\n.end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\n.param C=1n R=2k L = 1u\n.end\n")
	out = C.step_netlist("* t\n.param RR=5 R2={R*2}\n.end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\n.param RR=5 R2={R*2}\n.param R=2k\n.end\n")
	// a subcircuit's own parameter of the name stays, nested ones too; the new line goes to the top level
	sub :: ".subckt S a b\n.subckt T a b\n.param R=5\n.ends\n.param R=1k\n.ends S\n"
	out = C.step_netlist("* t\n" + sub + ".param R=1k\n.end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\n" + sub + ".param R=2k\n.end\n")
	out = C.step_netlist("* t\n" + sub + ".end\n", "R=2k", false)
	testing.expect_value(t, out, "* t\n" + sub + ".param R=2k\n.end\n")
	out = C.step_netlist("subckt s (a b)\n  parameters R=1k\nends\nparameters R=1k\ncontrol\nendc\n", "R=2k", true)
	testing.expect_value(t, out, "subckt s (a b)\n  parameters R=1k\nends\nparameters R=2k\ncontrol\nendc\n")
	// a range's values without the rounding error of floating point
	z, err3 := C.step_values("param C -0.3 0.3 0.1")
	testing.expect_value(t, err3, "")
	testing.expect_value(t, len(z), 7)
	if len(z) == 7 {
		testing.expect_value(t, z[3].label, "C=0")
		testing.expect_value(t, z[6].label, "C=0.3")
		testing.expect_value(t, z[5].assign, "C=0.2")
	}
}

@(test)
analysis_words :: proc(t: ^testing.T) {
	// ".options" starts with ".op" but is not an operating point
	testing.expect(t, !C.is_analysis_line(".options reltol=1e-4"), ".options is not an analysis")
	testing.expect(t, !C.is_analysis_line(".option gmin=1e-12"), ".option is not an analysis")
	testing.expect(t, C.is_analysis_line("  .OP"), ".OP is one")
	testing.expect(t, C.is_analysis_line(".tran 1u 1m"), ".tran is one")
	s: C.Schematic
	append(&s.texts, C.Text{text = ".options reltol=1e-4\n.tran 1u 1m", directive = true})
	ti, li := C.find_analysis(&s)
	testing.expect_value(t, ti, 0)
	testing.expect_value(t, li, 1)
}

// x = 0 1 2 3 4, y = 0 1 2 1 0
@(test)
measurements :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	p: C.Plot
	p.name = "Transient Analysis"
	p.npoints = 5
	append(&p.vecs, C.Vec{name = "time", unit = "s", re = f64s(0, 1, 2, 3, 4)})
	append(&p.vecs, C.Vec{name = "v(out)", unit = "V", re = f64s(0, 1, 2, 1, 0)})
	cases := [?]struct {
		src, want: string,
	}{
		{"tran x MAX V(out)", "x = 2 V at 2 s"},
		{"tran x MIN V(out) FROM=1", "x = 0 V at 4 s"},
		{"tran x PP V(out)", "x = 2 V"},
		{"tran x AVG V(out)", "x = 1 V"},
		{"tran x INTEG V(out)", "x = 4 V·s"},
		{"tran x FIND V(out) AT=1.5", "x = 1.5 V at 1.5 s"},
		{"tran x TRIG V(out) VAL=0.5 RISE=1 TARG V(out) VAL=1.5 FALL=1", "x = 2 s"},
		// both counted from the start: the second crossing, and a target before the trigger
		{"tran x TRIG V(out) VAL=0.5 CROSS=1 TARG V(out) VAL=0.5 CROSS=2", "x = 3 s"},
		{"tran x TRIG V(out) VAL=0.5 FALL=1 TARG V(out) VAL=0.5 RISE=1", "x = -3 s"},
		{"tran x WHEN V(out)=1.5 RISE=1", "x = 1.5 s"},
		{"tran x WHEN V(out) = 1.5 FALL=LAST", "x = 2.5 s"},
		{"tran x WHEN V(out)=1 TD=2", "x = 3 s"},
		{"tran x WHEN V(out)=time/2 CROSS=1 FROM=1", "x = 2.667 s"}, // 2 - (t - 2) = t / 2
		{"tran x FIND V(out) WHEN V(out)=0.5 CROSS=2", "x = 500 mV at 3.5 s"},
		{"tran x DERIV V(out) AT=0.5", "x = 1 V/s at 500 ms"},
		{"tran x DERIV V(out) WHEN V(out)=1 FALL=1", "x = -1 V/s at 3 s"},
	}
	for c in cases {
		m, err := C.meas_parse(c.src)
		testing.expect_value(t, err, "")
		line, e2, _, _ := C.meas_on_plot(&m, &p, nil, ng, {})
		testing.expectf(t, len(e2) == 0 && line == c.want, "%s: got %q (%s), want %q", c.src, line, e2, c.want)
	}
	// a point outside the waveform
	m, _ := C.meas_parse("tran x FIND V(out) AT=9")
	_, e3, _, _ := C.meas_on_plot(&m, &p, nil, ng, {})
	testing.expect(t, strings.contains(e3, "outside"), e3)
}

// The forms of .meas that are refused, with what is wrong.
@(test)
meas_when_errors :: proc(t: ^testing.T) {
	cases := [?]struct {
		src, want: string,
	}{
		{"tran x WHEN V(out)", "needs an expression, \"=\" and a value"},
		{"tran x WHEN V(out)=1 RISE=0", "count of 1 or more, or LAST"},
		{"tran x FIND V(out)", "AT=, the point to read, or WHEN"},
		{"tran x WHEN V(out)=1 TD=abc", "is not a number"},
		{"tran x PARAM=''", "PARAM needs an expression"},
	}
	for c in cases {
		_, err := C.meas_parse(c.src)
		testing.expectf(t, strings.contains(err, c.want), "%s: got %q, want %q", c.src, err, c.want)
	}
	m, err := C.meas_parse("tran r PARAM='a / b'")
	testing.expect_value(t, err, "")
	testing.expect_value(t, m.op, "PARAM")
	testing.expect_value(t, m.expr, "a / b")
}

// PARAM reads the results above it on the same plot, by name.
@(test)
meas_param :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	s := rc_with_plot(".tran 1 2")
	r := two_plots()
	append(&r.meas_lines, "tran a MAX V(in)", "tran b MAX V(out)", "tran r PARAM='a / b'", "tran bad PARAM='zz * 2'")
	C.meas_run(&r, &s, ng)
	found := false
	for row in r.meas_rows do if row.name == "r" {
		found = true
		testing.expect_value(t, row.result, "2")
	}
	testing.expect(t, found, "no row for the PARAM measurement")
	warned := false
	for w in r.warnings do if strings.contains(w, "\"bad\"") && strings.contains(w, "by their names") do warned = true
	testing.expectf(t, warned, "an unknown name is not said: %v", r.warnings)
}

// .four: the harmonics of a known waveform, its THD, and the lines it reads.
@(test)
fourier :: proc(t: ^testing.T) {
	// 0.5 + sin(wt) + 0.1 sin(2wt + 30°) + 0.05 sin(3wt), at uneven steps over 3 ms
	f0 :: 1e3
	x := make([dynamic]f64, context.temp_allocator)
	y := make([dynamic]f64, context.temp_allocator)
	for tt := 0.0; tt < 3e-3; tt += 1e-6 * (1 + 0.5 * math.sin(tt * 1e4)) {
		w := 2 * math.PI * f0 * tt
		append(&x, tt)
		append(&y, 0.5 + math.sin(w) + 0.1 * math.sin(2 * w + math.PI / 6) + 0.05 * math.sin(3 * w))
	}
	h, ok := C.harmonics_of(x[:], y[:], x[len(x) - 1] - 2e-3, x[len(x) - 1], f0, 5)
	testing.expect(t, ok)
	if ok {
		near :: proc(a, b, tol: f64) -> bool {return abs(a - b) <= tol}
		testing.expectf(t, near(h[0].mag, 0.5, 1e-3), "DC %v", h[0].mag)
		testing.expectf(t, near(h[1].mag, 1, 1e-3) && near(h[1].phase, 0, 0.1), "H1 %v", h[1])
		testing.expectf(t, near(h[2].mag, 0.1, 1e-3) && near(h[2].phase, 30, 0.2), "H2 %v", h[2])
		testing.expectf(t, near(h[3].mag, 0.05, 1e-3), "H3 %v", h[3])
		testing.expectf(t, near(h[4].mag, 0, 1e-3), "H4 %v", h[4])
		thd := C.harmonic_thd(h)
		testing.expectf(t, near(thd, math.sqrt(0.01 + 0.0025), 1e-3), "THD %v", thd)
	}

	ms, err := C.four_parse("1k V(out) V(in)")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(ms), 2)
	if len(ms) == 2 {
		testing.expect(t, ms[0].freq == 1e3 && ms[0].nharm == 9 && ms[0].nperiods == 1 && ms[1].expr == "V(in)")
	}
	ms2, err2 := C.four_parse("50 5 -1 V(a, b), I(R1)")
	testing.expect_value(t, err2, "")
	testing.expect(
		t,
		len(ms2) == 2 && ms2[0].nharm == 5 && ms2[0].nperiods == -1 && ms2[0].expr == "V(a, b)" &&
		ms2[1].expr == "I(R1)",
	)
	// an output that starts with a number is an output
	ms3, err3 := C.four_parse("1k 3*V(in) V(in)")
	testing.expect_value(t, err3, "")
	testing.expect(t, len(ms3) == 2 && ms3[0].expr == "3*V(in)" && ms3[0].nharm == 9)
	for bad in ([?]string{"V(out)", "1k", "0 V(out)", "1k 0 V(out)", "1k 9 0 V(out)", "1k 2.5 V(out)"}) {
		_, e := C.four_parse(bad)
		testing.expectf(t, len(e) > 0, "%q is taken", bad)
	}

	// over a plot: the run is too short for the periods asked
	setup()
	ng := C.simulator_def("ngspice")
	p := C.Plot{name = "Transient Analysis", npoints = len(x)}
	append(&p.vecs, C.Vec{name = "time", unit = "s", re = x[:]})
	append(&p.vecs, C.Vec{name = "v(out)", unit = "V", re = y[:]})
	m := C.Meas{name = "V(out)", analysis = "tran", op = "FOUR", expr = "V(out)", freq = 1e3, nharm = 3, nperiods = 2}
	_, line, e3, _ := C.four_on_plot(&m, &p, nil, ng, {})
	testing.expectf(t, len(e3) == 0 && strings.contains(line, "THD 11.18 %"), "%q (%s)", line, e3)
	m.nperiods = 4
	_, _, e4, _ := C.four_on_plot(&m, &p, nil, ng, {})
	testing.expectf(t, strings.contains(e4, "shorter than 4 ms"), "%q", e4)
	// a constant has no THD
	m.nperiods, m.expr = 2, "V(out)*0+5"
	_, _, e5, _ := C.four_on_plot(&m, &p, nil, ng, {})
	testing.expectf(t, strings.contains(e5, "no signal at 1 kHz"), "%q", e5)

	// a run: in the Measurements table a row for the THD, the DC value and each harmonic; the
	// THD line in the log, as a .meas line
	r: C.Run
	append(&r.plots, p)
	append(&r.meas_lines, "tran vpk MAX V(out)", C.tcat(C.FOUR_CARD, "1k 3 2 V(out)"))
	C.meas_run(&r, nil, ng)
	testing.expectf(t, len(r.meas_rows) == 6, "rows: %v", r.meas_rows)
	if len(r.meas_rows) == 6 {
		testing.expect_value(t, r.meas_rows[1].measure, "FOUR 1 kHz, 3 harmonics")
		testing.expect_value(t, r.meas_rows[2].name, "V(out) DC")
		testing.expect_value(t, r.meas_rows[4].name, "V(out) H2")
		testing.expectf(t, strings.has_prefix(r.meas_rows[4].result, "100 mV ∠ 30"), "%q", r.meas_rows[4].result)
	}
	testing.expectf(
		t,
		strings.contains(r.log_text, "Measurements:") && strings.contains(r.log_text, "THD 11.18 %") &&
		!strings.contains(r.log_text, "Fourier analysis"),
		"%s", r.log_text,
	)

	// a percent has no prefix
	testing.expect_value(t, C.fmt_eng(0.01234, "%"), "0.01234 %")
	testing.expect_value(t, C.fmt_eng(13.6, "%"), "13.6 %")
}

// .four is Vspice's: not in the simulator's netlist, measured after the run; .fourier the same.
@(test)
fourier_netlist :: proc(t: ^testing.T) {
	setup()
	for id in ([?]string{"ngspice", "xyce", "vacask"}) {
		sim := C.simulator_def(id)
		if sim == nil do continue
		s := rc_with_plot(".tran 1u 3m\n.four 1k V(out)\n.fourier 1k 3 V(in)")
		nl := C.netlist_build(&s, sim, "rc")
		testing.expectf(t, !strings.contains(C.lower(nl.text), ".four"), "%s: .four is in the netlist", id)
		testing.expectf(t, len(nl.meas_lines) == 2, "%s: %v", id, nl.meas_lines)
		for w in nl.warnings do testing.expectf(t, !strings.contains(w, ".four"), "%s: %s", id, w)
	}
}

// FREQ and signal_freq: a sine whose frequency steps from 1 kHz to 2 kHz at 10 ms, with a ripple
// at 50 kHz that crosses the mid level many times near each crossing
@(test)
signal_frequency :: proc(t: ^testing.T) {
	N :: 20000
	x := make([]f64, N, context.temp_allocator)
	y := make([]f64, N, context.temp_allocator)
	ph := 0.0
	for i in 0 ..< N {
		x[i] = f64(i) * 1e-6 // 20 ms
		f: f64 = 1e3 if x[i] < 10e-3 else 2e3
		if i > 0 do ph += 2 * math.PI * f * 1e-6
		y[i] = 2 + math.sin(ph) + 0.02 * math.sin(2 * math.PI * 50e3 * x[i])
	}
	f1, n1, ok1 := C.signal_freq(x, y, 0, 10e-3)
	testing.expectf(t, ok1 && abs(f1 - 1e3) < 1, "the first half: %v Hz (%d cycles)", f1, n1)
	f2, n2, ok2 := C.signal_freq(x, y, 12e-3, 20e-3)
	testing.expectf(t, ok2 && abs(f2 - 2e3) < 2 && n2 >= 14, "the second half: %v Hz (%d cycles)", f2, n2)
	_, _, ok3 := C.signal_freq(x, y, 0, 1.5e-3)
	testing.expect(t, !ok3, "fewer than 2 cycles: no frequency")
	_, _, ok4 := C.signal_freq(x, make([]f64, N, context.temp_allocator), 0, 1)
	testing.expect(t, !ok4, "a flat line: no frequency")

	m, err := C.meas_parse("tran f FREQ V(out) FROM=12m")
	testing.expect_value(t, err, "")
	testing.expect(t, m.op == "FREQ" && m.has_from && !m.has_to)
	_, e2 := C.meas_parse("ac f FREQ V(out)")
	testing.expect(t, strings.contains(e2, "FREQ measures a transient"), e2)
}

// The .meas results of a run go to the measurement table, and Tab reaches the table.
@(test)
meas_table :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	s := rc_with_plot(".meas tran vmax MAX V(out)")
	r := two_plots()
	append(&r.meas_lines, "tran vmax MAX V(out)")
	C.meas_run(&r, &s, ng)
	testing.expect_value(t, len(r.meas_rows), 1)
	if len(r.meas_rows) == 1 {
		testing.expect_value(t, r.meas_rows[0].name, "vmax")
		testing.expect_value(t, r.meas_rows[0].measure, "MAX V(out)")
		testing.expect_value(t, r.meas_rows[0].analysis, "Transient Analysis")
		testing.expect(t, len(r.meas_rows[0].result) > 0, "the result is empty")
	}
	w: C.Wave_View
	C.wave_init(&w)
	C.wave_new_run(&w, &r, &s, ng)
	testing.expect_value(t, w.table, C.TABLE_NONE)
	reached := false
	for _ in 0 ..< 3 {
		C.wave_next_plot(&w, &r, &s, ng)
		if w.table == C.TABLE_MEAS do reached = true
	}
	testing.expect(t, reached, "Tab never reached the measurement table")
}

// The one-point results (operating point) form the values table, reached by Tab.
@(test)
value_table :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	s := rc_with_plot(".op")
	r := two_plots()
	rows := C.wave_value_rows(&r)
	testing.expect_value(t, len(rows), 1)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].name, "v(out)")
		testing.expect_value(t, rows[0].analysis, "Operating Point")
	}
	w: C.Wave_View
	C.wave_init(&w)
	C.wave_new_run(&w, &r, &s, ng)
	reached := false
	for _ in 0 ..< 3 {
		C.wave_next_plot(&w, &r, &s, ng)
		if w.table == C.TABLE_VALUES do reached = true
	}
	testing.expect(t, reached, "Tab never reached the values table")
}

// The integrated noise: a flat spectrum of 1 V/√Hz over 10 Hz … 1 kHz is sqrt(990) V.
@(test)
noise_integrated :: proc(t: ^testing.T) {
	setup()
	p: C.Plot
	p.name = "Noise Spectral Density Curves"
	p.npoints = 3
	append(&p.vecs, C.Vec{name = "frequency", unit = "Hz", re = f64s(10, 100, 1000)})
	append(&p.vecs, C.Vec{name = "onoise_spectrum", unit = "V/√Hz", re = f64s(1, 1, 1)})
	append(&p.vecs, C.Vec{name = "inoise_spectrum", unit = "V/√Hz", re = f64s(1, 1, 1)})
	tot, ok := C.noise_totals(&p)
	testing.expect(t, ok, "no integrated noise for a noise plot")
	if ok {
		testing.expect_value(t, tot.name, "Integrated Noise")
		testing.expect(t, abs(tot.vecs[0].re[0] - math.sqrt(f64(990))) < 1e-9, "the output total is not sqrt(990) V")
		testing.expect(t, abs(tot.vecs[1].re[0] - math.sqrt(f64(990))) < 1e-9, "the input total is not sqrt(990) V")
		testing.expect(t, tot.vecs[1].name == "v(inoise_total)" && tot.vecs[1].unit == "V")
	}
	// referred to a current source: in A
	s := rc_with_plot(".noise V(out) I1 dec 10 1 1k\n.noise V(out, in) V1 dec 10 1 1k")
	amps := C.noise_inputs_current(&s, C.simulator_def("ngspice"))
	testing.expectf(t, len(amps) == 2 && amps[0] && !amps[1], "%v", amps)
	q := C.Plot{name = p.name, npoints = 3}
	for v in p.vecs do append(&q.vecs, C.Vec{name = v.name, re = v.re})
	C.noise_units(&q, true)
	testing.expect_value(t, q.vecs[1].unit, "V/√Hz")
	testing.expect_value(t, q.vecs[2].unit, "A/√Hz")
	tot2, ok2 := C.noise_totals(&q)
	testing.expect(t, ok2 && tot2.vecs[1].name == "i(inoise_total)" && tot2.vecs[1].unit == "A")
}

// DERIV at a point of the run: the slope there, not of the line before it (x², slope 2x).
@(test)
slope_of_a_curve :: proc(t: ^testing.T) {
	x := f64s(0, 0.1, 0.2, 0.3, 0.4)
	y := f64s(0, 0.01, 0.04, 0.09, 0.16)
	for at in ([?]f64{0.12, 0.17, 0.2, 0.25, 0.3}) {
		s, ok := C.meas_slope(x, y, at)
		testing.expectf(t, ok && abs(s - 2 * at) < 1e-9, "slope at %v: %v", at, s)
	}
	// a triangle: the ramp's slope up to its corner
	x = f64s(0, 1, 2, 3, 4, 5)
	y = f64s(0, 1, 2, 3, 2, 1)
	for at in ([?]f64{1.5, 2.9, 3.1, 3.5}) {
		s, ok := C.meas_slope(x, y, at)
		testing.expectf(t, ok && abs(s - (1 if at < 3 else -1)) < 1e-9, "triangle's slope at %v: %v", at, s)
	}
}

// A blank line among a model's lines is no element.
@(test)
lt_funcs_blank_line :: proc(t: ^testing.T) {
	testing.expect_value(t, len(C.lt_funcs_used({"R1 a 0 1", "  ", ""})), 0)
}

// A number in a trace with µ, as Vspice writes values.
@(test)
micro_in_a_trace :: proc(t: ^testing.T) {
	setup()
	p := C.Plot{name = "Transient Analysis", npoints = 1}
	append(&p.vecs, C.Vec{name = "time", unit = "s", re = f64s(0)})
	s: C.Schematic
	res := C.expr_eval("2µ*3", &p, &s, C.simulator_def("ngspice"), {})
	testing.expectf(t, len(res.err) == 0 && len(res.re) > 0 && abs(res.re[0] - 6e-6) < 1e-15, "%v", res)
}

// Powers of real numbers in an .ac: real, with their sign. A trace's value: its magnitude, also
// where its imaginary part is 0 all along.
@(test)
ac_signs :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	r: C.Run
	p := C.Plot{name = "AC Analysis", npoints = 2, complex = true}
	append(&p.vecs, C.Vec{name = "frequency", unit = "Hz", re = f64s(1, 2), im = f64s(0, 0)})
	append(&p.vecs, C.Vec{name = "v(e)", unit = "V", re = f64s(-3, -3), im = f64s(0, 0)})
	append(&p.vecs, C.Vec{name = "i(@d1[id])", unit = "A", re = f64s(0.5, 0.5), im = f64s(0, 0)})
	append(&r.plots, p)
	s: C.Schematic
	cases := [?]struct {
		src:  string,
		want: f64,
	}{
		{"V(e)", 3}, {"(0-3)^3", -27}, {"(db(V(e))-20)^3", math.pow(20 * math.log10(f64(3)) - 20, 3)},
		{"2^0.5", math.sqrt(f64(2))}, {"re(V(e))", -3},
	}
	for c in cases {
		st := C.cli_trace_stat(&r, &s, ng, c.src, 0, 10)
		testing.expectf(
			t, len(st.err) == 0 && abs(st.last - c.want) < 1e-9, "%s: %v (%s), want %v", c.src, st.last, st.err, c.want,
		)
	}
	// ngspice's @d1[id] in an .ac is the operating point's: not taken for the AC current
	st := C.cli_trace_stat(&r, &s, ng, "I(D1)", 0, 10)
	testing.expectf(t, strings.contains(st.err, "no AC current I(D1)"), "%q %v", st.err, st.last)
}

// A point near the low end of a wide logarithmic sweep (0.1 Hz … 1 GHz) is between its own
// neighbours; the end of a sweep may be missed by a rounding error, no more.
@(test)
value_at_wide_sweep :: proc(t: ^testing.T) {
	x, y := make([]f64, 101, context.temp_allocator), make([]f64, 101, context.temp_allocator)
	for i in 0 ..< len(x) {
		x[i] = math.pow(10, -1 + f64(i) / 10)
		y[i] = 3 * x[i]
	}
	for at in ([?]f64{0.1, 0.5, 1, 2, 7, 1e3, 1e9}) {
		v, ok := C.meas_at(x, y, at)
		testing.expectf(t, ok && abs(v / (3 * at) - 1) < 1e-9, "at %v: %v", at, v)
		s, sok := C.meas_slope(x, y, at)
		testing.expectf(t, sok && abs(s - 3) < 1e-6, "slope at %v: %v", at, s)
	}
	_, below := C.meas_at(x, y, 0.09)
	testing.expect(t, !below, "a point before the sweep has a value")
	v, ok := C.meas_at({0, -1, -1.9999999999999996}, {0, 1, 2}, -2)
	testing.expect(t, ok && v == 2, "the end of a sweep, missed by a rounding error")
}

// The integrated noise between points a decade's tenth apart: exact for 1/f noise and white noise.
@(test)
noise_flicker_integrated :: proc(t: ^testing.T) {
	N :: 31
	p := C.Plot{name = "Noise Spectral Density Curves", npoints = N}
	f, s := make([]f64, N), make([]f64, N)
	for i in 0 ..< N {
		f[i] = math.pow(10, f64(i) / 10)
		s[i] = 1 / math.sqrt(f[i])
	}
	append(
		&p.vecs, C.Vec{name = "frequency", re = f}, C.Vec{name = "onoise_spectrum", re = s},
		C.Vec{name = "inoise_spectrum", re = s},
	)
	tot, ok := C.noise_totals(&p)
	want := math.sqrt(math.ln(f64(1000)))
	testing.expectf(t, ok && abs(tot.vecs[0].re[0] / want - 1) < 1e-9, "%v, want %v", tot.vecs[0].re[0], want)
}

// Division by zero keeps its sign and 0/0 has no value; d() is exact for a parabola on uneven
// steps; an expression nested too deep is an error, not a crash.
@(test)
expr_edges :: proc(t: ^testing.T) {
	x := f64s(0, 1, 1.5, 4, 5)
	y := f64s(0, 1, 2.25, 16, 25)
	p := C.Plot{name = "Transient Analysis", npoints = 5}
	append(&p.vecs, C.Vec{name = "time", unit = "s", re = x}, C.Vec{name = "v(a)", unit = "V", re = y})
	r := C.expr_eval("-V(a)/0", &p, nil, nil, {})
	testing.expect(t, math.is_nan(r.re[0]) && math.is_inf(r.re[1], -1), "0/0 and -1/0")
	r = C.expr_eval("d(V(a))", &p, nil, nil, {})
	for i in 1 ..< 4 do testing.expectf(t, abs(r.re[i] - 2 * x[i]) < 1e-12, "d() at %v: %v", x[i], r.re[i])
	deep := C.tcat(
		strings.repeat("(", 100_000, context.temp_allocator), "1", strings.repeat(")", 100_000, context.temp_allocator),
	)
	r = C.expr_eval(deep, &p, nil, nil, {})
	testing.expect(t, strings.contains(r.err, "nested more than"), "deep brackets")
	r = C.expr_eval(
		C.tcat(strings.repeat("(", 100, context.temp_allocator), "1", strings.repeat(")", 100, context.temp_allocator)),
		&p, nil, nil, {},
	)
	testing.expect_value(t, r.err, "")
}
