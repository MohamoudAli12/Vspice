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
import "core:strings"
import "core:testing"
import C "../src"

// The layout of the EDN files Vspice writes (edn_pretty), on random EDN: the same values, comments
// and blank lines kept, the same after a second pass, lines within the width; damaged text given
// back as it is.

@(private = "file")
Gen :: struct {
	state:    u64,
	b:        strings.Builder,
	comments: [dynamic]string, // each comment written, to be found again
	long:     bool, // words or string lines longer than a line may be written
	n:        int,
}

@(private = "file")
rnd :: proc(g: ^Gen, n: int) -> int {
	g.state ~= g.state << 13
	g.state ~= g.state >> 7
	g.state ~= g.state << 17
	return int(g.state % u64(max(n, 1)))
}

@(private = "file")
pick :: proc(g: ^Gen, xs: []string) -> string {return xs[rnd(g, len(xs))]}

// The space between two items: spaces, tabs, commas, line breaks, blank lines, comments.
@(private = "file")
gap :: proc(g: ^Gen, need: bool) {
	switch rnd(g, 10) {
	case 0: strings.write_string(&g.b, "\n\n  ")
	case 1: strings.write_string(&g.b, " ,\t")
	case 2:
		g.n += 1
		c := fmt.aprintf(
			"; c%d %s", g.n, pick(g, {"", "note", "µ Ω", "a \"quoted\" [bracket"}), allocator = context.temp_allocator,
		)
		append(&g.comments, strings.trim_space(c))
		strings.write_string(&g.b, pick(g, {" ", "\n", ""}))
		strings.write_string(&g.b, c)
		strings.write_string(&g.b, "\n")
	case 3: strings.write_string(&g.b, "\n   ")
	case:
		if need || rnd(g, 2) == 0 do strings.write_string(&g.b, " ")
	}
}

@(private = "file")
atom :: proc(g: ^Gen) {
	switch rnd(g, 14) {
	case 0: strings.write_string(&g.b, pick(g, {"0", "-7", "42", "1234567", "-0"}))
	case 1: strings.write_string(&g.b, pick(g, {"0.5", "-1.25", "3.14159", "1e-12", "6.02E23", "100.0", "0.000217"}))
	case 2: strings.write_string(&g.b, pick(g, {":k", ":kind", ":value-offset", ":a.b/c", ":x-1"}))
	case 3:
		strings.write_string(
			&g.b, pick(g, {"nil", "true", "false", "sym", "+", "-", "a/b", "##Inf", "##-Inf", "##NaN"}),
		)
	case 4: strings.write_string(&g.b, pick(g, {`\a`, `\space`, `\newline`, `\(`, `\]`, `\µ`, `\"`}))
	case 5:
		strings.write_string(&g.b, pick(
			g,
			{
				`""`, `"x"`, `"a b c"`, `"q\"uote"`, `"back\\slash"`, `"tab\there"`, `"µΩ√ é 😀"`, `"(not [a { coll"`,
				`"; not a comment"`,
			},
		))
	case 6:
		// a string over several lines
		strings.write_string(&g.b, "\"")
		for i in 0 ..< 1 + rnd(g, 4) {
			if i > 0 do strings.write_string(&g.b, pick(g, {"\\n", "\n"}))
			strings.write_string(&g.b, pick(g, {".subckt x a b", "R1 a b 1k", "", "  indented", ".ends"}))
		}
		strings.write_string(&g.b, "\"")
	case 7:
		if g.long {
			strings.write_string(&g.b, "\"")
			for _ in 0 ..< 10 + rnd(g, 40) do strings.write_string(&g.b, "word ")
			strings.write_string(&g.b, "\"")
		} else do strings.write_string(&g.b, ":w")
	case 8:
		if g.long do strings.write_string(&g.b, strings.repeat("long-symbol-", 2 + rnd(g, 12), context.temp_allocator))
		else do strings.write_string(&g.b, "s")
	case: strings.write_string(&g.b, pick(g, {"1", "2.5", ":a", "\"s\"", "96", "-112"}))
	}
}

