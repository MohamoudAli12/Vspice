package spicy

import "core:fmt"
import "core:math"
import "core:strings"

// .fra: frequency response analysis in the time domain, for the stability of a feedback loop
// (a switching power supply, which an .ac cannot linearise). The FRA part sits in series in the
// loop, as a network analyser's injection transformer on the bench: its OUT pin to the side the
// loop drives (the converter's output), its FB pin to the side that feeds back (the divider).
// Normal runs see it as a 0 V source, a wire. With .fra, spicy runs one transient per frequency
// (in parallel), each injecting a small sine from settle= on, and fits the sine out of the two
// sides, V(OUT) = x and V(FB) = y (vy - vx is the injection): the loop gain is T = -x / y, as a
// network analyser measures it. Crossover, phase margin and gain margin follow from it.
//
//   .fra 100 100k                         10 points a decade from 100 Hz to 100 kHz
//   .fra dec 20 100 100k amp=5m settle=3m cycles=8 dtmax=50n uic startup
//
// LTspice puts the frequencies and the settling time on its FRA device; here they are all on
// the one .fra line, and settle= defaults to the stop time of the schematic's .tran (the time
// it already simulates to reach steady state). The fit takes out a slow drift as well, and a
// frequency where the circuit has not settled yet is named in a warning.

FRA_CORRECT :: "Correct: .fra 100 100k (10 points a decade) or .fra dec 20 100 100k amp=10m settle=2m"
FRA_MAX :: 500
FRA_SKIP :: 2 // cycles of the injection left out before measuring: its own start-up
FRA_SAMPLES :: 50 // the longest time step: this many a period of the injection
FRA_PLOT :: "Frequency Response Analysis"

Fra_Config :: struct {
	freqs:          []f64,
	amp:            f64, // the injection's amplitude (V)
	settle:         f64, // when the injection starts (s); < 0: the .tran's stop time
	cycles:         int, // the periods measured
	dtmax:          f64, // the user's longest time step (0: none)
	uic, startup:   bool,
}

// The run's FRA, for the results: what each step measures.
Fra_Run :: struct {
	on:         bool,
	x, y:       string, // the nets of the FRA part's OUT and FB pins
	freqs:      []f64,
	settle:     f64,
	amp:        f64,
	cycles:     int,
}

fra_run_free :: proc(f: ^Fra_Run) {
	delete(f.x); delete(f.y); delete(f.freqs)
	f^ = {}
}

// The FRA part: the symbol "fra", or one made :like it.
is_fra_symbol :: proc(sym: ^Symbol) -> bool {return sym != nil && (sym.name == "fra" || sym.like == "fra")}

fra_parse :: proc(args: string) -> (c: Fra_Config, err: string) {
	c.amp, c.settle, c.cycles = 10e-3, -1, 5
	mode, per := "dec", 10.0
	explicit := false
	nums := make([dynamic]f64, context.temp_allocator)
	for w in strings.fields(args, context.temp_allocator) {
		lw := lower(w)
		if eq := strings.index_byte(lw, '='); eq > 0 {
			key := lw[:eq]
			v, ok := parse_eng(w[eq + 1:])
			if !ok do return c, fmt.tprintf("\"%s\": %s is not a number. %s", w, w[eq + 1:], FRA_CORRECT)
			switch key {
			case "amp", "ampl": c.amp = v
			case "settle", "delay": c.settle = v
			case "cycles": c.cycles = int(v)
			case "dtmax", "maxstep": c.dtmax = v
			case: return c, fmt.tprintf("\"%s\": unknown option (amp=, settle=, cycles=, dtmax=, uic, startup). %s", w, FRA_CORRECT)
			}
			continue
		}
		switch lw {
		case "uic": c.uic = true
		case "startup": c.startup = true
		case "dec", "oct", "lin":
			if len(nums) > 0 do return c, fmt.tprintf("%s comes before the number of points. %s", w, FRA_CORRECT)
			mode = lw
			explicit = true
		case:
			v, ok := parse_eng(w)
			if !ok do return c, fmt.tprintf("\"%s\" is not a number. %s", w, FRA_CORRECT)
			append(&nums, v)
		}
	}
	// "dec 20 100 100k": the points, then the range; "100 100k": the range alone
	if explicit {
		if len(nums) != 3 do return c, fmt.tprintf("needs the number of points, a start and a stop frequency. %s", FRA_CORRECT)
		per = nums[0]
		nums[0] = nums[1]
		nums[1] = nums[2]
	} else if len(nums) != 2 {
		return c, fmt.tprintf("needs a start and a stop frequency. %s", FRA_CORRECT)
	}
	f1, f2 := nums[0], nums[1]
	switch {
	case f1 <= 0 || f2 <= f1: return c, fmt.tprintf("the frequencies must rise from above 0 (%s to %s). %s", fmt_eng(f1, "Hz"), fmt_eng(f2, "Hz"), FRA_CORRECT)
	case per < 1: return c, fmt.tprintf("the number of points must be at least 1. %s", FRA_CORRECT)
	case c.amp <= 0: return c, "amp= must be above 0 (the injected amplitude in V, e.g. amp=10m)"
	case c.cycles < 1: return c, "cycles= must be at least 1 (the periods measured at each frequency)"
	}
	fs := make([dynamic]f64, context.temp_allocator)
	switch mode {
	case "lin":
		n := max(int(per), 2)
		for i in 0 ..< n do append(&fs, f1 + (f2 - f1) * f64(i) / f64(n - 1))
	case:
		span := math.log10(f2 / f1) if mode == "dec" else math.log2(f2 / f1)
		n := int(math.floor(span * per + 1e-9)) + 1
		for i in 0 ..< n do append(&fs, f1 * math.pow(f64(10 if mode == "dec" else 2), f64(i) / per))
		if fs[len(fs) - 1] < f2 * (1 - 1e-9) do append(&fs, f2)
	}
	if len(fs) > FRA_MAX do return c, fmt.tprintf("%d frequencies, more than the %d allowed. %s", len(fs), FRA_MAX, FRA_CORRECT)
	c.freqs = fs[:]
	return c, ""
}

