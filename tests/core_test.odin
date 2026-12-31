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
import "core:math"
import "core:mem"
import os "core:os"
import "core:strings"
import "core:testing"
import C "../src"

// Settings, symbols and models from a throw-away config folder (never the user's).
setup :: proc() {
	if len(os.get_env("VSPICE_CONFIG_DIR", context.temp_allocator)) == 0 {
		os.set_env("VSPICE_CONFIG_DIR", "build/testcfg")
	}
	// every test has its own allocator: start the globals afresh (never reuse a freed array)
	C.symbols = {}
	C.symbol_at = {}
	C.model_lib = {}
	C.lib_names = {}
	C.lib_blocks = {}
	C.lib_block_at = {}
	C.lib_files = {}
	C.config_errors = {}
	C.watched = {}
	C.actions = {}
	C.shortcut_errors = {}
	C.raw_notes = {}
	C.themes = {}
	C.th = {}
	C.S = {}
	C.settings_load()
	C.symbols_load()
	C.models_load()
}

near :: proc(a, b, rel: f64) -> bool {
	return abs(a - b) <= rel * max(abs(a), abs(b), 1e-15)
}

@(test)
numbers :: proc(t: ^testing.T) {
	cases := [?]struct {
		s: string,
		v: f64,
	}{
		{"4.7u", 4.7e-6}, {"1k", 1e3}, {"1meg", 1e6}, {"1Meg", 1e6}, {"2M", 2e-3}, {"10m", 10e-3}, {"33n", 33e-9},
		{"1e-3", 1e-3}, {"100p", 100e-12}, {"2.2uF", 2.2e-6},
	}
	for c in cases {
		v, ok := C.parse_eng(c.s)
		testing.expectf(t, ok && near(v, c.v, 1e-12), "parse_eng(%q) = %v %v, want %v", c.s, v, ok, c.v)
	}
	testing.expect_value(t, C.fmt_eng(4.7e-6, "H"), "4.7 µH")
	testing.expect_value(t, C.fmt_eng(-1500, "dB"), "-1500 dB") // no prefix on dB
	testing.expect_value(t, C.fmt_eng(0.5, "V"), "500 mV")
	// below the smallest prefix: as many digits as elsewhere
	testing.expect_value(t, C.fmt_eng(1.6021766e-19, "C"), "0.1602 aC")
	testing.expect_value(t, C.fmt_eng(-1.23456e-21, "V"), "-0.001235 aV")
	testing.expect_value(t, C.fmt_eng(0.99999e-18, "V"), "1 aV")
	testing.expect_value(t, C.fmt_eng(1.23456e-18, "V"), "1.235 aV")
}

@(test)
edn_round_trip :: proc(t: ^testing.T) {
	setup()
	text, _ := C.read_text("examples/rc_lowpass.edn")
	s, err := C.sch_from_edn(text)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(s.comps), 4)
	testing.expect_value(t, len(s.wires), 8)
	out := C.sch_to_edn(&s)
	s2, err2 := C.sch_from_edn(out)
	testing.expect_value(t, err2, "")
	testing.expect_value(t, C.sch_to_edn(&s2), out)
	testing.expect_value(t, s2.comps[0].value, "PULSE(0 1 0 1n 1n 5u 10u) AC 1")
}

// A resistor at (0,0): pins at (16,16) and (16,96).
one_resistor :: proc() -> C.Schematic {
	s: C.Schematic
	append(&s.comps, C.Comp{sym = "res", ref = "R1", value = "1k"})
	return s
}

@(test)
wire_through_part :: proc(t: ^testing.T) {
	setup()
	s := one_resistor()
	// a wire drawn straight through the resistor connects only at its pins
	C.add_wire(&s, {16, -32}, {16, 160}, true)
	testing.expect_value(t, len(s.wires), 2)
	ni := C.nets_build(&s)
	testing.expect(t, ni.pin_net[0][0] != ni.pin_net[0][1], "the resistor must not be shorted")
	// without cut-through it is one wire touching both pins: shorted
	s2 := one_resistor()
	C.add_wire(&s2, {16, -32}, {16, 160}, false)
	ni2 := C.nets_build(&s2)
	testing.expect_value(t, ni2.pin_net[0][0], ni2.pin_net[0][1])
}

@(test)
wire_connectivity :: proc(t: ^testing.T) {
	setup()
	s: C.Schematic
	// a cross: no connection
	append(&s.wires, C.Wire{a = {0, 0}, b = {64, 0}}, C.Wire{a = {32, -32}, b = {32, 32}})
	ni := C.nets_build(&s)
	testing.expect(t, ni.wire_net[0] != ni.wire_net[1], "crossing wires must not connect")
	testing.expect_value(t, len(ni.junctions), 0)
	// a T: connected, with a junction dot
	s2: C.Schematic
	append(&s2.wires, C.Wire{a = {0, 0}, b = {64, 0}}, C.Wire{a = {32, 0}, b = {32, 32}})
	ni2 := C.nets_build(&s2)
	testing.expect_value(t, ni2.wire_net[0], ni2.wire_net[1])
	testing.expect_value(t, len(ni2.junctions), 1)
	// labels with the same name join nets
	s3: C.Schematic
	append(&s3.wires, C.Wire{a = {0, 0}, b = {32, 0}}, C.Wire{a = {100, 0}, b = {132, 0}})
	append(&s3.flags, C.Flag{name = "x", pos = {0, 0}}, C.Flag{name = "x", pos = {132, 0}})
	ni3 := C.nets_build(&s3)
	testing.expect_value(t, ni3.wire_net[0], ni3.wire_net[1])
	testing.expect_value(t, ni3.names[ni3.wire_net[0]], "x")
}

@(test)
merge_collinear :: proc(t: ^testing.T) {
	setup()
	s: C.Schematic
	C.add_wire(&s, {0, 0}, {32, 0}, true)
	C.add_wire(&s, {32, 0}, {64, 0}, true)
	C.wires_cleanup(&s)
	testing.expect_value(t, len(s.wires), 1)
}

@(test)
netlists :: proc(t: ^testing.T) {
	setup()
	text, _ := C.read_text("examples/rc_lowpass.edn")
	s, _ := C.sch_from_edn(text)
	ng := C.simulator_def("ngspice")
	testing.expect(t, ng != nil)
	nl := C.netlist_build(&s, ng, "rc")
	testing.expect_value(t, len(nl.errors), 0)
	testing.expect(t, strings.contains(nl.text, "R1 out N001 1k"), nl.text)
	testing.expect(t, strings.contains(nl.text, ".subckt 1N4148 A K"), nl.text)
	testing.expect(t, strings.contains(nl.text, ".tran 20n 20u"), nl.text) // one-argument .tran gets a step
	vc := C.simulator_def("vacask")
	testing.expect(t, vc != nil)
	nv := C.netlist_build(&s, vc, "rc")
	testing.expect_value(t, len(nv.errors), 0)
	testing.expect(t, strings.contains(nv.text, "load \"spice/diode.osdi\""), nv.text)
	testing.expect(t, strings.contains(nv.text, "m_1n4148"), nv.text) // never read as 1n
	testing.expect(t, strings.contains(nv.text, "analysis tran1 tran"), nv.text)
	// the voltage-controlled switch: an S line and an SW model; for VACASK the embedded Verilog-A
	st, _ := C.read_text("examples/switch.edn")
	sw, _ := C.sch_from_edn(st)
	ns := C.netlist_build(&sw, ng, "sw")
	testing.expect_value(t, len(ns.errors), 0)
	testing.expect(t, strings.contains(ns.text, "S1 out 0 ctl 0 SW"), ns.text)
	testing.expect(t, strings.contains(ns.text, ".model SW SW("), ns.text)
	nsv := C.netlist_build(&sw, vc, "sw")
	testing.expect_value(t, len(nsv.errors), 0)
	testing.expect(t, strings.contains(nsv.text, "load \"vspice_vsw.va\""), nsv.text)
	testing.expect(t, strings.contains(nsv.text, "model sw vspice_vsw ron=1 roff=1000000 vt=0.5 vh=0"), nsv.text)
	testing.expect(t, strings.contains(nsv.text, "embed \"vspice_vsw.va\" <<<FILE"), nsv.text)
	testing.expect(t, strings.contains(nsv.text, "s1 (s1_p s1_n s1_cp s1_cn) sw"), nsv.text)
	// no ground: an error
	s2 := one_resistor()
	nl2 := C.netlist_build(&s2, ng, "x")
	testing.expect(t, len(nl2.errors) > 0)
}

RAW_ASCII :: `Title: test
Date: today
Plotname: Transient Analysis
Flags: real
No. Variables: 3
No. Points: 3
Variables:
	0	time	time
	1	v(out)	voltage
	2	i(v1)	current
Values:
 0	0
	1
	-0.001
 1	1e-3
	2
	-0.002
 2	2e-3
	3
	-0.003
`

@(test)
raw_and_expressions :: proc(t: ^testing.T) {
	setup()
	plots, err := C.raw_parse(transmute([]u8)string(RAW_ASCII), "test.raw")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(plots), 1)
	p := &plots[0]
	testing.expect_value(t, p.npoints, 3)
	testing.expect_value(t, C.plot_kind(p), "tran")
	ng := C.simulator_def("ngspice")
	r := C.expr_eval("V(out)*2+1", p, nil, ng, {})
	testing.expect_value(t, r.err, "")
	testing.expect(t, near(r.re[2], 7, 1e-12))
	// log10 is the logarithm to the base 10, of 1000 and of each point
	rl := C.expr_eval("log10(1000) + 0*V(out)", p, nil, ng, {})
	testing.expect(t, len(rl.err) == 0 && near(rl.re[0], 3, 1e-12), "log10(1000)")
	r2 := C.expr_eval("V(out)*I(V1)", p, nil, ng, {})
	testing.expect_value(t, r2.err, "")
	testing.expect_value(t, r2.unit, "W")
	testing.expect(t, near(r2.re[1], -0.004, 1e-12))
	r3 := C.expr_eval("V(nope)", p, nil, ng, {})
	testing.expect(t, len(r3.err) > 0)
	_ = math.PI
}

ASC :: `Version 4
SHEET 1 880 680
WIRE 128 96 32 96
WIRE 32 160 32 96
FLAG 32 240 0
FLAG 128 96 out
SYMBOL voltage 32 144 R0
SYMATTR InstName V1
SYMATTR Value 5
SYMBOL res 112 80 R0
SYMATTR InstName R1
SYMATTR Value 10k
TEXT 0 300 Left 2 !.op
`

@(test)
ltspice_import :: proc(t: ^testing.T) {
	setup()
	s, warnings, err := C.asc_import(transmute([]u8)string(ASC))
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(warnings), 0)
	testing.expect_value(t, len(s.comps), 2)
	testing.expect_value(t, len(s.wires), 2)
	testing.expect_value(t, len(s.flags), 2)
	testing.expect_value(t, s.comps[1].value, "10k")
	testing.expect_value(t, len(s.texts), 1)
	testing.expect(t, s.texts[0].directive)
}

// An AC-only source: LTspice writes Value "" (empty) after Value2 AC 1, or before it; a
// waveform's Value keeps its Value2 behind it.
ASC_AC :: `Version 4
SHEET 1 880 680
SYMBOL voltage 0 0 R0
SYMATTR Value2 AC 1
SYMATTR InstName V1
SYMATTR Value ""
SYMBOL voltage 200 0 R0
SYMATTR InstName V2
SYMATTR Value ""
SYMATTR Value2 AC 1
SYMBOL voltage 400 0 R0
SYMATTR InstName V3
SYMATTR Value SINE(0 1 1k)
SYMATTR Value2 AC 1
`

@(test)
ltspice_import_ac_only :: proc(t: ^testing.T) {
	setup()
	s, _, err := C.asc_import(transmute([]u8)string(ASC_AC))
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(s.comps), 3)
	testing.expect_value(t, s.comps[0].value, "AC 1")
	testing.expect_value(t, s.comps[1].value, "AC 1")
	testing.expect_value(t, s.comps[2].value, "SINE(0 1 1k) AC 1")
}

// An LTspice symbol Vspice does not have (a chip) is kept as a placeholder under its name (one
// "\\" for LTspice's two): the netlist refuses to run it, also once saved; its "? name" label
// can be clicked (selected, moved, deleted).
ASC_UNKNOWN :: `Version 4
SHEET 1 880 680
SYMBOL res 112 80 R0
SYMATTR InstName R1
SYMATTR Value 10k
SYMBOL PowerProducts\\LT8648S 256 256 R0
SYMATTR InstName U1
TEXT 0 300 Left 2 !.op
`

@(test)
ltspice_import_unknown_symbol :: proc(t: ^testing.T) {
	setup()
	s, warnings, err := C.asc_import(transmute([]u8)string(ASC_UNKNOWN))
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(s.comps), 2)
	testing.expect_value(t, s.comps[1].sym, "PowerProducts\\LT8648S")
	testing.expect_value(t, s.comps[1].ref, "U1")
	testing.expect_value(t, len(warnings), 1)
	d := C.Doc{sch = s}
	v := C.View{z = 1}
	hit := C.sch_hit(&d, v, {256 + 30, 256 + 6})
	testing.expect_value(t, hit.kind, C.Hit_Kind.Comp)
	testing.expect_value(t, hit.idx, 1)
}

// LTspice orientations: Rn turns clockwise; Mn turns and then mirrors x. pnp and pmos have
// LTspice's npn / nmos pinout (collector / drain at the top). Pins land where LTspice has them,
// and the orientation survives saving.
ASC_ORIENT :: `Version 4
SHEET 1 880 680
SYMBOL res 0 0 M90
SYMBOL pnp 0 0 R0
SYMBOL pmos 256 224 M270
SYMBOL npn 0 0 M270
`

@(test)
ltspice_import_orientation :: proc(t: ^testing.T) {
	setup()
	s, _, err := C.asc_import(transmute([]u8)string(ASC_ORIENT))
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(s.comps), 4)
	pin :: proc(c: ^C.Comp, name: string) -> C.P {
		sym := C.symbol_find(c.sym)
		for p, i in sym.pins do if p.name == name do return C.comp_pin(c, sym, i)
		return {-1, -1}
	}
	check :: proc(t: ^testing.T, s: ^C.Schematic, k: int, name: string, want: C.P) {
		got := pin(&s.comps[k], name)
		testing.expectf(t, got == want, "%s pin %s: %v, want %v", s.comps[k].sym, name, got, want)
	}
	check(t, &s, 0, "A", {16, 16})
	check(t, &s, 0, "B", {96, 16})
	check(t, &s, 1, "C", {64, 0})
	check(t, &s, 1, "B", {0, 48})
	check(t, &s, 1, "E", {64, 96})
	check(t, &s, 2, "D", {256, 176})
	check(t, &s, 2, "G", {176, 224})
	check(t, &s, 2, "S", {160, 176})
	check(t, &s, 3, "C", {0, -64}) // npn M270: (x, y) → (-y, -x)
	check(t, &s, 3, "B", {-48, 0})
	check(t, &s, 3, "E", {-96, -64})
	back, berr := C.sch_from_edn(C.sch_to_edn(&s))
	testing.expect_value(t, berr, "")
	for c, i in s.comps {
		testing.expectf(t, back.comps[i].rot == c.rot && back.comps[i].mirror == c.mirror && back.comps[i].pos == c.pos,
			"%s orientation changes when saved: rot %d → %d", c.sym, c.rot, back.comps[i].rot)
	}
}

