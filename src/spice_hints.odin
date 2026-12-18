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

import "core:strings"

// Syntax hints: while SPICE text is typed (a directive, a part's value), the syntax of the
// card or source function at the cursor is shown under it, the parameter being typed lit:
// ".tran Tstep Tstop [Tstart] …" once ".tran" is typed, "PULSE(V1 V2 Td …)" inside PULSE(.
// The table below is also what the part editor's source fields are named from.

Syntax_Arg :: struct {
	name:  string, // "Tstop", "[Tmax]" (optional), "[AT=t]" (a keyword: matched by AT=)
	about: string,
}

Syntax :: struct {
	name:   string, // ".tran" (a card), "PULSE" (a function: its arguments in brackets)
	alias:  string, // another name of it (".measure", "SINE")
	about:  string,
	args:   []Syntax_Arg,
	repeat: int, // the last so many positional arguments repeat (PWL's time-value pairs)
}

SYNTAX_CARDS := [?]Syntax {
	{".tran", "", "transient analysis", {{"Tstep", "printing step"}, {"Tstop", "stop time"}, {"[Tstart]", "time results start being saved"}, {"[Tmax]", "largest time step"}, {"[UIC]", "use the initial conditions, skip the operating point"}}, 0},
	{".ac", "", "small-signal frequency sweep", {{"DEC|OCT|LIN", "points per decade, per octave, or in all"}, {"Npoints", "number of points"}, {"Fstart", "start frequency"}, {"Fstop", "stop frequency"}}, 0},
	{".dc", "", "DC sweep of a source or parameter", {{"Source", "source swept"}, {"Start", "first value"}, {"Stop", "last value"}, {"Step", "increment"}, {"[Source2]", "a second source, swept outside the first"}, {"[Start2]", "its first value"}, {"[Stop2]", "its last value"}, {"[Step2]", "its increment"}}, 0},
	{".op", "", "DC operating point", {}, 0},
	{".noise", "", "noise analysis", {{"V(out[,ref])", "output node"}, {"Source", "input source"}, {"DEC|OCT|LIN", "points per decade, per octave, or in all"}, {"Npoints", "number of points"}, {"Fstart", "start frequency"}, {"Fstop", "stop frequency"}, {"[Npts_summary]", "noise summary every so many points"}}, 0},
	{".tf", "", "DC transfer function", {{"Output", "V(node) or I(source)"}, {"Source", "input source"}}, 0},
	{".four", "", "Fourier analysis of a transient", {{"Freq", "fundamental frequency"}, {"Output", "V(node), more may follow"}}, 1},
	{".fra", "", "frequency response from transients (loop stability)", {{"[DEC|OCT|LIN]", "points per decade, per octave, or in all"}, {"[Npoints]", "number of points (default 10 a decade)"}, {"Fstart", "start frequency"}, {"Fstop", "stop frequency"}, {"[amp=]", "injected amplitude"}, {"[settle=]", "time to settle before measuring"}, {"[cycles=]", "cycles measured"}, {"[dtmax=]", "largest time step"}}, 0},
	{".param", "", "parameters", {{"Name=Value", "a parameter; more may follow"}}, 1},
	{".func", "", "a user function", {{"Name(args)={expr}", "e.g. sq(x)={x*x}"}}, 0},
	{".meas", ".measure", "a measurement on the results", {{"TRAN|AC|DC", "analysis"}, {"Name", "result's name"}, {"FIND|MAX|MIN|AVG|RMS|PP|INTEG|FREQ|TRIG", "what is measured"}, {"Expr", "e.g. V(out)"}, {"[AT=x]", "FIND: where"}, {"[FROM=x]", "start of the range"}, {"[TO=x]", "end of the range"}, {"[VAL=v]", "TRIG/TARG: level"}, {"[RISE=n|FALL=n|CROSS=n]", "TRIG/TARG: which crossing"}}, 0},
	{".step", "", "a run per value", {{"PARAM|TEMP|DEC|OCT", "what is stepped (dec/oct: then param)"}, {"Name", "parameter (not for temp)"}, {"Start|LIST", "first value, or list then the values"}, {"Stop", "last value"}, {"Step", "increment (dec/oct: points)"}}, 0},
	{".plot", "", "traces shown after every run", {{"Expr", "e.g. V(out), I(R1); separated by commas"}}, 1},
	{".include", ".inc", "reads a file of models or netlist lines", {{"File", "path, relative to the schematic"}}, 0},
	{".lib", "", "reads a section of a library file", {{"File", "path, relative to the schematic"}, {"[Section]", "the section's name"}}, 0},
	{".model", "", "a device model", {{"Name", "model's name"}, {"Type(params)", "e.g. D(Is=1e-14 N=1.8), NMOS(…)"}}, 0},
	{".subckt", "", "a subcircuit (ends with .ends)", {{"Name", "subcircuit's name"}, {"Nodes…", "its pins"}, {"[PARAMS: p=v …]", "its parameters"}}, 0},
	{".ic", "", "initial conditions", {{"V(node)=Value", "more may follow"}}, 1},
	{".nodeset", "", "operating point guesses", {{"V(node)=Value", "more may follow"}}, 1},
	{".options", ".option", "simulator options", {{"Name=Value", "e.g. reltol=1e-4; more may follow"}}, 1},
	{".temp", "", "temperature (°C)", {{"Temp", "several: a run each"}}, 1},
	{".save", "", "the vectors saved", {{"Vector", "e.g. V(out), I(R1)"}}, 1},
}

