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
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

// Command-line editing and queries, for scripts and AI agents: every command reads a
// schematic, prints EDN (or JSON with --json), and edits the file in place (or writes -o).
//   --check --get --set --add --remove --connect --set-panes --do --list

CLI_HELP :: `editing and queries (output EDN; --json for JSON, --text for text; -o out.edn writes
a copy instead of changing the file):
  vspice --new <file.edn> [--sim ID] [--force]  an empty schematic
  vspice --check <file>                     problems that stop a run (exit 1 when there are errors)
  vspice --get <file> [REF]                 parts, pins and their nets, wires, labels, directives
  vspice --set <file> REF.FIELD=VALUE …     FIELD: value ref at=x,y rot=0..3 mirror=true|false, lib
                                           (the library file the model is from: Diodes_MOSFETs.lib;
                                           empty: the one its name finds), or a template
                                           attribute; simulator=<id> for the schematic
  vspice --add <file> <symbol> [REF] [--value V] [--lib FILE] [--at x,y] [--rot N] [--mirror]
  vspice --add <file> ground|label [NAME] (--at x,y | --to REF.PIN) [--port in|out|inout]
                                           --port: the label is a pin of the schematic's symbol
  vspice --make-symbol <file> [--force]     the schematic's symbol, a pin for each port, into your
                                           symbols: a block to --add to other schematics
                                           (--force: a new box in place of the one it has)
  vspice --add <file> directive|comment "<text>" [--at x,y]
  vspice --add <file> wire x1,y1 x2,y2
  vspice --remove <file> REF|wire:N|label:N|directive:N|comment:N …
  vspice --connect <file> REF.PIN REF.PIN … [--net NAME]
                                           a wire when the pins line up with nothing between,
                                           else a net label on each pin
  vspice --set-panes <file> "EXPR, EXPR" "EXPR" … [--plot tran|ac|dc|noise|fra]
                                           the waveform panes saved with it: a pane per argument,
                                           its traces separated by commas
  vspice --do <file> <action> [REF …]       a menu action without the GUI: edit/rotate edit/mirror
                                           edit/delete view/netlist sim/run file/export-netlist <out>
                                           sim/load-results (the last run's results, as --run lists
                                           them, without running again)
  vspice --do <file> file/export-pdf [out.pdf] [--parts schematic,waveforms,…] [--trace EXPR]…
                                           [--no-run | --last-results] [--theme] [--letter]
                                           a PDF of the schematic and its waveforms (run first
                                           unless --no-run; --last-results: the last run's,
                                           without running again), by default in its results folder;
                                           parts: schematic waveforms simulation simulators
                                           measurements values parts netlist log
  vspice --list symbols [text]|actions|simulators|models [kind]
                                           text: the symbols whose name, description or
                                           category has it; kind: the models of a kind
pins: REF.NAME or REF.N (1 = the first pin); coordinates in schematic units (grid 16)
--: what follows is text, not options: --add <file> --at 0,64 -- comment "--value"
exit codes: 0 ok, 1 problems found / run failed, 2 usage, 3 file error, 4 simulator missing
`

// Value flags take the next argument.
@(private = "file")
VALUE_FLAGS :: [?]string{
	"--at", "--rot", "--value", "--lib", "--net", "--to", "-o", "--sim", "--csv", "--trace", "--from", "--plot",
	"--parts", "--inputs", "--outputs", "--params", "--port",
}

value_flag :: proc(a: string) -> bool {
	for f in VALUE_FLAGS do if a == f do return true
	return false
}

// A command's argument: a flag, with its value when it takes one, or a word (a file, a text …).
@(private = "file")
Cli_Arg :: struct {
	text, value: string,
	is_flag:     bool,
	no_value:    bool, // a value flag at the end
}

// The arguments as they were meant: a flag's value is never a flag itself, and after "--" there are
// only words. A flag is one word: a comment's text such as "-- output stage --" is none.
@(private = "file")
cli_args :: proc(args: []string) -> []Cli_Arg {
	out := make([dynamic]Cli_Arg, 0, len(args), context.temp_allocator)
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		if a == "--" {
			for w in args[i + 1:] do append(&out, Cli_Arg{text = w})
			break
		}
		x := Cli_Arg{text = a}
		if value_flag(a) {
			x.is_flag = true
			i += 1
			if i < len(args) do x.value = args[i]
			else do x.no_value = true
		}
		if strings.has_prefix(a, "--") && len(a) > 2 && is_ident_start(a[2]) && !strings.contains_any(a, " \t\n") {
			x.is_flag = true
		}
		append(&out, x)
	}
	return out[:]
}

@(private = "file")
flag_value :: proc(args: []string, name: string) -> (string, bool) {
	vs := flag_values(args, name)
	if len(vs) == 0 do return "", false
	return vs[0], true
}

// Every value of a flag that may repeat.
@(private = "file")
flag_values :: proc(args: []string, name: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for a in cli_args(args) do if a.is_flag && a.text == name {
		if a.no_value do cli_usage(tcat(name, " needs a value"))
		append(&out, a.value)
	}
	return out[:]
}

@(private = "file")
has_flag :: proc(args: []string, name: string) -> bool {
	for a in cli_args(args) do if a.is_flag && a.text == name do return true
	return false
}

// The arguments that are not flags or flag values.
@(private = "file")
positional :: proc(args: []string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for a in cli_args(args) do if !a.is_flag do append(&out, a.text)
	return out[:]
}

// Stops at a flag that what does not have: taken for none, a text that looks like one ("--value")
// would be lost, and the next argument saved in its place.
@(private = "file")
flags_only :: proc(args: []string, what: string, flags: []string) {
	for a in cli_args(args) do if a.is_flag && a.text != "-o" && !slice.contains(flags, a.text) {
		cli_usage(tcat(what, " has no option ", a.text, " (a text that starts with -- goes after a -- of its own: ",
			"--add file.edn --at 0,64 -- comment \"", a.text, "\")"))
	}
}

// The simulator of a command: --sim, else the schematic's, else the default.
cli_sim :: proc(sch: ^Schematic, args: []string) -> ^Simulator_Def {
	id := sch.simulator if len(sch.simulator) > 0 else S.simulator
	for a in cli_args(args) do if a.is_flag && a.text == "--sim" && !a.no_value do id = a.value
	sim := simulator_def(id)
	if sim == nil {
		cli_fail(EXIT_USAGE, "usage", fmt.tprintf("unknown simulator \"%s\" (vspice --list simulators)", id))
	}
	return sim
}

// The schematic a command works on; the command fails when it cannot be read.
cli_load :: proc(path: string) -> Schematic {
	if !file_exists(path) do cli_fail(EXIT_FILE, "file", tcat("no such file: ", path))
	sch, _, err := load_schematic_file(path)
	if len(err) > 0 do cli_fail(EXIT_FILE, "parse", err)
	return sch
}

