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
import "core:strings"

// The SPICE netlist (ngspice, Xyce and other SPICE simulators).

// What the schematic and its blocks add to the netlist, each once.
@(private = "file")
Spice_Build :: struct {
	used_syms:  [dynamic]string, // in the order the parts use them
	lua_models: [dynamic]string, // the Lua blocks' (lua_spice_lines)
	cards:      strings.Builder, // the models and subcircuits used
	emitted:    map[string]^Lib_Entry, // those written, and those the schematic itself has
	defaults:   [dynamic]string,
	globals:    [dynamic]string, // the blocks' .global lines
	has_ac:     bool,
}

// The parts' lines.
@(private = "file")
spice_parts :: proc(nl: ^Netlist, sb: ^Spice_Build, b: ^strings.Builder, s: ^Schematic, sim: ^Simulator_Def) {
	for &c, ci in s.comps {
		sym := part_symbol(nl, &c)
		if sym == nil do continue
		nodes := make([]string, len(sym.pins), context.temp_allocator)
		for k in 0 ..< len(sym.pins) do nodes[k] = nl.nets.names[nl.nets.pin_net[ci][k]]
		e := comp_subckt(&c, sym, nl.local)
		ni := nonideal_wrap(nl, &c, sym, nodes, e != nil, false)
		strings.write_string(b, ni.text)
		nodes = ni.nodes
		if e != nil {
			if k := device_kind_of_entry(e); k != nil {
				if !k.runs_on(sim) do append(&nl.errors, device_sim_error(&c, e, sim))
				else if entry_is_lua(e) do lua_spice_instance(nl, b, &c, sym, e, nodes, &sb.lua_models)
				continue
			}
			spice_subckt_instance(nl, b, &c, sym, e, nodes)
			continue
		}
		if len(ni.element) > 0 do strings.write_string(b, ni.element)
		else if calls_subckt(sym) {
			// its own X line (an imported subcircuit's symbol: a MOSFET's <name>_TH, an
			// op-amp): sense sources at the pins it uses, as a part whose value is a subcircuit
			strings.write_string(
				b, fill_template(nl, sym.spice, &c, sym, sense_pins(nl, b, &c, sym, nodes, template_pins(sym)), false),
			)
		} else {
			// 0 V sources where SPICE gives no current of the element itself
			sensed := 0
			if !ni.sensed do sensed = ac_sensed_pins(&c, sym) if sb.has_ac else 1 if sym.probe == .Sense else 0
			pins := make([]int, sensed, context.temp_allocator)
			for &p, k in pins do p = k
			strings.write_string(b, fill_template(
				nl, sym.spice, &c, sym, sense_pins(nl, b, &c, sym, nodes, pins), false,
			))
		}
		strings.write_string(b, ni.suffix)
		strings.write_byte(b, '\n')
		add_unique(&sb.used_syms, sym.name)
	}
}

// The models and subcircuits the parts and the directives (dl) use into sb.cards, but those the
// netlist has already (defined: in the directives, or in the files they include).
@(private = "file")
spice_used_cards :: proc(nl: ^Netlist, sb: ^Spice_Build, s: ^Schematic, dl: []string, defined: ^map[string]bool) {
	for name in sb.used_syms {
		sym := symbol_find(name)
		if len(sym.defs) > 0 do for k, v in card_names(split_lines(sym.defs)) do defined[k] = v
	}
	cards, defaults := needed_models(s, defined^, nl.local)
	// written already (a block uses it too): the same card, or two of one name
	written :: proc(nl: ^Netlist, sb: ^Spice_Build, name: string, e: ^Lib_Entry) -> bool {
		o := sb.emitted[name]
		if o == nil do return false
		if e != nil && o != e && strings.trim_space(o.text) != strings.trim_space(e.text) {
			add_unique(&nl.errors, two_models_error(o, e))
		}
		return true
	}
	for e in cards {
		if entry_is_device(e) do continue // (their parts' lines: device_sim_error, lua_spice_instance)
		if written(nl, sb, e.name, e) do continue
		write_card(&sb.cards, device_lines_as_calls(e.text, nl.local, e.file))
		sb.emitted[e.name] = e
	}
	// what those cards and the directives use in turn (the subcircuits and models inside a
	// vendor's op-amp model …), each from the schematic's copies or the libraries
	queue := make([dynamic]Card_Ref, context.temp_allocator)
	for e in cards do card_uses(&queue, e.text, e.file)
	for l in dl do card_uses(&queue, l, "")
	for len(queue) > 0 {
		r := pop(&queue)
		n := r.name
		if defined[n] do continue
		e := model_lookup(n, nl.local, r.user)
		if written(nl, sb, n, e) do continue
		// (directives and .include files are in defined: they are in the netlist already)
		if e == nil || entry_is_device(e) || entry_is_sheet(e) do continue
		write_card(&sb.cards, device_lines_as_calls(e.text, nl.local, e.file))
		sb.emitted[n] = e
		card_uses(&queue, e.text, e.file)
	}
	for d in defaults {
		n := card_names({d})
		has := false
		for k in n do if sb.emitted[k] != nil do has = true
		if !has do add_unique(&sb.defaults, d)
	}
}

