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

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strings"

// Schematics as blocks of other schematics (hierarchy). A schematic whose labels are ports
// (Flag.port) has a symbol (Symbol.schematic names its file); a part with that symbol is the
// schematic: in the netlist a subcircuit, built from the schematic by the same code as the top
// one (netlist_spice, netlist_vacask), its ports the subcircuit's nodes and its .param lines with
// plain numbers the parameters a part can set ("filter R=2k").

// A schematic used as a block.
Sheet :: struct {
	path:     string, // its file; for the copy saved in the schematic that uses it, the name in it
	copy:     bool, // that copy: the file is not here
	sch:      ^Schematic,
	base:     Sch_Base, // for the paths in it
}

// A block to write into the netlist (Netlist.sheet_uses).
Sheet_Use :: struct {
	sheet:  Sheet,
	name:   string, // its subcircuit's
	suffix: string, // in the names of the blocks in it that are written once per part (sheet_use)
}

// ---- finding and reading

// Where the schematics and files that a schematic names are looked for: said by who asks for a netlist
// or a result, so that neither depends on what else the program has open.
Sch_Base :: struct {
	dir:  string, // the folder its relative paths are from
	// the schematic of a file as it is in the editor, changes not saved in it too; nil: not open
	// (no proc: files alone, as from the command line)
	open: proc(path: string) -> ^Schematic,
}

// That of a schematic in the editor, in the file path: a block open in a tab is as it is there.
editor_base :: proc(path: string) -> Sch_Base {return {dir_of(path), schematic_open_in_tab}}

schematic_open_in_tab :: proc(path: string) -> ^Schematic {
	for d in app.docs do if d.path == path do return &d.sch
	return nil
}

@(private = "file")
Sheet_Cached :: struct {
	size, mtime: i64,
	sch, old:    ^Schematic, // old: the one before, kept while something may still point to it
	err:         string,
}

@(private = "file")
sheet_cache: map[string]Sheet_Cached

// The schematic of an EDN text, read once for a size and time.
@(private = "file")
sheet_read :: proc(key: string, size, mtime: i64, text: proc(data: rawptr) -> (string, bool), data: rawptr) -> (
	sch: ^Schematic, err: string,
) {
	if c, ok := sheet_cache[key]; ok && c.size == size && c.mtime == mtime do return c.sch, c.err
	t, read := text(data)
	// (kept beyond the caller's allocator, which may be the temporary one)
	context.allocator = runtime.heap_allocator()
	c := Sheet_Cached{size = size, mtime = mtime}
	if !read do c.err = "cannot be read"
	else {
		s, e := sch_from_edn(t)
		if len(e) > 0 do c.err = strings.clone(e)
		else do c.sch = new_clone(s)
	}
	if sheet_cache == nil do sheet_cache = make(map[string]Sheet_Cached)
	if o, ok := sheet_cache[key]; ok {
		if o.old != nil {
			sch_free(o.old)
			free(o.old)
		}
		delete(o.err)
		c.old = o.sch
		sheet_cache[key] = c
	} else do sheet_cache[strings.clone(key)] = c
	return c.sch, c.err
}

// The file a symbol's :schematic path means for a schematic in base_dir: a relative path from
// there; else the file of that name beside it (a project's folder copied or moved: its own files);
// else the path itself. "" when there is none.
sheet_file :: proc(ref, base_dir: string) -> string {
	r, _ := strings.replace_all(ref, "\\", "/", context.temp_allocator)
	tries := [3]string{
		path_join(base_dir, r) if !is_abs(r) else "",
		path_join(base_dir, base_name(r)) if len(base_dir) > 0 else "",
		r if is_abs(r) else "",
	}
	for p in tries do if len(p) > 0 && file_exists(p) do return abs_path(p)
	return ""
}

// A symbol's :schematic path as a schematic in base_dir keeps it: from there when the file is in
// that folder or below it, else its name alone (no path of this computer goes into the file).
sheet_ref_saved :: proc(ref, base_dir: string) -> string {
	if !is_abs(ref) do return ref
	r, _ := strings.replace_all(ref, "\\", "/", context.temp_allocator)
	b, _ := strings.replace_all(base_dir, "\\", "/", context.temp_allocator)
	b = tcat(strings.trim_right(b, "/"), "/")
	if len(b) > 1 && strings.has_prefix(r, b) do return r[len(b):]
	return base_name(r)
}

// Whether a copy saved in a schematic is that of a symbol's :schematic (a name is in one schematic
// once: sheets_check).
@(private = "file")
sheet_copy_is :: proc(e: Embedded_Model, ref: string) -> bool {return base_name(e.name) == base_name(ref)}

// The schematic a symbol's :schematic path names, for a part in s (its paths from base): open in
// the editor, as it is there; else its file; else the copy saved in s.
sheet_find :: proc(s: ^Schematic, ref: string, base: Sch_Base) -> (sh: Sheet, err: string) {
	if p := sheet_file(ref, base.dir); len(p) > 0 {
		sh = {path = p, base = {dir_of(p), base.open}}
		if base.open != nil do sh.sch = base.open(p)
		if sh.sch != nil do return sh, ""
		size, mtime := file_size_time(p)
		sh.sch, err = sheet_read(p, size, mtime, proc(data: rawptr) -> (string, bool) {
			return read_text((^string)(data)^, context.temp_allocator)
		}, &p)
		if len(err) > 0 do err = tcat(p, ": ", err)
		return
	}
	for &e in s.embedded_sheets do if sheet_copy_is(e, ref) {
		sh = {path = e.from, copy = true, base = base}
		key := fmt.tprintf("copy %016x", hash.fnv64a(transmute([]u8)e.text))
		sh.sch, err = sheet_read(key, i64(len(e.text)), 0, proc(data: rawptr) -> (string, bool) {
			return (^string)(data)^, true
		}, &e.text)
		return
	}
	return {}, fmt.tprintf("the schematic %s is not found", ref)
}

