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

// Syntax highlighting of the code the text window shows (SPICE models and netlists, Lua,
// Verilog-A, VACASK netlists). A line at a time, in one pass and without allocating: each
// piece of it (Hl_Span) has a kind, and the kind a colour of the theme. What differs per language
// is in CODE_LANGS. A comment or string that goes on over lines is the Hl_State the next line
// starts in: code_line_states finds them once for a text, and then only the lines on the screen
// are cut into pieces.

Code_Lang :: enum u8 {None, Spice, Lua, Veriloga, Vacask}

Hl_Kind :: enum u8 {
	Plain, Comment, Keyword,
	Directive, // .model, `include, $temperature
	String, Number,
	Name, // a parameter: name=
	Expr, // {…}
}

Hl_Span :: struct {
	start, end: int, // bytes of the line
	kind:       Hl_Kind,
}

// What a line starts inside of: a comment or a string (kind; .Plain: neither) that ends at close.
Hl_State :: struct {
	kind:  Hl_Kind,
	close: Hl_Close,
	level: i32, // the "=" of a long bracket: ]==]
}

Hl_Close :: enum u8 {Star_Slash, Long_Bracket, Double_Quote, Single_Quote}

@(private = "file")
Lang_Def :: struct {
	comment:   string, // to the end of the line, anywhere in it
	spice:     bool, // "*" lines, "$ " comments, .cards, {…}; words keep "." and ":", any case
	block:     bool, // /* … */
	long:      bool, // [[ … ]], --[==[ … ]==]
	single:    bool, // '…' strings
	directive: string, // the characters a directive starts with
	params:    bool, // name= is a parameter
	multiline: bool, // something in it goes on over lines
	keywords:  [2][]string,
}

@(private = "file")
VA_KEYWORDS := []string{
	"module", "endmodule", "analog", "begin", "end", "function", "endfunction", "input", "output", "inout",
	"electrical", "thermal", "ground", "branch", "parameter", "localparam", "aliasparam", "real", "integer", "string",
	"genvar", "from", "exclude", "inf", "if", "else", "for", "while", "repeat", "case", "endcase", "default",
	"generate", "endgenerate", "initial", "nature", "endnature", "discipline", "enddiscipline",
}

@(private = "file")
CODE_LANGS := [Code_Lang]Lang_Def {
	.None = {},
	.Spice = {
		comment = ";", spice = true, single = true, directive = ".", params = true,
		keywords = {
			{
				"pulse", "sin", "sine", "exp", "pwl", "sffm", "am", "ac", "dc", "poly", "table", "value", "params:",
				"param", "npn", "pnp", "nmos", "pmos", "vdmos", "njf", "pjf", "sw", "csw", "vswitch", "iswitch",
			}, {},
		},
	},
	.Lua = {
		comment = "--", long = true, single = true, multiline = true,
		keywords = {
			{
				"and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local",
				"nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
			}, {},
		},
	},
	.Veriloga = {comment = "//", block = true, directive = "`$", multiline = true, keywords = {VA_KEYWORDS, {}}},
	// (a netlist has the Verilog-A of its behavioural sources in it: embed)
	.Vacask = {
		comment = "//", block = true, directive = "`$", params = true, multiline = true,
		keywords = {
			{
				"load", "include", "embed", "subckt", "ends", "model", "parameters", "global", "control", "endc",
				"analysis", "options", "save", "sweep", "var",
			}, VA_KEYWORDS,
		},
	},
}

// One line being cut into pieces.
Highlighter :: struct {
	lang:  Code_Lang,
	line:  string,
	pos:   int,
	state: Hl_State, // at pos; once hl_next has no more, what the next line starts in
	next:  Hl_Span, // found behind plain text, given after it (next.end 0: none)
	begun: bool, // something but blanks was before pos
}

highlighter :: proc(lang: Code_Lang, line: string, state: Hl_State = {}) -> Highlighter {
	return {lang = lang, line = line, state = state}
}

