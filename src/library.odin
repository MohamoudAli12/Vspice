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

// The model library: the .model and .subckt cards Vspice finds by name (a part's value),
// read from the libraries in settings.edn, the imported model files and Vspice's built-in
// models, and the ones a schematic defines itself.

DEFAULT_MODELS_LIB :: #load("../models/standard.lib", string)
// The built-in models of real parts, fitted to their datasheets (some thousands: taken from
// the model index as library files are, model_index.odin).
PARTS_BUILTIN := #load_directory("../models/parts")

// A .model card or a .subckt … .ends block.
Lib_Entry :: struct {
	name:       string, // lower case
	subckt:     bool, // a subcircuit; else a .model card
	model_type: string, // the .model card's type (D, NPN, NMOS …), "" for a subcircuit
	text:       string, // the cards ("" while stub: read when first needed, entry_load)
	shown:      string, // the name as written in the file
	stub:       bool, // from the model index: text not read yet
	cat:        string, // from the model index: what the model catalog needs of the cards (catalog_entry_info)
	// its file's own (a subcircuit another calls, a model a subcircuit uses, a chip's leftover
	// model): only that file's cards find it (lib_blocks), and no list offers it
	private:    bool,
	rule_private: bool, // what the rules say of it, before the user's choice (entry_choose)
	origin:     Lib_Origin,
	file:       string, // the file it was read from; for an embedded copy, the file it was copied from
	// subcircuits
	ports: []string, // as on the .subckt line
	pins:  []string, // terminal names (from a "TERMINALS: D G S" comment, else the ports)
	dev:   string, // main device: NMOS PMOS NPN PNP NJF PJF D, or ""
	src:   string, // the vendor's "*SRC=" line naming it, after the "=" ("" for none): kind and ratings
	// its comments call it a comparator (an op-amp's pins, but no op-amp: subckt_info)
	comparator: bool,
	// a schematic's copy kept for the parts that name its library (Comp.lib): found for them
	// alone (model_find), never by its name (model_lookup)
	pinned: bool,
	// a schematic used as a block (sheets.odin): the path its symbol gives ("" for another entry),
	// text its .subckt line alone; and the side of each port on a symbol made for it ('l', 'r', 0:
	// by its name)
	schematic: string,
	sides:     []u8,
}

// Where a library entry comes from.
Lib_Origin :: enum u8 {
	Library, // a model file: :model-libraries, an imported model, an .include'd file, a file being read
	Builtin, // Vspice's own models/standard.lib and models/parts
	Directive, // a .model or .subckt directive of the schematic (or of the netlist being imported)
	Embedded, // the copy saved in the schematic
}

// An entry's strings, allocated with the allocator that parsed it (parse_lib_into). The pins
// may be the ports themselves (pins_are_ports).
lib_entry_free :: proc(e: ^Lib_Entry) {
	delete(e.name); delete(e.model_type); delete(e.text); delete(e.shown); delete(e.cat); delete(e.file); delete(e.dev)
	delete(e.src)
	if !pins_are_ports(e) {
		for p in e.pins do delete(p)
		delete(e.pins)
	}
	for p in e.ports do delete(p)
	delete(e.ports)
	e^ = {}
}

// Whether a subcircuit's pin names are its port names (the same slice: nothing better found).
pins_are_ports :: proc(e: ^Lib_Entry) -> bool {
	return len(e.pins) == len(e.ports) && (len(e.pins) == 0 || raw_data(e.pins) == raw_data(e.ports))
}

// Where an entry comes from, in short (VACASK netlist comments, the part dialog).
entry_from :: proc(e: ^Lib_Entry) -> string {
	switch e.origin {
	case .Builtin: return "built-in models"
	case .Directive: return "schematic"
	case .Embedded: return tcat("embedded copy (", e.file, ")")
	case .Library:
	}
	return e.file
}

// The parts of all the libraries. What a library file has beside them, its building blocks and
// leftovers (Lib_Entry.private), is in lib_blocks: a file is a scope of its own, and nothing but
// its cards reaches into it.
model_lib: [dynamic]Lib_Entry
lib_blocks: [dynamic]Lib_Entry
lib_names: map[string]int // model_lib's first entry of each name (lib_find)
// Each library file's parts, by "<file's base name>\x00<name>": what a
// part that names its library (Comp.lib) uses (lib_find_in)
lib_files: map[string]int
// lib_blocks by "<file's base name>\x00<name>": found only from that file's cards
// (model_lookup's user), so that another file's or the schematic's name never reaches them
// (TPS3703A4330-Q1_trans.lib's AND2 is not Vspice's and2 gate). Vspice's own blocks (named
// vspice_…) are under no file: its symbols name them.
lib_block_at: map[string]int

MODEL_EXTS := []string{"lib", "mod", "sub", "subckt", "cir", "inc", "spice", "spi", "sp", "model", "txt", "ckt"}

user_models_dir :: proc() -> string {return path_join(data_dir(), "models")}