// The symbol of a part that is a block, a schematic as a part; nil of another.
block_symbol :: proc(c: ^Comp) -> ^Symbol {
	sym := symbol_find(c.sym)
	return sym if sym != nil && len(sym.schematic) > 0 else nil
}

// ---- ports, name and parameters

Sheet_Port :: struct {
	name: string,
	kind: Port_Kind,
	flag: int, // its (first) label
}

// A schematic's ports, in the order of its labels.
sheet_ports :: proc(s: ^Schematic) -> []Sheet_Port {
	out := make([dynamic]Sheet_Port, context.temp_allocator)
	outer: for f, i in s.flags {
		if f.port == .None || is_ground(f) do continue
		for p in out do if strings.equal_fold(p.name, f.name) do continue outer
		append(&out, Sheet_Port{f.name, f.port, i})
	}
	return out[:]
}

// The name of a schematic's subcircuit, the value of its parts: its file's name as an identifier.
sheet_name :: proc(path: string) -> string {
	r, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	n := sanitize(stem_name(r))
	return n if len(n) > 0 && is_ident_start(n[0]) else tcat("s_", n)
}

// What a block takes of its schematic's directives: models, parameters, functions, element lines,
// initial conditions. Its analyses, measurements, options … are for the schematic simulated on its
// own. params: the .param values that are plain numbers, which a part can set; they are left out of
// the texts (they go on the .subckt line). warnings: the lines left out that are none of these.
@(private = "file")
sheet_directives :: proc(s: ^Schematic, sim: ^Simulator_Def) -> (
	texts: [dynamic]Text, params: [dynamic][2]string, warnings: [dynamic]string,
) {
	texts = make([dynamic]Text, context.temp_allocator)
	params = make([dynamic][2]string, context.temp_allocator)
	warnings = make([dynamic]string, context.temp_allocator)
	for t in s.texts {
		if !t.directive do continue
		body, ok := directive_for(t.text, sim)
		if !ok do continue
		own := sim.dialect == .Vacask && body != t.text // (VACASK's own language)
		kept := make([dynamic]string, context.temp_allocator)
		if own do append(&kept, "#vacask")
		depth := 0
		control := false
		for l in split_lines(body if own else cards_joined(tcat("\n", body))) {
			if is_blank(l) do continue
			cmd := directive_cmd(l)
			if own {
				switch cmd {
				case "analysis", "sweep", "options", "save", "print", "control", "endc", "postprocess", "abort", "var":
				case: append(&kept, l)
				}
				continue
			}
			outer := depth
			depth = subckt_depth(depth, l)
			if outer > 0 || depth > 0 {
				append(&kept, l)
				continue
			}
			if control {
				control = cmd != ".endc"
				continue
			}
			if is_analysis_cmd(cmd) || vspice_card_line(l) do continue
			_, included := include_path(l, "")
			switch cmd {
			case ".control": control = true
			case ".temp", ".option", ".options", ".opt", ".opts", ".save", ".print", ".probe", ".end", ".backanno",
			     ".width":
			case ".param", ".params":
				rest := strings.trim_space(l)[len(cmd):]
				if left := sheet_params_split(rest[:inline_comment_at(rest)], &params); len(left) > 0 {
					append(&kept, tcat(".param ", left))
				}
			case ".model", ".func", ".ic", ".nodeset", ".global": append(&kept, l)
			case:
				c := strings.trim_space(l)[0]
				if c == '*' || c == ';' do continue
				if c != '.' || included do append(&kept, l)
				else do append(&warnings, fmt.tprintf("\"%s\" is left out: a block does not take it", l))
			}
		}
		if len(kept) > int(own) {
			append(&texts, Text{text = strings.join(kept[:], "\n", context.temp_allocator), directive = true})
		}
	}
	return
}

// The assignments of a .param line that are plain numbers into params; the rest of the line.
@(private = "file")
sheet_params_split :: proc(line: string, params: ^[dynamic][2]string) -> string {
	rest := param_with_equals(line)
	all := param_assignments(rest)
	tight :: proc(t: string) -> string {
		r, _ := strings.remove_all(t, " ", context.temp_allocator)
		r, _ = strings.remove_all(r, "\t", context.temp_allocator)
		r, _ = strings.remove_all(r, ",", context.temp_allocator)
		return r
	}
	left := make([dynamic]string, context.temp_allocator)
	numbers := make([dynamic][2]string, context.temp_allocator)
	read := strings.builder_make(context.temp_allocator)
	for a in all {
		strings.write_string(&read, tcat(a[0], "=", a[1]))
		v := strings.trim_space(a[1])
		if strings.has_prefix(v, "{") && strings.has_suffix(v, "}") do v = strings.trim_space(v[1:len(v) - 1])
		if _, num := number_alone(v); num do append(&numbers, [2]string{a[0], v})
		else do append(&left, tcat(a[0], "=", a[1]))
	}
	// (a line not read to its end stays as it is)
	if tight(strings.to_string(read)) != tight(rest) do return rest
	outer: for n in numbers {
		for &p in params do if strings.equal_fold(p[0], n[0]) {
			p[1] = n[1]
			continue outer
		}
		append(params, n)
	}
	return strings.join(left[:], " ", context.temp_allocator)
}