// The stop time of the schematic's first .tran, or 0.
@(private = "file")
tran_stop_time :: proc(s: ^Schematic, sim: ^Simulator_Def) -> f64 {
	for l in directive_lines(s, sim) {
		if directive_cmd(l) != ".tran" do continue
		pos := make([dynamic]f64, context.temp_allocator)
		for w in strings.fields(l, context.temp_allocator)[1:] {
			if v, ok := parse_eng(w); ok do append(&pos, v)
			else do break
		}
		if len(pos) == 1 do return pos[0]
		if len(pos) >= 2 do return pos[1]
	}
	return 0
}

// The schematic as the simulator gets it: the FRA part a 0 V source, or with a .fra the
// netlist of its point-th frequency: the part injecting the sine, the other analyses out and
// a .tran that runs to the end of the measurement. Fills nl.fra (point 0 checks the line).
fra_schematic :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, point: int) -> ^Schematic {
	idx := make([dynamic]int, context.temp_allocator)
	for &c, i in s.comps do if is_fra_symbol(symbol_find(c.sym)) do append(&idx, i)
	lines := card_lines(s, sim, ".fra")
	if len(idx) == 0 && len(lines) == 0 do return s
	sw := new_clone(s^, context.temp_allocator)
	sw.comps = make([dynamic]Comp, len(s.comps), context.temp_allocator)
	copy(sw.comps[:], s.comps[:])
	for i in idx do sw.comps[i].value = "0"
	if len(lines) == 0 do return sw
	nl.has_fra = true
	bad :: proc(nl: ^Netlist, msg: string) {append(&nl.errors, msg)}
	if len(lines) > 1 {bad(nl, fmt.tprintf(".fra \"%s\": only one .fra line is allowed", lines[1])); return sw}
	cfg, err := fra_parse(lines[0])
	if len(err) > 0 {bad(nl, fmt.tprintf(".fra \"%s\": %s", lines[0], err)); return sw}
	if len(idx) == 0 {bad(nl, ".fra needs an FRA part in the loop (Sources › FRA injection): OUT to the loop's output, FB to its feedback divider"); return sw}
	if len(idx) > 1 {bad(nl, fmt.tprintf(".fra measures one loop: the schematic has %d FRA parts. Correct: keep one", len(idx))); return sw}
	if len(card_lines(s, sim, ".step")) > 0 {bad(nl, ".fra and .step cannot run together. Correct: remove one (or comment it out)"); return sw}
	settle := cfg.settle if cfg.settle >= 0 else tran_stop_time(s, sim)
	ci := idx[0]
	sym := symbol_find(s.comps[ci].sym)
	pin_net :: proc(nl: ^Netlist, sym: ^Symbol, ci: int, name: string) -> string {
		for p, k in sym.pins do if strings.equal_fold(p.name, name) do return nl.nets.names[nl.nets.pin_net[ci][k]]
		return "0"
	}
	nl.fra = {
		on     = true,
		x      = pin_net(nl, sym, ci, "OUT"),
		y      = pin_net(nl, sym, ci, "FB"),
		freqs  = cfg.freqs,
		settle = settle,
		amp    = cfg.amp,
		cycles = cfg.cycles,
	}
	if nl.fra.x == nl.fra.y do append(&nl.errors, fmt.tprintf("%s: OUT and FB are the same net (%s): the FRA part must be in series in the loop, between the output and the feedback divider", s.comps[ci].ref, nl.fra.x))
	f := cfg.freqs[clamp(point, 0, len(cfg.freqs) - 1)]
	sw.comps[ci].value = fmt.tprintf("SIN(0 %.6g %.9g %.9g)", cfg.amp, f, settle)
	// the other analyses out; the transient of this frequency in
	sw.texts = make([dynamic]Text, 0, len(s.texts) + 1, context.temp_allocator)
	dropped := make([dynamic]string, context.temp_allocator)
	for t in s.texts {
		if !t.directive {
			append(&sw.texts, t)
			continue
		}
		kept := make([dynamic]string, context.temp_allocator)
		for l, n in split_lines(t.text) {
			cmd := directive_cmd(l)
			if n > 0 || !strings.has_prefix(strings.trim_space(l), "#") {
				if is_analysis_cmd(cmd) || cmd == ".four" {
					if cmd != ".tran" do add_unique(&dropped, cmd)
					continue
				}
			}
			append(&kept, l)
		}
		t2 := t
		t2.text = strings.join(kept[:], "\n", context.temp_allocator)
		append(&sw.texts, t2)
	}
	stop := settle + f64(FRA_SKIP + cfg.cycles) / f
	step := 1 / (f * FRA_SAMPLES)
	if cfg.dtmax > 0 do step = min(step, cfg.dtmax)
	tran := fmt.tprintf(".tran %.6g %.9g 0 %.6g%s%s", step, stop, step, " uic" if cfg.uic else "", " startup" if cfg.startup else "")
	append(&sw.texts, Text{text = tran, directive = true})
	if point == 0 && len(dropped) > 0 {
		append(&nl.warnings, fmt.tprintf("with .fra only the FRA runs: %s %s not run (comment out the .fra to run %s)", strings.join(dropped[:], ", ", context.temp_allocator), "is" if len(dropped) == 1 else "are", "it" if len(dropped) == 1 else "them"))
	}
	return sw
}

