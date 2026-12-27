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
import "core:log"
import os "core:os"
import "core:slice"
import "core:strings"

// Importing a model file: it is copied into the data folder's models/ and every subcircuit
// in it gets a symbol (a transistor or diode symbol when the device is recognised, an op-amp
// triangle for an op-amp, else a box with one pin per port).

Import_Result :: struct {
	file:    string, // where the library was copied to
	symbols: [dynamic]string, // names of the symbols made
	models:   [dynamic]string, // .model names
	message:  string,
	repaired: int, // repairs made to the copy (model_repair)
	renamed:  int, // building blocks named after the file (blocks_renamed)
	prefix:   string, // their names' start, "<stem>__"
	module:   string, // a Lua module copied in: the name blocks require it by
	// its parts whose names Vspice's models or another library have too, "BSS84 (built-in)":
	// both are kept, a part takes the one picked (Comp.lib)
	clashes:  [dynamic]string,
	state:    Parts_State, // how sure its parts are, for the caller to say
}

// The names of an import's parts (entries, of the file dst) that another library or Vspice's
// own models have too, each with where the other is.
@(private = "file")
import_clashes :: proc(entries: []Lib_Entry, dst: string) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	for &e in entries {
		if e.private do continue
		o := lib_find_index(e.name)
		if o == nil || (o.origin == .Library && base_name(o.file) == base_name(dst)) do continue
		append(&out, tcat(entry_display_name(&e), " (", "built-in" if o.origin == .Builtin else base_name(o.file), ")"))
	}
	return out
}

// The clashes as the import's message says them ("" for none).
import_clashes_text :: proc(res: ^Import_Result) -> string {
	if len(res.clashes) == 0 do return ""
	return tcat(
		"also in another library: ", strings.join(res.clashes[:], ", ", context.temp_allocator),
		" – both are kept; a part uses the one picked in Choose model… (the file column)",
	)
}

// Where an import puts its copy: models/<name>.lib ("DMT10H003SPSWQ.spice.txt" → DMT10H003SPSWQ.lib);
// a device's file, models/<name>.va or .lua.
import_dest :: proc(src: string) -> string {
	if k := device_kind_of_file(src); k != nil {
		return path_join(user_models_dir(), tcat(stem_name(src), ".", k.exts[0]))
	}
	// without its model-file extensions: "Zener Diodes.spice.txt" is "Zener Diodes.lib", and
	// a dot in the name stays ("Schottky (Less than .5A).spice.txt")
	stem := base_name(src)
	for {
		dot := strings.last_index_byte(stem, '.')
		if dot <= 0 do break
		known := false
		for x in MODEL_EXTS do if strings.equal_fold(stem[dot + 1:], x) do known = true
		if !known do break
		stem = stem[:dot]
	}
	return path_join(user_models_dir(), tcat(stem, ".lib"))
}

// Why a model file is no SPICE text at all ("" when it is): an encrypted library
// ("<Encrypted Library>" and binary after it), or any other binary file.
unreadable_library :: proc(text: string) -> string {
	if strings.has_prefix(text, "<Encrypted Library>") {
		return " is an encrypted library (\"<Encrypted Library>\"): no simulator here can read it"
	}
	// a text file has no NUL and few control bytes in its first few kB
	odd := 0
	n := min(len(text), 4096)
	for i in 0 ..< n {
		c := text[i]
		if c == 0 do return " is a binary file, not SPICE text"
		if c < 32 && c != '\n' && c != '\r' && c != '\t' && c != 0x0c && c != 0x1a do odd += 1
	}
	if n > 0 && odd * 20 > n do return " is a binary file, not SPICE text"
	return ""
}

// A file whose lines end in CR alone (classic Mac, TI's CSD17308Q3.lib: "\r\r"), with LF ends:
// no simulator reads it as more than one line.
cr_only_lines :: proc(text: string) -> string {
	if strings.index_byte(text, '\n') >= 0 || strings.index_byte(text, '\r') < 0 do return text
	out, _ := strings.replace_all(text, "\r", "\n", context.temp_allocator)
	return out
}

// The symbols of several imports, written at once (import_batch_write).
Import_Batch :: struct {
	names, texts: [dynamic]string, // heap
}

// What an import of many files does with a file that has faults Vspice can repair.
Faults_Choice :: enum u8 {Leave_Out, Repair, As_Is}

