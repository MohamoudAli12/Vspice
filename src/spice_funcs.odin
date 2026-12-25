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

// The functions of SPICE expressions (B sources, VALUE= sources, braced parameters) as each
// simulator reads them. The same name means different things on different simulators, and each
// lacks some of the others': found by running each function on ngspice 47, Xyce 7.10 and
// VACASK 0.3.4 and comparing (the meaning Vspice keeps is PSpice's and LTspice's, which is
// ngspice's where it has the function):
//
//   pwr(x,y)     |x|^y; ngspice's own keeps the sign of x (pwr(-2,2) = -4), in PSpice mode it
//                is x^y (pwr(-2,3) = -8): pow(abs(x),y) for every simulator
//   log(x)       ln x; Xyce's LOG is log10 (the netlist's log, PSpice's and LTspice's, written
//                ln for Xyce)
//   x^y          x to the y; Xyce's ^ is a boolean XOR (x**y for Xyce)
//   limit(x,a,b) x within a and b (LTspice: the middle value of the three); ngspice has none and
//                gives 0 without a word, Xyce's assumes a < b
//   pwrs(x,y)    sgn(x)|x|^y: not in ngspice
//   stp(x)       1 for x > 0, else 0: not in ngspice
//   u(x)         ngspice's step: 1 for x > 0, 0.5 at 0, else 0; not in Xyce
//   ternary_fcn  ngspice's if: not in Xyce
//   buf, inv     LTspice's: x > 0.5 as 1 or 0, and its opposite: in none
//   hypot(x,y)   LTspice's √(x²+y²): not in ngspice or Xyce
//   atan2(y,x)   the angle of (x,y): not in ngspice; VACASK's parameters give atan(y/x) (its
//                manual says otherwise), NaN at (0,0); its Verilog-A's is right
//   fmod(x,y)    C's remainder, with x's sign: not in ngspice
//   round(x)     LTspice's nearest integer, halves away from 0: not in ngspice or Xyce
//   nint(x)      ngspice's nearest integer, halves to the even one (Xyce's and VACASK's away
//                from 0)
//   sqrt(x)      0 below 0 (Xyce's); ngspice stops there
//   sgn(0)       0; VACASK's parameters give 1
//   table(…)     Xyce's piecewise-linear function; ngspice has pwl() in B sources only, VACASK
//                none
//
// VACASK has no expressions of its own here: its behavioural sources are Verilog-A modules
// (bs_expr), with the same meanings.

// The longest arguments a call is rewritten with: a rewrite that uses an argument several times
// (int, u, limit …) grows them as 3^depth when nested, and no real expression comes near.
REWRITE_MAX_ARGS :: 1 << 16
// The longest a short expression may become with all its functions rewritten.
REWRITE_MAX :: 1 << 18

// e with each call of the function name (case ignored, a whole word) replaced by what rewrite
// makes of its arguments (and data), which are rewritten first (a call inside an argument too).
// A call whose brackets are not closed, or whose arguments are longer than REWRITE_MAX_ARGS,
// stays as it is.
call_rewrite :: proc(
	e, name: string, rewrite: proc(args: []string, data: rawptr) -> string, data: rawptr = nil,
) -> string {
	low := lower(e)
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(e) {
		at := strings.index(low[i:], name)
		if at < 0 do break
		at += i
		j := at + len(name)
		k := j
		for k < len(e) && (e[k] == ' ' || e[k] == '\t') do k += 1
		word := (at == 0 || (!is_ident_char(low[at - 1]) && low[at - 1] != '.' && low[at - 1] != '@')) &&
			(j >= len(e) || !is_ident_char(low[j]))
		if !word || k >= len(e) || e[k] != '(' {
			strings.write_string(&b, e[i:j])
			i = j
			continue
		}
		// the arguments: commas at the call's own depth
		depth, close := 0, -1
		cuts := make([dynamic]int, context.temp_allocator)
		append(&cuts, k)
		for q in k ..< len(e) {
			switch e[q] {
			case '(', '{', '[': depth += 1
			case ')', '}', ']':
				depth -= 1
				if depth == 0 do close = q
			case ',': if depth == 1 do append(&cuts, q)
			}
			if close >= 0 do break
		}
		if close < 0 {
			strings.write_string(&b, e[i:j])
			i = j
			continue
		}
		append(&cuts, close)
		args := make([]string, len(cuts) - 1, context.temp_allocator)
		for c in 0 ..< len(args) {
			args[c] = call_rewrite(strings.trim_space(e[cuts[c] + 1:cuts[c + 1]]), name, rewrite, data)
		}
		strings.write_string(&b, e[i:at])
		size := 0
		for a in args do size += len(a)
		if size <= REWRITE_MAX_ARGS do strings.write_string(&b, rewrite(args, data))
		else do fmt.sbprintf(&b, "%s(%s)", e[at:j], strings.join(args, ",", context.temp_allocator))
		i = close + 1
	}
	strings.write_string(&b, e[i:])
	return strings.to_string(b)
}