// A block: its schematic as a subcircuit.
@(private = "file")
spice_sheet :: proc(nl: ^Netlist, sb: ^Spice_Build, b: ^strings.Builder, u: Sheet_Use, sim: ^Simulator_Def) {
	s, ports, params, outer := sheet_enter(nl, u, sim)
	defer sheet_leave(nl, outer)
	dl := directive_lines(s, sim)
	// Xyce does not take an .ic of a subcircuit's own node: a node inside, a 0 V source from it
	inside := make([dynamic]string, context.temp_allocator)
	if sim_is_xyce(sim) do for &p in ports do for l in dl {
		if cmd := directive_cmd(l); cmd != ".ic" && cmd != ".nodeset" do continue
		if !strings.contains(lower(l), tcat("v(", lower(p), ")")) do continue
		node := tcat("port_", sanitize(p))
		append(&inside, fmt.tprintf("V%s %s %s 0\n", node, node, p))
		p = node
		break
	}
	fmt.sbprintf(b, "* %s\n%s\n", base_name(u.sheet.path), sheet_header(nl, ports, params))
	for l in inside do strings.write_string(b, l)
	spice_parts(nl, sb, b, s, sim)
	defined := card_names(dl)
	for &e in nl.local do if e.origin == .Directive do defined[e.name] = true
	for l in dl {
		if directive_cmd(l) == ".global" {
			add_unique(&sb.globals, l)
			continue
		}
		// (a file's models, as the libraries': beside the block)
		if _, inc := include_path(l, nl.base_dir); inc do continue
		fmt.sbprintf(b, "%s\n", spice_fix_directive(device_line_as_call(l, nl.local, "", defined)))
	}
	strings.write_string(b, ".ends\n")
	spice_used_cards(nl, sb, s, dl, &defined)
}