// The first entry of a name wins (lib_find): Vspice's built-in models, then the libraries in
// settings.edn, then the imported ones. A library never takes a name from the built-ins nor
// from a library before it: a manufacturer's BSS84 is a model of its own, which a part uses
// when it names its library (Comp.lib: picked from the model table).
// A library file unchanged since the model index was written (model_index.odin) is taken
// from the index, its cards read when first needed: starting takes about as long with
// thousands of imported parts as with none. The same goes for the built-in parts' files.
models_load :: proc() {
	models_gen += 1
	clear(&lib_names)
	for k in lib_block_at do delete(k)
	clear(&lib_block_at)
	for k in lib_files do delete(k)
	clear(&lib_files)
	for list in lib_lists() {
		for &e in list do lib_entry_free(&e)
		clear(list)
	}
	parts_choices_load()
	parse_lib(DEFAULT_MODELS_LIB, .Builtin)
	for &k in DEVICE_FILE_KINDS do for f in k.builtin() do parse_lib(string(f.data), .Builtin, f.name)
	idx := model_index_read()
	files := make([dynamic]Index_File, context.temp_allocator)
	for f in PARTS_BUILTIN do append(&files, model_lib_add(tcat(PARTS_BUILTIN_DIR, f.name), idx, .Builtin))
	for p in S.model_libraries {
		if !file_exists(p) {
			config_error(tcat("settings.edn: cannot read model library ", p))
			continue
		}
		append(&files, model_lib_add(p, idx))
	}
	// the data folder's models/ (imported ones), after the libraries in settings.edn
	if d := user_models_dir(); dir_exists(d) {
		_, names := list_dir(d, MODEL_EXTS)
		for f in names do append(&files, model_lib_add(path_join(d, f), idx))
		// imported devices: Verilog-A modules, Lua blocks (device_files.odin)
		for k in DEVICE_FILE_KINDS {
			_, devs := list_dir(d, k.exts)
			for f in devs {
				append(&files, model_lib_add(path_join(d, f), idx))
				if k.changed != nil do watch_file_path(path_join(d, f), k.changed)
			}
		}
	}
	// a file is known by its name (Comp.lib, lib_blocks): of two with one name, the first
	// (Vspice's own files are not among them: lib_add)
	first := make(map[string]Index_File, len(files), context.temp_allocator)
	for f in files[len(PARTS_BUILTIN):] {
		n := base_name(f.path)
		if o, has := first[n]; !has do first[n] = f
		else if o.path != f.path && o.size != f.size {
			config_error(tcat("two model libraries are named ", n, ": ", o.path, " and ", f.path, ". Rename one"))
		}
	}
	// the index written again when a file was read in full, or one is gone
	changed := len(files) != len(idx)
	for f in files do if !f.from_index do changed = true
	if changed do model_index_write(files[:])
}

// Reads the .model and .subckt cards of a SPICE library (continuation lines joined), or the
// modules of a Verilog-A file.
parse_lib :: proc(text: string, origin: Lib_Origin, file := "") {
	list := make([dynamic]Lib_Entry)
	defer delete(list)
	parse_lib_into(&list, text, origin, file)
	for e in list do lib_add(e)
}

// Both lists of library entries.
lib_lists :: proc() -> [2]^[dynamic]Lib_Entry {return {&model_lib, &lib_blocks}}

// An entry into the libraries (which own it from here on): a part into model_lib (the first of a
// name is found), what is its file's own into lib_blocks.
lib_add :: proc(e: Lib_Entry) {
	e := e
	entry_choose(&e)
	k := file_key(e.file, e.name)
	if e.private {
		append(&lib_blocks, e)
		if e.origin == .Builtin do k = file_key("", e.name)
		if k not_in lib_block_at do lib_block_at[strings.clone(k)] = len(lib_blocks) - 1
		return
	}
	append(&model_lib, e)
	i := len(model_lib) - 1
	if e.name not_in lib_names do lib_names[e.name] = i
	if e.origin == .Library && k not_in lib_files do lib_files[strings.clone(k)] = i
}

// The model or subcircuit of that name (any case) in the library file of that base name
// (Comp.lib), not one of its building blocks; nil when that file has none of that name.
lib_find_in :: proc(name, lib: string) -> ^Lib_Entry {
	i, ok := lib_files[file_key(lib, lower(name))]
	if !ok || i >= len(model_lib) do return nil
	e := &model_lib[i]
	entry_load(e)
	return e
}

// What a part picked with this entry names as its library (Comp.lib): a library file's base
// name; "" for Vspice's own models and the schematic's directives, which its name finds.
entry_lib :: proc(e: ^Lib_Entry) -> string {
	if e == nil do return ""
	switch e.origin {
	case .Library: return base_name(e.file)
	case .Embedded: if e.file != FROM_BUILTIN && e.file != FROM_DEFAULT do return e.file
	case .Builtin, .Directive:
	}
	return ""
}