// Where an expression is written: ngspice's and Xyce's netlists (their B sources, braced
// values and parameters alike), VACASK's parameters and instance values (its behavioural
// sources are Verilog-A: bs_expr).
Func_Target :: enum {
	Ngspice,
	Xyce,
	Vacask,
}

// A function's rewrite for the targets that lack it or read it otherwise. The forms use only
// what all three read in parameters and in B sources: ?:, floor, pow, abs, min, max, and 0-x
// for -x (ngspice's parameters stop at "… : -floor(…)").
Func_Rewrite :: struct {
	name:    string,
	on:      bit_set[Func_Target],
	rewrite: proc(args: []string, data: rawptr) -> string,
}

@(private = "file")
arg :: proc(args: []string, i: int) -> string {return tcat("(", args[i], ")") if i < len(args) else "0"}

// pwr(x,y) as pow(abs(x),y)
pwr_as_pow :: proc(a: []string, _: rawptr = nil) -> string {return tcat("pow(abs", arg(a, 0), ",", arg(a, 1), ")")}

FUNC_REWRITES := []Func_Rewrite {
	{"pwr", {.Ngspice, .Xyce, .Vacask}, pwr_as_pow},
	{"pwrs", {.Ngspice, .Vacask}, proc(a: []string, _: rawptr) -> string {
			x, y := arg(a, 0), arg(a, 1)
			return tcat("(", x, " > 0 ? pow(", x, ",", y, ") : (", x, " < 0 ? 0-pow(0-", x, ",", y, ") : 0))")
		}},
	{"limit", {.Ngspice, .Xyce, .Vacask}, proc(a: []string, _: rawptr) -> string {
			// Xyce's random LIMIT(x,y)
			if len(a) != 3 do return tcat("limit(", strings.join(a, ",", context.temp_allocator), ")")
			return tcat(
				"max(min(", arg(a, 0), ",max(", arg(a, 1), ",", arg(a, 2), ")),min(", arg(a, 1), ",", arg(a, 2), "))",
			)
		}},
	{"stp", {.Ngspice, .Vacask}, proc(a: []string, _: rawptr) -> string {return tcat("(", arg(a, 0), " > 0 ? 1 : 0)")}},
	{
		"u", {.Ngspice, .Xyce, .Vacask},
		proc(a: []string, _: rawptr) -> string {
			return tcat("(", arg(a, 0), " > 0 ? 1 : (", arg(a, 0), " < 0 ? 0 : 0.5))")
		},
	},
	{
		"uramp", {.Ngspice, .Vacask},
		proc(a: []string, _: rawptr) -> string {return tcat("(", arg(a, 0), " > 0 ? ", arg(a, 0), " : 0)")},
	},
	{
		"sgn", {.Vacask},
		proc(a: []string, _: rawptr) -> string {
			return tcat("(", arg(a, 0), " > 0 ? 1 : (", arg(a, 0), " < 0 ? 0-1 : 0))")
		},
	},
	{
		"ternary_fcn", {.Xyce, .Vacask},
		proc(a: []string, _: rawptr) -> string {return tcat("(", arg(a, 0), " ? ", arg(a, 1), " : ", arg(a, 2), ")")},
	},
	{
		"if", {.Vacask},
		proc(a: []string, _: rawptr) -> string {return tcat("(", arg(a, 0), " ? ", arg(a, 1), " : ", arg(a, 2), ")")},
	},
	{"log", {.Xyce}, proc(a: []string, _: rawptr) -> string {return tcat("ln", arg(a, 0))}},
	{
		"buf", {.Ngspice, .Xyce, .Vacask},
		proc(a: []string, _: rawptr) -> string {return tcat("(", arg(a, 0), " > 0.5 ? 1 : 0)")},
	},
	{
		"inv", {.Ngspice, .Xyce, .Vacask},
		proc(a: []string, _: rawptr) -> string {return tcat("(", arg(a, 0), " > 0.5 ? 0 : 1)")},
	},
	{
		"hypot", {.Ngspice, .Xyce},
		proc(a: []string, _: rawptr) -> string {
			return tcat("sqrt(", arg(a, 0), "*", arg(a, 0), "+", arg(a, 1), "*", arg(a, 1), ")")
		},
	},
	// atan2(y,x), the angle of (x,y) in -π…π, from atan; x = 0 not divided by
	{"atan2", {.Ngspice, .Vacask}, proc(a: []string, _: rawptr) -> string {
			y, x := arg(a, 0), arg(a, 1)
			pi :: "3.141592653589793"
			at := tcat("atan(", y, "/(", x, " != 0 ? ", x, " : 1))")
			return tcat(
				"(", x, " > 0 ? ", at, " : (", x, " < 0 ? ", at, "+(", y, " >= 0 ? ", pi, " : 0-", pi, ") : (", y,
				" > 0 ? ", pi, "/2 : (", y, " < 0 ? 0-", pi, "/2 : 0))))",
			)
		}},
	// fmod(x,y): x less the whole y's in it, with x's sign (C's)
	{"fmod", {.Ngspice}, proc(a: []string, _: rawptr) -> string {
			x, y := arg(a, 0), arg(a, 1)
			q := tcat(x, "/", y)
			return tcat("(", x, "-", y, "*(", q, " >= 0 ? floor(", q, ") : 0-floor(0-", q, ")))")
		}},
	{
		"round", {.Ngspice, .Xyce},
		proc(a: []string, _: rawptr) -> string {
			return tcat("(", arg(a, 0), " >= 0 ? floor(", arg(a, 0), "+0.5) : 0-floor(0.5-", arg(a, 0), "))")
		},
	},
	// ngspice's: halves to the even one (Xyce's and VACASK's own go away from 0)
	{"nint", {.Xyce, .Vacask}, proc(a: []string, _: rawptr) -> string {
			r := tcat("floor(", arg(a, 0), "+0.5)")
			return tcat("(", r, "-", arg(a, 0), " == 0.5 && fmod(", r, ",2) != 0 ? ", r, "-1 : ", r, ")")
		}},
	// ngspice stops at the square root of a negative number, which its operating point can pass
	// through on the way to a positive one ("sqrt(V(a)-0.6)" at V(a) = 0); Xyce's is 0 there
	{
		"sqrt", {.Ngspice},
		proc(a: []string, _: rawptr) -> string {return tcat("sqrt(max(", a[0] if len(a) > 0 else "0", ",0))")},
	},
	{
		"int", {.Vacask},
		proc(a: []string, _: rawptr) -> string {
			return tcat("(", arg(a, 0), " < 0 ? 0-floor(0-", arg(a, 0), ") : floor(", arg(a, 0), "))")
		},
	},
	// ngspice's B sources have pwl(), its parameters not: ?: when the points are numbers
	{"table", {.Ngspice}, proc(a: []string, _: rawptr) -> string {
			t := table_as_ternary(a)
			return tcat(
				"pwl(", strings.join(a, ",", context.temp_allocator), ")",
			) if strings.has_prefix(t, "table(") else t
		}},
	{"table", {.Vacask}, table_as_ternary},
}