// Every built-in symbol written out by the symbol editor reads back the same.
@(test)
symbol_edn_round_trip :: proc(t: ^testing.T) {
	setup()
	for &s in C.symbols {
		text := C.symbol_to_edn(&s)
		m, err := C.edn_parse(text, context.temp_allocator)
		testing.expectf(t, len(err) == 0, "%s: %s", s.name, err)
		s2, ok := C.symbol_from_edn(m, "test", s.name)
		testing.expectf(t, ok, "%s does not read back", s.name)
		testing.expectf(
			t, C.symbol_to_edn(&s2) == text, "%s changes when written again:\n%s\n%s", s.name, text,
			C.symbol_to_edn(&s2),
		)
		testing.expectf(
			t, len(s2.pins) == len(s.pins) && len(s2.gfx) == len(s.gfx), "%s: pins or graphics lost", s.name,
		)
	}
}

// FFT of unevenly spaced transient points (ported from zapped): a sine reads its amplitude
// in both windows; a ±1 square wave has odd harmonics 4/(πk) and no even ones.
@(test)
fft_spectrum_exact :: proc(t: ^testing.T) {
	f0: f64 = 100e3
	n := 3001
	ts := make([]f64, n)
	ys := make([]f64, n)
	sq := make([]f64, n)
	defer {delete(ts); delete(ys); delete(sq)}
	T := 10 / f0
	for i in 0 ..< n {
		// uneven spacing, as a simulator's time steps
		x := f64(i) / f64(n - 1)
		ts[i] = T * (x + 0.002 * math.sin(37 * x))
	}
	for i in 0 ..< n {
		ys[i] = 0.5 + 2 * math.sin(2 * math.PI * 3 * f0 * ts[i])
		ph := math.mod(ts[i] * f0, 1)
		sq[i] = 1 if ph < 0.5 else -1
	}
	for name, win in C.FFT_WINDOWS {
		sp, ok := C.spectrum_of(ts, ys, 0, T, win)
		testing.expect(t, ok, "spectrum")
		k := int(math.round(3 * f0 / sp.df))
		testing.expectf(t, abs(sp.amp[k] - 2) < 0.01, "%s: amplitude %v (want 2)", name, sp.amp[k])
		testing.expectf(t, abs(sp.amp[0] - 0.5) < 0.01, "%s: DC %v (want 0.5)", name, sp.amp[0])
		delete(sp.f)
		delete(sp.amp)
	}
	sp, ok := C.spectrum_of(ts, sq, 0, T, C.fft_window_index("rectangular"))
	testing.expect(t, ok, "square")
	defer {delete(sp.f); delete(sp.amp)}
	for h in 1 ..= 7 {
		a := sp.amp[int(math.round(f64(h) * f0 / sp.df))]
		want := 4 / (math.PI * f64(h)) if h % 2 == 1 else 0
		testing.expectf(t, abs(a - want) < 0.01, "harmonic %d: %v (want %v)", h, a, want)
	}
}

// A spectrum pane is saved with the schematic and read back with its settings.
@(test)
fft_pane_setup_round_trip :: proc(t: ^testing.T) {
	setup()
	w: C.Wave_View
	C.wave_init(&w)
	defer C.wave_free(&w)
	C.wave_add_trace(&w, "V(out)", false)
	C.wave_add_fft(&w, "V(in)")
	testing.expect(
		t, w.panes[1].fft.window == C.S.w_fft_window && w.panes[1].fft.db == C.S.w_fft_db,
		"new pane ignores settings.edn",
	)
	w.panes[1].fft.window = C.fft_window_index("flat-top")
	w.panes[1].fft.t0, w.panes[1].fft.t1 = 1e-6, 2e-6
	C.wave_add_trace(&w, "V(a)", false) // a probe never lands in the spectrum pane
	testing.expect(t, len(w.panes[1].traces) == 1, "probe went into the spectrum pane")
	text := C.wave_save_setup(&w)
	w2: C.Wave_View
	C.wave_init(&w2)
	defer C.wave_free(&w2)
	C.wave_load_setup(&w2, text)
	testing.expectf(t, len(w2.panes) == 2 && w2.panes[1].fft != nil, "spectrum pane lost: %s", text)
	if len(w2.panes) == 2 && w2.panes[1].fft != nil {
		f := w2.panes[1].fft
		testing.expect(
			t, f.window == C.fft_window_index("flat-top") && f.db && f.ax.log_x && f.t0 == 1e-6 && f.t1 == 2e-6,
			"spectrum settings lost",
		)
	}
	testing.expectf(
		t, C.wave_save_setup(&w2) == text, "setup changes when saved again:\n%s\n%s", text, C.wave_save_setup(&w2),
	)
}

// Loading the library again (after a model import) frees the old entries and reads the same
// ones: a vendor-style subcircuit keeps its pin names, a .model card its type.
@(test)
library_reload :: proc(t: ^testing.T) {
	setup()
	lib := `* PIN_ORDER C A
.SUBCKT ZD 1 2
D1 2 1 DZ
.MODEL DZ D(BV=5.1)
.ENDS
.MODEL QX NPN(BF=100)
`
	for _ in 0 ..< 3 {
		C.models_load()
		C.parse_lib(lib, .Library, "test.lib")
		zd := C.lib_find("zd")
		testing.expect(t, zd != nil && zd.subckt && zd.origin == .Library && zd.file == "test.lib")
		if zd != nil {
			testing.expectf(t, len(zd.pins) == 2 && zd.pins[0] == "K" && zd.pins[1] == "A", "ZD pins %v", zd.pins)
		}
		qx := C.lib_find("qx")
		testing.expect(t, qx != nil && !qx.subckt && qx.model_type == "NPN")
		d := C.lib_find("1n4148")
		testing.expect(t, d != nil && d.origin == .Builtin)
	}
}

// A library file's building blocks are its own: a block named as one of Vspice's models
// (TPS3703A4330-Q1_trans.lib's AND2) is found from that file's cards alone, not for a part's
// value, a directive or another file's card; a block nothing calls is not found at all. A
// schematic's copy of one goes the same way, and the next save drops it when nothing uses it.
@(test)
library_blocks_stay_in_their_file :: proc(t: ^testing.T) {
	setup()
	C.models_load()
	defer C.models_load()
	lib := ".SUBCKT TPSX A Y\nX1 A A Y AND2\n.ENDS\n.SUBCKT AND2 A B Y\nR1 A Y 1\n.ENDS\n.SUBCKT NOR9 A Y\nR1 A Y 1\n" +
		".ENDS\n"
	C.parse_lib(lib, .Library, "/x/TPSX.lib")
	tpsx := C.lib_find("tpsx")
	testing.expect(t, tpsx != nil && tpsx.origin == .Library, "the part is found by its name")
	and2 := C.lib_find("and2")
	testing.expect(t, and2 != nil && and2.origin == .Builtin, "a part's and2 is Vspice's gate")
	testing.expect(t, C.lib_find("nor9") == nil, "a block nothing calls is no part")
	own := C.model_lookup("AND2", nil, tpsx.file)
	testing.expect(
		t, own != nil && own.origin == .Library && own.file == "/x/TPSX.lib", "the file's part finds its own AND2",
	)
	// the copies a schematic saved: its own AND2 for TPSX, the gate's and2 from the library
	s: C.Schematic
	defer C.embedded_free(&s)
	append(&s.embedded, C.Embedded_Model{
		name = strings.clone("and2"), from = strings.clone("TPSX.lib"),
		text = strings.clone(".SUBCKT AND2 A B Y\nR1 A Y 1\n.ENDS"),
	})
	append(&s.embedded, C.Embedded_Model{
		name = strings.clone("tpsx"), from = strings.clone("TPSX.lib"),
		text = strings.clone(".SUBCKT TPSX A Y\nX1 A A Y AND2\n.ENDS"),
	})
	local := C.sch_models(&s, nil, {})
	g := C.model_lookup("and2", local)
	testing.expect(t, g != nil && g.origin == .Builtin, "a copy of the block is not the gate")
	c := C.model_lookup("and2", local, tpsx.file)
	testing.expect(t, c != nil && c.origin == .Embedded, "the file's part takes the copy")
	append(&s.comps, C.Comp{value = strings.clone("and2")})
	C.sch_embed(&s, "")
	for e in s.embedded do testing.expectf(t, e.from != "TPSX.lib", "after a save, still the block's copy: %v", e)
	testing.expectf(
		t, len(s.embedded) > 0 && s.embedded[0].name == "and2" && s.embedded[0].from == "Vspice built-in",
		"after a save: %v", s.embedded,
	)
}

// The built-in models of real parts (models/parts) are subcircuits: found by name, their kind and
// ratings known, and a SPICE line that uses one as a device ("D9 a 0 1N4148") calls it, without
// the node it has no pin for (a MOSFET's bulk). A model of the schematic's own keeps the line.
@(test)
builtin_parts :: proc(t: ^testing.T) {
	setup()
	C.models_load()
	m := C.lib_find("2n7002")
	testing.expect(t, m != nil && m.origin == .Builtin && m.subckt && len(m.ports) == 3, "2N7002: built in, 3 pins")
	s: C.Schematic
	defer C.sch_free(&s)
	append(&s.texts, C.Text{directive = true, text = strings.clone(
		"D9 a 0 1N4148\nD7 a 0 1N4148 3\nM9 a g 0 0 2N7002 M=2\nD8 a 0 DX\n.model DX D(IS=1n)\n" +
		".subckt own a k\nD1 a k 1N4148\n.ends\n" +
		"X1 a 0 own\n.op",
	)})
	nl := C.netlist_build(&s, C.simulator_def("ngspice"), "parts")
	for l in ([]string{
		"\nXD9 a 0 1N4148\n", "\nXD7 a 0 1N4148 M=3\n", "\nXM9 a g 0 2N7002 M=2\n", "\nD8 a 0 DX\n",
		"\nXD1 a k 1N4148\n", "\n.subckt 1N4148 A K", "\n.subckt 2N7002 D G S",
	}) {
		testing.expectf(t, strings.contains(nl.text, l), "no %q in\n%s", l, nl.text)
	}
}

// A library's model of a name Vspice's models have too (Diodes' subcircuit IRF9540 beside the
// built-in PMOS IRF9540) never takes the name: a part has the library's when it names that
// library (Comp.lib, picked in the model table), and both run in one netlist. A P-channel
// part's pin currents (ngspice gives them out of the pin, Vspice into it) are turned round
// by the model the part runs: the PMOS, not the subcircuit, whose currents need no turning.
@(test)
library_models_picked :: proc(t: ^testing.T) {
	setup()
	LIB :: "unit_Diodes_MOSFETs.lib"
	dir := C.user_models_dir()
	os.make_directory_all(dir)
	file := C.path_join(dir, LIB)
	_ = os.write_entire_file(file, transmute([]u8)string(".SUBCKT IRF9540 D G S\nR1 D S 1\n.ENDS\n"))
	C.models_load()
	defer C.models_load()
	defer os.remove(file)
	b := C.lib_find("irf9540")
	testing.expect(t, b != nil && b.origin == .Builtin, "the name finds the built-in model")
	l := C.lib_find_in("IRF9540", LIB)
	testing.expect(t, l != nil && l.subckt, "the library's IRF9540 is there too")
	edn := `{:vspice-schematic 1 :components [{:symbol "pmos" :ref "M1" :value "IRF9540" :at [0 0]}
		{:symbol "pmos" :ref "M2" :value "IRF9540" :lib "unit_Diodes_MOSFETs.lib" :at [200 0]}]}`
	s, _ := C.sch_from_edn(edn)
	defer C.sch_free(&s)
	testing.expect(t, C.p_channel_part(&s, nil, "M1"), "M1: the built-in PMOS, a P-channel part")
	testing.expect(t, !C.p_channel_part(&s, nil, "M2"), "M2: the library's subcircuit, no turning")
	ng := C.simulator_def("ngspice")
	nl := C.netlist_build(&s, ng, "pick")
	low := strings.to_lower(nl.text, context.temp_allocator)
	testing.expectf(
		t, strings.contains(low, "\n.model irf9540 vdmos(pchan"), "the built-in model, by its name:\n%s", nl.text,
	)
	testing.expectf(
		t, strings.contains(low, "\n.subckt unit_diodes_mosfets__irf9540 d g s"),
		"the library's, named after the file:\n%s", nl.text,
	)
	testing.expectf(t, strings.contains(low, " unit_diodes_mosfets__irf9540\n"), "M2 calls it:\n%s", nl.text)

	// saved: a copy for each, the library's for the parts that name it
	C.sch_embed(&s, "")
	pinned, builtin := false, false
	for e in s.embedded {
		if e.name == "irf9540" && e.from == LIB do pinned = e.pinned
		if e.name == "irf9540" && e.from == C.FROM_BUILTIN do builtin = !e.pinned
	}
	testing.expectf(t, pinned && builtin, "the copies: %v", s.embedded)
	s2, _ := C.sch_from_edn(C.sch_to_edn(&s))
	defer C.sch_free(&s2)
	testing.expect_value(t, s2.comps[1].lib, LIB)
	// elsewhere, without the file: the copy
	os.remove(file)
	C.models_load()
	testing.expect(t, !C.p_channel_part(&s2, nil, "M2"), "the saved copy of the library's subcircuit")
	nl2 := C.netlist_build(&s2, ng, "pick")
	testing.expectf(
		t,
		strings.contains(
			strings.to_lower(nl2.text, context.temp_allocator), "\n.subckt unit_diodes_mosfets__irf9540 d g s",
		),
		"the copy runs:\n%s", nl2.text,
	)
	// nor that: an error, never the built-in in its place
	C.embedded_free(&s2)
	nl3 := C.netlist_build(&s2, ng, "pick")
	found := false
	for e in nl3.errors {
		if strings.contains(e, "M2: model IRF9540 of unit_Diodes_MOSFETs.lib not found") do found = true
	}
	testing.expectf(t, found, "M2's model missing: %v", nl3.errors)
	// a value of another name typed: no longer the library's
	C.comp_set_value(&s2.comps[1], "BSS138")
	testing.expect_value(t, s2.comps[1].lib, "")

	// a schematic saved before parts named their library keeps the copy it ran with
	s3: C.Schematic
	defer C.embedded_free(&s3)
	append(&s3.comps, C.Comp{ref = strings.clone("M3"), value = strings.clone("IRF9540")})
	append(&s3.embedded, C.Embedded_Model{
		name = strings.clone("irf9540"), from = strings.clone(LIB),
		text = strings.clone(".SUBCKT IRF9540 D G S\nR1 D S 1\n.ENDS"),
	})
	testing.expect(t, !C.p_channel_part(&s3, nil, "M3"), "its saved subcircuit")
}