netlist_spice :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, title: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "* %s\n", title)
	strings.write_string(&b, generated_line("*", version = true))
	check_pins(nl, s)
	sb := Spice_Build {
		used_syms  = make([dynamic]string, context.temp_allocator),
		lua_models = make([dynamic]string, context.temp_allocator),
		cards      = strings.builder_make(context.temp_allocator),
		emitted    = make(map[string]^Lib_Entry, 16, context.temp_allocator),
		defaults   = make([dynamic]string, context.temp_allocator),
		globals    = make([dynamic]string, context.temp_allocator),
	}
	dl := directive_lines(s, sim, nl.temp)
	for l in dl do sb.has_ac ||= directive_cmd(l) == ".ac"
	spice_parts(nl, &sb, &b, s, sim)
	defined := card_names(dl)
	// in the directives or the files they include
	for &e in nl.local do if e.origin != .Embedded do defined[e.name] = true
	spice_used_cards(nl, &sb, s, dl, &defined)
	// the blocks, and those in them
	for &e in nl.local do if e.origin != .Embedded && !entry_is_sheet(&e) do sb.emitted[e.name] = &e
	for i := 0; i < len(nl.sheet_uses); i += 1 do spice_sheet(nl, &sb, &b, nl.sheet_uses[i], sim)
	for l in sb.globals do fmt.sbprintf(&b, "%s\n", l)
	for name in sb.used_syms {
		sym := symbol_find(name)
		if len(sym.defs) > 0 {
			strings.write_string(&b, sym.defs)
			strings.write_byte(&b, '\n')
		}
	}
	lua_spice_lines(&b, sb.lua_models[:])
	nl.has_lua = len(sb.lua_models) > 0
	strings.write_string(&b, strings.to_string(sb.cards))
	for d in sb.defaults {
		strings.write_string(&b, d)
		strings.write_byte(&b, '\n')
	}
	// ngspice with a .save list: without savecurrents (which saves every device's current, the
	// list or not), and the list's currents as ngspice names them (ngspice_save_line)
	ng_save := sim_is_ngspice(sim) && save_list(dl).given && !save_list(dl).all
	// (the parts', and the element lines of the directives)
	elements := spice_elements(
		tcat(strings.to_string(b), "\n", strings.join(dl, "\n", context.temp_allocator)),
	) if ng_save else nil
	for l in sim.lines {
		line := l
		if ng_save && directive_cmd(l) == ".options" {
			kept := make([dynamic]string, context.temp_allocator)
			for w in strings.fields(l, context.temp_allocator) {
				if !strings.equal_fold(w, "savecurrents") do append(&kept, w)
			}
			if len(kept) < 2 do continue
			line = strings.join(kept[:], " ", context.temp_allocator)
		}
		fmt.sbprintf(&b, "%s\n", line)
	}
	for l in S.extra_lines do fmt.sbprintf(&b, "%s\n", l)
	have_analysis := false
	included := included_files(dl, nl.base_dir)
	for l in dl {
		if ng_save && directive_cmd(l) == ".save" {
			fmt.sbprintf(&b, "%s\n", ngspice_save_line(nl, s, sim, l, elements))
			continue
		}
		low := lower(strings.trim_space(l))
		if low == ".end" do continue
		if is_analysis_cmd(directive_cmd(l)) do have_analysis = true
		if p, inc := include_path(l, nl.base_dir); inc && !file_exists(p) {
			has := false
			for e in s.embedded do if e.from == base_name(p) do has = true
			if has {
				fmt.sbprintf(
					&b, "* %s – not found here: the copies saved in the schematic are used\n", strings.trim_space(l),
				)
				continue
			}
		} else if inc {
			scoped := false
			for f in included do if f.path == p && f.scoped {
				fmt.sbprintf(&b, "* %s, its blocks named after it\n", strings.trim_space(l))
				write_card(&b, f.text)
				scoped = true
				break
			}
			if scoped do continue
		}
		fmt.sbprintf(&b, "%s\n", spice_fix_directive(device_line_as_call(l, nl.local, "", defined)))
	}
	if sim_is_xyce(sim) do xyce_analyses(nl, &b, s, sim, dl)
	if !have_analysis && !nl.has_fra {
		append(&nl.errors, "no analysis: add a .tran, .ac, .dc or .op directive (Simulate › Edit simulation command)")
	}
	strings.write_string(&b, ".end\n")
	return strings.to_string(b)
}

// The element names of a SPICE netlist's top level (lower case: "r1", "vsns_x1_1"), outside its
// subcircuits.
spice_elements :: proc(text: string) -> map[string]bool {
	out := make(map[string]bool, 64, context.temp_allocator)
	depth := 0
	for l in split_lines(text) {
		t := strings.trim_space(l)
		if len(t) == 0 || t[0] == '*' || t[0] == '+' do continue
		depth = subckt_depth(depth, t)
		if t[0] != '.' && depth == 0 do out[lower(strings.fields(t, context.temp_allocator)[0])] = true
	}
	return out
}

// The names the waveform viewer looks for, in order, as the current of a part (tag "") or of
// one of its pins; none when the schematic has no such part (an element of a directive).
@(private = "file")
part_current_names :: proc(s: ^Schematic, sim: ^Simulator_Def, ref, tag: string) -> []string {
	for &c in s.comps do if strings.equal_fold(c.ref, ref) {
		if sym := symbol_find(c.sym); sym != nil do return current_vector_names(sim, &c, sym, tag)
	}
	return nil
}

// The element whose current .save I(ref) asks for on Xyce and VACASK: the first of the part's
// names that is in the netlist (spice_elements): a transformer's winding, the sense source of
// a part with non-ideal values. "": none, the name as written.
saved_current_element :: proc(s: ^Schematic, sim: ^Simulator_Def, ref: string, elements: map[string]bool) -> string {
	for n in part_current_names(s, sim, ref, "") {
		el := lower(n)
		if strings.has_prefix(el, "i(") && strings.has_suffix(el, ")") do el = el[2:len(el) - 1]
		el = strings.trim_suffix(el, ":flow(br)")
		if elements[el] do return el
	}
	return ""
}