// TABLE(x, x1,y1, x2,y2 …) as ?: of its straight pieces, the ends held (VACASK's parameters
// have no table); as it is when its points are not numbers.
@(private = "file")
table_as_ternary :: proc(a: []string, _: rawptr = nil) -> string {
	same := tcat("table(", strings.join(a, ",", context.temp_allocator), ")")
	if len(a) < 3 || len(a) % 2 != 1 do return same
	xs := make([]f64, (len(a) - 1) / 2, context.temp_allocator)
	ys := make([]f64, len(xs), context.temp_allocator)
	for k in 0 ..< len(xs) {
		ok1, ok2: bool
		xs[k], ok1 = parse_eng(a[1 + 2 * k])
		ys[k], ok2 = parse_eng(a[2 + 2 * k])
		if !ok1 || !ok2 do return same
	}
	x := arg(a, 0)
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "(%s <= %.12g ? %.12g", x, xs[0], ys[0])
	for k in 1 ..< len(xs) {
		slope := (ys[k] - ys[k - 1]) / (xs[k] - xs[k - 1]) if xs[k] != xs[k - 1] else 0
		fmt.sbprintf(&b, " : (%s <= %.12g ? %.12g+(%s-%.12g)*%.12g", x, xs[k], ys[k - 1], x, xs[k - 1], slope)
	}
	fmt.sbprintf(&b, " : %.12g", ys[len(ys) - 1])
	for _ in 0 ..< len(xs) do strings.write_byte(&b, ')')
	return strings.to_string(b)
}