@(private = "file")
cli_save :: proc(sch: ^Schematic, path: string, args: []string) -> string {
	out := path
	if o, ok := flag_value(args, "-o"); ok do out = o
	if file_ext_lower(out) != "edn" {
		cli_fail(EXIT_USAGE, "usage", tcat("Vspice saves schematics as .edn, not ", out, " (use -o out.edn)"))
	}
	sch_embed(sch, dir_of(abs_path(out)))
	if !write_edn(out, sch_to_edn(sch)) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", out))
	return out
}

XY_MAX :: 100_000_000

// A part's rotation as typed: quarter turns.
@(private = "file")
parse_rot :: proc(s: string) -> u8 {
	n, ok := strconv.parse_int(s)
	if !ok do cli_usage("rot is 0..3 (quarter turns clockwise)")
	return u8(((n % 4) + 4) % 4)
}

@(private = "file")
parse_xy :: proc(s: string) -> P {
	f := strings.split(s, ",", context.temp_allocator)
	if len(f) != 2 do cli_usage(tcat("a point is x,y, not ", s))
	x, ok1 := strconv.parse_f64(strings.trim_space(f[0]))
	y, ok2 := strconv.parse_f64(strings.trim_space(f[1]))
	if !ok1 || !ok2 do cli_usage(tcat("a point is x,y, not ", s))
	// (far beyond any drawing; sums of two such points still fit an i32; written so that a NaN is refused)
	if !(abs(x) <= XY_MAX && abs(y) <= XY_MAX) {
		cli_usage(fmt.tprintf("a point's x and y are between -%d and %d, not %s", XY_MAX, XY_MAX, s))
	}
	return {i32(x), i32(y)}
}

find_comp :: proc(s: ^Schematic, ref: string) -> int {
	for c, i in s.comps do if strings.equal_fold(c.ref, ref) do return i
	return -1
}

// REF.PIN (pin name, or its number from 1) → part, pin, position.
@(private = "file")
parse_pin :: proc(s: ^Schematic, spec: string) -> (ci: int, k: int, at: P) {
	dot := strings.last_index_byte(spec, '.')
	if dot <= 0 do cli_usage(tcat("a pin is REF.PIN (R1.1, Q1.B), not ", spec))
	ci = find_comp(s, spec[:dot])
	if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", spec[:dot]))
	c := &s.comps[ci]
	sym := symbol_find(c.sym)
	if sym == nil do cli_fail(EXIT_PROBLEMS, "not-found", tcat(c.ref, ": unknown symbol ", c.sym))
	pn := spec[dot + 1:]
	k = -1
	for p, i in sym.pins do if strings.equal_fold(p.name, pn) do k = i
	if k < 0 {
		if n, ok := strconv.parse_int(pn); ok && n >= 1 && n <= len(sym.pins) do k = n - 1
	}
	if k < 0 {
		names := make([dynamic]string, context.temp_allocator)
		for p in sym.pins do append(&names, p.name)
		cli_fail(EXIT_PROBLEMS, "not-found", fmt.tprintf(
			"%s has no pin %s (pins: %s, or 1..%d)", c.ref, pn, strings.join(names[:], " ", context.temp_allocator),
			len(sym.pins),
		))
	}
	return ci, k, comp_pin(c, sym, k)
}

@(private = "file")
em_p :: proc(p: P) {em_vec(); em_int(int(p.x)); em_int(int(p.y)); em_vec_end()}

// One part as a map (with its pins and their nets).
@(private = "file")
em_comp :: proc(s: ^Schematic, ni: ^Net_Info, ci: int) {
	c := &s.comps[ci]
	sym := symbol_find(c.sym)
	em_map()
	em_key("ref"); em_str(c.ref)
	em_key("symbol"); em_str(c.sym)
	em_key("value"); em_str(c.value)
	if len(c.lib) > 0 {em_key("lib"); em_str(c.lib)}
	if sym != nil {em_key("description"); em_str(sym.desc)}
	em_key("at"); em_p(c.pos)
	em_key("rot"); em_int(int(c.rot))
	em_key("mirror"); em_bool(c.mirror)
	em_key("show-params"); em_bool(c.show_params)
	if len(c.attrs) > 0 {
		em_key("attrs"); em_map()
		for a in c.attrs {em_skey(a.key); em_str(a.val)}
		em_map_end()
	}
	if sym != nil {
		em_key("pins"); em_vec()
		for p, k in sym.pins {
			em_map()
			em_key("name"); em_str(p.name)
			em_key("n"); em_int(k + 1)
			em_key("at"); em_p(comp_pin(c, sym, k))
			net := -1
			if ci < len(ni.pin_net) && k < len(ni.pin_net[ci]) do net = ni.pin_net[ci][k]
			em_key("net"); if net >= 0 do em_str(ni.names[net]); else do em_nil()
			em_map_end()
		}
		em_vec_end()
	}
	em_map_end()
}

@(private = "file")
cli_get :: proc(path: string, args: []string) {
	s := cli_load(path)
	ni := nets_build(&s)
	pos := positional(args)
	em_begin()
	if len(pos) > 0 {
		ci := find_comp(&s, pos[0])
		if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", pos[0]))
		em_comp(&s, &ni, ci)
		em_print()
		return
	}
	em_map()
	em_key("file"); em_str(path)
	em_key("simulator"); em_str(s.simulator if len(s.simulator) > 0 else S.simulator)
	em_key("parts"); em_vec()
	for _, i in s.comps do em_comp(&s, &ni, i)
	em_vec_end()
	em_key("nets"); em_strs(ni.names[:])
	em_key("wires"); em_vec()
	for w, i in s.wires {
		em_map(); em_key("id"); em_str(fmt.tprintf("wire:%d", i + 1)); em_key("from"); em_p(w.a); em_key("to")
		em_p(w.b); em_map_end()
	}
	em_vec_end()
	em_key("labels"); em_vec()
	for f, i in s.flags {
		em_map(); em_key("id"); em_str(fmt.tprintf("label:%d", i + 1)); em_key("name")
		em_str("0 (ground)" if is_ground(f) else f.name); em_key("at"); em_p(f.pos)
		if f.port != .None {em_key("port"); em_str(PORT_NAMES[f.port])}
		em_map_end()
	}
	em_vec_end()
	nd, nc := 0, 0
	em_key("directives"); em_vec()
	for t in s.texts do if t.directive {
		nd += 1
		em_map(); em_key("id"); em_str(fmt.tprintf("directive:%d", nd)); em_key("text"); em_str(t.text); em_key("at")
		em_p(t.pos); em_map_end()
	}
	em_vec_end()
	em_key("comments"); em_vec()
	for t in s.texts do if !t.directive {
		nc += 1
		em_map(); em_key("id"); em_str(fmt.tprintf("comment:%d", nc)); em_key("text"); em_str(t.text); em_key("at")
		em_p(t.pos); em_map_end()
	}
	em_vec_end()
	em_map_end()
	em_print()
}