SYNTAX_FUNCS := [?]Syntax {
	{"PULSE", "", "pulse source", {{"V1", "initial"}, {"V2", "pulsed"}, {"Tdelay", "delay"}, {"Trise", "rise time"}, {"Tfall", "fall time"}, {"Ton", "pulse width"}, {"Tperiod", "period"}, {"Ncycles", "pulses (0: no end)"}}, 0},
	{"SIN", "SINE", "sine source", {{"Voffset", "offset"}, {"Vamp", "amplitude"}, {"Freq", "frequency"}, {"Tdelay", "delay"}, {"Theta", "damping"}, {"Phase", "degrees"}}, 0},
	{"EXP", "", "exponential source", {{"V1", "initial"}, {"V2", "pulsed"}, {"Td1", "rise delay"}, {"Tau1", "rise time constant"}, {"Td2", "fall delay"}, {"Tau2", "fall time constant"}}, 0},
	{"PWL", "", "piecewise-linear source", {{"T1", "a time"}, {"V1", "the value at it"}}, 2},
	{"SFFM", "", "single-frequency FM source", {{"Voffset", "offset"}, {"Vamp", "amplitude"}, {"Fcarrier", "carrier frequency"}, {"MDI", "modulation index"}, {"Fsignal", "signal frequency"}}, 0},
	{"AM", "", "amplitude-modulated source", {{"Vamp", "amplitude"}, {"Voffset", "offset"}, {"Fmod", "modulating frequency"}, {"Fcarrier", "carrier frequency"}, {"Tdelay", "delay"}}, 0},
}

syntax_find :: proc(name: string, card: bool) -> ^Syntax {
	l := lower(name)
	list := SYNTAX_CARDS[:] if card else SYNTAX_FUNCS[:]
	for &s in list do if lower(s.name) == l || (len(s.alias) > 0 && lower(s.alias) == l) do return &s
	return nil
}

// A keyword argument's names, "[RISE=n|FALL=n]" -> "rise", "fall"; none for a positional one
// ("Name=Value" is one: a keyword is optional, in brackets).
@(private = "file")
syntax_keys :: proc(a: Syntax_Arg) -> []string {
	if !strings.has_prefix(a.name, "[") || !strings.contains_rune(a.name, '=') do return nil
	out := make([dynamic]string, context.temp_allocator)
	for alt in strings.split(strings.trim(a.name, "[]"), "|", context.temp_allocator) {
		if k := strings.index_byte(alt, '='); k > 0 do append(&out, lower(alt[:k]))
	}
	return out[:]
}

// The argument a word that names a keyword ("AT=1m") is, or -1.
@(private = "file")
syntax_keyword :: proc(s: ^Syntax, word: string) -> int {
	k := strings.index_byte(word, '=')
	if k <= 0 do return -1
	w := lower(word[:k])
	for a, i in s.args do for key in syntax_keys(a) do if key == w do return i
	return -1
}

// The argument the cursor is in, for the text from the card's name (or the function's bracket)
// to the cursor; -1 when it is past the arguments. Words are split at spaces and commas
// outside brackets; a keyword word counts as its own argument, the others by position.
@(private = "file")
syntax_arg_index :: proc(s: ^Syntax, text: string) -> int {
	words := make([dynamic]string, context.temp_allocator)
	depth, start := 0, -1
	for i in 0 ..< len(text) {
		c := text[i]
		if depth == 0 && (c == ' ' || c == '\t' || c == ',') {
			if start >= 0 do append(&words, text[start:i])
			start = -1
			continue
		}
		if start < 0 do start = i
		switch c {
		case '(', '{': depth += 1
		case ')', '}': depth = max(0, depth - 1)
		}
	}
	current := text[start:] if start >= 0 else ""
	if k := syntax_keyword(s, current); k >= 0 do return k
	pos := 0
	for w in words do if syntax_keyword(s, w) < 0 do pos += 1
	positional := make([dynamic]int, context.temp_allocator)
	for a, i in s.args do if syntax_keys(a) == nil do append(&positional, i)
	n := len(positional)
	if pos < n do return positional[pos]
	if s.repeat > 0 && s.repeat <= n do return positional[n - s.repeat + (pos - n) % s.repeat]
	// past the positional ones: a keyword being typed ("FR" of FROM=)
	if len(current) > 0 {
		w := lower(current)
		for a, i in s.args do for key in syntax_keys(a) do if strings.has_prefix(key, w) do return i
	}
	return -1
}