// A .save line for ngspice without savecurrents: a current as ngspice saves it, "I(R1)" as
// "@r1[i]", "Ic(Q1)" as "@q1[ic]", "I(L1)" as "i(l1)", a subcircuit's "I(X1)" as its sense
// source's: the first of the names the waveform viewer looks for (current_vector_names) whose
// element is in the netlist (ngspice saves an "@x[i]" of no element as a column of zeros, which
// would be found before the right one). Voltages and the rest as written.
@(private = "file")
ngspice_save_line :: proc(
	nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, line: string, elements: map[string]bool,
) -> string {
	sl := save_list({line})
	words := make([dynamic]string, context.temp_allocator)
	append(&words, ".save")
	current :: proc(
		nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, ref, tag: string, elements: map[string]bool,
	) -> string {
		cands := make([dynamic]string, context.temp_allocator)
		append(&cands, ..part_current_names(s, sim, ref, tag))
		// an element of a directive (probe_current's own names)
		append(&cands, tcat("i(", ref, ")"), tcat("i(@", lower(ref), "[i", tag, "])"))
		for n in cands {
			ln := lower(n)
			if !strings.has_prefix(ln, "i(") || !strings.has_suffix(ln, ")") do continue
			inner := ln[2:len(ln) - 1]
			if strings.has_prefix(inner, "@") {
				name := inner[1:]
				if k := strings.index_byte(name, '['); k > 0 do name = name[:k]
				if elements[name] && name[0] != 'x' do return inner
			} else if elements[inner] && strings.index_byte("vleh", inner[0]) >= 0 {
				// a branch (an F has none: @f1[i])
				return ln
			}
		}
		append(&nl.warnings, fmt.tprintf(".save I%s(%s): ngspice has no such current in this circuit", tag, ref))
		return ""
	}
	for sg in sl.signals {
		if sg.kind == 'v' {
			append(&words, tcat("v(", strings.join(sg.nodes, ",", context.temp_allocator), ")"))
		} else if x := current(nl, s, sim, sg.nodes[0], "", elements); len(x) > 0 do append(&words, x)
	}
	for o in sl.other {
		// a pin's current: "Ic(Q1)", "Id(M1)"
		lo := lower(o)
		op := strings.index_byte(lo, '(')
		if len(lo) > 3 && lo[0] == 'i' && op > 1 && op <= 4 && strings.has_suffix(lo, ")") && is_identifier(lo[1:op]) {
			if x := current(nl, s, sim, o[op + 1:len(o) - 1], o[1:op], elements); len(x) > 0 do append(&words, x)
			continue
		}
		append(&words, o)
	}
	return strings.join(words[:], " ", context.temp_allocator)
}

// The command of a directive line, lowercase (".tran" of ".TRAN 1m 10m"); "" for a blank line.
directive_cmd :: proc(l: string) -> string {
	t := strings.trim_left_space(l)
	end := 0
	for end < len(t) && t[end] != ' ' && t[end] != '\t' && t[end] != '\r' do end += 1
	return lower(t[:end])
}

// A signal of a .save line: V(out), V(a,b), I(L1).
Save_Signal :: struct {
	kind:  u8, // 'v' or 'i'
	nodes: []string, // the node or the two nodes (v); the element (i)
}

// What the .save lines of a netlist ask the run to write: given false when it has none (every
// signal is written); all for ".save all"; other: what only ngspice reads (@m1[id], a bare node).
Save_List :: struct {
	given, all: bool,
	signals:    [dynamic]Save_Signal,
	other:      [dynamic]string,
}