// One file of many: checked as an import of it alone is, then imported into the batch. why:
// the reason it was left out ("" when imported).
import_one_of_many :: proc(
	file: string, faults: Faults_Choice, batch: ^Import_Batch,
) -> (res: Import_Result, why: string) {
	text, ok := read_text(file, context.temp_allocator)
	switch {
	case !ok: return res, "cannot read it"
	case len(unreadable_library(text)) > 0: return res, strings.trim_left(unreadable_library(text), " ")
	case !device_file(file, text) && is_circuit_netlist(cr_only_lines(text)):
		return res, "a circuit, not a model library"
	}
	if faults == .Leave_Out && !device_file(file, text) {
		if _, rep := model_repair(cr_only_lines(text), import_dest(file)); len(rep.fixes) > 0 {
			return res, fmt.tprintf("%d fault(s) Vspice can repair", len(rep.fixes))
		}
	}
	imported: bool
	res, imported = import_model_file(file, faults == .Repair, batch)
	if !imported do return res, res.message
	return res, ""
}

// The symbols of a batch into symbols/imported.edn: "" when written, else why not.
import_batch_write :: proc(b: ^Import_Batch) -> string {
	if len(b.names) == 0 do return ""
	// a name imported twice: the last one
	last := make(map[string]int, len(b.names), context.temp_allocator)
	for n, i in b.names do last[n] = i
	texts := make([dynamic]string, context.temp_allocator)
	for n, i in b.names do if last[n] == i && len(b.texts[i]) > 0 do append(&texts, b.texts[i])
	return imported_symbols_put(b.names[:], texts[:])
}

// A model file's text as its import writes it, with the building blocks of its parts under names of
// the file's own (block_names.odin), and its entries, private as the rules and the user say.
@(private = "file")
import_entries :: proc(
	text, src: string,
) -> (entries: [dynamic]Lib_Entry, out: string, renamed: int, prefix: string) {
	dst := import_dest(src)
	out, renamed, prefix = blocks_renamed_as(text, strings.trim_suffix(base_name(dst), ".lib"))
	context.allocator = context.temp_allocator
	entries = make([dynamic]Lib_Entry)
	parse_lib_into(&entries, out, .Library, dst)
	for &e in entries do entry_choose(&e)
	return
}

@(private = "file")
entry_pointers :: proc(entries: []Lib_Entry) -> []^Lib_Entry {
	out := make([]^Lib_Entry, len(entries), context.temp_allocator)
	for &e, i in entries do out[i] = &e
	return out
}

// A SPICE model file as an import would have it, nothing written: for the user to say which of its
// entries are parts. false for a device's file and one that cannot be imported.
import_preview :: proc(src: string, repair: bool) -> (f: Parts_File, ok: bool) {
	text := read_text(src, context.temp_allocator) or_return
	text = cr_only_lines(text)
	if len(unreadable_library(text)) > 0 || device_file(src, text) do return
	if repair do text, _ = model_repair(text, import_dest(src))
	entries, out, _, _ := import_entries(text, src)
	if len(entries) == 0 do return
	f.path = import_dest(src)
	f.entries = make([dynamic]^Lib_Entry, context.temp_allocator)
	append(&f.entries, ..entry_pointers(entries[:]))
	f.state = file_parts_state(f.entries[:], f.path, out)
	return f, true
}