@(private = "file")
cli_check :: proc(path: string, args: []string) {
	if !file_exists(path) do cli_fail(EXIT_FILE, "file", tcat("no such file: ", path))
	s, warn, err := load_schematic_file(path)
	if len(err) > 0 do cli_fail(EXIT_FILE, "parse", err)
	sim := cli_sim(&s, args)
	nl := netlist_build(&s, sim, "check", {dir = dir_of(abs_path(path))})
	errors := make([dynamic]string, context.temp_allocator)
	warnings := make([dynamic]string, context.temp_allocator)
	for e in nl.errors do append(&errors, e)
	// the file's own warnings (an import's); an unknown symbol is the netlist's error already
	for w in warn do if !slice.contains(errors[:], w) do append(&warnings, w)
	for w in nl.warnings do append(&warnings, w)
	if out_fmt == .Text {
		for e in errors do fmt.println("error:", e)
		for w in warnings do fmt.println("warning:", w)
		if len(errors) == 0 do fmt.println("no errors")
	} else {
		em_begin()
		em_map()
		em_key("file"); em_str(path)
		em_key("simulator"); em_str(sim.id)
		em_key("ok"); em_bool(len(errors) == 0)
		em_key("errors"); em_strs(errors[:])
		em_key("warnings"); em_strs(warnings[:])
		em_key("parts"); em_int(len(s.comps))
		em_key("nets"); em_int(len(nl.nets.names))
		em_map_end()
		em_print()
	}
	if len(errors) > 0 do os.exit(EXIT_PROBLEMS)
}

@(private = "file")
cli_set :: proc(path: string, args: []string) {
	s := cli_load(path)
	pos := positional(args)
	if len(pos) == 0 do cli_usage("--set needs REF.FIELD=VALUE (e.g. R1.value=2k)")
	for a in pos {
		eq := strings.index_byte(a, '=')
		if eq <= 0 do cli_usage(tcat("expected REF.FIELD=VALUE, not ", a))
		lhs, val := a[:eq], a[eq + 1:]
		if strings.equal_fold(lhs, "simulator") {
			if simulator_def(val) == nil do cli_fail(EXIT_PROBLEMS, "not-found", tcat("unknown simulator ", val))
			set_str(&s.simulator, val)
			continue
		}
		dot := strings.index_byte(lhs, '.')
		if dot <= 0 do cli_usage(tcat("expected REF.FIELD=VALUE, not ", a))
		ci := find_comp(&s, lhs[:dot])
		if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", lhs[:dot]))
		c := &s.comps[ci]
		field := lhs[dot + 1:]
		switch lower(field) {
		case "value": comp_set_value(c, val)
		case "lib": set_str(&c.lib, val)
		case "ref", "name":
			if j := find_comp(&s, val); j >= 0 && j != ci {
				cli_fail(EXIT_PROBLEMS, "exists", tcat("there is already a part ", val))
			}
			set_str(&c.ref, val)
		case "at", "pos": c.pos = parse_xy(val)
		case "rot": c.rot = parse_rot(val)
		case "mirror": c.mirror = val == "true" || val == "1" || val == "yes"
		case "show-params": c.show_params = val == "true" || val == "1" || val == "yes"
		case:
			found := false
			for &at in c.attrs do if at.key == field {
				set_str(&at.val, val)
				found = true
			}
			if !found do append(&c.attrs, Attr{strings.clone(field), strings.clone(val)})
		}
	}
	wires_cleanup(&s)
	out := cli_save(&s, path, args)
	em_begin(); em_map(); em_key("file"); em_str(out); em_key("changed"); em_strs(pos); em_map_end(); em_print()
}

// A free spot to the right of everything (when --at is not given).
@(private = "file")
free_spot :: proc(s: ^Schematic) -> P {
	if len(s.comps) == 0 && len(s.wires) == 0 do return {0, 0}
	mx, my: i32 = -1 << 30, 1 << 30
	for c in s.comps {
		hi := c.pos.x
		if sym := symbol_find(c.sym); sym != nil {
			hi += i32(max(abs(sym.hi.x), abs(sym.lo.x), abs(sym.hi.y), abs(sym.lo.y)))
		}
		mx = max(mx, hi)
		my = min(my, c.pos.y)
	}
	for w in s.wires {mx = max(mx, w.a.x, w.b.x); my = min(my, w.a.y, w.b.y)}
	g := i32(max(S.grid, 1))
	return snap_to({f32(mx + 4 * g), f32(my)}, int(g))
}

// The schematic's symbol into the user's symbols, as Symbols › Create symbol from schematic… and Save.
@(private = "file")
cli_make_symbol :: proc(file: string, args: []string) {
	path := abs_path(file)
	if file_ext_lower(path) != "edn" do cli_fail(EXIT_USAGE, "usage", "--make-symbol takes a Vspice schematic (.edn)")
	s := cli_load(path)
	if len(sheet_ports(&s)) == 0 {
		cli_fail(EXIT_PROBLEMS, "ports", tcat(
			SHEET_NO_PORTS, " Add them: vspice --add ", file, " label NAME --to REF.PIN --port in|out|inout",
		))
	}
	e, have, sym := sheet_symbol(&s, cli_sim(&s, args), path)
	if have != nil {
		missing, left := sheet_pins_differ(e.ports, have)
		if len(missing) + len(left) > 0 && !has_flag(args, "--force") {
			cli_fail(EXIT_PROBLEMS, "exists", fmt.tprintf(
				"the schematic has the symbol %s, whose pins are not its ports (without a pin: %s; no port: %s). " +
				"Correct: Symbols › Create symbol from schematic… in the GUI, or --force to replace it by a new box",
				have.name,
				strings.join(missing, ", ", context.temp_allocator) if len(missing) > 0 else "none",
				strings.join(left, ", ", context.temp_allocator) if len(left) > 0 else "none",
			))
		}
		if has_flag(args, "--force") {
			name := strings.clone(have.name)
			_, _, sym = sheet_symbol(&s, cli_sim(&s, args), path, fresh = name)
		} else do sym = have^
	}
	if have == nil || has_flag(args, "--force") {
		dir := user_symbols_dir()
		os.make_directory_all(dir)
		if err := symbol_file_put(path_join(dir, "my-symbols.edn"), my_symbols_head(), {sym.name}, {
			symbol_to_edn(&sym),
		}); len(err) > 0 {
			cli_fail(EXIT_FILE, "write", err)
		}
	}
	em_begin(); em_map(); em_key("symbol"); em_str(sym.name); em_key("value"); em_str(sym.value)
	em_key("pins"); em_vec()
	for p in sym.pins do em_str(p.name)
	em_vec_end(); em_map_end(); em_print()
}