@(private = "file")
sheet_params_text :: proc(params: [][2]string) -> string {
	if len(params) == 0 do return ""
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " params:")
	for p in params do fmt.sbprintf(&b, " %s=%s", p[0], p[1])
	return strings.to_string(b)
}

entry_is_sheet :: proc(e: ^Lib_Entry) -> bool {return e != nil && len(e.schematic) > 0}

// A schematic as an entry a part's value finds, as a subcircuit of a library is: its name, ports
// and parameters (the netlist has the rest: sheet_uses). ref: its symbol's :schematic path.
sheet_entry :: proc(s: ^Schematic, sim: ^Simulator_Def, ref: string) -> Lib_Entry {
	ports := sheet_ports(s)
	e := Lib_Entry{subckt = true, origin = .Directive, schematic = ref, file = ref}
	e.name = sheet_name(ref)
	e.shown = e.name
	names := make([]string, len(ports), context.temp_allocator)
	e.sides = make([]u8, len(ports), context.temp_allocator)
	for p, i in ports {
		names[i] = p.name
		e.sides[i] = 'l' if p.kind == .In else 'r' if p.kind == .Out else 0
	}
	e.ports, e.pins = names, names
	params: [dynamic][2]string
	if sim != nil do _, params, _ = sheet_directives(s, sim)
	e.text = tcat(
		".subckt ", e.name, " ", strings.join(names, " ", context.temp_allocator), sheet_params_text(params[:]),
		"\n.ends",
	)
	return e
}

// The entries of the schematics that s's parts are blocks of (sch_models).
sheet_entries :: proc(s: ^Schematic, sim: ^Simulator_Def, base: Sch_Base, out: ^[dynamic]Lib_Entry) {
	outer: for &c in s.comps {
		sym := block_symbol(&c)
		if sym == nil do continue
		for e in out do if e.schematic == sym.schematic do continue outer
		if sh, err := sheet_find(s, sym.schematic, base); len(err) == 0 {
			append(out, sheet_entry(sh.sch, sim, strings.clone(sym.schematic, context.temp_allocator)))
		}
	}
}

// Whether a symbol's pin is a port's: of its name, as a symbol made for it has it (auto_symbol).
sheet_pin_is :: proc(pin, port: string) -> bool {
	return strings.equal_fold(pin, port) || sanitize(pin) == sanitize(port)
}

// The ports of a schematic without a pin on its symbol, and the symbol's pins that are no port.
sheet_pins_differ :: proc(ports: []string, sym: ^Symbol) -> (missing, left: []string) {
	m := make([dynamic]string, context.temp_allocator)
	l := make([dynamic]string, context.temp_allocator)
	outer: for port in ports {
		for p in sym.pins do if sheet_pin_is(p.name, port) do continue outer
		append(&m, port)
	}
	pins: for p in sym.pins {
		for port in ports do if sheet_pin_is(p.name, port) do continue pins
		append(&l, p.name)
	}
	return m[:], l[:]
}

// For each port of a block, its pin.
sheet_pin_map :: proc(e: ^Lib_Entry, sym: ^Symbol) -> (order: []int, err: string) {
	order = make([]int, len(e.ports), context.temp_allocator)
	for port, i in e.ports do for p, k in sym.pins do if sheet_pin_is(p.name, port) do order[i] = k
	missing, _ := sheet_pins_differ(e.ports, sym)
	if len(missing) == 0 do return order, ""
	return nil, fmt.tprintf(
		"its symbol %s has no pin for the port%s %s of %s. Correct: open %s and choose " +
		"Symbols › Create symbol from schematic…, which adds them",
		sym.name, "" if len(missing) == 1 else "s", strings.join(missing, ", ", context.temp_allocator),
		base_name(e.schematic), base_name(e.schematic),
	)
}

// ---- in a netlist

// Reads the schematics below s before its netlist is built: the symbols saved in them made known,
// and what stops a run said (a file that is not there, a schematic in itself, two of one name).
// False: the blocks cannot be written.
sheets_check :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, base: Sch_Base) -> bool {
	names := make(map[string]string, 8, context.temp_allocator)
	done := make(map[string]bool, 8, context.temp_allocator)
	return sheets_walk(nl, s, sim, base, nil, &names, &done)
}

