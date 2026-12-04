package spicy

import "core:fmt"
import "core:strings"

// The model library: the .model and .subckt cards spicy finds by name (a part's value),
// read from the libraries in settings.edn, the imported model files and spicy's built-in
// models, and the ones a schematic defines itself.

DEFAULT_MODELS_LIB :: #load("../models/standard.lib", string)

// A .model card or a .subckt … .ends block.
Lib_Entry :: struct {
	name:       string, // lower case
	subckt:     bool, // a subcircuit; else a .model card
	model_type: string, // the .model card's type (D, NPN, NMOS …), "" for a subcircuit
	text:       string, // the cards ("" while stub: read when first needed, entry_load)
	shown:      string, // the name as written in the file
	stub:       bool, // from the model index: text not read yet
	cat:        string, // from the model index: what the model catalog needs of the cards (catalog_entry_info)
	inner:      bool, // used inside its file (a subcircuit another calls, a model a subcircuit uses): no part of its own
	origin:     Lib_Origin,
	file:       string, // the file it was read from; for an embedded copy, the file it was copied from
	// subcircuits
	ports: []string, // as on the .subckt line
	pins:  []string, // terminal names (from a "TERMINALS: D G S" comment, else the ports)
	dev:   string, // main device: NMOS PMOS NPN PNP NJF PJF D, or ""
	src:   string, // the vendor's "*SRC=" line naming it, after the "=" ("" for none): kind and ratings
	// its comments call it a comparator (an op-amp's pins, but no op-amp: subckt_info)
	comparator: bool,
}

// Where a library entry comes from.
Lib_Origin :: enum u8 {
	Library, // a model file: :model-libraries, an imported model, an .include'd file, a file being read
	Builtin, // spicy's own models/standard.lib
	Directive, // a .model or .subckt directive of the schematic (or of the netlist being imported)
	Embedded, // the copy saved in the schematic
}

// An entry's strings, allocated with the allocator that parsed it (parse_lib_into). The pins
// may be the ports themselves (pins_are_ports).
lib_entry_free :: proc(e: ^Lib_Entry) {
	delete(e.name); delete(e.model_type); delete(e.text); delete(e.shown); delete(e.cat); delete(e.file); delete(e.dev); delete(e.src)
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

model_lib: [dynamic]Lib_Entry
lib_names: map[string]int // model_lib's first entry of each name (lib_find)

MODEL_EXTS := []string{"lib", "mod", "sub", "subckt", "cir", "inc", "spice", "spi", "sp", "model", "txt", "ckt"}

user_models_dir :: proc() -> string {return path_join(data_dir(), "models")}

// The first entry of a name wins (lib_find): the libraries in settings.edn, then the imported
// ones, then spicy's built-in models, so a manufacturer's BSS84 replaces the generic one.
// A library file unchanged since the model index was written (model_index.odin) is taken
// from the index, its cards read when first needed: starting takes about as long with
// thousands of imported parts as with none.
models_load :: proc() {
	models_gen += 1
	clear(&lib_names)
	for &e in model_lib do lib_entry_free(&e)
	clear(&model_lib)
	idx := model_index_read()
	files := make([dynamic]Index_File, context.temp_allocator)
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
	}
	parse_lib(DEFAULT_MODELS_LIB, .Builtin)
	// the index written again when a file was read in full, or one is gone
	changed := len(files) != len(idx)
	for f in files do if !f.from_index do changed = true
	if changed do model_index_write(files[:])
}

// Reads the .model and .subckt cards of a SPICE library (continuation lines joined).
parse_lib :: proc(text: string, origin: Lib_Origin, file := "") {
	n := len(model_lib)
	parse_lib_into(&model_lib, text, origin, file)
	lib_names_add(n)
}

// model_lib's entries from `from` on into lib_names (the first of a name is found).
lib_names_add :: proc(from: int) {
	for i in from ..< len(model_lib) do if model_lib[i].name not_in lib_names do lib_names[model_lib[i].name] = i
}