// Copies a SPICE model file into the models folder and makes a symbol for every
// subcircuit in it. The symbols go into symbols/imported.edn.
// repair: the copy gets model_repair's repairs (the file itself is not changed).
// batch: the symbols are collected there instead of written (several imports, one write:
// import_batch_write).
import_model_file :: proc(src: string, repair := false, batch: ^Import_Batch = nil) -> (res: Import_Result, ok: bool) {
	res.symbols = make([dynamic]string, context.temp_allocator)
	res.models = make([dynamic]string, context.temp_allocator)
	text, rok := read_text(src, context.temp_allocator)
	if !rok {
		res.message = tcat("cannot read ", src)
		return res, false
	}
	if why := unreadable_library(text); len(why) > 0 {
		res.message = tcat(base_name(src), why)
		return res, false
	}
	text = cr_only_lines(text)
	if lua_module_file(src, text) do return import_lua_module(src, text)
	if k := device_kind_of_text(text); k != nil do return import_device_text(src, text, k, batch)
	if repair {
		fixed, rep := model_repair(text, import_dest(src))
		if len(rep.fixes) > 0 {
			text = tcat(repair_header(&rep, src), fixed)
			res.repaired = len(rep.fixes)
		}
	}
	// the building blocks of its parts under names of the file's own (block_names.odin)
	entries: [dynamic]Lib_Entry
	entries, text, res.renamed, res.prefix = import_entries(text, src)
	if len(entries) == 0 {
		res.message = tcat(base_name(src), " has no .model or .subckt")
		return res, false
	}
	// a file Vspice copied before keeps its first line
	head, _, _ := strings.partition(text, "\n")
	if !strings.contains(head, VSPICE_REPO) do text = tcat(generated_line("*", from = base_name(src)), text)
	os.make_directory_all(user_models_dir())
	dst := import_dest(src)
	if !write_text(dst, text) {
		res.message = tcat("cannot write ", dst)
		return res, false
	}
	res.file = dst
	res.clashes = import_clashes(entries[:], dst)
	res.state = file_parts_state(entry_pointers(entries[:]), dst, text)
	if !import_symbols(&res, entries[:], dst, batch) do return res, false
	log.infof("imported %s: %d subcircuit(s), %d model(s)", src, len(res.symbols), len(res.models))
	return res, true
}

// The symbols of an imported file's subcircuits or Verilog-A modules (entries), into
// symbols/imported.edn or the batch; res gets their names and the file's models.
@(private = "file")
import_symbols :: proc(
	res: ^Import_Result, entries: []Lib_Entry, dst: string, batch: ^Import_Batch,
) -> bool {
	stem := stem_name(dst)
	// symbols for the subcircuits, except the building blocks of other parts (Lib_Entry.private:
	// the stages of a vendor op-amp model, and the blocks a vendor's file has and its part does
	// not use), helpers named "$…" and encrypted ones; symbols an earlier import made for those
	// are removed
	sym_texts := make([dynamic]string, context.temp_allocator)
	helpers := make([dynamic]string, context.temp_allocator)
	made := make([dynamic]string, context.temp_allocator)
	for &e in entries {
		if !entry_has_ports(&e) {
			if !e.private do append(&res.models, entry_display_name(&e))
			continue
		}
		name := entry_display_name(&e)
		// a device named as one of Vspice's own symbols (a Verilog-A "opamp"): the symbol
		// "<name>_va" (_lua), which does not replace Vspice's; its parts' value is still the device
		value := ""
		if k := device_kind_of_entry(&e); k != nil {
			if b := symbol_find_index(name); b != nil && symbol_is_builtin(b) {
				value = name
				name = tcat(name, "_", k.exts[0])
			}
		}
		// no tile either for a helper named "$$arbsourceARB1" (LTspice's, its calls commented
		// out) or an encrypted subcircuit (only PSpice reads it: Diodes' AL5814, BEHAV_* …)
		if entry_hidden(&e) do continue // (a symbol it has stays, not offered: symbol_hidden)
		if e.private || strings.has_prefix(e.name, "$") || strings.contains(lower(e.text), "cdnenc") {
			// a symbol of its name taken out only when an import of this file made it: another
			// library's part may have the name (CSD17559Q5's part CGS, a building block elsewhere)
			if old := symbol_find_index(name); old != nil && strings.has_suffix(old.desc, tcat("(", stem, ")")) {
				append(&helpers, name)
			}
			continue
		}
		append(&res.symbols, name)
		// imported before (and perhaps redrawn in the symbol editor): kept while its pins
		// still fit the subcircuit's ports
		if old := symbol_find(name); old != nil && strings.has_suffix(old.source, "imported.edn") {
			if sym := th_symbol_repinned(old, e.ports); len(sym) > 0 {
				append(&sym_texts, sym)
				append(&made, name)
				continue
			}
			c := Comp{value = name}
			if _, err := subckt_pin_map(&e, old, &c); len(err) == 0 && !untouched_box(&e, old, name, stem) do continue
		}
		append(&sym_texts, auto_symbol(&e, name, stem, value = value))
		append(&made, name)
	}
	// a subcircuit an earlier import of this file had and the file no longer has (a datasheet
	// model made again without its self-heating <name>_TH): its symbol taken out too, else a
	// part of it is placed and finds no subcircuit
	in_file := make(map[string]bool, context.temp_allocator)
	for &e in entries do if entry_has_ports(&e) do in_file[lower(entry_display_name(&e))] = true
	for &sy in symbols {
		if in_file[lower(sy.name)] || sy.category != "Imported" || !strings.has_suffix(sy.desc, tcat("(", stem, ")")) {
			continue
		}
		if !slice.contains(helpers[:], sy.name) do append(&helpers, sy.name)
	}
	if batch != nil {
		for n in made do append(&batch.names, strings.clone(n))
		for t in sym_texts do append(&batch.texts, strings.clone(t))
		for h in helpers {
			append(&batch.names, strings.clone(h))
			append(&batch.texts, "") // named without a text: taken out of the file
		}
	} else if len(sym_texts) > 0 || len(helpers) > 0 {
		names := make([dynamic]string, context.temp_allocator)
		append(&names, ..made[:])
		append(&names, ..helpers[:]) // named without a text: taken out of the file
		if e := imported_symbols_put(names[:], sym_texts[:]); len(e) > 0 {
			res.message = e
			return false
		}
	}
	return true
}