// An expression in the target's functions (FUNC_REWRITES; ^ as ** for Xyce and VACASK, whose ^
// is a XOR). own: the .func's of the text, whose names stay theirs.
expr_funcs_rewritten :: proc(e: string, target: Func_Target, own: map[string]bool = nil) -> string {
	out := e
	for r in FUNC_REWRITES do if target in r.on && !func_defined(own, "", r.name) {
		out = call_rewrite(out, r.name, r.rewrite)
		// different functions nested in each other grow it too: left as it was, for the simulator to
		// say which function it does not have
		if len(out) > REWRITE_MAX && len(out) > 8 * len(e) do return e
	}
	if target != .Ngspice && strings.contains_rune(out, '^') {
		s, _ := strings.replace_all(out, "^", "**", context.temp_allocator)
		out = s
	}
	return out
}

// The netlist's expressions in the simulator's functions (ngspice or Xyce: expr_funcs_rewritten),
// and for Xyce a B source's expression with a ternary in braces (Xyce reads ?: only there), its
// ":" spaced (Xyce reads "a?b:c" with b a parameter as a name b:c).
sim_funcs_rewritten :: proc(text: string, target: Func_Target) -> string {
	lines := split_lines(text)
	own := defined_funcs(lines)
	b := strings.builder_make(context.temp_allocator)
	for k := 0; k < len(lines); {
		n, l := k, lines[k]
		if n > 0 do strings.write_byte(&b, '\n')
		t := strings.trim_left_space(l)
		k += 1
		if n == 0 || strings.has_prefix(t, "*") || strings.has_prefix(lower(t), ".func") {
			strings.write_string(&b, l)
			continue
		}
		// a card over several lines as one when it has a call to rewrite, whose arguments may be
		// on two of them (TI's LMR33620C: "LIMIT(V(a)*" / "+ {b/c}, 10,-10)")
		if m := card_end(lines, n, proc(l: string) -> string {return strings.trim_space(l)}); m > n + 1 {
			card := card_joined(lines[n:m])
			if expr_funcs_rewritten(card, target, own) != card {
				l = card
				k = m
			}
		}
		out := expr_funcs_rewritten(l, target, own)
		if target == .Xyce && strings.contains_rune(out, '?') do out = xyce_ternary_braced(out)
		strings.write_string(&b, out)
	}
	return strings.to_string(b)
}