// The card or function the end of before (the text up to the cursor) is in, and its argument
// there (-1: none, as while its name is typed).
syntax_at :: proc(before: string) -> (s: ^Syntax, arg: int, ok: bool) {
	// the line, with the lines it continues ("+")
	lines := strings.split(before, "\n", context.temp_allocator)
	k := len(lines) - 1
	line := lines[k]
	for k > 0 && strings.has_prefix(strings.trim_left_space(line), "+") {
		k -= 1
		line = tcat(lines[k], " ", strings.trim_left_space(line)[1:])
	}
	// the brackets open at the cursor, the name before each
	Open :: struct {at: int, name: string}
	open := make([dynamic]Open, context.temp_allocator)
	for i in 0 ..< len(line) {
		switch line[i] {
		case '(', '{':
			j := i
			for j > 0 && (line[j - 1] == ' ' || line[j - 1] == '\t') do j -= 1
			e := j
			for j > 0 && is_ident_char(line[j - 1]) do j -= 1
			append(&open, Open{i, line[j:e] if line[i] == '(' else ""})
		case ')', '}':
			if len(open) > 0 do pop(&open)
		}
	}
	// a source function: the innermost one the cursor is in
	#reverse for o in open {
		if f := syntax_find(o.name, false); f != nil do return f, syntax_arg_index(f, line[o.at + 1:]), true
	}
	// a card
	t := strings.trim_left_space(line)
	if !strings.has_prefix(t, ".") do return nil, -1, false
	e := 0
	for e < len(t) && t[e] != ' ' && t[e] != '\t' do e += 1
	c := syntax_find(t[:e], true)
	if c == nil do return nil, -1, false
	if e == len(t) do return c, -1, true
	return c, syntax_arg_index(c, t[e:]), true
}

// The hint drawn at the end of the frame (over everything but menus): set by syntax_hint.
@(private = "file")
hint_now: struct {
	s:   ^Syntax,
	arg: int,
	at:  Rect, // the cursor
}

// The syntax hint of field id_s, when it is being edited: its card or function at the cursor.
syntax_hint :: proc(id_s: string) {
	if !field_focused(id_s) do return
	before := string(ui.edit_buf[:clamp(ui.edit_cur, 0, len(ui.edit_buf))])
	if s, arg, ok := syntax_at(before); ok do hint_now = {s, arg, ui.edit_caret}
}

draw_syntax_hint :: proc() {
	if hint_now.s == nil do return
	defer hint_now = {}
	s, arg := hint_now.s, hint_now.arg
	func := !strings.has_prefix(s.name, ".")
	sz := fs(0.9)
	// the syntax, in parts: the argument being typed lit
	Part :: struct {text: string, lit: bool}
	parts := make([dynamic]Part, context.temp_allocator)
	append(&parts, Part{tcat(s.name, "(" if func else ""), false})
	for a, i in s.args {
		if i > 0 || !func do append(&parts, Part{" ", false})
		append(&parts, Part{a.name, i == arg})
	}
	if s.repeat > 0 do append(&parts, Part{" …", false})
	if func do append(&parts, Part{")", false})
	about := s.about
	if arg >= 0 && arg < len(s.args) do about = tcat(s.args[arg].name, ": ", s.args[arg].about)
	w: f32 = 0
	for p in parts do w += mono_w(p.text, sz)
	w = max(w, text_w(about, sz)) + 16
	h := 2 * (sz + 4) + 10
	c := hint_now.at
	x := clampf32(c.x - 8, 4, max(4, screen_w() - w - 4))
	y := c.y + c.h + 4
	if y + h > screen_h() do y = c.y - h - 4
	r := Rect{x, y, w, h}
	fill_round({r.x + 2, r.y + 2, r.w, r.h}, th.shadow, 4)
	fill_round(r, th.popup, 4)
	stroke_round(r, th.border, 4)
	px := x + 8
	for p in parts {
		draw_mono(p.text, px, y + 5, th.accent if p.lit else th.fg, sz)
		pw := mono_w(p.text, sz)
		if p.lit do fill({px, y + 5 + sz + 1, pw, 1.5}, th.accent)
		px += pw
	}
	draw_text(about, x + 8, y + 5 + sz + 4, th.muted, sz)
}