// The cards the subcircuits among these use, by their file and name (file_key): true, or false for
// one that only a subcircuit of the same name uses (its model, or itself). A card whose name a
// subcircuit has inside too is counted: a leftover copy of it, no part.
cards_used :: proc(entries: []Lib_Entry) -> map[string]bool {
	used := make(map[string]bool, 64, context.temp_allocator)
	for &e in entries do if e.subckt {
		q := make([dynamic]string, context.temp_allocator)
		card_refs(&q, e.text, inside = true)
		for w in q {
			k := file_key(e.file, w)
			used[k] = used[k] || w != e.name
		}
	}
	return used
}

// Whether a card of the file user ("": a part, a directive) may name this card of the schematic:
// a copy of what is a file's own, that file's cards alone. What an .include brings in is the
// schematic's, as in SPICE, and Vspice's symbols name its own blocks.
entry_visible :: proc(e: ^Lib_Entry, user: string) -> bool {
	return !e.private || e.origin != .Embedded || e.file == FROM_BUILTIN || e.file == base_name(user)
}

// A name in a file, as lib_files and lib_block_at have it.
file_key :: proc(file, name: string) -> string {return tcat(base_name(file), "\x00", name)}

// A building block (name in lower case) of the library file named file (a path, or the base
// name an embedded copy keeps; "": Vspice's own); nil when that file has none of that name.
lib_find_block :: proc(name, file: string) -> ^Lib_Entry {
	i, ok := lib_block_at[file_key(file, name)]
	if !ok || i >= len(lib_blocks) do return nil
	e := &lib_blocks[i]
	entry_load(e)
	return e
}

parse_lib_into :: proc(list: ^[dynamic]Lib_Entry, text: string, origin: Lib_Origin, file := "") {
	// a device's file (imported, or a schematic's copy of one): its modules or block
	if k := device_kind_of_text(text); k != nil {
		k.parse_into(list, text, origin, file)
		return
	}
	// a file of a device kind without a device (a Lua module, for require): no cards
	if len(file) > 0 && device_kind_of_file(file) != nil do return
	lines := split_lines(text)
	first := len(list^)
	globals := make([dynamic][2]string, context.temp_allocator) // name, value of each .PARAM outside the subcircuits
	defer {
		// subcircuits that use a .model card of the file from outside themselves
		types := make(map[string]string, 64, context.temp_allocator)
		for &e in list[first:] do if !e.subckt do types[e.name] = e.model_type
		for &e in list[first:] do if e.subckt && len(e.dev) == 0 do subckt_finish(&e, types)
		// the vendor's "*SRC=<part>;<model>;<kind>;…" lines (Intusoft's convention, Diodes Inc.):
		// the model's kind and ratings, for the model table
		srcs := make(map[string]string, 64, context.temp_allocator)
		for raw in lines {
			l := strings.trim_space(raw)
			if len(l) < 5 || !strings.equal_fold(l[:5], "*src=") do continue
			f := strings.split(l[5:], ";", context.temp_allocator)
			if len(f) < 3 do continue
			// by the model's name; by the part's too, when no line names a model so
			srcs[lower(strings.trim_space(f[1]))] = l[5:]
			part := lower(strings.trim_space(f[0]))
			if part not_in srcs do srcs[part] = l[5:]
		}
		if len(srcs) > 0 do for &e in list[first:] do if s, ok := srcs[e.name]; ok do e.src = strings.clone(s)
		// the .PARAMs outside the subcircuits that a subcircuit uses (TI's UCC2893:
		// ".PARAM RLINEOV={(1E6*UCC2891)+…} UCC2891=0 …" after the .ENDS): copied into it
		// (the entry owns its text: a heap copy, the old one freed)
		if len(globals) > 0 do for &e in list[first:] do if e.subckt {
			if t := subckt_with_globals(e.text, globals[:]); t != e.text {
				delete(e.text)
				e.text = strings.clone(t)
			}
		}
		// what the file's subcircuits use is part of them, not a part of its own
		called := subckts_not_parts(list[first:], text, file)
		used := cards_used(list[first:])
		for &e in list[first:] {
			e.private = called[e.name] if e.subckt else file_key(e.file, e.name) in used
		}
		// nor are the models left in a chip's file, but one named as the file's part
		if origin == .Library && file_holds_a_chip(list[first:], text, file) {
			names := file_part_names(text, stem_name(file))
			prefix := lower(blocks_prefix(stem_name(file))) // (a block an import named after the file)
			for &e in list[first:] do if !e.subckt && !e.private {
				e.private = strings.has_prefix(e.name, prefix) || !names_one_part(part_name_key(e.name), names)
			}
		}
	}
	sub_at := make(map[string]int, 16, context.temp_allocator) // the line of each .subckt
	aliases := make([dynamic][2]string, context.temp_allocator) // PSpice's .ALIAS new old SUBCKT
	i := 0
	for i < len(lines) {
		l := strings.trim_space(lines[i])
		low := lower(l)
		if strings.has_prefix(low, ".param") && len(low) > 6 && (low[6] == ' ' || low[6] == '\t') {
			j := card_end(lines, i, proc(l: string) -> string {return strings.trim_space(l)})
			full := card_joined(lines[i:j])[6:]
			for a in param_assignments(full) {
				append(&globals, [2]string{
					strings.clone(a[0], context.temp_allocator), strings.clone(a[1], context.temp_allocator),
				})
			}
			i = j
			continue
		}
		if strings.has_prefix(low, ".alias") {
			f := strings.fields(l, context.temp_allocator)
			if len(f) >= 3 && (len(f) < 4 || strings.equal_fold(f[3], "subckt")) {
				append(&aliases, [2]string{f[1], f[2]})
			}
			i += 1
			continue
		}
		if strings.has_prefix(low, ".model") {
			card := strings.builder_make(context.temp_allocator)
			strings.write_string(&card, l)
			// its "+" lines (blank and comment lines between them are skipped, as SPICE reads them)
			j := card_end(lines, i, proc(l: string) -> string {return strings.trim_space(l)})
			for k in i + 1 ..< j {
				t := strings.trim_space(lines[k])
				if !strings.has_prefix(t, "+") do continue
				strings.write_byte(&card, '\n')
				// "+NK=0.7" as "+ NK=0.7": the parameter on its own
				strings.write_string(&card, "+ ")
				strings.write_string(&card, strings.trim_space(t[1:]))
			}
			full := strings.to_string(card)
			f := strings.fields(replace_parens(full), context.temp_allocator)
			if len(f) >= 3 {
				kind := upper(f[2])
				append(list, Lib_Entry{
					name = strings.clone(lower(f[1])), shown = strings.clone(f[1]), model_type = strings.clone(kind),
					text = strings.clone(full), origin = origin, file = strings.clone(file),
				})
			}
			i = j
			continue
		}
		if strings.has_prefix(low, ".subckt") {
			f := strings.fields(l, context.temp_allocator)
			b := strings.builder_make(context.temp_allocator)
			j := subckt_end(lines, i)
			for k in i ..= min(j, len(lines) - 1) {
				strings.write_string(&b, lines[k])
				strings.write_byte(&b, '\n')
			}
			if len(f) >= 2 {
				e := Lib_Entry{
					name = strings.clone(lower(f[1])), shown = strings.clone(f[1]), subckt = true,
					text = strings.clone(strings.trim_space(strings.to_string(b))), origin = origin,
					file = strings.clone(file),
				}
				subckt_info(&e, lines, i)
				append(list, e)
				sub_at[lower(f[1])] = i
			}
			i = j + 1
			continue
		}
		i += 1
	}
	// an alias: the same subcircuit under the other name (TI's ".ALIAS TLV2432A TLV2432 SUBCKT")
	for a in aliases {
		of := lower(a[1])
		at, has := sub_at[of]
		if !has do continue
		for e in list[first:] do if e.subckt && e.name == of {
			x := Lib_Entry{
				name = strings.clone(lower(a[0])), shown = strings.clone(a[0]), subckt = true,
				text = strings.clone(e.text), origin = origin, file = strings.clone(file),
			}
			subckt_info(&x, lines, at)
			append(list, x)
			break
		}
	}
}