@(private = "file")
sheets_walk :: proc(
	nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, base: Sch_Base, within: []string, names: ^map[string]string,
	done: ^map[string]bool,
) -> bool {
	good := true
	where_ := tcat(base_name(within[len(within) - 1]), ": ") if len(within) > 0 else ""
	for &c in s.comps {
		sym := block_symbol(&c)
		if sym == nil do continue
		ref := strings.clone(sym.schematic, context.temp_allocator)
		name := sheet_name(ref)
		error :: proc(nl: ^Netlist, where_, ref, text: string) {
			add_unique(&nl.errors, tcat(where_, ref, ": ", text))
		}
		sh, err := sheet_find(s, ref, base)
		if len(err) > 0 {
			error(nl, where_, c.ref, tcat(
				err, ". Correct: put the file beside this schematic, or make its symbol again (open it, " +
				"Symbols › Create symbol from schematic…)",
			))
			good = false
			continue
		}
		if value_name(c.value) != name {
			error(nl, where_, c.ref, fmt.tprintf(
				"its value must start with the name of its schematic. Correct: %s, then its parameters (%s R=2k)",
				name, name,
			))
			good = false
			continue
		}
		if len(sheet_ports(sh.sch)) == 0 {
			error(nl, where_, c.ref, tcat(
				base_name(sh.path),
				" has no ports: open it and make the labels to connect ports (Edit the label › Port)",
			))
			good = false
			continue
		}
		if sh.copy {
			add_unique(&nl.warnings, fmt.tprintf(
				"%s%s: %s is not here; the copy saved in the schematic is used", where_, c.ref, sh.path,
			))
		}
		_, params, _ := sheet_directives(sh.sch, sim)
		for a in sheet_args(c.value) {
			known := false
			for p in params do known ||= strings.equal_fold(p[0], a[0])
			if known do continue
			add_unique(&nl.warnings, fmt.tprintf(
				"%s%s: %s has no parameter %s: add it there (.param %s=…, a number)", where_, c.ref,
				base_name(sh.path), a[0], a[0],
			))
		}
		if _, left := sheet_pins_differ(sheet_entry(sh.sch, sim, ref).ports, sym); len(left) > 0 {
			add_unique(&nl.warnings, fmt.tprintf(
				"%s%s: the pin%s %s of its symbol %s no port of %s: nothing is connected there. Correct: open %s " +
				"and choose Symbols › Create symbol from schematic…, which takes %s off", where_, c.ref,
				"" if len(left) == 1 else "s",
				strings.join(left, ", ", context.temp_allocator), "is" if len(left) == 1 else "are", base_name(sh.path),
				base_name(sh.path), "it" if len(left) == 1 else "them",
			))
		}
		if o, has := names[name]; has && o != sh.path {
			error(nl, where_, c.ref, fmt.tprintf(
				"two schematics are called %s (%s and %s). Correct: rename one", name, o, sh.path,
			))
			good = false
			continue
		}
		names[name] = sh.path
		if slice.contains(within, sh.path) {
			error(nl, where_, c.ref, tcat(base_name(sh.path), " contains itself"))
			return false
		}
		if done[sh.path] do continue
		// (its symbols move the others': sym is not used after this)
		register_embedded_symbols(sh.sch, sh.path)
		inside := make([]string, len(within) + 1, context.temp_allocator)
		copy(inside, within)
		inside[len(within)] = sh.path
		if !sheets_walk(nl, sh.sch, sim, sh.base, inside, names, done) do good = false
		done[sh.path] = true
	}
	return good
}

// Whether a schematic, or one below it, draws random values (mc(), gauss() …): each of its parts
// then has a subcircuit of its own, with its own numbers.
@(private = "file")
sheet_random :: proc(sh: Sheet) -> bool {
	if has_random(sh.sch) do return true
	for &c in sh.sch.comps {
		sym := block_symbol(&c)
		if sym == nil do continue
		if sub, err := sheet_find(sh.sch, sym.schematic, sh.base); len(err) == 0 && sheet_random(sub) do return true
	}
	return false
}

// The value of a part that is a block, its subcircuit's name first; the block is one to write
// (Netlist.sheet_uses).
sheet_use :: proc(nl: ^Netlist, c: ^Comp, e: ^Lib_Entry) -> string {
	v := strings.trim_space(c.value)
	sp := strings.index_any(v, " \t")
	args := v[sp:] if sp >= 0 else ""
	if !nl.sheets_ok do return tcat(e.name, args)
	sh, err := sheet_find(nl.sch, e.schematic, nl.base)
	if len(err) > 0 do return tcat(e.name, args) // (said by sheets_check)
	u := Sheet_Use{sheet = sh, name = e.name}
	if sheet_random(sh) {
		u.suffix = tcat(nl.sheet.suffix, "_", sanitize(c.ref))
		u.name = tcat(e.name, "_", u.suffix)
	}
	have := false
	for x in nl.sheet_uses do if x.name == u.name do have = true
	if !have do append(&nl.sheet_uses, u)
	return tcat(u.name, args)
}

// What building a block's text replaces in the netlist, to put back (sheet_leave).
Sheet_Outer :: struct {
	sheet:               Sheet_Use,
	sch:                 ^Schematic,
	nets:                Net_Info,
	base:                Sch_Base,
	lua_files:           string,
	local:               []Lib_Entry,
	errors, warnings:    int,
}

// A block's schematic, ready for the netlist writer as netlist_build makes the top one, with its
// nets, models and folder in nl; the nodes of its ports and its parameters.
sheet_enter :: proc(nl: ^Netlist, u: Sheet_Use, sim: ^Simulator_Def) -> (
	s: ^Schematic, ports: []string, params: [][2]string, outer: Sheet_Outer,
) {
	outer = {nl.sheet, nl.sch, nl.nets, nl.base, nl.lua_files, nl.local, len(nl.errors), len(nl.warnings)}
	src := u.sheet.sch
	d := sch_draft(src)
	warnings: [dynamic]string
	ps: [dynamic][2]string
	d.texts, ps, warnings = sheet_directives(src, sim)
	append(&nl.warnings, ..warnings[:])
	nl.sheet, nl.sch, nl.base = u, src, u.sheet.base
	nl.lua_files = lua_files_dir(src)
	nl.local = sch_models(d, sim, nl.base)
	nl.nets = nets_build(src, nl.options.net_prefix)
	append(&nl.warnings, ..nl.nets.warnings[:])
	names_check(nl, d, sim)
	check_pins(nl, d)
	check_models(nl, d, sim)
	nodes := make([dynamic]string, context.temp_allocator)
	for p in sheet_ports(src) {
		n := nl.nets.names[nl.nets.flag_net[p.flag]]
		if n == "0" do append(&nl.errors, tcat("the port ", p.name, " is connected to ground"))
		else if slice.contains(nodes[:], n) {
			append(&nl.errors, tcat("the port ", p.name, " is on the net of another port (", n, ")"))
		}
		append(&nodes, n)
	}
	return netlist_values(nl, d, sim, 0), nodes[:], ps[:], outer
}

