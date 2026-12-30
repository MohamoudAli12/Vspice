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
import "core:math/cmplx"
import "core:slice"
import "core:strings"

// Trace expressions: V(out), V(a,b), I(R1), Ic(Q1), raw vector names such as i(@r1[i]),
// numbers with SI suffixes, + - * / ^, and functions abs sqrt exp ln log10 db mag ph re im
// sin cos tan atan d (derivative) min max.

Expr_Ctx :: struct {
	plot:  ^Plot,
	sch:   ^Schematic,
	sim:   ^Simulator_Def,
	base:  Sch_Base, // the schematic's: where its blocks are found
	n:     int,
	err:   string,
	// set: the vectors the expression reads are listed here (their index in plot.vecs), and
	// their values are neither read nor used (expr_vectors)
	collect: ^[dynamic]int,
	// the block that sch is while a name in it is looked up, V(x1.mid) (nil: the circuit)
	at:     ^Sheet_Place,
	// an expression of a value, {2*Rf}: its names are parameters, and it has no vectors (expr_number)
	number: bool,
	params: map[string]f64,
}

Expr_Val :: struct {
	v:    []complex128, // len 1 = constant
	unit: string,
	real: bool, // real-valued (a number, db(), ph(), a comparison …), also in an AC analysis
}

Eval_Result :: struct {
	re, im: []f64, // im == nil for real results
	unit:   string,
	err:    string,
}

// Evaluates an expression over a plot. The result is allocated with context.allocator.
expr_eval :: proc(src: string, plot: ^Plot, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base) -> Eval_Result {
	// the sweep (d(), int(), the AC currents use it)
	if plot.npoints > 0 && (len(plot_scale(plot)) == 0 || len(plot_scale(plot)) < plot_points(plot)) {
		return {err = strings.clone(plot.load_err if len(plot.load_err) > 0 else "the analysis has no sweep values")}
	}
	ctx := Expr_Ctx{plot = plot, sch = sch, sim = sim, base = base, n = plot_points(plot)}
	v := expr_parse(src, &ctx)
	if len(ctx.err) > 0 do return {err = strings.clone(ctx.err)}
	res := Eval_Result{unit = strings.clone(v.unit)}
	res.re = make([]f64, ctx.n)
	// db(V(out)) of an AC analysis is real: no imaginary part, so that it is not taken as a
	// magnitude (-3 dB read as 3 dB)
	cplx := plot.complex && !v.real
	if cplx do res.im = make([]f64, ctx.n)
	for i in 0 ..< ctx.n {
		x := v.v[0] if len(v.v) == 1 else v.v[i]
		res.re[i] = real(x)
		if cplx do res.im[i] = imag(x)
	}
	return res
}

// The vectors an expression reads (their index in plot.vecs, added to out), without reading
// their values; the error that evaluating it would give for a name the plot does not have.
expr_vectors :: proc(
	src: string, plot: ^Plot, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base, out: ^[dynamic]int,
) -> string {
	ctx := Expr_Ctx{plot = plot, sch = sch, sim = sim, base = base, n = 1, collect = out}
	expr_parse(src, &ctx)
	return strings.clone(ctx.err, context.temp_allocator)
}

// Reads, in one pass over the raw file, the values of every vector these expressions read and
// of the plot's sweep (instead of one pass each when they are evaluated). False when some of
// them could not be read (plot.load_err says why).
plot_load_for :: proc(plot: ^Plot, exprs: []string, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base) -> bool {
	idx := make([dynamic]int, context.temp_allocator)
	append(&idx, 0)
	for e in exprs do expr_vectors(e, plot, sch, sim, base, &idx)
	return plot_load(plot, idx[:])
}

// The number a value's expression is, "{2*Rf}", with the parameters it uses (lower case). False for
// what only a simulator works out: a function, a voltage, a name that is not there.
expr_number :: proc(text: string, params: map[string]f64) -> (x: f64, ok: bool) {
	t := strings.trim_space(text)
	if len(t) >= 2 && (t[0] == '{' && t[len(t) - 1] == '}' || t[0] == '\'' && t[len(t) - 1] == '\'') {
		t = t[1:len(t) - 1]
	}
	none: Plot
	ctx := Expr_Ctx{plot = &none, n = 1, number = true, params = params}
	v := expr_parse(t, &ctx)
	if len(ctx.err) > 0 || !v.real || len(v.v) != 1 do return 0, false
	x = real(v.v[0])
	return x, !math.is_nan(x) && !math.is_inf(x)
}

// Whether e is I(C1) of a part with non-ideal values: the current at its pins, not the vector
// of that name (Xyce's I(C1) is the bare element's).
@(private = "file")
pins_current :: proc(sch: ^Schematic, e: string) -> bool {
	if len(e) < 4 || lower(e[:2]) != "i(" || e[len(e) - 1] != ')' do return false
	return comp_nonideal(sch, strings.trim_space(e[2:len(e) - 1]))
}