parse_lib_into :: proc(list: ^[dynamic]Lib_Entry, text: string, origin: Lib_Origin, file := "") {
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
		// what the file's subcircuits use is part of them, not a part of its own (the model
		// catalog leaves it out)
		called := subckts_called(list[first:])
		used := make(map[string]bool, 64, context.temp_allocator)
		for &e in list[first:] do if e.subckt {
			q := make([dynamic]string, context.temp_allocator)
			card_refs(&q, e.text)
			for w in q do used[w] = true
		}
		for &e in list[first:] do e.inner = (e.subckt && called[e.name]) || (!e.subckt && used[e.name])
	}
	sub_at := make(map[string]int, 16, context.temp_allocator) // the line of each .subckt
	aliases := make([dynamic][2]string, context.temp_allocator) // PSpice's .ALIAS new old SUBCKT
	i := 0
	for i < len(lines) {
		l := strings.trim_space(lines[i])
		low := lower(l)
		if strings.has_prefix(low, ".param") && len(low) > 6 && (low[6] == ' ' || low[6] == '\t') {
			j := i + 1
			full := l[6:]
			for j < len(lines) && strings.has_prefix(strings.trim_space(lines[j]), "+") {
				full = tcat(full, " ", strings.trim_space(lines[j])[1:])
				j += 1
			}
			for a in param_assignments(full) do append(&globals, [2]string{strings.clone(a[0], context.temp_allocator), strings.clone(a[1], context.temp_allocator)})
			i = j
			continue
		}
		if strings.has_prefix(low, ".alias") {
			f := strings.fields(low, context.temp_allocator)
			if len(f) >= 3 && (len(f) < 4 || f[3] == "subckt") do append(&aliases, [2]string{f[1], f[2]})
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
				append(list, Lib_Entry{name = strings.clone(lower(f[1])), shown = strings.clone(f[1]), model_type = strings.clone(kind), text = strings.clone(full), origin = origin, file = strings.clone(file)})
			}
			i = j
			continue
		}
		if strings.has_prefix(low, ".subckt") {
			f := strings.fields(l, context.temp_allocator)
			b := strings.builder_make(context.temp_allocator)
			j := i
			for j < len(lines) {
				strings.write_string(&b, lines[j])
				strings.write_byte(&b, '\n')
				if strings.has_prefix(lower(strings.trim_space(lines[j])), ".ends") do break
				j += 1
			}
			if len(f) >= 2 {
				e := Lib_Entry{name = strings.clone(lower(f[1])), shown = strings.clone(f[1]), subckt = true, text = strings.clone(strings.trim_space(strings.to_string(b))), origin = origin, file = strings.clone(file)}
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
		at, has := sub_at[a[1]]
		if !has do continue
		for e in list[first:] do if e.subckt && e.name == a[1] {
			x := Lib_Entry{name = strings.clone(a[0]), shown = strings.clone(a[0]), subckt = true, text = strings.clone(e.text), origin = origin, file = strings.clone(file)}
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
	i, ok := lib_names[lower(name)]
	if !ok || i >= len(model_lib) do return nil
	return &model_lib[i]
}

// A model or subcircuit by name: the schematic's directives and .include files, then the
// copies saved in the schematic (so a file simulates the same on every computer, whatever
// versions the libraries there have), then the libraries. sch_models lists the embedded
// copies after the rest.
model_lookup :: proc(name: string, local: []Lib_Entry) -> ^Lib_Entry {
	n := lower(name)
	for &e in local do if e.name == n do return &e
	return lib_find(name)
}

// Model names of a type (for the part editor).
lib_models_of :: proc(kinds: []string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for e in model_lib {
		for k in kinds do if !e.subckt && e.model_type == k {
			x := e
			append(&out, entry_display_name(&x)) // the original spelling from the card
		}
	}
	return out[:]
}

// The name as written in the card (models are stored lower case).
entry_display_name :: proc(e: ^Lib_Entry) -> string {
	if len(e.shown) > 0 do return e.shown
	f := strings.fields(replace_parens(e.text), context.temp_allocator)
	return f[1] if len(f) > 1 else e.name
}

// Where a part's model comes from, for the part editor; "" when there is no such model.
// differs: the library here has another version of it, which the copy in the schematic hides.
model_source :: proc(name: string, local: []Lib_Entry) -> (from: string, differs: bool) {
	e := model_lookup(name, local)
	if e == nil do return "", false
	switch e.origin {
	case .Embedded:
		l := lib_find(name)
		return tcat("the copy saved in this schematic (", e.file, ")"), l != nil && strings.trim_space(l.text) != strings.trim_space(e.text)
	case .Directive: return "a directive in this schematic", false
	case .Builtin: return "spicy's built-in models", false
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
	context.allocator = context.temp_allocator
	for t in s.texts {
		if !t.directive do continue
		body := t.text
		if sim != nil {
			b, ok := directive_for(t.text, sim)
			if !ok do continue
			body = b
		}
		parse_lib_into(&out, body, .Directive)
		for l in split_lines(body) {
			p, is_inc := include_path(l, base_dir)
			if !is_inc do continue
			if text, ok := read_text(p); ok do parse_lib_into(&out, text, .Library, p)
		}
	}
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
			d := 0
			for i < len(t) {
				if t[i] == '{' do d += 1
				if t[i] == '}' {d -= 1; if d == 0 {i += 1; break}}
				i += 1
			}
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
	for w in strings.fields(replace_parens(head), context.temp_allocator) do if eq := strings.index_byte(w, '='); eq > 0 do own[lower(w[:eq])] = true
	for l in lines {
		t := strings.trim_space(l)
		if len(t) > 7 && strings.equal_fold(t[:7], ".param ") do for a in param_assignments(t[7:]) do own[lower(a[0])] = true
	}
	// those it needs, each after those it uses
	order := make([dynamic]int, context.temp_allocator)
	state := make(map[int]u8, 16, context.temp_allocator) // 1 visiting, 2 done
	visit :: proc(k: int, globals: [][2]string, index: map[string]int, own: map[string]bool, state: ^map[int]u8, order: ^[dynamic]int, idents: proc(s: string, into: ^map[string]bool)) {
		if state[k] != 0 do return
		state[k] = 1
		deps := make(map[string]bool, 8, context.temp_allocator)
		idents(lower(globals[k][1]), &deps)
		for d in deps do if j, ok := index[d]; ok && !own[d] && j != k do visit(j, globals, index, own, state, order, idents)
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