// The line's next piece: they follow each other from its first byte to its last, none empty, none
// cut inside a character. false at the line's end.
hl_next :: proc(h: ^Highlighter) -> (span: Hl_Span, ok: bool) {
	if h.next.end > 0 {
		span, h.next = h.next, {}
		return span, true
	}
	start := h.pos
	for h.pos < len(h.line) {
		at := h.pos
		kind := hl_token(h)
		if kind == .Plain do continue
		span = {at, h.pos, kind}
		if at == start do return span, true
		h.next = span
		return {start, at, .Plain}, true
	}
	return {start, h.pos, .Plain}, h.pos > start
}

// Past the token at h.pos (one byte at least): its kind.
@(private = "file")
hl_token :: proc(h: ^Highlighter) -> Hl_Kind {
	s, i := h.line, h.pos
	def := &CODE_LANGS[h.lang]
	if h.state.kind != .Plain do return hl_inside(h, i)
	c := s[i]
	first := !h.begun
	if c != ' ' && c != '\t' do h.begun = true
	// comments
	if len(def.comment) > 0 && strings.has_prefix(s[i:], def.comment) {
		if def.long {
			if level, n := long_bracket(s[i + 2:]); n > 0 {
				h.state = {.Comment, .Long_Bracket, level}
				return hl_inside(h, i + 2 + n)
			}
		}
		h.pos = len(s)
		return .Comment
	}
	dollar := c == '$' && (i == 0 || s[i - 1] == ' ') && i + 1 < len(s) && s[i + 1] == ' '
	if def.spice && (first && c == '*' || dollar) {
		h.pos = len(s)
		return .Comment
	}
	if def.block && c == '/' && i + 1 < len(s) && s[i + 1] == '*' {
		h.state = {.Comment, .Star_Slash, 0}
		return hl_inside(h, i + 2)
	}
	// strings
	if def.long && c == '[' do if level, n := long_bracket(s[i:]); n > 0 {
		h.state = {.String, .Long_Bracket, level}
		return hl_inside(h, i + n)
	}
	if c == '"' || c == '\'' && def.single {
		h.state = {.String, .Double_Quote if c == '"' else .Single_Quote, 0}
		return hl_inside(h, i + 1)
	}
	// {…}, to its own }
	if def.spice && c == '{' {
		depth := 0
		h.pos = len(s)
		for k in i ..< len(s) {
			if s[k] == '{' do depth += 1
			else if s[k] == '}' do depth -= 1
			if depth == 0 {
				h.pos = k + 1
				break
			}
		}
		return .Expr
	}
	next_is_digit := i + 1 < len(s) && is_digit(s[i + 1])
	// (a SPICE card is a line's first word)
	if strings.index_byte(def.directive, c) >= 0 && !(def.spice && (!first || next_is_digit)) {
		h.pos = word_end(s, i + 1, def.spice)
		return .Directive if h.pos > i + 1 else .Plain
	}
	if is_digit(c) || c == '.' && next_is_digit {
		h.pos = number_end(s, i)
		// a SPICE name may start with a digit: 2N3904, 1N4148
		return .Number if !def.spice || spice_number(s[i:h.pos]) else .Plain
	}
	h.pos = word_end(s, i, def.spice)
	if h.pos == i {
		h.pos += 1
		return .Plain
	}
	w := s[i:h.pos]
	// (EXP(…) is a source, exp(…) in a*exp(b) a function as any other)
	if !def.spice || i == 0 || s[i - 1] == ' ' || s[i - 1] == '\t' do for list in def.keywords do for k in list {
		if len(k) == len(w) && (k == w || def.spice && strings.equal_fold(k, w)) do return .Keyword
	}
	if def.params {
		k := h.pos
		for k < len(s) && s[k] == ' ' do k += 1
		if k < len(s) && s[k] == '=' && (k + 1 == len(s) || s[k + 1] != '=') do return .Name
	}
	return .Plain
}