@(private = "file")
expr_parse :: proc(src: string, ctx: ^Expr_Ctx) -> Expr_Val {
	p := Parser{src = src, ctx = ctx}
	// the whole expression is a vector's name: that vector. A table's column can be named after
	// an expression (the viewer's Export CSV of a trace V(N001)/I(FB1)) whose parts are not in it.
	if vec_index(ctx.plot, strings.trim_space(src)) > 0 && !pins_current(ctx.sch, strings.trim_space(src)) {
		if v := find_vec(&p, strings.trim_space(src)); v != nil do return vec_val(&p, v)
		return {}
	}
	v := parse_expr(&p)
	skip_ws(&p)
	if len(ctx.err) == 0 && p.pos < len(p.src) do ctx.err = fmt.tprintf("unexpected \"%s\"", p.src[p.pos:])
	return v
}

// A vector of the plot by name: when collecting (expr_vectors), listed and its values left
// unread; else with its values (nil, and the reason as the error, when they cannot be read).
@(private = "file")
find_vec :: proc(p: ^Parser, name: string) -> ^Vec {
	plot := p.ctx.plot
	k := vec_index(plot, name)
	if k < 0 do return nil
	if p.ctx.collect != nil {
		append(p.ctx.collect, k)
		return &plot.vecs[k]
	}
	v := vec_find(plot, name)
	if v == nil do fail(p, plot.load_err)
	return v
}

@(private = "file")
Parser :: struct {
	src: string,
	pos: int,
	ctx: ^Expr_Ctx,
	depth: int, // the brackets, signs and powers it is in now
}

// The deepest an expression is nested: more would overflow the stack (1 MB on Windows).
EXPR_MAX_DEPTH :: 200

expr_too_deep :: proc() -> string {return fmt.tprintf("nested more than %d deep", EXPR_MAX_DEPTH)}

@(private = "file")
skip_ws :: proc(p: ^Parser) {for p.pos < len(p.src) && (p.src[p.pos] == ' ' || p.src[p.pos] == '\t') do p.pos += 1}

@(private = "file")
peek :: proc(p: ^Parser) -> u8 {
	skip_ws(p)
	return p.src[p.pos] if p.pos < len(p.src) else 0
}

@(private = "file")
fail :: proc(p: ^Parser, msg: string) -> Expr_Val {
	if len(p.ctx.err) == 0 do p.ctx.err = msg
	return const_val(0)
}

@(private = "file")
const_val :: proc(x: f64) -> Expr_Val {
	v := make([]complex128, 1, context.temp_allocator)
	v[0] = complex(x, 0)
	return {v = v, real = true}
}

// x/0: infinite with x's sign (a complex one: of infinite size), 0/0 no value (NaN: not drawn, not
// measured).
@(private = "file")
over_zero :: proc(x: complex128) -> complex128 {
	if x == 0 || math.is_nan(real(x)) || math.is_nan(imag(x)) do return complex(math.nan_f64(), 0)
	return complex(math.inf_f64(-1 if imag(x) == 0 && real(x) < 0 else 1), 0)
}

@(private = "file")
binop :: proc(p: ^Parser, a, b: Expr_Val, op: u8) -> Expr_Val {
	n := max(len(a.v), len(b.v))
	out := make([]complex128, n, context.temp_allocator)
	for i in 0 ..< n {
		x := a.v[0] if len(a.v) == 1 else a.v[i]
		y := b.v[0] if len(b.v) == 1 else b.v[i]
		switch op {
		case '+': out[i] = x + y
		case '-': out[i] = x - y
		case '*': out[i] = x * y
		case '/': out[i] = x / y if y != 0 else over_zero(x)
		case '^':
			// of real numbers a real one: the complex power leaves an imaginary rounding error,
			// and (-3)^3 would be shown as its magnitude in an .ac
			if a.real && b.real && (real(x) >= 0 || real(y) == math.floor(real(y))) {
				out[i] = complex(math.pow(real(x), real(y)), 0)
			} else do out[i] = cmplx.pow(x, y)
		}
	}
	unit := ""
	switch op {
	case '+', '-': unit = unit_sum(a.unit, b.unit)
	case '*': unit = unit_mul(a.unit, b.unit)
	case '/': unit = unit_div(a.unit, b.unit)
	case '^':
		// a power of a unit needs a plain-number exponent: V(out)^2 is in V²
		if len(b.v) == 1 && len(b.unit) == 0 && imag(b.v[0]) == 0 do unit = unit_pow(a.unit, real(b.v[0]))
	}
	return {v = out, unit = unit, real = a.real && b.real && all_real(out)}
}

@(private = "file")
parse_sum :: proc(p: ^Parser) -> Expr_Val {
	a := parse_prod(p)
	for {
		c := peek(p)
		if c != '+' && c != '-' do break
		p.pos += 1
		b := parse_prod(p)
		a = binop(p, a, b, c)
	}
	return a
}