// The label of a frequency's run: "f=10kHz".
fra_label :: proc(f: f64) -> string {return tcat("f=", strings.trim_space(fmt_eng(f, "Hz")))}

// The phasor of the sine at w in y(t) over [t1, t2], the convention of x = Re(X·e^{jwt}): a
// least-squares fit of the sinusoid with a slow quadratic trend, which a plain DFT would
// leak into the result (a circuit still creeping to its operating point, at every frequency).
// drift: how far the trend moves over the window.
fra_phasor :: proc(t, y: []f64, w, t1, t2: f64) -> (X: complex128, drift: f64, ok: bool) {
	NB :: 5
	G: [NB * NB]f64
	r: [NB]f64
	T := t2 - t1
	if T <= 0 do return 0, 0, false
	n := 0
	for i in 1 ..< len(t) {
		a, b := max(t[i - 1], t1), min(t[i], t2)
		if b <= a do continue
		// the interval [t[i-1], t[i]] (its part in the window), by the trapezoid rule
		for e in 0 ..< 2 {
			tt := t[i - 1] if e == 0 else t[i]
			if tt < t1 - 1e-15 * T || tt > t2 + 1e-15 * T do continue
			u := (tt - t1) / T
			// Hann weighting: far less leakage from what is not the injected sine (ripple, a
			// loop still ringing from the start of the injection)
			sn := math.sin(math.PI * u)
			h := 0.5 * (t[i] - t[i - 1]) * sn * sn
			phi := [NB]f64{1, u, u * u, math.cos(w * tt), math.sin(w * tt)}
			yy := y[i - 1] if e == 0 else y[i]
			for p in 0 ..< NB {
				r[p] += phi[p] * yy * h
				for q in 0 ..< NB do G[p * NB + q] += phi[p] * phi[q] * h
			}
		}
		n += 1
	}
	if n < 8 do return 0, 0, false
	c, sok := solve_small(G[:], r[:], NB)
	if !sok do return 0, 0, false
	return complex(c[3], -c[4]), abs(c[1] + c[2]) + abs(c[2]), true
}