@(private = "file")
cli_add :: proc(path: string, args: []string) {
	s := cli_load(path)
	pos := positional(args)
	if len(pos) == 0 do cli_usage("--add needs what to add: a symbol name, ground, label, directive, comment or wire")
	what := pos[0]
	switch lower(what) {
	case "ground", "gnd", "directive", "comment": flags_only(args, what, {"--at", "--to"})
	case "label": flags_only(args, what, {"--at", "--to", "--port"})
	case "wire": flags_only(args, what, {})
	case: flags_only(args, "a part", {"--value", "--lib", "--at", "--to", "--rot", "--mirror"})
	}
	at := free_spot(&s)
	if v, ok := flag_value(args, "--at"); ok do at = parse_xy(v)
	if v, ok := flag_value(args, "--to"); ok {
		_, _, p := parse_pin(&s, v)
		at = p
	}
	added := ""
	wire: Maybe(Wire) // a wire: its ends in the reply, in place of at
	switch lower(what) {
	case "ground", "gnd":
		append(&s.flags, Flag{name = strings.clone("0"), pos = at})
		added = "ground"
	case "label":
		if len(pos) < 2 do cli_usage("--add <file> label NAME (--at x,y | --to REF.PIN) [--port in|out|inout]")
		port := Port_Kind.None
		if v, ok := flag_value(args, "--port"); ok {
			known: bool
			port, known = enum_from_name(PORT_NAMES, lower(v))
			if !known do cli_usage(tcat("--port is in, out, inout or none, not ", v))
		}
		append(&s.flags, Flag{name = strings.clone(pos[1]), pos = at, port = port})
		added = pos[1]
	case "directive", "comment":
		if len(pos) < 2 do cli_usage(tcat("--add <file> ", what, " \"<text>\""))
		append(&s.texts, Text{pos = at, text = strings.clone(pos[1]), directive = lower(what) == "directive"})
		added = pos[1]
	case "wire":
		if len(pos) < 3 do cli_usage("--add <file> wire x1,y1 x2,y2")
		a, b := parse_xy(pos[1]), parse_xy(pos[2])
		append(&s.wires, Wire{a = a, b = b})
		wire = Wire{a = a, b = b}
		added = "wire"
	case:
		sym := symbol_find(what)
		if sym == nil {
			for &x in symbols {
				if strings.equal_fold(x.name, what) || strings.equal_fold(part_short_name(&x), what) do sym = &x
			}
			symbol_ready(sym)
		}
		if sym == nil do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no symbol ", what, " (vspice --list symbols)"))
		if sym.kind == .Ground {
			append(&s.flags, Flag{name = strings.clone("0"), pos = at})
			added = "ground"
			break
		}
		ref := next_ref(&s, sym.prefix)
		if len(pos) > 1 do ref = pos[1]
		if find_comp(&s, ref) >= 0 do cli_fail(EXIT_PROBLEMS, "exists", tcat("there is already a part ", ref))
		c := Comp{
			sym = strings.clone(sym.name), ref = strings.clone(ref), value = strings.clone(sym.value),
			lib = strings.clone(symbol_lib(sym)), pos = at, attrs = make([dynamic]Attr),
		}
		if v, ok := flag_value(args, "--value"); ok do comp_set_value(&c, v)
		if v, ok := flag_value(args, "--lib"); ok do set_str(&c.lib, v)
		if v, ok := flag_value(args, "--rot"); ok do c.rot = parse_rot(v)
		c.mirror = has_flag(args, "--mirror")
		append(&s.comps, c)
		if S.cut_through do cut_wires_at_part(&s, len(s.comps) - 1, slice.clone(s.wires[:], context.temp_allocator))
		added = ref
	}
	wires_cleanup(&s)
	out := cli_save(&s, path, args)
	ni := nets_build(&s)
	em_begin(); em_map()
	em_key("file"); em_str(out)
	em_key("added"); em_str(added)
	if w, ok := wire.?; ok {
		em_key("from"); em_p(w.a); em_key("to"); em_p(w.b)
	} else {
		em_key("at"); em_p(at)
	}
	if ci := find_comp(&s, added); ci >= 0 {em_key("part"); em_comp(&s, &ni, ci)}
	em_map_end(); em_print()
}

@(private = "file")
cli_remove :: proc(path: string, args: []string) {
	s := cli_load(path)
	pos := positional(args)
	if len(pos) == 0 do cli_usage("--remove needs REF, wire:N, label:N, directive:N or comment:N")
	// mark first, then delete (indices stay valid)
	for a in pos {
		if colon := strings.index_byte(a, ':'); colon > 0 {
			n, ok := strconv.parse_int(a[colon + 1:])
			if !ok || n < 1 do cli_usage(tcat("expected KIND:N, not ", a))
			kind := lower(a[:colon])
			found := false
			switch kind {
			case "wire": if n <= len(s.wires) {s.wires[n - 1].sel = true; found = true}
			case "label": if n <= len(s.flags) {s.flags[n - 1].sel = true; found = true}
			case "directive", "comment":
				k := 0
				for &t in s.texts do if t.directive == (kind == "directive") {
					k += 1
					if k == n {t.sel = true; found = true}
				}
			case: cli_usage(tcat("unknown kind ", kind))
			}
			if !found do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no ", a))
			continue
		}
		ci := find_comp(&s, a)
		if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", a))
		s.comps[ci].sel = true
	}
	d := headless_doc(&s)
	sch_delete_selection(d)
	out := cli_save(&d.sch, path, args)
	em_begin(); em_map(); em_key("file"); em_str(out); em_key("removed"); em_strs(pos); em_map_end(); em_print()
}

// The PDF of the schematic as the GUI exports it after opening the file and running it: the
// waveform viewer's traces saved in the file, those of its .plot directives and --trace. No out:
// in the schematic's results folder.
@(private = "file")
cli_export_pdf :: proc(path, out: string, args: []string) {
	s := cli_load(path)
	sim := cli_sim(&s, args)
	o := Pdf_Options{parts = PDF_PARTS_DEFAULT, theme = has_flag(args, "--theme"), letter = has_flag(args, "--letter")}
	if keys, ok := flag_value(args, "--parts"); ok {
		o.parts = {}
		for k in strings.split(keys, ",", context.temp_allocator) {
			p, known := pdf_part_of(strings.trim_space(k))
			if !known {
				names := make([dynamic]string, context.temp_allocator)
				for x in Pdf_Part do append(&names, PDF_PART_KEY[x])
				cli_usage(
					tcat("--parts: no part \"", k, "\" (", strings.join(names[:], " ", context.temp_allocator), ")"),
				)
			}
			o.parts += {p}
		}
	}
	d := headless_doc(&s)
	d.path = path
	d.sim_override = sim.id
	wave_init(&d.wave)
	doc_waves_load(d, d.sch.waves)
	if has_flag(args, "--last-results") {
		run_load(&d.run, &d.sch, {path = path}, sim)
		if d.run.state == .Failed do cli_fail(EXIT_PROBLEMS, "run", d.run.message)
		run_results(d)
	} else if !has_flag(args, "--no-run") {
		run_start(&d.run, &d.sch, {path = path}, sim)
		run_wait(&d.run)
		if d.run.state == .Done do run_results(d)
	}
	for e in flag_values(args, "--trace") do wave_add_trace(&d.wave, e, false)
	out := out
	if len(out) == 0 do out = pdf_default_path(d)
	data, skipped := pdf_export(d, o, has_flag(args, "--parts"))
	if !write_text(out, string(data)) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", out))
	em_begin(); em_map()
	em_key("file"); em_str(out)
	em_key("simulator"); em_str(sim.id)
	if d.run.state != .Idle {em_key("run"); em_str(d.run.message)}
	em_key("skipped"); em_strs(skipped)
	em_map_end(); em_print()
}