// Every item of the menu bar's menus does something: an action Vspice has, its own proc, or a
// submenu. A line is all a "-" item is.
@(test)
menus_do_something :: proc(t: ^testing.T) {
	setup()
	C.themes_load() // (View › Theme lists them)
	C.shortcuts_load()
	C.app.docs = {}
	append(&C.app.docs, C.doc_new())
	C.app.cur = 0
	known := make(map[string]bool, context.temp_allocator)
	for a in C.actions do known[a.name] = true // ACTION_INFO's and a place/<symbol> for each symbol
	check :: proc(t: ^testing.T, m: string, entries: []C.Menu_Entry, known: map[string]bool) {
		testing.expectf(t, len(entries) > 0, "menu %s is empty", m)
		for e in entries {
			n := int(len(e.action) > 0) + int(e.pick != nil) + int(e.sub != nil)
			if e.sub != nil do check(t, e.item, e.sub, known)
			if strings.has_prefix(e.item, "~") && n == 0 do continue // (a heading, or an empty list's)
			if e.item == "-" {
				testing.expectf(t, n == 0, "%s: a line that does something", m)
				continue
			}
			testing.expectf(t, n == 1, "%s › %q does %d things", m, e.item, n)
			if len(e.action) > 0 {
				testing.expectf(t, known[e.action], "%s › %q runs %q, not an action", m, e.item, e.action)
			}
		}
	}
	for m in C.MENUS do check(t, m, C.menu_entries(m), known)
	// the schematic's right-click menus
	s := &C.doc().sch
	append(&s.comps, C.Comp{sym = strings.clone("res"), ref = strings.clone("R1")})
	append(&s.wires, C.Wire{b = {32, 0}})
	append(&s.flags, C.Flag{name = strings.clone("out")})
	append(&s.texts, C.Text{text = strings.clone(".op"), directive = true})
	for k in C.Hit_Kind {
		check(t, fmt.tprintf("right-click on %v", k), C.context_entries(C.doc(), {kind = k}, {}), known)
	}
	// they show the keys the actions have, also when shortcuts.edn gives others
	a := C.action_find("edit/rotate")
	clear(&a.keys)
	c, ok := C.parse_chord("Alt+Q")
	testing.expect(t, ok, "a key")
	append(&a.keys, c)
	e, found := C.menu_find(C.context_entries(C.doc(), {kind = .Comp}, {}), "Rotate")
	testing.expect(t, found && strings.has_suffix(e.item, "\tAlt+Q"), e.item)
}

// The Symbols menu: what is about the selected part is greyed out ("~") unless one part is
// selected, and opening its schematic unless it is a block.
@(test)
symbols_menu_selection :: proc(t: ^testing.T) {
	setup()
	C.shortcuts_load()
	C.app.docs = {}
	d := C.doc_new()
	enabled :: proc(action: string) -> bool {
		for e in C.menu_entries("Symbols") do if e.action == action do return !strings.has_prefix(e.item, "~")
		return false
	}
	append(&d.sch.comps, C.Comp{sym = strings.clone("res"), ref = strings.clone("R1")})
	append(&d.sch.comps, C.Comp{sym = strings.clone("res"), ref = strings.clone("R2")})
	testing.expect(t, enabled("symbol/new") && enabled("file/create-symbol") && enabled("lua/new"), "making symbols")
	testing.expect(t, !enabled("symbol/edit"), "no part selected")
	d.sch.comps[1].sel = true
	testing.expect_value(t, C.sch_selected_part(&d.sch), 1)
	testing.expect(t, enabled("symbol/edit"), "one part selected")
	testing.expect(t, !enabled("symbol/open-schematic"), "a resistor is no block")
	testing.expect(t, !enabled("view/parent-schematic"), "in no block")
	d.sch.comps[0].sel = true
	testing.expect(t, !enabled("symbol/edit"), "two parts selected")
}

// The :defs of the symbols a schematic uses go into the netlist in the order the parts use
// them, the same every time.
@(test)
symbol_defs_order :: proc(t: ^testing.T) {
	setup()
	names := []string{"d1", "d2", "d3", "d4", "d5", "d6", "d7", "d8"}
	for n in names {
		// (no fmt: it reads { as the start of an argument)
		text := C.tcat(
			`{:name "`, n, `" :like "res" :defs "* defs `, n,
			`" :vacask {:line "{ref} ({A} {B}) vspice_r r={value}" :load ["spice/resistor.osdi"] ` +
			`:models ["model vspice_r sp_resistor"] :defs "// defs `,
			n, `"}}`,
		)
		m, perr := C.edn_parse(text)
		testing.expectf(t, perr == "", "%s: %s", text, perr)
		sym, ok := C.symbol_from_edn(m, "test", "test")
		testing.expectf(t, ok, "symbol %s: %v", n, C.config_errors)
		C.symbol_add(sym)
	}
	// placed in the order d8, d7 … d1
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{:vspice-schematic 1 :components [`)
	for k in 0 ..< len(names) {
		n := names[len(names) - 1 - k]
		strings.write_string(
			&b, C.tcat(`{:symbol "`, n, `" :ref "R`, C.itoa(k + 1), `" :value "1k" :at [`, C.itoa(k * 128), ` 0]}`),
		)
	}
	// R1.A on ground
	strings.write_string(&b, `] :flags [{:name "0" :at [16 16]}] :texts [{:at [0 300] :text ".op" :directive true}]}`)
	s, err := C.sch_from_edn(strings.to_string(b))
	testing.expect_value(t, err, "")
	sims := [2][2]string{{"ngspice", "* defs "}, {"vacask", "// defs "}}
	for x in sims {
		nl := C.netlist_build(&s, C.simulator_def(x[0]), "defs")
		testing.expectf(t, len(nl.errors) == 0, "%s: %v", x[0], nl.errors)
		at := -1
		for k in 0 ..< len(names) {
			i := strings.index(nl.text, C.tcat(x[1], names[len(names) - 1 - k]))
			testing.expectf(
				t, i > at, "%s: the defs of %s are not after the one before (%d, %d)\n%s", x[0],
				names[len(names) - 1 - k], i, at, nl.text,
			)
			at = i
		}
	}
}

// A schematic's saved copies against the library here: which differ, and switching one to the
// library's version takes the cards it uses whose copies differ too, and nothing else.
@(test)
embedded_vs_library :: proc(t: ^testing.T) {
	setup()
	lib := ".SUBCKT TSW a b\nD1 a b DX\nR1 a b RY\n.ENDS\n.MODEL DX D(IS=2n)\n.MODEL DOTHER D(IS=5n)\n"
	C.parse_lib(lib, .Library, "new.lib")
	s: C.Schematic
	append(&s.embedded, C.Embedded_Model{
		name = strings.clone("tsw"), from = strings.clone("new.lib"),
		text = strings.clone(".SUBCKT TSW a b\nD1 a b DX\n.ENDS"),
	})
	append(&s.embedded, C.Embedded_Model{
		name = strings.clone("dx"), from = strings.clone("new.lib"), text = strings.clone(".MODEL DX D(IS=1n)"),
	})
	append(&s.embedded, C.Embedded_Model{
		name = strings.clone("dother"), from = strings.clone("new.lib"), text = strings.clone(".MODEL DOTHER D(IS=1n)"),
	})
	append(&s.embedded, C.Embedded_Model{
		name = strings.clone("dsame"), from = strings.clone("mine.lib"), text = strings.clone(".MODEL DSAME D(IS=3n)"),
	})
	defer C.embedded_free(&s)
	differing := C.embedded_differing(&s, C.sch_models(&s, nil, {}), "")
	testing.expectf(
		t,
		len(differing) == 3 && differing[0].name == "tsw" && differing[1].name == "dx" && differing[2].name == "dother",
		"differing = %v", differing,
	)
	switched := C.embedded_use_library(&s, "TSW", "")
	testing.expectf(t, len(switched) == 2 && switched[0] == "tsw" && switched[1] == "dx", "switched = %v", switched)
	// left: dother (another model, not used by TSW) and dsame (not in the library)
	testing.expectf(
		t, len(s.embedded) == 2 && s.embedded[0].name == "dother" && s.embedded[1].name == "dsame", "left = %v",
		s.embedded,
	)
}

// A schematic's saved copies are enough for VACASK: a diode in a saved subcircuit finds the
// saved .model with no library that has it.
@(test)
embedded_only_vacask :: proc(t: ^testing.T) {
	setup()
	text := `{:vspice-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "1" :at [0 0]}]
 :flags [{:name "a" :at [0 16]} {:name "0" :at [0 96]}]
 :texts [{:at [0 200] :text "X1 a 0 TSWQ\n.tran 1u 10u" :directive true}]
 :embedded {:models [{:name "tswq" :from "nowhere.lib" :text ".SUBCKT TSWQ a b\nD1 a b DQX\n.ENDS"}
                     {:name "dqx" :from "nowhere.lib" :text ".MODEL DQX D(IS=1n)"}]}}`
	s, _ := C.sch_from_edn(text)
	defer C.embedded_free(&s)
	nv := C.netlist_build(&s, C.simulator_def("vacask"), "emb")
	testing.expectf(t, len(nv.errors) == 0, "errors: %v", nv.errors)
	testing.expect(t, strings.contains(nv.text, "model dqx sp_diode"), nv.text)
	testing.expect(t, strings.contains(nv.text, "d1 (a b) dqx"), nv.text)
}

// The model catalog: ratings and kinds from a vendor's "*SRC=" line, the file's name or the
// model's own values; the models a subcircuit uses are part of it, not rows of their own.
@(test)
model_catalog :: proc(t: ^testing.T) {
	setup()
	// datasheet units: M is mega here, a is ampere (not SPICE's milli and atto)
	r, x, ok := C.rating_token("250MHz")
	testing.expectf(t, ok && r == .F && near(x, 250e6, 1e-12), "250MHz: %v %v %v", r, x, ok)
	r, x, ok = C.rating_token("0.115A")
	testing.expectf(t, ok && r == .I && near(x, 0.115, 1e-12), "0.115A: %v %v %v", r, x, ok)
	r, x, ok = C.rating_token("3.20ohms")
	testing.expectf(t, ok && r == .R && near(x, 3.2, 1e-12), "3.20ohms: %v %v %v", r, x, ok)
	_, _, ok = C.rating_token("<=10V")
	testing.expect(t, !ok, "<=10V is a category, not a rating")
	for c in ([?]struct{s: string, r: C.Rating, v: f64}{
		{"200 mA", .I, 0.2}, {"1.5A", .I, 1.5}, {"77mΩ", .R, 0.077}, {"4 ns", .T, 4e-9}, {"1 kV", .V, 1000},
		{"250M", .F, 250e6},
	}) {
		v, vok := C.rating_parse(c.s, c.r)
		testing.expectf(t, vok && near(v, c.v, 1e-12), "rating_parse(%q) = %v %v, want %v", c.s, v, vok, c.v)
	}
	lib := `*SRC=AZ23C10;DI_AZ23C10;Diodes;Zener <=10V; 10.0V  0.300W   Diodes Inc. Per node.
.MODEL DI_AZ23C10 D(IS=1n BV=9.9)
*SRC=1N4001G;DI_1N4001G;Diodes;Si;  50.0V  1.00A  2.00us   Diodes Inc. Glass Passivated Rectifier
.MODEL DI_1N4001G D(IS=65p BV=50)
.MODEL BZXPLAIN D(IS=1n BV=5.1)
.SUBCKT ZWRAP A K
D1 A K DINNER
.ENDS
.MODEL DINNER D(IS=1n BV=7)
.SUBCKT TLREG A K R
D1 A K DINNER
E1 x 0 R A 1
G1 K A x 0 1
.ENDS
.SUBCKT DUALD A1 A2 K
D1 A1 K DINNER
D2 A2 K DINNER
.ENDS
`
	C.parse_lib(lib, .Library, "/x/Diodes_Zeners.lib")
	C.models_gen += 1
	row :: proc(name: string) -> ^C.Catalog_Row {
		for &r in C.catalog_rows() do if r.key == name do return &r
		return nil
	}
	az := row("di_az23c10")
	testing.expectf(
		t,
		az != nil && az.kind == "Zener" && near(az.rating[.V], 10, 1e-12) && near(az.rating[.P], 0.3, 1e-12) &&
		az.desc == "Diodes Inc. Per node.",
		"AZ23C10: %v", az,
	)
	rect := row("di_1n4001g")
	testing.expectf(
		t, rect != nil && rect.kind == "Rectifier" && near(rect.rating[.T], 2e-6, 1e-12) && rect.symbol == "diode",
		"1N4001G: %v", rect,
	)
	// no vendor line: the file's name gives the kind, BV the voltage
	plain := row("bzxplain")
	testing.expectf(
		t, plain != nil && plain.kind == "Zener" && near(plain.rating[.V], 5.1, 1e-12) && plain.symbol == "zener",
		"BZXPLAIN: %v", plain,
	)
	testing.expect(t, row("zwrap") != nil, "the subcircuit is a row")
	testing.expect(t, row("dinner") == nil, "a model only a subcircuit uses is not a row")
	// a shunt regulator built of a diode and controlled sources is a subcircuit, not a diode;
	// a dual diode of three pins is still a diode
	tl := row("tlreg")
	testing.expectf(t, tl != nil && tl.kind == "Subcircuit", "TLREG: %v", tl)
	dual := row("duald")
	testing.expectf(
		t, dual != nil && C.kind_def(dual.kind) != nil && C.kind_def(dual.kind).family == "Diodes", "DUALD: %v", dual,
	)
}

// Subcircuits with transistors in them: a transistor model (also with ESD helpers, transistors in
// parallel, or two in one package) keeps the transistor's kind; an op-amp of an input pair and
// behavioural parts is an op-amp (its numbered ports in PSpice's order, as its circuit shows
// them: opamp_numbered_ports), a chip of subcircuits round a MOSFET a subcircuit.
@(test)
catalog_transistor_subckts :: proc(t: ^testing.T) {
	setup()
	lib := `
.SUBCKT JOPAMP 1 2 3 4 5
C1 11 12 3.5p
EGND 99 0 POLY(2) (3,0) (4,0) 0 .5 .5
GA 6 0 11 12 282.8E-6
ISS 3 10 DC 195.0E-6
J1 11 2 10 JX
J2 12 1 10 JX
RD1 4 11 3.536E3
RD2 4 12 3.536E3
RO1 6 5 150
.MODEL JX PJF(BETA=270u VTO=-1)
.ENDS
.SUBCKT QOPAMP 1 2 3 4 5
GRE1 13 10 (13,10) 6.82E-4
GRE2 14 10 (10,14) 6.83E-4
IEE 3 10 DC 15.67E-6
Q1 11 2 13 QX
Q2 12 1 14 QX
RC1 4 11 5.3k
RC2 4 12 5.3k
GA 6 0 11 12 188.5E-6
RO1 6 5 62
.MODEL QX NPN(BF=100)
.ENDS
.SUBCKT LOADSW VIN VOUT ON GND
M1 VIN G VOUT VOUT NSW
X1 ON GND G DRV
X2 ON GND G DRV
X3 VIN GND G DRV
X4 VIN VOUT GND DRV
X5 ON VOUT GND DRV
.MODEL NSW NMOS(VTO=1 KP=10)
.ENDS
.SUBCKT DRV A B C
R1 A B 1k
R2 B C 1k
.ENDS
.SUBCKT JESD D G S VCH VCL
J1 D G S NJE
X1 D VCH VCL ESDC
X2 G VCH VCL ESDC
X3 S VCH VCL ESDC
.MODEL NJE NJF(BETA=31m VTO=-1)
.ENDS
.SUBCKT ESDC OUT VCH VCL
R1 OUT VCH 1G
R2 OUT VCL 1G
.ENDS
.SUBCKT PARFET D G S
M1 D1 G1 S1 S1 NPF
M2 D1 G1 S1 S1 NPF
RD D D1 1m
RG G G1 1
RS S S1 1m
.MODEL NPF NMOS(VTO=2 KP=50)
.ENDS
.SUBCKT DUALQ C1 B1 E1 C2 B2 E2
Q1 C1 B1 E1 QD
Q2 C2 B2 E2 QD
.MODEL QD PNP(BF=100)
.ENDS
`
	C.parse_lib(lib, .Library, "/x/mixed.lib")
	C.models_gen += 1
	kind :: proc(name: string) -> string {
		for &r in C.catalog_rows() do if r.key == name do return r.kind
		return "(none)"
	}
	for c in ([?][2]string{
		{"jopamp", "Op-amp"}, {"qopamp", "Op-amp"}, {"loadsw", "Subcircuit"}, {"jesd", "N-JFET"},
		{"parfet", "N-MOSFET"}, {"dualq", "PNP"},
	}) {
		testing.expectf(t, kind(c[0]) == c[1], "%s: %s, expected %s", c[0], kind(c[0]), c[1])
	}
}

// PSpice's op-amp macros with numbered ports: their roles from the comment over them, else in
// PSpice's order, and only when the circuit shows them (an input pair at the two inputs, its
// tail and loads at the supplies, the output apart). A comparator is one of its own, its roles
// only from its comment; what a comment says Vspice cannot read, or a circuit that is no op-amp,
// keeps the numbers.
@(test)
opamp_numbered_ports :: proc(t: ^testing.T) {
	setup()
	// a JFET-input macro (TL071's) between "{IN+} {IN-} {VP} {VN} {OUT}" in the ports
	macro :: proc(name, head, ports, inp, inn, vp, vn, out: string) -> string {
		return fmt.tprintf(`%s