// Past the comment or string h is in, looked through from byte from: to its end, else the line's.
// A comment and a long string go on in the next line; a quoted one when "\" is before its end.
@(private = "file")
hl_inside :: proc(h: ^Highlighter, from: int) -> Hl_Kind {
	s, st := h.line, h.state
	h.pos = len(s)
	h.begun = true
	switch st.close {
	case .Star_Slash:
		if k := strings.index(s[from:], "*/"); k >= 0 {
			h.pos = from + k + 2
			h.state = {}
		}
	case .Long_Bracket:
		for k := from; k < len(s); {
			if s[k] != ']' {
				k += 1
				continue
			}
			e := k + 1
			for e < len(s) && s[e] == '=' do e += 1
			if e < len(s) && s[e] == ']' && e - k - 1 == int(st.level) {
				h.pos = e + 1
				h.state = {}
				break
			}
			k = e // (it may be a "]" that starts the end)
		}
	case .Double_Quote, .Single_Quote:
		quote := u8('"') if st.close == .Double_Quote else '\''
		escapes := !CODE_LANGS[h.lang].spice
		h.state = {}
		for k := from; k < len(s); k += 1 {
			if s[k] == quote {
				h.pos = k + 1
				break
			}
			if escapes && s[k] == '\\' {
				if k + 1 == len(s) do h.state = st
				k += 1
			}
		}
		// (a character after a "\" may have more bytes: none of them is a quote)
	}
	return st.kind
}

// The long bracket ("[[", "[==[") s starts with: its "=" and its length, 0 for none.
@(private = "file")
long_bracket :: proc(s: string) -> (level: i32, n: int) {
	if len(s) == 0 || s[0] != '[' do return
	k := 1
	for k < len(s) && s[k] == '=' do k += 1
	if k == len(s) || s[k] != '[' do return
	return i32(k - 1), k + 1
}

@(private = "file")
word_byte :: proc(c: u8) -> bool {return is_ident_char(c) || c >= 0x80}

@(private = "file")
word_end :: proc(s: string, i: int, spice: bool) -> int {
	k := i
	for k < len(s) && (word_byte(s[k]) || spice && (s[k] == '.' || s[k] == ':' || s[k] == '$')) do k += 1
	return k
}

// Past a number and what is written on to it: 10k, 1.5e-9, 0x1F.
@(private = "file")
number_end :: proc(s: string, i: int) -> int {
	k := i
	digits := true // only digits and points so far: an "e" is an exponent's
	for k < len(s) && (word_byte(s[k]) || s[k] == '.') {
		if digits && (s[k] == 'e' || s[k] == 'E') && k + 2 < len(s) && (s[k + 1] == '-' || s[k + 1] == '+') &&
		   is_digit(s[k + 2]) {
			k += 1
		}
		if s[k] != '.' && !is_digit(s[k]) do digits = false
		k += 1
	}
	return k
}

// Whether a word that starts as a number is one: digits, an exponent, a unit in letters.
@(private = "file")
spice_number :: proc(w: string) -> bool {
	k := 0
	for k < len(w) && (is_digit(w[k]) || w[k] == '.') do k += 1
	if k + 1 < len(w) && (w[k] == 'e' || w[k] == 'E') {
		e := k + 1
		if w[e] == '-' || w[e] == '+' do e += 1
		if e < len(w) && is_digit(w[e]) {
			for e < len(w) && is_digit(w[e]) do e += 1
			k = e
		}
	}
	for c in w[k:] do if c < 0x80 && !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') do return false
	return true
}

// What each line starts in; nil for a language with nothing that goes on over lines.
code_line_states :: proc(lang: Code_Lang, lines: []string, allocator := context.allocator) -> []Hl_State {
	if !CODE_LANGS[lang].multiline do return nil
	out := make([]Hl_State, len(lines), allocator)
	st: Hl_State
	for l, i in lines {
		out[i] = st
		h := highlighter(lang, l, st)
		for _ in hl_next(&h) {}
		st = h.state
	}
	return out
}

// The current theme's colours of the kinds, readable on the text window.
code_colors :: proc() -> [Hl_Kind]Color {
	out := [Hl_Kind]Color {
		.Plain = th.fg, .Comment = th.muted, .Keyword = th.accent, .Directive = th.accent, .String = th.s_directive,
		.Number = th.s_value, .Name = th.s_label, .Expr = th.s_op_value,
	}
	for &c in out do for _ in 0 ..< 8 {
		if abs(luma(c) - luma(th.input)) >= 0.3 do break
		c = mix(c, th.fg, 0.25)
	}
	return out
}