// The analyses a waveform setup may show (plot_kind's).
PANE_ANALYSES := []string{"tran", "ac", "dc", "noise", "fra"}

// --set-panes <file> "V(in), V(out)" "I(R1)" … [--plot tran]: the waveform viewer's panes, saved
// with the schematic as the GUI saves them (shown when it is opened and run, in the waveform
// window and the PDF export): a pane per argument, its traces separated by commas. --plot: the
// analysis they show. The other tabs, if any, are kept; this sets the one shown.
@(private = "file")
cli_set_panes :: proc(path: string, args: []string) {
	CORRECT :: `Correct: --set-panes file.edn "V(in), V(out)" "I(R1)"`
	s := cli_load(path)
	panes := positional(args)
	if len(panes) == 0 do cli_usage(tcat("--set-panes needs a pane. ", CORRECT))
	d := headless_doc(&s)
	wave_init(&d.wave)
	doc_waves_load(d, s.waves)
	wave_clear_panes(&d.wave)
	d.wave.next_color = 0
	if kind, ok := flag_value(args, "--plot"); ok {
		known := false
		for k in PANE_ANALYSES do if k == lower(kind) do known = true
		if !known {
			cli_usage(tcat(
				"--plot: no analysis \"", kind, "\" (", strings.join(PANE_ANALYSES, " ", context.temp_allocator), ")",
			))
		}
		set_str(&d.wave.plot_kind, lower(kind))
	}
	for text in panes {
		p := Pane{auto_y = true}
		for e in comma_split(text) {
			if _, err := plot_check_expr(e, CORRECT); len(err) > 0 {
				cli_fail(EXIT_PROBLEMS, "trace", fmt.tprintf("\"%s\": %s", e, err))
			}
			pane_add_trace(&d.wave, &p, e)
		}
		append(&d.wave.panes, p)
	}
	s.waves = strings.clone(doc_waves_save(d))
	out := cli_save(&s, path, args)
	em_begin(); em_map()
	em_key("file"); em_str(out)
	em_key("plot"); em_str(d.wave.plot_kind)
	em_key("panes"); em_vec()
	for p in d.wave.panes {
		em_vec()
		for t in p.traces do em_str(t.expr)
		em_vec_end()
	}
	em_vec_end()
	em_map_end(); em_print()
}

@(private = "file")
headless_doc :: proc(s: ^Schematic) -> ^Doc {
	d := new(Doc)
	d.sch = s^
	return d
}

// A straight wire a–b touches nothing else on its way (no pin, wire end, label, or wire along it).
@(private = "file")
path_clear :: proc(s: ^Schematic, a, b: P) -> bool {
	if a.x != b.x && a.y != b.y do return false
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil do continue
		for k in 0 ..< len(sym.pins) do if in_segment(comp_pin(&c, sym, k), a, b) do return false
	}
	for w in s.wires {
		if in_segment(w.a, a, b) || in_segment(w.b, a, b) || in_segment(a, w.a, w.b) || in_segment(b, w.a, w.b) {
			return false
		}
	}
	for f in s.flags do if in_segment(f.pos, a, b) do return false
	return true
}

@(private = "file")
cli_connect :: proc(path: string, args: []string) {
	s := cli_load(path)
	pos := positional(args)
	if len(pos) < 2 do cli_usage("--connect needs two or more pins: REF.PIN REF.PIN …")
	pts := make([dynamic]P, context.temp_allocator)
	for p in pos {
		_, _, at := parse_pin(&s, p)
		append(&pts, at)
	}
	how := make([dynamic]string, context.temp_allocator)
	// the net's name: --net, else a label already on one of the pins' nets, else a new one
	ni := nets_build(&s)
	net, has_net := flag_value(args, "--net")
	if !has_net {
		for p in pos {
			ci, k, _ := parse_pin(&s, p)
			if n := ni.pin_net[ci][k]; n >= 0 && ni.label_of[n] {net = ni.names[n]; break}
		}
	}
	all_wired := !has_net
	if all_wired do for i in 1 ..< len(pts) do if !path_clear(&s, pts[i - 1], pts[i]) do all_wired = false
	if all_wired {
		for i in 1 ..< len(pts) {
			append(&s.wires, Wire{a = pts[i - 1], b = pts[i]})
			append(&how, fmt.tprintf("wire %s – %s", pos[i - 1], pos[i]))
		}
	} else {
		if len(net) == 0 {
			taken := make(map[string]bool, 16, context.temp_allocator)
			for n in ni.names do taken[lower(n)] = true
			for f in s.flags do taken[lower(f.name)] = true
			for i := 1; ; i += 1 {
				net = fmt.tprintf("net%d", i)
				if !taken[net] do break
			}
		}
		for p, i in pts {
			append(&s.flags, Flag{name = strings.clone(net), pos = p})
			append(&how, fmt.tprintf("label %s on %s", net, pos[i]))
		}
	}
	wires_cleanup(&s)
	out := cli_save(&s, path, args)
	em_begin(); em_map()
	em_key("file"); em_str(out)
	em_key("connected"); em_strs(pos)
	em_key("by"); em_kw("wire" if all_wired else "label")
	if !all_wired {em_key("net"); em_str(net)}
	em_key("added"); em_strs(how[:])
	em_map_end(); em_print()
}

// Menu actions that make sense without the GUI.
HEADLESS_ACTIONS := [?]string{
	"edit/rotate", "edit/mirror", "edit/delete", "view/netlist", "file/export-netlist", "file/export-pdf", "sim/run",
	"sim/load-results",
}

