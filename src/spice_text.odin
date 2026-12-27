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
import "core:slice"
import "core:strconv"
import "core:strings"

// Reading SPICE text: lines with their "+" continuations, the names cards define, the words
// of a card. Shared by the library reader, the netlist writers, the model repair and the
// importers, so that they all read a card the same way.

// The lines of a SPICE text with each "+" continuation joined onto the line it continues,
// blank lines dropped. Comment lines ("*") are kept as lines of their own and may stand
// between a line and its continuations, as SPICE reads them.
// comments = false: comment lines are left out, and so is the text after a ";" (an inline
// comment).
spice_lines :: proc(text: string, comments := true) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	last := -1 // the line a "+" line continues
	for raw in split_lines(text) {
		t := strings.trim_space(raw)
		if !comments {
			if i := strings.index_byte(t, ';'); i >= 0 do t = strings.trim_space(t[:i])
			if len(t) > 0 && t[0] == '*' do continue
		}
		if len(t) == 0 do continue
		if t[0] == '+' && last >= 0 {
			out[last] = tcat(out[last], " ", strings.trim_space(t[1:]))
			continue
		}
		if t[0] != '*' do last = len(out)
		append(&out, t)
	}
	return out[:]
}

// The cards of a SPICE text: spice_lines without the comments.
spice_cards :: proc(text: string) -> []string {return spice_lines(text, comments = false)}

// Where the card that starts at lines[k] ends (the index after its last "+" line). Blank and
// comment lines between its "+" lines belong to it; the ones after its last "+" line do not.
// text gives a line's text, trimmed.
card_end :: proc(lines: []$T, k: int, text: proc(l: T) -> string) -> int {
	m := k + 1
	for m < len(lines) {
		t := text(lines[m])
		if len(t) > 0 && t[0] == '+' {
			m += 1
			continue
		}
		if len(t) == 0 || t[0] == '*' {
			j := m
			for j < len(lines) && (len(text(lines[j])) == 0 || text(lines[j])[0] == '*') do j += 1
			if j < len(lines) && len(text(lines[j])) > 0 && text(lines[j])[0] == '+' {
				m = j
				continue
			}
		}
		break
	}
	return m
}

// The card lines[k:m] (card_end) as one line, without the comments in it.
card_joined :: proc(lines: []string) -> string {
	return strings.join(spice_cards(strings.join(lines, "\n", context.temp_allocator)), " ", context.temp_allocator)
}

// A SPICE text with each card on one line, for what may be split over its "+" lines (a call's
// arguments, an expression in braces); the other lines, the title among them, as they are.
cards_joined :: proc(text: string) -> string {
	lines := split_lines(text)
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for k := 0; k < len(lines); {
		m := card_end(lines, k, proc(l: string) -> string {return strings.trim_space(l)})
		if k == 0 || strings.has_prefix(strings.trim_space(lines[k]), "*") do m = k + 1
		append(&out, lines[k] if m == k + 1 else card_joined(lines[k:m]))
		k = m
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

// "(", ")" as spaces and "=" with spaces around it: ".model D D(IS=1n)" → ".model D D  IS = 1n ",
// so that strings.fields gives the name, the type and each parameter's key, "=" and value.
// An expression in braces ("{Avol/(2*pi*GBW)}") stays as it is: one word.
replace_parens :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	depth := 0
	for i in 0 ..< len(s) {
		ch := s[i]
		switch {
		case ch == '{': depth += 1; strings.write_byte(&b, ch)
		case ch == '}': depth = max(0, depth - 1); strings.write_byte(&b, ch)
		case depth > 0: strings.write_byte(&b, ch)
		case ch == '(' || ch == ')': strings.write_byte(&b, ' ')
		case ch == '=': strings.write_string(&b, " = ")
		case: strings.write_byte(&b, ch)
		}
	}
	return strings.to_string(b)
}

// The name a .model or .subckt line gives, as written ("" for none).
card_name :: proc(line: string) -> string {
	f := strings.fields(replace_parens(line), context.temp_allocator)
	return f[1] if len(f) > 1 else ""
}

// The names (lower case) that .model and .subckt lines define; with vacask, VACASK's "model"
// and "subckt" lines too.
card_names :: proc(lines: []string, vacask := false) -> map[string]bool {
	m := make(map[string]bool, 16, context.temp_allocator)
	for l in lines {
		f := strings.fields(replace_parens(l), context.temp_allocator)
		if len(f) < 2 do continue
		switch lower(f[0]) {
		case ".model", ".subckt": m[lower(f[1])] = true
		case "model", "subckt": if vacask do m[lower(f[1])] = true
		}
	}
	return m
}

// The "k = v" pairs of a card's fields from word `from` on (keys in lower case), and the
// flags: the words that are neither a key nor a value ("savecurrents").
card_params :: proc(f: []string, from: int) -> (keys, vals, flags: [dynamic]string) {
	keys = make([dynamic]string, context.temp_allocator)
	vals = make([dynamic]string, context.temp_allocator)
	flags = make([dynamic]string, context.temp_allocator)
	for i := from; i < len(f); {
		if i + 2 < len(f) && f[i + 1] == "=" {
			append(&keys, lower(f[i]))
			append(&vals, f[i + 2])
			i += 3
			continue
		}
		if f[i] != "=" && !(i + 1 < len(f) && f[i + 1] == "=") do append(&flags, f[i])
		i += 1
	}
	return
}

// ".include file", ".inc file", ".lib file", ".lib file section": the file, relative to base_dir,
// and the section ("" for none). A file in quotes may have spaces in its name; without quotes an
// .include's may too, and a comment after it ("; …", "$ …") is no part of it.
include_line :: proc(line, base_dir: string) -> (path, section: string, ok: bool) {
	t := strings.trim_space(line)
	cmd := directive_cmd(t)
	if cmd != ".include" && cmd != ".inc" && cmd != ".lib" do return
	r := strings.trim_space(t[len(cmd):])
	if len(r) == 0 do return
	p, after := r, ""
	if q := r[0]; q == '"' || q == '\'' {
		e := strings.index_byte(r[1:], q)
		if e < 0 do p = r[1:]
		else do p, after = r[1:1 + e], r[e + 2:]
	} else {
		p = strings.trim_space(p[:inline_comment_at(p)])
		if sp := strings.index_any(p, " \t"); cmd == ".lib" && sp > 0 do p, after = p[:sp], p[sp:]
	}
	if len(p) == 0 do return
	if cmd == ".lib" {
		if w := strings.fields(after[:inline_comment_at(after)], context.temp_allocator); len(w) > 0 do section = w[0]
	}
	if strings.has_prefix(p, "~/") do p = path_join(home_dir(), p[2:])
	if !is_abs(p) && len(base_dir) > 0 do p = path_join(base_dir, p)
	return p, section, true
}

include_path :: proc(line, base_dir: string) -> (path: string, ok: bool) {
	p, _, is := include_line(line, base_dir)
	return p, is
}

// The text an .include or .lib line brings in (a .lib's section: that part of the file alone);
// ok false for another line, and for a file (or a section) that is not there.
include_text :: proc(line, base_dir: string) -> (path, text: string, ok: bool) {
	p, section, is := include_line(line, base_dir)
	if !is do return
	t := read_text(p, context.temp_allocator) or_return
	if len(section) > 0 do t = lib_section(t, section) or_return
	return p, t, true
}

// A file an .include or .lib line brings in.
Included :: struct {
	path, text: string,
	scoped:     bool, // text has the file's blocks named after it, for another file has some of their names
}

// The files that lines include, in their order. A simulator has one card of each name, so where two
// files have the same one (two converters, each with its own DIODE_IDEAL), what each uses inside its
// parts is named after the file (blocks_renamed_as): both keep their own. A file that includes others
// stays as it is (their paths are read from its folder).
included_files :: proc(lines: []string, base_dir: string) -> []Included {
	out := make([dynamic]Included, context.temp_allocator)
	owner := make(map[string]string, 64, context.temp_allocator) // a name's first file
	clash := make(map[string]bool, 8, context.temp_allocator) // the files with a name of another's
	for l in lines {
		p, text, ok := include_text(l, base_dir)
		if !ok do continue
		append(&out, Included{path = p, text = text})
		for n in card_names(split_lines(text)) {
			if n not_in owner do owner[n] = p
			else if owner[n] != p do clash[p], clash[owner[n]] = true, true
		}
	}
	stems := make(map[string]string, 8, context.temp_allocator) // the file each name in front is of
	files: for &f in out do if clash[f.path] {
		for l in split_lines(f.text) do if _, nested := include_path(l, ""); nested do continue files
		stem := stem_name(f.path)
		for i := 2; (lower(stem) in stems) && stems[lower(stem)] != f.path; i += 1 {
			stem = tcat(stem_name(f.path), "_", itoa(i))
		}
		stems[lower(stem)] = f.path
		text, n, _ := blocks_renamed_as(f.text, stem)
		if n > 0 do f.text, f.scoped = text, true
	}
	return out[:]
}

// The section of a library file: its lines between ".lib name" and ".endl".
lib_section :: proc(text, name: string) -> (string, bool) {
	out := make([dynamic]string, context.temp_allocator)
	in_it, found := false, false
	for l in split_lines(text) {
		switch cmd := directive_cmd(l); {
		case cmd == ".endl": in_it = false
		case cmd == ".lib" && !in_it:
			// (with a second word it is a call of another file's section)
			f := strings.fields(l, context.temp_allocator)
			if len(f) == 2 && strings.equal_fold(strings.trim(f[1], "\"'"), name) do in_it, found = true, true
		case in_it: append(&out, l)
		}
	}
	return strings.join(out[:], "\n", context.temp_allocator), found
}

// Where a line's comment starts: a ";", or a "$" after a space with a space after it ("$N_0002"
// is OrCAD's node name); the line's length without one. Not in quotes.
inline_comment_at :: proc(l: string) -> int {
	quote: u8 = 0
	for c, i in transmute([]u8)l {
		switch {
		case quote != 0: if c == quote do quote = 0
		case c == '"': quote = c
		case c == ';': return i
		case c == '$' && (i == 0 || l[i - 1] == ' ' || l[i - 1] == '\t') &&
			(i + 1 == len(l) || l[i + 1] == ' ' || l[i + 1] == '\t'):
			return i
		}
	}
	return len(l)
}

// Where the model or subcircuit name stands on an element line, counted in strings.fields of
// replace_parens(line): D a k MODEL, Q c b e [s] MODEL, J d g s MODEL, M d g s b MODEL. 0 for
// the other elements (X lines name their subcircuit last, before any parameters).
element_model_field :: proc(letter: u8) -> int {
	switch letter | 0x20 {
	case 'd', 'q', 'j', 'm': return model_field_from(letter)
	}
	return 0
}

// Where the fields of a line are: runs without separators (seps), from a byte on.
word_spans :: proc(s: string, from: int, seps: string) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	for i := from; i < len(s); {
		for i < len(s) && strings.index_byte(seps, s[i]) >= 0 do i += 1
		j := i
		for j < len(s) && strings.index_byte(seps, s[j]) < 0 do j += 1
		if j > i do append(&out, [2]int{i, j})
		i = j
	}
	return out[:]
}