// Gaussian elimination with partial pivoting of the n×n system A·x = b (A and b are overwritten).
@(private = "file")
solve_small :: proc(A, b: []f64, n: int) -> (x: [8]f64, ok: bool) {
	for k in 0 ..< n {
		p := k
		for i in k + 1 ..< n do if abs(A[i * n + k]) > abs(A[p * n + k]) do p = i
		if abs(A[p * n + k]) < 1e-300 do return x, false
		if p != k {
			for j in 0 ..< n do A[k * n + j], A[p * n + j] = A[p * n + j], A[k * n + j]
			b[k], b[p] = b[p], b[k]
		}
		for i in k + 1 ..< n {
			m := A[i * n + k] / A[k * n + k]
			for j in k ..< n do A[i * n + j] -= m * A[k * n + j]
			b[i] -= m * b[k]
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		s := b[i]
		for j in i + 1 ..< n do s -= A[i * n + j] * x[j]
		x[i] = s / A[i * n + i]
	}
	return x, true
}

Fra_Margins :: struct {
	fc, pm:        f64,
	f180, gm:      f64,
	has_fc, has_gm: bool,
}

// Crossover (|T| falls through 1), phase margin (180° + ∠T there) and gain margin (1/|T| where
// ∠T passes -180°, the first such frequency after the crossover, else the first), interpolated
// in log frequency. The phase is unwrapped along the frequencies.
fra_margins :: proc(f: []f64, T: []complex128) -> (m: Fra_Margins) {
	n := len(f)
	if n < 2 do return
	ph := make([]f64, n, context.temp_allocator)
	for k in 0 ..< n {
		p := math.atan2(imag(T[k]), real(T[k])) * 180 / math.PI
		if k > 0 {
			for p - ph[k - 1] > 180 do p -= 360
			for p - ph[k - 1] < -180 do p += 360
		}
		ph[k] = p
	}
	lerp :: proc(f0, f1, a: f64) -> f64 {return math.pow(10, math.log10(f0) + a * (math.log10(f1) - math.log10(f0)))}
	for k in 1 ..< n {
		g0, g1 := math.log10(abs(T[k - 1])), math.log10(abs(T[k]))
		if g0 >= 0 && g1 < 0 {
			a := g0 / (g0 - g1)
			m.fc = lerp(f[k - 1], f[k], a)
			p := ph[k - 1] + a * (ph[k] - ph[k - 1])
			m.pm = math.mod(p + 180, 360)
			if m.pm > 180 do m.pm -= 360
			if m.pm <= -180 do m.pm += 360
			m.has_fc = true
			break
		}
	}
	for pass in 0 ..< 2 {
		for k in 1 ..< n {
			if pass == 0 && m.has_fc && f[k] < m.fc do continue
			// a crossing of -180° + 360°·j
			l0, l1 := math.floor((ph[k - 1] + 180) / 360), math.floor((ph[k] + 180) / 360)
			if l0 == l1 do continue
			level := 360 * max(l0, l1) - 180
			a := (level - ph[k - 1]) / (ph[k] - ph[k - 1])
			m.f180 = lerp(f[k - 1], f[k], a)
			mag := math.pow(10, math.log10(abs(T[k - 1])) + a * (math.log10(abs(T[k])) - math.log10(abs(T[k - 1]))))
			m.gm = -20 * math.log10(mag)
			m.has_gm = true
			break
		}
		if m.has_gm || !m.has_fc do break
	}
	return
}

// The voltage of a net in a plot (nil for ground: 0 V).
@(private = "file")
fra_net_vec :: proc(p: ^Plot, net: string) -> (v: ^Vec, ground: bool) {
	if net == "0" do return nil, true
	if x := vec_find(p, tcat("v(", net, ")")); x != nil do return x, false
	return vec_find(p, net), false
}

// The FRA plot of the run from each frequency's transient (r.steps[k].plots): loop_gain and the
// two sides' phasors against frequency, and the margins as measurements. The transients are
// freed: the plot replaces them (their raw files stay in the run folder, <name>.fra).
fra_finish :: proc(r: ^Run) {
	fr := &r.fra
	freqs := make([dynamic]f64)
	tg := make([dynamic]complex128, context.temp_allocator)
	xs := make([dynamic]complex128, context.temp_allocator)
	ys := make([dynamic]complex128, context.temp_allocator)
	unsettled := make([dynamic]string, context.temp_allocator)
	failed := make([dynamic]string, context.temp_allocator)
	for &st, k in r.steps {
		if k >= len(fr.freqs) do break
		f := fr.freqs[k]
		tp: ^Plot
		for &p in st.plots do if plot_kind(&p) == "tran" && tp == nil do tp = &p
		if tp == nil || len(tp.vecs) == 0 {
			append(&failed, fra_label(f))
			continue
		}
		t := tp.vecs[0].re
		vx, gx := fra_net_vec(tp, fr.x)
		vy, gy := fra_net_vec(tp, fr.y)
		if (vx == nil && !gx) || (vy == nil && !gy) {
			append(&r.warnings, strings.clone(fmt.tprintf("FRA %s: the results have no V(%s) or V(%s)", fra_label(f), fr.x, fr.y)))
			continue
		}
		w := 2 * math.PI * f
		t1 := fr.settle + f64(FRA_SKIP) / f
		t2 := fr.settle + f64(FRA_SKIP + fr.cycles) / f
		// the last point may stop a hair short of the stop time
		if len(t) > 0 do t2 = min(t2, t[len(t) - 1])
		X, Y: complex128
		dx, dy: f64
		okx, oky := true, true
		if !gx do X, dx, okx = fra_phasor(t, vx.re, w, t1, t2)
		if !gy do Y, dy, oky = fra_phasor(t, vy.re, w, t1, t2)
		if !okx || !oky || abs(Y) == 0 {
			append(&failed, fra_label(f))
			continue
		}
		// the operating point moves by a good part of the injection during the measurement:
		// the circuit had not reached steady state. Only where the loop gain is not small: far
		// above the crossover the trend is the loop still ringing from the start of the
		// injection, which the Hann-weighted fit leaves out of the result
		if max(dx, dy) > 0.2 * fr.amp && abs(X) >= 0.5 * abs(Y) do append(&unsettled, fra_label(f))
		append(&freqs, f)
		append(&tg, -X / Y)
		append(&xs, X)
		append(&ys, Y)
	}
	for &st in r.steps {
		for &p in st.plots do plot_free(&p)
		clear(&st.plots)
	}
	if len(failed) > 0 do append(&r.warnings, strings.clone(fmt.tprintf("FRA: no result at %s (see the log)", strings.join(failed[:], ", ", context.temp_allocator))))
	if len(unsettled) > 0 do append(&r.warnings, strings.clone(fmt.tprintf("FRA: not in steady state at %s: the circuit still drifts, or the loop still rings, while it is measured (a low phase margin rings for long). Correct: a longer settle= on the .fra (now %s) if it has not started up, or more cycles= (now %d)", strings.join(unsettled[:], ", ", context.temp_allocator), strings.trim_space(fmt_eng(fr.settle, "s")), fr.cycles)))
	n := len(freqs)
	if n == 0 {
		delete(freqs)
		return
	}
	p := Plot{name = strings.clone(FRA_PLOT), title = strings.clone("FRA loop gain"), file = strings.clone(r.dir), complex = true, npoints = n}
	cvec :: proc(name, unit: string, z: []complex128) -> Vec {
		v := Vec{name = strings.clone(name), unit = strings.clone(unit), re = make([]f64, len(z)), im = make([]f64, len(z))}
		for c, i in z {
			v.re[i] = real(c)
			v.im[i] = imag(c)
		}
		return v
	}
	append(&p.vecs, Vec{name = strings.clone("frequency"), unit = strings.clone("Hz"), re = freqs[:], im = make([]f64, n)})
	append(&p.vecs, cvec("loop_gain", "", tg[:]))
	if fr.x != "0" do append(&p.vecs, cvec(tcat("v(", fr.x, ")"), "V", xs[:]))
	if fr.y != "0" do append(&p.vecs, cvec(tcat("v(", fr.y, ")"), "V", ys[:]))
	append(&r.plots, p)
	m := fra_margins(freqs[:], tg[:])
	row :: proc(r: ^Run, name, measure, result: string) {
		append(&r.meas_rows, Meas_Row{name = strings.clone(name), measure = strings.clone(measure), result = strings.clone(result), analysis = strings.clone(FRA_PLOT)})
	}
	fc := strings.trim_space(fmt_eng(m.fc, "Hz")) if m.has_fc else "none"
	pm := fmt.tprintf("%.1f°", m.pm) if m.has_fc else "none (no crossover)"
	gm := fmt.tprintf("%.1f dB at %s", m.gm, strings.trim_space(fmt_eng(m.f180, "Hz"))) if m.has_gm else "unlimited (the phase stays above -180°)"
	row(r, "fc", "crossover, |loop_gain| = 0 dB", fc if m.has_fc else "none: |loop_gain| does not fall through 0 dB in the range")
	row(r, "pm", "phase margin, 180° + phase of loop_gain at fc", pm)
	row(r, "gm", "gain margin, -|loop_gain| where the phase is -180°", gm)
	append(&r.measures, strings.clone(fmt.tprintf("FRA: crossover %s, phase margin %s, gain margin %s", fc, pm, gm)))
}