@(private = "file")
cli_do :: proc(path: string, args: []string) {
	pos := positional(args)
	if len(pos) == 0 {
		cli_usage(tcat("--do needs an action: ", strings.join(HEADLESS_ACTIONS[:], " ", context.temp_allocator)))
	}
	action := pos[0]
	switch action {
	case "view/netlist":
		cli_netlist_or_run(path, true, args)
		return
	case "sim/run":
		cli_netlist_or_run(path, false, args)
		return
	case "sim/load-results":
		cli_netlist_or_run(path, false, args, load = true)
		return
	case "file/export-netlist":
		if len(pos) < 2 do cli_usage("--do <file> file/export-netlist <out.cir>")
		s := cli_load(path)
		sim := cli_sim(&s, args)
		nl := netlist_build(&s, sim, tcat("Vspice: ", base_name(path)), {dir = dir_of(abs_path(path))})
		if len(nl.errors) > 0 do cli_fail(EXIT_PROBLEMS, "netlist", "the netlist has errors", nl.errors[:])
		if !write_text(pos[1], nl.text) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", pos[1]))
		em_begin(); em_map(); em_key("file"); em_str(pos[1]); em_key("warnings"); em_strs(nl.warnings[:]); em_map_end()
		em_print()
		return
	case "file/export-pdf":
		cli_export_pdf(path, pos[1] if len(pos) > 1 else "", args)
		return
	case "edit/rotate", "edit/mirror", "edit/delete":
		s := cli_load(path)
		if len(pos) < 2 do cli_usage(tcat("--do <file> ", action, " REF …"))
		for r in pos[1:] {
			ci := find_comp(&s, r)
			if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", r))
			s.comps[ci].sel = true
		}
		d := headless_doc(&s)
		switch action {
		case "edit/rotate": sch_rotate(d)
		case "edit/mirror": sch_mirror(d)
		case "edit/delete": sch_delete_selection(d)
		}
		for &c in d.sch.comps do c.sel = false
		out := cli_save(&d.sch, path, args)
		em_begin(); em_map(); em_key("file"); em_str(out); em_key("action"); em_str(action); em_key("parts")
		em_strs(pos[1:]); em_map_end(); em_print()
		return
	}
	known := false
	for a in actions do if a.name == action do known = true
	if known {
		cli_fail(EXIT_USAGE, "gui-only", tcat(
			action, " needs the GUI; without it: ", strings.join(HEADLESS_ACTIONS[:], " ", context.temp_allocator),
		))
	}
	cli_fail(EXIT_USAGE, "usage", tcat("unknown action ", action, " (vspice --list actions)"))
}

// A model catalog row (--list models, --model-info).
em_catalog_row :: proc(r: ^Catalog_Row) {
	em_map()
	em_key("name"); em_str(r.name)
	em_key("kind"); em_str(r.kind)
	em_key("symbol"); em_str(r.symbol)
	for q in Rating do if !math.is_nan(r.rating[q]) {em_key(RATING_KEY[q]); em_num(r.rating[q])}
	if len(r.desc) > 0 {em_key("description"); em_str(r.desc)}
	if len(r.sheet) > 0 {em_key("datasheet"); em_str(r.sheet)}
	em_key("file"); em_str(r.file)
	if card(r.mine) > 0 {
		em_key("yours")
		em_vec()
		for f in Row_Field do if f in r.mine do em_str(ROW_FIELD_KEY[f])
		em_vec_end()
	}
	em_map_end()
}

@(private = "file")
cli_list :: proc(args: []string) {
	pos := positional(args)
	what := pos[0] if len(pos) > 0 else ""
	em_begin()
	switch what {
	case "symbols":
		// a text narrows it: the symbols whose name, description or category has it
		has := lower(pos[1]) if len(pos) > 1 else ""
		em_vec()
		for s in symbols_by_category() {
			if len(has) > 0 && !strings.contains(lower(s.name), has) && !strings.contains(lower(s.desc), has) &&
					!strings.contains(lower(s.category), has) {
				continue
			}
			symbol_ready(s)
			em_map()
			em_key("name"); em_str(s.name)
			em_key("description"); em_str(s.desc)
			em_key("category"); em_str(s.category)
			em_key("prefix"); em_str(s.prefix)
			em_key("value"); em_str(s.value)
			em_key("pins"); em_vec(); for p in s.pins do em_str(p.name); em_vec_end()
			k := action_keys_text(tcat("place/", s.name))
			if len(k) > 0 {em_key("key"); em_str(k)}
			em_map_end()
		}
		em_vec_end()
	case "actions":
		em_vec()
		for a in actions {
			em_map()
			em_key("name"); em_str(a.name)
			em_key("description"); em_str(a.desc)
			em_key("keys"); em_str(action_keys_text(a.name))
			hl := false
			for h in HEADLESS_ACTIONS do if h == a.name do hl = true
			em_key("headless"); em_bool(hl)
			em_map_end()
		}
		em_vec_end()
	case "simulators":
		em_vec()
		for sd in S.simulators {
			em_map()
			em_key("id"); em_str(sd.id)
			em_key("name"); em_str(sd.name)
			em_key("command"); em_strs(sd.command)
			p, ok := find_program(sd.command[0] if len(sd.command) > 0 else "")
			em_key("found"); em_bool(ok)
			if ok {em_key("program"); em_str(p)}
			em_key("default"); em_bool(sd.id == S.simulator)
			em_map_end()
		}
		em_vec_end()
	case "models":
		// the model catalog (the parts picker's tiles, the model table); a kind narrows it
		kind := pos[1] if len(pos) > 1 else ""
		if len(kind) > 0 && kind_def(kind) == nil {
			names := make([dynamic]string, context.temp_allocator)
			for k in KINDS do append(&names, k.name)
			cli_usage(tcat("--list models [kind]: kinds are ", strings.join(names[:], " ", context.temp_allocator)))
		}
		em_vec()
		for &r in catalog_rows() {
			if len(kind) > 0 && r.kind != kind do continue
			em_catalog_row(&r)
		}
		em_vec_end()
	case: cli_usage("--list symbols [text]|actions|simulators|models [kind]")
	}
	em_print()
}