lib_find :: proc(name: string) -> ^Lib_Entry {
	e := lib_find_index(name)
	entry_load(e)
	return e
}

// The entry without its cards read (a model's type, a subcircuit's ports, from the model index).
lib_find_index :: proc(name: string) -> ^Lib_Entry {
	n := lower(name)
	i, ok := lib_names[n]
	if !ok do return lib_find_block(n, "")
	if i >= len(model_lib) do return nil
	return &model_lib[i]
}

// A model or subcircuit by name: the schematic's directives and .include files, then the
// copies saved in the schematic (so a file simulates the same on every computer, whatever
// versions the libraries there have), then the libraries. sch_models lists the embedded
// copies after the rest. user: the file of the card that names it (Lib_Entry.file; "" for a
// part or a directive), whose building blocks it may be; no other card's name reaches them, nor
// a schematic's copy of one (entry_visible).
model_lookup :: proc(name: string, local: []Lib_Entry, user := "") -> ^Lib_Entry {
	n := lower(name)
	for &e in local do if e.name == n && !e.pinned && entry_visible(&e, user) do return &e
	if len(user) > 0 do if e := lib_find_block(n, user); e != nil do return e
	return lib_find(name)
}

// A part's model: by its name (model_lookup) when the part names no library (lib ""); else
// that library's: the schematic's copy of it (or an .include of that file), else the file
// here (lib_find_in). Nothing else of the name stands in for it: nil when neither has it.
model_find :: proc(name, lib: string, local: []Lib_Entry) -> ^Lib_Entry {
	if len(lib) == 0 do return model_lookup(name, local)
	n := lower(name)
	for &e in local {
		if e.name == n && (e.origin == .Embedded || e.origin == .Library) && base_name(e.file) == lib do return &e
	}
	return lib_find_in(n, lib)
}

