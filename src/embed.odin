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

// Embedding: copies of the models and symbols a schematic uses, kept in the schematic file so
// that it simulates the same on every computer.

embedded_free :: proc(s: ^Schematic) {
	for list in ([]^[dynamic]Embedded_Model{&s.embedded, &s.embedded_files, &s.embedded_sheets}) {
		for e in list {delete(e.name); delete(e.from); delete(e.text)}
		clear(list)
	}
	for t in s.embedded_sym do delete(t)
	clear(&s.embedded_sym)
}

// The copies src has, added to dst's.
embedded_copy :: proc(dst, src: ^Schematic, allocator := context.allocator) {
	context.allocator = allocator
	copies :: proc(dst: ^[dynamic]Embedded_Model, src: []Embedded_Model) {
		if dst^ == nil do dst^ = make([dynamic]Embedded_Model)
		for e in src {
			append(dst, Embedded_Model{strings.clone(e.name), strings.clone(e.from), strings.clone(e.text), e.pinned})
		}
	}
	copies(&dst.embedded, src.embedded[:])
	copies(&dst.embedded_files, src.embedded_files[:])
	copies(&dst.embedded_sheets, src.embedded_sheets[:])
	if dst.embedded_sym == nil do dst.embedded_sym = make([dynamic]string)
	for t in src.embedded_sym do append(&dst.embedded_sym, strings.clone(t))
}

// The copies of src (a pasted part of another schematic) that dst needs: of the models and files
// neither dst nor the library here has. (Symbols: registered when the text was read.)
embedded_add_missing :: proc(dst, src: ^Schematic, sim: ^Simulator_Def, base_dir: string) {
	local := sch_models(dst, sim, base_dir)
	add: Schematic
	add.embedded = make([dynamic]Embedded_Model, context.temp_allocator)
	add.embedded_sym = make([dynamic]string, context.temp_allocator)
	add.embedded_files = make([dynamic]Embedded_Model, context.temp_allocator)
	for e in src.embedded {
		if e.from != FROM_BUILTIN && e.from != FROM_DEFAULT &&
				model_find(e.name, e.from if e.pinned else "", local) == nil {
			append(&add.embedded, e)
		}
	}
	add.embedded_sheets = make([dynamic]Embedded_Model, context.temp_allocator)
	missing :: proc(add: ^[dynamic]Embedded_Model, src, dst: []Embedded_Model) {
		outer: for e in src {
			for x in dst do if x.name == e.name do continue outer
			append(add, e)
		}
	}
	missing(&add.embedded_files, src.embedded_files[:], dst.embedded_files[:])
	missing(&add.embedded_sheets, src.embedded_sheets[:], dst.embedded_sheets[:])
	for t in src.embedded_sym do if !slice.contains(dst.embedded_sym[:], t) do append(&add.embedded_sym, t)
	embedded_copy(dst, &add)
}

