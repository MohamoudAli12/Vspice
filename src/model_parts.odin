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
import "core:strings"

// Which entries of a model file are its parts. SPICE does not say, so rules tell
// (subckts_not_parts, file_holds_a_chip); where they are wrong or unsure the user says, in the
// window (parts_dialog.odin), with vspice --model-parts or over MCP. What the user said is kept in
// model-info.edn under the file's name and goes before the rules; an entry it does not name (new in
// a later version of the file) goes by them.

Parts_Choice :: struct {
	parts, hidden: []string, // names in lower case
}

// What the user chose, by the file's base name in lower case (read with the libraries).
lib_choices: map[string]Parts_Choice
// The names in some file's Parts_Choice.hidden (their strings)
@(private = "file")
hidden_names: map[string]bool

@(private = "file")
choice_key :: proc(file: string) -> string {return lower(base_name(file))}

@(private = "file")
choice_of :: proc(file: string) -> (c: Parts_Choice, ok: bool) {
	if len(lib_choices) == 0 do return
	return lib_choices[choice_key(file)]
}

// Reads the choices again (models_load, before the libraries).
parts_choices_load :: proc() {
	clear(&hidden_names)
	for k, c in lib_choices {
		for l in ([?][]string{c.parts, c.hidden}) {
			for n in l do delete(n)
			delete(l)
		}
		delete(k)
	}
	clear(&lib_choices)
	info, _ := model_info_load()
	for k, mi in info do if mi.file {
		cloned :: proc(l: []string) -> []string {
			out := make([]string, len(l))
			for n, i in l do out[i] = strings.clone(n)
			return out
		}
		c := Parts_Choice{cloned(mi.choice.parts), cloned(mi.choice.hidden)}
		for n in c.hidden do hidden_names[n] = true
		lib_choices[strings.clone(k)] = c
	}
}

// Sets whether an entry is private from what the rules say (e.private) and what the user chose.
entry_choose :: proc(e: ^Lib_Entry) {
	e.rule_private = e.private
	if e.origin != .Library do return
	c, ok := choice_of(e.file)
	if !ok do return
	if slice.contains(c.parts, e.name) do e.private = false
	else if slice.contains(c.hidden, e.name) do e.private = true
}

// Whether the user took an entry out of the parts (the rules alone would list it).
entry_hidden :: proc(e: ^Lib_Entry) -> bool {return e.private && !e.rule_private}

// How sure the parts of a file are: Clear (named as the file, a collection, or chosen), To_Check,
// or No_Part (blocks alone: a file without its chip).
Parts_State :: enum u8 {Clear, To_Check, No_Part}

PARTS_STATE_NOTE := [Parts_State]string {
	.Clear    = "",
	.To_Check = "not certain which entries are parts",
	.No_Part  = "only blocks that parts are built of; the file may be incomplete",
}

PARTS_STATE_TEXT := [Parts_State]string {
	.Clear    = "clear",
	.To_Check = "to check",
	.No_Part  = "no part",
}

// More parts than this in a file: a collection, whose parts are not named as it.
@(private = "file")
COLLECTION :: 20

// Whether a part's name tells that it is the file's: the names are file_part_names'.
@(private = "file")
named_as_file :: proc(name: string, names: []string) -> bool {
	n := part_name_key(name)
	return slice.contains(names, n) || names_one_part(n, names)
}

// The state of a file's entries. text: the file's, when it is at hand (else read, and only for a
// file whose parts its name does not tell).
file_parts_state :: proc(entries: []^Lib_Entry, file: string, text := "") -> Parts_State {
	if len(entries) == 0 || device_kind_of_file(file) != nil do return .Clear
	c, chosen := choice_of(file)
	n := 0
	for e in entries do if !e.rule_private do n += 1
	if n == 0 do return .Clear if chosen else .No_Part
	if n > COLLECTION || len(entries) == 1 do return .Clear
	unsure :: proc(entries: []^Lib_Entry, c: Parts_Choice, names: []string) -> bool {
		for e in entries do if !e.rule_private && !named_as_file(e.name, names) {
			if !slice.contains(c.parts, e.name) && !slice.contains(c.hidden, e.name) do return true
		}
		return false
	}
	if !unsure(entries, c, {part_name_key(stem_name(file))}) do return .Clear
	t := text
	if len(t) == 0 do t, _ = read_text(file, context.temp_allocator)
	return .To_Check if unsure(entries, c, file_part_names(t, stem_name(file))) else .Clear
}

