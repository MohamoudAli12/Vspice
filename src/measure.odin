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

// .meas: measurements on the results of a run, computed from the data. ngspice's own .meas
// needs its control language and does not work with a raw file in batch mode, so Vspice measures
// itself, the same way for every simulator:
//   .meas tran NAME MAX|MIN|AVG|RMS|PP|INTEG EXPR [FROM=x] [TO=x]
//   .meas tran NAME FREQ EXPR [FROM=x] [TO=x]   (a transient's: its cycles per second, signal_freq)
//   .meas tran NAME FIND|DERIV EXPR AT=x
//   .meas tran NAME FIND|DERIV EXPR WHEN EXPR=v [RISE=n|FALL=n|CROSS=n] [TD=x] [FROM=x] [TO=x]
//   .meas tran NAME WHEN EXPR=v [RISE=n|FALL=n|CROSS=n] [TD=x] [FROM=x] [TO=x]
//   .meas tran NAME TRIG EXPR VAL=v [RISE=n|FALL=n|CROSS=n] TARG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
//   .meas tran NAME PARAM='EXPR'   (of the measurements before it, by their names)
// tran, ac and dc name the analysis. x is the analysis's first vector (time, frequency, sweep).
// A complex result is measured by its magnitude; use db() or mag() in EXPR to choose another.
// TRIG/TARG give the time from the trigger's crossing to the target's crossing after it. WHEN
// gives the point where EXPR crosses v (or another expression: WHEN V(a)=V(b)); FIND and DERIV
// the value and the slope there. A count may be LAST: the last crossing.
// .four is measured the same way, a measurement per output (four_parse):
//   .four FREQ [NHARM] [NPERIODS] EXPR …
// the harmonics of FREQ and the total harmonic distortion of each EXPR over the last NPERIODS
// periods of the transient (1 by default; -1: every whole period of the run), NHARM harmonics
// (9 by default).

Meas_Edge :: enum u8 {Cross, Rise, Fall}

// One .meas result, as the measurement table shows it.
Meas_Row :: struct {
	name, measure, result, analysis: string, // "vmax", "MAX V(out)", "993 mV at 5 µs", "Transient Analysis"
}

delete_meas_row :: proc(row: Meas_Row) {
	delete(row.name)
	delete(row.measure)
	delete(row.result)
	delete(row.analysis)
}

Meas :: struct {
	name, analysis, op: string,
	expr, targ:         string, // the measured expression; for TRIG/TARG the trigger and the target
	from, to, at:       f64,
	has_from, has_to:   bool,
	val, targ_val:      f64,
	edge, targ_edge:    Meas_Edge,
	n, targ_n:          int, // which crossing, from 1 (-1: the last)
	cond:               string, // WHEN: the expression whose crossing of val is the point (FIND, DERIV: "" with AT=)
	td:                 f64, // WHEN: crossings before it are not counted
	freq:               f64, // FOUR: the fundamental
	nharm, nperiods:    int, // FOUR: harmonics, periods (-1: all of them)
}

MEAS_CORRECT :: "Correct: .meas tran vmax MAX V(out)"
FOUR_MAX_HARMONICS :: 1000
FOUR_CORRECT :: "Correct: .four 1k V(out) (or .four 1k 9 1 V(out): 9 harmonics over the last period)"
FOUR_CARD :: ".four " // how a .four line is marked among the measurement lines (meas_items)
MEAS_TRIG_CORRECT :: "Correct: .meas tran delay TRIG V(in) VAL=0.5 RISE=1 TARG V(out) VAL=0.9 RISE=1"
MEAS_WHEN_CORRECT :: "Correct: .meas tran t1 WHEN V(out)=2.5 RISE=1"

