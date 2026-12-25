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
import "core:strings"

// The values of resistors, capacitors and inductors as every simulator reads them. SPICE takes
// a number up to the first letters and ignores the rest: "4k7" is 4k to ngspice, "1,5k" is 5k,
// "1k 5%" is 5 Ω and no value a short circuit, all without a word. What is meant for certain is
// written as SPICE has it ("4k7": 4.7k, "47R": 47); the rest is an error with the correct form.

// A resistor's, capacitor's or inductor's value (kind 'r', 'c' or 'l') as SPICE reads it. err:
// what is wrong with it and the correct form; warn: a number that is probably not the one meant.
// Models, expressions and what follows the value ("IC=1", "TC=0.01") stay as they are.
passive_value :: proc(kind: u8, value: string, vacask: bool) -> (v, warn, err: string) {
	v = strings.trim_space(value[:inline_comment_at(value)])
	EXAMPLES := [?]string{"1k", "100n", "10u"}
	example := EXAMPLES[0 if kind == 'r' else 1 if kind == 'c' else 2]
	if len(v) == 0 do return v, "", tcat("no value. Correct: ", example)
	// "R=1k": VACASK's lines have the name already, and ngspice reads "R=4k7" as "4k7"
	if v[0] | 0x20 == kind {
		if r := strings.trim_left_space(v[1:]); strings.has_prefix(r, "=") {
			r = strings.trim_left_space(r[1:])
			if vacask || !strings.has_prefix(r, "{") do v = r
		}
	}
	ws := value_words(v)
	if len(ws) == 0 || !(ws[0][0] >= '0' && ws[0][0] <= '9' || strings.index_byte(".+-", ws[0][0]) >= 0) do return
	first := passive_number(kind, ws[0])
	if !is_number_token(first) {
		if k := strings.index_byte(first, ','); k > 0 {
			correct := tcat(first[:k], ".", first[k + 1:])
			return v, "", fmt.tprintf(
				"\"%s\": SPICE's decimal point is a \".\". Correct: %s", ws[0],
				correct if is_number_token(correct) else example,
			)
		}
		// "1k*2": the simulator says
		for ch in first do if !(ch == '.' || ch >= 0x80 || is_ident_char(u8(ch))) do return
		return v, "", fmt.tprintf(
			"\"%s\" is not a number SPICE reads. Correct: %s, or an {{expression}}", ws[0], example,
		)
	}
	if len(ws) > 1 {
		// "1 k", "1 000", "1k 5%", "10u 16V"
		scale := passive_unit(ws[1])
		thousands := len(ws[1]) == 3 && strings.trim_left(ws[1], "0123456789") == "" &&
			strings.trim_left(first, "0123456789") == ""
		if scale || thousands {
			return v, "", fmt.tprintf(
				"\"%s %s\": a value has no space in it. Correct: %s%s", ws[0], ws[1], first, ws[1],
			)
		}
		if ws[1][0] >= '0' && ws[1][0] <= '9' {
			return v, "", fmt.tprintf(
				"\"%s %s\": SPICE takes one number (a tolerance or a rating is a field of its own). Correct: %s", ws[0],
				ws[1], first,
			)
		}
	}
	x, _ := number_alone(first)
	i, _ := scan_number(first)
	unit := first[i:]
	switch {
	case kind == 'r' && strings.has_prefix(unit, "M") && !strings.equal_fold(unit[:min(3, len(unit))], "meg"):
		warn = fmt.tprintf(
			"\"%s\" is %s in SPICE, whose m and M are both milli. For a megohm: %sMeg", ws[0], fmt_eng(x, "Ω"),
			first[:i],
		)
	case kind != 'r' && unit == "F":
		warn = fmt.tprintf(
			"\"%s\" is %s in SPICE, whose f and F are both femto. For a farad: %s", ws[0], fmt_eng(x, "F"), first[:i],
		)
	}
	// VACASK has no resistor of 0 Ω ("Value is too small")
	if vacask && kind == 'r' && abs(x) < 1e-6 do first = "1u"
	at := strings.index(v, ws[0])
	v = tcat(v[:at], first, v[at + len(ws[0]):])
	for w in ws[1:] do if len(w) > 4 && strings.equal_fold(w[:4], "tol=") { 	// LTspice's: noted, not simulated
		v, _ = strings.replace(v, w, "", 1, context.temp_allocator)
		v = strings.trim_space(v)
	}
	return
}