save_list :: proc(dl: []string) -> (sl: Save_List) {
	sl.signals = make([dynamic]Save_Signal, context.temp_allocator)
	sl.other = make([dynamic]string, context.temp_allocator)
	for l in dl {
		if directive_cmd(l) != ".save" do continue
		sl.given = true
		t := strings.trim_space(l)[len(".save"):]
		for i := 0; i < len(t); {
			for i < len(t) && (t[i] == ' ' || t[i] == '\t' || t[i] == ',') do i += 1
			if i >= len(t) do break
			j := i
			for j < len(t) && t[j] != ' ' && t[j] != '\t' && t[j] != '(' do j += 1
			word := t[i:j]
			if j < len(t) && t[j] == '(' {
				close := strings.index_byte(t[j:], ')')
				end := len(t) if close < 0 else j + close + 1
				inner := t[j + 1:end - 1 if close >= 0 else end]
				k := lower(word)
				if k == "v" || k == "i" {
					nodes := strings.split(inner, ",", context.temp_allocator)
					for &n in nodes do n = strings.trim_space(n)
					if (k == "v" && len(nodes) <= 2) || (k == "i" && len(nodes) == 1) {
						append(&sl.signals, Save_Signal{kind = k[0], nodes = nodes})
					} else do append(&sl.other, t[i:end])
				} else do append(&sl.other, t[i:end])
				i = end
				continue
			}
			if lower(word) == "all" do sl.all = true
			else do append(&sl.other, word)
			i = j
		}
	}
	return
}

ANALYSIS_CMDS :: [?]string{".tran", ".ac", ".dc", ".op", ".noise", ".tf", ".pz", ".sens", ".disto"}

// An analysis command: the whole word, so that ".options" is not ".op".
is_analysis_cmd :: proc(cmd: string, among: []string = nil) -> bool {
	list := among
	if list == nil {
		all := ANALYSIS_CMDS
		list = all[:]
	}
	for a in list do if cmd == a do return true
	return false
}

// A library card into a SPICE netlist, each line without its indent: Xyce takes an indented
// line of a subcircuit for something else ("    M1 6 20 5 5 Nmod" in Zetex models gives a
// singular matrix).
write_card :: proc(b: ^strings.Builder, text: string) {
	for l in split_lines(text) {
		strings.write_string(b, strings.trim_left_space(l))
		strings.write_byte(b, '\n')
	}
}

// Whether a symbol's own line calls a subcircuit ("X{ref} {D} {G} {S} … {value}").
calls_subckt :: proc(sym: ^Symbol) -> bool {
	t := strings.trim_left_space(sym.spice)
	return len(t) > 0 && (t[0] == 'X' || t[0] == 'x')
}

// 0 V sense sources in series with a subcircuit instance's pins (the ones it uses), written to
// b: SPICE has no current at a subcircuit's pin, the probe reads its sense source's. The nodes
// with the instance's side of each (the part's own when its probe is none).
@(private = "file")
sense_pins :: proc(
	nl: ^Netlist, b: ^strings.Builder, c: ^Comp, sym: ^Symbol, nodes: []string, used_pins: []int,
) -> []string {
	inner := make([]string, len(nodes), context.temp_allocator)
	copy(inner, nodes)
	if sym.probe == .None do return inner
	used := make([]bool, len(nodes), context.temp_allocator)
	for k in used_pins do if k >= 0 && k < len(used) do used[k] = true
	for k in 0 ..< len(nodes) do if used[k] {
		inner[k] = sense_node(nl, c.ref, sym.pins[k].name)
		fmt.sbprintf(b, "%s %s %s 0\n", sense_source(c.ref, sym.pins[k].name), nodes[k], inner[k])
	}
	return inner
}

// The name of a part's element that is a subcircuit: "Amp" is "XAmp".
subckt_element_name :: proc(ref: string) -> string {
	return ref if len(ref) > 0 && (ref[0] == 'X' || ref[0] == 'x') else tcat("X", ref)
}

// A part whose value is a subcircuit: "X<ref> <nodes in port order> <name> [params]", with
// 0 V sense sources in series with its pins so that its currents can be probed.
@(private = "file")
spice_subckt_instance :: proc(
	nl: ^Netlist, b: ^strings.Builder, c: ^Comp, sym: ^Symbol, e: ^Lib_Entry, nodes: []string,
) {
	order, err := subckt_pin_map(e, sym, c)
	if len(err) > 0 {
		append(&nl.errors, fmt.tprintf("%s: %s", c.ref, err))
		return
	}
	inner := sense_pins(nl, b, c, sym, nodes, order)
	strings.write_string(b, subckt_element_name(c.ref))
	for k in order do fmt.sbprintf(b, " %s", inner[k])
	fmt.sbprintf(b, " %s\n", sheet_use(nl, c, e) if entry_is_sheet(e) else strings.trim_space(c.value))
}