// Back to the schematic outside; what was said about the block names its file.
sheet_leave :: proc(nl: ^Netlist, outer: Sheet_Outer) {
	from := tcat(base_name(nl.sheet.sheet.path), ": ")
	named :: proc(list: ^[dynamic]string, first: int, from: string) {
		added := slice.clone(list[first:], context.temp_allocator)
		resize(list, first)
		for t in added do add_unique(list, tcat(from, t))
	}
	named(&nl.errors, outer.errors, from)
	named(&nl.warnings, outer.warnings, from)
	nl.sheet, nl.sch, nl.nets, nl.local = outer.sheet, outer.sch, outer.nets, outer.local
	nl.base, nl.lua_files = outer.base, outer.lua_files
}

// A block's .subckt line.
sheet_header :: proc(nl: ^Netlist, ports: []string, params: [][2]string) -> string {
	return tcat(
		".subckt ", nl.sheet.name, " ", strings.join(ports, " ", context.temp_allocator), sheet_params_text(params),
	)
}

// ---- copies in the schematic

// The schematics s's parts are blocks of, copied into it: from their files; a copy it has of one
// that is not here stays (old).
sheets_embed :: proc(s: ^Schematic, base_dir: string, old: []Embedded_Model) {
	outer: for &c in s.comps {
		sym := block_symbol(&c)
		if sym == nil do continue
		for e in s.embedded_sheets do if sheet_copy_is(e, sym.schematic) do continue outer
		if p := sheet_file(sym.schematic, base_dir); len(p) > 0 {
			t, ok := read_text(p, context.temp_allocator)
			if !ok do continue
			v, err := edn_parse(t, context.temp_allocator)
			if len(err) > 0 || !edn_has(v, "vspice-schematic") do continue
			append(&s.embedded_sheets, Embedded_Model{
				name = strings.clone(sheet_ref_saved(sym.schematic, base_dir)), from = strings.clone(base_name(p)),
				text = strings.clone(edn_to_string(v)),
			})
			continue
		}
		for e in old do if sheet_copy_is(e, sym.schematic) {
			append(&s.embedded_sheets, Embedded_Model{
				name = strings.clone(e.name), from = strings.clone(e.from), text = strings.clone(e.text),
			})
		}
	}
}

// ---- its symbol

SHEET_NO_PORTS :: "The schematic has no ports yet: they become the symbol's pins."

// The symbol of the schematic s in the file path: the one the library has (have), else a new one, a
// box with a pin for each port. e: the schematic's entry. fresh: a new one of this name in any case.
sheet_symbol :: proc(s: ^Schematic, sim: ^Simulator_Def, path: string, fresh := "") -> (
	e: Lib_Entry, have: ^Symbol, sym: Symbol,
) {
	ref, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	e = sheet_entry(s, sim, ref)
	if len(fresh) == 0 do for i in 0 ..< len(symbols) {
		// (a symbol of the index does not say its schematic until it is read: by its value first)
		if value_name(symbols[i].value) != e.name do continue
		symbol_ready(&symbols[i])
		at := symbols[i].schematic
		if len(at) == 0 do continue
		// (its own file where that is; not one of the same name in another folder)
		if (abs_path(at) if is_abs(at) && file_exists(at) else sheet_file(at, dir_of(path))) == path {
			return e, &symbols[i], {}
		}
	}
	// a name no other symbol has
	name := fresh if len(fresh) > 0 else e.name
	for k := 2; len(fresh) == 0 && symbol_find_index(name) != nil; k += 1 do name = fmt.tprintf("%s_%d", e.name, k)
	m, _ := edn_parse(auto_symbol(&e, name, base_name(path), box_only = true, value = e.name), context.temp_allocator)
	sym, _ = symbol_from_edn(m, "", name)
	sym.schematic = ref
	sym.category = "Schematics"
	sym.desc = fmt.tprintf("%s – the schematic %s", name, base_name(path))
	return
}