@(private = "file")
value :: proc(g: ^Gen, depth: int) {
	if depth <= 0 || rnd(g, 3) == 0 {
		atom(g)
		return
	}
	switch rnd(g, 12) {
	case 0: strings.write_string(&g.b, "#_"); gap(g, true); value(g, depth - 1); gap(g, true); value(g, depth - 1)
	case 1: strings.write_string(&g.b, "#inst "); strings.write_string(&g.b, `"2026-12-22"`)
	case 2, 3:
		// a vector of short vectors of numbers (wires, points)
		strings.write_string(&g.b, "[")
		n := rnd(g, 4) + 1
		for i in 0 ..< rnd(g, 30) {
			if i > 0 do strings.write_string(&g.b, " ")
			strings.write_string(&g.b, "[")
			for j in 0 ..< n {
				if j > 0 do strings.write_string(&g.b, " ")
				strings.write_string(&g.b, pick(g, {"96", "-112", "0", "1024", "0.5", "12.125", "3"}))
			}
			strings.write_string(&g.b, "]")
		}
		strings.write_string(&g.b, "]")
	case 4, 5, 6:
		// a map, or a vector of maps of like keys (parts, flags)
		maps := rnd(g, 2) == 0
		if maps do strings.write_string(&g.b, "[")
		for m in 0 ..< (1 + rnd(g, 6) if maps else 1) {
			if m > 0 do gap(g, true)
			strings.write_string(&g.b, "{")
			for i in 0 ..< rnd(g, 7) {
				if i > 0 do gap(g, true)
				strings.write_string(
					&g.b,
					pick(
						g, {":symbol", ":ref", ":value", ":at", ":rot", ":lib", ":name", "\"key\"", ":k"},
					) if rnd(g, 8) > 0 else "[1 2]",
				)
				gap(g, true)
				value(g, depth - 1)
			}
			strings.write_string(&g.b, "}")
		}
		if maps do strings.write_string(&g.b, "]")
	case:
		open := pick(g, {"[", "(", "#{", "["})
		strings.write_string(&g.b, open)
		for i in 0 ..< rnd(g, 9) {
			if i > 0 do gap(g, true)
			else if rnd(g, 4) == 0 do gap(g, false)
			value(g, depth - 1)
		}
		if rnd(g, 6) == 0 do gap(g, false)
		strings.write_string(&g.b, "]" if open == "[" else ")" if open == "(" else "}")
	}
}

// What is wrong with the layout of text at width, or "".
@(private = "file")
pretty_fault :: proc(text: string, width: int, comments: []string, long: bool) -> string {
	out, ok := C.edn_pretty_print(text, width)
	if !ok do return "not read"
	a, e1 := C.edn_parse_all(text, context.temp_allocator)
	b, e2 := C.edn_parse_all(out, context.temp_allocator)
	if len(e1) > 0 do return C.tcat("the generated text is not EDN: ", e1)
	if len(e2) > 0 do return C.tcat("the layout is not EDN: ", e2)
	if len(a) != len(b) do return "another number of values"
	for x, i in a do if C.edn_to_string(x) != C.edn_to_string(b[i]) do return "other values"
	again, _ := C.edn_pretty_print(out, width)
	if again != out do return C.tcat("a second pass changes it:\n", again)
	for c in comments do if !strings.contains(out, c) do return C.tcat("comment lost: ", c)
	if !strings.has_suffix(out, "\n") do return "no line break at the end"
	for l in strings.split_lines(out, context.temp_allocator) {
		if strings.has_suffix(l, " ") do return C.tcat("spaces at the end of: ", l)
		// (strings and comments may be longer, and a part of them is on the line)
		if !long && strings.rune_count(l) > width && !strings.contains_any(l, "\";") do return C.tcat("too long: ", l)
	}
	return ""
}