// Whether an entry the user has not chosen looks like a part: listed by the rules, and named as the
// file or as part numbers are, with a digit (not Q_NPN).
entry_likely_part :: proc(e: ^Lib_Entry) -> bool {
	if e.private do return false
	if c, ok := choice_of(e.file); ok && slice.contains(c.parts, e.name) do return true
	return strings.contains_any(e.name, "0123456789") || named_as_file(e.name, {part_name_key(stem_name(e.file))})
}

Parts_File :: struct {
	path:    string,
	state:   Parts_State,
	chosen:  bool, // the user has said something of it
	entries: [dynamic]^Lib_Entry, // until the libraries are read again
}

// The library files with their entries (temporary); check: only those whose parts are not clear or
// that the user chose for.
parts_files :: proc(check := false) -> []Parts_File {
	context.allocator = context.temp_allocator
	out := make([dynamic]Parts_File)
	at := make(map[string]int, 256)
	for list in lib_lists() do for &e in list do if e.origin == .Library && len(e.file) > 0 {
		i, ok := at[e.file]
		if !ok {
			i = len(out)
			at[e.file] = i
			append(&out, Parts_File{path = e.file, entries = make([dynamic]^Lib_Entry)})
		}
		append(&out[i].entries, &e)
	}
	kept := make([dynamic]Parts_File)
	for &f in out {
		_, f.chosen = choice_of(f.path)
		if check {
			f.state = file_parts_state(f.entries[:], f.path)
			if f.state == .Clear && !f.chosen do continue
		}
		append(&kept, f)
	}
	return kept[:]
}

// A library file by its name, with or without its folder and extension; nil for none.
parts_file_find :: proc(name: string) -> ^Parts_File {
	files := parts_files()
	n := lower(base_name(name))
	for &f in files do if lower(base_name(f.path)) == n do return parts_file_with_state(&f)
	for &f in files do if lower(stem_name(f.path)) == n do return parts_file_with_state(&f)
	return nil
}

@(private = "file")
parts_file_with_state :: proc(f: ^Parts_File) -> ^Parts_File {
	f.state = file_parts_state(f.entries[:], f.path)
	return f
}

// What an entry is, in words: "NPN model", "subcircuit of 8 pins, used inside or left over".
entry_what :: proc(e: ^Lib_Entry) -> string {
	what := tcat("diode" if e.model_type == "D" else e.model_type, " model")
	if entry_has_ports(e) do what = fmt.tprintf("subcircuit of %d pins", len(e.ports))
	return tcat(what, ", used inside or left over") if e.rule_private else what
}

// An entry's name as the file's vendor wrote it, without what an import put before a block's.
entry_own_name :: proc(e: ^Lib_Entry) -> string {
	n, prefix := entry_display_name(e), blocks_prefix(stem_name(e.file))
	return n[len(prefix):] if strings.has_prefix(lower(n), lower(prefix)) else n
}

// What an import says of a file whose parts are not certain ("" when they are).
parts_state_text :: proc(state: Parts_State, file: string) -> string {
	if state == .Clear do return ""
	return fmt.tprintf(
		"%-9s %s: %s (vspice --model-parts \"%s\")", PARTS_STATE_TEXT[state], file, PARTS_STATE_NOTE[state], file,
	)
}

// Keeps the user's choice for a file: these are its parts, what else it has is not. "" when saved,
// else why not. The caller reads the libraries again.
parts_choice_set :: proc(f: ^Parts_File, parts: []string) -> string {
	yes, e := parts_choice_save(f, parts)
	return e if len(e) > 0 else parts_symbols_make(f, yes)
}