.SUBCKT %s %s
C1 11 12 3.5p
EGND 99 0 POLY(2) (%s,0) (%s,0) 0 .5 .5
GA 6 0 11 12 282.8E-6
ISS %s 10 DC 195.0E-6
J1 11 %s 10 JX
J2 12 %s 10 JX
RD1 %s 11 3.536E3
RD2 %s 12 3.536E3
R2 6 9 100k
RO1 9 %s 150
.MODEL JX PJF(BETA=270u VTO=-1)
.ENDS
`, head, name, ports, vp, vn, vp, inn, inp, vn, vn, out)
	}
	pspice_head :: `* CONNECTIONS:   NON-INVERTING INPUT
*                | INVERTING INPUT
*                | | POSITIVE POWER SUPPLY
*                | | | NEGATIVE POWER SUPPLY
*                | | | | OUTPUT
*                | | | | |
* PIN CONFIG: 1 2 3 4 5`
	inv_first :: `* CONNECTIONS:   INVERTING INPUT
*                | NON-INVERTING INPUT
*                | | POSITIVE POWER SUPPLY
*                | | | NEGATIVE POWER SUPPLY
*                | | | | OUTPUT
*                | | | | |`
	lib := strings.concatenate({
		macro("OANOTE", "*", "1 2 3 4 5", "1", "2", "3", "4", "5"),
		macro("OACONN", pspice_head, "1 2 3 4 5", "1", "2", "3", "4", "5"),
		macro("OAINV", inv_first, "1 2 3 4 5", "2", "1", "3", "4", "5"),
		// LMH6642's "PINOUT ORDER -IN +IN VCC VEE OUT": the names, inverting input first
		macro(
			"OAPINOUT", "* PINOUT ORDER -IN +IN VCC VEE OUT\n* PINOUT ORDER  2   3   7   4   6", "2 3 7 4 6", "3", "2",
			"7", "4", "6",
		),
		// a comparator's roles only from its comment
		macro(
			"CMPCONN", C.tcat("* TLC3702 VOLTAGE COMPARATOR MACROMODEL\n", pspice_head), "1 2 3 4 5", "1", "2", "3",
			"4", "5",
		),
		macro("CMPNOTE", "* LOW POWER COMPARATOR", "1 2 3 4 5", "1", "2", "3", "4", "5"),
		// a comment that speaks of the pins in a way Vspice does not read: no guess
		macro("OAUNREAD", "* INPUTS ON 1 AND 2, THE NON-INVERTING ONE SECOND", "1 2 3 4 5", "1", "2", "3", "4", "5"),
		// the "output" on the pair's drain: no op-amp
		macro("NOTOA", "*", "1 2 3 4 5", "1", "2", "3", "4", "11"),
	}, context.temp_allocator)
	C.parse_lib(lib, .Library, "/x/amps.lib")
	C.models_gen += 1
	kind :: proc(name: string) -> string {
		for &r in C.catalog_rows() do if r.key == name do return r.kind
		return "(none)"
	}
	pins :: proc(name: string) -> string {
		e := C.lib_find(name)
		return strings.join(e.pins, " ", context.temp_allocator) if e != nil else "(none)"
	}
	cases := [?][3]string {
		{"oanote", "Op-amp", "In+ In- V+ V- Out"},
		{"oaconn", "Op-amp", "In+ In- V+ V- Out"},
		{"oainv", "Op-amp", "In- In+ V+ V- Out"},
		{"oapinout", "Op-amp", "-IN +IN VCC VEE OUT"},
		{"cmpconn", "Comparator", "In+ In- V+ V- Out"},
		{"cmpnote", "Subcircuit", "1 2 3 4 5"},
		{"oaunread", "Subcircuit", "1 2 3 4 5"},
		{"notoa", "Subcircuit", "1 2 3 4 5"},
	}
	for c in cases {
		testing.expectf(
			t, kind(c[0]) == c[1] && pins(c[0]) == c[2], "%s: %s [%s], expected %s [%s]", c[0], kind(c[0]), pins(c[0]),
			c[1], c[2],
		)
	}
}

@(test)
datasheet_paths :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		target, url := C.datasheet_target("https://example.com/a.pdf", "/s")
		testing.expect(t, url && target == "https://example.com/a.pdf", "a link stays as it is")
		target, url = C.datasheet_target("www.example.com/a.pdf", "/s")
		testing.expect_value(t, target, "https://www.example.com/a.pdf")
		target, url = C.datasheet_target("docs/1n4148.pdf", "/s/proj")
		testing.expect(t, !url && target == "/s/proj/docs/1n4148.pdf", "a relative file is from the schematic's folder")
		target, _ = C.datasheet_target("\"/data/My Sheets/x.pdf\"", "/s")
		testing.expect_value(t, target, "/data/My Sheets/x.pdf")
		target, _ = C.datasheet_target("file:///data/My%20Sheets/x.pdf", "/s")
		testing.expect_value(t, target, "/data/My Sheets/x.pdf")
		target, _ = C.datasheet_target("  ", "/s")
		testing.expect_value(t, target, "")
		// saved: in the schematic's folder or below, relative to it; elsewhere as given
		testing.expect_value(t, C.datasheet_store("/s/proj/docs/a.pdf", "/s/proj"), "docs/a.pdf")
		testing.expect_value(t, C.datasheet_store("/s/proj/docs/a.pdf", "/s/proj/"), "docs/a.pdf")
		testing.expect_value(t, C.datasheet_store("/s/project2/a.pdf", "/s/proj"), "/s/project2/a.pdf")
		testing.expect_value(t, C.datasheet_store("/s/a.pdf", ""), "/s/a.pdf")
		testing.expect_value(t, C.datasheet_store("https://x.org/a.pdf", "/s"), "https://x.org/a.pdf")
	}
	// a part's own datasheet; without one, nothing (no model has one here)
	c := C.Comp{value = "1N4148", attrs = make([dynamic]C.Attr, context.temp_allocator)}
	ds, from_model := C.comp_datasheet(&c)
	testing.expect(t, ds == "" && !from_model, "no datasheet")
	append(&c.attrs, C.Attr{"datasheet", " docs/d.pdf "})
	ds, from_model = C.comp_datasheet(&c)
	testing.expect(t, ds == "docs/d.pdf" && !from_model, "the part's own")
}

// Choose model… of a part lists the models that fit it: the channel of a VDMOS card ("pchan")
// its symbol's (the nmos and pmos symbols both take VDMOS: IRF540, an N-channel one, was
// offered for a P-channel part), and the kind its symbol's (a zener's models on the zener).
@(test)
models_fit_their_symbol :: proc(t: ^testing.T) {
	setup()
	nmos, pmos := C.symbol_find("nmos"), C.symbol_find("pmos")
	n, p := C.lib_find("irf540"), C.lib_find("irf9540")
	testing.expect(t, nmos != nil && pmos != nil && n != nil && p != nil)
	testing.expect(t, C.entry_fits_symbol(n, nmos))
	testing.expect(t, !C.entry_fits_symbol(n, pmos))
	testing.expect(t, C.entry_fits_symbol(p, pmos))
	testing.expect(t, !C.entry_fits_symbol(p, nmos))
	zener, diode, led := C.symbol_find("zener"), C.symbol_find("diode"), C.symbol_find("led")
	testing.expect(t, C.kind_fits_symbol("Zener", zener))
	testing.expect(t, C.kind_fits_symbol("TVS", zener))
	testing.expect(t, !C.kind_fits_symbol("LED", zener))
	testing.expect(t, !C.kind_fits_symbol("Zener", diode))
	testing.expect(t, C.kind_fits_symbol("Switching", diode))
	testing.expect(t, C.kind_fits_symbol("LED", led))
	testing.expect(t, C.kind_fits_symbol("D", zener)) // a model Vspice has not sorted into a kind
}

// .fra: the frequencies, the options and the errors with the correct syntax
@(test)
fra_parse_test :: proc(t: ^testing.T) {
	c, err := C.fra_parse("100 100k")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(c.freqs), 31) // 10 a decade, both ends
	testing.expect(t, abs(c.freqs[30] - 100e3) < 1e-6)
	testing.expect_value(t, c.amp, 10e-3)
	testing.expect_value(t, c.settle, -1.0) // the .tran's stop time
	c, err = C.fra_parse("oct 2 1k 4k amp=5m settle=2m cycles=8 dtmax=10n uic startup")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(c.freqs), 5)
	testing.expect(t, abs(c.freqs[1] - 1414.2135) < 1e-3)
	testing.expect(t, c.amp == 5e-3 && c.settle == 2e-3 && c.cycles == 8 && c.dtmax == 10e-9 && c.uic && c.startup)
	c, err = C.fra_parse("lin 3 1k 3k")
	testing.expect(t, len(err) == 0 && len(c.freqs) == 3 && c.freqs[1] == 2000)
	for bad in ([?]string{
		"", "10k", "100k 100", "dec 10 1k", "1k 10k foo=1", "1k 10k amp=0", "1k 10k dec 10", "dec 1e300 1 1e9",
		"lin 1e12 1 1e9",
	}) {
		_, e := C.fra_parse(bad)
		testing.expectf(t, strings.contains(e, "Correct") || strings.contains(e, "amp="), "%q: %s", bad, e)
	}
}

// The phasor fit: a sine with a DC level, a drift and ripple at a higher frequency
@(test)
fra_phasor_test :: proc(t: ^testing.T) {
	f, n := 1000.0, 4000
	w := 2 * math.PI * f
	ts := make([]f64, n + 1, context.temp_allocator)
	ys := make([]f64, n + 1, context.temp_allocator)
	for i in 0 ..= n {
		x := f64(i) / f64(n) * 8e-3
		ts[i] = x
		ys[i] = 5 + 30 * x + 0.02 * math.cos(w * x - 0.5) + 0.05 * math.sin(2 * math.PI * 97e3 * x)
	}
	X, _, ok := C.fra_phasor(ts, ys, w, 2e-3, 7e-3)
	testing.expect(t, ok)
	testing.expectf(t, abs(abs(X) - 0.02) < 2e-4, "amplitude %v", abs(X))
	ph := math.atan2(imag(X), real(X))
	testing.expectf(t, abs(ph + 0.5) < 0.01, "phase %v", ph)
}

// Crossover, phase and gain margin of an integrator with two poles: T = K / (s (1 + s/p)²)
@(test)
fra_margins_test :: proc(t: ^testing.T) {
	K, p := 2 * math.PI * 1e3, 2 * math.PI * 10e3
	fs := make([dynamic]f64, context.temp_allocator)
	ts := make([dynamic]complex128, context.temp_allocator)
	for k in 0 ..= 300 {
		f := 10 * math.pow(10, f64(k) / 75)
		s := complex(0, 2 * math.PI * f)
		d := complex(1, 0) + s / complex(p, 0)
		append(&fs, f)
		append(&ts, complex(K, 0) / (s * d * d))
	}
	m := C.fra_margins(fs[:], ts[:])
	testing.expect(t, m.has_fc && m.has_gm)
	// |T| = 1 at 990 Hz: 90° + 2·atan(0.099) = 101.3° of lag
	testing.expectf(t, abs(m.fc - 990) < 3, "fc %v", m.fc)
	testing.expectf(t, abs(m.pm - 78.7) < 0.3, "pm %v", m.pm)
	// -180° at p (10 kHz), |T| = 0.1 · 1/2: 26 dB
	testing.expectf(t, abs(m.f180 - 10e3) < 100, "f180 %v", m.f180)
	testing.expectf(t, abs(m.gm - 26.0) < 0.2, "gm %v", m.gm)
}

// Axis ticks: a set spacing, and decades on a logarithmic axis
@(test)
axis_ticks_test :: proc(t: ^testing.T) {
	ts := C.ticks_step(0, 300, 50, 5)
	testing.expect_value(t, len(ts), 7)
	testing.expect(t, ts[0] == 0 && ts[6] == 300)
	testing.expect_value(t, len(C.ticks_step(0, 1, 1e-6, 5)) <= 20, true) // too many: automatic
	p := C.Pane{log_y = true, y0 = 0.01, y1 = 1000}
	yt := C.y_ticks(&p, 8)
	testing.expect_value(t, len(yt), 6) // 10m … 1k
	testing.expect(t, abs(yt[0] - 0.01) < 1e-12 && abs(yt[5] - 1000) < 1e-9)
	p2 := C.Pane{log_y = true, y0 = 1, y1 = 100}
	testing.expect_value(t, len(C.y_ticks(&p2, 8)), 7) // 1 2 5 10 20 50 100
	// on a log axis, 10 is halfway between 1 and 100
	plot := C.Rect{0, 0, 100, 100}
	testing.expect(t, abs(C.y_to_scr(plot, 10, 1, 100, true) - 50) < 1e-3)
	testing.expect(t, abs(C.scr_to_y(plot, 50, 1, 100, true) - 10) < 1e-6)
}

// The axis settings are saved with the waveform setup and read back
@(test)
wave_axes_setup_test :: proc(t: ^testing.T) {
	setup()
	w: C.Wave_View
	C.wave_init(&w)
	append(&w.panes[0].traces, C.Trace{expr = "V(out)"})
	w.panes[0].log_y, w.panes[0].y_step = true, 10
	w.panes[0].y_fixed, w.panes[0].y0, w.panes[0].y1 = true, 0.1, 100
	w.x_scale, w.x_step = 1, 2e-3
	text := C.wave_save_setup(&w)
	testing.expect(t, strings.contains(text, ":log-y true") && strings.contains(text, ":x-scale :linear"), text)
	w2: C.Wave_View
	C.wave_init(&w2)
	C.wave_load_setup(&w2, text)
	testing.expect_value(t, len(w2.panes), 1)
	p := w2.panes[0]
	testing.expect(t, p.log_y && p.y_step == 10 && p.y_fixed && p.y0 == 0.1 && p.y1 == 100)
	testing.expect(t, w2.x_scale == 1 && w2.x_step == 2e-3)
	testing.expect_value(t, len(p.traces), 1)
	// a setup without axis settings (as older files have) still loads
	w3: C.Wave_View
	C.wave_init(&w3)
	C.wave_load_setup(&w3, `{:plot "tran" :panes [["V(out)" "I(R1)"]]}`)
	testing.expect(t, len(w3.panes) == 1 && len(w3.panes[0].traces) == 2 && !w3.panes[0].log_y)
}

// "(" and "=" split SPICE words, but not inside a {} expression
@(test)
replace_parens_braces_test :: proc(t: ^testing.T) {
	f := strings.fields(C.replace_parens("Rint int 0 {Avol/(2*GBW)} k=v"), context.temp_allocator)
	testing.expect_value(t, len(f), 7)
	testing.expect_value(t, f[3], "{Avol/(2*GBW)}")
	testing.expect_value(t, f[5], "=")
	g := strings.fields(C.replace_parens(".model D D(IS=1n)"), context.temp_allocator)
	testing.expect_value(t, len(g), 6)
	// a subcircuit and its parameters, as VACASK reads them
	testing.expect_value(
		t, C.vacask_inst_value("uopamp2 Avol=1Meg GBW = 10Meg", nil), "uopamp2 avol=1000000.0 gbw=10000000.0",
	)
	// subcircuit parameters as reals: VACASK's integers overflow
	testing.expect_value(t, C.vacask_param_value("1Meg"), "1000000.0")
	testing.expect_value(t, C.vacask_param_value("-3"), "-3.0")
	testing.expect_value(t, C.vacask_param_value("2.5"), "2.5")
	testing.expect_value(t, C.vacask_param_value("{a*b}"), "a*b")
	// a model's number past 32 bits as a real (NFS=2.3968e11 read as -838168576 wiped out a
	// MOSFET's subthreshold current); the others as they are
	testing.expect_value(t, C.vacask_value("2.3968e+11"), "239680000000.0")
	testing.expect_value(t, C.vacask_value("-4G"), "-4000000000.0")
	testing.expect_value(t, C.vacask_value("1e9"), "1000000000.0")
	testing.expect_value(t, C.vacask_value("999999999"), "999999999")
	testing.expect_value(t, C.vacask_value("1e-7"), "1e-07")
	// a Windows path keeps its separators (VACASK reads \U as U: the Lua plugin was not found)
	testing.expect_value(
		t, C.vacask_quoted(`C:\Users\me\AppData\Local\vspice\plugins\vspice_lua.osdi`),
		`"C:\\Users\\me\\AppData\\Local\\vspice\\plugins\\vspice_lua.osdi"`,
	)
	testing.expect_value(t, C.vacask_quoted(`a "b"`), `"a \"b\""`)
	testing.expect_value(t, C.vacask_quoted("spice/resistor.osdi"), `"spice/resistor.osdi"`)
	testing.expect_value(t, C.vacask_value("{x*4.4G}"), "x*4400000000.0")
	testing.expect_value(t, C.vacask_value("1/2"), "1.0/2.0")
	testing.expect_value(t, C.vacask_value("\"in.txt\""), "\"in.txt\"")
}

// The part dialog's parameters of a subcircuit: the part's own, else the defaults; a change
// goes into the value, which keeps the parameters it named
@(test)
part_params_test :: proc(t: ^testing.T) {
	setup()
	e := C.model_lookup("uopamp2", nil)
	testing.expect(t, e != nil)
	ps := C.entry_params(e)
	testing.expect_value(t, len(ps), 13)
	testing.expect(t, ps[3].name == "ilimit" && ps[3].def == "25m")
	testing.expect(t, ps[11].name == "Rin" && ps[11].def == "500Meg")
	C.part_params_load(e, "uopamp2 Avol=1Meg GBW=10Meg Slew=500k")
	dl := &C.app.dlg
	testing.expect_value(t, dl.part.sp_vals[2], "500k") // Slew: the part's
	testing.expect_value(t, dl.part.sp_vals[3], "25m") // ilimit: the default
	C.set_str(&dl.part.sp_vals[3], "50m")
	C.set_str(&dl.part.sp_vals[11], "0.5G") // the default, written otherwise: not added
	testing.expect_value(
		t, C.part_params_value("uopamp2 Avol=1Meg GBW=10Meg Slew=500k"),
		"uopamp2 Avol=1Meg GBW=10Meg Slew=500k ilimit=50m",
	)
	C.set_str(&dl.part.sp_vals[3], "")
	testing.expect_value(
		t, C.part_params_value("uopamp2 Avol=1Meg GBW=10Meg Slew=500k"), "uopamp2 Avol=1Meg GBW=10Meg Slew=500k",
	)
	C.part_params_load(nil, "")
}

// Verilog-A: Vspice's own modules are library entries with ports and parameters (desc, units,
// instance or model); the preprocessor expands CMC-style macros and takes `ifdef branches
@(test)
veriloga_test :: proc(t: ^testing.T) {
	setup()
	e := C.model_lookup("va_opamp", nil)
	testing.expect(t, C.entry_is_va(e))
	testing.expect_value(t, len(e.ports), 5)
	ps := C.entry_params(e)
	testing.expect_value(t, len(ps), 8)
	testing.expect(t, ps[1].name == "gbw" && ps[1].def == "1e6" && ps[1].tip == "Gain-bandwidth product [Hz]")
	// the parts from VA-Models: on the picker's Verilog-A tab, a pin for each port
	va_models := [?]struct {
		name:  string,
		ports: int,
	}{{"va_igbt", 3}, {"va_angelov", 3}, {"va_angelov_gan", 5}, {"va_photodiode", 3}, {"va_phototransistor", 5}}
	for m in va_models {
		name, ports := m.name, m.ports
		s := C.symbol_find(name)
		testing.expectf(
			t, s != nil && s.kind == .Part && C.entry_is_va(C.lib_find_index(s.value)), "%s: no Verilog-A symbol", name,
		)
		if s == nil do continue
		testing.expectf(
			t, len(s.pins) == ports && len(C.model_lookup(name, nil).ports) == ports, "%s: %d pins", name, len(s.pins),
		)
	}
	src :="`include \"disciplines.vams\"\n`define MPR(nam, def, des) (*desc=des*) parameter real nam = def;\n" +
		"`define TWO\n`ifdef ONE\nmodule one(a); endmodule\n`elsif TWO\n" +
		"module two(inout electrical a, b); /* a comment */\n" +
		"  `MPR(rs, 10M, \"series, \\\"quoted\\\" resistance\")\n" +
		"  (*type=\"instance\"*) parameter integer n = 2 from [1:inf), m = 3;\n" +
		"  parameter string kind = \"x\";\nendmodule\n`else\nmodule three(a); endmodule\n`endif\n"
	testing.expect(t, C.va_text(src))
	mods := C.va_modules(C.va_preprocess(src))
	testing.expect_value(t, len(mods), 1)
	if len(mods) != 1 do return
	m := mods[0]
	testing.expect_value(t, m.name, "two")
	testing.expect(t, len(m.ports) == 2 && m.ports[0] == "a" && m.ports[1] == "b")
	testing.expect_value(t, len(m.params), 4)
	if len(m.params) != 4 do return
	testing.expect(t, m.params[0].name == "rs" && m.params[0].def == "10Meg" && !m.params[0].instance) // VA's M: mega
	testing.expect(
		t, m.params[1].name == "n" && m.params[1].def == "2" && m.params[1].kind == .Integer && m.params[1].instance,
	)
	testing.expect(t, m.params[2].name == "m" && m.params[2].def == "3" && m.params[2].instance)
	testing.expect(t, m.params[3].name == "kind" && m.params[3].kind == .String)
	testing.expect(t, C.va_text("(* desc = \"part\" *) module m(a, b);\nendmodule\n"))
	// a macro that uses itself, and ones that each double the text: they end
	testing.expect_value(t, len(C.va_modules(C.va_preprocess("`define A `A`A\nmodule m(a, b); `A endmodule\n"))), 1)
	testing.expect(t, !C.va_text("* a SPICE library\n.model D D\n* endmodule in a comment\n"))
}