// After a save by hand: when the schematic has a symbol whose pins are not its ports, asks whether the
// symbol is to follow. "Not now" is asked again only when the ports change again.
sheet_symbol_check :: proc(d: ^Doc) {
	@(static) id: int
	if app.dlg.kind != .None || app.quitting || file_ext_lower(d.path) != "edn" do return
	if len(sheet_ports(&d.sch)) == 0 do return
	e, have, _ := sheet_symbol(&d.sch, doc_sim(d), d.path)
	if have == nil do return
	missing, left := sheet_pins_differ(e.ports, have)
	if len(missing) == 0 && len(left) == 0 {
		set_str(&d.pins_kept, "")
		return
	}
	lines := make([dynamic]string, context.temp_allocator)
	if len(missing) > 0 do append(&lines, tcat("New ports: ", strings.join(missing, ", ", context.temp_allocator)))
	if len(left) > 0 do append(&lines, tcat("No longer ports: ", strings.join(left, ", ", context.temp_allocator)))
	text := strings.join(lines[:], "\n", context.temp_allocator)
	if text == d.pins_kept do return
	set_str(&d.pins_kept, text)
	id = d.id
	confirm("The ports changed", tcat(
		text, "\n\nUpdate the symbol ", have.name, "? New ports get a pin, the pins of old ones go, and the rest " +
		"stays as you drew it.",
	), "Update", proc() {
		if i := doc_index(id); i >= 0 do sheet_symbol_follow(app.docs[i])
	}, cancel_label = "Not now")
}

// The symbol of a schematic updated to its ports and saved; one open in the symbol editor with changes
// of its own is left there to be saved by hand.
@(private = "file")
sheet_symbol_follow :: proc(d: ^Doc) {
	e, have, _ := sheet_symbol(&d.sch, doc_sim(d), d.path)
	if have == nil do return
	name := strings.clone(have.name, context.temp_allocator)
	open, changed := false, false
	for t in editors do if t.kind == .Symbol && (^Symed)(t).orig == name do open, changed = true, t.dirty
	symed_open(have, entry = &e)
	t, ok := editor_shown()
	if !ok || t.kind != .Symbol do return
	if changed {
		status(tcat("the symbol ", name, " has the new pins: press Save when you are done with it"))
		return
	}
	if !symed_save() do return // (its message says why)
	if open do editor_tabs_hide()
	else do editor_close(t)
	status(tcat("the symbol ", name, " has a pin for each port; check the wires where it is used"))
}

// The symbol of the open schematic, in the symbol editor: a new one, or the one it has, its pins
// following the ports.
sheet_symbol_edit :: proc(d: ^Doc) {
	TITLE :: "Create symbol"
	if len(d.path) == 0 || file_ext_lower(d.path) != "edn" {
		message(TITLE, "Save the schematic first: its symbol names its file.")
		return
	}
	if len(sheet_ports(&d.sch)) == 0 {
		message(
			TITLE,
			SHEET_NO_PORTS + "\n\nPlace a net label (Place › Net label…) on each net to connect from outside and set " +
			"its Port to Input, Output or In/out; for a label that is there, double-click it.",
		)
		return
	}
	e, have, sym := sheet_symbol(&d.sch, doc_sim(d), d.path)
	symed_open(have if have != nil else &sym, entry = &e)
}

// ---- its inside, in the results of the circuit it is in

// A schematic as it is in a circuit: the circuit itself (up nil), or one of its blocks.
Sheet_Place :: struct {
	sch:      ^Schematic,
	base:     Sch_Base,
	file:     string, // a block's: its schematic's file ("": the copy in the one outside)
	refs:     string, // the block as parts name it, "X1.X2" ("": the circuit)
	path:     []string, // the same as the netlist's elements (X1, XA2)
	up:       ^Sheet_Place, // the schematic it is a part of
	comp:     int, // the part it is there
}

doc_place :: proc(d: ^Doc) -> Sheet_Place {return {sch = &d.sch, base = editor_base(d.path)}}

// The block that part ci of a place is.
sheet_place_comp :: proc(at: Sheet_Place, ci: int, sim: ^Simulator_Def) -> (in_: Sheet_Place, ok: bool) {
	c := &at.sch.comps[ci]
	sym := block_symbol(c)
	if sym == nil do return
	sh, err := sheet_find(at.sch, sym.schematic, at.base)
	if len(err) > 0 do return
	path := make([]string, len(at.path) + 1, context.temp_allocator)
	copy(path, at.path)
	path[len(at.path)] = sheet_element(c, sym, sim)
	return {
		sch = sh.sch, base = sh.base, file = "" if sh.copy else sh.path,
		refs = tcat(at.refs, "." if len(at.refs) > 0 else "", c.ref), path = path,
		up = new_clone(at, context.temp_allocator), comp = ci,
	}, true
}

// The name of a block's element in the results.
@(private = "file")
sheet_element :: proc(c: ^Comp, sym: ^Symbol, sim: ^Simulator_Def) -> string {
	return ENGINES[sim.engine if sim != nil else .Other].instance(c.ref, sym)
}

// name from the block it starts with on: "x1.x2.mid" is mid in the block X2 of X1 (a part's name,
// or its element's); what no block is named after stays in the name.
sheet_place_in :: proc(at: Sheet_Place, name: string, sim: ^Simulator_Def) -> (Sheet_Place, string) {
	at, name := at, name
	outer: for strings.contains_rune(name, '.') {
		for &c, ci in at.sch.comps {
			sym := block_symbol(&c)
			if sym == nil do continue
			n := 0
			for r in ([2]string{c.ref, sheet_element(&c, sym, sim)}) {
				if len(name) <= len(r) + 1 || name[len(r)] != '.' do continue
				if strings.equal_fold(name[:len(r)], r) do n = len(r) + 1
			}
			if n == 0 do continue
			in_, ok := sheet_place_comp(at, ci, sim)
			if !ok do return at, name
			at, name = in_, name[n:]
			continue outer
		}
		break
	}
	return at, name
}