// A device's file (a Verilog-A file, a Lua block) checked as its import checks it, for the
// import and vspice --check-model: the text to copy (a Verilog-A file with the files it
// includes copied in), its modules or blocks (temporary), or why it cannot be imported. A Lua
// block is trusted, as the import puts it in the user's models folder (all of Lua with
// :lua-full-access); trust is written out only with a netlist, so a check alone keeps none.
device_file_check :: proc(
	src, text: string, kind: ^Device_File_Kind,
) -> (full: string, entries: []Lib_Entry, message: string) {
	full = text
	if kind.type == VA_TYPE {
		missing: []string
		full, missing = va_inline_includes(text, dir_of(src))
		if len(missing) > 0 {
			return full, nil, fmt.tprintf(
				"%s includes %s, not found beside it: put the file(s) there and import again", base_name(src),
				strings.join(missing, ", ", context.temp_allocator),
			)
		}
	} else if kind.type == LUA_TYPE {
		lua_trust(text)
		if ch := lua_check(text, base_name(src)); len(ch.err) > 0 {
			// the plugin's messages start with the file's name
			return full, nil, ch.err if strings.has_prefix(ch.err, base_name(src)) else
				tcat(base_name(src), ": ", ch.err)
		}
	}
	list := make([dynamic]Lib_Entry, context.temp_allocator)
	{
		context.allocator = context.temp_allocator
		kind.parse_into(&list, full, .Library, src)
	}
	if len(list) == 0 do return full, nil, tcat(base_name(src), " has no ", kind.noun)
	return full, list[:], ""
}

// A file's text copied into the models folder as dst, with Vspice's generated line on top
// (comment: how the file's language starts one): the text written, or why not. A file
// already there (a Lua block saved in the editor) stays as the user wrote it.
models_copy :: proc(src, dst, text, comment: string) -> (written, err: string) {
	if abs_path(dst) == abs_path(src) do return text, ""
	written = text
	head, _, _ := strings.partition(text, "\n")
	if !strings.contains(head, VSPICE_REPO) do written = tcat(generated_line(comment, from = base_name(src)), text)
	os.make_directory_all(user_models_dir())
	if !write_text(dst, written) do return written, tcat("cannot write ", dst)
	return written, ""
}

// A device's file imported (a Verilog-A file, a Lua block): copied into models/ (a Verilog-A
// file with the files it includes copied in: the copy stands alone, as VACASK loads it from
// the netlist), and a symbol for each module or block.
@(private = "file")
import_device_text :: proc(
	src, text: string, kind: ^Device_File_Kind, batch: ^Import_Batch,
) -> (res: Import_Result, ok: bool) {
	res.symbols = make([dynamic]string, context.temp_allocator)
	res.models = make([dynamic]string, context.temp_allocator)
	comment := kind.comment
	full, entries, why := device_file_check(src, text, kind)
	if len(why) > 0 {
		res.message = why
		return res, false
	}
	dst := import_dest(src)
	if full, why = models_copy(src, dst, full, comment); len(why) > 0 {
		res.message = why
		return res, false
	}
	res.file = dst
	if !import_symbols(&res, entries, dst, batch) do return res, false
	log.infof("imported %s: %d %s(s)", src, len(res.symbols), kind.noun)
	return res, true
}