// A library with a .PARAM outside its subcircuits: the subcircuit gets it, in text the entry
// owns. Freeing the entries (as Import SPICE model's reload does) freed a temporary string
// ("free(): invalid pointer"); a tracking allocator sees every bad free.
@(test)
test_lib_globals_freed :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	list := make([dynamic]C.Lib_Entry)
	C.parse_lib_into(&list, ".SUBCKT G1 A B\nR1 A B {GAIN*1k}\n.ENDS\n.PARAM GAIN = 2\n", .Library, "g.lib")
	testing.expect(t, len(list) == 1)
	if len(list) == 1 do testing.expect(t, strings.contains(list[0].text, ".PARAM GAIN=2"))
	for &e in list do C.lib_entry_free(&e)
	delete(list)
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad free(s)", len(track.bad_free_array))
	testing.expectf(t, len(track.allocation_map) == 0, "%d leak(s)", len(track.allocation_map))
}

// Which subcircuits of a vendor's file are its parts: the one named as the file (or its "* Part:"
// line), its variants; not the blocks it has and the part does not use (OPA858.lib's
// HPA_COMP_IDEAL, called only from commented lines), nor its test benches. A file of parts keeps
// them all.
@(test)
subckts_not_parts_test :: proc(t: ^testing.T) {
	parts :: proc(text, file: string) -> string {
		list := make([dynamic]C.Lib_Entry, context.temp_allocator)
		C.parse_lib_into(&list, text, .Library, file)
		names := make([dynamic]string, context.temp_allocator)
		for &e in list do if e.subckt && !e.private do append(&names, e.name)
		return strings.join(names[:], " ", context.temp_allocator)
	}
	blk :: ".SUBCKT GAIN A B\nE1 B 0 A 0 10\n.ENDS\n"
	// the part, its block, a leftover block and one called only from a commented line
	testing.expect_value(t, parts(`* Part: OPA858
.SUBCKT OPA858 IN OUT
X1 IN OUT GAIN
*X2 IN OUT HPA_COMP_IDEAL
.ENDS
.SUBCKT HPA_COMP_IDEAL INP INN OUT
E1 OUT 0 INP INN 1e6
.ENDS
.SUBCKT COMPARATOR A B
R1 A B 1k
.ENDS
` + blk, "OPA858.lib"), "opa858")
	// named in the "* Part:" line, the file named otherwise; a variant with its pins stays
	testing.expect_value(t, parts(`* Part: LM5041
.SUBCKT LM5041_TRAN A B
X1 A B GAIN
.ENDS
.SUBCKT LM5041_RESTART A B
X1 A B GAIN
.ENDS
.SUBCKT LM5041_SW A B C
X1 A B GAIN
.ENDS
.SUBCKT TX2P2S A B
R1 A B 1
.ENDS
` + blk, "lm5041_trans.lib"), "lm5041_tran lm5041_restart")
	// a file of parts (no part built of blocks named as the file): all stay
	testing.expect_value(t, parts(`.SUBCKT TLV3401 A B
R1 A B 1
.ENDS
.SUBCKT TLV3491 A B
R1 A B 2
.ENDS
`, "Comparators.lib"), "tlv3401 tlv3491")
	// a file of a kind of parts: its one "* Part:" line names one of them
	testing.expect_value(t, parts(`.SUBCKT INA105E A B
X1 A B GAIN
.ENDS
* Part: INA152
.SUBCKT INA152 A B
X1 A B GAIN
.ENDS
` + blk, "Difference Amplifiers.lib"), "ina105e ina152")
	// the part called only by the vendor's test benches (several times each): the part alone
	testing.expect_value(t, parts(`.SUBCKT TMUX7219 A B
X1 A B GAIN
.ENDS
.SUBCKT TMUX7219TESTBENCH_RON P Q
X_DUT0 P 0 TMUX7219
X_DUT1 Q 0 TMUX7219
.ENDS
` + blk, "TMUX7219.lib"), "tmux7219")
	// a family block a part of the file is built on (called once): the part
	testing.expect_value(t, parts(`.SUBCKT TPS61020 A B
X1 A B TPS6102X PARAMS: ISW=1.5
.ENDS
.SUBCKT TPS6102X A B
X1 A B GAIN
.ENDS
` + blk, "tps6102x.lib"), "tps61020")
	// the file's part keeps its name when only test benches call it; blocks get the prefix
	text, n, _ := C.blocks_renamed_as(
		".SUBCKT TMUX7219 A B\nX1 A B GAIN\n.ENDS\n.SUBCKT TB P\nX_D0 P 0 TMUX7219\nX_D1 P 0 TMUX7219\n.ENDS\n" + blk,
		"TMUX7219",
	)
	testing.expect_value(t, n, 1)
	testing.expect(
		t, strings.contains(text, ".SUBCKT TMUX7219 A B") && strings.contains(text, ".SUBCKT TMUX7219__GAIN"),
	)
}

// How sure the parts of a file are, by the names of what the rules list.
@(test)
file_parts_states :: proc(t: ^testing.T) {
	state :: proc(text, file: string) -> C.Parts_State {
		list := make([dynamic]C.Lib_Entry, context.temp_allocator)
		C.parse_lib_into(&list, text, .Library, file)
		of := make([dynamic]^C.Lib_Entry, context.temp_allocator)
		for &e in list {
			C.entry_choose(&e)
			append(&of, &e)
		}
		return C.file_parts_state(of[:], file, text)
	}
	block :: ".SUBCKT D_LIM A K\nD1 A K DX\n.MODEL DX D\n.ENDS\n"
	amp :: " A B C D E\nX1 A B D_LIM\nE1 A B C D 1\n.ENDS\n"
	loose :: ".MODEL D_Z D\n.MODEL Q_NPN NPN\n"
	testing.expect_value(t, state(".SUBCKT OPA858" + amp + block, "opa858.lib"), C.Parts_State.Clear)
	testing.expect_value(t, state("* Part: OPA858\n.SUBCKT OPA858" + amp + block, "sbom1.lib"), C.Parts_State.Clear)
	testing.expect_value(t, state(".SUBCKT CHIP" + amp + block, "zz12.lib"), C.Parts_State.To_Check)
	testing.expect_value(t, state(loose, "devs.lib"), C.Parts_State.To_Check)
	testing.expect_value(t, state(".MODEL D_Z D\n", "devs.lib"), C.Parts_State.Clear)
	testing.expect_value(t, state("* Part: OPA858\n" + block, "opa858.lib"), C.Parts_State.No_Part)
	// a collection of many parts
	many := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 30 do fmt.sbprintf(&many, ".MODEL BZX%d D\n", i)
	testing.expect_value(t, state(strings.to_string(many), "zeners.lib"), C.Parts_State.Clear)
}