// Where a net is in the results: a block's port is the net outside at its pin, up to where it is none.
sheet_place_net :: proc(at: Sheet_Place, net: string) -> (Sheet_Place, string) {
	at, net := at, net
	outer: for at.up != nil && net != "0" {
		ni := nets_build(at.sch, S.net_prefix)
		sym := block_symbol(&at.up.sch.comps[at.comp])
		if sym == nil do break
		for p in sheet_ports(at.sch) {
			// (its label, or another one on the same net)
			if !strings.equal_fold(p.name, net) && !strings.equal_fold(ni.names[ni.flag_net[p.flag]], net) do continue
			for pin, k in sym.pins do if sheet_pin_is(pin.name, p.name) {
				outside := nets_build(at.up.sch, S.net_prefix)
				net = outside.names[outside.pin_net[at.comp][k]]
				at = at.up^
				continue outer
			}
		}
		break
	}
	return at, net
}

// Whether a net of a block is one of all the circuit's: a .global line there or outside names it.
sheet_net_global :: proc(at: Sheet_Place, net: string, sim: ^Simulator_Def) -> bool {
	at := at
	for {
		for l in sheet_cards(at.sch, sim) do if directive_cmd(l) == ".global" {
			for w in strings.fields(l, context.temp_allocator)[1:] do if strings.equal_fold(w, net) do return true
		}
		if at.up == nil do return false
		at = at.up^
	}
}

// The lines of a schematic's directives for the simulator, each whole; not those in a .subckt.
@(private = "file")
sheet_cards :: proc(s: ^Schematic, sim: ^Simulator_Def) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for t in s.texts {
		if !t.directive do continue
		body, ok := directive_for(t.text, sim)
		if !ok || sim != nil && sim.dialect == .Vacask && body != t.text do continue
		depth := 0
		for l in split_lines(cards_joined(tcat("\n", body))) {
			outer := depth
			depth = subckt_depth(depth, l)
			if outer == 0 && depth == 0 && !is_blank(l) do append(&out, l)
		}
	}
	return out[:]
}

// The values of the parameters in a schematic as it is in its circuit: the circuit's, then its own
// .param lines, with what its part sets. One that Vspice cannot work out (a function, a random
// value), or that a .step changes, is not there.
sheet_param_values :: proc(at: Sheet_Place, sim: ^Simulator_Def) -> map[string]f64 {
	own := make(map[string]string, 16, context.temp_allocator)
	stepped := make([dynamic]string, context.temp_allocator)
	for l in sheet_cards(at.sch, sim) {
		switch cmd := directive_cmd(l); cmd {
		case ".param", ".params":
			rest := strings.trim_space(l)[len(cmd):]
			for a in param_assignments(param_with_equals(rest[:inline_comment_at(rest)])) do own[lower(a[0])] = a[1]
		case ".step": if at.up == nil do append(&stepped, ..strings.fields(lower(l), context.temp_allocator))
		}
	}
	values := make(map[string]f64, 16, context.temp_allocator)
	set := make(map[string]bool, 16, context.temp_allocator)
	if at.up != nil {
		top := at.up^
		for top.up != nil do top = top.up^
		values = sheet_param_values(top, sim)
		outside := sheet_param_values(at.up^, sim)
		for k in own do delete_key(&values, k)
		for a in sheet_args(at.up.sch.comps[at.comp].value) {
			name := lower(a[0])
			set[name] = true
			delete_key(&values, name)
			if v, ok := expr_number(a[1], outside); ok do values[name] = v
		}
	}
	for changed := true; changed; {
		changed = false
		for k, text in own {
			if k in values || k in set || slice.contains(stepped[:], k) do continue
			// (not yet, when it uses one that has no value yet)
			if v, ok := expr_number(text, values); ok {
				values[k] = v
				changed = true
			}
		}
	}
	return values
}

// What a part's value gives a block's parameters: "filter Rf=2k" is Rf, 2k.
@(private = "file")
sheet_args :: proc(value: string) -> [][2]string {
	v := strings.trim_space(value)
	sp := strings.index_any(v, " \t")
	if sp < 0 do return nil
	rest := strings.trim_space(v[sp:])
	if n := strings.index_any(rest, " \t"); n > 0 && is_params_keyword(rest[:n]) do rest = strings.trim_space(rest[n:])
	return param_assignments(param_with_equals(rest))
}

// A value with its {expressions} as numbers: "{Rf}" is 2 kΩ where Rf is 2k. "" when it has none, or
// one is not known.
param_value_shown :: proc(value, unit: string, params: map[string]f64) -> string {
	v := strings.trim_space(value)
	if !strings.contains_rune(v, '{') do return ""
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(v); {
		if v[i] != '{' {
			strings.write_byte(&b, v[i])
			i += 1
			continue
		}
		end := group_end(v, i)
		x, ok := expr_number(v[i:end], params)
		if !ok do return ""
		if i == 0 && end == len(v) do return fmt_eng(x, unit, 5)
		s, _ := strings.remove_all(fmt_eng(x, "", 5), " ", context.temp_allocator)
		strings.write_string(&b, s)
		i = end
	}
	return strings.to_string(b)
}

// ---- in the GUI

// A block's schematic opened from the circuit it is in: its values, probes, operating point and
// waveforms are those it has there.
Doc_Block :: struct {
	circuit: int, // the circuit's schematic (Doc.id; 0: the tab is a schematic of its own)
	refs:    string, // the block in it, "X1.X2"
	seen:    int, // app.changes when the rest was read
	params:  map[string]f64,
	op:      [dynamic]Op_Value, // with this schematic's names, the expressions the circuit's
}