// The library a part placed with this symbol's own value names (Comp.lib): for a symbol made
// by an import, the file it was made from (the one its description names: "… (Diodes_MOSFETs)"),
// else the first library with the model; "" for other symbols, whose value Vspice's models
// and the schematic's directives give.
symbol_lib :: proc(sym: ^Symbol) -> string {
	if sym == nil || !strings.has_suffix(sym.source, "imported.edn") do return ""
	f := strings.fields(sym.value, context.temp_allocator)
	if len(f) == 0 do return ""
	n := lower(f[0])
	first := ""
	for &e in model_lib do if e.name == n && e.origin == .Library {
		if strings.contains(sym.desc, tcat("(", stem_name(e.file), ")")) do return base_name(e.file)
		if len(first) == 0 do first = base_name(e.file)
	}
	return first
}

// The model a part's value names (its first word), from the library the part names.
comp_entry :: proc(c: ^Comp, local: []Lib_Entry) -> ^Lib_Entry {
	f := strings.fields(c.value, context.temp_allocator)
	if len(f) == 0 do return nil
	return model_find(f[0], c.lib, local)
}

// A name a card uses (card_refs, or a word of it) and the file of that card ("" for a part or
// a directive), to look it up from (model_lookup's user).
Card_Ref :: struct {
	name, user: string,
}

// The names a card's text uses, with user (its file) as where they are looked up from.
card_uses :: proc(queue: ^[dynamic]Card_Ref, text, user: string) {
	names := make([dynamic]string, context.temp_allocator)
	card_refs(&names, text)
	for n in names do append(queue, Card_Ref{n, user})
}

// The name as written in the card (models are stored lower case).
entry_display_name :: proc(e: ^Lib_Entry) -> string {
	if len(e.shown) > 0 do return e.shown
	name := card_name(e.text)
	return name if len(name) > 0 else e.name
}

// Where a part's model comes from, for the part editor; "" when there is no such model.
// differs: the library here has another version of it, which the copy in the schematic hides.
// user: as for model_lookup (a copy of a building block: the file it was copied from); lib:
// the library the part names (model_find).
model_source :: proc(name: string, local: []Lib_Entry, user := "", lib := "") -> (from: string, differs: bool) {
	e := model_find(name, lib, local) if len(lib) > 0 else model_lookup(name, local, user)
	if e == nil do return "", false
	if entry_is_sheet(e) do return tcat("the schematic ", e.schematic), false
	switch e.origin {
	case .Embedded:
		l := copy_in_library(name, e.file, e.pinned, e.file)
		return tcat("the copy saved in this schematic (", e.file, ")"), l != nil &&
			strings.trim_space(l.text) != strings.trim_space(e.text)
	case .Directive: return "a directive in this schematic", false
	case .Builtin: return "Vspice's built-in models", false
	case .Library:
	}
	return e.file, false
}

DEFAULT_MODEL_CARDS := [?][2]string {
	{"d", ".model D D"},
	{"dz", ".model DZ D(BV=5.1 IBV=1m RS=2)"},
	{"ds", ".model DS D(IS=1u RS=0.05 N=1.05 CJO=100p BV=40 IBV=1m)"},
	{"led", ".model LED D(IS=1e-22 N=1.5 RS=2 BV=5 IBV=10u)"},
	{"npn", ".model NPN NPN"},
	{"pnp", ".model PNP PNP"},
	{"nmos", ".model NMOS NMOS(LEVEL=1 VTO=1 KP=20m)"},
	{"pmos", ".model PMOS PMOS(LEVEL=1 VTO=-1 KP=20m)"},
	{"njf", ".model NJF NJF(VTO=-2 BETA=1m LAMBDA=1m)"},
	{"pjf", ".model PJF PJF(VTO=-2 BETA=1m LAMBDA=1m)"}, // VTO negative for both JFETs (SPICE turns it for a P channel)
	{"sw", ".model SW SW(RON=1 ROFF=1Meg VT=0.5 VH=0)"},
}

// The .model and .subckt cards of a schematic's directives and of the files its .include /
// .lib directives name (relative paths from base_dir). Temporary.
sch_models :: proc(s: ^Schematic, sim: ^Simulator_Def, base_dir: string) -> []Lib_Entry {
	out := make([dynamic]Lib_Entry, context.temp_allocator)
	sheet_entries(s, sim, base_dir, &out)
	context.allocator = context.temp_allocator
	lines := make([dynamic]string)
	for t in s.texts {
		if !t.directive do continue
		body := t.text
		if sim != nil {
			b, ok := directive_for(t.text, sim)
			if !ok do continue
			body = b
		}
		parse_lib_into(&out, body, .Directive)
		append(&lines, ..split_lines(body))
	}
	for f in included_files(lines[:], base_dir) do parse_lib_into(&out, f.text, .Library, f.path)
	embedded_entries(s, &out)
	return out[:]
}