// How many subcircuits a netlist is in after line l, from the depth before it (they nest):
// SPICE's .subckt and .ends, VACASK's subckt and ends.
subckt_depth :: proc(depth: int, l: string, vacask := false) -> int {
	cmd := directive_cmd(l)
	if cmd == ("subckt" if vacask else ".subckt") do return depth + 1
	if strings.has_prefix(cmd, "ends" if vacask else ".ends") do return max(depth - 1, 0) // (".ends;" too)
	return depth
}

// The line with the .ends of the subcircuit that starts at line from, past those of the ones in it.
// In a file that leaves one out, the first .ends; len(lines) when there is none.
subckt_end :: proc(lines: []string, from: int) -> int {
	first := len(lines)
	depth := 0
	for l, k in lines[from:] {
		depth = subckt_depth(depth, l)
		if depth == 0 do return from + k
		if first == len(lines) && directive_cmd(l) == ".ends" do first = from + k
	}
	return first
}

// "10k", "4.7u", "1Meg", "2.2nF", "1e-6" – a number with an optional SI prefix and unit letters.
is_number_token :: proc(t: string) -> bool {
	i, ok := scan_number(t)
	if !ok do return false
	// prefix and unit: letters only (µ allowed)
	for ch in t[i:] {
		if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == 'µ' || ch == 'μ' || ch == '%' || ch == 'Ω') {
			return false
		}
	}
	return true
}

// The value of a number alone ("-2.5u"), not of an expression that starts with one ("2u*3").
number_alone :: proc(t: string) -> (v: f64, ok: bool) {
	if !is_number_token(t) do return
	return parse_eng(t)
}

// LTspice's ".param Duty 0.46" and ".param Ton (Duty*Tsw)", without "=": "Duty=0.46" and
// "Ton={(Duty*Tsw)}", which ngspice, Xyce and VACASK read (they stop at the first). rest is the
// line after ".param"; with an "=" it stays as it is.
param_with_equals :: proc(rest: string) -> string {
	r := strings.trim_space(rest)
	if strings.contains_rune(r, '=') do return r
	sp := strings.index_any(r, " \t")
	if sp <= 0 || !is_identifier(r[:sp]) do return r
	name, val := r[:sp], strings.trim_space(r[sp:])
	if is_number_token(val) || (strings.has_prefix(val, "{") && strings.has_suffix(val, "}")) {
		return tcat(name, "=", val)
	}
	return tcat(name, "={", val, "}")
}

