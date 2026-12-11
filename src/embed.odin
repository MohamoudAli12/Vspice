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

// Embedding: copies of the models and symbols a schematic uses, kept in the schematic file so
// that it simulates the same on every computer.

embedded_free :: proc(s: ^Schematic) {
	for e in s.embedded {delete(e.name); delete(e.from); delete(e.text)}
	for e in s.embedded_files {delete(e.name); delete(e.from); delete(e.text)}
	for t in s.embedded_sym do delete(t)
	clear(&s.embedded)
	clear(&s.embedded_sym)
	clear(&s.embedded_files)
}

// Refreshes the copies (called before saving): the cards of every model and subcircuit the
// parts and directives use (from .include files, imported models, :model-libraries and
// Vspice's own models), with the cards those use in turn; and the symbols that are not built
// in. A copy the schematic already has is kept as it is, even when the library here has
// another version: it is what the schematic was simulated with (Import… on a part replaces
// it, drop_embedded). Copies no longer used are dropped.
sch_embed :: proc(s: ^Schematic, base_dir: string) {
	old_models := make([dynamic]Embedded_Model, context.temp_allocator)
	for e in s.embedded do append(&old_models, Embedded_Model{strings.clone(e.name, context.temp_allocator), strings.clone(e.from, context.temp_allocator), strings.clone(e.text, context.temp_allocator)})
	old_syms := make([dynamic]string, context.temp_allocator)
	for t in s.embedded_sym do append(&old_syms, strings.clone(t, context.temp_allocator))
	old_files := make([dynamic]Embedded_Model, context.temp_allocator)
	for e in s.embedded_files do append(&old_files, Embedded_Model{strings.clone(e.name, context.temp_allocator), strings.clone(e.from, context.temp_allocator), strings.clone(e.text, context.temp_allocator)})
	embedded_free(s)
	if !S.embed_models do return
	defer lua_embed_files(s, base_dir, old_files[:]) // after the models: the Lua blocks among them
	includes := make([dynamic]Lib_Entry, context.temp_allocator)
	defined_here := make(map[string]bool, 16, context.temp_allocator)
	{
		context.allocator = context.temp_allocator
		for t in s.texts {
			if !t.directive do continue
			for k in card_names(split_lines(t.text)) do defined_here[k] = true
			for l in split_lines(t.text) {
				p, inc := include_path(l, base_dir)
				if !inc do continue
				text, ok := read_text(p)
				if !ok do continue
				parse_lib_into(&includes, text, .Library, p)
			}
		}
	}
	// the schematic's .include files; else the copy it has (whatever the library here has
	// now); else the library, Vspice's built-in models and default cards included. user: the
	// file (base name) of the card that names it, "" for a part or a directive: a library
	// file's building block (lib_find_inner) is taken for that file's cards alone, and so is a
	// copy of one (a copy taken for another name before is dropped, and the name found again)
	find :: proc(name, user: string, includes: []Lib_Entry, old: []Embedded_Model) -> (text, from: string, ok: bool) {
		for &e in includes do if e.name == name do return e.text, base_name(e.file), true
		for e in old do if e.name == name && !builtin_here(e.name, e.from) {
			if e.from != user && lib_find_inner(name, e.from) != nil do continue
			return e.text, e.from, true
		}
		if e := lib_find_inner(name, user); e != nil do return e.text, base_name(e.file), true
		if e := lib_find(name); e != nil {
			if e.origin == .Builtin do return e.text, "Vspice built-in", true
			return e.text, base_name(e.file), true
		}
		for d in DEFAULT_MODEL_CARDS do if d[0] == name do return d[1], "Vspice default", true
		return "", "", false
	}
	// names used: part values, every word of the directives, and (transitively) the words of
	// the cards taken, each with the file of the card naming it
	queue := make([dynamic]Card_Ref, context.temp_allocator)
	for c in s.comps {
		f := strings.fields(c.value, context.temp_allocator)
		if len(f) > 0 do append(&queue, Card_Ref{lower(f[0]), ""})
	}
	words :: proc(queue: ^[dynamic]Card_Ref, text, user: string) {
		for w in strings.fields(replace_parens(text), context.temp_allocator) do append(queue, Card_Ref{lower(w), user})
	}
	for t in s.texts do if t.directive do words(&queue, t.text, "")
	seen := make(map[string]bool, 32, context.temp_allocator)
	for len(queue) > 0 {
		u := pop(&queue)
		n := u.name
		if seen[n] || defined_here[n] do continue
		text, from, ok := find(n, u.user, includes[:], old_models[:])
		if !ok do continue
		seen[n] = true
		append(&s.embedded, Embedded_Model{strings.clone(n), strings.clone(from), strings.clone(text)})
		if !device_text(text) do words(&queue, text, from) // (a Verilog-A or Lua file names no SPICE model)
	}
	// symbols that are not built in (and the symbols they are :like)
	add_sym :: proc(s: ^Schematic, sym: ^Symbol) {
		if sym == nil || symbol_is_builtin(sym) || len(sym.edn) == 0 do return
		for t in s.embedded_sym do if t == sym.edn do return
		if len(sym.like) > 0 do add_sym(s, symbol_find(sym.like)) // the base first
		append(&s.embedded_sym, strings.clone(sym.edn))
	}
	for c in s.comps {
		// the copy the file has, as for models (even when a symbol here has the name)
		kept := false
		for t in old_syms {
			v, err := edn_parse(t, context.temp_allocator)
			if len(err) > 0 || edn_str(v, "name") != c.sym do continue
			kept = true
			dup := false
			for x in s.embedded_sym do if x == t do dup = true
			if !dup do append(&s.embedded_sym, strings.clone(t))
		}
		if !kept do add_sym(s, symbol_find(c.sym))
	}
	// the symbols kept copies are :like (bases before the symbols built on them)
	for i := 0; i < len(s.embedded_sym); i += 1 {
		v, err := edn_parse(s.embedded_sym[i], context.temp_allocator)
		if len(err) > 0 do continue
		base := edn_str(v, "like")
		if len(base) == 0 do continue
		have := false
		for x in s.embedded_sym {
			w, e2 := edn_parse(x, context.temp_allocator)
			if len(e2) == 0 && edn_str(w, "name") == base do have = true
		}
		if have do continue
		for t in old_syms {
			w, e2 := edn_parse(t, context.temp_allocator)
			if len(e2) == 0 && edn_str(w, "name") == base {
				inject_at(&s.embedded_sym, i, strings.clone(t))
				i += 1
				break
			}
		}
	}
}