// A comparison of two sums: 1 where it holds, 0 where not. It binds weaker than + - * /, and
// compares real parts (use mag() or db() of a complex trace to compare its size).
@(private = "file")
parse_expr :: proc(p: ^Parser) -> Expr_Val {
	a := parse_sum(p)
	op := cmp_op(p)
	if len(op) == 0 do return a
	b := parse_sum(p)
	return cmp_val(a, b, op)
}

// The comparison operator at the cursor, consumed; "" when there is none.
@(private = "file")
cmp_op :: proc(p: ^Parser) -> string {
	c := peek(p)
	if c != '<' && c != '>' && c != '=' && c != '!' do return ""
	rest := p.src[p.pos:]
	for op in ([?]string{"<=", ">=", "==", "!=", "<", ">"}) {
		if strings.has_prefix(rest, op) {
			p.pos += len(op)
			return op
		}
	}
	return ""
}

// The i-th values of two, a constant's one for every i.
@(private = "file")
real_pair :: proc(a, b: Expr_Val, i: int) -> (x, y: f64) {
	return real(a.v[0] if len(a.v) == 1 else a.v[i]), real(b.v[0] if len(b.v) == 1 else b.v[i])
}

@(private = "file")
cmp_val :: proc(a, b: Expr_Val, op: string) -> Expr_Val {
	n := max(len(a.v), len(b.v))
	out := make([]complex128, n, context.temp_allocator)
	for i in 0 ..< n {
		x, y := real_pair(a, b, i)
		holds := false
		switch op {
		case "<": holds = x < y
		case ">": holds = x > y
		case "<=": holds = x <= y
		case ">=": holds = x >= y
		case "==": holds = x == y
		case "!=": holds = x != y
		}
		out[i] = complex(1.0 if holds else 0.0, 0)
	}
	return {v = out, real = true}
}

@(private = "file")
parse_prod :: proc(p: ^Parser) -> Expr_Val {
	a := parse_unary(p)
	for {
		c := peek(p)
		if c != '*' && c != '/' do break
		p.pos += 1
		b := parse_unary(p)
		a = binop(p, a, b, c)
	}
	return a
}

@(private = "file")
parse_unary :: proc(p: ^Parser) -> Expr_Val {
	// (every nesting comes through here: a bracket, an argument, a sign, a power)
	p.depth += 1
	defer p.depth -= 1
	if p.depth > EXPR_MAX_DEPTH do return fail(p, expr_too_deep())
	c := peek(p)
	if c == '-' {
		p.pos += 1
		v := parse_unary(p)
		return binop(p, const_val(0), v, '-')
	}
	if c == '+' {
		p.pos += 1
		return parse_unary(p)
	}
	a := parse_primary(p)
	if peek(p) == '^' {
		p.pos += 1
		b := parse_unary(p)
		a = binop(p, a, b, '^')
	}
	return a
}

is_ident :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '@' ||
		c == '#' || c == '.' || c == ':' || c == '[' || c == ']' || c == '$'
}

// Text of a balanced (…) starting at p.src[start] == '('; returns the end index after ')'.
match_paren :: proc(s: string, start: int) -> int {
	depth := 0
	for i in start ..< len(s) {
		if s[i] == '(' do depth += 1
		if s[i] == ')' {
			depth -= 1
			if depth == 0 do return i + 1
		}
	}
	return -1
}

@(private = "file")
vec_val :: proc(p: ^Parser, v: ^Vec) -> Expr_Val {
	if p.ctx.collect != nil {
		cv := const_val(0)
		cv.unit = v.unit
		cv.real = !p.ctx.plot.complex
		return cv
	}
	out := make([]complex128, p.ctx.n, context.temp_allocator)
	for i in 0 ..< p.ctx.n do out[i] = complex(v.re[i], v.im[i] if v.im != nil else 0)
	return {v = out, unit = v.unit, real = v.im == nil}
}