// A line with a ternary for Xyce: a B source's V=/I= expression in braces, and in each braced
// expression with a "?" each ":" with spaces round it.
@(private = "file")
xyce_ternary_braced :: proc(l: string) -> string {
	out := l
	t := strings.trim_left_space(l)
	if len(t) > 0 && t[0] | 0x20 == 'b' {
		rest := after_words(t, 3)
		if eq := strings.index_byte(rest, '='); eq > 0 {
			e := strings.trim_space(rest[eq + 1:])
			if !strings.has_prefix(e, "{") {
				out = tcat(l[:len(l) - len(rest)], strings.trim_space(rest[:eq]), "={", e, "}")
			}
		}
	}
	b := strings.builder_make(context.temp_allocator)
	depth, start := 0, 0
	for i in 0 ..< len(out) {
		switch out[i] {
		case '{':
			if depth == 0 do start = i
			depth += 1
		case '}':
			depth -= 1
			if depth == 0 {
				seg := out[start:i + 1]
				if strings.contains_rune(seg, '?') {
					s, _ := strings.replace_all(seg, ":", " : ", context.temp_allocator)
					s, _ = strings.replace_all(s, "  :  ", " : ", context.temp_allocator) // spaced already
					seg = s
				}
				strings.write_string(&b, seg)
				continue
			}
		}
		if depth == 0 do strings.write_byte(&b, out[i])
	}
	return strings.to_string(b)
}

// A .func: ".func sq(x) {x*x}" (or "= {…}", or without braces).
Spice_Func :: struct {
	name:   string,
	params: []string,
	body:   string,
}

spice_func_parse :: proc(line: string) -> (f: Spice_Func, ok: bool) {
	t := strings.trim_space(line)
	if len(t) < 6 || lower(t[:5]) != ".func" do return
	r := strings.trim_space(t[5:])
	o, c := strings.index_byte(r, '('), strings.index_byte(r, ')')
	if o <= 0 || c < o do return
	f.name = lower(strings.trim_space(r[:o]))
	ps := make([dynamic]string, context.temp_allocator)
	for x in strings.split(r[o + 1:c], ",", context.temp_allocator) {
		if len(strings.trim_space(x)) > 0 do append(&ps, lower(strings.trim_space(x)))
	}
	f.params = ps[:]
	b := strings.trim_space(r[c + 1:])
	b = strings.trim_space(strings.trim_prefix(b, "="))
	if strings.has_prefix(b, "{") && strings.has_suffix(b, "}") do b = b[1:len(b) - 1]
	f.body = strings.trim_space(b)
	return f, len(f.name) > 0 && len(f.body) > 0
}

// e with the calls of the .func's replaced by their bodies, the arguments in place of the
// parameters (for a simulator without .func: VACASK's Verilog-A). A body may call another.
funcs_applied :: proc(e: string, funcs: []Spice_Func) -> string {
	out := e
	for _ in 0 ..< 8 { // .func's calling .func's, a few deep
		before := out
		for &f in funcs do out = call_rewrite(out, f.name, func_body_applied, &f)
		if out == before do break
	}
	return out
}

// A .func's body (data: ^Spice_Func) with the call's arguments in place of its parameters.
@(private = "file")
func_body_applied :: proc(args: []string, data: rawptr) -> string {
	Call :: struct {
		f:    ^Spice_Func,
		args: []string,
	}
	arg_of :: proc(w: string, data: rawptr) -> string {
		c := (^Call)(data)
		for p, k in c.f.params do if p == lower(w) && k < len(c.args) do return tcat("(", c.args[k], ")")
		return w
	}
	call := Call{f = (^Spice_Func)(data), args = args}
	return tcat("(", idents_rewritten(call.f.body, arg_of, &call), ")")
}