@(test)
edn_pretty_fuzz :: proc(t: ^testing.T) {
	fails := 0
	for seed in 1 ..= 3000 {
		g := Gen{state = u64(seed) * 0x9E3779B97F4A7C15 | 1, b = strings.builder_make(context.temp_allocator)}
		g.comments = make([dynamic]string, context.temp_allocator)
		g.long = seed % 4 == 0
		if seed % 5 == 0 do strings.write_string(&g.b, ";; a header\n;; of two lines\n")
		for i in 0 ..< 1 + rnd(&g, 2) {
			if i > 0 do gap(&g, true)
			value(&g, 1 + rnd(&g, 4))
		}
		if rnd(&g, 3) == 0 do gap(&g, false)
		text := strings.to_string(g.b)
		widths := [4]int{120, 80, 120, 60}
		width := widths[seed % 4]
		if why := pretty_fault(text, width, g.comments[:], g.long || width < 80); len(why) > 0 {
			fails += 1
			if fails <= 5 {
				testing.expectf(
					t, false, "seed %d, width %d: %s\n--- in:\n%s\n--- out:\n%s", seed, width, why, text,
					C.edn_pretty(text, width),
				)
			}
		}
		// narrow: still the same values, nothing lost, stable
		if why := pretty_fault(text, 10 + seed % 30, g.comments[:], true); len(why) > 0 {
			fails += 1
			if fails <= 5 do testing.expectf(t, false, "seed %d, narrow: %s\n--- in:\n%s", seed, why, text)
		}
		// damaged: a byte left out or doubled; given back as it is when it is no EDN
		if len(text) > 2 {
			k := rnd(&g, len(text))
			bad := C.tcat(text[:k], text[k + 1:]) if seed % 2 == 0 else C.tcat(text[:k + 1], text[k:])
			_, err := C.edn_parse_all(bad, context.temp_allocator)
			out := C.edn_pretty(bad)
			if len(err) > 0 && out != bad {
				fails += 1
				if fails <= 5 do testing.expectf(t, false, "seed %d: a damaged text was changed:\n%s", seed, bad)
			} else if len(err) == 0 {
				_, err2 := C.edn_parse_all(out, context.temp_allocator)
				testing.expectf(t, len(err2) == 0, "seed %d: damaged but read, its layout is not: %s", seed, err2)
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, fails == 0, "%d of 3000 cases failed", fails)
}

// Cases of their own: what is there, as it should look.
@(test)
edn_pretty_cases :: proc(t: ^testing.T) {
	Case :: struct {
		text, want: string,
		width:    int,
	}
	cases := []Case {
		{"", "\n", 120},
		{"{}", "{}\n", 120},
		{";; only a comment", ";; only a comment\n", 120},
		{"{:a 1 :bb 2}", "{:a 1 :bb 2}\n", 120},
		// keys on lines of their own, their values in a column
		{"{:a 1 :bbb 2 :cc [1 2 3]}", "{:a   1\n :bbb 2\n :cc  [1 2 3]}\n", 14},
		// a table of numbers: whole ones to the right, decimals by their points
		{"[[1 0.5] [100 12.25] [-7 3.0]]", "[[  1  0.5]  [100 12.25]\n [ -7  3.0]]\n", 26},
		// maps as a table, a gap where one has no key
		{"[{:n \"0\" :at [1 2]} {:n \"clk\" :at [3 4] :rot 90} {:n \"q\" :rot 180}]",
			"[{:n \"0\"   :at [1 2]}\n {:n \"clk\" :at [3 4] :rot 90}\n {:n \"q\"             :rot 180}]\n", 40},
		// a comment that was on its own line stays there; one after an item stays after it
		{"[;; first\n 1 2 ; two\n 3]", "[;; first\n 1\n 2 ; two\n 3]\n", 6},
		{"[\n;; first\n1]", "[\n ;; first\n 1]\n", 120},
		// the last item a comment: the bracket on the next line
		{"[1 2 ; end\n]", "[1\n 2 ; end\n]\n", 120},
		// a string's line breaks as they are
		{"{:text \"a\\nb\" :k 1}", "{:text \"a\nb\"\n :k    1}\n", 120},
		// blank lines between items kept, one
		{"[{:a 1}\n\n\n {:a 2}]", "[{:a 1}\n\n {:a 2}]\n", 120},
		// top-level items each on a line
		{"#_ [1 2] :x", "#_ [1 2]\n:x\n", 120},
		// a comment between #_ and the item it leaves out
		{"[#_ ;; why\n {:a 1} 2]", "[#_ ;; why\n {:a 1}\n 2]\n", 120},
	}
	for c in cases {
		got, ok := C.edn_pretty_print(c.text, c.width)
		testing.expectf(t, ok && got == c.want, "%q at %d:\n%s\nwanted:\n%s", c.text, c.width, got, c.want)
	}
	// not EDN: as it is
	for bad in ([]string{"[1 2", "{:a 1]", "\"open", "]", "#_", "#_ ]"}) {
		testing.expect_value(t, C.edn_pretty(bad), bad)
	}
}