// Whether a symbol is the plain box an earlier import made, never edited: the box this import
// would make with the same pin names is the same. Such a box gives way to a better symbol
// (pins Vspice can now name: a diode, a transistor).
@(private = "file")
untouched_box :: proc(e: ^Lib_Entry, old: ^Symbol, name, stem: string) -> bool {
	if len(old.like) > 0 || len(old.pins) != len(e.ports) do return false
	tmp := e^
	pins := make([]string, len(old.pins), context.temp_allocator)
	for p, k in old.pins do pins[k] = p.name
	tmp.pins = pins
	// the box as an import made it then (a device symbol Vspice has now, the JFET's, aside)
	box := auto_symbol(&tmp, name, stem, box_only = true)
	v, err := edn_parse(box)
	if len(err) > 0 do return false
	same := lower(edn_to_string(v, context.temp_allocator)) == lower(old.edn) // pin labels keep their case
	if !same do return false
	// and a better one is now made (a device's, a self-heating one's, an op-amp's)
	better := auto_symbol(e, name, stem)
	return strings.contains(better, ":like") || strings.contains(better, "self-heating") ||
		strings.contains(better, "op-amp subcircuit") || strings.contains(better, "comparator subcircuit")
}

// The EDN of a symbol for a subcircuit.
// box_only: the box, whatever device the subcircuit is (untouched_box).
// value: the part's value when it is not the symbol's name (a module named as a built-in symbol).
auto_symbol :: proc(e: ^Lib_Entry, name, file: string, box_only := false, value := "") -> string {
	// a known device with matching terminal names: that device's symbol
	roles := make([dynamic]string, context.temp_allocator)
	for p in e.pins do append(&roles, pin_role(p))
	has :: proc(roles: []string, want: ..string) -> bool {
		for w in want {
			found := false
			for r in roles do if r == w do found = true
			if !found do return false
		}
		return true
	}
	// a self-heating device (Vspice's <name>_TH): its own symbol, with the thermal pins
	if !box_only do if t := th_symbol(name, file, e.dev, roles[:]); len(t) > 0 do return t
	like, what := "", ""
	switch e.dev {
	case "NMOS", "PMOS":
		if len(e.ports) == 3 && has(roles[:], "d", "g", "s") do like = lower(e.dev)
		what = "N-channel MOSFET" if e.dev == "NMOS" else "P-channel MOSFET"
	case "NPN", "PNP":
		if len(e.ports) == 3 && has(roles[:], "c", "b", "e") do like = lower(e.dev)
		what = tcat(e.dev, " transistor")
	case "NJF", "PJF":
		if len(e.ports) == 3 && has(roles[:], "d", "g", "s") && symbol_find(lower(e.dev)) != nil do like = lower(e.dev)
		what = "JFET"
	case "D":
		if len(e.ports) == 2 && has(roles[:], "a", "k") do like = "diode"
		what = "diode"
	}
	if len(like) > 0 && symbol_find(like) == nil do like = ""
	if box_only do like = ""
	// an op-amp's terminals: an op-amp, also when it is made of transistors
	if len(like) == 0 && !box_only {
		if t, ok := opamp_symbol(e, name, file, value); ok do return t
	}
	desc := fmt.tprintf(
		"%s – %s %s (%s)", name, what if len(what) > 0 else fmt.tprintf("%d-pin", len(e.ports)), entry_noun(e), file,
	)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " {:name ")
	edn_quote(&b, name)
	if len(like) > 0 {
		strings.write_string(&b, " :like ")
		edn_quote(&b, like)
		strings.write_string(&b, " :desc ")
		edn_quote(&b, desc)
		strings.write_string(&b, " :category \"Imported\" :value ")
		edn_quote(&b, value if len(value) > 0 else name)
		strings.write_string(&b, "}")
		return strings.to_string(b)
	}
	// a box: inputs left, outputs right, supplies on top and bottom (on the 16 grid)
	n := len(e.ports)
	side := make([]u8, n, context.temp_allocator) // 'l' 'r' 't' 'b'
	nl_, nr_, nt_, nb_ := 0, 0, 0, 0
	// a Lua block or a schematic says which are its inputs and outputs
	known := e.sides if entry_is_sheet(e) else lua_port_sides(e)
	if len(known) == n do copy(side, known)
	said := false
	for p, i in e.pins {
		if side[i] != 0 {
			said = true
			continue
		}
		l := lower(p)
		switch {
		case strings.contains(l, "out") || l == "o" || l == "q" || l == "y": side[i] = 'r'
		case strings.has_prefix(l, "vcc") || strings.has_prefix(l, "vdd") || l == "v+" || l == "vp" || l == "vs+" ||
			l == "vpos" || l == "vs":
			side[i] = 't'
		case strings.has_prefix(l, "vee") || strings.has_prefix(l, "vss") || l == "v-" || l == "vn" || l == "vs-" ||
			l == "vneg" || l == "gnd" || l == "0":
			side[i] = 'b'
		case: side[i] = 'l'
		}
	}
	for x in side do switch x {
	case 'l': nl_ += 1
	case 'r': nr_ += 1
	case 't': nt_ += 1
	case 'b': nb_ += 1
	}
	// nothing recognised: half left, half right
	if !said && nr_ == 0 && nt_ + nb_ == 0 && n > 1 {
		k := 0
		for &x in side {
			if k >= (n + 1) / 2 {x = 'r'; nl_ -= 1; nr_ += 1}
			k += 1
		}
	}
	rows := max(nl_, nr_, 1)
	h := 32 * (rows + 1)
	w := max(96, 32 * (max(nt_, nb_) + 1))
	strings.write_string(&b, " :desc ")
	edn_quote(&b, desc)
	strings.write_string(&b, " :category \"Imported\" :prefix \"X\" :editor :text :value ")
	edn_quote(&b, value if len(value) > 0 else name)
	strings.write_string(&b, "\n  :pins [")
	spice := strings.builder_make(context.temp_allocator)
	strings.write_string(&spice, "X{ref}")
	gfx := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&gfx, "[:rect 0 0 %d %d :body]", w, h)
	pin_names := make([dynamic]string, context.temp_allocator)
	il, ir, it, ib := 0, 0, 0, 0
	for p, i in e.pins {
		// pin names must be unique and usable in {…}
		pn := sanitize(p) if len(sanitize(p)) > 0 else fmt.tprintf("p%d", i + 1)
		for q in pin_names do if q == pn do pn = fmt.tprintf("%s_%d", pn, i + 1)
		append(&pin_names, pn)
		x, y, tx, ty: int
		switch side[i] {
		case 'l':
			il += 1
			x, y = -32, 32 * il
			tx, ty = 4, y - 6
			fmt.sbprintf(&gfx, " [:line -32 %d 0 %d]", y, y)
		case 'r':
			ir += 1
			x, y = w + 32, 32 * ir
			tx, ty = w - 6 - 7 * len(p), y - 6
			fmt.sbprintf(&gfx, " [:line %d %d %d %d]", w, y, w + 32, y)
		case 't':
			it += 1
			x, y = 32 * it, -32
			tx, ty = x - 3 * len(p), 4
			fmt.sbprintf(&gfx, " [:line %d -32 %d 0]", x, x)
		case:
			ib += 1
			x, y = 32 * ib, h + 32
			tx, ty = x - 3 * len(p), h - 14
			fmt.sbprintf(&gfx, " [:line %d %d %d %d]", x, h, x, h + 32)
		}
		fmt.sbprintf(&gfx, " [:text %d %d ", tx, ty)
		edn_quote(&gfx, p)
		strings.write_string(&gfx, " :size 9]")
		strings.write_string(&b, "{:name ")
		edn_quote(&b, pn)
		fmt.sbprintf(&b, " :at [%d %d]} ", x, y)
		fmt.sbprintf(&spice, " {{%s}}", pn)
	}
	strings.write_string(&spice, " {value}")
	strings.write_string(&b, "]\n  :spice ")
	edn_quote(&b, strings.to_string(spice))
	// VACASK: the translated subcircuit is called with the pins in port order
	vline := strings.builder_make(context.temp_allocator)
	strings.write_string(&vline, "{ref} (")
	for pn, i in pin_names {
		if i > 0 do strings.write_byte(&vline, ' ')
		fmt.sbprintf(&vline, "{{%s}}", pn)
	}
	strings.write_string(&vline, ") {value}")
	strings.write_string(&b, "\n  :vacask {:line ")
	edn_quote(&b, strings.to_string(vline))
	fmt.sbprintf(
		&b, "}\n  :ref-at [%d %d] :value-at [%d %d]\n  :graphics [%s]}", w + 8, h + 20, w + 8, h + 40,
		strings.to_string(gfx),
	)
	return strings.to_string(b)
}

