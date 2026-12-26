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

import "core:slice"
import "core:strings"

// A vendor's part is built from subcircuits and .model cards of its file (TI's TPS62480 calls
// AND2_BASIC_GEN, COMPHYS_BASIC_GEN, D_D1 …), and other files use the same names for other
// circuits (D_D1 in 670 of TI's files, 135 versions of it). Vspice finds a subcircuit or model
// by its name in all the libraries, and a netlist has one of each name, so those building
// blocks get the file's name in front, in an import and in any library file as it is read
// (blocks_scoped), "<stem>__AND2_BASIC_GEN": each part keeps its own. A building block is a
// subcircuit or model at the file's top level that a subcircuit of the file uses; the parts
// (used by none, or named as the file and used only by its test benches) keep their names. A
// model a subcircuit defines inside itself is its own and stays.

// The token spans of a card line: runs between spaces, tabs, parentheses and commas, after a
// "+" and before a ";" comment.
@(private = "file")
card_spans :: proc(l: string) -> [][2]int {
	end := len(l)
	if k := strings.index_byte(l, ';'); k >= 0 do end = k
	i := 0
	for i < end && (l[i] == ' ' || l[i] == '\t') do i += 1
	if i < end && l[i] == '+' do i += 1
	return word_spans(l[:end], i, " \t(),")
}

// The first field that may name a model, by the element's letter (0: none): D a k model, Q c b
// e [s] model, J/Z/W and PSpice's B (GaAsFET) after three nodes, M after four, S after four,
// R/C/L after two ("R1 a b RMOD 1k"), K after its inductors, U (PSpice's digital) after its type.
model_field_from :: proc(letter: u8) -> int {
	switch letter | 0x20 {
	case 'd', 'r', 'c', 'l', 'k': return 3
	case 'q', 'j', 'z', 'w', 'b': return 4
	case 'm', 's': return 5
	case 'u': return 2
	}
	return 0
}

@(private = "file")
Block_Ref :: struct {
	line:  int,
	span:  [2]int,
	key:   string, // "s:name" (a subcircuit) or "m:name" (a model), lower case
}

// The prefix of a file's building blocks: the file's name as a SPICE name (letters, digits,
// "_"; a letter first) and "__".
blocks_prefix :: proc(stem: string) -> string {
	pb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< len(stem) {
		c := stem[i]
		strings.write_byte(&pb, c if is_ident_char(c) else '_')
	}
	prefix := strings.to_string(pb)
	if len(prefix) == 0 || !is_ident_start(prefix[0]) do prefix = tcat("m_", prefix)
	return tcat(prefix, "__")
}

// A .model card or a .subckt block under another name: its first card's name, and its .ends
// line's where that repeats it.
card_named :: proc(text, name: string) -> string {
	lines := split_lines(text)
	out := make([]string, len(lines), context.temp_allocator)
	old := ""
	for l, i in lines {
		out[i] = l
		t := lower(strings.trim_left_space(l))
		sp := card_spans(l)
		if len(sp) < 2 do continue
		w := lower(l[sp[1][0]:sp[1][1]])
		first := len(old) == 0 && (strings.has_prefix(t, ".model") || strings.has_prefix(t, ".subckt"))
		if first do old = w
		if first || (strings.has_prefix(t, ".ends") && w == old) do out[i] = tcat(l[:sp[1][0]], name, l[sp[1][1]:])
	}
	return strings.join(out, "\n", context.temp_allocator)
}

// A library file's text with its building blocks named after the file: as it is when an import
// named them so already (under the name the file had then).
blocks_scoped :: proc(text, stem: string) -> string {
	if strings.contains(text, BLOCKS_NOTE) do return text
	out, _, _ := blocks_renamed_as(text, stem)
	return out
}

@(private = "file")
BLOCKS_NOTE :: " subcircuit(s) and model(s) used inside this file's parts named \""