// e with a power under a unary minus in brackets: "-x**2" as "-(x**2)" (also with ^). SPICE's
// minus applies to the power (ngspice and Xyce: -4 for -2**2); VACASK's, in its parameters and in
// Verilog-A, to the base (4).
neg_powers_grouped :: proc(e: string) -> string {
	if !strings.contains(e, "**") && !strings.contains_rune(e, '^') do return e
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(e) {
		if e[i] == '-' && minus_is_unary(e, i) {
			if k := operand_end(e, spaces_skipped(e, i + 1)); k > 0 {
				if q := spaces_skipped(e, k); power_at(e, q) {
					if end := power_chain_end(e, q); end > 0 {
						strings.write_string(&b, "-(")
						strings.write_string(&b, neg_powers_grouped(e[i + 1:end]))
						strings.write_byte(&b, ')')
						i = end
						continue
					}
				}
			}
		}
		strings.write_byte(&b, e[i])
		i += 1
	}
	return strings.to_string(b)
}

@(private = "file")
spaces_skipped :: proc(e: string, i: int) -> int {
	j := i
	for j < len(e) && (e[j] == ' ' || e[j] == '\t') do j += 1
	return j
}

@(private = "file")
power_at :: proc(e: string, q: int) -> bool {
	return q < len(e) && (e[q] == '^' || (e[q] == '*' && q + 1 < len(e) && e[q + 1] == '*'))
}

// A minus at i with nothing before it to subtract from: at the start, after "(" "," or an operator.
@(private = "file")
minus_is_unary :: proc(e: string, i: int) -> bool {
	p := i - 1
	for p >= 0 && (e[p] == ' ' || e[p] == '\t') do p -= 1
	return p < 0 || strings.index_byte("({,+-*/^<>=!&|?:%", e[p]) >= 0
}

// The end of the operand starting at j (a number, a name, a call, a bracketed group); -1 for none.
@(private = "file")
operand_end :: proc(e: string, j: int) -> int {
	if j >= len(e) do return -1
	k := j
	c := e[j]
	switch {
	case (c >= '0' && c <= '9') || c == '.':
		n, _ := scan_number(e[k:])
		k += max(n, 1)
		for k < len(e) && is_ident_char(e[k]) do k += 1 // a scale factor: 2k, 5meg
		return k
	case is_ident_start(c):
		for k < len(e) && (is_ident_char(e[k]) || e[k] == '.') do k += 1
		if q := spaces_skipped(e, k); q < len(e) && e[q] == '(' do return group_end(e, q)
		return k
	case c == '(' || c == '{':
		return group_end(e, j)
	}
	return -1
}

// The end of "**y**z…" (or "^y") from q: its exponents, each with its own signs; -1 if one is
// not an operand.
@(private = "file")
power_chain_end :: proc(e: string, q_in: int) -> int {
	q := q_in
	for {
		q += 1 if e[q] == '^' else 2
		q = spaces_skipped(e, q)
		for q < len(e) && (e[q] == '-' || e[q] == '+') do q = spaces_skipped(e, q + 1)
		k := operand_end(e, q)
		if k < 0 do return -1
		n := spaces_skipped(e, k)
		if !power_at(e, n) do return k
		q = n
	}
}

// A source's value SFFM(vo va fc mdi fs) (alone) as its formula, vo + va·sin(2π·fc·t +
// mdi·sin(2π·fs·t)), as ngspice and Xyce compute it.
sffm_expr :: proc(v: string) -> (string, bool) {
	t := strings.trim_space(v)
	if len(t) < 5 || lower(t[:4]) != "sffm" do return "", false
	o, c := strings.index_byte(t, '('), strings.last_index_byte(t, ')')
	if o < 0 || c < o || strings.trim_space(t[4:o]) != "" || c != len(t) - 1 do return "", false
	a := value_words(t[o + 1:c])
	if len(a) < 2 do return "", false
	return fmt.tprintf(
		"{{%s+%s*sin(2*pi*%s*time+%s*sin(2*pi*%s*time))}}", arg(a, 0), arg(a, 1), arg(a, 2), arg(a, 3), arg(a, 4),
	), true
}