// The assignments of a .PARAM line, after ".PARAM": "A=1 B = {2*A} C={x y}" as
// {"A","1"} {"B","{2*A}"} {"C","{x y}"}; a value in braces may hold spaces.
param_assignments :: proc(text: string) -> [][2]string {
	out := make([dynamic][2]string, context.temp_allocator)
	t := text
	i := 0
	for i < len(t) {
		for i < len(t) && (t[i] == ' ' || t[i] == '\t' || t[i] == ',') do i += 1
		s := i
		for i < len(t) && is_ident_char(t[i]) do i += 1
		name := t[s:i]
		for i < len(t) && (t[i] == ' ' || t[i] == '\t') do i += 1
		if len(name) == 0 || i >= len(t) || t[i] != '=' do break
		i += 1
		for i < len(t) && (t[i] == ' ' || t[i] == '\t') do i += 1
		v := i
		if i < len(t) && t[i] == '{' {
			i = group_end(t, i)
		} else {
			for i < len(t) && t[i] != ' ' && t[i] != '\t' do i += 1
		}
		append(&out, [2]string{name, t[v:i]})
	}
	return out[:]
}

// A subcircuit's text with the global .PARAMs it uses (and those these use) after its .SUBCKT
// line and its "+" lines, one per line, each after those it uses; none it defines itself.
@(private = "file")
subckt_with_globals :: proc(text: string, globals: [][2]string) -> string {
	idents :: proc(s: string, into: ^map[string]bool) {
		i := 0
		for i < len(s) {
			if !is_ident_start(s[i]) || (i > 0 && (is_ident_char(s[i - 1]) || s[i - 1] == '.')) {i += 1; continue}
			j := i
			for j < len(s) && is_ident_char(s[j]) do j += 1
			into[lower(s[i:j])] = true
			i = j
		}
	}
	index := make(map[string]int, len(globals), context.temp_allocator)
	for g, k in globals do index[lower(g[0])] = k
	used := make(map[string]bool, 64, context.temp_allocator)
	// only what is in braces or a parameter's value can name a parameter
	low := lower(text)
	for k := 0; k < len(low); k += 1 {
		if low[k] != '{' do continue
		e := strings.index_byte(low[k:], '}')
		if e < 0 do break
		idents(low[k + 1:k + e], &used)
		k += e
	}
	// its own: parameters of its .SUBCKT line and its .PARAMs
	own := make(map[string]bool, 16, context.temp_allocator)
	lines := split_lines(text)
	hdr := 1
	for hdr < len(lines) && strings.has_prefix(strings.trim_space(lines[hdr]), "+") do hdr += 1
	head := strings.join(lines[:hdr], " ", context.temp_allocator)
	for n in assigned_names(head) do own[n] = true
	for l in lines {
		t := strings.trim_space(l)
		if len(t) > 7 && strings.equal_fold(t[:7], ".param ") {
			for a in param_assignments(t[7:]) do own[lower(a[0])] = true
		}
	}
	// those it needs, each after those it uses
	order := make([dynamic]int, context.temp_allocator)
	state := make(map[int]u8, 16, context.temp_allocator) // 1 visiting, 2 done
	visit :: proc(
		k: int, globals: [][2]string, index: map[string]int, own: map[string]bool, state: ^map[int]u8,
		order: ^[dynamic]int, idents: proc(s: string, into: ^map[string]bool),
	) {
		if state[k] != 0 do return
		state[k] = 1
		deps := make(map[string]bool, 8, context.temp_allocator)
		idents(lower(globals[k][1]), &deps)
		for d in deps {
			if j, ok := index[d]; ok && !own[d] && j != k do visit(j, globals, index, own, state, order, idents)
		}
		state[k] = 2
		append(order, k)
	}
	for u in used do if k, ok := index[u]; ok && !own[u] do visit(k, globals, index, own, &state, &order, idents)
	if len(order) == 0 do return text
	b := strings.builder_make(context.temp_allocator)
	for l in lines[:hdr] {strings.write_string(&b, l); strings.write_byte(&b, '\n')}
	for k in order do fmt.sbprintf(&b, ".PARAM %s=%s\n", globals[k][0], globals[k][1])
	strings.write_string(&b, strings.join(lines[hdr:], "\n", context.temp_allocator))
	return strings.to_string(b)
}

// The subcircuits (lower case) a subcircuit's X lines call.
subckt_calls :: proc(e: ^Lib_Entry) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for l in spice_cards(e.text) {
		if l[0] != 'x' && l[0] != 'X' do continue
		last := x_line_subckt(l)
		if len(last) > 0 && lower(last) != e.name do append(&out, strings.clone(lower(last), context.temp_allocator))
	}
	return out[:]
}

// The subcircuits (lower case) that another subcircuit of the file calls: building blocks of
// a bigger model, not parts of their own. When every one is called (they call each other),
// none is left out.
subckts_called :: proc(entries: []Lib_Entry) -> map[string]bool {
	called := make(map[string]bool, context.temp_allocator)
	n := 0
	for &e in entries {
		if !e.subckt do continue
		n += 1
		for k in subckt_calls(&e) do called[k] = true
	}
	m := 0
	for &e in entries do if e.subckt && called[e.name] do m += 1
	if m == n do clear(&called)
	return called
}

// A part name as compared with others: lower case, letters and digits only ("TPS7B8733-Q1",
// "tps7b8733q1").
part_name_key :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in transmute([]u8)s {
		if is_ident_char(c) && c != '_' do strings.write_byte(&b, c | 0x20 if c >= 'A' && c <= 'Z' else c)
	}
	return strings.to_string(b)
}