@(private = "file")
parse_primary :: proc(p: ^Parser) -> Expr_Val {
	c := peek(p)
	if c == 0 do return fail(p, "expression ends too early")
	if c == '(' {
		p.pos += 1
		v := parse_expr(p)
		if peek(p) != ')' do return fail(p, "missing )")
		p.pos += 1
		return v
	}
	if (c >= '0' && c <= '9') || c == '.' {
		start := p.pos
		// (any non-ASCII byte too: "2.2µ", "1kΩ"; parse_eng says whether it is a number)
		for p.pos < len(p.src) &&
				(is_ident(p.src[p.pos]) || p.src[p.pos] >= 0x80 ||
				((p.src[p.pos] == '+' || p.src[p.pos] == '-') &&
				(p.src[p.pos - 1] == 'e' || p.src[p.pos - 1] == 'E'))) {
			p.pos += 1
		}
		x, ok := parse_eng(p.src[start:p.pos])
		if !ok do return fail(p, fmt.tprintf("bad number \"%s\"", p.src[start:p.pos]))
		cv := const_val(x)
		cv.unit = number_unit(p.src[start:p.pos])
		return cv
	}
	if !is_ident(c) do return fail(p, fmt.tprintf("unexpected \"%c\"", c))
	start := p.pos
	for p.pos < len(p.src) && is_ident(p.src[p.pos]) do p.pos += 1
	name := p.src[start:p.pos]
	if p.pos < len(p.src) && p.src[p.pos] == '(' {
		end := match_paren(p.src, p.pos)
		if end < 0 do return fail(p, "missing )")
		full := p.src[start:end]
		// a raw vector name like v(out) or i(@r1[i])
		if !pins_current(p.ctx.sch, full) do if v := find_vec(p, full); v != nil {
			p.pos = end
			return vec_val(p, v)
		}
		inner := p.src[p.pos + 1:end - 1]
		lname := lower(name)
		if p.ctx.number && !slice.contains(NUMBER_FUNCS[:], lname) {
			return fail(p, fmt.tprintf("%s() is the simulator's", name))
		}
		// probes (VDB(out): db(V(out)) …)
		fn, short := voltage_shorthand(lname)
		if lname == "v" || short {
			p.pos = end
			parts := strings.split(inner, ",", context.temp_allocator)
			a := probe_voltage(p, strings.trim_space(parts[0]))
			if len(parts) > 1 {
				b := probe_voltage(p, strings.trim_space(parts[1]))
				a = binop(p, a, b, '-')
			}
			return call_func(p, fn, {a}) if short else a
		}
		if len(lname) >= 1 && lname[0] == 'i' && !is_func(lname) && lname != "if" {
			p.pos = end
			return probe_current(p, lname[1:], strings.trim_space(inner))
		}
		// functions
		p.pos += 1
		args := make([dynamic]Expr_Val, context.temp_allocator)
		if peek(p) != ')' {
			for {
				append(&args, parse_expr(p))
				if peek(p) == ',' {p.pos += 1; continue}
				break
			}
		}
		if peek(p) != ')' do return fail(p, "missing )")
		p.pos += 1
		return call_func(p, lname, args[:])
	}
	if x, ok := p.ctx.params[lower(name)]; ok do return const_val(x)
	switch lower(name) {
	case "pi": return const_val(math.PI)
	case "time", "frequency":
		if len(p.ctx.plot.vecs) > 0 do return vec_val(p, &p.ctx.plot.vecs[0])
	}
	if v := find_vec(p, name); v != nil do return vec_val(p, v)
	return fail(p, fmt.tprintf("no vector \"%s\"", name))
}

@(private = "file")
FUNCS := [?]string{
	"abs", "sqrt", "exp", "ln", "log", "log10", "db", "mag", "ph", "phase", "re", "real", "im", "imag", "sin", "cos",
	"tan", "atan", "d", "min", "max", "int", "if",
}

// SPICE's voltages through a function: VDB(out) is db(V(out)), VP phase, VM magnitude, VR and VI
// the real and imaginary parts. The function of one (lower case), ok = false for another name.
voltage_shorthand :: proc(lname: string) -> (fn: string, ok: bool) {
	switch lname {
	case "vdb": return "db", true
	case "vp": return "ph", true
	case "vm": return "mag", true
	case "vr": return "re", true
	case "vi": return "im", true
	}
	return "", false
}

is_func :: proc(n: string) -> bool {
	for f in FUNCS do if f == n do return true
	return false
}

// Whether src calls the function name: the name (case ignored, not part of a longer one) then "(".
expr_calls :: proc(src, name: string) -> bool {
	s := lower(src)
	for i := 0; i + len(name) <= len(s); i += 1 {
		if s[i:i + len(name)] != name || (i > 0 && is_ident_char(s[i - 1])) do continue
		j := i + len(name)
		for j < len(s) && (s[j] == ' ' || s[j] == '\t') do j += 1
		if j < len(s) && s[j] == '(' do return true
	}
	return false
}

// The functions of a value's expression that every simulator reads as Vspice does.
@(private = "file")
NUMBER_FUNCS := [?]string{"abs", "sqrt", "exp", "ln", "log10", "sin", "cos", "tan", "atan", "min", "max", "if"}