// The models a list offers of a chip's file: the chip, not the diodes and transistors its vendor
// left in it, used or not; all of a file of parts.
@(test)
chip_files_offer_the_chip :: proc(t: ^testing.T) {
	kinds :: proc(text, file: string) -> string {
		list := make([dynamic]C.Lib_Entry, context.temp_allocator)
		C.parse_lib_into(&list, text, .Library, file)
		out := make([dynamic]string, context.temp_allocator)
		for &e in list do if !e.private {
			row, ok := C.catalog_row(&e)
			append(&out, strings.concatenate({e.name, "=", row.kind if ok else "-"}, context.temp_allocator))
		}
		return strings.join(out[:], " ", context.temp_allocator)
	}
	left :: ".MODEL DIDEAL D N=0.01\n.MODEL NPN1 NPN BF=100\n"
	drv :: ".SUBCKT UCC27624V INA GND INB OUTB VDD OUTA ENA ENB\nX1 INA OUTA BUF\nD1 INA VDD DI\n.ENDS\n" +
		".SUBCKT BUF A B\nE1 B 0 A 0 1\n.ENDS\n.MODEL DI D\n"
	// a gate driver with diodes at its inputs is no diode
	testing.expect_value(t, kinds(drv + left, "ucc27624v.lib"), "ucc27624v=Subcircuit")
	// the part named with less than the file ("lm74703-q1_trans")
	testing.expect_value(
		t, kinds(".SUBCKT LM74703 A B C D E\nE1 A B C D 1\n.ENDS\n" + left, "lm74703-q1_trans.lib"),
		"lm74703=Subcircuit",
	)
	// one part's file with its blocks alone
	block :: ".SUBCKT D_LIM A K\nD1 A K DX\n.MODEL DX D\n.ENDS\n"
	testing.expect_value(t, kinds("* Part: AMC3311\n" + block + left, "amc3311.lib"), "")
	// the part under a name of the same family stays, and a lone one under another name
	amp :: "\nE1 A B C D 1\n.ENDS\n"
	testing.expect_value(
		t, kinds("* Part: OPA2205\n.SUBCKT OPA205 A B C D E" + amp, "OPAx205.lib"), "opa205=Subcircuit",
	)
	testing.expect_value(t, kinds("* Part: TPS123\n.SUBCKT CHIP A B C D E" + amp, "tps123.lib"), "chip=Subcircuit")
	// files of parts, and a file of models alone
	testing.expect_value(
		t, kinds(".SUBCKT DZ1 1 2\nD1 1 2 DX\n.MODEL DX D\n.ENDS\n" + left, "Diodes_Zeners.lib"),
		"dz1=Zener dideal=Zener npn1=NPN",
	)
	testing.expect_value(t, kinds(left, "tps123.lib"), "dideal=Diode npn1=NPN")
	// diodes and transistors of more pins: an array, a dual; not a chip with a supply
	testing.expect_value(
		t, kinds(".SUBCKT ESD4 1 2 3 4 5\nD1 1 5 DX\nD2 2 5 DX\nL1 3 4 1n\n.MODEL DX D\n.ENDS\n", "ESD4.lib"),
		"esd4=Diode",
	)
	pair :: "\nQ1 1 2 3 QX\nQ2 4 5 6 QX\n.MODEL QX NPN\n.ENDS\n"
	testing.expect_value(t, kinds(".SUBCKT DUAL 1 2 3 4 5 6" + pair, "duals.lib"), "dual=NPN")
	testing.expect_value(t, kinds(".SUBCKT DRV IN EN GND OUT VDD" + pair, "drv.lib"), "drv=Subcircuit")
	// a chip with a diode in it is not offered for a diode; the diode is, and the chip as sorted
	diode := C.Symbol{name = "diode", models = {"D"}}
	for x in ([?]struct {text, name: string, offered: bool}{
		{drv, "ucc27624v", false}, {".SUBCKT DZ1 A K\nD1 A K DX\n.MODEL DX D\n.ENDS\n", "dz1", true},
	}) {
		l := make([dynamic]C.Lib_Entry, context.temp_allocator)
		C.parse_lib_into(&l, x.text, .Library, "parts.lib")
		for &e in l do if e.name == x.name {
			testing.expectf(t, C.entry_offered(&e, &diode) == x.offered, "%s offered", x.name)
			testing.expect(t, C.entry_offered(&e, &diode, user_kind = true))
		}
	}
	// a chip's copies saved in a schematic: its diode's is not offered, a diode's own copy is
	s: C.Schematic
	for m in ([?]C.Embedded_Model{
		{name = "drv", from = "drv.lib", text = ".subckt drv A B\nD1 A B DI\n.ends"},
		{name = "di", from = "drv.lib", text = ".model DI D"},
		{name = "dz1", from = "z.lib", text = ".subckt DZ1 A K\nD1 A K DZ1\n.model DZ1 D\n.ends"},
	}) {
		append(&s.embedded, m)
	}
	defer delete(s.embedded)
	copies := make([dynamic]C.Lib_Entry, context.temp_allocator)
	C.embedded_entries(&s, &copies)
	for &e in copies do if e.name != "drv" do testing.expect_value(t, C.entry_offered(&e, &diode), e.name == "dz1")
}

// Two chips whose files use the same names inside, for other circuits: each keeps its own, read from
// a library file or an .include, and nothing outside finds them.
@(test)
chips_keep_their_own_blocks :: proc(t: ^testing.T) {
	setup()
	defer C.models_load()
	DIR :: "build/testcfg/blocks/"
	os.make_directory_all(DIR)
	chip :: proc(name, r: string) -> string {
		return strings.concatenate({
			".subckt ", name, " A B\nX1 A B DIVIDER\nD1 A B DX\n.ends\n.subckt DIVIDER A B\nR1 A B ", r,
			"\n.ends\n.model DX D(RS=", r, ")\n",
		}, context.temp_allocator)
	}
	files := [2]string{DIR + "bucka.lib", DIR + "buckb.lib"}
	testing.expect(t, C.write_text(files[0], chip("BUCKA", "1k")) && C.write_text(files[1], chip("BUCKB", "3k")))
	for f in files do C.model_lib_add(f, nil)
	for r, i in ([2]string{"1k", "3k"}) {
		user := files[i]
		name := "bucka__divider" if i == 0 else "buckb__divider"
		e := C.model_lookup(name, nil, user)
		testing.expectf(t, e != nil && strings.contains(e.text, r), "%s in %s", name, user)
		testing.expect(t, C.model_lookup(name, nil) == nil && C.model_lookup(name, nil, files[1 - i]) == nil, "private")
	}
	testing.expect(t, C.lib_find("divider") == nil && C.lib_find("dx") == nil, "no part")
	for &e in C.model_lib do testing.expectf(t, !e.private, "%s in the list of parts", e.name)
	// included: the same, and a file without another's names stays as it is
	inc := C.included_files({".include bucka.lib", ".include buckb.lib"}, DIR)
	testing.expect_value(t, len(inc), 2)
	if len(inc) == 2 {
		testing.expect(t, inc[0].scoped && strings.contains(inc[0].text, "D1 A B bucka__DX"), inc[0].text)
		testing.expect(t, inc[1].scoped && strings.contains(inc[1].text, "X1 A B buckb__DIVIDER"), inc[1].text)
	}
	one := C.included_files({".include bucka.lib"}, DIR)
	testing.expect(t, len(one) == 1 && !one[0].scoped)
}

// What a card uses: the subcircuits and models at the places SPICE names them, not the nodes
// (a datasheet MOSFET's nodes D and d1 are not the models D and D1 of other libraries), and not its
// own model inside it (FET_ch).
@(test)
card_refs_names_not_nodes :: proc(t: ^testing.T) {
	text := `.subckt FET D G S params: TJ=25
Rd D d1 {1e-07*(1+-0.02*(TJ-25))}
M1 d1 g1 s1 s1 FET_ch L=1u W=1u
.model FET_ch PMOS(LEVEL=3 VTO=-0.9)
Dgd d1 x FET_gd OFF
Db D dbs FET_bd
Q1 c b e 2N2222 1.5 OFF
X1 a b
+ OPAMP PARAMS: GAIN=10
X2 a b c 1N4148
RD 10 1 RMOD 1.02
R2 a b 1k
C1 a b {C0}
K1 L1 L2 0.99 KCORE
K2 L1 L2 0.99
U1 NAND(2) $G_DPWR $G_DGND in1 in2 out D0_GATE IO_STD MNTYMXDLY=0
Bpq 0 qm I=I(Vbs)
.model Q2 AKO:Q1 NPN(BF=100)
.ends FET`
	q := make([dynamic]string, context.temp_allocator)
	C.card_refs(&q, text)
	want := []string{
		"fet_gd", "fet_bd", "2n2222", "opamp", "1n4148", "rmod", "kcore", "io_std", "d0_gate", "q1",
	}
	testing.expectf(t, len(q) == len(want), "refs %v, want %v", q[:], want)
	for w in want {
		found := false
		for x in q do if x == w do found = true
		testing.expectf(t, found, "%s not in %v", w, q[:])
	}
}

// A part's value of a name and its parameters: the schematic writes the name alone.
@(test)
value_named_params_test :: proc(t: ^testing.T) {
	named :: proc(v: string) -> string {
		n, ok := C.value_named_params(v)
		return n if ok else "-"
	}
	testing.expect_value(t, named("ferrite R=1k"), "ferrite")
	testing.expect_value(t, named("uopamp2 Avol=1Meg GBW=10Meg Slew=10Meg"), "uopamp2")
	testing.expect_value(t, named("uopamp2 GBW = 5Meg"), "uopamp2")
	testing.expect_value(t, named("uopamp2 GBW =5Meg rail= 0.1"), "uopamp2")
	testing.expect_value(t, named("X_AMP PARAMS: gain=2 {x}=3"), "X_AMP")
	testing.expect_value(t, named("NMOS W=10u L=1u"), "NMOS")
	// no parameters, or not a name and parameters
	testing.expect_value(t, named("ferrite"), "-")
	testing.expect_value(t, named("1k"), "-")
	testing.expect_value(t, named("PULSE(0 1 0 1n 1n 5u 10u)"), "-")
	testing.expect_value(t, named("SIN(0 1 1k) AC 1"), "-")
	testing.expect_value(t, named("V=V(a)*2"), "-")
	testing.expect_value(t, named("Lp=1m Ls=1m k=0.999"), "-")
	testing.expect_value(t, named("uopamp2 PARAMS:"), "-")
	testing.expect_value(t, named("uopamp2 GBW="), "-")
	testing.expect_value(t, named("uopamp2 GBW=5Meg extra"), "-")
}

// The expression rewrites (spice_funcs.odin): each against the meaning the harness runs found on
// ngspice, Xyce and VACASK.
@(test)
spice_expressions_test :: proc(t: ^testing.T) {
	// VACASK's minus binds tighter than **: the power in brackets
	testing.expect_value(t, C.neg_powers_grouped("-2**2"), "-(2**2)")
	testing.expect_value(t, C.neg_powers_grouped("a*-V(x)^2+1"), "a*-(V(x)^2)+1")
	testing.expect_value(t, C.neg_powers_grouped("2**-1"), "2**-1")
	testing.expect_value(t, C.neg_powers_grouped("1e-3**2"), "1e-3**2")
	testing.expect_value(t, C.neg_powers_grouped("0-2**2"), "0-2**2")
	testing.expect_value(t, C.neg_powers_grouped("-(a+b)**2**-c"), "-((a+b)**2**-c)")
	// powers: ngspice's parameters take |x|, its B sources stop at 0 for a fraction; 2^3^2 is (2^3)^2
	ng :: proc(l: string) -> string {return C.sim_funcs_rewritten(C.tcat("t\n", l), .Ngspice)[2:]}
	testing.expect_value(t, ng(".param y={x^3+x^2}"), ".param y={pow(x,3)+x^2}")
	testing.expect_value(t, ng(".param y={x^3^2}"), ".param y={pow(x,3)^2}")
	testing.expect_value(t, ng(".func f(x) {-V(x)**(1/2)}")[:16], ".func f(x) {-((V")
	testing.expect_value(t, ng("B1 a 0 V=(V(b,c)+1)^0.5"), "B1 a 0 V=pow(max((V(b,c)+1),1e-100),0.5)")
	testing.expect_value(t, ng("B1 a 0 V=V(b)*{x+1}"), "B1 a 0 V=V(b)*(x+1)")
	testing.expect_value(t, ng("B1 a 0 V={V(b)*{x+1}}"), "B1 a 0 V={V(b)*(x+1)}")
	testing.expect_value(t, ng("B1 a 0 V=pwl(V(b),{x1},{y1},2,3)"), "B1 a 0 V=pwl(V(b),{x1},{y1},2,3)")
	for kept in ([]string{
		"R1 a^3 b 1k", ".include a^3.lib", "E1 a 0 LAPLACE {V(b)} {1/(1+s^3)}", ".control\nlet y=v(a)^3\n.endc",
		"* x^3", ".param y={x^}",
	}) {
		testing.expect_value(t, ng(kept), kept)
	}
	testing.expect_value(t, C.sim_funcs_rewritten("t\n.param y={x^3^2}", .Xyce), "t\n.param y={(x**3)**2}")
	testing.expect_value(t, C.sim_funcs_rewritten("t\n.func f(x) {log(x)}", .Xyce), "t\n.func f(x) {ln(x)}")
	testing.expect_value(t, C.powers_for("x^3^2", .Vacask), "(x**3)**2")
	testing.expect_value(t, C.powers_for("V(a)^0.5+V(a)^2", .Vacask_Source), "vspice_pow(V(a),0.5)+V(a)**2")
	// a pulse without a width: the .tran's stop time
	testing.expect_value(
		t, C.pulse_widths_given("t\nV1 a 0 PULSE(0 1 0\n+ 1n 1n) AC 1", "3m"), "t\nV1 a 0 PULSE(0 1 0 1n 1n 3m) AC 1",
	)
	testing.expect_value(t, C.pulse_widths_given("t\nV1 a 0 PULSE(0 1 0 1n)", "3m"), "t\nV1 a 0 PULSE(0 1 0 1n)")
	// atan2 and fmod from atan and floor for ngspice, which has neither
	at := C.expr_funcs_rewritten("atan2(1,-2)", .Ngspice)
	testing.expect(t, !strings.contains(at, "atan2") && strings.contains(at, "atan("), at)
	fm := C.expr_funcs_rewritten("fmod(-7,3)", .Ngspice)
	testing.expect(t, !strings.contains(fm, "fmod") && strings.contains(fm, "floor("), fm)
	testing.expect_value(t, C.expr_funcs_rewritten("fmod(-7,3)", .Xyce), "fmod(-7,3)")
	// .func bodies in place of the calls (VACASK has no .func), one calling another
	f1, ok1 := C.spice_func_parse(".func dbl(x) {2*x}")
	f2, ok2 := C.spice_func_parse(".FUNC quad(a, b) = {dbl(a)*b+1}")
	testing.expect(t, ok1 && ok2)
	funcs := []C.Spice_Func{f1, f2}
	testing.expect_value(t, C.funcs_applied("quad(V(i),2)+x", funcs), "((2*((V(i))))*(2)+1)+x")
	testing.expect_value(t, C.funcs_applied("dblx(3)", funcs), "dblx(3)")
	// SFFM as its formula
	sf, oks := C.sffm_expr("SFFM(0 1 10k 5 1k)")
	testing.expect(t, oks && strings.contains(sf, "(1)*sin(2*pi*(10k)*time+(5)*sin(2*pi*(1k)*time))"), sf)
	_, oks = C.sffm_expr("SIN(0 1 1k)")
	testing.expect(t, !oks)
	// .step dec and oct (LTspice's)
	vals, err := C.step_values("dec param R 100 10k 2")
	testing.expect_value(t, err, "")
	got := make([dynamic]string, context.temp_allocator)
	for v in vals do append(&got, v.assign)
	testing.expect_value(
		t, strings.join(got[:], " ", context.temp_allocator), "R=100 R=316.228 R=1000 R=3162.28 R=10000",
	)
	vals, err = C.step_values("oct param C 1n 4n 1")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(vals), 3)
}