// The schematic whose run and waveforms go with d: the circuit d is shown as a block of, else d.
doc_circuit :: proc(d: ^Doc) -> ^Doc {
	if d != nil && d.block.circuit != 0 do for x in app.docs do if x.id == d.block.circuit do return x
	return d
}

in_circuit :: proc(d: ^Doc) -> bool {return doc_circuit(d) != d}

// A net or part of d as the circuit's results name it: "mid" is "X1.mid".
doc_name :: proc(d: ^Doc, name: string) -> string {
	return tcat(d.block.refs, ".", name) if in_circuit(d) && name != "0" else name
}

// d a schematic of its own again.
doc_block_leave :: proc(d: ^Doc) {
	op_values_delete(&d.block.op)
	doc_block_params_delete(d)
	delete(d.block.refs)
	d.block = {}
}

@(private = "file")
doc_block_params_delete :: proc(d: ^Doc) {
	for k in d.block.params do delete(k)
	delete(d.block.params)
	d.block.params = nil
}

// Once a frame: what d shows of its circuit read again after a change. A block that is not there any
// more (deleted, renamed, another file) is left.
doc_block_refresh :: proc(d: ^Doc) {
	if d.block.circuit == 0 || d.block.seen == app.changes do return
	top := doc_circuit(d)
	at := Sheet_Place{}
	if top != d do at, _ = sheet_place_in(doc_place(top), tcat(d.block.refs, ".x"), doc_sim(top))
	if top == d || at.file != d.path || !strings.equal_fold(at.refs, d.block.refs) {
		status(tcat(d.block.refs, " is not a block of its circuit any more: its schematic is shown by itself"))
		doc_block_leave(d)
		return
	}
	d.block.seen = app.changes
	doc_block_params_delete(d)
	for k, v in sheet_param_values(at, doc_sim(top)) do d.block.params[strings.clone(k)] = v
	op_values_delete(&d.block.op)
	d.block.op = op_values_read(&top.run, &d.sch, &top.sch, doc_sim(top), tcat(d.block.refs, "."))
}

// Shows the schematic of a place in a circuit, as it is there.
@(private = "file")
sheet_show :: proc(top: ^Doc, at: Sheet_Place) {
	if at.up == nil || at.file == top.path {
		if i := doc_index(top.id); i >= 0 do app.cur = i
		editor_tabs_hide()
		return
	}
	id, refs := top.id, strings.clone(at.refs)
	defer delete(refs)
	if !open_file(at.file) do return
	d := doc()
	if d == nil || d.path != at.file || d.id == id do return
	doc_block_leave(d)
	d.block = {circuit = id, refs = strings.clone(refs), seen = -1}
	doc_block_refresh(d)
	status(fmt.tprintf("%s as %s of %s", base_name(d.path), refs, doc_name_shown(doc_circuit(d))))
}

@(private = "file")
doc_name_shown :: proc(d: ^Doc) -> string {return base_name(d.path) if len(d.path) > 0 else "the circuit"}

// Opens the schematic of a part that is a block, as it is in the circuit shown.
sheet_open :: proc(d: ^Doc, ci: int) {
	c := &d.sch.comps[ci]
	sym := block_symbol(c)
	if sym == nil {
		status(tcat(c.ref, " is not a block with a schematic"), true)
		return
	}
	p := sheet_file(sym.schematic, dir_of(d.path))
	if len(p) == 0 {
		_, err := sheet_find(&d.sch, sym.schematic, editor_base(d.path))
		status(tcat(
			c.ref, ": ", base_name(sym.schematic), " is not here",
			"; the copy saved in this schematic is simulated" if len(err) == 0 else "",
		), true)
		return
	}
	top := doc_circuit(d)
	at, _ := sheet_place_in(doc_place(top), tcat(doc_name(d, c.ref), ".x"), doc_sim(top))
	probing := d.tool == .Probe
	if at.file == p do sheet_show(top, at)
	else do open_file(p)
	if x := doc(); probing && x != nil && x.path == p do tool_set(x, .Probe)
}

// Back from a block to the schematic it is a part of.
sheet_open_parent :: proc(d: ^Doc) {
	if !in_circuit(d) {
		status("this schematic is not shown as a block: right-click a block › Open its schematic", true)
		return
	}
	top := doc_circuit(d)
	at, _ := sheet_place_in(doc_place(top), tcat(d.block.refs, ".x"), doc_sim(top))
	sheet_show(top, at.up^ if at.up != nil else at)
}

// The line over a block's schematic: which block it is, back to where it is, its own schematic.
draw_block_bar :: proc(d: ^Doc, r: Rect) {
	r := r
	editor_bar_begin(&r)
	top := doc_circuit(d)
	own := bar_button(
		&r, "block.own", "By itself", true, tip = "Show it as a schematic of its own, with its own values and runs",
	)
	back := bar_button(
		&r, "block.back", "Back", tip = with_keys("Back to the schematic this block is in", "view/parent-schematic"),
	)
	text := fmt.tprintf("%s of %s: its values, probes and waveforms there", d.block.refs, doc_name_shown(top))
	text_in(r, fit_text(text, r.w - 16, fs(0.9)), th.muted, 0, fs(0.9), 8)
	if own do doc_block_leave(d)
	else if back do sheet_open_parent(d)
}
