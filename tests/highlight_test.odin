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
import "core:math/rand"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import C "../src"

// The pieces of a line as "kind:text|kind:text", plain ones left out.
@(private = "file")
pieces :: proc(lang: C.Code_Lang, line: string, state: C.Hl_State = {}) -> string {
	b := strings.builder_make(context.temp_allocator)
	h := C.highlighter(lang, line, state)
	for s in C.hl_next(&h) do if s.kind != .Plain {
		if strings.builder_len(b) > 0 do strings.write_byte(&b, '|')
		fmt.sbprintf(&b, "%v:%s", s.kind, line[s.start:s.end])
	}
	return strings.to_string(b)
}

@(test)
highlight_kinds :: proc(t: ^testing.T) {
	Case :: struct {
		lang:       C.Code_Lang,
		line, want: string,
	}
	cases := []Case {
		{.Spice, "* a comment 10k", "Comment:* a comment 10k"},
		{.Spice, "R1 in out 10k ; load", "Number:10k|Comment:; load"},
		{.Spice, "R1 a b 1meg $ load", "Number:1meg|Comment:$ load"},
		{.Spice, "X1 $G_DPWR a 2N3904", ""},
		{.Spice, ".model 2N3904 NPN(IS=1.5e-14 BF = 300)",
			"Directive:.model|Keyword:NPN|Name:IS|Number:1.5e-14|Name:BF|Number:300"},
		{.Spice, "+ r={a*{b}+1} v='x y' .5", "Name:r|Expr:{a*{b}+1}|Name:v|String:'x y'|Number:.5"},
		{.Spice, "E1 a 0 VALUE {V(a", "Number:0|Keyword:VALUE|Expr:{V(a"},
		{.Spice, "B1 a b V=a*b if(x==1)", "Name:V|Number:1"},
		{.Spice, "V1 a b EXP(0 1) sin", "Keyword:EXP|Number:0|Number:1|Keyword:sin"},
		{.Spice, "B1 a b I=2*exp(x)", "Name:I|Number:2"},
		{.Lua, "local x = 0x1F -- note", "Keyword:local|Number:0x1F|Comment:-- note"},
		{.Lua, `s = "a\"b" .. 'c' t[1]`, `String:"a\"b"|String:'c'|Number:1`},
		{.Lua, "a --[[ in ]] b --[==[ x ]] ]==] return",
			"Comment:--[[ in ]]|Comment:--[==[ x ]] ]==]|Keyword:return"},
		{.Lua, "x = [[text]] ends", "String:[[text]]"},
		{.Lua, "a[b[1]] = 2", "Number:1|Number:2"},
		{.Veriloga, "`include \"disciplines.vams\" // std",
			"Directive:`include|String:\"disciplines.vams\"|Comment:// std"},
		{.Veriloga, "I(a) <+ $vt * 1.0e-3; /* x */ end", "Directive:$vt|Number:1.0e-3|Comment:/* x */|Keyword:end"},
		{.Vacask, "model m1 sp_diode is=1e-09 tj=tj", "Keyword:model|Name:is|Number:1e-09|Name:tj"},
		{.Vacask, "  electrical a; // n", "Keyword:electrical|Comment:// n"},
	}
	for c in cases do testing.expect_value(t, pieces(c.lang, c.line), c.want)
}

// Comments and strings over several lines.
@(test)
highlight_lines :: proc(t: ^testing.T) {
	Case :: struct {
		lang: C.Code_Lang,
		text: string,
		want: string, // the last line's pieces
	}
	cases := []Case {
		{.Veriloga, "a /* one\n// two \"\nthree */ real x", "Comment:three */|Keyword:real"},
		{.Lua, "--[==[ one\n]] two\n]==] end", "Comment:]==]|Keyword:end"},
		{.Lua, "s = [[ one\n]=] two ]] end", "String:]=] two ]]|Keyword:end"},
		{.Lua, "s = \"one\\\ntwo\" end", "String:two\"|Keyword:end"},
		{.Lua, "s = \"one\nend", "Keyword:end"}, // not closed: only its line
		{.Spice, "R1 a b {x\nR2 a b 1k", "Number:1k"},
	}
	for c in cases {
		lines := strings.split(c.text, "\n", context.temp_allocator)
		states := C.code_line_states(c.lang, lines, context.temp_allocator)
		last := len(lines) - 1
		testing.expect_value(t, pieces(c.lang, lines[last], states[last] if states != nil else {}), c.want)
	}
}