@(test)
// The waveform viewer's tables: CSV with a header, LTspice's text export of an AC analysis,
// Vspice's own Export CSV (magnitude and phase columns), and a table without a header.
results_table_test :: proc(t: ^testing.T) {
	setup()
	p, err := C.results_table_parse("time,V(out),I(R1)\n0,0,1e-3\n1e-3,0.5,\"0.5e-3\"\n2e-3,0.75,0.25m\n", "t.csv")
	testing.expect_value(t, err, "")
	testing.expect_value(t, C.plot_kind(&p), "tran")
	testing.expect_value(t, p.npoints, 3)
	testing.expect_value(t, len(p.vecs), 3)
	testing.expect(t, p.vecs[0].unit == "s" && p.vecs[1].unit == "V" && p.vecs[2].unit == "A")
	testing.expect(t, near(p.vecs[2].re[2], 0.25e-3, 1e-12) && near(p.vecs[1].re[1], 0.5, 1e-12))

	// LTspice: tabs, "(dB,°)" cells; -3.0103 dB at -45° is 0.5 - 0.5j
	q, qerr := C.results_table_parse("Freq.\tV(out)\n10\t(0dB,0°)\n1000\t(-3.0103dB,-45°)\n", "ac.txt")
	testing.expect_value(t, qerr, "")
	testing.expect_value(t, C.plot_kind(&q), "ac")
	testing.expect(t, q.complex)
	testing.expect(t, q.vecs[0].unit == "Hz")
	testing.expect(t, near(q.vecs[1].re[1], 0.5, 1e-4) && near(q.vecs[1].im[1], -0.5, 1e-4))

	// magnitude and phase columns: one complex vector (linear "mag(X)", dB "X" with "ph(X)")
	m, merr := C.results_table_parse(
		"\"frequency\",\"mag(v(out))\",\"ph(v(out))\",\"V(in)\",\"ph(V(in))\"\n1,2,90,20,0\n", "m.csv",
	)
	testing.expect_value(t, merr, "")
	testing.expect_value(t, len(m.vecs), 3)
	testing.expect(t, m.vecs[1].name == "v(out)" && near(m.vecs[1].im[0], 2, 1e-9) && math.abs(m.vecs[1].re[0]) < 1e-9)
	testing.expect(t, m.vecs[2].name == "V(in)" && near(m.vecs[2].re[0], 10, 1e-9))

	// a unit in the header, "Frequency (GHz)": the values in hertz; "(dB)" stays in the name
	g, gerr := C.results_table_parse("Frequency (GHz),|S11| (dB),Vout (mV)\n22.125,-0.68,250\n", "s.csv")
	testing.expect_value(t, gerr, "")
	testing.expect(t, g.vecs[0].name == "Frequency" && g.vecs[0].unit == "Hz" && near(g.vecs[0].re[0], 22.125e9, 1))
	testing.expect(t, g.vecs[1].name == "|S11| (dB)" && near(g.vecs[1].re[0], -0.68, 1e-12))
	testing.expect(t, g.vecs[2].name == "Vout" && g.vecs[2].unit == "V" && near(g.vecs[2].re[0], 0.25, 1e-12))

	// no header, semicolons, a missing cell
	n, nerr := C.results_table_parse("# a comment\n0;1\n1;\n2;3\n", "n.csv")
	testing.expect_value(t, nerr, "")
	testing.expect(t, n.vecs[0].name == "x" && n.vecs[1].name == "col2" && math.is_nan(n.vecs[1].re[1]))

	// decimal commas, with tabs or semicolons between the cells; a name keeps its comma
	for text in ([?]string{"time\tV(a,b)\n0,0\t1,5\n0,5\t-2,25\n", "time;V(a,b)\n0,0;1,5\n0,5;-2,25\n"}) {
		c, cerr := C.results_table_parse(text, "comma.txt")
		testing.expect_value(t, cerr, "")
		testing.expect_value(t, c.vecs[1].name, "V(a,b)")
		testing.expect(t, near(c.vecs[0].re[1], 0.5, 1e-12) && near(c.vecs[1].re[0], 1.5, 1e-12))
		testing.expect(t, near(c.vecs[1].re[1], -2.25, 1e-12))
	}

	_, e1 := C.results_table_parse("time,V(out)\n0,abc\n", "bad.csv")
	testing.expect(t, strings.contains(e1, "line 2") && strings.contains(e1, "abc"))
	_, e2 := C.results_table_parse("time\n1\n", "one.csv")
	testing.expect(t, strings.contains(e2, "two columns"))

	// a column named after an expression (the viewer's Export CSV of an AC trace): plotted as
	// the column, not worked out from V(N001) and I(FB1), which the file does not have
	pz, ez := C.results_table_parse(
		"\"frequency\",\"V(N001)/I(FB1)\",\"ph(V(N001)/I(FB1))\"\n1000,20,90\n2000,26,90\n", "z.csv",
	)
	testing.expect_value(t, ez, "")
	rz := C.expr_eval("V(N001)/I(FB1)", &pz, nil, nil, {})
	testing.expect_value(t, rz.err, "")
	// 20 dB at 90°: 10j
	testing.expect(t, len(rz.re) == 2 && len(rz.im) == 2 && abs(rz.re[0]) < 1e-9 && near(rz.im[0], 10, 1e-9))

	// the same rows for points pasted into the datasheet editor: decimal commas with semicolons
	pts, bad := C.parse_points("1,5;2,3\n4;5\n; a comment\nx;y\n")
	testing.expect_value(t, bad, 1)
	testing.expect(t, len(pts) == 2 && near(pts[0][0], 1.5, 1e-12) && near(pts[0][1], 2.3, 1e-12) && pts[1] == {4, 5})
	pts2, bad2 := C.parse_points("1 2\n3\t4\n5,  6\n")
	testing.expect(t, bad2 == 0 && len(pts2) == 3 && pts2[1] == {3, 4})
}

@(test)
// The messages between a schematic and its waveform window: whole ones only, in order, with
// any bytes (new lines) in them.
link_message_test :: proc(t: ^testing.T) {
	lr: C.Link_Reader
	defer delete(lr.buf)
	msg := "trace 6\nV(out)open 8\n{:a \"\n\"}"
	// in two pieces: the second message is not whole after the first
	append(&lr.buf, ..transmute([]u8)msg[:20])
	name, payload, ok := C.link_next(&lr)
	testing.expect(t, ok && name == "trace" && payload == "V(out)")
	_, _, ok = C.link_next(&lr)
	testing.expect(t, !ok)
	append(&lr.buf, ..transmute([]u8)msg[20:])
	name, payload, ok = C.link_next(&lr)
	testing.expect(t, ok && name == "open" && payload == "{:a \"\n\"}")
	_, _, ok = C.link_next(&lr)
	testing.expect(t, !ok)
}

@(test)
// Two Vspice processes (a schematic's, a waveform viewer's) save prefs.edn: each writes what it
// changed, and keeps what the other wrote since it read the file.
prefs_merge_test :: proc(t: ^testing.T) {
	setup()
	path := C.prefs_path()
	old, had := C.read_text(path, context.temp_allocator)
	defer if had do C.write_text(path, old)
	else do os.remove(path)
	C.write_text(path, "{:mine \"0\" :theirs \"0\"}\n")
	C.prefs_load()
	C.pref_put("mine", "1")
	// the other process, meanwhile
	C.write_text(path, "{:mine \"0\" :theirs \"2\" :new \"3\"}\n")
	C.prefs_save()
	text, _ := C.read_text(path, context.temp_allocator)
	testing.expect(t, strings.contains(text, ":mine \"1\""))
	testing.expect(t, strings.contains(text, ":theirs \"2\""))
	testing.expect(t, strings.contains(text, ":new \"3\""))
}

// IF() sources reading each other's outputs (TI's LMR50410 one-shot) get an RC on their outputs
// for ngspice; a gate with its own RC, a chain without a loop, and a loop on a capacitor do not.
@(test)
if_loops_delayed :: proc(t: ^testing.T) {
	one_shot := ".subckt one_shot in out\ne_abm1 ch 0 value { if( v(in)>0.5 | v(out)>0.5,1,0) }\nr_r1 meas ch 100\n" +
		"c_c1 0 meas 1n\ne_abm3 out 0 value { if( v(meas)<0.5 &\n+ v(ch)>0.5,1,0) }\n.ends one_shot"
	want := ".subckt one_shot in out\ne_abm1 ch_rc 0 value { if( v(in)>0.5 | v(out)>0.5,1,0) }\n" +
		"Re_abm1_rc ch_rc ch 1\nCe_abm1_rc ch 0 1p\nr_r1 meas ch 100\nc_c1 0 meas 1n\n" +
		"e_abm3 out_rc 0 value { if( v(meas)<0.5 &\n+ v(ch)>0.5,1,0) }\nRe_abm3_rc out_rc out 1\n" +
		"Ce_abm3_rc out 0 1p\n.ends one_shot"
	testing.expect_value(t, C.if_loops_delayed(one_shot), want)
	kept := []string{
		// a gate: its output through RINT onto CINT
		".subckt and2 a b y\ne_abmgate yint 0 value {if(v(a) > 0.5 & v(b) > 0.5, 1, 0)}\nrint yint y 2\ncint y 0 1p\n" +
			".ends",
		// a chain: b reads a, a does not read b
		"e1 a 0 value {if(v(in) > 0.5, 1, 0)}\ne2 b 0 value {if(v(a) > 0.5, 1, 0)}",
		// a loop whose nodes have capacitors
		"e1 a 0 value {if(v(b) > 0.5, 0, 1)}\ne2 b 0 value {if(v(a) > 0.5, 1, 0)}\nc1 a 0 1p\nc2 b 0 1p",
	}
	for k in kept do testing.expect_value(t, C.if_loops_delayed(k), k)
	// the same names in two subcircuits are two scopes: no loop across them
	two := ".subckt p x\ne1 a 0 value {if(v(b) > 0.5, 1, 0)}\n.ends\n.subckt q y\n" +
		"e2 b 0 value {if(v(a) > 0.5, 1, 0)}\n.ends"
	testing.expect_value(t, C.if_loops_delayed(two), two)
}

// ngspice's transient operating point with 1 ns steps where IF() sources are (only used when the
// usual one fails); not without them, nor where the netlist sets optran.
@(test)
if_optran_added :: proc(t: ^testing.T) {
	net := "* t\ne1 y 0 value {if(v(a) > 0.5, 1, 0)}\n.tran 1u 10u\n.end"
	testing.expect_value(
		t, C.if_optran_added(net, C.spice_cards(net)),
		"* t\ne1 y 0 value {if(v(a) > 0.5, 1, 0)}\n.tran 1u 10u\n.control\noptran 1 1 1 1n 10u 0\n.endc\n.end",
	)
	plain := "* t\nr1 a 0 1k\n.tran 1u 10u\n.end"
	testing.expect_value(t, C.if_optran_added(plain, C.spice_cards(plain)), plain)
	own := "* t\ne1 y 0 value {if(v(a) > 0.5, 1, 0)}\n.control\noptran 0 0 0 10n 10u 0\n.endc\n.end"
	testing.expect_value(t, C.if_optran_added(own, C.spice_cards(own)), own)
	// the IF() source in an .include'd file (in the cards only)
	inc := "* t\n.include gates.lib\n.end"
	testing.expect(
		t, strings.contains(C.if_optran_added(inc, []string{"* t", "e1 y 0 value {if(v(a) > 0.5, 1, 0)}"}), "optran"),
		"the included IF() source",
	)
}

// Xyce holds a capacitor's IC= in the operating point (a voltage source): without UIC it is left
// out, as SPICE uses it only with UIC; with UIC it stays.
// PSpice's BSIM3 (LEVEL=7) is ngspice's 49 in either of its modes; its 8 (BSIM4 in PSpice's
// mode) is left as it is. Xyce's BSIM3 is 9, from 7 or 8.
@(test)
bsim3_levels :: proc(t: ^testing.T) {
	text := ".MODEL MA NMOS (\n+ LEVEL=7 VERSION=3.2 TOX=4e-8)\n.MODEL MB NMOS LEVEL=8\n.MODEL MC NMOS LEVEL=1\n"
	ng := C.bsim3_as_level49(text)
	testing.expect(t, strings.contains(ng, "+ LEVEL=49 VERSION=3.2"), ng)
	testing.expect(t, strings.contains(ng, ".MODEL MB NMOS LEVEL=8"), ng)
	testing.expect(t, strings.contains(ng, ".MODEL MC NMOS LEVEL=1"), ng)
	testing.expect_value(t, C.bsim3_level("+ LEVEL=7 VERSION=3.2", "9"), "+ LEVEL=9 VERSION=3.2")
	testing.expect_value(t, C.bsim3_level(".MODEL MB NMOS LEVEL=8", "9"), ".MODEL MB NMOS LEVEL=9")
}

// ngspice: no spaces inside V( ) of .IC and .NODESET (it stops at "v(x1.comp )=0"); other
// lines as they are.
@(test)
ic_node_spaces :: proc(t: ^testing.T) {
	text := ".IC         V(COMP )={SS*1.5}\n.NODESET V( a ) = 1 V(b)=2\nE1 y 0 VALUE {V(a )}"
	testing.expect_value(
		t, C.ic_node_spaces_removed(text),
		".IC         V(COMP)={SS*1.5}\n.NODESET V(a) = 1 V(b)=2\nE1 y 0 VALUE {V(a )}",
	)
}

// Braces inside braces as parentheses (Xyce stops at "{ IF(…,0, {1u*(1+FS))} }", where the
// inner braces cross the IF's parentheses; they still group: "{{a-0.1}/{b}}"), over a card's
// "+" lines too; the outer braces, comments and other cards as they are.
@(test)
inner_braces :: proc(t: ^testing.T) {
	text := "* {a {b}}\nG1 a 0 VALUE { IF(V(a) > 0.5,0, {1u*\n+  (1+ 4*FS))}    }\nR1 a 0 {R}\n.PARAM g={{a-0.1}/{b}}"
	testing.expect_value(
		t, C.inner_braces_as_parens(text),
		"* {a {b}}\nG1 a 0 VALUE { IF(V(a) > 0.5,0, (1u*\n+  (1+ 4*FS)))    }\nR1 a 0 {R}\n.PARAM g={(a-0.1)/(b)}",
	)
	x := C.xyce_fixups(text)
	testing.expect(t, strings.contains(x, "IF(V(a) > 0.5,0, (1u*"), x)
}

@(test)
xyce_ic_without_uic :: proc(t: ^testing.T) {
	net := "* t\nV1 VCC 0 5\nC_HK_C1 0 VCC 1n IC=0 TC=0,0\nC2 a 0 1p IC={MODE * VREF}\nL1 a b 1u ic = 1m\nR1 b 0 1k\n" +
		".tran 1u 10u\n.end"
	out := C.xyce_fixups(net)
	testing.expectf(
		t, !strings.contains(strings.to_lower(out, context.temp_allocator), "ic="), "an IC= is left: %s", out,
	)
	testing.expect(
		t,
		strings.contains(out, "C_HK_C1 0 VCC 1n TC=0,0") && strings.contains(out, "C2 a 0 1p\n") &&
		strings.contains(out, "L1 a b 1u\n"),
		out,
	)
	uic, _ := strings.replace_all(net, ".tran 1u 10u", ".tran 1u 10u uic", context.temp_allocator)
	testing.expect(t, strings.contains(C.xyce_fixups(uic), "C_HK_C1 0 VCC 1n IC=0 TC=0,0"), "IC= dropped with UIC")
}

// A failed operating point says to add uic, unless the .tran has it.
@(test)
op_failed_hint :: proc(t: ^testing.T) {
	xy := "***** Beginning DC Operating Point Calculation...\nDC Operating Point Failed.  Exiting transient loop"
	ng := "Error: Finding the operating point for transient simulation failed "
	testing.expect(t, strings.contains(C.op_failed_hint(xy, "* t\n.tran 500u\n.end"), "uic"), "Xyce")
	testing.expect(t, strings.contains(C.op_failed_hint(ng, "* t\n.tran 500n 500u\n.end"), "uic"), "ngspice")
	testing.expect_value(t, C.op_failed_hint(xy, "* t\n.tran 500u uic\n.end"), "")
	testing.expect_value(t, C.op_failed_hint("Timestep too small", "* t\n.tran 500u\n.end"), "")
	// VACASK: in a transient only, and not with uic
	vk := "Factorization failed, size=11, rank=6, zero pivot @ node 'n55'.\nHomotopy failed, 20 step(s) tried."
	testing.expect(
		t,
		strings.contains(
			C.op_failed_hint(vk, "control\n  analysis tran1 tran step=1e-06 stop=0.001 maxstep=1e-06\nendc"), "uic",
		),
		"VACASK",
	)
	testing.expect_value(
		t,
		C.op_failed_hint(vk, "control\n  analysis tran1 tran step=1e-06 stop=0.001 maxstep=1e-06 icmode=\"uic\"\nendc"),
		"",
	)
	testing.expect_value(t, C.op_failed_hint(vk, "control\n  analysis op1 op\nendc"), "")
}