// The text of the .include'd files and .lib sections in place of their lines, recursively (to
// depth 4), each between "* from <file>" comments, without the .end a file has (it would end the
// netlist there); a file that cannot be read stays an .include (the simulator says so). So the
// simulator reads the cards as Vspice fixes them for it (Xyce: indented lines, PSpice's POLY and
// TABLE forms, a section whose .endl has no name; ngspice: a port named GND, .ALIAS).
inline_includes :: proc(text, base_dir: string, depth := 0) -> string {
	b := strings.builder_make(context.temp_allocator)
	lines := split_lines(text)
	for l, i in lines {
		done := false
		if depth < 4 {
			if p, body, ok := include_text(l, base_dir); ok {
				fmt.sbprintf(
					&b, "* from %s\n%s\n* end of %s", p, inline_includes(body, dir_of(p), depth + 1), base_name(p),
				)
				done = true
			}
		}
		if !done && (depth == 0 || directive_cmd(l) != ".end") do strings.write_string(&b, strings.trim_right(l, "\r"))
		if i < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// PSpice's ".ALIAS TLV2432A TLV2432 SUBCKT" (another name for a subcircuit, which no other
// simulator reads) as a subcircuit of that name calling the other one; an alias of a model, or
// of a subcircuit the text does not define, is left out as a comment.
pspice_aliases :: proc(text: string) -> string {
	if !strings.contains(lower(text), ".alias") do return text
	ports := make(map[string]string, 8, context.temp_allocator)
	for l in spice_cards(text) { // (its ports may be on "+" lines)
		if directive_cmd(l) != ".subckt" do continue
		if w := card_words(l); len(w) > 1 do ports[lower(w[1])] = strings.join(w[2:], " ", context.temp_allocator)
	}
	b := strings.builder_make(context.temp_allocator)
	lines := split_lines(text)
	for l, i in lines {
		t := strings.trim_space(l)
		f := strings.fields(t, context.temp_allocator)
		if len(f) >= 3 && lower(f[0]) == ".alias" {
			p, has := ports[lower(f[2])]
			if has && (len(f) < 4 || lower(f[3]) == "subckt") {
				fmt.sbprintf(&b, "* %s\n.subckt %s %s\nX%s %s %s\n.ends %s", t, f[1], p, f[1], p, f[2], f[1])
			} else {
				fmt.sbprintf(&b, "* %s (left out: PSpice's alias of what is not a subcircuit here)", t)
			}
		} else {
			strings.write_string(&b, l)
		}
		if i < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// An E/G/F/H line with PSpice's bracketed control pairs, "ECMR 84 99 (2,99) 1" or
// "EGND 99 0 POLY (2) (3,0) (4,0) 0 .5 .5", in the plain form every simulator reads:
// "ECMR 84 99 2 99 1", "EGND 99 0 POLY(2) 3 0 4 0 0 .5 .5". Lines with an expression
// ({…}, VALUE, TABLE) and other elements stay as they are.
pspice_paren_nodes :: proc(l: string) -> string {
	t := strings.trim_space(l)
	if len(t) == 0 || strings.index_byte("eEgGfFhH", t[0]) < 0 do return l
	if strings.index_any(t, "{=") >= 0 || strings.index_byte(t, '(') < 0 do return l
	up := upper(t)
	if strings.contains(up, "TABLE") || strings.contains(up, "VALUE") || strings.contains(up, "LAPLACE") ||
			strings.contains(up, "FREQ") {
		return l
	}
	r, _ := strings.replace_all(t, ",", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, "(", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, ")", " ", context.temp_allocator)
	f := strings.fields(r, context.temp_allocator)
	out := make([dynamic]string, context.temp_allocator)
	for i := 0; i < len(f); i += 1 {
		if strings.equal_fold(f[i], "poly") && i + 1 < len(f) {
			append(&out, tcat("POLY(", f[i + 1], ")"))
			i += 1
			continue
		}
		append(&out, f[i])
	}
	return strings.join(out[:], " ", context.temp_allocator)
}

// e with each name in it (an identifier: not after a letter, digit, '.' or '$') replaced by what
// repl gives for it (the name itself to keep it). probes_kept: the nodes and parts that V(…) and
// I(…) name are left as they are (a node may have a parameter's name).
idents_rewritten :: proc(
	e: string, repl: proc(w: string, data: rawptr) -> string, data: rawptr, probes_kept := false,
) -> string {
	b := strings.builder_make(context.temp_allocator)
	paren, probe := 0, -1 // the ( depth, and that of the V(…) or I(…) inside
	i := 0
	for i < len(e) {
		c := e[i]
		if !is_ident_start(c) || (i > 0 && (is_ident_char(e[i - 1]) || e[i - 1] == '.' || e[i - 1] == '$')) {
			switch c {
			case '(': paren += 1
			case ')':
				if paren == probe do probe = -1
				paren = max(0, paren - 1)
			}
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		j := i
		for j < len(e) && is_ident_char(e[j]) do j += 1
		w := e[i:j]
		if probes_kept && j < len(e) && e[j] == '(' && probe < 0 && (lower(w) == "v" || lower(w) == "i") {
			probe = paren + 1
		}
		strings.write_string(&b, w if probe >= 0 else repl(w, data))
		i = j
	}
	return strings.to_string(b)
}

// The subcircuits a line of a netlist is in, for nodes_rewritten: the ports of each (lower case),
// the innermost last; none at the top level.
Subckt_Scopes :: [][]string

// A netlist with its nodes of the names words (lower case) renamed to what repl gives (w itself
// to keep it): on the element, .subckt, .ic and .nodeset lines, outside {…} before the line's
// first "=" and its PARAMS:, and in every V(…). The names of the elements, the parameters and
// what else an expression reads stay.
nodes_rewritten :: proc(
	text: string, words: []string, repl: proc(w: string, scopes: Subckt_Scopes) -> string,
) -> string {
	low_all := lower(text)
	any_word := false
	for w in words do if strings.contains(low_all, w) do any_word = true
	if !any_word do return text
	b := strings.builder_make(context.temp_allocator)
	lines := split_lines(text)
	scopes := make([dynamic][]string, context.temp_allocator)
	changed := false
	card := false // in a card whose nodes are looked at
	only_probes := false // (an .ic's or .nodeset's: those in V(…) alone)
	brace, paren, vparen := 0, 0, -1 // the depths of {…} and (…), and that of the V(…) inside
	past := false // after the "=" or the PARAMS:
	for l, li in lines {
		if li > 0 do strings.write_byte(&b, '\n')
		t := strings.trim_left_space(l)
		if li == 0 || len(t) == 0 || t[0] == '*' {
			strings.write_string(&b, l)
			continue
		}
		skip := 0 // the words before its nodes: the element's name, .subckt and its name
		if t[0] == '+' do skip = 1 if strings.has_prefix(t, "+ ") || strings.has_prefix(t, "+\t") else 0
		else {
			brace, paren, vparen, past = 0, 0, -1, false
			cmd := directive_cmd(t)
			card = t[0] != '.' || cmd == ".subckt" || cmd == ".ic" || cmd == ".nodeset"
			only_probes = cmd == ".ic" || cmd == ".nodeset"
			skip = 2 if cmd == ".subckt" else 1
			if cmd == ".subckt" {
				m := card_end(lines, li, proc(l: string) -> string {return strings.trim_space(l)})
				w := card_words(lower(card_joined(lines[li:m])))
				append(&scopes, w[min(2, len(w)):])
			}
			if cmd == ".ends" && len(scopes) > 0 do pop(&scopes)
		}
		if !card {
			strings.write_string(&b, l)
			continue
		}
		for i := 0; i < len(l); {
			c := l[i]
			if !is_ident_start(c) || (i > 0 && (is_ident_char(l[i - 1]) || l[i - 1] == '.' || l[i - 1] == '$')) {
				switch c {
				case '{': brace += 1
				case '}': brace = max(0, brace - 1)
				case '(':
					paren += 1
					if vparen < 0 && i > 0 && l[i - 1] | 0x20 == 'v' && (i < 2 || !is_ident_char(l[i - 2])) {
						vparen = paren
					}
				case ')':
					if paren == vparen do vparen = -1
					paren = max(0, paren - 1)
				case '=': if brace == 0 && vparen < 0 do past = true
				}
				strings.write_byte(&b, c)
				i += 1
				if (c == ' ' || c == '\t') && i > 1 && l[i - 2] != ' ' && l[i - 2] != '\t' do skip -= 1
				continue
			}
			j := i
			for j < len(l) && is_ident_char(l[j]) do j += 1
			w := l[i:j]
			i = j
			k := j // the next character: a name before "=" is a parameter's
			for k < len(l) && (l[k] == ' ' || l[k] == '\t') do k += 1
			if is_params_keyword(l[j - len(w):min(j + 1, len(l))]) do past = true
			node := vparen > 0 || (skip <= 0 && brace == 0 && !past && !only_probes && !(k < len(l) && l[k] == '='))
			if node && !(j < len(l) && (l[j] == '(' || l[j] == '.')) && slice.contains(words, lower(w)) {
				if n := repl(w, scopes[:]); n != w {
					w = n
					changed = true
				}
			}
			strings.write_string(&b, w)
		}
	}
	return strings.to_string(b) if changed else text
}

// The words of a card (its lines joined) before its parameters, PARAMS: or the first name=value
// ("k = v" too), and before a comment: a .subckt line's name and ports, an X line's nodes and
// subcircuit.
card_words :: proc(line: string) -> []string {
	f := strings.fields(replace_parens(line[:inline_comment_at(line)]), context.temp_allocator)
	for k in 1 ..< len(f) {
		if is_params_keyword(f[k]) || lower(f[k]) == "params" || (k + 1 < len(f) && f[k + 1] == "=") do return f[:k]
	}
	return f
}

// The subcircuit an X line calls, the last word before its parameters; "" for none.
x_line_subckt :: proc(line: string) -> string {
	w := card_words(line)
	return w[len(w) - 1] if len(w) > 1 else ""
}

// The parameters of a netlist with one of these names (lower case), which the simulator keeps for
// its own (TI's LMR50410: ".PARAM freq=700k" in its subcircuits), renamed with a "_" after it:
// where it is defined (a .param, a subcircuit's PARAMS:) and where it is used, which is that
// subcircuit (everywhere for one at the top level), and the X lines that set it. Elsewhere TIME,
// TEMP … are the simulator's own; a node of that name stays, also in V(…). of_subckts: the names
// that are its own for a subcircuit's parameters alone; of_locals: those to rename for its .param lines.
reserved_params_renamed :: proc(
	text: string, names: []string, of_subckts: []string = nil, of_locals: []string = nil,
) -> string {
	low := lower(text)
	found := len(of_subckts) > 0 || len(of_locals) > 0
	for r in names do if strings.contains(low, r) do found = true
	if !found do return text
	// (a .PARAM's names may be on its "+" lines: TI's LMR33620C, "+  freq=2100k")
	lines := split_lines(cards_joined(text))
	// where each is defined: "<scope>|<name>", the scope "" (the top level) or a subcircuit's name
	defs := make(map[string]bool, 8, context.temp_allocator)
	scope := make([dynamic]string, context.temp_allocator)
	for l in lines {
		tl := lower(strings.trim_space(l))
		f := strings.fields(tl, context.temp_allocator)
		if len(f) == 0 do continue
		switch f[0] {
		case ".ends": if len(scope) > 0 do pop(&scope)
		case ".subckt":
			if len(f) < 2 do continue
			append(&scope, f[1])
			for n in assigned_names(tl) {
				if slice.contains(names, n) || slice.contains(of_subckts, n) do defs[tcat(f[1], "|", n)] = true
			}
		case ".param", ".params":
			for n in assigned_names(tl) {
				if slice.contains(names, n) || len(scope) > 0 && slice.contains(of_locals, n) {
					defs[tcat(scope[len(scope) - 1] if len(scope) > 0 else "", "|", n)] = true
				}
			}
		}
	}
	if len(defs) == 0 do return text
	// the new names: not one the netlist has
	renamed := make(map[string]string, 8, context.temp_allocator)
	for k in defs {
		n := k[strings.index_byte(k, '|') + 1:]
		if n in renamed do continue
		nn := tcat(n, "_")
		for strings.contains(low, nn) do nn = tcat(nn, "_")
		renamed[n] = nn
	}
	Scope :: struct {
		defs:    ^map[string]bool,
		renamed: ^map[string]string,
		scopes:  []string, // the top level, and the subcircuits it is in
	}
	rename :: proc(w: string, data: rawptr) -> string {
		sc := (^Scope)(data)
		n := lower(w)
		if n not_in sc.renamed do return w
		for s in sc.scopes do if tcat(s, "|", n) in sc.defs do return sc.renamed[n]
		return w
	}
	clear(&scope)
	changed := false
	for &l in lines {
		t := strings.trim_space(l)
		if len(t) == 0 || t[0] == '*' do continue
		cmd := directive_cmd(t)
		if cmd == ".ends" {
			if len(scope) > 0 do pop(&scope)
			continue
		}
		if f := strings.fields(t, context.temp_allocator); cmd == ".subckt" && len(f) > 1 do append(&scope, lower(f[1]))
		scopes := make([dynamic]string, context.temp_allocator)
		append(&scopes, "")
		append(&scopes, ..scope[:])
		sc := Scope{defs = &defs, renamed = &renamed, scopes = scopes[:]}
		out := t
		is_def := cmd == ".param" || cmd == ".params" || cmd == ".subckt"
		set := assignments(t)
		switch {
		case (is_def || t[0] | 0x20 == 'x') && len(set) > 0:
			// the names it sets and their values (not the nodes, nor the subcircuit's name). An X
			// line's names are its subcircuit's: "X1 a b SUB PARAMS: FREQ={FREQ}"
			named := &sc
			callee := Scope{defs = &defs, renamed = &renamed, scopes = {lower(x_line_subckt(t))}}
			if !is_def do named = &callee
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, t[:set[0][0]])
			for n, k in set {
				strings.write_string(&b, rename(t[n[0]:n[1]], named))
				end := set[k + 1][0] if k + 1 < len(set) else len(t)
				strings.write_string(&b, idents_rewritten(t[n[1]:end], rename, &sc, true))
			}
			out = strings.to_string(b)
		case strings.contains(t, "{"):
			// an element's or a .model's values: the expressions in {…}
			b := strings.builder_make(context.temp_allocator)
			depth, from := 0, 0
			for c, i in t {
				if c == '{' {
					if depth == 0 {
						strings.write_string(&b, t[from:i + 1])
						from = i + 1
					}
					depth += 1
				} else if c == '}' && depth > 0 {
					depth -= 1
					if depth == 0 {
						strings.write_string(&b, idents_rewritten(t[from:i], rename, &sc, true))
						from = i
					}
				}
			}
			strings.write_string(&b, t[from:])
			out = strings.to_string(b)
		}
		if out != t {
			l = out
			changed = true
		}
	}
	return strings.join(lines, "\n", context.temp_allocator) if changed else text
}

// The names that a subcircuit's own .param lines set and the top level's do too (lower case). Xyce may
// read such a name in another .param of the subcircuit as the one of the top level.
shadowing_params :: proc(text: string) -> []string {
	top, inside := make([dynamic]string, context.temp_allocator), make([dynamic]string, context.temp_allocator)
	depth := 0
	for l in split_lines(cards_joined(text)) {
		t := lower(strings.trim_space(l))
		switch directive_cmd(t) {
		case ".subckt": depth += 1
		case ".ends": depth = max(0, depth - 1)
		case ".param", ".params": append(&inside if depth > 0 else &top, ..assigned_names(t))
		}
	}
	out := make([dynamic]string, context.temp_allocator)
	for n in inside do if slice.contains(top[:], n) do add_unique(&out, n)
	return out[:]
}

// ngspice reads the names in an X line's arguments in the subcircuit first: with a parameter R of AMP's
// own, "X1 a b AMP G={R}" sets G to that one, not to the R outside. Such an argument is a parameter of
// its own outside, on the line before ("R={R}" by itself it reads outside).
x_args_outside :: proc(text: string) -> string {
	own := make(map[string][dynamic]string, 8, context.temp_allocator) // each subcircuit's parameters
	scope := make([dynamic]string, context.temp_allocator)
	lines := split_lines(cards_joined(text))
	for l in lines {
		t := lower(strings.trim_space(l))
		cmd := directive_cmd(t)
		switch cmd {
		case ".ends": if len(scope) > 0 do pop(&scope)
		case ".subckt", ".param", ".params":
			if f := strings.fields(t, context.temp_allocator); cmd == ".subckt" do append(&scope, f[min(1, len(f) - 1)])
			if len(scope) == 0 do continue
			names := own[scope[len(scope) - 1]]
			if names == nil do names = make([dynamic]string, context.temp_allocator)
			append(&names, ..assigned_names(t))
			own[scope[len(scope) - 1]] = names
		}
	}
	if len(own) == 0 do return text
	Arg :: struct {
		names: []string, // the subcircuit's
		own:   string, // the argument
		inside: bool,
	}
	low, count := lower(text), 0
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for l, i in lines {
		t := strings.trim_space(l)
		if i == 0 || len(t) == 0 || t[0] | 0x20 != 'x' {
			append(&out, l)
			continue
		}
		t = t[:inline_comment_at(t)]
		set := assignments(t)
		names := own[lower(x_line_subckt(t))]
		b := strings.builder_make(context.temp_allocator)
		if len(set) > 0 do strings.write_string(&b, t[:set[0][0]])
		moved := false
		for n, k in set {
			end := set[k + 1][0] if k + 1 < len(set) else len(t)
			eq := n[1] + strings.index_byte(t[n[1]:], '=') + 1
			a := Arg{names = names[:], own = lower(t[n[0]:n[1]])}
			idents_rewritten(t[eq:end], proc(w: string, data: rawptr) -> string {
				a := (^Arg)(data)
				n := lower(w)
				if n != a.own && slice.contains(a.names, n) do a.inside = true
				return w
			}, &a, true)
			if !a.inside {
				strings.write_string(&b, t[n[0]:end])
				continue
			}
			name := ""
			for len(name) == 0 || strings.contains(low, name) {
				count += 1
				name = fmt.tprintf("arg%d_%s", count, a.own)
			}
			append(&out, tcat(".param ", name, "=", strings.trim_space(t[eq:end])))
			fmt.sbprintf(&b, "%s{{%s}} ", t[n[0]:eq], name)
			moved = true
		}
		append(&out, strings.trim_space(strings.to_string(b)) if moved else l)
	}
	return strings.join(out[:], "\n", context.temp_allocator) if count > 0 else text
}

// The names a line assigns (lower case).
assigned_names :: proc(l: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for n in assignments(l) do append(&out, lower(l[n[0]:n[1]]))
	return out[:]
}

// Where the names a line assigns are (start, end): those before an "=" (not "==", "<=", ">=",
// "!=") outside (…) and {…}.
assignments :: proc(l: string) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	depth := 0
	for i in 0 ..< len(l) {
		switch l[i] {
		case '(', '{': depth += 1
		case ')', '}': depth = max(0, depth - 1)
		case '=':
			if depth > 0 || (i + 1 < len(l) && l[i + 1] == '=') ||
					(i > 0 && strings.index_byte("=<>!", l[i - 1]) >= 0) {
				continue
			}
			j := i
			for j > 0 && (l[j - 1] == ' ' || l[j - 1] == '\t') do j -= 1
			k := j
			for k > 0 && is_ident_char(l[k - 1]) do k -= 1
			if k < j do append(&out, [2]int{k, j})
		}
	}
	return out[:]
}

// A node named TEMP in a subcircuit (Diodes' AL8860: "E_ABM15 N148964 0 VALUE { if(V(TEMP) >
// 150 …"): in PSpice's mode ngspice reads TEMP as the temperature, also in V(TEMP) ("no such
// function 'x1.'"). Inside .subckt … .ends, as temp_n; TEMP the temperature stays. The nets of
// the schematic keep their names.
temp_node_renamed :: proc(text: string) -> string {
	return nodes_rewritten(text, TEMP_NODES[:], proc(w: string, scopes: Subckt_Scopes) -> string {
		return tcat(w, TEMP_NODE_END) if len(scopes) > 0 else w
	})
}

TEMP_NODES := [?]string{"temp", "temper"}
TEMP_NODE_END :: "_n"

// A node named GND: ground, but the port of a subcircuit that has one of that name (its caller
// may connect it elsewhere). ngspice takes both for ground, Xyce neither.
gnd_nodes_resolved :: proc(text: string) -> string {
	return nodes_rewritten(text, {"gnd"}, proc(w: string, scopes: Subckt_Scopes) -> string {
		if len(scopes) > 0 && slice.contains(scopes[len(scopes) - 1], "gnd") do return tcat(w, "_n")
		return "0"
	})
}

// The same for lines without a netlist's title line (a subcircuit alone, a directive).
gnd_resolved :: proc(lines: string) -> string {return gnd_nodes_resolved(tcat("\n", lines))[1:]}

// The kind (lower case) of a switch model with these parameters: PSpice's own switches take a
// threshold and a hysteresis too, "VSWITCH(VT=1 VH=0.1)", which are ngspice's SW and CSW.
switch_model_type :: proc(typ: string, keys: []string) -> string {
	if typ == "vswitch" && (slice.contains(keys, "vt") || slice.contains(keys, "vh")) do return "sw"
	if typ == "iswitch" && (slice.contains(keys, "it") || slice.contains(keys, "ih")) do return "csw"
	return typ
}

// OrCAD's net names "$N_0002" (Diodes' AP431i): ngspice loses a node that starts with "$" ("too
// few nodes", or a comment), so it is "_N_0002" (ngspice_name); a "$" comment (a "$" and a space)
// stays, and what a .control block has.
dollar_nodes_renamed :: proc(text: string) -> string {
	if !strings.contains(text, "$") do return text
	b := strings.builder_make(context.temp_allocator)
	lines := split_lines(text)
	control := false
	for l, li in lines {
		t := strings.trim_left_space(l)
		cmd := directive_cmd(t)
		if cmd == ".control" do control = true
		if cmd == ".endc" do control = false
		if li > 0 && !control && len(t) > 0 && t[0] != '*' &&
				(t[0] != '.' || cmd == ".subckt" || cmd == ".ic" || cmd == ".nodeset" || cmd == ".save" ||
				cmd == ".noise") &&
				strings.contains(l, "$") {
			for i in 0 ..< len(l) {
				ch := l[i]
				if ch == '$' && (i == 0 || l[i - 1] == ' ' || l[i - 1] == '\t' || l[i - 1] == '(' || l[i - 1] == ',') &&
						i + 1 < len(l) && is_ident_char(l[i + 1]) {
					ch = '_'
				}
				strings.write_byte(&b, ch)
			}
		} else {
			strings.write_string(&b, l)
		}
		if li < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// ngspice's .param expressions have no pi (its B sources do): "Undefined parameter [pi]" on a
// vendor's ".PARAM Gin = {2*PI*GBW*C}" (Diodes' BCR430UW6). A ".param pi=…" after the title
// when the netlist uses pi in {…} and defines none.
pi_param_added :: proc(text: string) -> string {
	low := lower(text)
	if !strings.contains(low, "pi") do return text
	used := false
	depth := 0
	for t in spice_cards(low) {
		cmd := directive_cmd(t)
		if cmd == ".subckt" do depth += 1
		if cmd == ".ends" do depth = max(depth - 1, 0)
		// defined already: ".param pi=…" (a subcircuit's own goes before the one added)
		if depth == 0 && (cmd == ".param" || cmd == ".params") && slice.contains(assigned_names(t), "pi") do return text
		if used || strings.index_byte(t, '{') < 0 do continue
		for i := strings.index(t, "pi"); i >= 0; {
			if (i == 0 || !is_ident_char(t[i - 1])) &&
					(i + 2 >= len(t) || !(is_ident_char(t[i + 2]) || t[i + 2] == '(')) {
				used = true
				break
			}
			n := strings.index(t[i + 2:], "pi")
			i = i + 2 + n if n >= 0 else -1
		}
	}
	if !used do return text
	nl := strings.index_byte(text, '\n')
	if nl < 0 do return text
	return tcat(text[:nl + 1], ".param pi=3.141592653589793\n", text[nl + 1:])
}

// "C_C1 GND D 1u IC=0 TC=0,0" (Diodes' AL8863), "R_R1 RIN N1 20 TC=60U,0" (TI's RES21A):
// ngspice's resistors, capacitors and inductors have tc1 and tc2, not PSpice's TC=a,b (in either
// mode): "tc1=0 tc2=0".
rcl_tc_split :: proc(text: string) -> string {
	if !strings.contains(lower(text), "tc=") do return text
	b := strings.builder_make(context.temp_allocator)
	lines := split_lines(text)
	rcl := false // in an R, C or L line or its "+" lines
	for l, li in lines {
		t := strings.trim_left_space(l)
		out := l
		if len(t) > 0 && t[0] != '+' && t[0] != '*' do rcl = strings.index_byte("rRcClL", t[0]) >= 0
		if rcl && strings.contains(lower(t), "tc=") {
			f := strings.fields(t, context.temp_allocator)
			for &w in f {
				if !strings.has_prefix(lower(w), "tc=") do continue
				v := strings.split(w[3:], ",", context.temp_allocator)
				w = tcat("tc1=", v[0])
				if len(v) > 1 && len(v[1]) > 0 do w = tcat(w, " tc2=", v[1])
			}
			out = strings.join(f, " ", context.temp_allocator)
		}
		strings.write_string(&b, out)
		if li < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// ".SUBCKT RIN-RMID_SINGLE_RES21A00 …" with a .PARAM inside (TI's RES21A, "XFRM_NONLIN/CT-PRI"
// in TPS16860): ngspice moves the .PARAM onto the X line and then cannot find a subcircuit whose
// name has a "-", "/", "." or "+" ("unknown subckt"). The name with "_" for each (on .SUBCKT,
// .ENDS and X lines), one not used yet.
odd_subckt_names_renamed :: proc(text: string) -> string {
	lines := split_lines(text)
	names := make(map[string]string, 8, context.temp_allocator)
	taken := make(map[string]bool, 64, context.temp_allocator)
	for l in lines {
		t := strings.trim_left_space(l)
		if len(t) < 7 || !strings.equal_fold(t[:7], ".subckt") do continue
		f := strings.fields(t, context.temp_allocator)
		if len(f) > 1 do taken[lower(f[1])] = true
	}
	for l in lines {
		t := strings.trim_left_space(l)
		if len(t) < 7 || !strings.equal_fold(t[:7], ".subckt") do continue
		f := strings.fields(t, context.temp_allocator)
		if len(f) < 2 do continue
		odd := false
		for c in transmute([]u8)f[1] do if !is_ident_char(c) do odd = true
		if !odd do continue
		nb := transmute([]u8)strings.clone(f[1], context.temp_allocator)
		for &c in nb do if !is_ident_char(c) do c = '_'
		nn := string(nb)
		for k := 2; taken[lower(nn)]; k += 1 {
			nn = fmt.tprintf("%s_%d", strings.trim_right(nn, "0123456789_"), k)
		}
		taken[lower(nn)] = true
		names[lower(f[1])] = nn
	}
	if len(names) == 0 do return text
	b := strings.builder_make(context.temp_allocator)
	// X lines and their "+" lines: a word that is a renamed subcircuit's name
	in_x := false
	for l, li in lines {
		t := strings.trim_left_space(l)
		out := l
		low := lower(t)
		if len(t) > 0 && t[0] != '+' do in_x = t[0] == 'x' || t[0] == 'X'
		if strings.has_prefix(low, ".subckt") || strings.has_prefix(low, ".ends") || (in_x && len(t) > 0) {
			f := strings.fields(t, context.temp_allocator)
			changed := false
			for &w, k in f {
				if k == 0 && w != "+" && !strings.has_prefix(low, ".") do continue
				if nn, ok := names[lower(w)]; ok {w = nn; changed = true}
			}
			if changed do out = strings.join(f, " ", context.temp_allocator)
		}
		strings.write_string(&b, out)
		if li < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// ".model MOD_U7 VSWITCH (RON=0.2)" (TI's TPS62562): PSpice's defaults VON=1 VOFF=0 (ISWITCH:
// ION=1m IOFF=0) written out, as ngspice stops at a switch model without them ("Bad switch
// model").
switch_defaults_added :: proc(text: string) -> string {
	low_all := lower(text)
	if !strings.contains(low_all, "vswitch") && !strings.contains(low_all, "iswitch") do return text
	lines := split_lines(text)
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	i := 0
	for i < len(lines) {
		t := strings.trim_left_space(lines[i])
		j := i + 1
		for j < len(lines) && strings.has_prefix(strings.trim_left_space(lines[j]), "+") do j += 1
		f := strings.fields(replace_parens(lower(t)), context.temp_allocator)
		if len(f) < 3 || f[0] != ".model" || (f[2] != "vswitch" && f[2] != "iswitch") {
			for k in i ..< j do append(&out, lines[k])
			i = j
			continue
		}
		card := strings.join(lines[i:j], " ", context.temp_allocator)
		lc := lower(card)
		on, off := "von", "voff"
		if f[2] == "iswitch" do on, off = "ion", "ioff"
		has :: proc(lc, p: string) -> bool {
			for k := 0; k < len(lc); {
				x := strings.index(lc[k:], p)
				if x < 0 do return false
				x += k
				before := x == 0 || !is_ident_char(lc[x - 1])
				rest := strings.trim_left_space(lc[x + len(p):])
				if before && strings.has_prefix(rest, "=") do return true
				k = x + 1
			}
			return false
		}
		add := ""
		if !has(lc, on) do add = tcat(add, " ", on, "=1" if on == "von" else "=1m")
		if !has(lc, off) do add = tcat(add, " ", off, "=0")
		for k in i ..< j - 1 do append(&out, lines[k])
		last := lines[j - 1]
		if len(add) > 0 {
			if p := strings.last_index_byte(last, ')'); p >= 0 do last = tcat(last[:p], add, last[p:])
			else do last = tcat(last, add)
		}
		append(&out, last)
		i = j
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

// ngspice: a VSWITCH or ISWITCH that is closed when off ("VSWITCH Roff=1e-6 Ron=1E6 Voff=0 Von=1m",
// in series with the output of TI's TPS785) as the same switch with on and off the other way
// round. ngspice's switch models take RON for the lower resistance: from VOFF to VON, both
// included, the first one is open and the second closed (pswitch's and aswitch's
// "if (r < r_on) r = r_on"). For resistances given as numbers.
normally_closed_swapped :: proc(text: string) -> string {
	low_all := lower(text)
	if !strings.contains(low_all, "vswitch") && !strings.contains(low_all, "iswitch") do return text
	lines := split_lines(text)
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for k := 0; k < len(lines); {
		m := card_end(lines, k, proc(l: string) -> string {return strings.trim_space(l)})
		if strings.has_prefix(strings.trim_space(lines[k]), "*") do m = k + 1
		swapped := ""
		f := strings.fields(replace_parens(card_joined(lines[k:m])), context.temp_allocator)
		if len(f) > 3 && lower(f[0]) == ".model" && (lower(f[2]) == "vswitch" || lower(f[2]) == "iswitch") {
			keys, vals, _ := card_params(f, 3)
			ron, roff: f64 = 1, 1e6 // PSpice's defaults
			known := true
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%s %s %s(", f[0], f[1], f[2])
			has_ron, has_roff := false, false
			for key, i in keys {
				ok := true
				to := key
				switch key {
				case "ron": ron, ok = parse_eng(vals[i]); to, has_ron = "roff", true
				case "roff": roff, ok = parse_eng(vals[i]); to, has_roff = "ron", true
				case "von": to = "voff"
				case "voff": to = "von"
				case "ion": to = "ioff"
				case "ioff": to = "ion"
				}
				if !ok do known = false
				fmt.sbprintf(&b, "%s%s=%s", " " if i > 0 else "", to, vals[i])
			}
			if !has_ron do strings.write_string(&b, " roff=1")
			if !has_roff do strings.write_string(&b, " ron=1e6")
			strings.write_byte(&b, ')')
			// (a VT/VH model has no other way round to be written)
			for key in keys do if key == "vt" || key == "vh" || key == "it" || key == "ih" do known = false
			if known && roff < ron do swapped = strings.to_string(b)
		}
		if len(swapped) > 0 do append(&out, swapped)
		else do append(&out, ..lines[k:m])
		k = m
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

// Whether a netlist's .tran starts without an operating point: UIC (or Xyce's NOOP) on it.
tran_uic :: proc(text: string) -> bool {
	for c in spice_cards(text) {
		f := strings.fields(lower(c), context.temp_allocator)
		if len(f) == 0 || f[0] != ".tran" do continue
		for w in f[1:] do if w == "uic" || w == "noop" do return true
	}
	return false
}

// Whether a card (lower case) is an E or B source with IF() in its expression: a value that
// jumps (PSpice's logic gates, "E_ABMGATE YINT 0 VALUE {IF(V(A) > 0.5, 1, 0)}").
if_source_card :: proc(low: string) -> bool {
	return len(low) > 0 && (low[0] == 'e' || low[0] == 'b') &&
		(strings.contains(low, "if(") || strings.contains(low, "if ("))
}

// The time step that follows the pulses of IF() logic (TI's LMR36503 turns its high side off with a
// ~10 ns one-shot): Xyce's first step, and the shortest VACASK is asked for where a comparison
// is about to change (bs_events). A ceiling of it over the whole run would do too, but
// makes a run of 10 ms two million steps, also where the logic sits still (TI's TPS785).
IF_STEP :: 5e-9

// The netlist with each .tran's first step at most first, and its step as the ceiling when it has
// none, as ngspice's and VACASK's (its start time 0 when it gives none either):
// ".tran 1u 1m uic" → ".tran 5n 1m 0 1u uic". A .tran with only a stop time is left as it is.
tran_steps_set :: proc(text: string, first: f64) -> string {
	lines := split_lines(text)
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for l in lines {
		f := strings.fields(l, context.temp_allocator)
		if len(f) == 0 || lower(f[0]) != ".tran" {
			append(&out, l)
			continue
		}
		pos := make([dynamic]string, context.temp_allocator) // the numbers
		words := make([dynamic]string, context.temp_allocator) // uic, noop
		for w in f[1:] do append(&words if lower(w) == "uic" || lower(w) == "noop" else &pos, w)
		if len(pos) < 2 {
			append(&out, l)
			continue
		}
		if len(pos) == 2 do append(&pos, "0")
		if len(pos) == 3 do append(&pos, pos[0])
		if step, ok := parse_eng(pos[0]); !ok || step > first do pos[0] = fmt_spice(first)
		inject_at(&pos, 0, f[0])
		append(&pos, ..words[:])
		append(&out, strings.join(pos[:], " ", context.temp_allocator))
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

// The nodes an expression reads with V(a) and V(a,b), lower case.
voltage_nodes :: proc(e: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for i := 0; i + 1 < len(e); i += 1 {
		if (e[i] != 'v' && e[i] != 'V') || e[i + 1] != '(' do continue
		if i > 0 && (is_ident_char(e[i - 1]) || e[i - 1] == '.' || e[i - 1] == '$') do continue
		close := strings.index_byte(e[i + 2:], ')')
		if close < 0 do break
		for a in strings.split(e[i + 2:i + 2 + close], ",", context.temp_allocator) {
			append(&out, lower(strings.trim_space(a)))
		}
		i += 1 + close
	}
	return out[:]
}

// IF() sources that read each other's outputs with nothing between them (TI's LMR50410 one-shot:
// "e_abm1 ch 0 value { if( v(in)>0.5 | v(out)>0.5,1,0) }" and "e_abm3 out 0 value { if( v(meas)<0.5
// & v(ch)>0.5,1,0) }"): a loop of jumps without delay has two solutions at a jump, and ngspice
// stops at it ("timestep too small", or its operating point fails). PSpice gets through them, and
// Xyce with its SMOOTHBSRC (xyce_fixups). For ngspice, each such source not already on a
// capacitor gets a 1 Ω, 1 pF RC on its output (1 ps: far below the delays of the models'
// gates, which have their own RC); its output node keeps its name, after the RC.
if_loops_delayed :: proc(text: string) -> string {
	if !strings.contains(lower(text), "if") do return text
	Src :: struct {
		line:       int, // its first line
		end:        int, // the line after its card
		name, out:  string,
		reads:      []string,
	}
	lines := split_lines(text)
	trimmed :: proc(l: string) -> string {return strings.trim_space(l)}
	// the cards of each scope (the top level, each .subckt), in order
	Scope :: struct {
		srcs: [dynamic]Src,
		caps: map[string]bool, // nodes with a capacitor
	}
	scopes := make([dynamic]Scope, context.temp_allocator)
	stack := make([dynamic]int, context.temp_allocator)
	append(&scopes, Scope{
		srcs = make([dynamic]Src, context.temp_allocator), caps = make(map[string]bool, 8, context.temp_allocator),
	})
	append(&stack, 0)
	for k := 0; k < len(lines); {
		t := trimmed(lines[k])
		low := lower(t)
		m := card_end(lines, k, trimmed)
		switch {
		case strings.has_prefix(low, ".subckt"):
			append(&scopes, Scope{
				srcs = make([dynamic]Src, context.temp_allocator),
				caps = make(map[string]bool, 8, context.temp_allocator),
			})
			append(&stack, len(scopes) - 1)
		case strings.has_prefix(low, ".ends"):
			if len(stack) > 1 do pop(&stack)
		case len(low) > 0 && low[0] != '*' && low[0] != '.':
			card := lower(card_joined(lines[k:m]))
			f := strings.fields(card, context.temp_allocator)
			sc := &scopes[stack[len(stack) - 1]]
			if len(f) >= 3 && card[0] == 'c' {
				sc.caps[f[1]] = true
				sc.caps[f[2]] = true
			} else if len(f) >= 4 && if_source_card(card) && f[2] == "0" && !strings.contains(f[1], "(") &&
					!(card[0] == 'b' && strings.has_prefix(f[3], "i")) {
				append(&sc.srcs, Src{
					line = k, end = m, name = f[0], out = f[1],
					reads = voltage_nodes(strings.join(f[3:], " ", context.temp_allocator)),
				})
			}
		}
		k = m
	}
	// the sources on a loop: one reaches itself through the sources reading its output
	after := make(map[int][]string, 8, context.temp_allocator) // line → the RC lines after the card
	at := make(map[int]string, 8, context.temp_allocator) // line → the card's first line, its output renamed
	for &sc in scopes {
		n := len(sc.srcs)
		for s in 0 ..< n {
			src := sc.srcs[s]
			if src.out in sc.caps do continue
			seen := make([]bool, n, context.temp_allocator)
			todo := make([dynamic]int, context.temp_allocator)
			append(&todo, s)
			looped := false
			for len(todo) > 0 && !looped {
				a := pop(&todo)
				for b in 0 ..< n {
					if seen[b] || !slice.contains(sc.srcs[b].reads, sc.srcs[a].out) do continue
					if b == s {
						looped = true
						break
					}
					seen[b] = true
					append(&todo, b)
				}
			}
			if !looped do continue
			l := lines[src.line]
			lead := len(l) - len(strings.trim_left_space(l))
			f := strings.fields(l[lead:], context.temp_allocator)
			if len(f) < 2 do continue
			// the output (the card's second word) as <out>_rc, the RC to the node of that name
			p := lead + len(f[0])
			p += strings.index(l[p:], f[1])
			inner := tcat(f[1], "_rc")
			at[src.line] = tcat(l[:p], inner, l[p + len(f[1]):])
			rc := make([]string, 2, context.temp_allocator)
			rc[0] = fmt.tprintf("R%s_rc %s %s 1", src.name, inner, f[1])
			rc[1] = fmt.tprintf("C%s_rc %s 0 1p", src.name, f[1])
			after[src.end - 1] = rc
		}
	}
	if len(at) == 0 do return text
	out := make([dynamic]string, 0, len(lines) + 2 * len(at), context.temp_allocator)
	for l, k in lines {
		append(&out, at[k] if k in at else l)
		if rc, ok := after[k]; ok do append(&out, ..rc)
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

// ngspice's operating point with IF() sources (PSpice's logic gates): when its iterations, gmin
// and source stepping fail, it tries a transient from zero ("transient op", 10 ns steps over
// 10 µs), and that stops too at the gates' jumps (TI's LMR50410 with ".tran 500u": "Transient op
// failed, timestep too small"); with 1 ns steps it gets through. Only used where the usual
// operating point fails, so a circuit that converges is not changed. cards: the netlist's, with
// its .include'd files'. Not where the netlist sets optran itself.
if_optran_added :: proc(text: string, cards: []string) -> string {
	low := lower(text)
	if strings.contains(low, "optran") do return text
	has_if := false
	for c in cards do if if_source_card(lower(c)) {has_if = true; break}
	if !has_if do return text
	block := ".control\noptran 1 1 1 1n 10u 0\n.endc\n"
	// before the .end line
	lines := split_lines(text)
	for k := len(lines) - 1; k >= 0; k -= 1 {
		if lower(strings.trim_space(lines[k])) != ".end" do continue
		return tcat(
			strings.join(lines[:k], "\n", context.temp_allocator), "\n", block,
			strings.join(lines[k:], "\n", context.temp_allocator),
		)
	}
	return tcat(text, "\n" if !strings.has_suffix(text, "\n") else "", block)
}

// "E_TAB n 0 TABLE {V(VLDO)} 200mV 1mV 1.4V {VREFCAP} 15.6V {VREFCAP+6mV}" (TI's TPS7H5020): a
// TABLE with a parameter among its values, which ngspice's table model cannot read ("Bad real
// value"), as a B source: "BE_TAB n 0 V = pwl(V(VLDO), 200mV, 1mV, 1.4V, {VREFCAP}, …)". pwl()
// holds the end values beyond the table, as TABLE does.
param_tables_as_pwl :: proc(text: string) -> string {
	if !strings.contains(lower(text), "table") do return text
	lines := split_lines(text)
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	i := 0
	for i < len(lines) {
		j := i + 1
		for j < len(lines) && strings.has_prefix(strings.trim_left_space(lines[j]), "+") do j += 1
		t := strings.trim_left_space(lines[i])
		card := t
		for k in i + 1 ..< j do card = tcat(card, " ", strings.trim_left_space(lines[k])[1:])
		if b, ok := table_pwl(card); ok {
			append(&out, b)
		} else {
			for k in i ..< j do append(&out, lines[k])
		}
		i = j
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

@(private = "file")
table_pwl :: proc(card: string) -> (string, bool) {
	f, expr, vals, ok := table_split(card)
	if !ok do return "", false
	has_param := false
	for v in vals do if strings.has_prefix(v, "{") do has_param = true
	if !has_param do return "", false
	kind := "V" if card[0] | 0x20 == 'e' else "I"
	return fmt.tprintf(
		"B%s %s %s %s = pwl(%s, %s)", f[0], f[1], f[2], kind, expr, strings.join(vals, ", ", context.temp_allocator),
	), true
}

// An E/G TABLE line ("E1 n+ n- TABLE {expr} (x,y) …", "= ((x,y)…)", "x y x y …"): its words,
// the controlling expression without its braces, and the values in order (a braced one, a
// parameter expression, with its braces).
table_split :: proc(card: string) -> (f: []string, expr: string, vals: []string, ok: bool) {
	if len(card) == 0 || (card[0] | 0x20 != 'e' && card[0] | 0x20 != 'g') do return
	f = strings.fields(card, context.temp_allocator)
	if len(f) < 5 || !strings.equal_fold(f[3], "table") do return
	at := table_keyword_at(card)
	if at < 0 do return
	rest := card[at + 5:]
	// the controlling expression in braces, then the pairs
	o := strings.index_byte(rest, '{')
	if o < 0 || len(strings.trim_space(rest[:o])) > 0 do return
	depth, e := 0, -1
	for c, k in rest[o:] {
		if c == '{' do depth += 1
		if c == '}' {depth -= 1; if depth == 0 {e = o + k; break}}
	}
	if e < 0 do return
	expr = rest[o + 1:e]
	pairs := rest[e + 1:]
	// values: braced expressions or words, "(", ")", "," and "=" between them
	out := make([dynamic]string, context.temp_allocator)
	k := 0
	for k < len(pairs) {
		c := pairs[k]
		if c == ' ' || c == '\t' || c == '(' || c == ')' || c == ',' || c == '=' {k += 1; continue}
		if c == '{' {
			d, m := 0, k
			for m < len(pairs) {
				if pairs[m] == '{' do d += 1
				if pairs[m] == '}' {d -= 1; if d == 0 do break}
				m += 1
			}
			if m >= len(pairs) do return
			append(&out, pairs[k:m + 1]) // braced: substituted before pwl() reads its points
			k = m + 1
			continue
		}
		m := k
		for m < len(pairs) && strings.index_byte(" \t(),={", pairs[m]) < 0 do m += 1
		append(&out, pairs[k:m])
		k = m
	}
	if len(out) < 2 || len(out) % 2 != 0 do return
	return f, expr, out[:], true
}

// "Value = {TABLE (TEMP, -40.583,2.4998, …)}" (TI's REF7040): ngspice reads a function only
// when its "(" follows the name ("mal formed E source"); in braces, the spaces between them
// removed.
func_spaces_closed :: proc(text: string) -> string {
	if !strings.contains(text, "{") do return text
	b := strings.builder_make(context.temp_allocator)
	depth := 0
	changed := false
	i := 0
	for i < len(text) {
		c := text[i]
		if c == '\n' do depth = 0 // a "{" left open on a comment line ends there
		if c == '{' do depth += 1
		if c == '}' && depth > 0 do depth -= 1
		strings.write_byte(&b, c)
		i += 1
		if depth > 0 && is_ident_char(c) && (i < len(text) && (text[i] == ' ' || text[i] == '\t')) {
			j := i
			for j < len(text) && (text[j] == ' ' || text[j] == '\t') do j += 1
			// a name, not a number's last digit ("2 (" stays): its first character a letter
			s := i - 1
			for s > 0 && is_ident_char(text[s - 1]) do s -= 1
			if j < len(text) && text[j] == '(' && !(text[s] >= '0' && text[s] <= '9') {
				i = j
				changed = true
			}
		}
	}
	if !changed do return text
	return strings.to_string(b)
}

// Where the TABLE keyword of an E/G line starts (-1 for none): a word of its own after the
// element's name, not "TABLE" in that name ("E_VLDO_RECAP_TABLE2 … TABLE {V(VLDO)} …").
table_keyword_at :: proc(l: string) -> int {
	lc := lower(l)
	f0 := strings.index_any(lc, " \t")
	if f0 < 0 do return -1
	for k := f0; k + 5 <= len(lc); k += 1 {
		if lc[k:k + 5] != "table" || (lc[k - 1] != ' ' && lc[k - 1] != '\t') do continue
		if k + 5 < len(lc) && is_ident_char(lc[k + 5]) do continue
		return k
	}
	return -1
}

// "Q_U6_Q24 N06304 U6_N16946 U6_N15431 NPN8 {x1}" (TI's VCA824): ngspice takes a transistor's
// area in braces for its model ("could not find a valid modelname") and reads it only as
// "area={x1}"; a diode's area in a subcircuit too as a number ("DX 1", TI's OPA875).
braced_area_named :: proc(text: string) -> string {
	lines := split_lines(text)
	changed := false
	for &l in lines {
		t := strings.trim_left_space(l)
		diode := len(t) > 1 && t[0] | 0x20 == 'd'
		if len(t) < 2 || (t[0] | 0x20 != 'q' && !diode) || (!diode && !strings.contains(t, "{")) do continue
		f := strings.fields(t, context.temp_allocator)
		first := 4 if t[0] | 0x20 == 'q' else 3 // the model's place, or later (Q's substrate)
		for k in first + 1 ..< len(f) {
			w := f[k]
			if strings.contains_rune(w, '=') || f[k - 1] == "=" ||
					(k + 1 < len(f) && strings.has_prefix(f[k + 1], "=")) {
				break
			}
			braced := strings.has_prefix(w, "{") && strings.has_suffix(w, "}")
			if !braced && !(diode && k == first + 1 && is_number_word(w)) do continue
			// after the model: the word in its place, whatever its name ("1N4148"), or a later one
			if k > first + 1 && !is_ident_start(f[k - 1][0]) || strings.contains_rune(f[k - 1], '=') do break
			f[k] = tcat("area=", w)
			l = strings.join(f, " ", context.temp_allocator)
			changed = true
			break
		}
	}
	if !changed do return text
	return strings.join(lines, "\n", context.temp_allocator)
}

// The braces inside braces of a netlist's expressions as parentheses, the outer ones kept:
// PSpice lets them cross the parentheses ("VALUE { IF(V(D) > 0.5,0, {1u*" "+ (1+ 4*FASTSS))}
// }", TI's LMR33620C: the IF's ")" in the inner braces), Xyce stops at that ("syntax error in
// expression"); as parentheses they pair up again, and still group ("{{a-0.1}/{b}}" is
// "{(a-0.1)/(b)}", not "a-0.1/b"). The depth runs on over a card's "+" lines; comment lines
// are left as they are.
inner_braces_as_parens :: proc(text: string) -> string {
	if !strings.contains(text, "{") do return text
	lines := split_lines(text)
	changed := false
	depth := 0
	for &l in lines {
		t := strings.trim_left_space(l)
		if strings.has_prefix(t, "*") do continue
		if !strings.contains_any(l, "{}") {
			if !strings.has_prefix(t, "+") do depth = 0 // a new card: nothing left open
			continue
		}
		if !strings.has_prefix(t, "+") do depth = 0
		b := strings.builder_make(context.temp_allocator)
		for i in 0 ..< len(l) {
			c := l[i]
			switch c {
			case '{':
				depth += 1
				if depth > 1 do c = '('
			case '}':
				depth -= 1
				if depth > 0 do c = ')'
				depth = max(depth, 0)
			}
			strings.write_byte(&b, c)
		}
		if n := strings.to_string(b); n != l {
			l = n
			changed = true
		}
	}
	if !changed do return text
	return strings.join(lines, "\n", context.temp_allocator)
}

// ".IC V(COMP )={SS*1.5}" (TI's LM5158) as ".IC V(COMP)={SS*1.5}": in a subcircuit ngspice
// writes the line again with the value worked out, "v(x1.comp )=0", and stops at it (".ic
// syntax error"); spaces inside each V( ) of an .IC or .NODESET line go.
ic_node_spaces_removed :: proc(text: string) -> string {
	lines := split_lines(text)
	changed := false
	for &l in lines {
		low := lower(strings.trim_left_space(l))
		if !strings.has_prefix(low, ".ic") && !strings.has_prefix(low, ".nodeset") do continue
		b := strings.builder_make(context.temp_allocator)
		inside := false
		for i in 0 ..< len(l) {
			c := l[i]
			if c == '(' && i > 0 && l[i - 1] | 0x20 == 'v' do inside = true
			else if c == ')' do inside = false
			if inside && (c == ' ' || c == '\t') do continue
			strings.write_byte(&b, c)
		}
		if n := strings.to_string(b); n != l {
			l = n
			changed = true
		}
	}
	if !changed do return text
	return strings.join(lines, "\n", context.temp_allocator)
}

// A SPICE number: "1", ".25", "2.5e-3", "10u" (digits or a point first, then digits, a point,
// an exponent or a scale letter).
@(private = "file")
is_number_word :: proc(w: string) -> bool {
	if len(w) == 0 do return false
	c := w[0]
	if !(c >= '0' && c <= '9') && !(c == '.' && len(w) > 1 && w[1] >= '0' && w[1] <= '9') do return false
	for i in 1 ..< len(w) {
		d := w[i]
		if !(d >= '0' && d <= '9' || d == '.' || d == '+' || d == '-' || d >= 'a' && d <= 'z' || d >= 'A' && d <= 'Z') {
			return false
		}
	}
	return true
}

// BSIM3 as PSpice names it (LEVEL=7, TI's CSD MOSFETs) or ngspice (LEVEL=8) as `to`: Xyce's
// is 9 (it has no 7 or 8: "no valid model card"). only_7: PSpice's 7 alone (ngspice's 8 is
// BSIM3 in its own mode but BSIM4 in PSpice's, as PSpice reads it: left to that).
bsim3_level :: proc(l: string, to: string, only_7 := false) -> string {
	low := lower(l)
	for k := strings.index(low, "level"); k >= 0; {
		j := k + 5
		for j < len(low) && (low[j] == ' ' || low[j] == '\t') do j += 1
		if (k == 0 || !is_ident_char(low[k - 1])) && j < len(low) && low[j] == '=' {
			j += 1
			for j < len(low) && (low[j] == ' ' || low[j] == '\t') do j += 1
			e := j
			for e < len(low) && low[e] >= '0' && low[e] <= '9' do e += 1
			v := low[j:e]
			if (v == "7" || v == "8" && !only_7) && v != to &&
					(e == len(low) || !is_ident_char(low[e]) && low[e] != '.') {
				return tcat(l[:j], to, l[e:])
			}
			return l
		}
		n := strings.index(low[k + 5:], "level")
		k = k + 5 + n if n >= 0 else -1
	}
	return l
}

// The MOSFET cards of a netlist (with their "+" lines) with PSpice's BSIM3 (LEVEL=7) as
// ngspice's LEVEL=49: BSIM3 in every mode of ngspice (its 8 is BSIM4 in PSpice's mode, the
// one PSpice models run in; and 7 is nothing outside it).
bsim3_as_level49 :: proc(text: string) -> string {
	low_all := lower(text)
	if !strings.contains(low_all, "level") do return text
	lines := split_lines(text)
	in_mos, changed := false, false
	for &l in lines {
		low := lower(strings.trim_space(l))
		in_mos = in_mosfet_card(low, in_mos)
		if !in_mos do continue
		if n := bsim3_level(l, "49", true); n != l {
			l = n
			changed = true
		}
	}
	if !changed do return text
	return strings.join(lines, "\n", context.temp_allocator)
}

// Whether a line (lower case, trimmed) is in a MOSFET's .model card; before: the line before was
// (a "+" line goes on with its card).
in_mosfet_card :: proc(low: string, before: bool) -> bool {
	if strings.has_prefix(low, "+") do return before
	g := strings.fields(replace_parens(low), context.temp_allocator)
	return len(g) > 2 && g[0] == ".model" && (g[2] == "nmos" || g[2] == "pmos")
}

// A POLY(n) source's text after its two nodes, read: n, its control words (two nodes each for E
// and G, per_dim = 2; a voltage source each for F and H, per_dim = 1) and its coefficients.
// "POLY(2) 3 0 4 0 …", "POLY (2) (3,0) (4,0) …" (PSpice's pairs) and "POLY 2 …" alike.
Spice_Poly :: struct {
	dims:       int,
	ctrl, coef: []string,
}

spice_poly :: proc(rest: string, per_dim: int) -> (p: Spice_Poly, err: string) {
	t := strings.trim_space(rest)
	if len(t) < 4 || lower(t[:4]) != "poly" do return p, "no POLY"
	r := t[4:]
	for ch in ([]string{",", "(", ")"}) do r, _ = strings.replace_all(r, ch, " ", context.temp_allocator)
	toks := strings.fields(r, context.temp_allocator)
	if len(toks) == 0 do return p, "POLY without (n)"
	dims, ok := strconv.parse_int(toks[0])
	if !ok || dims < 1 do return p, fmt.tprintf("POLY(%s)", toks[0])
	if len(toks) < 1 + per_dim * dims + 1 {
		what := "control nodes" if per_dim == 2 else "controlling sources"
		return p, fmt.tprintf("POLY(%d) needs %d %s and coefficients", dims, per_dim * dims, what)
	}
	return {dims, toks[1:1 + per_dim * dims], toks[1 + per_dim * dims:]}, ""
}

// SPICE's order of a POLY's terms after the constant: x1 … xn, then the products of two
// (x1x1, x1x2, … x2x2 …), of three …; the first count of them.
poly_terms :: proc(dims, count: int) -> [][]int {
	out := make([dynamic][]int, context.temp_allocator)
	for d := 1; len(out) < count; d += 1 {
		idx := make([]int, d, context.temp_allocator)
		for {
			append(&out, slice.clone(idx, context.temp_allocator))
			if len(out) == count do break
			k := d - 1
			for k >= 0 && idx[k] == dims - 1 do k -= 1
			if k < 0 do break
			idx[k] += 1
			for j in k + 1 ..< d do idx[j] = idx[k]
		}
	}
	return out[:]
}

// The text of a line after its first n words ("E1 a b POLY(2) …", 3: "POLY(2) …").
after_words :: proc(line: string, n: int) -> string {
	at := 0
	for _ in 0 ..< n {
		for at < len(line) && (line[at] == ' ' || line[at] == '\t') do at += 1
		for at < len(line) && line[at] != ' ' && line[at] != '\t' do at += 1
	}
	return strings.trim_space(line[at:])
}