// "4k7", "1R5" and "47R", as parts are marked, as 4.7k, 1.5 and 47; an Ω after the number dropped
// (Xyce stops at it).
@(private = "file")
passive_number :: proc(kind: u8, word: string) -> string {
	w, _ := strings.replace_all(word, "\u2126", OHM, context.temp_allocator)
	w = strings.trim_suffix(w, OHM)
	a := 0
	for a < len(w) && (w[a] >= '0' && w[a] <= '9' || (a == 0 && (w[a] == '-' || w[a] == '+'))) do a += 1
	if a == 0 || a == len(w) || !(w[a - 1] >= '0' && w[a - 1] <= '9') do return w
	n := 0
	if strings.has_prefix(w[a:], OHM) do n = len(OHM)
	if kind == 'r' && w[a] | 0x20 == 'r' do n = 1
	unit := n > 0
	if !unit do _, n = si_prefix(w[a:], true)
	rest := w[a + n:]
	if n == 0 || strings.trim_left(rest, "0123456789") != "" do return w
	if len(rest) == 0 do return w[:a] if unit else w
	return tcat(w[:a], ".", rest, "" if unit else w[a:a + n])
}

@(private = "file")
OHM :: "\u03a9" // Ω, the letter; "\u2126" is the unit's own character

// A scale factor alone, with or without its unit: "k", "nF", "Meg", "ohm".
@(private = "file")
passive_unit :: proc(w: string) -> bool {
	_, n := si_prefix(w, true)
	switch w[n:] {
	case "": return n > 0
	case "F", "H", OHM, "\u2126", "ohm", "Ohm", "ohms": return true
	}
	return false
}

// A schematic with the values of its resistors, capacitors and inductors, and of those in its
// directives, as passive_value reads them (itself when all are).
passive_values_read :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def) -> ^Schematic {
	vacask := sim.dialect == .Vacask
	sr := sch_draft(s)
	changed := false
	read :: proc(nl: ^Netlist, name: string, kind: u8, value: string, vacask: bool) -> string {
		// a model or subcircuit named like a number (a capacitor "10TPB33M")
		first, _, _ := strings.partition(strings.trim_space(value), " ")
		if len(first) > 0 && model_lookup(first, nl.local) != nil do return value
		v, warn, err := passive_value(kind, value, vacask)
		if len(warn) > 0 do append(&nl.warnings, fmt.tprintf("%s: %s", name, warn))
		if len(err) > 0 do append(&nl.errors, fmt.tprintf("%s: %s", name, err))
		return v if len(err) == 0 else value
	}
	for &c in sr.comps {
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part || len(sym.pins) != 2 || len(sym.prefix) != 1 ||
				strings.index_byte("RCLrcl", sym.prefix[0]) < 0 {
			continue
		}
		if !strings.contains(sym.spice, "{value}") do continue
		if v := read(nl, c.ref, sym.prefix[0] | 0x20, c.value, vacask); v != c.value do c.value, changed = v, true
	}
	for &t in sr.texts {
		if !t.directive || strings.has_prefix(strings.trim_left_space(t.text), "#") do continue
		lines := split_lines(t.text)
		control := false
		edited := false
		for &l in lines {
			cmd := directive_cmd(l)
			if cmd == ".control" do control = true
			if cmd == ".endc" do control = false
			e := strings.trim_left_space(l)
			if control || len(e) == 0 || strings.index_byte("RCLrcl", e[0]) < 0 do continue
			value := after_words(e, 3)
			if len(value) == 0 || value[0] == ';' do continue // (on a "+" line after it)
			name, _, _ := strings.partition(e, " ")
			if v := read(nl, name, e[0] | 0x20, value, vacask); v != value {
				l = tcat(e[:len(strings.trim_right_space(e)) - len(value)], v)
				edited = true
			}
		}
		if edited do t.text, changed = strings.join(lines, "\n", context.temp_allocator), true
	}
	return sr if changed else s
}