// The first step of a .tran at most 5 ns, and its step as the ceiling when it has none (Xyce with
// IF() sources); a ceiling of its own stays.
@(test)
tran_steps_set :: proc(t: ^testing.T) {
	testing.expect_value(t, C.tran_steps_set("* t\n.tran 1u 1m uic\n.end", 5e-9), "* t\n.tran 5n 1m 0 1u uic\n.end")
	testing.expect_value(t, C.tran_steps_set(".TRAN 1u 1m 10u", 5e-9), ".TRAN 5n 1m 10u 1u")
	testing.expect_value(t, C.tran_steps_set(".tran 1u 1m 0 20n", 5e-9), ".tran 5n 1m 0 20n") // its own
	testing.expect_value(t, C.tran_steps_set(".tran 1n 1u", 5e-9), ".tran 1n 1u 0 1n") // shorter already
	testing.expect_value(t, C.tran_steps_set(".tran {ts} 1m", 5e-9), ".tran 5n 1m 0 {ts}")
	testing.expect_value(t, C.tran_steps_set(".tran 1m", 5e-9), ".tran 1m")
}

// ngspice: a switch closed when off (TI's TPS785) written the other way round; one closed when
// on, one without numbers, one with VT and VH, and a comment as they are.
@(test)
normally_closed_switches :: proc(t: ^testing.T) {
	testing.expect_value(
		t, C.normally_closed_swapped("* t\n.MODEL S2 VSWITCH Roff=1e-6 Ron=1E6 Voff=0 Von=1m"),
		"* t\n.MODEL S2 VSWITCH(ron=1e-6 roff=1E6 von=0 voff=1m)",
	)
	testing.expect_value(
		t, C.normally_closed_swapped(".model S2 ISWITCH (ROFF=1\n* note\n+ RON=1k ION=1m IOFF=0)\nR1 a 0 1"),
		".model S2 ISWITCH(ron=1 roff=1k ioff=1m ion=0)\nR1 a 0 1",
	)
	// a resistance left to its default: RON=1, ROFF=1e6
	testing.expect_value(
		t, C.normally_closed_swapped(".model S2 VSWITCH(ROFF=0.1 VON=1 VOFF=0)"),
		".model S2 VSWITCH(ron=0.1 voff=1 von=0 roff=1)",
	)
	kept := []string{
		".MODEL S1 VSWITCH Roff=1e6 Ron=120 Voff=0.0V\n+ Von=1m",
		".model S1 VSWITCH(Roff={a} Ron={b} Voff=0 Von=1)",
		".model S1 VSWITCH(Roff=1 Ron=1k VT=1 VH=0)",
		"* .model S1 VSWITCH(Roff=1 Ron=1k Voff=0 Von=1)",
	}
	for k in kept do testing.expect_value(t, C.normally_closed_swapped(k), k)
}

// LIMIT with its limits in either order, over a card's "+" lines too; a card with nothing to
// rewrite keeps its lines. A .PARAM named as Xyce's own variable on a "+" line renamed.
@(test)
cards_over_lines :: proc(t: ^testing.T) {
	text := "* t\nE1 y 0 VALUE {LIMIT(V(a)*\n+ {b/c}, 10,-10)}\n.PARAM b=1\n+ c=2\n.end"
	want := "* t\nE1 y 0 VALUE {max(min((V(a)* {b/c}),max((10),(-10))),min((10),(-10)))}\n.PARAM b=1\n+ c=2\n.end"
	testing.expect_value(t, C.sim_funcs_rewritten(text, .Xyce), want)
	x := C.xyce_fixups("* t\n.PARAM cramp=3p\n+ freq=2100k\nE1 y 0 VALUE {cramp*freq}\nR1 y 0 1k\n.end")
	testing.expect(t, strings.contains(x, "freq_=2100k") && strings.contains(x, "{cramp*freq_}"), x)
}

// Xyce with IF() sources: its settings, each left out where the netlist has its own.
@(test)
xyce_if_options :: proc(t: ^testing.T) {
	build :: proc(options: string) -> string {
		return C.xyce_fixups(strings.concatenate(
			{"* t\nV1 a 0 1\nE1 y 0 VALUE {IF(V(a) > 0.5, 1, 0)}\nR1 y 0 1k\n", options, ".tran 1u 1m\n.end"},
			context.temp_allocator,
		))
	}
	x := build("")
	testing.expect(t, strings.contains(x, ".options timeint method=gear maxord=1 newlte=3 maskivars=1 abstol=1e-2"), x)
	testing.expect(t, strings.contains(x, ".tran 5n 1m 0 1u"), x)
	x = build(".options abstol=1u\n")
	testing.expect(
		t, strings.contains(x, "abstol=1u") && !strings.contains(x, "abstol=1e-2") && strings.contains(x, "newlte=3"),
		x,
	)
	x = build(".options method=trap\n")
	testing.expect(
		t, strings.contains(x, "method=trap") && !strings.contains(x, "gear") && !strings.contains(x, "maxord"), x,
	)
	x = build(".options timeint method=gear\n")
	testing.expect(t, !strings.contains(x, "newlte"), x)
}

// VACASK with IF() sources: the behavioural voltage sources as Xyce's SMOOTHBSRC (a latch's
// operating point), divisors that never reach 0, and shorter steps only toward the comparisons.
@(test)
vacask_if_logic :: proc(t: ^testing.T) {
	setup()
	build :: proc(directives: string) -> C.Netlist {
		text := strings.concatenate({`{:vspice-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "1" :at [0 0]}]
 :flags [{:name "s" :at [0 16]} {:name "0" :at [0 96]}]
 :texts [{:at [0 200] :text "`, directives, `" :directive true}]}`}, context.temp_allocator)
		s, _ := C.sch_from_edn(text)
		return C.netlist_build(&s, C.simulator_def("vacask"), "ifl")
	}
	nv := build(
		`E1 q 0 VALUE {IF(V(s) > 0.5, 1, V(q))}\nE2 f 0 VALUE {1/V(s) + V(s)/2 + 2/(1+V(s)/V(q))}\n` +
		`R1 q 0 1k\nR2 f 0 1k\n.tran 1u 1m`,
	)
	testing.expectf(t, len(nv.errors) == 0, "errors: %v", nv.errors)
	testing.expect(t, strings.contains(nv.text, "`define VSPICE_SMOOTH\n"), nv.text)
	testing.expect(
		t,
		strings.contains(
			nv.text,
			"    I(n0,n1) <+ (V(n0,n1) - (vspice_if(V(n2)>0.5,1.0,V(n0))))/1e-3 + V(n0,n1)/1e6 + ddt(1e-6*V(n0,n1));",
		),
		nv.text,
	)
	// a guard in a guard: its own copy (va_calls_unnested); a number is no divisor to guard
	testing.expect(
		t,
		strings.contains(
			nv.text, "V(n0,n1) <+ 1.0/vspice_nz(V(n2))+V(n2)/2.0+2.0/vspice_nz((1.0+V(n2)/vspice_nz_2(V(n3))));",
		),
		nv.text,
	)
	testing.expect(t, strings.contains(nv.text, "analysis tran1 tran step=1e-06 stop=0.001 maxstep=1e-06"), nv.text)
	testing.expect(
		t,
		strings.contains(
			nv.text,
			"    vspice_d = (V(n2))-(0.5);\n    vspice_v = V(vspice_s0)*1e15;\n" +
			"    if (vspice_d*vspice_v < 0.0) $bound_step(max(5e-09, 0.5*abs(vspice_d/vspice_v)));\n",
		),
		nv.text,
	)
	testing.expect_value(t, strings.count(nv.text, "$bound_step("), 1) // none for E2, without IF()
	// each comparison of a && and in an IF() in an IF(), a repeated one once
	nv = build(
		`E1 q 0 VALUE {IF(V(s) > 0.5 & V(a,b) <= V(c)*2, IF(V(s) > 0.5, 1, 2), 0)}\n` +
		`R1 q 0 1k\nR2 a b 1k\nR3 b c 1k\nR4 c 0 1k\n.tran 1u 1m 0 20n`,
	)
	testing.expect_value(t, strings.count(nv.text, "$bound_step("), 2)
	testing.expect(
		t,
		strings.contains(nv.text, "vspice_d = (V(n3,n4))-(V(n5)*2.0);") ||
		strings.contains(nv.text, "vspice_d = (V(n3,n4))-(V(n5)*2);"),
		nv.text,
	)
	testing.expect(t, strings.contains(nv.text, "maxstep=2e-08"), nv.text) // its own
	// without IF(): the ideal sources, the step as the maxstep
	nv = build(`E2 f 0 VALUE {V(s)/2}\nR2 f 0 1k\n.tran 1u 1m`)
	testing.expect(t, !strings.contains(nv.text, "`define VSPICE_SMOOTH"), nv.text)
	testing.expect(t, strings.contains(nv.text, "maxstep=1e-06"), nv.text)
}

// The nets of a part's first two pins.
pin_nets :: proc(s: ^C.Schematic, ci := 0) -> (a, b: int) {
	ni := C.nets_build(s)
	return ni.pin_net[ci][0], ni.pin_net[ci][1]
}

@(test)
part_onto_wire :: proc(t: ^testing.T) {
	setup()
	// on a plain wire: in series
	s := one_resistor()
	append(&s.wires, C.Wire{a = {16, -32}, b = {16, 160}})
	C.cut_wires_at_part(&s, 0, {s.wires[0]})
	a, b := pin_nets(&s)
	testing.expect(t, a != b, "in series, not shorted")
	testing.expect_value(t, len(s.wires), 2)

	// a branch and a label between the pins: each stays on one side, nothing is left open
	s = one_resistor()
	append(
		&s.wires, C.Wire{a = {16, -32}, b = {16, 32}}, C.Wire{a = {16, 32}, b = {16, 160}},
		C.Wire{a = {16, 32}, b = {200, 32}},
	)
	append(&s.flags, C.Flag{name = "out", pos = {16, 80}})
	C.cut_wires_at_part(&s, 0, {s.wires[0], s.wires[1]})
	a, b = pin_nets(&s)
	ni := C.nets_build(&s)
	testing.expect(t, a != b, "in series with a branch under it")
	testing.expect_value(t, ni.point_net[{200, 32}], a)
	testing.expect_value(t, ni.flag_net[0], b)

	// another part's pin between its pins
	s = one_resistor()
	append(&s.comps, C.Comp{sym = "res", ref = "R2", value = "1k", pos = {0, 32}}) // pins at 48 and 128
	append(&s.wires, C.Wire{a = {16, -32}, b = {16, 160}})
	C.cut_wires_at_part(&s, 0, {s.wires[0]})
	a, b = pin_nets(&s)
	testing.expect(t, a != b, "in series with another part's pin under it")

	// pins that were joined before the move stay joined
	s = one_resistor()
	append(&s.wires, C.Wire{a = {16, -32}, b = {16, 160}})
	C.cut_wires_at_part(&s, 0, {s.wires[0]}, &s, 0)
	testing.expect_value(t, len(s.wires), 1)

	// wires that are not under it are left alone: one pin on a wire
	s = one_resistor()
	append(&s.wires, C.Wire{a = {-64, 16}, b = {64, 16}})
	C.cut_wires_at_part(&s, 0, {s.wires[0]})
	testing.expect_value(t, len(s.wires), 1)
}

@(test)
place_onto_wire :: proc(t: ^testing.T) {
	setup()
	res := C.symbol_find("res")
	for mirror in ([2]bool{false, true}) do for rot in 0 ..< u8(4) do for vertical in ([2]bool{false, true}) {
		s: C.Schematic
		end := C.P{0, 320} if vertical else C.P{320, 0}
		append(&s.wires, C.Wire{a = end, b = {0, 0}})
		m := [2]f32{5, 163} if vertical else [2]f32{163, 5}
		pos, r, ok := C.place_on_wire(&s, res, m, rot, mirror, 16)
		testing.expect(t, ok, "a place on the wire")
		append(&s.comps, C.Comp{sym = "res", ref = "R1", pos = pos, rot = r, mirror = mirror})
		C.cut_wires_at_part(&s, 0, {s.wires[0]})
		ni := C.nets_build(&s)
		a, b := ni.pin_net[0][0], ni.pin_net[0][1]
		z, e := ni.point_net[{0, 0}], ni.point_net[end]
		testing.expect(
			t, a != b && z != e && (a == z || a == e) && (b == z || b == e), "in series between the wire's ends",
		)
	}
	// clear of a branch; not where there is no room or no wire
	s: C.Schematic
	append(&s.wires, C.Wire{a = {0, 0}, b = {320, 0}}, C.Wire{a = {160, 0}, b = {160, 64}})
	pos, r, ok := C.place_on_wire(&s, res, {150, 0}, 0, false, 16)
	testing.expect(t, ok)
	c := C.Comp{sym = "res", pos = pos, rot = r}
	p0, p1 := C.comp_pin(&c, res, 0), C.comp_pin(&c, res, 1)
	testing.expect_value(t, max(p0.x, p1.x), 160)
	_, _, ok = C.place_on_wire(&s, res, {160, 40}, 0, false, 16)
	testing.expect(t, !ok, "a wire shorter than the part")
	_, _, ok = C.place_on_wire(&s, res, {60, 40}, 0, false, 16)
	testing.expect(t, !ok, "no wire there")
}

// A tone above the band of a long waveform's spectrum does not show in it as a lower one.
@(test)
fft_no_folding :: proc(t: ^testing.T) {
	N :: 40_000
	ts, ys := make([]f64, N, context.temp_allocator), make([]f64, N, context.temp_allocator)
	for i in 0 ..< N {
		ts[i] = f64(i) / N
		ys[i] = math.sin(2 * math.PI * 100 * ts[i]) + math.sin(2 * math.PI * 4196 * ts[i])
	}
	sp, ok := C.spectrum_of(ts, ys, 0, 1, C.fft_window_index("hann"), max_n = 4096)
	defer {delete(sp.f); delete(sp.amp)}
	testing.expect(t, ok && sp.n == 4096)
	for a, k in sp.amp {
		if abs(k - 100) <= 2 do continue
		testing.expectf(t, a < 1e-3, "%v Hz: %v", sp.f[k], a)
	}
	testing.expectf(t, abs(sp.amp[100] - 1) < 0.01, "the 100 Hz tone: %v", sp.amp[100])
}

// Which engine a simulator of settings.edn is: said there (:engine), else told by its netlist
// language, its key and its program.
@(test)
engine_of_a_simulator :: proc(t: ^testing.T) {
	setup()
	for x in ([?]struct{id: string, e: C.Engine}{{"ngspice", .Ngspice}, {"xyce", .Xyce}, {"vacask", .Vacask}}) {
		testing.expect_value(t, C.simulator_def(x.id).engine, x.e)
	}
	guess :: proc(id, program: string, d := C.Dialect.Spice) -> C.Engine {return C.engine_guess(id, {program}, d)}
	testing.expect_value(t, guess("mine", "/opt/bin/ngspice_con"), C.Engine.Ngspice)
	testing.expect_value(t, guess("mine", "Xyce"), C.Engine.Xyce)
	testing.expect_value(t, guess("ngspice", "/opt/Xyce/run-spice.sh"), C.Engine.Ngspice)
	testing.expect_value(t, guess("mine", "run.sh", .Vacask), C.Engine.Vacask)
	testing.expect_value(t, guess("mine", "run.sh"), C.Engine.Other)
	testing.expect_value(t, C.engine_guess("mine", nil, .Spice), C.Engine.Other)
	// their names in the results
	testing.expect_value(t, C.ENGINES[.Ngspice].net("Ωm"), "__m")
	testing.expect_value(t, C.ENGINES[.Xyce].net("OUT"), "out")
}