// LTspice accepts ".tran <stop>"; SPICE needs ".tran <step> <stop>".
spice_fix_directive :: proc(line: string) -> string {
	l := line
	f := strings.fields(l, context.temp_allocator)
	// LTspice's startup: the sources ramp up instead (startup_schematic)
	if len(f) > 1 && lower(f[0]) == ".tran" {
		kept := make([dynamic]string, context.temp_allocator)
		for w in f do if lower(w) != "startup" do append(&kept, w)
		if len(kept) < len(f) {
			f = kept[:]
			l = strings.join(f, " ", context.temp_allocator)
		}
	}
	if len(f) >= 3 && (lower(f[0]) == ".param" || lower(f[0]) == ".params") {
		return tcat(f[0], " ", param_with_equals(strings.trim_space(strings.trim_space(l)[len(f[0]):])))
	}
	// ".tran 20u": a step of a thousandth of the stop time, which SPICE needs (also when the
	// stop time is an expression, ".tran {ts}")
	// (".tran 100m uic" too: the stop time is the only number)
	if len(f) >= 2 && lower(f[0]) == ".tran" && (len(f) == 2 || (len(f) == 3 && lower(f[2]) == "uic")) {
		uic := " uic" if len(f) == 3 else ""
		if step := spice_tran_step(f[1]); len(step) > 0 do return tcat(".tran ", step, " ", f[1], uic)
	}
	// LTspice's step 0 (".tran 0 500m 0 10u": LTspice picks it), which ngspice refuses: the same
	// thousandth of the stop time
	if len(f) >= 3 && lower(f[0]) == ".tran" && lower(f[2]) != "uic" {
		if v, ok := parse_eng(f[1]); ok && v == 0 {
			if step := spice_tran_step(f[2]); len(step) > 0 {
				f[1] = step
				return strings.join(f, " ", context.temp_allocator)
			}
		}
	}
	return l
}

// The step and the stop time of a .tran, which a source's times it does not give are.
Tran_Times :: struct {
	step, stop: string,
}

// Those of a .tran's arguments; the step a thousandth of the stop time when it gives none, or 0
// (LTspice's: it picks it).
tran_times :: proc(args: string) -> (tm: Tran_Times, ok: bool) {
	f := make([dynamic]string, context.temp_allocator)
	for w in strings.fields(args, context.temp_allocator) {
		if lower(w) != "uic" && lower(w) != "startup" do append(&f, w)
	}
	if len(f) == 0 do return
	tm.stop = f[1] if len(f) > 1 else f[0]
	if len(f) > 1 do if v, num := parse_eng(f[0]); !num || v != 0 do return {f[0], f[1]}, true
	tm.step = spice_tran_step(tm.stop)
	if len(tm.step) == 0 do tm.step = tcat("{(", tm.stop, ")/1000}")
	return tm, true
}

// Those of the schematic's .tran, the last when it has several.
sch_tran_times :: proc(s: ^Schematic, sim: ^Simulator_Def) -> (tm: Tran_Times, ok: bool) {
	for args in card_lines(s, sim, ".tran") do if x, is := tran_times(args); is do tm, ok = x, true
	return
}