// The choice alone, without symbols (an import makes them). chosen: the entries' names.
parts_choice_save :: proc(f: ^Parts_File, parts: []string) -> (chosen: []string, err: string) {
	if device_kind_of_file(f.path) != nil {
		return nil, tcat(base_name(f.path), " is a device's file: all of it is parts")
	}
	yes := make([dynamic]string, context.temp_allocator)
	no := make([dynamic]string, context.temp_allocator)
	prefix := lower(blocks_prefix(stem_name(f.path)))
	for p in parts {
		n, found := lower(p), ""
		for e in f.entries do if e.name == n || (len(found) == 0 && e.name == tcat(prefix, n)) do found = e.name
		if len(found) == 0 {
			file := base_name(f.path)
			return nil, tcat(file, " has no ", p, " (vspice --model-parts ", file, " lists what it has)")
		}
		add_unique(&yes, found)
	}
	for e in f.entries do if !e.rule_private && !slice.contains(yes[:], e.name) do add_unique(&no, e.name)
	return yes[:], model_info_put(choice_key(f.path), {file = true, choice = {yes[:], no[:]}})
}

// Forgets it: the rules tell again.
parts_choice_forget :: proc(f: ^Parts_File) -> string {return model_info_put(choice_key(f.path), {})}

// Whether the user took any entry out of the parts.
parts_hidden_any :: proc() -> bool {return len(hidden_names) > 0}

// Takes one entry of a library file (its base name) out of its parts; the others stay as they are.
parts_hide :: proc(file, name: string) -> string {
	old, _ := choice_of(file)
	parts := make([dynamic]string, context.temp_allocator)
	hidden := make([dynamic]string, context.temp_allocator)
	for p in old.parts do if p != lower(name) do append(&parts, p)
	append(&hidden, ..old.hidden)
	add_unique(&hidden, lower(name))
	return model_info_put(choice_key(file), {file = true, choice = {parts[:], hidden[:]}})
}

// The symbols of an imported file's subcircuits that were no parts until now.
@(private = "file")
parts_symbols_make :: proc(f: ^Parts_File, parts: []string) -> string {
	if clean_path(dir_of(f.path)) != clean_path(user_models_dir()) do return ""
	texts := make([dynamic]string, context.temp_allocator)
	names := make([dynamic]string, context.temp_allocator)
	for e in f.entries do if e.private && entry_has_ports(e) && slice.contains(parts, e.name) {
		n := entry_display_name(e)
		if symbol_find_index(n) != nil do continue
		entry_load(e)
		append(&texts, auto_symbol(e, n, stem_name(f.path)))
		append(&names, n)
	}
	return imported_symbols_put(names[:], texts[:]) if len(names) > 0 else ""
}

// Whether a symbol an import made is of a subcircuit that is no part of its file (the one its
// description names, "… (mixed)"), as when the user hides it: not offered. It stays, for when
// the user changes their mind.
symbol_hidden :: proc(s: ^Symbol) -> bool {
	if len(lib_blocks) == 0 || !strings.has_suffix(s.desc, ")") || !strings.has_suffix(s.source, "imported.edn") {
		return false
	}
	n := lower(s.name)
	for i in 0 ..< len(s.desc) do if s.desc[i] == '(' { // (a file's name may have some too)
		if file_key(tcat(s.desc[i + 1:len(s.desc) - 1], ".lib"), n) in lib_block_at do return true
	}
	return false
}

// The file whose entry of this name the user took out of the parts ("" for none): why a schematic
// does not find it.
hidden_model_file :: proc(name: string) -> string {
	n := lower(name)
	if n not_in hidden_names do return ""
	for &e in lib_blocks do if e.name == n && entry_hidden(&e) do return base_name(e.file)
	return ""
}

hidden_model_error :: proc(c: ^Comp, name, file: string) -> string {
	return fmt.tprintf(
		"%s: model %s is hidden: you said it is not a part of %s (File › Import › Parts of model files… brings " +
		"it back)", c.ref, name, file,
	)
}