// Refreshes the copies (called before saving): the cards of every model and subcircuit the
// parts and directives use (from .include files, imported models, :model-libraries and
// Vspice's own models), with the cards those use in turn; and the symbols that are not built
// in. A copy the schematic already has is kept as it is, even when the library here has
// another version: it is what the schematic was simulated with (Import… on a part replaces
// it, drop_embedded). Copies no longer used are dropped.
sch_embed :: proc(s: ^Schematic, base_dir: string) {
	old: Schematic
	embedded_copy(&old, s, context.temp_allocator)
	old_models, old_syms, old_files := old.embedded[:], old.embedded_sym[:], old.embedded_files[:]
	embedded_free(s)
	if !S.embed_models do return
	defer lua_embed_files(s, base_dir, old_files) // after the models: the Lua blocks among them
	sheets_embed(s, base_dir, old.embedded_sheets[:])
	includes := make([dynamic]Lib_Entry, context.temp_allocator)
	defined_here := make(map[string]bool, 16, context.temp_allocator)
	{
		context.allocator = context.temp_allocator
		lines := make([dynamic]string)
		for t in s.texts {
			if !t.directive do continue
			for k in card_names(split_lines(t.text)) do defined_here[k] = true
			append(&lines, ..split_lines(t.text))
		}
		for f in included_files(lines[:], base_dir) do parse_lib_into(&includes, f.text, .Library, f.path)
	}
	// the schematic's .include files; else the copy it has (whatever the library here has
	// now); else the library, Vspice's built-in models and default cards included. user: the
	// file (base name) of the card that names it, "" for a part or a directive: a library
	// file's building block (Lib_Entry.private) is taken for that file's cards alone, and so is a
	// copy of one (a copy taken for another name before is dropped, and the name found again)
	find :: proc(
		name, user: string, includes: []Lib_Entry, old: []Embedded_Model, old_entries: []Lib_Entry,
	) -> (text, from: string, ok: bool) {
		for &e in includes do if e.name == name do return e.text, base_name(e.file), true
		for e in old do if e.name == name && !e.pinned && !builtin_here(e.name, e.from) {
			own := false
			for &x in old_entries do if x.name == name && x.file == e.from && !entry_visible(&x, user) do own = true
			if own do continue
			return e.text, e.from, true
		}
		if e := model_lookup(name, nil, user); e != nil {
			if e.origin == .Builtin do return e.text, FROM_BUILTIN, true
			return e.text, base_name(e.file), true
		}
		for d in DEFAULT_MODEL_CARDS do if d[0] == name do return d[1], FROM_DEFAULT, true
		return "", "", false
	}
	// a part's that names its library (Comp.lib): the copy of that library's model it has,
	// else the library's
	find_in :: proc(name, lib: string, old: []Embedded_Model) -> (text: string, ok: bool) {
		for e in old do if e.name == name && e.from == lib do return e.text, true
		if e := lib_find_in(name, lib); e != nil do return e.text, true
		return "", false
	}
	// names used: part values, every word of the directives, and (transitively) what the cards
	// taken use (card_refs: not a diode D_D1 of another file for an element D_D1), each with the
	// file of the card naming it
	old_entries := make([dynamic]Lib_Entry, context.temp_allocator)
	embedded_entries(&old, &old_entries)
	queue := make([dynamic]Card_Ref, context.temp_allocator)
	for c in s.comps {
		f := strings.fields(c.value, context.temp_allocator)
		if len(f) > 0 && len(c.lib) == 0 do append(&queue, Card_Ref{lower(f[0]), ""})
	}
	words :: proc(queue: ^[dynamic]Card_Ref, text, user: string) {
		for w in strings.fields(replace_parens(text), context.temp_allocator) do append(queue, Card_Ref{lower(w), user})
	}
	for t in s.texts do if t.directive do words(&queue, t.text, "")
	seen := make(map[string]bool, 32, context.temp_allocator)
	pinned_done := false
	for {
		for len(queue) > 0 {
			u := pop(&queue)
			n := u.name
			if seen[n] || defined_here[n] do continue
			text, from, ok := find(n, u.user, includes[:], old_models, old_entries[:])
			if !ok do continue
			seen[n] = true
			append(&s.embedded, Embedded_Model{strings.clone(n), strings.clone(from), strings.clone(text), false})
			if !device_text(text) do card_uses(&queue, text, from) // (a Verilog-A or Lua file names no SPICE model)
		}
		if pinned_done do break
		// the models of the parts that name their library, after those found by name: a copy
		// of its own (pinned) where the name finds another, with the cards it uses
		pinned_done = true
		for c in s.comps {
			n := value_name(c.value)
			if len(n) == 0 || len(c.lib) == 0 do continue
			have := false
			for e in s.embedded do if e.name == n && e.from == c.lib do have = true
			if have do continue
			text, ok := find_in(n, c.lib, old_models)
			if !ok do continue // (the run says it is missing: check_models)
			append(&s.embedded, Embedded_Model{strings.clone(n), strings.clone(c.lib), strings.clone(text), true})
			if !device_text(text) do card_uses(&queue, text, c.lib)
		}
	}
	// symbols that are not built in (and the symbols they are :like)
	add_sym :: proc(s: ^Schematic, sym: ^Symbol, base_dir: string) {
		if sym == nil || symbol_is_builtin(sym) || len(sym.edn) == 0 do return
		text := sym.edn
		if len(sym.schematic) > 0 {
			text, _ = strings.replace_all(
				text, edn_quoted(sym.schematic), edn_quoted(sheet_ref_saved(sym.schematic, base_dir)),
				context.temp_allocator,
			)
		}
		for t in s.embedded_sym do if t == text do return
		if len(sym.like) > 0 do add_sym(s, symbol_find(sym.like), base_dir) // the base first
		append(&s.embedded_sym, strings.clone(text))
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
		if !kept do add_sym(s, symbol_find(c.sym), base_dir)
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
// A pinned copy (for the parts that name its library) is found for them alone (Lib_Entry.pinned).
embedded_entries :: proc(s: ^Schematic, out: ^[dynamic]Lib_Entry) {
	context.allocator = context.temp_allocator
	first := len(out)
	for e in s.embedded {
		if builtin_here(e.name, e.from) do continue
		n := len(out)
		parse_lib_into(out, e.text, .Embedded, e.from)
		for &x in out[n:] do x.pinned = e.pinned
	}
	// what a saved copy uses of its file is that file's own, as in the library
	used := cards_used(out[first:])
	for &x in out[first:] do x.private = used[file_key(x.file, x.name)]
}

// Where a copy of one of Vspice's own models, or of a default card, is from (Embedded_Model.from).
FROM_BUILTIN :: "Vspice built-in"
FROM_DEFAULT :: "Vspice default"

builtin_here :: proc(name, from: string) -> bool {
	if from != FROM_BUILTIN do return false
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
		copy_remove(copies, i)
		return true
	}
	return false
}

copy_remove :: proc(copies: ^[dynamic]Embedded_Model, i: int) {
	e := copies[i]
	delete(e.name); delete(e.from); delete(e.text)
	ordered_remove(copies, i)
}

// The library's version of a schematic's copy: the model of the name in the file it was
// copied from (from); else (a building block, one of Vspice's own) the one the name finds from
// user (model_lookup's). A pinned copy has only its file's.
copy_in_library :: proc(name, from: string, pinned: bool, user: string) -> ^Lib_Entry {
	if l := lib_find_in(name, from); l != nil do return l
	return nil if pinned else model_lookup(name, nil, user)
}

// A copy by its name and, for a pinned one (for the parts that name its library), the library.
Copy_Ref :: struct {
	name, lib: string, // lib: a pinned copy's, else ""
}

// As a message names it: "bss84", "bss84 (Diodes_MOSFETs.lib)".
copy_ref_text :: proc(r: Copy_Ref) -> string {
	return r.name if len(r.lib) == 0 else tcat(r.name, " (", r.lib, ")")
}

copy_refs_text :: proc(refs: []Copy_Ref) -> string {
	out := make([]string, len(refs), context.temp_allocator)
	for r, i in refs do out[i] = copy_ref_text(r)
	return strings.join(out, ", ", context.temp_allocator)
}

// The copies the schematic simulates with whose library here has another version (in the
// order they are saved): models, then the files its Lua blocks name (base_dir: the
// schematic's folder). local: sch_models' entries.
embedded_differing :: proc(s: ^Schematic, local: []Lib_Entry, base_dir: string) -> []Copy_Ref {
	out := make([dynamic]Copy_Ref, context.temp_allocator)
	for e in s.embedded {
		lib := e.from if e.pinned else ""
		if _, differs := model_source(e.name, local, e.from, lib); differs do append(&out, Copy_Ref{e.name, lib})
	}
	for e in s.embedded_files do if lua_file_differs(e, base_dir) do append(&out, Copy_Ref{e.name, ""})
	return out[:]
}

// Uses the library's version of a model or subcircuit in place of the schematic's copy, and
// of the cards that version uses whose copies differ too (a subcircuit and the models it
// uses from outside it: never old and new together; a Lua block, the files it names). A file
// a Lua block names (name as embedded_differing gives it) takes the folders' version (base_dir:
// the schematic's folder), with the files a module names. lib: the library of a pinned copy
// (Copy_Ref.lib), "" for the copy the name finds. Gives the names switched; the next save
// (sch_embed) copies the library's versions.
embedded_use_library :: proc(s: ^Schematic, name: string, base_dir: string, lib := "") -> []string {
	switched := make([dynamic]string, context.temp_allocator)
	for e in s.embedded_files do if e.name == name {
		if !lua_file_differs(e, base_dir) do return switched[:]
		append(&switched, strings.clone(name, context.temp_allocator))
		copies_drop(&s.embedded_files, name)
		if strings.has_suffix(name, ".lua") {
			if t, _, ok := lua_folder_file(name, base_dir); ok {
				append(&switched, ..lua_files_use_folders(s, base_dir, {t}))
			}
		}
		return switched[:]
	}
	// the copy, and the cards its library version uses (found by name from that file)
	queue := make([dynamic]Card_Ref, context.temp_allocator)
	append(&queue, Card_Ref{lower(name), ""})
	first := true
	seen := make(map[string]bool, 16, context.temp_allocator)
	for len(queue) > 0 {
		r := pop(&queue)
		n := r.name
		if seen[n] do continue
		seen[n] = true
		at := -1
		for e, i in s.embedded do if e.name == n && (e.from == lib if first && len(lib) > 0 else !e.pinned) {
			at = i
			break
		}
		first = false
		// (no local cards: the library's)
		l := model_lookup(n, nil, r.user)
		if at >= 0 {
			c := s.embedded[at]
			l = copy_in_library(n, c.from, c.pinned, r.user if len(r.user) > 0 else c.from)
		}
		if l == nil do continue
		text := strings.clone(l.text, context.temp_allocator)
		file := strings.clone(l.file, context.temp_allocator)
		if at >= 0 && strings.trim_space(s.embedded[at].text) != strings.trim_space(text) {
			append(&switched, strings.clone(n, context.temp_allocator))
			copy_remove(&s.embedded, at)
			if lua_text(text) do append(&switched, ..lua_files_use_folders(s, base_dir, {text}))
		}
		if !device_text(text) do card_uses(&queue, text, file)
	}
	return switched[:]
}