// An op-amp triangle for a subcircuit whose terminals are two inputs and an output, with
// or without the two supplies (nothing else); false for another subcircuit (the model
// catalog asks so).
opamp_symbol :: proc(e: ^Lib_Entry, name, file: string, value := "") -> (string, bool) {
	n := len(e.pins)
	if n != 3 && n != 5 do return "", false
	pin_name :: proc(k: string) -> string {
		switch k {
		case "inp": return "In+"
		case "inn": return "In-"
		case "out": return "Out"
		case "vp": return "V+"
		}
		return "V-"
	}
	seen: map[string]bool
	seen.allocator = context.temp_allocator
	pins := make([]string, n, context.temp_allocator)
	for p, i in e.pins {
		k := opamp_port(p)
		if len(k) == 0 || seen[k] do return "", false
		seen[k] = true
		pins[i] = pin_name(k)
	}
	if !seen["inp"] || !seen["inn"] || !seen["out"] do return "", false
	supplies := n == 5
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " {:name ")
	edn_quote(&b, name)
	strings.write_string(&b, " :desc ")
	edn_quote(&b, fmt.tprintf("%s – %s %s (%s)", name, "comparator" if e.comparator else "op-amp", entry_noun(e), file))
	strings.write_string(&b, " :category \"Imported\" :prefix \"U\" :editor :text :value ")
	edn_quote(&b, value if len(value) > 0 else name)
	strings.write_string(
		&b, "\n  :pins [{:name \"In-\" :at [-32 48]} {:name \"In+\" :at [-32 80]} {:name \"Out\" :at [32 64]}",
	)
	if supplies do strings.write_string(&b, " {:name \"V+\" :at [0 32]} {:name \"V-\" :at [0 96]}")
	strings.write_string(&b, "]\n  :spice \"X{ref}")
	for p in pins do fmt.sbprintf(&b, " {{%s}}", p)
	strings.write_string(&b, " {value}\"\n  :vacask {:line \"{ref} (")
	for p, i in pins do fmt.sbprintf(&b, "%s{{%s}}", " " if i > 0 else "", p)
	strings.write_string(&b, ") {value}\"}\n")
	if supplies {
		strings.write_string(&b, "  :ref-at [36 40] :value-at [36 88]\n")
		strings.write_string(
			&b,
			"  :graphics [[:poly -32 32 32 64 -32 96 :body] [:line -26 48 -18 48] [:line -26 80 -18 80] [:line -22 " +
			"76 -22 84]\n",
		)
		strings.write_string(
			&b,
			"             [:line 0 32 0 48] [:line 0 96 0 80] [:text 4 36 \"V+\" :size 8] [:text 4 92 \"V-\" :size " +
			"8]]}",
		)
	} else {
		strings.write_string(&b, "  :ref-at [8 28] :value-at [8 104]\n")
		strings.write_string(
			&b,
			"  :graphics [[:poly -32 32 32 64 -32 96 :body] [:line -26 48 -18 48] [:line -26 80 -18 80] [:line -22 " +
			"76 -22 84]]}",
		)
	}
	return strings.to_string(b), true
}

// What an entry with ports is, in a symbol's description.
@(private = "file")
entry_noun :: proc(e: ^Lib_Entry) -> string {
	if k := device_kind_of_entry(e); k != nil do return k.noun
	return "subcircuit"
}

// The comments a new imported.edn starts with.
imported_symbols_head :: proc() -> string {
	return tcat(`;; Symbols Vspice made for imported SPICE models (File › Import › SPICE model…).
;; Edit them freely; importing a model again replaces its symbol. Same format as
;; symbols/standard.edn; :like "nmos" takes everything from that symbol except what is given.
`, generated_line(";;"))
}

// Adds or replaces symbols (by name) in <data>/symbols/imported.edn: "" when written, else why not.
imported_symbols_put :: proc(names, texts: []string) -> string {
	return symbol_file_put(path_join(user_symbols_dir(), "imported.edn"), imported_symbols_head(), names, texts)
}