@(private = "file")
call_func :: proc(p: ^Parser, name: string, args: []Expr_Val) -> Expr_Val {
	if name == "if" do return if_func(p, args)
	if len(args) == 0 do return fail(p, fmt.tprintf("%s() needs an argument", name))
	a := args[0]
	out := make([]complex128, len(a.v), context.temp_allocator)
	unit := a.unit
	switch name {
	case "min", "max":
		if len(args) < 2 do return fail(p, fmt.tprintf("%s(a, b) needs two arguments", name))
		b := args[1]
		n := max(len(a.v), len(b.v))
		o := make([]complex128, n, context.temp_allocator)
		for i in 0 ..< n {
			x, y := real_pair(a, b, i)
			o[i] = complex(min(x, y) if name == "min" else max(x, y), 0)
		}
		return {v = o, unit = unit_sum(a.unit, b.unit), real = true}
	case "d":
		// derivative with respect to the x axis
		if len(a.v) == 1 do return const_val(0)
		x := plot_scale(p.ctx.plot)
		for i in 0 ..< len(a.v) {
			i0, i1 := max(i - 1, 0), min(i + 1, len(a.v) - 1)
			h0, h1 := x[i] - x[i0], x[i1] - x[i]
			// the slopes to both sides, the nearer point's counting more: exact for a parabola
			// whatever the steps. Next to a step far shorter than the other (a simulator's at a
			// corner) the plain slope across both: the short one's is mostly rounding
			if h0 * h1 > 0 && max(abs(h0), abs(h1)) < 1000 * min(abs(h0), abs(h1)) {
				d0 := (a.v[i] - a.v[i0]) / complex(h0, 0)
				d1 := (a.v[i1] - a.v[i]) / complex(h1, 0)
				out[i] = (d0 * complex(h1, 0) + d1 * complex(h0, 0)) / complex(h0 + h1, 0)
				continue
			}
			dx := x[i1] - x[i0]
			out[i] = (a.v[i1] - a.v[i0]) / complex(dx, 0) if dx != 0 else 0
		}
		return {v = out, unit = unit_div(unit, p.ctx.plot.vecs[0].unit), real = a.real}
	case "int":
		if len(a.v) == 1 do return const_val(0)
		x := plot_scale(p.ctx.plot)
		acc: complex128
		for i in 0 ..< len(a.v) {
			if i > 0 do acc += (a.v[i] + a.v[i - 1]) * complex((x[i] - x[i - 1]) / 2, 0)
			out[i] = acc
		}
		return {v = out, unit = unit_mul(unit, p.ctx.plot.vecs[0].unit), real = a.real}
	}
	for x, i in a.v {
		r: complex128
		switch name {
		case "abs", "mag": r = complex(cmplx.abs(x), 0)
		case "sqrt": r = cmplx.sqrt(x)
		case "exp": r = cmplx.exp(x)
		case "ln", "log": r = cmplx.ln(x)
		case "log10": r = cmplx.ln(x) / math.LN10 // core:math/cmplx's log10 multiplies by LN10
		case "db": r = complex(20 * math.log10(max(cmplx.abs(x), 1e-300)), 0)
		case "ph", "phase": r = complex(math.to_degrees(cmplx.phase(x)), 0)
		case "re", "real": r = complex(real(x), 0)
		case "im", "imag": r = complex(imag(x), 0)
		case "sin": r = cmplx.sin(x)
		case "cos": r = cmplx.cos(x)
		case "tan": r = cmplx.tan(x)
		case "atan": r = complex(math.atan(real(x)), 0)
		case: return fail(p, fmt.tprintf("unknown function %s()", name))
		}
		out[i] = r
	}
	switch name {
	case "sqrt": unit = unit_pow(unit, 0.5)
	case "db": unit = "dB"
	case "ph", "phase": unit = "°"
	case "ln", "log", "log10", "exp", "sin", "cos", "tan", "atan": unit = ""
	}
	is_real := false
	switch name {
	case "abs", "mag", "db", "ph", "phase", "re", "real", "im", "imag", "atan": is_real = true
	case: is_real = a.real && all_real(out) // sqrt(-1) is not
	}
	return {v = out, unit = unit, real = is_real}
}

// if(c, a, b): per point, a where c is nonzero, otherwise b. A one-point argument applies to all
// points, as for min and max. The unit is that of a and b (unit_sum).
@(private = "file")
if_func :: proc(p: ^Parser, args: []Expr_Val) -> Expr_Val {
	if len(args) != 3 do return fail(p, "if(cond, a, b) needs three arguments. Correct: if(V(out) > 0.5, 1, 0)")
	c, a, b := args[0], args[1], args[2]
	n := max(len(c.v), len(a.v), len(b.v))
	out := make([]complex128, n, context.temp_allocator)
	for i in 0 ..< n {
		cv := c.v[0 if len(c.v) == 1 else i]
		av := a.v[0 if len(a.v) == 1 else i]
		bv := b.v[0 if len(b.v) == 1 else i]
		out[i] = av if cv != 0 else bv
	}
	return {v = out, unit = unit_sum(a.unit, b.unit), real = a.real && b.real}
}

// Fills {net} {ref} {cur} {pin} into a probe name template.
probe_name :: proc(tmpl, net, ref, cur, pin: string) -> string {
	r := tmpl
	r, _ = strings.replace_all(r, "{net}", net, context.temp_allocator)
	r, _ = strings.replace_all(r, "{ref}", ref, context.temp_allocator)
	r, _ = strings.replace_all(r, "{cur}", cur, context.temp_allocator)
	r, _ = strings.replace_all(r, "{pin}", pin, context.temp_allocator)
	return r
}