// The text with its building blocks named "<stem>__<name>", how many were renamed, and the prefix
// ("<stem>__", as a SPICE name).
blocks_renamed_as :: proc(text, stem: string) -> (string, int, string) {
	lines := split_lines(text)
	prefix := blocks_prefix(stem)
	lprefix := lower(prefix)

	// top-level subcircuits ("s:name") and models ("m:name"): SPICE keeps them apart, and TI's
	// LMG3410R070 has both a .model D_D1 and a .subckt D_D1
	defs := make(map[string]bool, 64, context.temp_allocator)
	subckts := make(map[string]bool, 64, context.temp_allocator)
	refs := make([dynamic]Block_Ref, context.temp_allocator) // where they are named
	used := make(map[string]bool, 64, context.temp_allocator) // used inside a subcircuit of the file

	// the top-level subcircuits: [first line, .ends line]
	bodies := make([dynamic][2]int, context.temp_allocator)
	depth, start := 0, -1
	for l, i in lines {
		t := strings.trim_left_space(l)
		if len(t) == 0 || t[0] == '*' do continue
		low := lower(t)
		sp := card_spans(l)
		name := lower(l[sp[1][0]:sp[1][1]]) if len(sp) > 1 else ""
		switch {
		case strings.has_prefix(low, ".subckt"):
			if depth == 0 {
				start = i
				if len(name) > 0 {
					defs[tcat("s:", name)] = true
					subckts[name] = true
					append(&refs, Block_Ref{i, sp[1], tcat("s:", name)})
				}
			}
			depth += 1
		case strings.has_prefix(low, ".ends"):
			if depth == 1 {
				if len(name) > 0 do append(&refs, Block_Ref{i, sp[1], tcat("s:", name)})
				append(&bodies, [2]int{start, i})
			}
			depth = max(0, depth - 1)
		case strings.has_prefix(low, ".model") && depth == 0 && len(name) > 0:
			defs[tcat("m:", name)] = true
			append(&refs, Block_Ref{i, sp[1], tcat("m:", name)})
		}
	}
	if len(defs) == 0 do return text, 0, prefix
	// a card made from another ("AKO:<model>"): that model's name in it
	for l, i in lines do if strings.has_prefix(lower(strings.trim_left_space(l)), ".model") {
		sp := card_spans(l)
		if len(sp) < 3 do continue
		w := l[sp[2][0]:sp[2][1]]
		if len(w) > 4 && strings.equal_fold(w[:4], "ako:") && defs[tcat("m:", lower(w[4:]))] {
			append(&refs, Block_Ref{i, {sp[2][0] + 4, sp[2][1]}, tcat("m:", lower(w[4:]))})
		}
	}

	// the names the subcircuits use
	for body in bodies {
		own := make(map[string]bool, 8, context.temp_allocator) // defined inside: its own
		inner := 0
		for i in body[0] + 1 ..< body[1] {
			t := lower(strings.trim_left_space(lines[i]))
			sp := card_spans(lines[i])
			if strings.has_prefix(t, ".subckt") {
				inner += 1
				if len(sp) > 1 do own[tcat("s:", lower(lines[i][sp[1][0]:sp[1][1]]))] = true
			} else if strings.has_prefix(t, ".ends") {
				inner -= 1
			} else if strings.has_prefix(t, ".model") && len(sp) > 1 {
				own[tcat("m:", lower(lines[i][sp[1][0]:sp[1][1]]))] = true
			}
		}
		for i := body[0] + 1; i < body[1]; i += 1 {
			t := strings.trim_left_space(lines[i])
			if len(t) == 0 || t[0] == '*' || t[0] == '.' || t[0] == '+' || !is_ident_start(t[0]) do continue
			// the card with its "+" lines: (line, span) of each field
			Field :: struct {
				line: int,
				span: [2]int,
			}
			fields := make([dynamic]Field, context.temp_allocator)
			j := i
			for {
				for s in card_spans(lines[j]) do append(&fields, Field{j, s})
				if j + 1 < body[1] && strings.has_prefix(strings.trim_left_space(lines[j + 1]), "+") do j += 1
				else do break
			}
			word :: proc(lines: []string, f: Field) -> string {return lines[f.line][f.span[0]:f.span[1]]}
			is_param :: proc(lines: []string, fields: []Field, k: int) -> bool {
				w := word(lines, fields[k])
				if strings.contains_rune(w, '=') || is_params_keyword(w) do return true
				return k + 1 < len(fields) && strings.has_prefix(word(lines, fields[k + 1]), "=")
			}
			if t[0] | 0x20 == 'x' {
				// the last word before the parameters
				last := -1
				for k in 1 ..< len(fields) {
					if is_param(lines, fields[:], k) do break
					last = k
				}
				if last > 0 {
					n := tcat("s:", lower(word(lines, fields[last])))
					if !own[n] && defs[n] {
						append(&refs, Block_Ref{fields[last].line, fields[last].span, n})
						used[n] = true
					}
				}
			} else if from := model_field_from(t[0]); from > 0 {
				for k in from ..< len(fields) {
					if is_param(lines, fields[:], k) do break
					w := word(lines, fields[k])
					if !is_ident_start(w[0]) do continue
					n := tcat("m:", lower(w))
					if own[n] || !defs[n] do continue
					append(&refs, Block_Ref{fields[k].line, fields[k].span, n})
					used[n] = true
				}
			}
			i = j
		}
	}
	// the file's own part keeps its name when only the vendor's test benches call it
	// (test_benches_only: TI's TMUX7219TESTBENCH_RON calls TMUX7219)
	part_names := file_part_names(text, stem)
	for s in subckts do if used[tcat("s:", s)] && slice.contains(part_names, part_name_key(s)) {
		key := tcat("s:", s)
		counts := make([dynamic]int, context.temp_allocator)
		for body in bodies {
			n := 0
			for r in refs do if r.key == key && r.line > body[0] && r.line < body[1] do n += 1
			if n > 0 do append(&counts, n)
		}
		if test_benches_only(counts[:]) do delete_key(&used, key)
	}
	// every subcircuit used by another (a file of mutual calls): no part to tell apart, as
	// import_model_file makes symbols
	all_used := true
	for s in subckts do if !used[tcat("s:", s)] do all_used = false
	if all_used do return text, 0, prefix

	// a model with a subcircuit of its name: another name than the subcircuit's
	mprefix := tcat(prefix, "m_")
	new_prefix :: proc(key: string, subckts: map[string]bool, prefix, mprefix: string) -> string {
		return mprefix if key[0] == 'm' && subckts[key[2:]] else prefix
	}
	renamed := 0
	for n in used do if !strings.has_prefix(n[2:], lprefix) do renamed += 1
	if renamed == 0 do return text, 0, prefix
	// the prefix put in front of each place a building block is named, from the line's end
	Put :: struct {
		at:  int,
		pre: string,
	}
	at := make(map[int][dynamic]Put, 64, context.temp_allocator)
	for r in refs {
		if !used[r.key] || strings.has_prefix(r.key[2:], lprefix) do continue
		if r.line not_in at do at[r.line] = make([dynamic]Put, context.temp_allocator)
		a := &at[r.line]
		dup := false
		for x in a do if x.at == r.span[0] do dup = true
		if !dup do append(a, Put{r.span[0], new_prefix(r.key, subckts, prefix, mprefix)})
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, tcat(
		"* Vspice: ", itoa(renamed), BLOCKS_NOTE, prefix,
		"<name>\" (other libraries use the same names for other circuits)\n",
	))
	for l, i in lines {
		if xs, ok := at[i]; ok {
			prev := 0
			// in order along the line
			for _ in 0 ..< len(xs) {
				m := -1
				for x, k in xs do if x.at >= prev && (m < 0 || x.at < xs[m].at) do m = k
				strings.write_string(&b, l[prev:xs[m].at])
				strings.write_string(&b, xs[m].pre)
				prev = xs[m].at
				xs[m].at = -1 // done
			}
			strings.write_string(&b, l[prev:])
		} else {
			strings.write_string(&b, l)
		}
		if i < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b), renamed, prefix
}