// --netlist (the netlist text itself) and --run (the results); load: the results the last run
// left in the run folder, without running (--do <file> sim/load-results).
cli_netlist_or_run :: proc(path: string, netlist_only: bool, args: []string, load := false) {
	s := cli_load(path)
	sim := cli_sim(&s, args)
	if netlist_only {
		// the netlist even when it has errors (they go to stderr, exit 1)
		nl := netlist_build(&s, sim, tcat("Vspice: ", base_name(path)), {dir = dir_of(abs_path(path))})
		fmt.print(nl.text)
		for x in nl.warnings do fmt.eprintln("warning:", x)
		if len(nl.errors) > 0 do cli_fail(EXIT_PROBLEMS, "netlist", "the netlist has errors", nl.errors[:])
		return
	}
	r: Run
	if load {
		run_load(&r, &s, {path = path}, sim)
	} else {
		run_start(&r, &s, {path = path}, sim)
		run_wait(&r)
	}
	if r.state == .Failed {
		code := EXIT_TOOL if strings.has_prefix(r.message, "Could not start") else EXIT_PROBLEMS
		cli_fail(code, "run", r.message, r.warnings[:])
	}
	if csv, ok := flag_value(args, "--csv"); ok && len(r.plots) > 0 {
		// the last analysis with traces: not a one-point result (operating point, integrated noise)
		pi := len(r.plots) - 1
		for k := len(r.plots) - 1; k >= 0; k -= 1 do if plot_listed(&r.plots[k]) {
			pi = k
			break
		}
		if !write_csv(r.plots[:], pi, csv) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", csv), raw_notes_take())
	}
	// the list below has every vector's last value: all of them read (those the memory has no
	// room for are left out of it, with a warning)
	for &p in r.plots do plot_load_all(&p)
	meas_run(&r, &s, sim)
	ratings_check(&r, &s, sim)
	traces := flag_values(args, "--trace")
	// the traces' window: --from, --to (time, frequency or sweep), else the whole run
	from, to := math.NEG_INF_F64, math.INF_F64
	for f in ([?]string{"--from", "--to"}) do if v, has := flag_value(args, f); has {
		x, ok := parse_eng(v)
		if !ok do cli_usage(tcat(f, ": \"", v, "\" is not a number (2m, 1.5k …)"))
		if f == "--from" do from = x
		else do to = x
	}
	stats := make([dynamic]Trace_Stat, context.temp_allocator)
	for e in traces do append(&stats, cli_trace_stat(&r, &s, sim, e, from, to))
	for n in raw_notes_take() do append(&r.warnings, strings.clone(n))
	if out_fmt == .Text {
		for x in r.warnings do fmt.eprintln("warning:", x)
		fmt.println(r.message)
		for m in r.measures do fmt.println("measure", m)
		for &p in r.plots {
			fmt.printfln(
				"plot \"%s\" (%s, %d points%s)", p.name, base_name(p.file), p.npoints, ", complex" if p.complex else "",
			)
			for v in p.vecs {
				last := len(v.re) - 1
				if last < 0 do continue
				fmt.printfln(
					"  %-28s %s", v.name,
					fmt_eng(v.re[last], v.unit) if !p.complex else
					fmt.tprintf(
						"%s ∠ %.1f°", fmt_eng(abs_c(v.re[last], v.im[last]), v.unit), phase_deg(v.re[last], v.im[last]),
					),
				)
			}
		}
		for st in stats {
			if len(st.err) > 0 {
				fmt.printfln("trace %s: %s", st.expr, st.err)
				continue
			}
			freq := fmt.tprintf(", frequency %s (%d cycles)", fmt_eng(st.freq, "Hz"), st.cycles) if st.cycles > 0 else
				""
			fmt.printfln(
				"trace %s (%s): min %s, max %s, last %s%s", st.expr, st.plot, fmt_eng(st.lo, st.unit),
				fmt_eng(st.hi, st.unit), fmt_eng(st.last, st.unit), freq,
			)
		}
		return
	}
	// --points: every value, not only the last
	all := has_flag(args, "--points")
	em_begin(); em_map()
	em_key("file"); em_str(path)
	em_key("simulator"); em_str(sim.id)
	em_key("message"); em_str(r.message)
	em_key("warnings"); em_strs(r.warnings[:])
	em_key("measures"); em_strs(r.measures[:])
	em_key("plots"); em_vec()
	for &p in r.plots {
		em_map()
		em_key("name"); em_str(p.name)
		em_key("raw"); em_str(p.file)
		em_key("points"); em_int(p.npoints)
		em_key("complex"); em_bool(p.complex)
		em_key("vectors"); em_vec()
		for v in p.vecs {
			em_map()
			em_key("name"); em_str(v.name)
			em_key("unit"); em_str(v.unit)
			last := len(v.re) - 1
			if last >= 0 {
				if p.complex {
					em_key("final"); em_map(); em_key("mag"); em_num(abs_c(v.re[last], v.im[last])); em_key("phase")
					em_num(phase_deg(v.re[last], v.im[last])); em_map_end()
				} else {
					em_key("final"); em_num(v.re[last])
					lo, hi := v.re[0], v.re[0]
					for x in v.re {lo = min(lo, x); hi = max(hi, x)}
					em_key("min"); em_num(lo)
					em_key("max"); em_num(hi)
				}
			}
			if all {
				em_key("re"); em_vec(); for x in v.re do em_num(x); em_vec_end()
				if p.complex {em_key("im"); em_vec(); for x in v.im do em_num(x); em_vec_end()}
			}
			em_map_end()
		}
		em_vec_end()
		em_map_end()
	}
	em_vec_end()
	if len(traces) > 0 {
		em_key("traces"); em_vec()
		for st in stats {
			em_map()
			em_key("expr"); em_str(st.expr)
			if len(st.err) > 0 {
				em_key("error"); em_str(st.err)
			} else {
				em_key("plot"); em_str(st.plot)
				em_key("unit"); em_str(st.unit)
				em_key("min"); em_num(st.lo)
				em_key("max"); em_num(st.hi)
				em_key("final"); em_num(st.last)
				if st.cycles > 0 {
					em_key("frequency"); em_num(st.freq)
					em_key("cycles"); em_int(st.cycles)
				}
			}
			em_map_end()
		}
		em_vec_end()
	}
	em_map_end(); em_print()
}

// One --trace: the range and last value of an expression on the analysis the viewer shows,
// between x = from and to; a transient's, its frequency too (cycles 0: none, signal_freq).
Trace_Stat :: struct {
	expr, plot, unit, err: string,
	lo, hi, last, freq:    f64,
	cycles:                int,
}

cli_trace_stat :: proc(r: ^Run, s: ^Schematic, sim: ^Simulator_Def, expr: string, from, to: f64) -> Trace_Stat {
	st := Trace_Stat{expr = expr}
	if len(r.plots) == 0 {
		st.err = "the run has no results"
		return st
	}
	idx := 0
	for &p, i in r.plots do if plot_kind(&p) != "op" && p.npoints > 1 {idx = i; break}
	// a trace that only another analysis has (a noise vector, say) is read from that one
	if len(plot_expr_error(expr, &r.plots[idx], s, sim, r.base)) > 0 {
		if k := plot_with_expr(r, expr, s, sim); k >= 0 do idx = k
	}
	st.plot = r.plots[idx].name
	res := expr_eval(expr, &r.plots[idx], s, sim, r.base)
	defer {
		delete(res.re)
		delete(res.im)
		delete(res.unit)
	}
	if len(res.err) > 0 {
		st.err = strings.clone(res.err, context.temp_allocator)
		delete(res.err)
		return st
	}
	defer delete(res.err)
	st.unit = strings.clone(res.unit, context.temp_allocator)
	if len(res.re) == 0 do return st
	// (a real result of a complex analysis, db() or ph(), keeps its sign)
	values := meas_values(res)
	x := plot_scale(&r.plots[idx])
	n := 0
	for v, i in values do if x[i] >= from && x[i] <= to {
		st.lo = v if n == 0 else min(st.lo, v)
		st.hi = v if n == 0 else max(st.hi, v)
		st.last = v
		n += 1
	}
	if n == 0 {
		st.err = fmt.tprintf(
			"no points between %s and %s", fmt_eng(from, r.plots[idx].vecs[0].unit),
			fmt_eng(to, r.plots[idx].vecs[0].unit),
		)
		return st
	}
	if plot_kind(&r.plots[idx]) == "tran" && res.im == nil {
		st.freq, st.cycles, _ = signal_freq(x, res.re, from, to)
	}
	return st
}