@(private = "file")
probe_voltage :: proc(p: ^Parser, asked: string) -> Expr_Val {
	if net_label_name(asked) == "0" do return const_val(0)
	// a port of a block, V(x1.out): the net outside that it is
	out := p.ctx^
	defer p.ctx.sch, p.ctx.at = out.sch, out.at
	net := probe_place(p, asked, true)
	if net == "0" do return const_val(0)
	cands := make([dynamic]string, context.temp_allocator)
	if at := p.ctx.at; at != nil && len(at.path) > 0 {
		if sheet_net_global(at^, net, p.ctx.sim) do append(&cands, tcat("v(", net, ")"), net)
		if sim := p.ctx.sim; sim != nil {
			// (as the netlist has it: temp_node_renamed)
			net = result_net_name(net, sim)
			if sim.dialect != .Vacask && slice.contains(TEMP_NODES[:], net) do net = tcat(net, TEMP_NODE_END)
		}
		net = tcat(strings.join(at.path, ".", context.temp_allocator), ".", net)
	}
	if p.ctx.sim != nil do append(&cands, probe_name(p.ctx.sim.voltage, net, "", "", ""))
	append(&cands, tcat("v(", net, ")"), net)
	// a net in a block, V(x1.mid): Xyce and VACASK name it x1:mid
	if in_block, was := strings.replace_all(net, ".", ":", context.temp_allocator); was {
		append(&cands, tcat("v(", in_block, ")"), in_block)
	}
	for c in cands do if v := find_vec(p, c); v != nil do return vec_val(p, v)
	return fail(p, fmt.tprintf("no voltage for net \"%s\" in this run", asked))
}

// The name of a net or a part in the schematic it is in: V(x1.mid) is mid in the block X1, whose
// schematic p.ctx has from here on (the caller puts it back). A net that is a block's port is the
// one outside.
@(private = "file")
probe_place :: proc(p: ^Parser, name: string, net: bool) -> string {
	if p.ctx.sch == nil || p.ctx.at == nil && !strings.contains_rune(name, '.') do return name
	top := Sheet_Place{sch = p.ctx.sch, base = p.ctx.base}
	at, inner := sheet_place_in(p.ctx.at^ if p.ctx.at != nil else top, name, p.ctx.sim)
	if net do at, inner = sheet_place_net(at, inner)
	p.ctx.at, p.ctx.sch = new_clone(at, context.temp_allocator), at.sch
	return inner
}

// The names a current's vector has when its element is in a block, by the block's path: of
// "i(@r1[i])" in x1, ngspice's "i(@r.x1.r1[i])"; of "ID(M1)", Xyce's "ID(X1:M1)", and of "V1#branch" its
// "V:X1:1#branch"; of "r1:flow(br)", VACASK's "x1:r1:flow(br)".
block_vector_names :: proc(path: []string, name: string) -> [3]string {
	a := strings.index_any(name, "(:#") + 1
	if a > 0 && name[a - 1] != '(' do a = 0 // ("i(@r1[i])" and "ID(M1)", not "r1:flow(br)")
	if a < len(name) && name[a] == '@' do a += 1
	b := a
	for b < len(name) && strings.index_byte("[)#:", name[b]) < 0 do b += 1
	if a == b do return {name, name, name}
	el, kind := name[a:b], name[a:a + 1]
	dots, colons := strings.join(path, ".", context.temp_allocator), strings.join(path, ":", context.temp_allocator)
	return {
		tcat(name[:a], kind, ".", dots, ".", el, name[b:]), tcat(name[:a], colons, ":", el, name[b:]),
		tcat(name[:a], kind, ":", colons, ":", el[1:], name[b:]),
	}
}