// The part names a vendor's file gives (as part_name_key): its own name, and its "* Part:
// OPA858" line's when it has one and is named after a part (a file of several parts, each with
// its line, names none: TI's Operational Amplifiers.lib; nor one named for a kind of parts:
// Difference Amplifiers.lib's one line names the last of its 20 parts).
file_part_names :: proc(text, stem: string) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	headers := make([dynamic]string, context.temp_allocator)
	append(&names, part_name_key(stem))
	for raw in split_lines(text) {
		l := strings.trim_space(raw)
		if len(l) == 0 || l[0] != '*' do continue
		l = lower(strings.trim_space(strings.trim_left(l, "*")))
		if !strings.has_prefix(l, "part") do continue
		rest := strings.trim_space(strings.trim_prefix(strings.trim_space(l[4:]), "number"))
		if !strings.has_prefix(rest, ":") do continue
		if f := strings.fields(rest[1:], context.temp_allocator); len(f) > 0 && len(part_name_key(f[0])) > 0 {
			add_unique(&headers, part_name_key(f[0]))
		}
	}
	if len(headers) == 1 && strings.contains_any(stem, "0123456789") do append(&names, headers[0])
	return names[:]
}

// Whether a file's names (file_part_names) say that it is one part's: a "* Part:" line of its own.
one_part_file :: proc(names: []string) -> bool {return len(names) == 2}

// Whether a name (part_name_key) is of the part of one of the names: one holds the other, or they
// start alike, with a digit in it (TI's OPA205 in OPAx205.lib of "* Part: OPA2205", LMP771x in
// LMP7716.lib, LM74703 in lm74703-q1_trans.lib).
names_one_part :: proc(n: string, names: []string) -> bool {
	SAME :: 4 // characters at least
	DIGITS :: "0123456789"
	for p in names {
		if len(n) < SAME || len(p) < SAME do continue
		if strings.contains_any(n, DIGITS) && strings.contains(p, n) do return true
		if strings.contains_any(p, DIGITS) && strings.contains(n, p) do return true
		k := 0
		for k < min(len(n), len(p)) && n[k] == p[k] do k += 1
		if k >= SAME && strings.contains_any(n[:k], DIGITS) do return true
	}
	return false
}

// Whether a subcircuit is of a single diode's or transistor's size: a device in it, few ports.
device_sized :: proc(e: ^Lib_Entry) -> bool {return len(e.dev) > 0 && len(e.ports) <= 4}

// Whether a file (its entries, what its subcircuits use marked private) is a chip's: a vendor's
// file of one part, or one with a chip named as the file. A file of parts, or of models alone, is
// not.
file_holds_a_chip :: proc(entries: []Lib_Entry, text, file: string) -> bool {
	names := file_part_names(text, stem_name(file))
	subckts := false
	for &e in entries do if e.subckt {
		subckts = true
		if !e.private && !device_sized(&e) && names_one_part(part_name_key(e.name), names) do return true
	}
	return subckts && one_part_file(names)
}

// Whether the subcircuits calling a part, each so many times (one count each), are the vendor's
// test benches: each calls it more than once, one per case (TI's TMUX7219TESTBENCH_RON), where
// a bigger part built on it calls it once (TI's TPS61020 on its TPS6102X).
test_benches_only :: proc(calls_per_caller: []int) -> bool {
	for n in calls_per_caller do if n < 2 do return false
	return len(calls_per_caller) > 0
}