// The embedded cards that this schematic falls back on (a model nothing else here defines).
// A copy of one of Vspice's own models is not used where this Vspice has the model: a fix to
// Vspice's models reaches the schematics saved before it (sch_embed refreshes the copy).
embedded_entries :: proc(s: ^Schematic, out: ^[dynamic]Lib_Entry) {
	context.allocator = context.temp_allocator
	for e in s.embedded {
		if builtin_here(e.name, e.from) do continue
		parse_lib_into(out, e.text, .Embedded, e.from)
	}
}

builtin_here :: proc(name, from: string) -> bool {
	if from != "Vspice built-in" do return false
	b := lib_find(name)
	return b != nil && b.origin == .Builtin
}


// Forgets the schematic's copies of the models and subcircuits a library file defines (a
// model imported for a part replaces the copy of the same name). The next save copies them
// again from the library.
drop_embedded :: proc(s: ^Schematic, lib_file: string) -> int {
	text, ok := read_text(lib_file, context.temp_allocator)
	if !ok do return 0
	entries := make([dynamic]Lib_Entry, context.temp_allocator)
	{
		context.allocator = context.temp_allocator
		parse_lib_into(&entries, text, .Library, lib_file)
	}
	n := 0
	for &e in entries do if embedded_drop(s, e.name) do n += 1
	return n
}

// Forgets the schematic's copy of a model or subcircuit (name in lower case).
embedded_drop :: proc(s: ^Schematic, name: string) -> bool {
	return copies_drop(&s.embedded, name)
}

// Forgets a copy by its name (a model's, or a file's a Lua block names).
copies_drop :: proc(copies: ^[dynamic]Embedded_Model, name: string) -> bool {
	for e, i in copies do if e.name == name {
		delete(e.name); delete(e.from); delete(e.text)
		ordered_remove(copies, i)
		return true
	}
	return false
}

// The copies the schematic simulates with whose library here has another version (in the
// order they are saved): models, then the files its Lua blocks name (base_dir: the
// schematic's folder). local: sch_models' entries.
embedded_differing :: proc(s: ^Schematic, local: []Lib_Entry, base_dir: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for e in s.embedded do if _, differs := model_source(e.name, local, e.from); differs do append(&out, e.name)
	for e in s.embedded_files do if lua_file_differs(e, base_dir) do append(&out, e.name)
	return out[:]
}

// Uses the library's version of a model or subcircuit in place of the schematic's copy, and
// of the cards that version uses whose copies differ too (a subcircuit and the models it
// uses from outside it: never old and new together; a Lua block, the files it names). A file
// a Lua block names (name as embedded_differing gives it) takes the folders' version (base_dir:
// the schematic's folder), with the files a module names. Gives the names switched; the next
// save (sch_embed) copies the library's versions.
embedded_use_library :: proc(s: ^Schematic, name: string, base_dir: string) -> []string {
	switched := make([dynamic]string, context.temp_allocator)
	for e in s.embedded_files do if e.name == name {
		if !lua_file_differs(e, base_dir) do return switched[:]
		append(&switched, strings.clone(name, context.temp_allocator))
		copies_drop(&s.embedded_files, name)
		if strings.has_suffix(name, ".lua") {
			if t, _, ok := lua_folder_file(name, base_dir); ok do append(&switched, ..lua_files_use_folders(s, base_dir, {t}))
		}
		return switched[:]
	}
	queue := make([dynamic]Card_Ref, context.temp_allocator)
	append(&queue, Card_Ref{lower(name), ""})
	for e in s.embedded do if e.name == lower(name) do queue[0].user = e.from // (a building block: of its file)
	seen := make(map[string]bool, 16, context.temp_allocator)
	for len(queue) > 0 {
		r := pop(&queue)
		n := r.name
		if seen[n] do continue
		seen[n] = true
		l := model_lookup(n, nil, r.user) // (the library's: no local cards)
		if l == nil do continue
		for e in s.embedded do if e.name == n && strings.trim_space(e.text) != strings.trim_space(l.text) {
			append(&switched, strings.clone(n, context.temp_allocator))
			embedded_drop(s, n)
			if lua_text(l.text) do append(&switched, ..lua_files_use_folders(s, base_dir, {l.text}))
			break
		}
		for w in strings.fields(replace_parens(l.text), context.temp_allocator) do append(&queue, Card_Ref{lower(w), l.file})
	}
	return switched[:]
}