// Splits at spaces that are outside parentheses: V(a, b) and V(out) * 2 keep their spaces inside.
meas_tokens :: proc(s: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	depth, start := 0, -1
	for i in 0 ..< len(s) + 1 {
		c: u8 = 0
		if i < len(s) do c = s[i]
		if c == '(' do depth += 1
		if c == ')' do depth -= 1
		if i == len(s) || ((c == ' ' || c == '\t') && depth == 0) {
			if start >= 0 {
				append(&out, s[start:i])
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	return out[:]
}

// Words that end an expression in a measurement.
meas_is_option :: proc(tok: string) -> bool {
	u := upper(tok)
	if u == "TRIG" || u == "TARG" || u == "WHEN" do return true
	// WORD=value: an option, whatever the word (an unknown one is reported as such)
	eq := strings.index_byte(tok, '=')
	if eq <= 0 do return false
	for ch in tok[:eq] do if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_') do return false
	return !(tok[eq - 1] == '<' || tok[eq - 1] == '>' || tok[eq - 1] == '!')
}

// The expression from token i up to the next option word, and the index after it.
meas_expr :: proc(t: []string, i: int) -> (string, int) {
	j := i
	for j < len(t) && !meas_is_option(t[j]) do j += 1
	return strings.join(t[i:j], " ", context.temp_allocator), j
}

// The number after a "KEY=" word.
meas_number :: proc(tok, key: string) -> (f64, bool) {
	return parse_eng(tok[len(key):])
}

// VAL= with an optional RISE=, FALL= or CROSS= (the first crossing when none is given).
meas_crossing :: proc(t: []string, i: int, what: string) -> (val: f64, edge: Meas_Edge, n, next: int, err: string) {
	if i >= len(t) || !strings.has_prefix(upper(t[i]), "VAL=") {
		return 0, .Cross, 0, i, fmt.tprintf("%s needs VAL=, the level it crosses. %s", what, MEAS_TRIG_CORRECT)
	}
	v, ok := meas_number(t[i], "VAL=")
	if !ok do return 0, .Cross, 0, i, fmt.tprintf("\"%s\" is not a level. %s", t[i], MEAS_TRIG_CORRECT)
	next = i + 1
	edge, n = .Cross, 1
	if next < len(t) {
		e, k, is, e2 := meas_edge_word(t[next], MEAS_TRIG_CORRECT)
		if len(e2) > 0 do return 0, .Cross, 0, i, e2
		if is {
			edge, n = e, k
			next += 1
		}
	}
	return v, edge, n, next, ""
}

// A RISE=n, FALL=n or CROSS=n word (n from 1, or LAST: -1); is = false for another word.
meas_edge_word :: proc(tok, correct: string) -> (edge: Meas_Edge, n: int, is: bool, err: string) {
	u := upper(tok)
	key: string
	switch {
	case strings.has_prefix(u, "RISE="): key, edge = "RISE=", .Rise
	case strings.has_prefix(u, "FALL="): key, edge = "FALL=", .Fall
	case strings.has_prefix(u, "CROSS="): key, edge = "CROSS=", .Cross
	case: return .Cross, 0, false, ""
	}
	if u[len(key):] == "LAST" do return edge, -1, true, ""
	k, ok := meas_number(tok, key)
	if !ok || k < 1 || k != math.floor(k) {
		return edge, 0, true, fmt.tprintf("\"%s\" needs a count of 1 or more, or LAST. %s", tok, correct)
	}
	return edge, int(k), true, ""
}

// A FROM=x or TO=x word into m; is = false for another word, ok = false when x is not a number.
meas_range_word :: proc(m: ^Meas, tok: string) -> (is, ok: bool) {
	u := upper(tok)
	switch {
	case strings.has_prefix(u, "FROM="):
		m.from, ok = meas_number(tok, "FROM=")
		m.has_from = true
	case strings.has_prefix(u, "TO="):
		m.to, ok = meas_number(tok, "TO=")
		m.has_to = true
	case: return false, false
	}
	return true, ok
}

// The words after WHEN: EXPR=v or EXPR=EXPR, then the crossing's count, TD=, FROM= and TO=
// (meas_edge_word, meas_range_word). Into m.cond, m.val and the others; the index after them.
meas_when :: proc(m: ^Meas, t: []string, i: int) -> (next: int, err: string) {
	is_opt :: proc(tok: string) -> bool {
		u := upper(tok)
		for k in ([?]string{"RISE=", "FALL=", "CROSS=", "TD=", "FROM=", "TO="}) {
			if strings.has_prefix(u, k) do return true
		}
		return false
	}
	j := i
	for j < len(t) && (j == i || !is_opt(t[j])) do j += 1
	cond := strings.join(t[i:j], " ", context.temp_allocator)
	// the "=" of the condition, not of <=, >=, == or !=
	eq := -1
	depth := 0
	for k in 0 ..< len(cond) {
		switch cond[k] {
		case '(': depth += 1
		case ')': depth -= 1
		case '=':
			before := cond[k - 1] if k > 0 else ' '
			after := cond[k + 1] if k + 1 < len(cond) else ' '
			if depth == 0 && eq < 0 && !strings.contains_rune("<>!=", rune(before)) && after != '=' do eq = k
		}
	}
	if eq <= 0 || eq == len(cond) - 1 {
		return i, fmt.tprintf("WHEN needs an expression, \"=\" and a value. %s", MEAS_WHEN_CORRECT)
	}
	lhs, rhs := strings.trim_space(cond[:eq]), strings.trim_space(cond[eq + 1:])
	if v, num := parse_eng(rhs); num {
		m.cond, m.val = lhs, v
	} else do m.cond, m.val = tcat("(", lhs, ") - (", rhs, ")"), 0
	m.edge, m.n = .Cross, 1
	for ; j < len(t); j += 1 {
		if edge, n, is, e := meas_edge_word(t[j], MEAS_WHEN_CORRECT); is {
			if len(e) > 0 do return j, e
			m.edge, m.n = edge, n
		} else if strings.has_prefix(upper(t[j]), "TD=") {
			ok: bool
			if m.td, ok = meas_number(t[j], "TD="); !ok {
				return j, fmt.tprintf("\"%s\" is not a number. %s", t[j], MEAS_WHEN_CORRECT)
			}
		} else if in_range, ok := meas_range_word(m, t[j]); in_range {
			if !ok do return j, fmt.tprintf("\"%s\" is not a number. %s", t[j], MEAS_WHEN_CORRECT)
		} else do break
	}
	return j, ""
}

// Parses the arguments of a .meas line (without the word .meas).
meas_parse :: proc(args: string) -> (m: Meas, err: string) {
	t := meas_tokens(args)
	// PARAM='a/b' (its expression may have spaces in it)
	is_param := len(t) >= 3 && strings.has_prefix(upper(t[2]), "PARAM=")
	if len(t) < 4 && !is_param {
		return m, fmt.tprintf("needs an analysis, a name, a measurement and an expression. %s", MEAS_CORRECT)
	}
	m.analysis = lower(t[0])
	if m.analysis != "tran" && m.analysis != "ac" && m.analysis != "dc" {
		return m, fmt.tprintf("\"%s\" is not an analysis (tran, ac or dc). %s", t[0], MEAS_CORRECT)
	}
	if !is_identifier(t[1]) || (t[1][0] >= '0' && t[1][0] <= '9') {
		return m, fmt.tprintf("\"%s\" is not a name. %s", t[1], MEAS_CORRECT)
	}
	m.name = t[1]
	if is_param {
		m.op = "PARAM"
		e := strings.trim_space(strings.join(t[2:], " ", context.temp_allocator)[len("PARAM="):])
		if len(e) >= 2 &&
				((e[0] == '\'' && e[len(e) - 1] == '\'') || (e[0] == '"' && e[len(e) - 1] == '"') ||
				(e[0] == '{' && e[len(e) - 1] == '}')) {
			e = e[1:len(e) - 1]
		}
		m.expr = strings.trim_space(e)
		if len(m.expr) == 0 {
			return m, fmt.tprintf(
				"PARAM needs an expression of the measurements before it. Correct: .meas tran %s PARAM='vmax/vmin'",
				m.name,
			)
		}
		_, e2 := plot_check_expr(m.expr, "Correct: .meas tran ratio PARAM='vmax/vmin'")
		return m, e2
	}
	m.op = upper(t[2])
	i := 3
	switch m.op {
	case "MAX", "MIN", "AVG", "RMS", "PP", "INTEG", "FREQ":
		if m.op == "FREQ" && m.analysis != "tran" {
			return m, fmt.tprintf("FREQ measures a transient. Correct: .meas tran %s FREQ V(out) FROM=1m TO=2m", m.name)
		}
		m.expr, i = meas_expr(t, i)
		for i < len(t) {
			is, ok := meas_range_word(&m, t[i])
			if !is {
				return m, fmt.tprintf(
					"\"%s\" is not an option of %s. Correct: .meas tran %s %s V(out) FROM=0 TO=1m", t[i], m.op, m.name,
					m.op,
				)
			}
			if !ok {
				return m, fmt.tprintf(
					"\"%s\" is not a number. Correct: .meas tran %s %s V(out) FROM=0 TO=1m", t[i], m.name, m.op,
				)
			}
			i += 1
		}
	case "FIND", "DERIV":
		m.expr, i = meas_expr(t, i)
		if i < len(t) && upper(t[i]) == "WHEN" {
			e: string
			if i, e = meas_when(&m, t, i + 1); len(e) > 0 do return m, e
			break
		}
		if i >= len(t) || !strings.has_prefix(upper(t[i]), "AT=") {
			return m, fmt.tprintf(
				"%s needs AT=, the point to read, or WHEN. Correct: .meas tran %s %s V(out) AT=2m", m.op, m.name, m.op,
			)
		}
		at, ok := meas_number(t[i], "AT=")
		if !ok {
			return m, fmt.tprintf("\"%s\" is not a number. Correct: .meas tran %s %s V(out) AT=2m", t[i], m.name, m.op)
		}
		m.at = at
		i += 1
	case "WHEN":
		e: string
		if i, e = meas_when(&m, t, i); len(e) > 0 do return m, e
		m.expr = m.cond // what is read and checked
	case "TRIG":
		m.expr, i = meas_expr(t, i)
		v, edge, n, next, e := meas_crossing(t, i, "TRIG")
		if len(e) > 0 do return m, e
		m.val, m.edge, m.n, i = v, edge, n, next
		if i >= len(t) || upper(t[i]) != "TARG" {
			return m, fmt.tprintf(
				"TRIG needs TARG, the target crossing. Correct: .meas tran %s TRIG V(in) VAL=0.5 RISE=1 TARG V(out) " +
				"VAL=0.9 RISE=1",
				m.name,
			)
		}
		i += 1
		m.targ, i = meas_expr(t, i)
		tv, tedge, tn, tnext, e2 := meas_crossing(t, i, "TARG")
		if len(e2) > 0 do return m, e2
		m.targ_val, m.targ_edge, m.targ_n, i = tv, tedge, tn, tnext
	case:
		return m, fmt.tprintf(
			"\"%s\" is not a measurement (MAX MIN AVG RMS PP INTEG FREQ FIND DERIV WHEN TRIG PARAM=). %s", t[2],
			MEAS_CORRECT,
		)
	}
	if i < len(t) do return m, fmt.tprintf("\"%s\" is not part of the measurement. %s", t[i], MEAS_CORRECT)
	if len(m.expr) == 0 do return m, fmt.tprintf("needs an expression. %s", MEAS_CORRECT)
	for e in meas_exprs(&m) {
		if _, e2 := plot_check_expr(e, MEAS_CORRECT); len(e2) > 0 do return m, e2
	}
	return m, ""
}

// The expressions a measurement reads (its own, TARG's, WHEN's), each once.
meas_exprs :: proc(m: ^Meas) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	if m.op == "PARAM" do return out[:] // (of measurements, not of the plot's vectors)
	for e in ([?]string{m.expr, m.targ, m.cond}) do if len(e) > 0 do add_unique(&out, e)
	return out[:]
}

// Parses the arguments of a .four line (without the word .four): a measurement of each output.
// Outputs are separated by spaces or commas.
four_parse :: proc(args: string) -> (ms: []Meas, err: string) {
	t := make([dynamic]string, context.temp_allocator)
	for tok in meas_tokens(args) do for part in comma_split(tok) do if len(part) > 0 do append(&t, part)
	if len(t) < 2 do return nil, fmt.tprintf("needs a frequency and an output. %s", FOUR_CORRECT)
	freq, ok := parse_eng(t[0])
	if !ok || freq <= 0 do return nil, fmt.tprintf("\"%s\" is not a frequency. %s", t[0], FOUR_CORRECT)
	// up to two numbers before the outputs: the harmonics, the periods
	counts := [2]int{9, 1}
	i := 1
	for k in 0 ..< 2 {
		if i >= len(t) do break
		v, num := number_alone(t[i]) // (not "3*V(in)", an output)
		if !num do break
		if v != math.floor(v) || (k == 0 && (v < 1 || v > FOUR_MAX_HARMONICS)) ||
				(k == 1 && ((v < 1 && v != -1) || v > 1e9)) {
			what := fmt.tprintf("harmonics, 1 to %d", FOUR_MAX_HARMONICS) if k == 0 else
				"periods, 1 or more (-1: all of the run)"
			return nil, fmt.tprintf("\"%s\" is not a number of %s. %s", t[i], what, FOUR_CORRECT)
		}
		counts[k] = int(v)
		i += 1
	}
	if i >= len(t) do return nil, fmt.tprintf("needs an output after the numbers. %s", FOUR_CORRECT)
	out := make([dynamic]Meas, context.temp_allocator)
	for e in t[i:] {
		if _, e2 := plot_check_expr(e, FOUR_CORRECT); len(e2) > 0 do return nil, e2
		append(&out, Meas{
			name = e, analysis = "tran", op = "FOUR", expr = e, freq = freq, nharm = counts[0], nperiods = counts[1],
		})
	}
	return out[:], ""
}

// The name of a .meas line (its second word), for messages about it.
meas_label :: proc(line: string) -> string {
	t := meas_tokens(line)
	return t[1] if len(t) >= 2 else line
}

// A measurement of a .meas or .four line, or the reason it cannot be read; label names it in
// messages (.meas "vmax", .four "V(out)").
Meas_Item :: struct {
	m:            Meas,
	err, label:   string,
	example:      string, // the correct form, for messages about its expressions
}

// The measurements of the lines: the arguments of .meas lines, and .four lines marked with
// FOUR_CARD (one measurement per output).
meas_items :: proc(lines: []string) -> []Meas_Item {
	out := make([dynamic]Meas_Item, context.temp_allocator)
	for line in lines {
		if strings.has_prefix(line, FOUR_CARD) {
			args := line[len(FOUR_CARD):]
			ms, err := four_parse(args)
			if len(err) > 0 {
				append(&out, Meas_Item{err = err, label = tcat(".four \"", strings.trim_space(args), "\"")})
				continue
			}
			for m in ms {
				append(&out, Meas_Item{m = m, label = tcat(".four \"", m.expr, "\""), example = FOUR_CORRECT})
			}
			continue
		}
		m, err := meas_parse(line)
		label := tcat(".meas \"", meas_label(line) if len(err) > 0 else m.name, "\"")
		append(&out, Meas_Item{m = m, err = err, label = label, example = MEAS_CORRECT})
	}
	return out[:]
}

// Checks the .meas and .four lines (syntax, names) and says what they measure, in the netlist's errors.
meas_check :: proc(nl: ^Netlist, s: ^Schematic) {
	for &it in meas_items(nl.meas_lines) {
		if len(it.err) > 0 {
			append(&nl.errors, fmt.tprintf("%s: %s", it.label, it.err))
			continue
		}
		for e in meas_exprs(&it.m) do expr_validate(nl, s, it.label, e, it.example)
	}
}

// A crossing of level val in the given direction between points i and i + 1: where it is.
cross_between :: proc(x, y: []f64, i: int, val: f64, edge: Meas_Edge) -> (t: f64, hit: bool) {
	a, b := y[i], y[i + 1]
	rising := a < val && b >= val
	falling := a > val && b <= val
	switch edge {
	case .Rise: hit = rising
	case .Fall: hit = falling
	case .Cross: hit = rising || falling
	}
	if !hit do return 0, false
	return x[i] + (val - a) * (x[i + 1] - x[i]) / (b - a), true
}

// The first crossing of level val in the given direction with index n, at or after x = after.
meas_cross :: proc(x, y: []f64, val: f64, edge: Meas_Edge, n: int, after: f64) -> (t: f64, ok: bool) {
	count := 0
	dir := -1.0 if len(x) > 1 && x[len(x) - 1] < x[0] else 1.0 // a .dc sweep may go down
	for i in 0 ..< len(y) - 1 {
		if dir * (x[i + 1] - after) < 0 do continue
		at, hit := cross_between(x, y, i, val, edge)
		if !hit || dir * (at - after) < 0 do continue
		count += 1
		if count == n do return at, true
		if n < 0 do t, ok = at, true // the last: the latest so far
	}
	return
}

// The slope of y at x (x increasing or not): that of the straight line between the points
// around it, taken as the slope at its middle, and moved to x by how fast the slope changes
// (a line's own slope at one of its ends is off by half a step's curvature). That change is the
// smaller of those to the line before and after, and none when they differ in sign: a ramp
// keeps its slope up to its corner.
meas_slope :: proc(x, y: []f64, at: f64) -> (f64, bool) {
	// how fast the slope changes from line i to line j (0 without a line j, or where x turns)
	change :: proc(x, y: []f64, i, j: int) -> f64 {
		if j < 0 || j >= len(x) - 1 || (x[j + 1] - x[j]) * (x[i + 1] - x[i]) <= 0 do return 0
		si := (y[i + 1] - y[i]) / (x[i + 1] - x[i])
		sj := (y[j + 1] - y[j]) / (x[j + 1] - x[j])
		return (sj - si) / ((x[j] + x[j + 1]) / 2 - (x[i] + x[i + 1]) / 2)
	}
	i, xi, ok := meas_interval(x, at)
	if !ok do return 0, false
	s := (y[i + 1] - y[i]) / (x[i + 1] - x[i])
	before, after := change(x, y, i, i - 1), change(x, y, i, i + 1)
	if before * after <= 0 do return s, true
	c := before if abs(before) < abs(after) else after
	return s + c * (xi - (x[i] + x[i + 1]) / 2), true
}

// The two neighbouring points of a sweep (up or down) that at lies between: i and i + 1, and at
// itself, moved onto the sweep's first or last point when it misses it by a rounding error (a
// .dc's last point can be -5.000000000000002). That error is of the end's own size, not of the
// whole sweep's: 1e-9 of a sweep to 1 GHz is 1 Hz, many points of its low end.
@(private = "file")
meas_interval :: proc(x: []f64, at: f64) -> (i: int, on: f64, ok: bool) {
	n := len(x)
	for k in 0 ..< n - 1 {
		if x[k + 1] != x[k] && min(x[k], x[k + 1]) <= at && at <= max(x[k], x[k + 1]) do return k, at, true
	}
	if n < 2 do return
	for k in ([2]int{0, n - 2}) {
		end := x[0] if k == 0 else x[n - 1]
		step := abs(x[k + 1] - x[k])
		if step > 0 && abs(at - end) <= max(1e-6 * step, 1e-9 * abs(end)) do return k, end, true
	}
	return
}

// The point where a measurement's WHEN expression crosses its value (the crossing m.n of
// m.edge, after TD, between FROM and TO); or why there is none.
meas_when_at :: proc(
	m: ^Meas, p: ^Plot, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base,
) -> (at: f64, err: string) {
	x, y, unit, _, e := meas_eval(m.cond, p, sch, sim, base)
	if len(e) > 0 do return 0, e
	wx, wy := meas_window(x, y, m)
	if len(wx) < 2 do return 0, "no points between FROM and TO"
	after := max(wx[0], m.td) if m.td > 0 else wx[0]
	ok: bool
	if at, ok = meas_cross(wx, wy, m.val, m.edge, m.n, after); !ok {
		return 0, fmt.tprintf(
			"%s never crosses %s%s", m.cond, fmt_eng(m.val, unit), " that many times" if m.n > 1 else "",
		)
	}
	return at, ""
}

// The frequency of a waveform between x = from and to: its rising crossings of the level halfway
// between its min and max there (after it went below 40 % of the swing: noise on the level
// is not a cycle), cycles from the first to the last over the time between them.
signal_freq :: proc(x, y: []f64, from, to: f64) -> (f: f64, cycles: int, ok: bool) {
	lo, hi := math.INF_F64, math.NEG_INF_F64
	for i in 0 ..< len(y) do if x[i] >= from && x[i] <= to {
		lo, hi = min(lo, y[i]), max(hi, y[i])
	}
	if !(hi > lo) do return 0, 0, false
	level, arm := (lo + hi) / 2, lo + 0.4 * (hi - lo)
	first, last: f64
	n := 0
	armed := false
	for i in 0 ..< len(y) - 1 {
		if x[i] < from || x[i + 1] > to do continue
		if y[i] < arm do armed = true
		at, hit := cross_between(x, y, i, level, .Rise)
		if !hit || !armed do continue
		armed = false
		if n == 0 do first = at
		last = at
		n += 1
	}
	if n < 2 || last <= first do return 0, 0, false
	return f64(n - 1) / (last - first), n - 1, true
}

// The values of a result as real numbers: the magnitude of a complex one.
meas_values :: proc(res: Eval_Result) -> []f64 {
	out := make([]f64, len(res.re), context.temp_allocator)
	for i in 0 ..< len(res.re) {
		out[i] = res.re[i] if res.im == nil else abs_c(res.re[i], res.im[i])
	}
	return out
}

// Value of y at x = at (x going up or down), by linear interpolation.
meas_at :: proc(x, y: []f64, at: f64) -> (f64, bool) {
	i, xi, ok := meas_interval(x, at)
	if !ok do return 0, false
	return y[i] + (y[i + 1] - y[i]) * (xi - x[i]) / (x[i + 1] - x[i]), true
}

// The points of a waveform between FROM and TO, with its values there interpolated: a simulator's
// points may be far apart where nothing happens.
@(private = "file")
meas_window :: proc(x, y: []f64, m: ^Meas) -> (wx, wy: []f64) {
	if !m.has_from && !m.has_to do return x, y
	inside :: proc(v: f64, m: ^Meas) -> bool {return (!m.has_from || v >= m.from) && (!m.has_to || v <= m.to)}
	ox := make([dynamic]f64, 0, len(x) + 2, context.temp_allocator)
	oy := make([dynamic]f64, 0, len(x) + 2, context.temp_allocator)
	for i in 0 ..< len(x) {
		if inside(x[i], m) {
			append(&ox, x[i])
			append(&oy, y[i])
		}
		if i + 1 == len(x) do break
		// the ends between this point and the next, in the order of the sweep
		ends := [2]f64{m.from, m.to}
		has := [2]bool{m.has_from, m.has_to}
		if x[i + 1] < x[i] do ends, has = {m.to, m.from}, {m.has_to, m.has_from}
		for e, k in ends {
			if !has[k] || !inside(e, m) || e <= min(x[i], x[i + 1]) || e >= max(x[i], x[i + 1]) do continue
			append(&ox, e)
			append(&oy, y[i] + (y[i + 1] - y[i]) * (e - x[i]) / (x[i + 1] - x[i]))
		}
	}
	return ox[:], oy[:]
}

// An expression over a plot as real numbers (meas_values), with the plot's scale (time,
// frequency, sweep) and both units; or why it cannot be.
meas_eval :: proc(
	expr: string, p: ^Plot, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base,
) -> (x, y: []f64, unit, xunit, err: string) {
	if len(p.vecs) == 0 || p.npoints < 2 do return nil, nil, "", "", "the analysis has too few points"
	x = plot_scale(p)
	xunit = p.vecs[0].unit
	res := expr_eval(expr, p, sch, sim, base)
	defer {
		delete(res.re)
		delete(res.im)
		delete(res.unit)
		delete(res.err)
	}
	if len(res.err) > 0 do return nil, nil, "", "", strings.clone(res.err, context.temp_allocator)
	y = meas_values(res)
	// points without a value (V(a)/V(b) where both are 0) are left out
	gaps := false
	for v in y do if math.is_nan(v) do gaps = true
	if gaps {
		n := 0
		kept := make([]f64, len(y), context.temp_allocator)
		for v, i in y do if !math.is_nan(v) {
			kept[n], y[n] = x[i], v
			n += 1
		}
		if n < 2 do return nil, nil, "", "", tcat(expr, " has no value there (0/0)")
		x, y = kept[:n], y[:n]
	}
	return x, y, strings.clone(res.unit, context.temp_allocator), xunit, ""
}

// A fundamental below this part of the waveform's peak is the simulator's rounding, not a signal.
FOUR_NO_SIGNAL :: 1e-9

// The harmonics of a .four output over the last periods of a transient plot (Meas.nperiods
// of them), and the line saying its THD; or why they cannot be had.
four_on_plot :: proc(
	m: ^Meas, p: ^Plot, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base,
) -> (h: []Harmonic, line, err, unit: string) {
	x, y: []f64
	xunit: string
	x, y, unit, xunit, err = meas_eval(m.expr, p, sch, sim, base)
	if len(err) > 0 do return
	t0, t1 := x[0], x[len(x) - 1]
	span := t1 - t0
	period := 1 / m.freq
	periods := m.nperiods
	if periods < 0 do periods = int(math.floor(span / period * (1 + 1e-9)))
	if periods < 1 || f64(periods) * period > span * (1 + 1e-9) {
		need := fmt_eng(max(f64(periods), 1) * period, xunit)
		return nil, "", fmt.tprintf(
			"the run is %s long, shorter than %s (%d period%s of %s). Correct: a .tran of at least %s",
			fmt_eng(span, xunit), need, max(periods, 1), "" if periods <= 1 else "s", fmt_eng(m.freq, "Hz"), need,
		), unit
	}
	ok: bool
	if h, ok = harmonics_of(x, y, t1 - f64(periods) * period, t1, m.freq, m.nharm); !ok {
		return nil, "", "the run has too few points, or too many periods for that many harmonics", unit
	}
	// a constant (or a signal without that frequency): its harmonics are rounding errors, and so
	// would their ratio be
	peak := 0.0
	for v, i in y do if x[i] >= t1 - f64(periods) * period do peak = max(peak, abs(v))
	if h[1].mag <= peak * FOUR_NO_SIGNAL {
		return nil, "", fmt.tprintf(
			"%s has no signal at %s, so no THD. Correct: the frequency of the signal after .four", m.expr,
			fmt_eng(m.freq, "Hz"),
		), unit
	}
	thd := harmonic_thd(h) * 100
	line = fmt.tprintf(
		"%s = THD %s, fundamental %s at %s", m.name, fmt_eng(thd, "%"), fmt_eng(h[1].mag, unit), fmt_eng(m.freq, "Hz"),
	)
	return
}

// The result of one measurement over one plot: its line, or the reason it cannot be made.
// value and unit: the result as a number (the statistics of a Monte Carlo run).
meas_on_plot :: proc(
	m: ^Meas, p: ^Plot, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base,
) -> (line, err: string, value: f64, unit: string) {
	if m.op == "FOUR" {
		h, l, e, _ := four_on_plot(m, p, sch, sim, base)
		return l, e, harmonic_thd(h) * 100, "%"
	}
	x, y: []f64
	xunit: string
	x, y, unit, xunit, err = meas_eval(m.expr, p, sch, sim, base)
	if len(err) > 0 do return "", err, 0, ""
	wx, wy := meas_window(x, y, m)
	switch m.op {
	case "MAX", "MIN", "PP":
		if len(wy) == 0 do return "", "no points between FROM and TO", 0, ""
		best, at_x := 0.0, 0.0
		lo, hi := wy[0], wy[0]
		for v in wy do lo, hi = min(lo, v), max(hi, v)
		switch m.op {
		case "PP":
			return fmt.tprintf("%s = %s", m.name, fmt_eng(hi - lo, unit)), "", hi - lo, unit
		case "MAX", "MIN":
			best = hi if m.op == "MAX" else lo
			for v, i in wy do if v == best {
				at_x = wx[i]
				break
			}
			return fmt.tprintf("%s = %s at %s", m.name, fmt_eng(best, unit), fmt_eng(at_x, xunit)), "", best, unit
		}
	case "AVG", "RMS", "INTEG":
		// straight lines between the points (the integral of the line's square: exact)
		sum, sq, span := 0.0, 0.0, 0.0
		for i in 1 ..< len(wy) {
			a, b := wy[i - 1], wy[i]
			dx := abs(wx[i] - wx[i - 1]) // a .dc sweep may go down
			sum += (a + b) / 2 * dx
			sq += (a * a + a * b + b * b) / 3 * dx
			span += dx
		}
		if span <= 0 do return "", "no range to measure over", 0, ""
		switch m.op {
		case "INTEG":
			return fmt.tprintf("%s = %s", m.name, fmt_eng(sum, unit_mul(unit, xunit))), "", sum, unit_mul(unit, xunit)
		case "AVG":
			return fmt.tprintf("%s = %s", m.name, fmt_eng(sum / span, unit)), "", sum / span, unit
		}
		return fmt.tprintf("%s = %s", m.name, fmt_eng(math.sqrt(sq / span), unit)), "", math.sqrt(sq / span), unit
	case "FREQ":
		f, cycles, ok := signal_freq(x, y, m.from if m.has_from else x[0], m.to if m.has_to else x[len(x) - 1])
		if !ok do return "", "fewer than 2 cycles to measure", 0, ""
		return fmt.tprintf("%s = %s (%d cycles)", m.name, fmt_eng(f, "Hz"), cycles), "", f, "Hz"
	case "WHEN":
		at, e := meas_when_at(m, p, sch, sim, base)
		if len(e) > 0 do return "", e, 0, ""
		return fmt.tprintf("%s = %s", m.name, fmt_eng(at, xunit)), "", at, xunit
	case "FIND", "DERIV":
		at := m.at
		if len(m.cond) > 0 {
			e: string
			if at, e = meas_when_at(m, p, sch, sim, base); len(e) > 0 do return "", e, 0, ""
		}
		v, ok := meas_at(x, y, at)
		if m.op == "DERIV" do v, ok = meas_slope(x, y, at)
		if !ok do return "", fmt.tprintf("AT=%s is outside the run", fmt_eng(at, xunit)), 0, ""
		if m.op == "DERIV" do unit = unit_div(unit, xunit)
		return fmt.tprintf("%s = %s at %s", m.name, fmt_eng(v, unit), fmt_eng(at, xunit)), "", v, unit
	case "TRIG":
		tres := expr_eval(m.targ, p, sch, sim, base)
		defer {
			delete(tres.re)
			delete(tres.im)
			delete(tres.unit)
		}
		if len(tres.err) > 0 {
			defer delete(tres.err)
			return "", strings.clone(tres.err, context.temp_allocator), 0, ""
		}
		ty := meas_values(tres)
		t1, ok1 := meas_cross(x, y, m.val, m.edge, m.n, x[0])
		if !ok1 {
			return "", fmt.tprintf(
				"the trigger %s never crosses VAL=%s%s", m.expr, fmt_eng(m.val, unit),
				" that many times" if m.n > 1 else "",
			), 0, ""
		}
		// both counted from the start of the run, as ngspice, Xyce and LTspice do: a target before
		// the trigger gives a negative time
		t2, ok2 := meas_cross(x, ty, m.targ_val, m.targ_edge, m.targ_n, x[0])
		if !ok2 {
			return "", fmt.tprintf(
				"the target %s never crosses VAL=%s%s", m.targ, fmt_eng(m.targ_val, tres.unit),
				" that many times" if m.targ_n > 1 else "",
			), 0, ""
		}
		return fmt.tprintf("%s = %s", m.name, fmt_eng(t2 - t1, xunit)), "", t2 - t1, xunit
	}
	return "", "unknown measurement", 0, ""
}

// The values of the vectors that the .meas of each analysis read: in one pass over its raw file.
// False when some are not read (yet: raw_busy).
meas_load :: proc(r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) -> bool {
	all := true
	items := meas_items(r.meas_lines[:])
	if len(items) > 0 do for &p in r.plots {
		exprs := make([dynamic]string, context.temp_allocator)
		for &it in items {
			if len(it.err) > 0 || plot_kind(&p) != it.m.analysis do continue
			append(&exprs, ..meas_exprs(&it.m))
		}
		if len(exprs) > 0 && !plot_load_for(&p, exprs[:], sch, sim, r.base) do all = false
	}
	return all
}

// A PARAM measurement: its expression of the results measured before it on the same plot (vars,
// a vector of one point each).
meas_param :: proc(
	m: ^Meas, vars: []Vec, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base,
) -> (line, err: string, value: f64, unit: string) {
	pp := Plot{name = "Measurements", npoints = 1, vecs = make([dynamic]Vec, context.temp_allocator)}
	zero := make([]f64, 1, context.temp_allocator)
	append(&pp.vecs, Vec{name = "index", re = zero})
	append(&pp.vecs, ..vars)
	res := expr_eval(m.expr, &pp, sch, sim, base)
	defer {
		delete(res.re)
		delete(res.im)
		delete(res.unit)
		delete(res.err)
	}
	if len(res.err) > 0 do return "", tcat(res.err, " (PARAM reads the measurements above it by their names)"), 0, ""
	unit = strings.clone(res.unit, context.temp_allocator)
	return fmt.tprintf("%s = %s", m.name, fmt_eng(res.re[0], unit)), "", res.re[0], unit
}

// Every measurement of the run, over each plot of its analysis (a .step run has one per value).
// A .four output: a row for its THD, one for its DC value and one for each harmonic.
meas_run :: proc(r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) {
	meas_load(r, sch, sim)
	// the results so far on each plot (by its index), by name: what PARAM reads
	known := make(map[int][dynamic]Vec, 8, context.temp_allocator)
	for &it in meas_items(r.meas_lines[:]) {
		if len(it.err) > 0 {
			append(&r.warnings, strings.clone(fmt.tprintf("%s: %s", it.label, it.err)))
			continue
		}
		m := &it.m
		made := false
		values := make([dynamic]f64, context.temp_allocator)
		vunit := ""
		first_row, first_line := len(r.meas_rows), len(r.measures)
		for &p, pi in r.plots do if plot_kind(&p) == m.analysis {
			made = true
			res, msg, unit: string
			value: f64
			h: []Harmonic
			vars := known[pi] // (a copy: the map is changed below)
			switch m.op {
			case "FOUR":
				h, res, msg, unit = four_on_plot(m, &p, sch, sim, r.base)
				value = harmonic_thd(h) * 100
			case "PARAM": res, msg, value, unit = meas_param(m, vars[:], sch, sim, r.base)
			case: res, msg, value, unit = meas_on_plot(m, &p, sch, sim, r.base)
			}
			if len(msg) > 0 {
				append(&r.warnings, strings.clone(fmt.tprintf("%s: %s", it.label, msg)))
				continue
			}
			if m.op != "FOUR" {
				one := make([]f64, 1, context.temp_allocator)
				one[0] = value
				append(&vars, Vec{name = m.name, unit = unit, re = one})
				known[pi] = vars
			}
			append(&values, value)
			vunit = "%" if m.op == "FOUR" else unit
			append(&r.measures, strings.clone(fmt.tprintf("%s  (%s)", res, p.name)))
			measure := tcat(m.op, " ", m.expr) if len(m.targ) == 0 else tcat(m.op, " ", m.expr, " → ", m.targ)
			if m.op == "FOUR" do measure = fmt.tprintf("FOUR %s, %d harmonics", fmt_eng(m.freq, "Hz"), m.nharm)
			result := strings.trim_prefix(res, tcat(m.name, " = "))
			append(&r.meas_rows, Meas_Row{
				name = strings.clone(m.name), measure = strings.clone(measure), result = strings.clone(result),
				analysis = strings.clone(p.name),
			})
			if m.op != "FOUR" do continue
			append(&r.meas_rows, Meas_Row{
				name = strings.clone(tcat(m.name, " DC")), measure = strings.clone("0 Hz"),
				result = strings.clone(fmt_eng(h[0].mag, unit)), analysis = strings.clone(p.name),
			})
			for k in 1 ..< len(h) {
				norm := 100 * h[k].mag / h[1].mag if h[1].mag != 0 else 0
				append(&r.meas_rows, Meas_Row {
					name     = strings.clone(fmt.tprintf("%s H%d", m.name, k)),
					measure  = strings.clone(fmt_eng(h[k].freq, "Hz")),
					result   = strings.clone(fmt.tprintf(
						"%s ∠ %s, %s of H1", fmt_eng(h[k].mag, unit), fmt_eng(h[k].phase, "°"), fmt_eng(norm, "%"),
					)),
					analysis = strings.clone(p.name),
				})
			}
		}
		if !made {
			append(&r.warnings, strings.clone(
				fmt.tprintf(
					"%s: the run has no %s analysis. Correct: add a .%s directive", it.label, m.analysis, m.analysis,
				),
			))
		}
		// a Monte Carlo run: the spread of the measurement over its runs, before them
		if r.random && len(values) > 1 {
			st := stats_of(values[:])
			result := fmt.tprintf(
				"mean %s, σ %s (%.3g %%), min %s, max %s", fmt_eng(st.mean, vunit), fmt_eng(st.sigma, vunit),
				100 * st.sigma / abs(st.mean) if st.mean != 0 else 0, fmt_eng(st.lo, vunit), fmt_eng(st.hi, vunit),
			)
			inject_at(&r.measures, first_line, strings.clone(fmt.tprintf("%s over %d runs: %s", m.name, st.n, result)))
			inject_at(&r.meas_rows, first_row, Meas_Row{
				name = strings.clone(m.name), measure = strings.clone(fmt.tprintf("over %d runs", st.n)),
				result = strings.clone(result), analysis = strings.clone("Monte Carlo"),
			})
		}
	}
	if len(r.measures) > 0 {
		old := r.log_text
		body := strings.join(r.measures[:], "\n", context.temp_allocator)
		r.log_text = strings.concatenate({old, "\n\nMeasurements:\n", body})
		delete(old)
	}
}