// I(R1) – a part's current; Ic(Q1), Id(M1) – the current into one pin (by :cur tag or pin name).
@(private = "file")
probe_current :: proc(p: ^Parser, tag, asked: string) -> Expr_Val {
	out := p.ctx^
	defer p.ctx.sch, p.ctx.at = out.sch, out.at
	ref := probe_place(p, asked, false)
	cands := make([dynamic]string, context.temp_allocator)
	if p.ctx.sch != nil && p.ctx.sim != nil {
		for &c in p.ctx.sch.comps {
			if !strings.equal_fold(c.ref, ref) do continue
			sym := symbol_find(c.sym)
			if sym == nil do break
			for n in current_vector_names(p.ctx.sim, &c, sym, tag) do append(&cands, n)
		}
	}
	append(
		&cands, tcat("i(", ref, ")"), tcat("i(@", lower(ref), "[i", tag, "])"), tcat(lower(ref), ":flow(br)"),
		tcat(ref, "#branch"),
	)
	// VACASK: the sense source Vspice puts at the first node of an R, C, L or D written in a directive
	append(&cands, tcat(sense_source(ref, "1"), ":flow(br)"))
	if at := p.ctx.at; at != nil && len(at.path) > 0 {
		inside := make([dynamic]string, context.temp_allocator)
		for c in cands {
			names := block_vector_names(at.path, c)
			append(&inside, ..names[:])
		}
		cands = inside
	}
	found: ^Vec
	found_name := ""
	for c in cands {
		// ngspice's device currents (@d1[id]) are of the operating point in an .ac, or 0
		if p.ctx.plot.complex && strings.has_prefix(c, "i(@") do continue
		if v := find_vec(p, c); v != nil {found, found_name = v, c; break}
	}
	// ngspice gives a P-channel MOSFET's or JFET's pin currents (@m1[id], @j1[is]) with the
	// sign of the N-channel one: current out of the pin. Into the pin, as for every other part.
	// A winding's current (L1 of a transformer) flows into its first pin: out of its second
	// (VACASK's sense source at that pin has the right sign already).
	flip := found != nil && strings.has_prefix(found_name, "i(@") && p.ctx.sch != nil &&
		p_channel_part(p.ctx.sch, p.ctx.sim, ref)
	flip ||= found != nil && !strings.contains(found_name, "vsns_") && element_second_pin(p.ctx.sch, ref, tag)
	if flip {
		val := vec_val(p, found)
		for &x in val.v do x = -x
		return val
	}
	if found != nil do return vec_val(p, found)
	if p.ctx.plot.complex {
		// an R or C has no sense source in an .ac (ac_sensed_pins): from its pins' voltages
		if len(tag) == 0 do if v, ok := passive_ac_current(p, ref); ok do return v
		return fail(p, fmt.tprintf(
			"no AC current I%s(%s) in this run. Correct: a 0 V source in series with it (VS a b 0), then I(VS)", tag,
			asked,
		))
	}
	return fail(p, fmt.tprintf("no current I%s(%s) in this run", tag, asked))
}

// A part that is a P-channel MOSFET or JFET element (an M or J line with a PMOS, PJF or
// VDMOS pchan model; not a subcircuit, whose currents come from Vspice's sense sources).
// The model is the one the netlist uses (comp_entry): the part's library's when it names one
// (a manufacturer's subcircuit BSS84 is not the built-in PMOS BSS84), the schematic's .model
// directives and saved copies before the libraries.
p_channel_part :: proc(s: ^Schematic, sim: ^Simulator_Def, ref: string) -> bool {
	for &c in s.comps {
		if !strings.equal_fold(c.ref, ref) do continue
		name := value_name(c.value)
		card := tcat(".model ", name, " ", name) // the default card
		// (no folder for a relative .include: its models are looked up in the libraries)
		if e := comp_entry(&c, sch_models(s, sim, {})); e != nil {
			if e.subckt do return false
			card = e.text
		}
		f := strings.fields(replace_parens(card), context.temp_allocator)
		if len(f) < 3 do return false
		switch upper(f[2]) {
		case "PMOS", "PJF": return true
		case "VDMOS": return strings.contains(lower(card), "pchan")
		}
		return false
	}
	return false
}

// Whether pin tag of part ref names an element (:element, a transformer's winding) whose
// first pin is an earlier one: the element's current flows out of this pin. A winding the
// phase option reversed (Phase_Def.swap) the other way round.
@(private = "file")
element_second_pin :: proc(s: ^Schematic, ref, tag: string) -> bool {
	if s == nil || len(tag) == 0 do return false
	for &c in s.comps {
		if !strings.equal_fold(c.ref, ref) do continue
		sym := symbol_find(c.sym)
		if sym == nil do return false
		for pd, k in sym.pins {
			if len(pd.element) == 0 || !(strings.equal_fold(pd.cur, tag) || strings.equal_fold(pd.name, tag)) {
				continue
			}
			second := false
			for q in sym.pins[:k] do if q.element == pd.element do second = true
			sw := sym.phase.swap
			if comp_phase_on(&c) && (pd.name == sw[0] || pd.name == sw[1]) do second = !second
			return second
		}
		return false
	}
	return false
}

// A resistor or capacitor whose value is a plain number: its AC current follows from the voltage
// across it. (Not one with a model, an expression or non-ideal values; an inductor may be coupled.)
@(private = "file")
plain_impedance :: proc(c: ^Comp, sym: ^Symbol) -> (kind: u8, x: f64, ok: bool) {
	if len(sym.pins) != 2 || len(sym.prefix) != 1 || nonideal_active(c, sym) do return
	kind = sym.prefix[0] | 0x20
	if kind != 'r' && kind != 'c' do return
	v, _, _ := passive_value(kind, c.value, false)
	x, ok = number_alone(v)
	return kind, x, ok && x != 0
}

// The pins of a part's own element (from its first) that get a 0 V source in a SPICE netlist with
// an .ac: SPICE has no AC current of a device there (ngspice's @d1[id] is the operating point's,
// Xyce has none). None for a plain resistor or capacitor (passive_ac_current) and a V source.
ac_sensed_pins :: proc(c: ^Comp, sym: ^Symbol) -> int {
	if _, _, plain := plain_impedance(c, sym); plain do return 0
	return sensed_pins(sym)
}