// The subcircuits (lower case) of a file that are no parts of their own: those another one
// calls (subckts_called), and the blocks a vendor's one-part file has and its part does not
// use. TI's OPA858.lib holds the OPA858 and blocks its earlier versions used (HPA_COMP_IDEAL,
// called from lines now commented out); TPS40345_TRANS.lib a COMPARATOR nothing calls. Nothing
// calls them, so by calls alone they are parts. The file's main part settles it: a subcircuit
// named as the file (or as its "* Part: OPA858" header line, or starting with that name: TI's
// TPS40345_TRANS) that is built from the file's subcircuits, or encrypted (its calls unread).
// With one, the file is that part's: its other subcircuits nothing calls are blocks, but those
// named after it with its pins (variants: JFE150_STRONG, LM25069-1_RESTART; not
// LMH5485_SEP_SWITCHES_HT1, a 5-pin block of the 8-pin LMH5485_SEP). A part of the vendor's
// test board that came with it (TPS12000-Q1_TRANS.lib's BSZ110N08NS5 MOSFET) goes too: it
// belongs to its own maker's file. A file of parts (TI's Comparators.lib,
// its parts built of no blocks; Diodes' tables) has no main part and keeps them all. Without a
// named one, a part built from most of the file's subcircuits, which no other part uses,
// is the main one (TI's LM5145-Q1_TRANS.lib and its LM3414Q1). Vspice's own names for blocks
// ("<file>__…", blocks_renamed) are blocks too.
subckts_not_parts :: proc(entries: []Lib_Entry, text, file: string) -> map[string]bool {
	out := subckts_called(entries)
	if len(file) == 0 do return out
	stem := stem_name(file)
	prefix := lower(blocks_prefix(stem))
	norm :: part_name_key
	names := make([dynamic]string, context.temp_allocator)
	append(&names, ..file_part_names(text, stem))
	named :: proc(n: string, names: []string, exact: bool) -> bool {
		for p in names {
			if n == p do return true
			if exact do continue
			// a name starting with another: of 4 characters at least (not TI.lib's "ti"), or
			// with a part number but its last character (TI's TPS1685_TRANS in TPS16850_TRANS.lib)
			if len(p) >= 4 && strings.has_prefix(n, p) do return true
			if len(p) >= 6 && strings.contains_any(p, "0123456789") && strings.has_prefix(n, p[:len(p) - 1]) {
				return true
			}
		}
		return false
	}
	in_file := make(map[string]^Lib_Entry, 64, context.temp_allocator)
	for &e in entries do if e.subckt do in_file[e.name] = &e
	roots := make([dynamic]^Lib_Entry, context.temp_allocator)
	for &e in entries do if e.subckt && !out[e.name] do append(&roots, &e)
	// Vspice's names for blocks
	for e in roots do if strings.has_prefix(e.name, prefix) do out[e.name] = true
	// the subcircuits each root is built from (its calls, theirs …)
	tree :: proc(e: ^Lib_Entry, in_file: map[string]^Lib_Entry) -> map[string]bool {
		seen := make(map[string]bool, 16, context.temp_allocator)
		todo := make([dynamic]string, context.temp_allocator)
		append(&todo, ..subckt_calls(e))
		for len(todo) > 0 {
			k := pop(&todo)
			c, ok := in_file[k]
			if seen[k] || !ok do continue
			seen[k] = true
			append(&todo, ..subckt_calls(c))
		}
		return seen
	}
	encrypted :: proc(e: ^Lib_Entry) -> bool {return strings.contains(lower(e.text), "cdnenc")}
	// named exactly so (and a part even when called, by the vendor's test benches:
	// test_benches_only), else starting with the name (TI's UCC28C42_START and _STEADY)
	mains := make([dynamic]^Lib_Entry, context.temp_allocator)
	for &e in entries do if e.subckt && named(norm(e.name), names[:], true) && !strings.has_prefix(e.name, prefix) {
		if !(encrypted(&e) || len(tree(&e, in_file)) > 0) do continue
		if out[e.name] {
			counts := make([dynamic]int, context.temp_allocator)
			for &c in entries do if c.subckt {
				n := 0
				for k in subckt_calls(&c) do if k == e.name do n += 1
				if n > 0 do append(&counts, n)
			}
			if !test_benches_only(counts[:]) do continue
		}
		append(&mains, &e)
	}
	if len(mains) == 0 {
		// those with the pins of the biggest (not LMH5485_SEP_SWITCHES_HT1 of LMH5485_SEP_HT1)
		for e in roots {
			if out[e.name] || !named(norm(e.name), names[:], false) do continue
			if encrypted(e) || len(tree(e, in_file)) > 0 do append(&mains, e)
		}
		big := 0
		for m, i in mains do if len(tree(m, in_file)) > len(tree(mains[big], in_file)) do big = i
		if len(mains) > 0 {
			pins := len(mains[big].ports)
			#reverse for m, i in mains do if len(m.ports) != pins do ordered_remove(&mains, i)
		}
	}
	for m in mains do if out[m.name] {
		out[m.name] = false
		append(&roots, m)
	}
	if len(mains) == 0 {
		// one part built from most of the file, whose blocks no other part uses
		big: ^Lib_Entry
		n_big := 0
		for e in roots {
			t := tree(e, in_file)
			if !out[e.name] && len(t) > 0 && 2 * len(t) >= len(in_file) - 1 {
				n_big += 1
				big = e
			}
		}
		if n_big == 1 {
			bt := tree(big, in_file)
			shared := false
			for e in roots do if e != big && !out[e.name] {
				for k in tree(e, in_file) do if bt[k] do shared = true
			}
			if !shared do append(&mains, big)
		}
	}
	if len(mains) == 0 {
		// one part's file without the part (TI's amc3311.lib: its diodes' and switches' blocks
		// alone): all blocks, but a lone one that may be the part under another name
		if !one_part_file(names[:]) do return out
		left := 0
		for e in roots do if !out[e.name] {
			if names_one_part(norm(e.name), names[:]) do return out
			left += 1
		}
		for e in roots do if left > 1 || device_sized(e) do out[e.name] = true
		return out
	}
	// the others are blocks, but a variant of a main part: named after it, with its pins (and
	// not using it: a test bench)
	for m in mains do append(&names, norm(m.name))
	for e in roots {
		if out[e.name] || slice.contains(mains[:], e) do continue
		variant := false
		if named(norm(e.name), names[:], false) {
			t := tree(e, in_file)
			for m in mains do if len(m.ports) == len(e.ports) && !t[m.name] do variant = true
		}
		if !variant do out[e.name] = true
	}
	return out
}