// "V1 a 0 PULSE(0 1 2u 1u 1u)" with the pulse's width, which a source does not have to give: the
// .tran's stop time (ngspice's manual, Xyce, VACASK). ngspice takes 0 when the fall time is the last
// value given, and goes straight back to the first level.
pulse_widths_given :: proc(text: string, stop: string) -> string {
	lines := split_lines(text)
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for k := 0; k < len(lines); {
		n := k
		t := strings.trim_left_space(lines[n])
		k += 1
		if n > 0 && len(t) > 0 && (t[0] | 0x20 == 'v' || t[0] | 0x20 == 'i') {
			m := card_end(lines, n, proc(l: string) -> string {return strings.trim_space(l)})
			card := card_joined(lines[n:m])
			value := after_words(card, 3)
			changed := false
			words := source_words(value) if strings.contains(lower(value), "pulse") else nil
			for &w in words do if strings.has_prefix(lower(w), "pulse(") && strings.has_suffix(w, ")") {
				a := value_words(w[len("pulse("):len(w) - 1])
				if len(a) != 5 do continue
				w = tcat("PULSE(", strings.join(a, " ", context.temp_allocator), " ", stop, ")")
				changed = true
			}
			if changed {
				source := strings.join(words[:], " ", context.temp_allocator)
				append(&out, tcat(strings.trim_suffix(card, value), source))
				k = m
				continue
			}
		}
		append(&out, lines[n])
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}

// The step of a .tran that gives none: a thousandth of its stop time (a number or {expression});
// "" for another stop time.
@(private = "file")
spice_tran_step :: proc(stop: string) -> string {
	if v, ok := parse_eng(stop); ok do return fmt_spice(v / 1000)
	if strings.has_prefix(stop, "{") && strings.has_suffix(stop, "}") {
		return tcat("{(", stop[1:len(stop) - 1], ")/1000}")
	}
	return ""
}

sim_is_ngspice :: proc(sim: ^Simulator_Def) -> bool {
	if lower(sim.id) == "ngspice" do return true
	return len(sim.command) > 0 && strings.contains(lower(base_name(sim.command[0])), "ngspice")
}

// What in a netlist only ngspice's PSpice compatibility mode reads (vendor models are mostly
// written for PSpice): VSWITCH / ISWITCH models, TEMP in expressions, VALUE / TABLE / LAPLACE
// sources. "" when there is none. (Its .include'd files are in the text: inline_includes.)
pspice_feature :: proc(text: string) -> string {
	for l in spice_cards(text) {
		low := lower(l)
		if strings.has_prefix(low, ".model") {
			f := strings.fields(replace_parens(low), context.temp_allocator)
			if len(f) >= 3 && (f[2] == "vswitch" || f[2] == "iswitch") do return tcat(upper(f[2]), " switch models")
			continue
		}
		// TEMP inside {…}
		for i := 0; i < len(low); i += 1 {
			if low[i] != '{' do continue
			j := strings.index_byte(low[i:], '}')
			if j < 0 do break
			expr := low[i + 1:i + j]
			for k := strings.index(expr, "temp"); k >= 0; {
				before := k == 0 || !is_ident_char(expr[k - 1])
				after := k + 4 >= len(expr) || !is_ident_char(expr[k + 4])
				if before && after do return "TEMP in expressions"
				nk := strings.index(expr[k + 4:], "temp")
				k = k + 4 + nk if nk >= 0 else -1
			}
			i += j
		}
		if low[0] == 'e' || low[0] == 'g' {
			spaced, _ := strings.replace_all(low, "=", " = ", context.temp_allocator)
			spaced, _ = strings.replace_all(spaced, "{", " { ", context.temp_allocator)
			for w in strings.fields(spaced, context.temp_allocator)[1:] {
				if w == "value" || w == "table" || w == "laplace" || w == "freq" do return tcat(upper(w), " sources")
			}
		}
	}
	return ""
}

// LTspice's ratings on a resistor, capacitor or inductor line of a subcircuit, "R6 drvlp LO
// 22.2 tol=1" (Diodes' gate drivers), "pwr=0.25": noted, not simulated, and no other simulator
// reads them (ngspice: "unknown parameter (tol)"). The line without them.
drop_ratings :: proc(l: string) -> string {
	if len(l) < 2 || strings.index_byte("rRcClL", l[0]) < 0 || strings.index_byte(l, '=') < 0 do return l
	low := lower(l)
	if !strings.contains(low, "tol") && !strings.contains(low, "pwr") do return l
	f := strings.fields(l, context.temp_allocator)
	kept := make([dynamic]string, context.temp_allocator)
	for w in f {
		lw := lower(w)
		if strings.has_prefix(lw, "tol=") || strings.has_prefix(lw, "pwr=") do continue
		append(&kept, w)
	}
	if len(kept) == len(f) do return l
	return strings.join(kept[:], " ", context.temp_allocator)
}

// drop_ratings on every line of a netlist.
ratings_dropped :: proc(text: string) -> string {
	low := lower(text)
	if !strings.contains(low, "tol=") && !strings.contains(low, "pwr=") do return text
	b := strings.builder_make(context.temp_allocator)
	lines := split_lines(text)
	for l, i in lines {
		strings.write_string(&b, drop_ratings(l))
		if i < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}