// Random lines, made of what the languages treat specially and of any bytes: the pieces are the
// whole line in order, never empty nor cut inside a character, whatever the line starts in.
@(test)
highlight_fuzz :: proc(t: ^testing.T) {
	rand.reset(20261228)
	WORDS := []string {
		"[", "[[", "]]", "[==[", "]==]", "]=", "=", "==", "--", "--[[", "/*", "*/", "/", "//", "*", "\"", "'",
		"\\", "`", "$", "$ ", " ", "\t", ";", "{", "}", "(", ")", ".", "..", "+", "-", "e", "1e", "1e-", "1e-9", "10k",
		"2N3904", ".model", "module", "local", "end", "NPN", "µ", "Ω", "€", "🙂", "é", "\\é", "x", "IS=",
		"a =", "0x", "\r", "",
	}
	b := strings.builder_make(context.temp_allocator)
	for round in 0 ..< 60_000 {
		strings.builder_reset(&b)
		any_bytes := round % 4 == 0
		for _ in 0 ..< rand.int_max(24) {
			if any_bytes do strings.write_byte(&b, u8(rand.int_max(256)))
			else do strings.write_string(&b, WORDS[rand.int_max(len(WORDS))])
		}
		line := strings.to_string(b)
		st := C.Hl_State{}
		if rand.int_max(3) == 0 {
			st = {
				.Comment if rand.int_max(2) == 0 else .String, C.Hl_Close(rand.int_max(len(C.Hl_Close))),
				i32(rand.int_max(3)),
			}
		}
		for lang in C.Code_Lang {
			at, n := 0, 0
			h := C.highlighter(lang, line, st)
			for s in C.hl_next(&h) {
				n += 1
				if s.start != at || s.end <= s.start || s.end > len(line) || n > len(line) {
					testing.expectf(t, false, "%v %q: piece %v after byte %d", lang, line, s, at)
					return
				}
				at = s.end
				if !any_bytes && at < len(line) && !utf8.rune_start(line[at]) {
					testing.expectf(t, false, "%v %q: cut inside a character at %d", lang, line, at)
					return
				}
			}
			if at != len(line) || (len(line) > 0 && h.state.kind == .Plain && h.state != {}) {
				testing.expectf(t, false, "%v %q: ended at %d in %v", lang, line, at, h.state)
				return
			}
		}
	}
}

// Text n times.
@(private = "file")
repeated :: proc(s: string, n: int) -> string {return strings.repeat(s, n, context.temp_allocator)}

@(private = "file")
lines_ms :: proc(lang: C.Code_Lang, lines: []string) -> f64 {
	start := time.tick_now()
	st: C.Hl_State
	for l in lines {
		h := C.highlighter(lang, l, st)
		for _ in C.hl_next(&h) {}
		st = h.state
	}
	return time.duration_milliseconds(time.tick_since(start))
}

// 100 000 lines of code are gone through in one go (when the window opens, only for what goes on
// over lines), and the 60 lines of a screen in far less than a frame. One line of a megabyte of
// the worst there is takes time in step with its length. The limits are loose: a test build is
// not optimised, and CI machines are slow; what takes the square of the length is far over them.
@(test)
highlight_speed :: proc(t: ^testing.T) {
	code := [C.Code_Lang][]string {
		.None = {"a log's line: 10 errors"},
		.Spice = {
			".model D1N4148 D(IS=2.52e-9 RS=0.568 N=1.752 BV=100 IBV=100u CJO=4p VJ=0.4 M=0.333 TT=20n)",
			"E1 out 0 VALUE {LIMIT(V(inp,inn)*1e5, V(vee)+1.5, V(vcc)-1.5)} ; output", "* a comment",
			"R1 in out 10k",
		},
		.Lua = {
			"local function step(t, v) -- one step", "  if v.inp > 0.5 and not on then return 'x', 1.5e-9 end",
			"--[[ over", "two lines ]] local s = \"a\\\"b\"",
		},
		.Veriloga = {
			"`include \"disciplines.vams\"", "  I(d, s) <+ $limexp(V(g, s) / 0.026) * 1.0e-12; // current",
			"/* over", "two lines */ parameter real is = 1e-14 from [0:inf);",
		},
		.Vacask = {
			"subckt amp (inp inn out)", "  r1 (inp out) vspice_r r=1000 tj=25.0", "/* over",
			"two */ analysis tran1 tran stop=2e-05",
		},
	}
	for lang in C.Code_Lang {
		lines := make([]string, 100_000, context.temp_allocator)
		for &l, i in lines do l = code[lang][i % len(code[lang])]
		start := time.tick_now()
		C.code_line_states(lang, lines, context.temp_allocator)
		open := time.duration_milliseconds(time.tick_since(start))
		all := lines_ms(lang, lines)
		screen := lines_ms(lang, lines[50_000:50_060])
		fmt.printfln(
			"highlight %v: 100000 lines opened in %.1f ms, all %.1f ms, a screen %.3f ms", lang, open, all, screen,
		)
		testing.expectf(t, open < 3000, "%v: 100000 lines take %.0f ms to open", lang, open)
		testing.expectf(t, screen < 8, "%v: a screen takes %.1f ms", lang, screen)
	}
	for p in ([]string{
		"[", "[=", "[==[", "]", "]=", "]]", "{", "}", "{}", "'", "\"", "\\", "\\\"", "--", "/", "/*", "*/", "$ ", "$",
		"`", "a ", "a  ", " ", "=", ".", "1e-", "e", "9", "µ", "[[]]", "--[[]]", "''", "a=", "a", "\x00",
	}) {
		line := []string{repeated(p, 1_000_000 / len(p))}
		for lang in C.Code_Lang {
			ms := lines_ms(lang, line)
			testing.expectf(t, ms < 3000, "%v: a megabyte of %q takes %.0f ms", lang, p, ms)
		}
	}
	// what a frame looks at of such a line
	long := repeated("µ", 500_000)
	shown := C.text_shown(long, 1000, 14)
	testing.expect(t, len(shown) < 2000 && utf8.valid_string(shown), "a long line is cut for the screen")
	testing.expect_value(t, C.text_shown("short", 1000, 14), "short")
}

// Every theme's colours can be read on the text window.
@(test)
highlight_colors :: proc(t: ^testing.T) {
	setup()
	C.themes = {}
	C.themes_load()
	old := C.th
	defer C.th = old
	testing.expect(t, len(C.themes) > 10, "the themes are there")
	for th in C.themes {
		C.th = th
		for c, k in C.code_colors() {
			d := abs(C.luma(c) - C.luma(th.input))
			testing.expectf(t, d >= 0.25, "%s: %v is hard to read (%.2f)", th.name, k, d)
		}
	}
}