// I = (V(A) - V(B)) / Z for a resistor or capacitor with a plain numeric value.
@(private = "file")
passive_ac_current :: proc(p: ^Parser, ref: string) -> (Expr_Val, bool) {
	s := p.ctx.sch
	if s == nil do return {}, false
	ni := nets_build(s, S.net_prefix)
	for &c, ci in s.comps {
		if !strings.equal_fold(c.ref, ref) do continue
		sym := symbol_find(c.sym)
		if sym == nil do return {}, false
		kind, x, ok := plain_impedance(&c, sym)
		if !ok do return {}, false
		err0 := p.ctx.err
		va := probe_voltage(p, ni.names[ni.pin_net[ci][0]])
		vb := probe_voltage(p, ni.names[ni.pin_net[ci][1]])
		if len(p.ctx.err) > len(err0) {
			p.ctx.err = err0
			return {}, false
		}
		if p.ctx.collect != nil do return const_val(0), true
		f := plot_scale(p.ctx.plot)
		out := make([]complex128, p.ctx.n, context.temp_allocator)
		for i in 0 ..< p.ctx.n {
			a := va.v[0] if len(va.v) == 1 else va.v[i]
			b := vb.v[0] if len(vb.v) == 1 else vb.v[i]
			w := 2 * math.PI * f[i]
			z: complex128
			switch kind {
			case 'r': z = complex(x, 0)
			case 'c': z = complex(0, -1 / (w * x)) if w > 0 else complex(1e300, 0)
			}
			out[i] = (a - b) / z
		}
		return Expr_Val{v = out, unit = "A"}, true
	}
	return {}, false
}

// Raw vector names that hold the current of a part (tag "") or of one of its pins.
current_vector_names :: proc(sim: ^Simulator_Def, c: ^Comp, sym: ^Symbol, tag: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	// the element's name in the netlist ("ILoadstep" for a current source named "Loadstep");
	// VACASK's part currents are its sense sources', named after the part
	vk := sim.dialect == .Vacask
	el := ENGINES[sim.engine].element(c.ref, sym)
	ref := sanitize(c.ref) if vk else el
	lref := lower(ref)
	// pins that name an element (a transformer's windings): that element's current; the part
	// as a whole is its first pin's
	for pd, k in sym.pins {
		if len(pd.element) == 0 do continue
		if len(tag) == 0 ? k != 0 : !(strings.equal_fold(pd.cur, tag) || strings.equal_fold(pd.name, tag)) do continue
		pel, _ := strings.replace_all(pd.element, "{ref}", ref if vk else c.ref, context.temp_allocator)
		lel := lower(pel)
		// with non-ideal values across the winding, or in an .ac: the 0 V source at the pin
		sn := sense_source(c.ref, pd.name)
		append(&out, tcat("i(", sn, ")"), tcat(sn, "#branch"))
		append(
			&out, probe_name(sim.current, pel, pel, "", ""), probe_name(sim.current, lel, lel, "", ""),
			tcat(lel, "#branch"),
		)
		// VACASK: the sense source at the pin
		pin := sanitize(pd.name)
		append(
			&out, probe_name(sim.pin_current, ref, ref, pd.cur, pin),
			probe_name(sim.pin_current, lref, lref, pd.cur, pin),
		)
		return out[:]
	}
	// the 0 V source at its first pin, where the netlist has one (SPICE: a part with non-ideal
	// values, a subcircuit instance, a part in an .ac; VACASK's sense source has the same name)
	if len(tag) == 0 && sym.probe != .Source && len(sym.pins) > 0 {
		sn := sense_source(c.ref, sym.pins[0].name)
		append(&out, tcat("i(", sn, ")"), tcat(sn, "#branch"))
	}
	if len(tag) == 0 {
		if sym.probe == .Source {
			append(
				&out, probe_name(sim.source_current, el, el, "", ""),
				probe_name(sim.source_current, lower(el), lower(el), "", ""),
			)
		} else {
			pin := sanitize(sym.pins[0].name) if len(sym.pins) > 0 else ""
			append(
				&out, probe_name(sim.current, ref, ref, sym.cur, pin),
				probe_name(sim.current, lref, lref, sym.cur, pin),
			)
			// ngspice's current source: i(@i1[current])
			if !vk do append(&out, tcat("i(@", lower(el), "[current])"))
		}
		return out[:]
	}
	for pd in sym.pins {
		if strings.equal_fold(pd.cur, tag) || strings.equal_fold(pd.name, tag) {
			pin := sanitize(pd.name)
			// the 0 V source at the pin first: with something across the pins (a non-ideal
			// value), the element's own current is not the pin's
			sn := sense_source(c.ref, pd.name)
			append(&out, tcat("i(", sn, ")"), tcat(sn, "#branch"))
			append(
				&out, probe_name(sim.pin_current, ref, ref, pd.cur, pin),
				probe_name(sim.pin_current, lref, lref, pd.cur, pin),
			)
		}
	}
	return out[:]
}

@(private = "file")
all_real :: proc(v: []complex128) -> bool {
	for x in v do if imag(x) != 0 do return false
	return true
}