// Runs the command-line command args[0]; false when it is not one (the GUI opens the files).
cli_main :: proc(args: []string) -> bool {
	cmd := args[0]
	need_file :: proc(args: []string) -> string {
		if len(args) < 2 || strings.has_prefix(args[1], "--") do cli_usage(tcat(args[0], " needs a schematic file"))
		return args[1]
	}
	switch cmd {
	case "--new":
		load_config_once()
		path := need_file(args)
		if file_exists(path) && !has_flag(args, "--force") {
			cli_fail(EXIT_FILE, "exists", tcat(path, " exists (--force replaces it)"))
		}
		s: Schematic
		if v, ok := flag_value(args[2:], "--sim"); ok {
			if simulator_def(v) == nil {
				cli_fail(EXIT_USAGE, "usage", tcat("unknown simulator ", v, " (vspice --list simulators)"))
			}
			s.simulator = v
		}
		out := cli_save(&s, path, args[2:])
		em_begin(); em_map(); em_key("file"); em_str(out); em_key("created"); em_bool(true); em_map_end(); em_print()
	case "--check": load_config_once(); cli_check(need_file(args), args[2:])
	case "--get": load_config_once(); cli_get(need_file(args), args[2:])
	case "--set": load_config_once(); cli_set(need_file(args), args[2:])
	case "--add": load_config_once(); cli_add(need_file(args), args[2:])
	case "--remove": load_config_once(); cli_remove(need_file(args), args[2:])
	case "--make-symbol": load_config_once(); cli_make_symbol(need_file(args), args[2:])
	case "--connect": load_config_once(); cli_connect(need_file(args), args[2:])
	case "--set-panes": load_config_once(); cli_set_panes(need_file(args), args[2:])
	case "--do": load_config_once(); cli_do(need_file(args), args[2:])
	case "--list": load_config_once(); cli_list(args[1:])
	case "--run": load_config_once(); cli_netlist_or_run(need_file(args), false, args[2:])
	case "--netlist": load_config_once(); cli_netlist_or_run(need_file(args), true, args[2:])
	case "--mcp": load_config_once(); mcp_main()
	case:
		// the commands that print text (cli_text.odin): errors as text too, unless asked otherwise
		if !out_fmt_given do out_fmt = .Text
		switch cmd {
		case "--diagnostics", "--diag": load_config_once(); fmt.print(diagnostics_report())
		case "--check-config": load_config_once(); cli_check_config()
		case "--set-program": load_config_once(); cli_set_program(args)
		case "--embed": load_config_once(); cli_embed(args)
		case "--model-info": load_config_once(); cli_model_info(args)
		case "--model-parts": load_config_once(); cli_model_parts(args)
		case "--datasheet": load_config_once(); cli_datasheet(args)
		case "--spice-model": load_config_once(); cli_spice_model(args)
		case "--import-model", "--check-model": load_config_once(); cli_import_model(args)
		case "--import-asc": load_config_once(); cli_import_asc(args)
		case "--datasheet-model": load_config_once(); cli_datasheet_model(args)
		case "--lua-template": load_config_once(); cli_lua_template(args)
		case: return false
		}
	}
	return true
}

// --datasheet-model <name.datasheet.edn> [-o out.lib] [--import] [--check]: a device's model
// made from its datasheet values and curves (datasheet_model.odin): fitted, the fit saved in
// the file, the library written (and imported, and checked on the simulators).
cli_datasheet_model :: proc(args: []string) {
	USAGE :: "usage: vspice --datasheet-model <name.datasheet.edn> [-o out.lib] [--import] [--check]"
	pos := positional(args[1:])
	if len(pos) != 1 do cli_usage(USAGE)
	path := pos[0]
	text, ok := read_text(path, context.temp_allocator)
	if !ok do cli_fail(EXIT_FILE, "file", tcat("cannot read ", path))
	sh, err := sheet_from_edn(text)
	if len(err) > 0 do cli_fail(EXIT_FILE, "parse", tcat(path, ": ", err))
	if !is_identifier(strings.trim_space(sh.name)) {
		cli_fail(EXIT_PROBLEMS, "name", tcat(
			path, ": :name must be a part name of letters, digits and _ (it names the subcircuit)",
		))
	}
	dev := device_def(sh.device)
	res := sheet_fit(&sh)
	if len(res.err) > 0 do cli_fail(EXIT_PROBLEMS, "datasheet", tcat(path, ": ", res.err))
	lib := with_ext(path_join(dir_of(abs_path(path)), sh.name), "lib")
	if o, has := flag_value(args, "-o"); has do lib = o
	lib_text := sheet_lib_text(&sh, base_name(path), res.lines[:])
	if !write_text(lib, lib_text) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", lib))
	if !write_edn(path, sheet_to_edn(&sh)) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", path))
	for l in res.lines do fmt.println(l)
	fmt.println("model written to", lib)
	if has_flag(args, "--import") {
		ir, imported := import_model_file(lib)
		if !imported do cli_fail(EXIT_PROBLEMS, "import", ir.message)
		fmt.println("imported to", ir.file)
		for n in ir.symbols do fmt.println("symbol  ", n)
	}
	if has_flag(args, "--check") {
		rows := dev.check(&sh, abs_path(lib), path_join(state_dir(), "datasheet-check"))
		fmt.print(check_rows_text(rows[:]))
		for r in rows do if len(r.fail) > 0 && r.fail != "not installed" do os.exit(EXIT_PROBLEMS)
	}
}

// --lua-template <name> [--inputs "inp a:bool"] [--outputs "out"] [--params "gain=2"]: a new
// Lua block's code from the boilerplate (as Symbols › New Lua block… makes it), printed: written
// to <name>.lua and imported (--import-model), it is a part.
cli_lua_template :: proc(args: []string) {
	USAGE :: `usage: vspice --lua-template <name> [--inputs "inp a:bool n:int"] [--outputs "out"] ` +
		`[--params "gain=2 on=true"]`
	pos := positional(args[1:])
	if len(pos) != 1 do cli_usage(USAGE)
	inputs, _ := flag_value(args, "--inputs")
	outputs, _ := flag_value(args, "--outputs")
	params, _ := flag_value(args, "--params")
	text, err := lua_new_text(pos[0], inputs, outputs, params)
	if len(err) > 0 do cli_fail(EXIT_PROBLEMS, "lua", err)
	fmt.print(text)
}
