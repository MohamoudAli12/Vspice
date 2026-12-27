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

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:math"
import "core:math/rand"
import "core:strings"

// LTspice's random functions, in part values and directives: a Monte Carlo analysis is a
// .step run with them (.step param run 1 100 1), each run with its own numbers.
//   mc(x, y)   x·(1 ± y), uniform          flat(x)   −x … x, uniform
//   gauss(x)   normal, mean 0, σ = x       wc(x, y)  x·(1 − y) or x·(1 + y): the worst cases
// Vspice draws the numbers and writes them into the netlist, so every simulator runs them. Each
// place a function is written draws its own number (R1 {mc(1k,0.01)} and R2 {mc(1k,0.01)}
// differ); a .param with one gives every part that uses it the same.
// The draws depend on the run's .step value, not on the time: a run repeats, and
// .step param run 101 200 1 draws other numbers than 1 100 1.
// wc: the k-th wc() in the schematic takes bit k of the run number (the .step value): runs
// 0 … 2^N−1 go through every corner of N of them; run −1 and a run without .step are the
// nominal x.

RANDOM_FUNCS :: [?]string{"mc", "flat", "gauss", "wc"}

// What a netlist's draws depend on.
Random_Run :: struct {
	seed: string, // the run's .step assignment ("run=3"); "" without .step
	run:  Maybe(int), // wc's run number; nil: the nominal value
}

@(private = "file")
Random_Draw :: struct {
	gen: runtime.Random_Generator,
	run: Maybe(int),
	wc:  int, // the wc() calls so far
}

// A copy of the schematic with the random functions in its part values and directives drawn.
// The schematic itself when it has none; nl.random says whether a number was drawn.
random_schematic :: proc(nl: ^Netlist, s: ^Schematic, rr: Random_Run) -> ^Schematic {
	if !has_random(s) do return s
	// (hashed: a generator's seed has room for 32 bytes, and a parameter's name may be longer)
	// a block draws its own numbers for each part that is it (its suffix), and its wc() calls go on
	// counting
	state := rand.create(hash.fnv64a(transmute([]byte)tcat("Vspice is awesome ", rr.seed, nl.sheet.suffix)))
	d := Random_Draw{gen = rand.default_random_generator(&state), run = rr.run, wc = nl.wc}
	defer nl.wc = d.wc
	sr := sch_draft(s)
	for &c in sr.comps do c.value = random_text(c.value, &d)
	for &t in sr.texts do if t.directive do t.text = random_text(t.text, &d)
	// a call not drawn (ngspice's gauss of three values) is no Monte Carlo
	for c, i in sr.comps do if c.value != s.comps[i].value do nl.random = true
	for t, i in sr.texts do if t.text != s.texts[i].text do nl.random = true
	return sr
}

// Whether a schematic's part values or directives call a random function.
has_random :: proc(s: ^Schematic) -> bool {
	for c in s.comps do if has_random_call(c.value) do return true
	for t in s.texts do if t.directive && has_random_call(t.text) do return true
	return false
}

has_random_call :: proc(t: string) -> bool {
	low := lower(t)
	funcs := RANDOM_FUNCS
	for f in funcs {
		at := 0
		for {
			k := strings.index(low[at:], f)
			if k < 0 do break
			k += at
			e := k + len(f)
			for e < len(low) && (low[e] == ' ' || low[e] == '\t') do e += 1
			if (k == 0 || !is_ident_char(low[k - 1])) && e < len(low) && low[e] == '(' do return true
			at = k + 1
		}
	}
	return false
}

// t with each call of a random function replaced by its number (or, when its arguments are not
// numbers – mc(1k, tol) – by an expression with the drawn number in it, in braces outside them).
@(private = "file")
random_text :: proc(t: string, d: ^Random_Draw) -> string {
	if !has_random_call(t) do return t
	b := strings.builder_make(context.temp_allocator)
	depth := 0
	i := 0
	for i < len(t) {
		c := t[i]
		if is_ident_start(c) && (i == 0 || !is_ident_char(t[i - 1])) {
			j := i
			for j < len(t) && is_ident_char(t[j]) do j += 1
			k := j
			for k < len(t) && (t[k] == ' ' || t[k] == '\t') do k += 1
			if k < len(t) && t[k] == '(' {
				if end := match_paren(t, k); end > 0 {
					// the arguments first: mc(mc(1k, 0.1), 0.01)
					args := comma_split(random_text(t[k + 1:end - 1], d))
					if r, ok := random_call(lower(t[i:j]), args, d, depth == 0); ok {
						strings.write_string(&b, r)
						i = end
						continue
					}
				}
			}
			strings.write_string(&b, t[i:j])
			i = j
			continue
		}
		if c == '{' do depth += 1
		if c == '}' do depth = max(depth - 1, 0)
		strings.write_byte(&b, c)
		i += 1
	}
	return strings.to_string(b)
}

// One call: its number, or an expression; false for a function that is not one of these or the
// wrong number of arguments (ngspice's gauss(nom, rvar, sigma) stays as it is).
@(private = "file")
random_call :: proc(name: string, args: []string, d: ^Random_Draw, bare: bool) -> (string, bool) {
	context.random_generator = d.gen
	// x·(1 + y·u) for mc and wc, x·u for flat and gauss
	u := 0.0
	scaled := false
	switch name {
	case "mc":
		if len(args) != 2 do return "", false
		u, scaled = rand.float64_range(-1, 1), true
	case "wc":
		if len(args) != 2 do return "", false
		scaled = true
		if run, ok := d.run.?; ok && run >= 0 do u = 1 if (u64(run) >> u64(d.wc % 64)) & 1 == 1 else -1
		d.wc += 1
	case "flat":
		if len(args) != 1 do return "", false
		u = rand.float64_range(-1, 1)
	case "gauss":
		if len(args) != 1 do return "", false
		u = rand.norm_float64()
	case:
		return "", false
	}
	x, xok := parse_eng(args[0])
	y, yok := 0.0, true
	if scaled do y, yok = parse_eng(args[1])
	// numbers alone: "1k*0.01" starts with one but is an expression
	if xok && yok && is_number_token(strings.trim_space(args[0])) &&
			(!scaled || is_number_token(strings.trim_space(args[1]))) {
		v := x * (1 + y * u) if scaled else x * u
		if math.is_nan(v) || math.is_inf(v) do return "", false
		return fmt.tprintf("%.9g", v), true
	}
	us := fmt.tprintf("%.9g", u)
	e := fmt.tprintf("((%s)*(1+(%s)*(%s)))", args[0], args[1], us) if scaled else
		fmt.tprintf("((%s)*(%s))", args[0], us)
	return tcat("{", e, "}") if bare else e, true
}
