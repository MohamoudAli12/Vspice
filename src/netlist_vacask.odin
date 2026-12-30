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
import "core:strconv"
import "core:strings"

// The VACASK netlist: VACASK has a language of its own, so parts, sources, models,
// subcircuits, options and analyses are translated from their SPICE form.

// What the stages of netlist_vacask gather, for the text it writes at the end.
@(private = "file")
Vacask_Build :: struct {
	saves:       [dynamic]string, // the .save signals, as VACASK's: v(out) i(l1) (none: its default)
	body:        strings.Builder, // the parts' lines
	loads:       [dynamic]string, // the OSDI files: load "…"
	models:      [dynamic]string, // the toplevel model lines
	lua:         bool, // a Lua block: its outputs may jump, as an IF() source's (gear, no redo)
	used:        [dynamic]string, // the symbols, in the order the parts use them
	sub_needed:  [dynamic]^Lib_Entry, // the subcircuits the parts are
	// initial conditions for the transient analysis (VACASK takes them there, not on the
	// devices): capacitors' "ic=" (used with uic, as in SPICE) and .ic directives (always)
	dev_ic:      [dynamic]string,
	dir_ic:      [dynamic]string,
	nodeset:     [dynamic]string, // .nodeset: the operating points' starting guess
	control:     [dynamic]string, // the analyses
	params:      [dynamic]string, // parameters lines, from .param
	model_cards: [dynamic]string, // the .model directives
	verbatim:    [dynamic]string, // lines of VACASK's own syntax in the directives
	user_opts:   [dynamic][2]string, // from .options
	spice_elems: [dynamic]string, // SPICE element lines in the directives
	elem_lines:  [dynamic]string, // the same, translated
	globals:     [dynamic]string, // the nodes of the .global lines
	tran_stop:   f64, // the stop time of the longest .tran
	param_lines: [dynamic]string, // the .param assignments ("ts=20u r=1k")
	out:         Vacask_Out, // the translated subcircuits
	va_files:    [dynamic][2]string, // the Verilog-A files the parts use: name, text (embedded)
	sheets:      [dynamic]Vacask_Sheet_Part, // the parts that are blocks
}

// A part that is a block (sheets.odin): its name, its block's (Sheet_Use.name) and its nodes in
// the order of the ports.
@(private = "file")
Vacask_Sheet_Part :: struct {
	inst, sheet: string,
	nodes:       []string,
}

// What the initial conditions of a block's inside take from it (vacask_sheet_ics).
@(private = "file")
Vacask_Sheet :: struct {
	ports:          []string,
	dev_ic, dir_ic: []string,
	parts:          []Vacask_Sheet_Part,
}

@(private = "file")
vacask_build_init :: proc(vb: ^Vacask_Build, nl: ^Netlist) {
	vb.body = strings.builder_make(context.temp_allocator)
	vb.loads = make([dynamic]string, context.temp_allocator)
	vb.models = make([dynamic]string, context.temp_allocator)
	vb.used = make([dynamic]string, context.temp_allocator)
	vb.sub_needed = make([dynamic]^Lib_Entry, context.temp_allocator)
	vb.dev_ic = make([dynamic]string, context.temp_allocator)
	vb.dir_ic = make([dynamic]string, context.temp_allocator)
	vb.nodeset = make([dynamic]string, context.temp_allocator)
	vb.control = make([dynamic]string, context.temp_allocator)
	vb.params = make([dynamic]string, context.temp_allocator)
	vb.model_cards = make([dynamic]string, context.temp_allocator)
	vb.verbatim = make([dynamic]string, context.temp_allocator)
	vb.user_opts = make([dynamic][2]string, context.temp_allocator)
	vb.spice_elems = make([dynamic]string, context.temp_allocator)
	vb.elem_lines = make([dynamic]string, context.temp_allocator)
	vb.param_lines = make([dynamic]string, context.temp_allocator)
	vb.va_files = make([dynamic][2]string, context.temp_allocator)
	vb.globals = make([dynamic]string, context.temp_allocator)
	vb.sheets = make([dynamic]Vacask_Sheet_Part, context.temp_allocator)
	vb.out = Vacask_Out{
		defs = strings.builder_make(context.temp_allocator), va = strings.builder_make(context.temp_allocator),
		loads = &vb.loads, models = &vb.models, dir_ic = &vb.dir_ic, dev_ic = &vb.dev_ic,
		done = make(map[string]bool, 8, context.temp_allocator), local = nl.local,
		written = make(map[string]^Lib_Entry, 8, context.temp_allocator),
		funcs = make([dynamic]Spice_Func, context.temp_allocator),
	}
}

netlist_vacask :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, title: string) -> string {
	check_pins(nl, s)
	vb: Vacask_Build
	vacask_build_init(&vb, nl)
	nl.tran, _ = sch_tran_times(s, sim)
	vacask_schematic(nl, s, sim, &vb, &vb.models)
	// the blocks, and those in them
	sheets := make(map[string]Vacask_Sheet, 8, context.temp_allocator)
	for i := 0; i < len(nl.sheet_uses); i += 1 {
		u := nl.sheet_uses[i]
		sheets[u.name] = vacask_sheet(nl, sim, &vb, u)
	}
	vacask_sheet_ics(nl, &vb, sheets, vb.sheets[:], "", nil)
	return vacask_text(nl, &vb, sim, title)
}

// A schematic, the one netlisted or a block, into vb; the lines of its .model cards into cards.
@(private = "file")
vacask_schematic :: proc(
	nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, vb: ^Vacask_Build, cards: ^[dynamic]string,
) {
	for l in directive_lines(s, sim) do if f, ok := spice_func_parse(l); ok do append(&vb.out.funcs, f)
	vacask_parts(nl, s, sim, vb)
	vacask_directives(nl, s, sim, vb)
	vacask_models(nl, s, vb, cards)
	vacask_sine_cycles(nl, s, vb)
	vacask_top_ics(nl, vb)
}

// A block: its schematic as a subcircuit, with its .model cards and parameters in it; what it
// needs outside (files, devices, translated subcircuits) into top's.
@(private = "file")
vacask_sheet :: proc(nl: ^Netlist, sim: ^Simulator_Def, top: ^Vacask_Build, u: Sheet_Use) -> Vacask_Sheet {
	s, ports, params, outer := sheet_enter(nl, u, sim)
	defer sheet_leave(nl, outer)
	vb: Vacask_Build
	vacask_build_init(&vb, nl)
	vb.tran_stop, vb.out.sub = top.tran_stop, u.name
	// the files, devices and translated subcircuits are the whole netlist's, each once
	shared :: proc(to, from: ^Vacask_Build) {
		to.loads, to.models, to.used, to.globals, to.va_files = from.loads, from.models, from.used, from.globals,
			from.va_files
		to.out.defs, to.out.va = from.out.defs, from.out.va
		to.out.done, to.out.written = from.out.done, from.out.written
		to.lua = from.lua
	}
	shared(&vb, top)
	cards := make([dynamic]string, context.temp_allocator)
	vacask_schematic(nl, s, sim, &vb, &cards)
	b := &vb.out.defs
	nodes := make([]string, len(ports), context.temp_allocator)
	for p, i in ports do nodes[i] = vacask_net(p)
	fmt.sbprintf(
		b, "\n// %s\nsubckt %s (%s)\n", base_name(u.sheet.path), vacask_name(u.name),
		strings.join(nodes, " ", context.temp_allocator),
	)
	for p in params do fmt.sbprintf(b, "  parameters %s=%s\n", lower(p[0]), vacask_param_value(p[1]))
	for list in ([][]string{vb.params[:], cards[:]}) do for l in list do fmt.sbprintf(b, "  %s\n", l)
	for l in split_lines(strings.to_string(vb.body)) do if len(l) > 0 do fmt.sbprintf(b, "  %s\n", l)
	for list in ([][]string{vb.elem_lines[:], vb.verbatim[:]}) do for l in list do fmt.sbprintf(b, "  %s\n", l)
	strings.write_string(b, "ends\n")
	shared(top, &vb)
	return {nodes, vb.dev_ic[:], vb.dir_ic[:], vb.sheets[:]}
}

// The initial conditions inside the blocks (parts, at path: "x1:x2:" inside, nodes: the outer
// name of each node of a port there), for each part, in the analysis.
@(private = "file")
vacask_sheet_ics :: proc(
	nl: ^Netlist, top: ^Vacask_Build, sheets: map[string]Vacask_Sheet, parts: []Vacask_Sheet_Part, path: string,
	nodes: map[string]string,
) {
	for p in parts {
		sh, ok := sheets[p.sheet]
		if !ok do continue
		inside := tcat(path, p.inst, ":")
		outer := make(map[string]string, 8, context.temp_allocator)
		for port, i in sh.ports do if i < len(p.nodes) do outer[port] = ic_node_name(p.nodes[i], path, nodes)
		add :: proc(nl: ^Netlist, list: ^[dynamic]string, entries: []string, path: string, nodes: map[string]string) {
			for e in entries {
				// "node", "node", value
				f := strings.split(e, ", ", context.temp_allocator)
				v := f[len(f) - 1]
				if _, num := number_alone(v); !num {
					add_unique(&nl.warnings, fmt.tprintf(
						"VACASK: an initial condition in the block %s is left out: its value (%s) is not a number",
						strings.trim_suffix(path, ":"), v,
					))
					continue
				}
				for &n in f[:len(f) - 1] {
					n = tcat("\"", ic_node_name(strings.trim(n, "\""), path, nodes), "\"")
				}
				add_unique(list, strings.join(f, ", ", context.temp_allocator))
			}
		}
		add(nl, &top.dev_ic, sh.dev_ic, inside, outer)
		add(nl, &top.dir_ic, sh.dir_ic, inside, outer)
		vacask_sheet_ics(nl, top, sheets, sh.parts, inside, outer)
	}
}

// A node of a block at path, as the whole netlist names it.
@(private = "file")
ic_node_name :: proc(n, path: string, nodes: map[string]string) -> string {
	if n == "0" do return n
	if o, port := nodes[n]; port do return o
	return tcat(path, n)
}

// A net's name in a VACASK netlist: lower case; a name VACASK cannot read ("+v", "v-in") as
// "n_" and its letters ("n_pv", "n_vnin"). run_collect gives the results their own names back.
vacask_net :: proc(n: string) -> string {
	if n == "0" do return n
	l := lower(n)
	s := sanitize(l)
	return l if s == l && !digit_led(l) else tcat("n_", s)
}

// "1P125VREF" (TI's TPS51315): to VACASK a number ("1p125") and a name after it; an integer
// ("12") is a node name it reads.
@(private = "file")
digit_led :: proc(s: string) -> bool {
	if len(s) == 0 || s[0] < '0' || s[0] > '9' do return false
	for c in transmute([]u8)s do if c < '0' || c > '9' do return true
	return false
}

// An initial condition of the transient analysis: V(a) = v, or V(a, b) = v.
@(private = "file")
vacask_ic_entry :: proc(a, b, v: string) -> string {
	if b == "0" do return fmt.tprintf("\"%s\", %s", a, v)
	if a == "0" {
		x, num := number_alone(v)
		return fmt.tprintf("\"%s\", %s", b, vacask_num(-x) if num else tcat("-(", v, ")"))
	}
	return fmt.tprintf("\"%s\", \"%s\", %s", a, b, v)
}

// The parts: their lines, the files and models they need, the subcircuits they are.
@(private = "file")
vacask_parts :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, vb: ^Vacask_Build) {
	for &c, ci in s.comps {
		sym := part_symbol(nl, &c)
		if sym == nil do continue
		sub := comp_subckt(&c, sym, nl.local)
		if sub == nil && len(sym.vacask.line) == 0 {
			append(&nl.errors, fmt.tprintf("%s: the symbol \"%s\" has no :vacask netlist line", c.ref, sym.name))
			continue
		}
		add_unique(&vb.used, sym.name)
		nodes := make([]string, len(sym.pins), context.temp_allocator)
		for k in 0 ..< len(sym.pins) do nodes[k] = vacask_net(nl.nets.names[nl.nets.pin_net[ci][k]])
		// sense sources in series with the pins
		ns := vacask_sensed(sym, sim)
		for k in 0 ..< ns {
			inner := sense_node(nl, c.ref, sym.pins[k].name)
			fmt.sbprintf(&vb.body, "%s (%s %s) vsource dc=0\n", sense_source(c.ref, sym.pins[k].name), nodes[k], inner)
			nodes[k] = inner
		}
		if ns > 0 do add_unique(&vb.models, "model vsource vsource")
		needs := make([dynamic]string, context.temp_allocator)
		ni := nonideal_wrap(nl, &c, sym, nodes, sub != nil, true, &needs)
		strings.write_string(&vb.body, ni.text)
		nodes = ni.nodes
		for n in needs do if dev := symbol_find(n); dev != nil {
			for l in dev.vacask.loads do add_unique(&vb.loads, l)
			for m in dev.vacask.models do add_unique(&vb.models, m)
		}
		if len(ni.element) > 0 {
			append(&vb.spice_elems, ..split_lines(ni.element))
			continue
		}
		line: string
		if sym.vacask.line == "{spice}" {
			// translated from its SPICE lines, as the directives' element lines are (F, H, W, T, K
			// parts): their sense sources' nodes kept
			for l in split_lines(fill_template(nl, sym.spice, &c, sym, nodes, false)) {
				if len(strings.trim_space(l)) > 0 do append(&vb.spice_elems, strings.trim_space(l))
			}
			continue
		}
		value := c.value
		// what VACASK's own devices have not: the behavioural source of its formula
		if len(nodes) == 2 && len(sym.prefix) > 0 {
			if e, ok := vacask_formula(sym.prefix[0], c.value, nodes[0], nodes[1]); ok do value = e
		}
		if strings.contains(sym.vacask.line, "{expr}") || value != c.value {
			// a behavioural source (V=… / I=…): a Verilog-A module of its own
			l, err := vacask_behavioural(&vb.out, gnd_resolved(
				fmt.tprintf("%s %s %s %s", element_name(c.ref, sym, true), nodes[0], nodes[1], value),
			))
			if len(err) > 0 {
				append(&nl.errors, fmt.tprintf("%s: %s", c.ref, err))
				continue
			}
			line = l
		} else if sub != nil {
			order, err := subckt_pin_map(sub, sym, &c)
			if len(err) > 0 {
				append(&nl.errors, fmt.tprintf("%s: %s", c.ref, err))
				continue
			}
			ln := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&ln, "%s (", element_name(c.ref, sym, true))
			for k, i in order {
				if i > 0 do strings.write_byte(&ln, ' ')
				strings.write_string(&ln, nodes[k])
			}
			if entry_is_va(sub) {
				// a Verilog-A module: its model and the instance's parameters
				tail, verr := vacask_va_use(nl, vb, sub, c.value)
				if len(verr) > 0 {
					append(&nl.errors, fmt.tprintf("%s: %s", c.ref, verr))
					continue
				}
				fmt.sbprintf(&ln, ") %s", tail)
			} else if entry_is_lua(sub) {
				// a Lua block: the plugin's model, ground as its reference, its file and parameters
				model, model_line, tail, lerr := lua_use(sub, c.value, true, nl)
				if len(lerr) > 0 {
					append(&nl.errors, fmt.tprintf("%s: %s", c.ref, lerr))
					continue
				}
				plugin_path, _ := lua_plugin()
				add_unique(&vb.loads, plugin_path)
				vb.lua = true
				add_unique(&vb.models, model_line)
				fmt.sbprintf(&ln, " 0) %s %s", model, tail)
			} else if entry_is_sheet(sub) {
				v := vacask_inst_value(c.value, nl.local)
				call := c
				call.value = v
				v = sheet_use(nl, &call, sub)
				ns := make([]string, len(order), context.temp_allocator)
				for k, i in order do ns[i] = nodes[k]
				append(&vb.sheets, Vacask_Sheet_Part{element_name(c.ref, sym, true), value_name(v), ns})
				fmt.sbprintf(&ln, ") %s", v)
			} else {
				// the subcircuit and its parameters (as reals, without PARAMS:)
				fmt.sbprintf(&ln, ") %s", vacask_inst_value(c.value, nl.local))
				append(&vb.sub_needed, sub)
			}
			line = strings.to_string(ln)
		} else {
			// a resistor with a .model RES ("RMOD 3k" or "3k RMOD"): that model, then the value
			// (the template's vspice_r has no model)
			all: string
			if m, v, ok := resistor_model_value(sym, c.value); ok && len(nodes) == 2 {
				all = vacask_model_resistor(element_name(c.ref, sym, true), nodes[0], nodes[1], m, v)
			} else do all = fill_template(nl, sym.vacask.line, &c, sym, nodes, true)
			all = tcat(all, ni.suffix)
			line = vacask_device_ic(nl, &c, all, vb)
		}
		strings.write_string(&vb.body, line)
		strings.write_byte(&vb.body, '\n')
		for l in sym.vacask.loads do add_unique(&vb.loads, l)
		for m in sym.vacask.models do add_unique(&vb.models, m)
		// VACASK's own sources, which a symbol's :models need not have
		devices := vacask_devices(line)
		for m in ([?]string{"vsource", "isource", "vcvs", "vccs"}) do if devices[m] {
			add_unique(&vb.models, fmt.tprintf("model %s %s", m, m))
		}
	}
}

// The model of a device's line: "vspice_c" of "c1 (a b) vspice_c c=1n" ("": no such line).
@(private = "file")
vacask_device :: proc(line: string) -> string {
	open := strings.index_byte(line, '(')
	if open < 0 do return ""
	f := strings.fields(line[group_end(line, open):], context.temp_allocator)
	return f[0] if len(f) > 0 else ""
}

@(private = "file")
vacask_devices :: proc(lines: string) -> map[string]bool {
	out := make(map[string]bool, 4, context.temp_allocator)
	for l in split_lines(lines) do out[vacask_device(l)] = true
	return out
}

// The value of a part whose formula VACASK's own device of that kind (the letter of its name)
// cannot take, as a behavioural source's: a source's SFFM(vo va fc mdi fs), and a resistor that
// depends on a voltage, "R={1k*V(in)}", as the current V(a,b)/R.
@(private = "file")
vacask_formula :: proc(kind: u8, value, a, b: string) -> (e: string, ok: bool) {
	switch kind | 0x20 {
	case 'v', 'i':
		f := sffm_expr(value) or_return
		return tcat("V=" if kind | 0x20 == 'v' else "I=", f), true
	case 'r':
		v := strings.trim_space(value)
		if len(v) > 2 && v[0] | 0x20 == 'r' && strings.has_prefix(strings.trim_space(v[1:]), "=") {
			v = strings.trim_space(strings.trim_space(v[1:])[1:])
		}
		if !strings.has_prefix(v, "{") || group_end(v, 0) != len(v) || !strings.contains(lower(v), "v(") do return
		return fmt.tprintf("I=V(%s,%s)/(%s)", a, b, v[1:len(v) - 1]), true
	}
	return
}

// A resistor with a .model RES (TC1, TC2 …) as VACASK has it: "r4 (a 0) rmod r=3000.0".
vacask_model_resistor :: proc(name, a, b, model, value: string) -> string {
	return fmt.tprintf("%s (%s %s) %s r=%s", name, a, b, vacask_name(model), vacask_value(value))
}

// A resistor part's value that names its model: the model and the value, either order
// ("RMOD 3k" as PSpice writes it, "3k RMOD" as ngspice).
@(private = "file")
resistor_model_value :: proc(sym: ^Symbol, value: string) -> (model, v: string, ok: bool) {
	if !strings.has_prefix(upper(sym.prefix), "R") do return
	f := strings.fields(value, context.temp_allocator)
	if len(f) != 2 do return
	for k in 0 ..< 2 {
		m, x := f[k], f[1 - k]
		if is_identifier(m) && !is_number_token(m) && is_number_token(x) do return m, x, true
	}
	return
}

// A part's lines without SPICE's "ic=…" on a C or L: VACASK's devices have no such parameter.
// A capacitor's voltage and an inductor's current ("l1:flow(br)", which VACASK's ic list takes
// as it takes a node) go into the transient analysis with uic (vb.dev_ic); with uic the run
// starts from 0 V and 0 A anyway, so ic=0 is dropped; on other parts a warning says it is left
// out.
@(private = "file")
vacask_device_ic :: proc(nl: ^Netlist, c: ^Comp, all: string, vb: ^Vacask_Build) -> string {
	out_lines := make([dynamic]string, context.temp_allocator)
	for dev_line in strings.split(all, "\n", context.temp_allocator) {
		if strings.contains(lower(dev_line), " ic=") {
			kept := make([dynamic]string, context.temp_allocator)
			// the device's two nodes: "name (a b) model …"
			pa, pb := "", ""
			if o, cl_ := strings.index_byte(dev_line, '('), strings.index_byte(dev_line, ')'); o >= 0 && cl_ > o {
				nf := strings.fields(dev_line[o + 1:cl_], context.temp_allocator)
				if len(nf) >= 2 do pa, pb = nf[0], nf[1]
			}
			for w in strings.fields(dev_line, context.temp_allocator) {
				if strings.has_prefix(lower(w), "ic=") {
					v, ok := parse_eng(w[3:])
					device := vacask_device(dev_line)
					if device == "vspice_c" && ok && len(pa) > 0 {
						append(&vb.dev_ic, vacask_ic_entry(pa, pb, vacask_num(v)))
					} else if device == "vspice_l" && ok {
						if v != 0 {
							append(&vb.dev_ic, fmt.tprintf(
								"\"%s:flow(br)\", %s", strings.fields(dev_line, context.temp_allocator)[0],
								vacask_num(v),
							))
						}
					} else if !ok || v != 0 {
						append(
							&nl.warnings, fmt.tprintf("%s: %s is not supported by VACASK and was left out", c.ref, w),
						)
					}
					continue
				}
				append(&kept, w)
			}
			append(&out_lines, strings.join(kept[:], " ", context.temp_allocator))
			continue
		}
		append(&out_lines, dev_line)
	}
	return strings.join(out_lines[:], "\n", context.temp_allocator)
}

// The directives: analyses, .ic, .param, .model, .options; SPICE element lines (translated
// later, like a subcircuit's), and lines of VACASK's own syntax (#vacask blocks).
@(private = "file")
vacask_directives :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, vb: ^Vacask_Build) {
	dl := directive_lines(s, sim, nl.temp)
	n_op, n_tran, n_ac, n_dc, n_noise := 0, 0, 0, 0, 0
	vacask_node_values(nl, dl, ".ic", &vb.dir_ic)
	vacask_node_values(nl, dl, ".nodeset", &vb.nodeset)
	// .save V(out) V(a,b) I(L1): save v(out) v(a) v(b) i(l1) (the viewer takes the difference)
	if sl := save_list(dl); sl.given && !sl.all {
		if len(sl.other) > 0 {
			append(&nl.warnings, tcat(
				"VACASK: .save ", strings.join(sl.other[:], " ", context.temp_allocator), " is ngspice's: not saved",
			))
		}
		elements := spice_elements(strings.to_string(vb.body))
		for sg in sl.signals {
			if sg.kind == 'v' {
				for n in sg.nodes do if n != "0" do append(&vb.saves, fmt.tprintf("v(%s)", vacask_net(n)))
				continue
			}
			name, _ := vacask_part(s, sg.nodes[0])
			if el := saved_current_element(s, sim, sg.nodes[0], elements); len(el) > 0 do name = el
			append(&vb.saves, fmt.tprintf("i(%s)", name))
		}
	}
	// .nodeset: the guess of each analysis that solves an operating point
	ns := tcat(" nodeset={", strings.join(vb.nodeset[:], ", ", context.temp_allocator), "}") if len(vb.nodeset) > 0 else
		""
	vacask_own := make(map[string]bool, 16, context.temp_allocator)
	for tx in s.texts {
		if !tx.directive do continue
		tt := strings.trim_left_space(tx.text)
		if !strings.has_prefix(tt, "#") do continue
		if own, ok := directive_for(tx.text, sim); ok && own != tx.text {
			for l in split_lines(own) do vacask_own[strings.trim_space(l)] = true
		}
	}
	depth := 0
	for l in dl {
		t := strings.trim_space(l)
		if len(t) > 0 && !vacask_own[t] do t = strings.trim_space(t[:inline_comment_at(t)])
		if len(t) == 0 || t[0] == '*' do continue
		// .subckt blocks and .include files are read into nl.local and translated when used
		depth = subckt_depth(depth, t)
		if depth > 0 || directive_cmd(t) == ".ends" do continue
		if _, inc := include_path(t, nl.base.dir); inc do continue
		if t[0] == '+' do continue
		if t[0] != '.' {
			// SPICE element lines ("V1 in 0 PULSE(…)", "R5 a b 1k") are translated like the
			// lines of a subcircuit; the lines of #vacask blocks are VACASK syntax
			if !vacask_own[t] && spice_element_line(t) {
				append(&vb.spice_elems, gnd_resolved(t))
				continue
			}
			append(&vb.verbatim, t)
			continue
		}
		f := strings.fields(replace_parens(t), context.temp_allocator)
		cmd := lower(f[0])
		switch cmd {
		case ".end", ".backanno", ".ic", ".nodeset", ".func": // read above
		case ".op":
			n_op += 1
			append(&vb.control, fmt.tprintf("analysis op%d op%s", n_op, ns))
		case ".tran":
			n_tran += 1
			if a := vacask_tran(nl, f, n_tran, vb); len(a) > 0 {
				append(&vb.control, tcat(a, ns) if !strings.contains(a, "icmode=\"uic\"") else a)
			}
		case ".ac":
			n_ac += 1
			if len(f) < 5 do continue // said by analysis_check
			append(&vb.control, fmt.tprintf("analysis ac%d ac %s%s", n_ac, vacask_freqs(f[1:5]), ns))
		case ".noise":
			// .noise V(out) V1 dec points fstart fstop: after replace_parens,
			// f = .noise V out V1 dec points fstart fstop
			if len(f) < 8 do continue // said by analysis_check
			if lower(f[1]) != "v" || strings.contains(f[2], ",") {
				append(&nl.errors, ".noise needs: V(out) source dec|oct|lin points fstart fstop (one output node)")
				continue
			}
			n_noise += 1
			src, _ := vacask_part(s, f[3])
			append(&vb.control, fmt.tprintf(
				"analysis noise%d noise out=[\"%s\"] in=\"%s\" %s%s", n_noise, vacask_net(f[2]), src,
				vacask_freqs(f[4:8]), ns,
			))
		case ".dc":
			n_dc += 1
			if len(f) < 5 do continue // said by analysis_check
			// a second source (".dc VD 0 3 0.5 VG 1 2 0.5"): the outer loop, VACASK's first sweep
			// (its last is the inner one, SPICE's first)
			// (of a source, a resistor or the temperature, a from, a to and a step)
			for k := 5 if len(f) >= 9 else 1; k > 0; k -= 4 {
				if !is_number_token(strings.trim_left(f[k + 1], "+-")) && f[k + 1][0] != '{' &&
						is_identifier(f[k + 1]) {
					append(&nl.errors, fmt.tprintf(
						"%s: VACASK sweeps from a value to a value by a step. %s", t, DC_CORRECT,
					))
					break
				}
				name, prefix := vacask_part(s, f[k])
				of := fmt.tprintf("instance=\"%s\" parameter=\"%s\"", name, "r" if prefix == 'r' else "dc")
				if prefix == 't' && lower(f[k]) == "temp" do of = "option=\"temp\""
				append(&vb.control, fmt.tprintf(
					"sweep %s %s from=%s to=%s step=%s", name, of, vacask_value(f[k + 1]), vacask_value(f[k + 2]),
					vacask_value(f[k + 3]),
				))
			}
			append(&vb.control, fmt.tprintf("  analysis dc%d op%s", n_dc, ns))
		case ".param", ".params":
			r := vacask_assignments(funcs_applied(t[len(f[0]):], vb.out.funcs[:]))
			append(&vb.params, tcat("parameters ", r))
			append(&vb.param_lines, r)
		case ".global":
			for n in f[1:] do if n != "0" && !strings.equal_fold(n, "gnd") do add_unique(&vb.globals, vacask_net(n))
		case ".model":
			append(&vb.model_cards, t)
		case ".option", ".options", ".opt", ".opts":
			vacask_options(nl, t, &vb.user_opts)
		case ".save": // read below
		case ".print": append(&nl.warnings, tcat("VACASK: \"", t, PRINT_LEFT_OUT))
		case:
			append(&nl.warnings, fmt.tprintf(
				"VACASK: \"%s\" is ignored (put VACASK lines in a directive starting with #vacask)", t,
			))
		}
	}
	if n_op + n_tran + n_ac + n_dc + n_noise == 0 && !nl.has_fra && len(nl.sheet.name) == 0 &&
			!strings.contains(strings.join(vb.verbatim[:], "\n", context.temp_allocator), "analysis") {
		append(&nl.errors, "no analysis: add a .tran, .ac, .dc or .op directive (Simulate › Edit simulation command)")
	}
}

// The node voltages of the directive lines of a card ("v(node)=value v(a,b)=value"), as entries of
// a VACASK list: .ic (the transient analyses' initial conditions), .nodeset (the operating
// points' guess).
@(private = "file")
vacask_node_values :: proc(nl: ^Netlist, dl: []string, card: string, into: ^[dynamic]string) {
	net :: proc(n: string, data: rawptr) -> string {return vacask_net(n)}
	depth := 0 // in a subcircuit (a .cir's .subckt block): its own nodes, not the circuit's
	for l in dl {
		t := strings.trim_space(l)
		depth = subckt_depth(depth, t)
		if depth > 0 do continue
		if len(t) <= len(card) || lower(t[:len(card)]) != card || (t[len(card)] != ' ' && t[len(card)] != '\t') {
			continue
		}
		if !node_values_into(t[len(card):], net, nil, nil, into) do append(&nl.warnings, tcat("cannot read ", t))
	}
}

// The entries "v(a)=1 v(b,c)={x}" of an .ic or .nodeset line (after its card), PSpice's "V(a) 1"
// too, into a VACASK list: each node through node(n, data); each value through value(v, data)
// when given ("" leaves the entry out), else vacask_value. False when a part cannot be read.
@(private = "file")
node_values_into :: proc(
	t: string, node: proc(n: string, data: rawptr) -> string, value: proc(v: string, data: rawptr) -> string,
	data: rawptr, into: ^[dynamic]string,
) -> bool {
	i := 0
	for {
		for i < len(t) && (t[i] == ' ' || t[i] == '\t' || t[i] == ',') do i += 1
		if i >= len(t) do return true
		if t[i] | 0x20 != 'v' do return false
		i += 1
		for i < len(t) && t[i] == ' ' do i += 1
		if i >= len(t) || t[i] != '(' do return false
		c := strings.index_byte(t[i:], ')')
		if c < 0 do return false
		nodes := make([dynamic]string, context.temp_allocator)
		for n in strings.fields(
			strings.trim_space(
				strings.join(strings.split(t[i + 1:i + c], ",", context.temp_allocator), " ", context.temp_allocator),
			),
			context.temp_allocator,
		) {
			append(&nodes, node(n, data))
		}
		i += c + 1
		for i < len(t) && (t[i] == ' ' || t[i] == '\t' || t[i] == '=') do i += 1
		// the value: a word, or a braced expression (spaces inside)
		s := i
		if i < len(t) && t[i] == '{' {
			i = group_end(t, i)
		} else do for i < len(t) && t[i] != ' ' && t[i] != '\t' do i += 1
		if s == i || len(nodes) == 0 || len(nodes) > 2 do return false
		v := value(t[s:i], data) if value != nil else vacask_value(t[s:i])
		if len(v) > 0 do append(into, vacask_ic_entry(nodes[0], nodes[1] if len(nodes) > 1 else "0", v))
	}
}

// The name of the part ref in the netlist and the letter of its kind, for the lines that name one
// (.save I(R1), .dc V1 …, .noise V(out) V1 …): a part of the schematic, else an element of a
// directive.
vacask_part :: proc(s: ^Schematic, ref: string) -> (name: string, kind: u8) {
	for &c in s.comps do if strings.equal_fold(c.ref, ref) {
		if sym := symbol_find(c.sym); sym != nil {
			return element_name(c.ref, sym, true), sym.prefix[0] | 0x20 if len(sym.prefix) > 0 else 0
		}
	}
	return sanitize(ref), ref[0] | 0x20
}

// The assignments of a .param line ("a=2, b={a*2}", "Ton (D*T)") in VACASK's form: "a=2.0 b=a*2.0".
@(private = "file")
vacask_assignments :: proc(rest: string) -> string {
	r := param_with_equals(rest)
	set := assignments(r)
	out := make([]string, len(set), context.temp_allocator)
	for n, k in set {
		v := strings.trim_space(r[n[1]:set[k + 1][0] if k + 1 < len(set) else len(r)])
		out[k] = tcat(lower(r[n[0]:n[1]]), "=", vacask_param_value(strings.trim_right(v[1:], ", \t")))
	}
	return strings.join(out, " ", context.temp_allocator)
}

// The analysis line of a .tran (the n-th), with its initial conditions; "" after an error.
@(private = "file")
vacask_tran :: proc(nl: ^Netlist, f: []string, n: int, vb: ^Vacask_Build) -> string {
	pos := make([dynamic]string, context.temp_allocator)
	uic := false
	for x in f[1:] {
		if lower(x) == "uic" do uic = true
		else if lower(x) != "startup" do append(&pos, x) // the sources ramp up instead (startup_schematic)
	}
	tm, ok := tran_times(strings.join(pos[:], " ", context.temp_allocator))
	if !ok {
		append(&nl.errors, ".tran needs a stop time")
		return ""
	}
	if stop, num := parse_eng(tm.stop); num do vb.tran_stop = max(vb.tran_stop, stop)
	a := fmt.tprintf("analysis tran%d tran step=%s stop=%s", n, vacask_value(tm.step), vacask_value(tm.stop))
	if len(pos) > 2 do a = tcat(a, " start=", vacask_value(pos[2]))
	a = tcat(a, " maxstep=", vacask_value(pos[3] if len(pos) > 3 else tm.step))
	if uic do a = tcat(a, " icmode=\"uic\"")
	// the initial conditions: when the control block is written (vacask_ics_filled), as the
	// subcircuits of the directives' X lines are translated after the analyses
	return tcat(a, IC_UIC_MARK if uic else IC_MARK)
}

// The names a .param line assigns: "ts=20u gain = 2*a" gives ts and gain.
@(private = "file")
param_names :: proc(r: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for k := 0; k < len(r); k += 1 {
		if r[k] != '=' do continue
		e := k
		for e > 0 && (r[e - 1] == ' ' || r[e - 1] == '\t') do e -= 1
		st := e
		for st > 0 && is_ident_char(r[st - 1]) do st -= 1
		if st < e do append(&out, r[st:e])
	}
	return out[:]
}

// Whether a line has name as a word of its own (not part of a longer name).
@(private = "file")
word_in :: proc(line, name: string) -> bool {
	for k := 0; k + len(name) <= len(line); k += 1 {
		if !strings.equal_fold(line[k:k + len(name)], name) do continue
		before := k == 0 || !is_ident_char(line[k - 1])
		after := k + len(name) == len(line) || !is_ident_char(line[k + len(name)])
		if before && after do return true
	}
	return false
}

// LTspice's SINE(Voff Vamp Freq Td Theta Phi Ncycles) stops after Ncycles; VACASK's sine
// goes on. The same while the transient analysis ends by then; else a warning says so.
@(private = "file")
vacask_sine_cycles :: proc(nl: ^Netlist, s: ^Schematic, vb: ^Vacask_Build) {
	check :: proc(nl: ^Netlist, vb: ^Vacask_Build, ref, value: string) {
		for tk in source_tokens(value) {
			lt := lower(tk)
			if !strings.has_prefix(lt, "sine(") do continue
			o, c := strings.index_byte(tk, '('), strings.last_index_byte(tk, ')')
			a := strings.fields(tk[o + 1:c if c > o else len(tk)], context.temp_allocator)
			if len(a) < 7 do continue
			n, nok := parse_eng(a[6])
			freq, fok := parse_eng(a[2])
			td, _ := parse_eng(a[3])
			if !nok || !fok || n <= 0 || freq <= 0 do continue
			ends := td + n / freq
			if vb.tran_stop > ends * (1 + 1e-9) {
				append(&nl.warnings, fmt.tprintf(
					"%s: VACASK's sine does not stop after Ncycles=%s (at %s s): from there on the run differs from " +
					"LTspice's (the .tran goes on to %s s)",
					ref, a[6], fmt.tprintf("%.6g", ends), fmt.tprintf("%.6g", vb.tran_stop),
				))
			}
		}
	}
	for &c in s.comps do check(nl, vb, c.ref, c.value)
	for l in vb.spice_elems {
		f := strings.fields(l, context.temp_allocator)
		if len(f) > 0 do check(nl, vb, f[0], l)
	}
}

// The models (from the directives, the libraries and the defaults) and subcircuits, and the
// directives' SPICE element lines. into: where the .model cards' lines go.
@(private = "file")
vacask_models :: proc(nl: ^Netlist, s: ^Schematic, vb: ^Vacask_Build, into: ^[dynamic]string) {
	defined := make(map[string]bool, 16, context.temp_allocator)
	for m in vb.model_cards {
		ff := strings.fields(replace_parens(m), context.temp_allocator)
		if len(ff) > 1 do defined[lower(ff[1])] = true
	}
	cards, defaults := needed_models(s, defined, nl.local, nl.options.default_models)
	all_cards := make([dynamic]string, context.temp_allocator)
	append(&all_cards, ..vb.model_cards[:])
	for e in cards {
		if entry_is_sheet(e) do continue // (vacask_sheet)
		if e.subckt {
			vacask_subckt(nl, &vb.out, e)
			continue
		}
		if entry_is_device(e) do continue // the parts' lines have them (vacask_va_use, lua_use)
		append(&all_cards, e.text)
	}
	for e in vb.sub_needed do vacask_subckt(nl, &vb.out, e)
	for t in vb.spice_elems {
		line, err := vacask_directive_element(nl, &vb.out, t, defined)
		if len(err) > 0 {
			append(&nl.errors, tcat("VACASK: ", err))
			continue
		}
		append(&vb.elem_lines, line)
	}
	append(&all_cards, ..defaults[:])
	for card in all_cards {
		lt_diode_warn(nl, card, "VACASK")
		osdi, line, err := vacask_model(card)
		if len(err) > 0 {
			append(&nl.errors, err)
			continue
		}
		add_unique(&vb.loads, osdi)
		add_unique(into, line)
	}
}

// The netlist: loads, parameters, models, subcircuits, the parts, then the control block.
@(private = "file")
vacask_text :: proc(nl: ^Netlist, vb: ^Vacask_Build, sim: ^Simulator_Def, title: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s\n%s\n", title, generated_line("//", version = true))
	for l in vb.loads do fmt.sbprintf(&b, "load %s\n", vacask_quoted(l))
	strings.write_byte(&b, '\n')
	if len(vb.globals) > 0 do fmt.sbprintf(&b, "global %s\n", strings.join(vb.globals[:], " ", context.temp_allocator))
	for p in vb.params do fmt.sbprintf(&b, "%s\n", p)
	for m in vb.models do fmt.sbprintf(&b, "%s\n", m)
	for name in vb.used {
		sym := symbol_find(name)
		if len(sym.vacask.defs) > 0 do fmt.sbprintf(&b, "\n%s\n", sym.vacask.defs)
	}
	strings.write_string(&b, strings.to_string(vb.out.defs))
	strings.write_byte(&b, '\n')
	strings.write_string(&b, strings.to_string(vb.body))
	for l in vb.elem_lines do fmt.sbprintf(&b, "%s\n", l)
	for l in sim.lines do fmt.sbprintf(&b, "%s\n", l)
	for l in nl.options.extra_lines do fmt.sbprintf(&b, "%s\n", l)
	ctrl_opts := make([dynamic]string, context.temp_allocator)
	ctrl_extra := make([dynamic]string, context.temp_allocator)
	for v in vb.verbatim {
		// user lines: control statements go into the control block, options before the
		// analyses (VACASK applies them to the analyses that follow)
		low := lower(v)
		if strings.has_prefix(low, "options") {
			append(&ctrl_opts, v)
		} else if strings.has_prefix(low, "analysis") || strings.has_prefix(low, "sweep") ||
				strings.has_prefix(low, "save") {
			append(&ctrl_extra, v)
		} else {
			fmt.sbprintf(&b, "%s\n", v)
		}
	}
	vacask_control(&b, vb, ctrl_opts[:], ctrl_extra[:])
	return strings.to_string(b)
}

// The control block: options (Vspice's for subcircuits and switches, then the schematic's),
// the analyses; and the Verilog-A of the switch model and the behavioural sources after it.
@(private = "file")
vacask_control :: proc(b: ^strings.Builder, vb: ^Vacask_Build, ctrl_opts, ctrl_extra: []string) {
	if len(vb.saves) > 0 {
		fmt.sbprintf(b, "\ncontrol\n  save %s\n", strings.join(vb.saves[:], " ", context.temp_allocator))
	} else do strings.write_string(b, "\ncontrol\n  save default\n")
	// the analyses see circuit variables, not the circuit's parameters: a .param an analysis
	// uses (".tran {ts}") is a variable too
	for r in vb.param_lines {
		used := false
		for name in param_names(r) do for c in vb.control do if word_in(c, name) do used = true
		if used do fmt.sbprintf(b, "  var %s\n", r)
	}
	opts := make([dynamic][2]string, context.temp_allocator)
	// (a subcircuit's switches too: TI's LMR50410 has its power switches in subcircuits)
	switches := strings.contains(strings.to_string(vb.body), " vspice_vsw") ||
		strings.contains(strings.to_string(vb.out.defs), " vspice_vsw") || has_switch_model(vb.models[:])
	// translated SPICE subcircuits: converge on the solution only, as SPICE does (vendor
	// models have milliohm parasitics whose KCL residual rounding exceeds abstol); likewise
	// switches, whose off resistance (up to GΩ) leaves nodes almost floating; and Verilog-A
	// devices, written for SPICE-like simulators: a model whose internal unknowns are no
	// voltages (the Hefner IGBT's charge, mobility and carrier density) has residuals far
	// from any current's abstol, and its first switching edge stops at "Timestep too small"
	if len(vb.out.done) > 0 || switches || len(vb.va_files) > 0 do set_option(&opts, "nr_residualcheck", "0")
	// such a model's state settles in more than 10 iterations at a hard edge (the IGBT turning
	// on into a resistor: ngspice gives up there too)
	if len(vb.va_files) > 0 do set_option(&opts, "tran_itl", "50")
	if switches {
		// Hard switching (power converters): at every switch edge diodes commutate and
		// nodes with no capacitance (diode–transformer nodes) jump. VACASK's defaults then
		// give up where SPICE carries on:
		// - trapezoidal integration rings on the inductors and drives the step to ~1e-14 s
		//   (SPICE users set .options method=gear for this; VACASK's default is trap),
		// - 10 NR iterations are too few for the diodes' junction limiting to settle,
		// - a step whose LTE is 2.5x too big is rejected even at the smallest possible step
		//   ("Timestep too small"), where SPICE accepts it.
		// .options in the schematic (method=, itl4=) and #vacask options lines still win.
		set_option(&opts, "tran_method", "\"gear\"")
		set_option(&opts, "tran_itl", "50")
		set_option(&opts, "tran_redofactor", "10")
	}
	// IF() sources (PSpice's logic gates, TI's power converters: "IF(V(A) > 0.5, 1, 0)" before an
	// RC) jump from 0 to 1: the local error at a jump is never small, and VACASK rejects step
	// after step down to "Timestep too small" (Xyce likewise: xyce_fixups). Gear's method without
	// rejecting on the local error (the step still follows it, and maxstep) runs the LMR50410
	// within 2 % of ngspice. A Lua block's output jumps likewise (a bool's edge, a step's new
	// value): its clock's edges stop VACASK at "Timestep too small" otherwise.
	if_logic := strings.contains(strings.to_string(vb.out.va), "vspice_if(")
	if if_logic || vb.lua {
		set_option(&opts, "tran_method", "\"gear\"")
		set_option(&opts, "tran_redofactor", "0")
	}
	for o in vb.user_opts do set_option(&opts, o[0], o[1])
	if len(opts) > 0 {
		strings.write_string(b, "  options")
		for o in opts do fmt.sbprintf(b, " %s=%s", o[0], o[1])
		strings.write_byte(b, '\n')
	}
	for c in ctrl_opts do fmt.sbprintf(b, "  %s\n", c)
	for c in vb.control do fmt.sbprintf(b, "  %s\n", vacask_ics_filled(c, vb))
	for c in ctrl_extra do fmt.sbprintf(b, "  %s\n", c)
	strings.write_string(b, "endc\n")
	for l in vb.loads {
		if l == VSPICE_VSW_FILE {
			fmt.sbprintf(b, "\nembed \"%s\" <<<FILE\n%s>>>FILE\n", VSPICE_VSW_FILE, VSPICE_VSW_VA)
		}
	}
	// the behavioural voltage sources smoothed as Xyce's (BS_SMOOTH) with IF() sources among them
	if va := strings.to_string(vb.out.va); len(va) > 0 {
		fmt.sbprintf(
			b, "\nembed \"%s\" <<<FILE\n%s%s%s>>>FILE\n", VSPICE_BS_FILE, VSPICE_BS_HEAD,
			BS_SMOOTH_DEFINE if if_logic else "", va,
		)
	}
	for f in vb.va_files {
		fmt.sbprintf(
			b, "\nembed \"%s\" <<<FILE\n%s%s>>>FILE\n", f[0], f[1], "" if strings.has_suffix(f[1], "\n") else "\n",
		)
	}
}

// A part of Verilog-A module e, value its value ("va_opamp gbw=10Meg"): its file loaded (and
// embedded: the netlist stands alone; VACASK compiles it once, while it is unchanged), the
// model line its model parameters make, and the instance's tail: the model and the instance
// parameters (those declared (*type="instance"*)). VACASK's names are lower case.
@(private = "file")
vacask_va_use :: proc(nl: ^Netlist, vb: ^Vacask_Build, e: ^Lib_Entry, value: string) -> (tail, err: string) {
	entry_load(e)
	params := va_params(e)
	module := lower(e.name)
	inst := make([dynamic]string, context.temp_allocator)
	mod := make([dynamic]string, context.temp_allocator)
	raw := strings.fields(value, context.temp_allocator)
	f := strings.fields(vacask_inst_value(value, nl.local), context.temp_allocator)
	for w in f[1:] {
		eq := strings.index_byte(w, '=')
		if eq <= 0 {
			return "", fmt.tprintf("\"%s\": a Verilog-A part's value is its module and name=value parameters", w)
		}
		k := w[:eq]
		pi := -1
		for p, i in params do if strings.equal_fold(p.name, k) do pi = i
		if pi < 0 {
			names := make([dynamic]string, context.temp_allocator)
			for p in params do append(&names, p.name)
			return "", fmt.tprintf(
				"module %s has no parameter %s (it has: %s)", e.shown, k,
				strings.join(names[:], " ", context.temp_allocator) if len(names) > 0 else "none",
			)
		}
		v := w[eq + 1:]
		if params[pi].kind == .String {
			// a text, as written in the value, in quotes
			for r in raw {
				if req := strings.index_byte(r, '='); req > 0 && strings.equal_fold(r[:req], k) do v = r[req + 1:]
			}
			v = tcat("\"", strings.trim(v, "\"'"), "\"")
		}
		append(&inst if params[pi].instance else &mod, tcat(lower(params[pi].name), "=", v))
	}
	// the file, under its own name; another file of that name gets a number
	text := e.text
	name := base_name(e.file) if va_file(e.file) else tcat(module, ".va")
	name = lower(name)
	for k := 2; ; k += 1 {
		clash := false
		for x in vb.va_files do if x[0] == name && x[1] != text do clash = true
		if !clash do break
		name = fmt.tprintf(
			"%s_%d.va", strings.trim_suffix(lower(base_name(e.file) if va_file(e.file) else module), ".va"), k,
		)
	}
	have := false
	for x in vb.va_files do if x[0] == name do have = true
	if !have do append(&vb.va_files, [2]string{name, text})
	add_unique(&vb.loads, name)
	// the model: the module's own when the part sets no model parameter; else one per set
	model := module
	if len(mod) > 0 {
		line_of :: proc(name, module: string, mod: []string) -> string {
			return fmt.tprintf("model %s %s %s", name, module, strings.join(mod, " ", context.temp_allocator))
		}
		for k := 1; ; k += 1 {
			model = fmt.tprintf("%s_m%d", module, k)
			l := line_of(model, module, mod[:])
			taken := false
			for m in vb.models do if strings.has_prefix(m, tcat("model ", model, " ")) && m != l do taken = true
			if !taken {
				add_unique(&vb.models, l)
				break
			}
		}
	} else do add_unique(&vb.models, fmt.tprintf("model %s %s", module, module))
	inject_at(&inst, 0, model)
	return strings.join(inst[:], " ", context.temp_allocator), ""
}

// The pins of a part that get a VACASK sense source.
vacask_sensed :: proc(sym: ^Symbol, sim: ^Simulator_Def) -> int {
	return sensed_pins(sym) if sim.sense_currents else 0
}

// ngspice's ".options k=v …" as VACASK options (into opts, in order; a later key replaces
// an earlier one). What VACASK has no equivalent for is reported in a warning.
@(private = "file")
vacask_options :: proc(nl: ^Netlist, l: string, opts: ^[dynamic][2]string) {
	f := strings.fields(replace_parens(l), context.temp_allocator)
	keys, vals, flags := card_params(f, 1)
	dropped := make([dynamic]string, context.temp_allocator)
	for k, i in keys {
		v := vals[i]
		name := ""
		switch k {
		case "method":
			m := lower(v)
			switch m {
			case "gear", "trap", "euler", "bdf", "bdf2", "gear2", "am": v = tcat("\"", m, "\"")
			case "trapezoidal": v = "\"trap\""
			case: append(&dropped, tcat(k, "=", v)); continue
			}
			name = "tran_method"
		case "maxord": name, v = "tran_maxord", vacask_value(v)
		case "itl4": name, v = "tran_itl", vacask_value(v)
		case "trtol": name, v = "tran_lteratio", vacask_value(v) // both: LTE overestimation factor
		case "reltol", "abstol", "vntol", "chgtol", "gmin", "temp", "tnom": name, v = k, vacask_value(v)
		case: append(&dropped, tcat(k, "=", v)); continue
		}
		set_option(opts, name, v)
	}
	append(&dropped, ..flags[:]) // such as savecurrents
	if len(dropped) > 0 {
		append(&nl.warnings, fmt.tprintf(
			"VACASK has no option like %s (left out)", strings.join(dropped[:], " ", context.temp_allocator),
		))
	}
}

@(private = "file")
set_option :: proc(opts: ^[dynamic][2]string, k, v: string) {
	for &o in opts do if o[0] == k {o[1] = v; return}
	append(opts, [2]string{k, v})
}

// The frequencies of an .ac or .noise as VACASK has them, from SPICE's words: dec|oct|lin, the
// points, the start and the stop. For lin, SPICE gives the number of frequencies and VACASK the
// number of intervals (points + 1 frequencies), so lin N becomes N - 1: the same frequencies;
// lin 1, the start frequency alone, is a list of one. dec and oct count points per decade or
// octave on both.
@(private = "file")
vacask_freqs :: proc(f: []string) -> string {
	mode, points, from := lower(f[0]), f[1], vacask_value(f[2])
	if n, ok := strconv.parse_int(points); ok && mode == "lin" {
		if n == 1 do return fmt.tprintf("values=[%s]", from)
		points = fmt.tprintf("%d", n - 1)
	}
	return fmt.tprintf("from=%s to=%s mode=\"%s\" points=%s", from, vacask_value(f[3]), mode, points)
}

// A subcircuit parameter's value: as vacask_value, but a whole number as a real ("1000000.0").
// VACASK keeps an integer an integer, and 32-bit integers overflow: Avol*Slew with Avol=1Meg
// and Slew=10Meg (1e13) gave 1316134912.
vacask_param_value :: proc(v: string) -> string {
	x := vacask_value(v)
	if len(x) == 0 do return x
	for ch, i in x do if !(ch >= '0' && ch <= '9') && !(i == 0 && ch == '-') do return x
	return tcat(x, ".0")
}

// SPICE numbers ("1Meg", "10m") as plain numbers; anything else as it is, without {} braces.
vacask_value :: proc(v: string) -> string {
	t := strings.trim_space(v)
	if x, ok := parse_eng(t); ok && is_number_token(t) do return vacask_num(x)
	if is_identifier(t) do return vacask_name(t)
	// an expression: lower case, as the parameters' names (SPICE's names are case-insensitive,
	// VACASK's are not: "{D/FS}" uses ".param Fs=500k")
	if strings.has_prefix(t, "{") && strings.has_suffix(t, "}") && strings.count(t, "{") == 1 {
		return vacask_numbers(lower(t[1:len(t) - 1]))
	}
	// braces inside the expression, which PSpice allows ("{{T}*1e9}", "19*{MIN_ON_TIME}/1n",
	// Diodes' AL8860): VACASK reads a brace as a vector, so without them
	if strings.index_byte(t, '{') >= 0 {
		r, _ := strings.replace_all(t, "{", "(", context.temp_allocator)
		r, _ = strings.replace_all(r, "}", ")", context.temp_allocator)
		return vacask_numbers(lower(r))
	}
	// an expression without braces ("1/2", "3000000000*x"): its numbers as in braces (a
	// string as it is)
	if strings.index_byte(t, '"') < 0 do return vacask_numbers(lower(t))
	return t
}

// The numbers of an expression as VACASK reads them as SPICE does: real ("1/2" is 0.5 in SPICE,
// VACASK's integer division gives 0: "1.0/2.0"), and without scale factors and units ("5V",
// "100KHz": VACASK reads "100k" but stops at "5v", SPICE ignores the letters after the scale
// factor). Names with digits ("r2", "v_1") are left as they are.
vacask_numbers :: proc(e_in: string) -> string {
	e := neg_powers_grouped(expr_funcs_rewritten(powers_for(e_in, .Vacask), .Vacask))
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(e) {
		ch := e[i]
		digit := ch >= '0' && ch <= '9' || (ch == '.' && i + 1 < len(e) && e[i + 1] >= '0' && e[i + 1] <= '9')
		if !digit || (i > 0 && (is_ident_char(e[i - 1]) || e[i - 1] == '.')) {
			strings.write_byte(&b, ch)
			i += 1
			continue
		}
		n, _ := scan_number(e[i:])
		j := i + n
		for j < len(e) && ((e[j] >= 'a' && e[j] <= 'z') || (e[j] >= 'A' && e[j] <= 'Z') || e[j] >= 0x80) do j += 1
		v, ok := parse_eng(e[i:j])
		if !ok {
			strings.write_string(&b, e[i:j])
			i = j
			continue
		}
		strings.write_string(&b, vacask_num(v, real = true))
		i = j
	}
	return strings.to_string(b)
}

// A number for a VACASK netlist (or its Verilog-A), %.12g. VACASK reads digits without a point
// or exponent as a 32-bit integer: 239680000000 (an NFS of 2.3968e11 as %g writes it) as
// -838168576, 4294967296 as 0, and 1/2 as 0. Written as a real ("239680000000.0") from ten
// digits on (from 1e9: none near 2^31 left an integer), and always when real (in an expression).
// Every number Vspice writes for VACASK comes through here (vacask_value, vacask_numbers).
vacask_num :: proc(x: f64, real := false) -> string {
	s := fmt.tprintf("%.12g", x)
	if (real || abs(x) >= 1e9) && !strings.contains_any(s, ".en") do s = tcat(s, ".0")
	return s
}

// A text as a VACASK string, in quotes. VACASK reads \x in one as x (lib/dfllexer.l): a
// Windows path ("C:\Users\me\…") would lose its separators, so \ and " are escaped.
vacask_quoted :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '"')
	for ch in transmute([]u8)s {
		if ch == '\\' || ch == '"' do strings.write_byte(&b, '\\')
		strings.write_byte(&b, ch)
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

// Model names for VACASK: lower case, and never starting with a digit ("1N4148" would read as 1n).
vacask_name :: proc(n: string) -> string {
	l := lower(n)
	// VACASK names are identifiers: "di_bc807-16" and "s1g-13-f" with '_' for the rest
	if !is_identifier(l) {
		b := transmute([]u8)strings.clone(l, context.temp_allocator)
		// '+' as p: TI's VCCS_LIM_CLAW+_0 and VCCS_LIM_CLAW-_0 are two subcircuits
		for &ch in b do if ch == '+' do ch = 'p'
		else if !is_ident_char(ch) do ch = '_'
		l = string(b)
	}
	if len(l) > 0 && l[0] >= '0' && l[0] <= '9' do return tcat("m_", l)
	return l
}

// Splits "PULSE(0 1 0 1n 1n 5u 10u) AC 1" into tokens, with function arguments grouped. Commas
// outside {…} are spaces ("PULSE(0,1)"); an expression "{(1-D)/Fs}" or "{max(Vin, 1)}" is one
// token, inside a function's arguments too.
source_tokens :: proc(v: string) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	tb := transmute([]u8)strings.clone(v, context.temp_allocator)
	brace := 0
	for &ch in tb {
		switch ch {
		case '{': brace += 1
		case '}': brace = max(brace - 1, 0)
		case ',': if brace == 0 do ch = ' '
		}
	}
	t := string(tb)
	i := 0
	for i < len(t) {
		for i < len(t) && (t[i] == ' ' || t[i] == '\t') do i += 1
		if i >= len(t) do break
		start := i
		if t[i] == '{' {
			i = group_end(t, i)
			append(&out, t[start:i])
			continue
		}
		for i < len(t) && t[i] != ' ' && t[i] != '\t' && t[i] != '(' do i += 1
		// a function: name, optional spaces, (args)
		k := i
		for k < len(t) && (t[k] == ' ' || t[k] == '\t') do k += 1
		if k < len(t) && t[k] == '(' {
			end := group_end(t, k)
			append(&out, tcat(strings.trim_space(t[start:i]), t[k:end]))
			i = end
			continue
		}
		append(&out, t[start:i])
	}
	return out
}

// Past the bracket that closes the (…) or {…} starting at i, the groups inside it skipped.
group_end :: proc(t: string, i: int) -> int {
	depth := 0
	for j in i ..< len(t) {
		switch t[j] {
		case '(', '{': depth += 1
		case ')', '}':
			depth -= 1
			if depth == 0 do return j + 1
		}
	}
	return len(t)
}

// A PWL's list in plain numbers, "0 0 10u 5": without the brackets and commas of "(0,0) (10u,5)",
// which Xyce and VACASK do not read.
pwl_words :: proc(list: string) -> []string {
	b := strings.builder_make(context.temp_allocator)
	depth := 0
	for c in transmute([]u8)list {
		if c == '{' do depth += 1
		if c == '}' do depth -= 1
		strings.write_byte(&b, ' ' if depth == 0 && (c == '(' || c == ')' || c == ',') else c)
	}
	out := make([dynamic]string, context.temp_allocator)
	for w in value_words(strings.to_string(b)) do if w != "+" do append(&out, w) // (the "+" of its lines, joined)
	return out[:]
}

// A source's value in its words (source_tokens), "DC=5" as "dc" "5", and "PULSE 0 0 0 100n 100n
// 500n 1u" without brackets (SPICE reads it, Diodes' AL8803) as "pulse(0 0 0 …)".
source_words :: proc(v: string) -> [dynamic]string {
	toks := source_tokens(v)
	out := make([dynamic]string, context.temp_allocator)
	for k := 0; k < len(toks); k += 1 {
		w := lower(toks[k])
		// "DC=11.452V", "DC = 5" (TI's LM5069): DC and its value
		if (strings.has_prefix(w, "dc=") || strings.has_prefix(w, "ac=")) && len(w) > 3 {
			append(&out, w[:2], toks[k][3:])
			continue
		}
		if (w == "dc" || w == "ac" || w == "dc=" || w == "ac=") && k + 1 < len(toks) && toks[k + 1] == "=" {
			append(&out, w[:2])
			k += 1
			continue
		}
		if w == "dc=" || w == "ac=" {
			append(&out, w[:2])
			continue
		}
		if w == "pulse" || w == "sin" || w == "sine" || w == "exp" || w == "pwl" {
			j := k + 1
			for j < len(toks) && (is_number_token(toks[j]) || strings.has_prefix(toks[j], "{")) do j += 1
			if j > k + 1 {
				append(&out, tcat(w, "(", strings.join(toks[k + 1:j], " ", context.temp_allocator), ")"))
				k = j - 1
				continue
			}
		}
		append(&out, toks[k])
	}
	return out
}

// SPICE source value → VACASK vsource/isource parameters. The times a PULSE, SIN or EXP leaves out
// (or gives as 0, where SPICE takes its default) are the .tran's step and stop time (tm): VACASK's
// own defaults are others (a pulse with fall=0 never falls), or none (tau1).
vacask_source :: proc(v: string, tm: Tran_Times = {}) -> (string, string) {
	b := strings.builder_make(context.temp_allocator)
	step := vacask_value(tm.step) if len(tm.step) > 0 else "1e-09"
	stop := vacask_value(tm.stop) if len(tm.stop) > 0 else "1.0"
	is_zero :: proc(x: string) -> bool {
		v, ok := number_alone(x)
		return ok && v == 0
	}
	toks := source_words(v)
	// what is between the brackets (all after "(" when the ")" is not typed yet)
	inner :: proc(t: string) -> string {
		o := strings.index_byte(t, '(')
		c := strings.last_index_byte(t, ')')
		if o < 0 do return ""
		if c < o do c = len(t)
		return t[o + 1:c]
	}
	args :: proc(t: string) -> []string {return value_words(inner(t))}
	i := 0
	for i < len(toks) {
		tk := toks[i]
		lt := lower(tk)
		switch {
		case lt == "dc" && i + 1 < len(toks):
			fmt.sbprintf(&b, " dc=%s", vacask_value(toks[i + 1]))
			i += 2
			continue
		case lt == "ac":
			// its magnitude (1 for "AC" alone) and phase
			mag, phase := "1", ""
			i += 1
			if i < len(toks) && (is_number_token(toks[i]) || toks[i][0] == '{') {
				mag = toks[i]
				i += 1
				if i < len(toks) && (is_number_token(toks[i]) || toks[i][0] == '{') {
					phase = toks[i]
					i += 1
				}
			}
			fmt.sbprintf(&b, " mag=%s", vacask_value(mag))
			if len(phase) > 0 do fmt.sbprintf(&b, " phase=%s", vacask_value(phase))
			continue
		case strings.has_prefix(lt, "pulse("):
			a := args(tk)
			names := [?]string{"val0", "val1", "delay", "rise", "fall", "width", "period"}
			strings.write_string(&b, " type=\"pulse\"")
			for name, k in names {
				x := vacask_value(a[k]) if k < len(a) else ""
				if (name == "rise" || name == "fall") && (len(x) == 0 || is_zero(a[k])) do x = step
				if name == "width" && len(x) == 0 do x = stop
				if len(x) > 0 do fmt.sbprintf(&b, " %s=%s", name, x)
			}
		case strings.has_prefix(lt, "sin("), strings.has_prefix(lt, "sine("):
			// LTspice's SINE(…) is SIN(…) with a 7th argument, the number of cycles, which
			// VACASK has not (vacask_sine_cycles says where that matters)
			a := args(tk)
			names := [?]string{"sinedc", "ampl", "freq", "delay", "theta", "tdphase"}
			strings.write_string(&b, " type=\"sine\"")
			for name, k in names {
				if name == "freq" && (k >= len(a) || is_zero(a[k])) {
					fmt.sbprintf(&b, " freq=1/(%s)", stop)
				} else if k < len(a) do fmt.sbprintf(&b, " %s=%s", name, vacask_value(a[k]))
			}
		case strings.has_prefix(lt, "exp("):
			a := args(tk)
			strings.write_string(&b, " type=\"exp\"")
			names := [?]string{"val0", "val1", "delay", "tau1", "td2", "tau2"}
			td1 := vacask_value(a[2]) if len(a) > 2 else "0"
			for name, k in names {
				x := vacask_value(a[k]) if k < len(a) else ""
				switch name {
				case "tau1", "tau2": if len(x) == 0 || is_zero(a[k]) do x = step
				case "td2": // from the delay on, in VACASK
					x1, ok1 := number_alone(td1)
					x2, ok2 := number_alone(x)
					if len(x) == 0 do x = step
					else if ok1 && ok2 do x = vacask_num(x2 - x1)
					else do x = tcat("(", x, ")-(", td1, ")")
				}
				if len(x) > 0 do fmt.sbprintf(&b, " %s=%s", name, x)
			}
		case strings.has_prefix(lt, "pwl("):
			strings.write_string(&b, " type=\"pwl\" wave=[")
			last := ""
			for x, k in pwl_words(inner(tk)) {
				if k > 0 do strings.write_string(&b, ", ")
				if k % 2 == 0 do last = vacask_value(x)
				strings.write_string(&b, vacask_value(x))
			}
			strings.write_string(&b, "]")
			// ngspice's "r=0": over and over, from the start
			if i + 1 < len(toks) && strings.has_prefix(lower(toks[i + 1]), "r=") && is_zero(toks[i + 1][2:]) {
				fmt.sbprintf(&b, " period=%s", last)
				i += 1
			}
		case is_number_token(tk):
			fmt.sbprintf(&b, " dc=%s", vacask_value(tk))
		case len(tk) > 2 && tk[0] == '{' && tk[len(tk) - 1] == '}':
			// a parameter or expression ("{Vin}", "{2*Vin}"): the DC value, as the
			// parameters .param gives
			fmt.sbprintf(&b, " dc=%s", vacask_value(tk))
		case:
			return strings.to_string(b), fmt.tprintf("VACASK: cannot translate \"%s\" in the source value", tk)
		}
		i += 1
	}
	return strings.trim_space(strings.to_string(b)), ""
}

// ".model NAME TYPE(p=v …)" → loads and "model NAME module type=… p=v".
vacask_model :: proc(card: string) -> (load: string, line: string, err: string) {
	f := strings.fields(replace_parens(one_line(card)), context.temp_allocator)
	if len(f) < 3 do return "", "", "bad .model line"
	name := f[1]
	kind := upper(f[2])
	params := make([dynamic][2]string, context.temp_allocator)
	flags := make([dynamic]string, context.temp_allocator)
	i := 3
	for i < len(f) {
		if f[i] == "+" {i += 1; continue}
		if i + 2 < len(f) && f[i + 1] == "=" {
			append(&params, [2]string{lower(f[i]), f[i + 2]})
			i += 3
		} else {
			append(&flags, lower(f[i]))
			i += 1
		}
	}
	module, osdi := "", ""
	typ := 0
	level := 1
	for p in params do if p[0] == "level" {
		lv, _ := parse_eng(p[1])
		level = int(lv)
	}
	if strings.has_suffix(kind, "SWITCH") {
		keys := make([]string, len(params), context.temp_allocator)
		for p, k in params do keys[k] = p[0]
		kind = upper(switch_model_type(lower(kind), keys))
	}
	switch kind {
	case "D":
		osdi, module = "spice/diode.osdi", "sp_diode"
		// the model parameters VACASK renamed, the plain names being its instance parameters
		// (devices/spice/diode.va)
		for &p in params do switch p[0] {
		case "area", "pj", "lm", "lp", "wm", "wp": p[0] = tcat("model_", p[0])
		}
	case "NPN": osdi, module, typ = "spice/bjt.osdi", "sp_bjt", 1
	case "PNP": osdi, module, typ = "spice/bjt.osdi", "sp_bjt", -1
	case "NJF", "PJF":
		typ = 1 if kind == "NJF" else -1
		osdi, module = "spice/jfet1.osdi", "sp_jfet1"
		if level == 2 do osdi, module = "spice/jfet2.osdi", "sp_jfet2"
	case "VDMOS":
		typ = 1
		for fl in flags do if fl == "pchan" do typ = -1
		osdi, module = "spice/vdmos.osdi", "sp_vdmos"
	case "NMOS", "PMOS":
		typ = 1 if kind == "NMOS" else -1
		switch level {
		case 1: osdi, module = "spice/mos1.osdi", "sp_mos1"
		case 2: osdi, module = "spice/mos2.osdi", "sp_mos2"
		case 3: osdi, module = "spice/mos3.osdi", "sp_mos3"
		case 6: osdi, module = "spice/mos6.osdi", "sp_mos6"
		case 9: osdi, module = "spice/mos9.osdi", "sp_mos9"
		case 7, 8, 49: osdi, module = "spice/bsim3v3.osdi", "sp_bsim3v3" // 7: PSpice's BSIM3v3 (TI's CSD MOSFETs)
		case 14, 54: osdi, module = "spice/bsim4v8.osdi", "sp_bsim4v8"
		case: return "", "", fmt.tprintf("model %s: MOSFET level %d is not available in VACASK", name, level)
		}
	case "SW":
		// no switch in VACASK: a Verilog-A one embedded in the netlist (compiled by VACASK)
		osdi, module = VSPICE_VSW_FILE, "vspice_vsw"
	case "CSW":
		// a current-controlled switch: the same one, its control the current as a voltage
		// (1 V per A, the W element's CCVS): IT and IH as VT and VH
		osdi, module = VSPICE_VSW_FILE, "vspice_vsw"
		it := 0.0
		for &p in params {
			switch p[0] {
			case "it":
				p[0] = "vt"
				it, _ = parse_eng(p[1])
			case "ih": p[0] = "vh"
			}
		}
		// without hysteresis the switch goes over within vw: 10 mV is no step for a current
		// of mA at 1 V per A. The band of Xyce's ISWITCH as Vspice writes it (xyce_model):
		// 0.1 % of IT, at least 1 µA
		append(&params, [2]string{"vw", vacask_num(2e-3 * max(abs(it), 1e-3), real = true)})
	case "VSWITCH", "ISWITCH":
		// PSpice: RON ROFF VON VOFF (on at VON, off at VOFF; VON < VOFF is a switch that is on
		// at low voltages; ISWITCH: ION IOFF, 1 V per A as CSW's) → the same switch with vt
		// halfway, vh half the band and its sense
		osdi, module = VSPICE_VSW_FILE, "vspice_vsw"
		von, voff := 1.0 if kind == "VSWITCH" else 1e-3, 0.0
		kept := make([dynamic][2]string, context.temp_allocator)
		for p in params {
			v, _ := parse_eng(p[1])
			switch p[0] {
			case "von", "ion": von = v
			case "voff", "ioff": voff = v
			case "ron", "roff": append(&kept, p)
			case: return "", "", fmt.tprintf("model %s: %s parameter %s is not available in VACASK", name, kind, p[0])
			}
		}
		clear(&params)
		append(&params, ..kept[:])
		append(&params, [2]string{"vt", fmt.tprintf("%.9g", (von + voff) / 2)})
		append(&params, [2]string{"vh", fmt.tprintf("%.9g", abs(von - voff) / 2)})
		if von < voff do append(&params, [2]string{"sense", "-1"})
	case "R", "RES":
		// resistor model: TC1 TC2 (TCE, TNOM); PSpice's R is a scale factor of the value
		osdi, module = "spice/resistor.osdi", "sp_resistor"
		for p in params do if p[0] == "r" {
			if v, _ := parse_eng(p[1]); v != 1 {
				return "", "", fmt.tprintf(
					"model %s: the resistance scale factor R=%s is not available in VACASK", name, p[1],
				)
			}
		}
		kept := make([dynamic][2]string, context.temp_allocator)
		for p in params do if p[0] != "r" do append(&kept, p)
		clear(&params)
		append(&params, ..kept[:])
	case:
		return "", "", fmt.tprintf("model %s: type %s is not supported for VACASK", name, kind)
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "model %s %s", vacask_name(name), module)
	if typ != 0 do fmt.sbprintf(&b, " type=%d", typ)
	dropped := make([dynamic]string, context.temp_allocator)
	// as ngspice: a parameter the device does not have is left out (VACASK would stop),
	// such as LTspice's mfg= and ratings (Vds, Ron, Qg …), and on Vspice's switch LTspice's
	// ilimit, level, vser … (Diodes' gate drivers)
	known := va_param_names(VSPICE_VSW_VA) if module == "vspice_vsw" else vacask_model_params(module)
	for p in params {
		if p[0] == "type" do continue
		// level picks the VACASK module (mos1 … bsim4, jfet2): a parameter of the diode's only
		if p[0] == "level" && !slice.contains(known, "level") do continue
		if vacask_pspice_only(module, p[0]) do continue
		if module == "sp_mos3" && p[0] == "vmax" {
			if v, _ := parse_eng(p[1]); v <= 0 do continue // none: see below
		}
		if known != nil && !slice.contains(known, p[0]) {
			append(&dropped, p[0])
			continue
		}
		fmt.sbprintf(&b, " %s=%s", p[0], vacask_value(p[1]))
	}
	// VACASK's MOS3 without VMAX and NSUB: ngspice's channel-length modulation there is
	// sqrt(… · alpha) with alpha 0, whose derivative (OpenVAF's, automatic) is NaN in
	// saturation. VMAX 1e12 m/s instead: no velocity saturation either (1e-7 of the current).
	note := ""
	// the card's value of a parameter, 0 when it has none
	value :: proc(params: [][2]string, name: string) -> f64 {
		for p in params do if p[0] == name {
			v, _ := parse_eng(p[1])
			return v
		}
		return 0
	}
	if module == "sp_mos3" && value(params[:], "vmax") <= 0 && value(params[:], "nsub") <= 0 {
		strings.write_string(&b, " vmax=1e12")
		note = fmt.tprintf(
			"// %s: vmax=1e12 for no VMAX (VACASK's MOS3 has no derivative in saturation without VMAX or NSUB)\n", name,
		)
	}
	// VACASK's MOS1 without TOX: its gate capacitances are cap·ddt(0·v), the overlap ones
	// (CGSO, CGDO, CGBO) too, which ngspice keeps. TOX 1 m makes them work; ngspice's MOS1 reads
	// TOX for nothing else when KP is given, NSUB and KF not (its intrinsic caps: 3.5e-11 F/m²).
	if module == "sp_mos1" && value(params[:], "tox") <= 0 &&
			(value(params[:], "cgso") > 0 || value(params[:], "cgdo") > 0 || value(params[:], "cgbo") > 0) {
		if value(params[:], "kp") > 0 && value(params[:], "nsub") <= 0 && value(params[:], "kf") <= 0 {
			strings.write_string(&b, " tox=1")
			note = fmt.tprintf(
				"// %s: tox=1 for no TOX (VACASK's MOS1 leaves the overlap capacitances out without TOX)\n", name,
			)
		} else {
			note = fmt.tprintf(
				"// %s: no TOX: VACASK's MOS1 leaves the overlap capacitances CGSO, CGDO, CGBO out\n", name,
			)
		}
	}
	if len(dropped) > 0 {
		return osdi, fmt.tprintf(
			"%s// %s: %s left out (not parameters of VACASK's %s)\n%s", note, name,
			strings.join(dropped[:], ", ", context.temp_allocator), module, strings.to_string(b),
		), ""
	}
	return osdi, tcat(note, strings.to_string(b)), ""
}

// PSpice parameters of vendor models that VACASK's SPICE modules do not have, as ngspice
// does not: left out (VACASK stops at a parameter it does not know). T_ABS etc. set one
// device's temperature, TIKF is IKF's temperature coefficient, N on a MOSFET is the bulk
// junction's emission coefficient.
@(private = "file")
vacask_pspice_only :: proc(module, p: string) -> bool {
	switch p {
	case "t_abs", "t_rel_global", "t_rel_local", "t_measured": return true
	}
	switch module {
	case "sp_diode": return p == "tikf"
	case "sp_mos1", "sp_mos2", "sp_mos3": return p == "n"
	}
	return false
}

@(private = "file")
has_switch_model :: proc(models: []string) -> bool {
	for m in models do if strings.contains(m, "vspice_vsw") do return true
	return false
}

VSPICE_VSW_FILE :: "vspice_vsw.va"

// The parameter names of a Verilog-A module's source, from its "parameter <type> <name> = …"
// lines (Vspice's own modules: their sources are the only list).
va_param_names :: proc(src: string) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	for l in split_lines(src) {
		f := strings.fields(strings.trim_space(l), context.temp_allocator)
		if len(f) < 3 || f[0] != "parameter" do continue
		name, _, _ := strings.partition(f[2], "=")
		append(&names, name)
	}
	return names[:]
}

// Voltage-controlled switch for VACASK, from a SPICE SW model (RON ROFF VT VH). The
// conductance moves smoothly (log scale) from 1/roff to 1/ron as V(cp,cn) passes vt, over
// a band vh wide (10 mV when vh is 0); unlike SPICE it has no hysteresis. sense = -1: on
// below vt (a PSpice VSWITCH with VON < VOFF).
VSPICE_VSW_VA :: `// Vspice: voltage-controlled switch (SPICE SW model) for VACASK
`+"`"+`include "constants.vams"
`+"`"+`include "disciplines.vams"

module vspice_vsw(p, n, cp, cn);
    inout p, n, cp, cn;
    electrical p, n, cp, cn;
    parameter real ron = 1.0 from (0:inf);
    parameter real roff = 1.0e12 from (0:inf);
    parameter real vt = 0.0;
    parameter real vh = 0.0 from [0:inf);
    parameter real sense = 1.0 from [-1:1] exclude (-1:1);
    parameter real vw = 0.01 from (0:inf);
    real w, alpha, g;
    analog begin
        w = vh > 0 ? 2 * vh : vw;
        alpha = 0.5 * (1.0 + tanh(sense * (V(cp, cn) - vt) / (0.25 * w)));
        g = exp(-(ln(roff) + alpha * (ln(ron) - ln(roff))));
        I(p, n) <+ g * V(p, n);
    end
endmodule
`

Vacask_Out :: struct {
	defs:   strings.Builder, // subckt … ends blocks
	loads:  ^[dynamic]string,
	models: ^[dynamic]string, // toplevel model lines
	done:   map[string]bool,
	written: map[string]^Lib_Entry, // the subcircuits translated
	local:  []Lib_Entry,
	va:     strings.Builder, // the modules of the behavioural sources (VSPICE_BS_FILE)
	// the initial conditions inside subcircuits, per instance (vacask_subckt_ics): .ic lines,
	// and devices' IC= (used with uic)
	dir_ic, dev_ic: ^[dynamic]string,
	sub:    string, // the subcircuit being translated ("" at the top)
	sub_file: string, // its file ("" at the top): where the names it uses are looked up from (model_lookup's user)
	funcs:  [dynamic]Spice_Func, // the .func's in scope (VACASK has none: their bodies replace the calls)
}

// A subcircuit's text with its node GND as ground, unless it has a port of that name.
@(private = "file")
subckt_gnd_resolved :: proc(e: ^Lib_Entry) -> string {
	for p in e.ports do if strings.equal_fold(p, "gnd") do return e.text
	return gnd_resolved(e.text)
}

// A subcircuit's lines without those of the subcircuits defined in it, and those.
@(private = "file")
subckt_nested_split :: proc(lines: []string) -> (own, nested: []string) {
	o := make([dynamic]string, context.temp_allocator)
	n := make([dynamic]string, context.temp_allocator)
	for i := 0; i < len(lines); i += 1 {
		if i > 0 && directive_cmd(lines[i]) == ".subckt" {
			end := min(subckt_end(lines, i), len(lines) - 1)
			append(&n, ..lines[i:end + 1])
			i = end
		} else do append(&o, lines[i])
	}
	return o[:], n[:]
}

// The subcircuits defined in subcircuit e (their lines), to translate like the netlist's own when
// they are used. One with the name of another would be taken for it: an error.
@(private = "file")
vacask_nested_subckts :: proc(nl: ^Netlist, o: ^Vacask_Out, e: ^Lib_Entry, nested: []string) {
	if len(nested) == 0 do return
	context.allocator = context.temp_allocator
	found := make([dynamic]Lib_Entry)
	parse_lib_into(&found, strings.join(nested, "\n"), .Directive, e.file)
	for f in found {
		if !f.subckt do continue
		taken := o.done[f.name]
		for x in o.local do taken ||= x.name == f.name
		if taken {
			append(&nl.errors, fmt.tprintf(
				"VACASK, subcircuit %s: the subcircuit %s in it has the name of another one. Correct: a name of its " +
				"own",
				e.name, f.name,
			))
		}
	}
	o.local = slice.concatenate([][]Lib_Entry{o.local, found[:]})
}

// Writes the VACASK form of a SPICE subcircuit (and of the subcircuits it uses) to o.defs.
vacask_subckt :: proc(nl: ^Netlist, o: ^Vacask_Out, e: ^Lib_Entry) {
	if o.done[e.name] {
		// a block's of the name of another block's or the schematic's
		w := o.written[e.name]
		if len(nl.sheet.name) > 0 && w != nil && strings.trim_space(w.text) != strings.trim_space(e.text) {
			add_unique(&nl.errors, two_models_error(w, e))
		}
		return
	}
	o.done[e.name] = true
	o.written[e.name] = e
	outer, outer_file := o.sub, o.sub_file
	o.sub, o.sub_file = e.name, e.file
	defer o.sub, o.sub_file = outer, outer_file
	lines, nested := subckt_nested_split(spice_lines(subckt_gnd_resolved(e)))
	vacask_nested_subckts(nl, o, e, nested)
	n_funcs := len(o.funcs)
	defer resize(&o.funcs, n_funcs)
	for l in lines do if f, ok := spice_func_parse(l); ok do append(&o.funcs, f)
	local_models := make(map[string]bool, 8, context.temp_allocator)
	for l in lines do if strings.has_prefix(lower(l), ".model") {
		f := strings.fields(replace_parens(l), context.temp_allocator)
		if len(f) > 1 do local_models[lower(f[1])] = true
	}
	body := strings.builder_make(context.temp_allocator)
	params := ""
	for l, n in lines {
		if n == 0 {
			// parameters on the .subckt line: "params: a=1 b=2", "PARAMS:a=1" or "a=1"
			hf := strings.fields(replace_parens(params_spaced(l)), context.temp_allocator)
			ps := make([dynamic]string, context.temp_allocator)
			for i := 2; i + 2 < len(hf); i += 1 do if hf[i + 1] == "=" {
				v := vacask_param_value(hf[i + 2])
				// "TAMB={TAMB}" (Diodes' IC_TEMP_0): the caller's value in PSpice; the X lines
				// pass it (subckt_self_params), the default is a number
				if lower(strings.trim(v, "{} ")) == lower(hf[i]) do v = "0"
				append(&ps, fmt.tprintf("%s=%s", lower(hf[i]), v))
				i += 2
			}
			if len(ps) > 0 do params = strings.join(ps[:], " ", context.temp_allocator)
			continue
		}
		t := l
		if t[0] == '*' {
			if strings.contains(lower(t), "cdnenc") && !o.done[tcat("#enc ", e.name)] {
				o.done[tcat("#enc ", e.name)] = true
				append(&nl.errors, fmt.tprintf(
					"subcircuit %s is encrypted for PSpice ($CDNENCSTART): no simulator here can read it, and it " +
					"would run as an empty part",
					e.name,
				))
			}
			continue
		}
		// trailing comments: ";", and "$" with a space after it ("$N_0002" is OrCAD's node name)
		for c := 1; c < len(t); c += 1 {
			if t[c] == ';' || (t[c] == '$' && (c + 1 == len(t) || t[c + 1] == ' ' || t[c + 1] == '\t')) {
				t = strings.trim_space(t[:c])
				break
			}
		}
		low := lower(t)
		if !strings.has_prefix(low, ".func") do t = funcs_applied(t, o.funcs[:])
		switch {
		case strings.has_prefix(low, ".ends"), strings.has_prefix(low, ".func"): // .func: read above
		case strings.has_prefix(low, ".model"):
			lt_diode_warn(nl, t, "VACASK")
			osdi, ml, err := vacask_model(t)
			if len(err) > 0 {
				append(&nl.errors, fmt.tprintf("VACASK, subcircuit %s: %s", e.name, err))
				continue
			}
			add_unique(o.loads, osdi)
			fmt.sbprintf(&body, "  %s\n", ml)
		case strings.has_prefix(low, ".param"):
			fmt.sbprintf(&body, "  parameters %s\n", vacask_assignments(t[len(directive_cmd(t)):]))
		case strings.has_prefix(low, ".nodeset"):
			// a starting guess for the operating point (Diodes' AS431): VACASK has none in a
			// subcircuit; left out
			fmt.sbprintf(&body, "  // %s: left out (VACASK has no .nodeset in a subcircuit)\n", t)
		case strings.has_prefix(low, ".ic ") || strings.has_prefix(low, ".ic\t"):
			// a latch's starting state (TI's SRLATCHRHP_BASIC_GEN: ".IC V(Qint) {VSS}"): VACASK
			// has no initial condition in a subcircuit; the analysis has it, for each instance
			// (vacask_subckt_ics)
			fmt.sbprintf(&body, "  // %s: in the analysis (ic=, for each instance)\n", t)
		case t[0] == '.':
			append(&nl.errors, fmt.tprintf("VACASK, subcircuit %s: \"%s\" cannot be translated", e.name, t))
		case:
			line, err := vacask_element(nl, o, t, local_models)
			if len(err) > 0 {
				append(&nl.errors, fmt.tprintf("VACASK, subcircuit %s: %s", e.name, err))
				continue
			}
			fmt.sbprintf(&body, "  %s\n", line)
		}
	}
	ports := make([dynamic]string, context.temp_allocator)
	// a port named twice ("… COM NC NC VS …", Diodes' DGD2117): VACASK wants each once, so the
	// second is its own node, joined to the first by a 0 V source
	joins := make([dynamic]string, context.temp_allocator)
	for p in e.ports {
		n := vacask_net(p)
		if slice.contains(ports[:], n) {
			d := fmt.tprintf("%s__%d", n, len(ports) + 1)
			add_unique(o.models, "model vsource vsource")
			append(&joins, fmt.tprintf("  vjoin_%s (%s %s) vsource dc=0\n", d, d, n))
			n = d
		}
		append(&ports, n)
	}
	fmt.sbprintf(
		&o.defs, "\n// %s (from %s)\nsubckt %s (%s)\n", entry_display_name(e), entry_from(e), vacask_name(e.name),
		strings.join(ports[:], " ", context.temp_allocator),
	)
	for j in joins do strings.write_string(&o.defs, j)
	if len(params) > 0 do fmt.sbprintf(&o.defs, "  parameters %s\n", params)
	strings.write_string(&o.defs, strings.to_string(body))
	strings.write_string(&o.defs, "ends\n")
}

// A SPICE element line written in a directive ("V1 in 0 PULSE(0 1 0 1n)"), as opposed to a
// line of VACASK's own syntax ("r1 (a b) res r=1k", "model …", "analysis …").
spice_element_line :: proc(t: string) -> bool {
	f := strings.fields(t, context.temp_allocator)
	if len(f) < 3 || f[1][0] == '(' do return false
	switch lower(f[0]) {
	case "load", "model", "parameters", "subckt", "ends", "include", "embed", "control", "endc",
	     "options", "analysis", "sweep", "save", "print", "global", "ground", "postprocess", "var", "abort":
		return false
	}
	return strings.index_byte("rclviegfhdmqjxsbkwtRCLVIEGFHDMQJXSBKWT", f[0][0]) >= 0
}

// A SPICE element line of a directive in VACASK form; defined: the models the directives define.
vacask_directive_element :: proc(
	nl: ^Netlist, o: ^Vacask_Out, line: string, defined: map[string]bool,
) -> (string, string) {
	// an R, C, L or D: a 0 V sense source at its first node, so that I(R1) can be measured
	// (VACASK gives no current of these devices)
	t := strings.trim_space(line)
	if len(t) > 0 && strings.index_byte("rcldRCLD", t[0]) >= 0 {
		f := strings.fields(t, context.temp_allocator)
		if len(f) >= 3 && f[1][0] != '(' {
			ref := lower(f[0])
			inner := sense_node(nl, ref, "1")
			// the first node replaced in place (the rest of the line as written)
			k := strings.index(t, f[0]) + len(f[0])
			k += strings.index(t[k:], f[1])
			el, err := vacask_element(nl, o, tcat(t[:k], inner, t[k + len(f[1]):]), defined)
			if len(err) > 0 do return el, err
			add_unique(o.models, "model vsource vsource")
			return fmt.tprintf(
				"%s (%s %s) vsource dc=0\n%s", sense_source(ref, "1"), vacask_net(f[1]), vacask_net(inner), el,
			), ""
		}
	}
	return vacask_element(nl, o, line, defined)
}

// The words after a device's model (a diode's, a transistor's) on a SPICE line, as VACASK takes
// them: the area number as area=, OFF left out (it has no VACASK form: start without bias), the
// multiplier M= (Diodes' BSP75 "M=25") as $mfactor=. plain: the words without "="; kv: the
// name=value words in VACASK form. {"3", "OFF"}, {"m=2"} → " area=3.0 $mfactor=2".
vacask_device_args :: proc(plain, kv: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	area := false
	for x in plain do if !area && lower(x) != "off" {
		fmt.sbprintf(&b, " area=%s", vacask_value(x))
		area = true
	}
	for x in kv do fmt.sbprintf(&b, " %s", tcat("$mfactor=", x[2:]) if strings.has_prefix(x, "m=") else x)
	return strings.to_string(b)
}

// One SPICE element line in VACASK form.
@(private = "file")
vacask_element :: proc(
	nl: ^Netlist, o: ^Vacask_Out, line_in: string, local_models: map[string]bool,
) -> (string, string) {
	// PSpice's bracketed control pairs ("ECMR 84 99 (2,99) 1", "POLY (2) (3,0) (4,0)") plain
	line := brace_spaces_removed(drop_ratings(pspice_paren_nodes(line_in)))
	line = device_line_as_call(line, o.local, o.sub_file, local_models)
	f := strings.fields(replace_parens(line), context.temp_allocator)
	if len(f) < 3 do return "", fmt.tprintf("\"%s\" is too short", line)
	name := sanitize(lower(f[0]))
	// plain tokens and name=value parameters
	plain := make([dynamic]string, context.temp_allocator)
	kv := make([dynamic]string, context.temp_allocator)
	for i := 1; i < len(f); i += 1 {
		if i + 2 < len(f) && f[i + 1] == "=" {
			// a subcircuit's parameters as reals (vacask_param_value)
			val := vacask_param_value(f[i + 2]) if f[0][0] | 0x20 == 'x' else vacask_value(f[i + 2])
			append(&kv, fmt.tprintf("%s=%s", lower(f[i]), val))
			i += 2
		} else {
			append(&plain, f[i])
		}
	}
	nodes :: proc(p: []string) -> string {
		out := make([dynamic]string, context.temp_allocator)
		for x in p do append(&out, vacask_net(x))
		return strings.join(out[:], " ", context.temp_allocator)
	}
	extra := tcat(" ", strings.join(kv[:], " ", context.temp_allocator)) if len(kv) > 0 else ""
	is_model :: proc(o: ^Vacask_Out, n: string, local: map[string]bool) -> bool {
		if local[lower(n)] do return true
		// the schematic's own models (its saved copies too: a file simulates without the library)
		e := model_lookup(n, o.local, o.sub_file)
		return e != nil && !e.subckt
	}
	// a library model used inside the subcircuit goes to the toplevel
	need_model :: proc(nl: ^Netlist, o: ^Vacask_Out, n: string, local: map[string]bool) {
		if local[lower(n)] do return
		e := model_lookup(n, o.local, o.sub_file)
		if e == nil || e.subckt do return
		lt_diode_warn(nl, e.text, "VACASK")
		osdi, ml, err := vacask_model(e.text)
		if len(err) > 0 {
			append(&nl.errors, err)
			return
		}
		add_unique(o.loads, osdi)
		add_unique(o.models, ml)
	}
	kind := f[0][0] | 0x20 // lower case letter
	switch kind {
	case 'r', 'c', 'l':
		if len(plain) < 2 do return "", fmt.tprintf("\"%s\": two nodes needed", line)
		if e, ok := vacask_formula(kind, after_words(line, 3), plain[0], plain[1]); ok {
			return vacask_behavioural(o, fmt.tprintf("%s %s %s %s", f[0], plain[0], plain[1], e))
		}
		val := plain[2] if len(plain) > 2 else ""
		dev, par, osdi := "vspice_r", "r", "spice/resistor.osdi"
		if kind == 'c' do dev, par, osdi = "vspice_c", "c", "spice/capacitor.osdi"
		if kind == 'l' do dev, par, osdi = "vspice_l", "l", "spice/inductor.osdi"
		add_unique(o.loads, osdi)
		{
			// temperature coefficients (resistors, and capacitors and inductors: Diodes' AL8863
			// "C_C1 … 1n IC=0 TC=0,0"): "TC=a,b" and PSpice's "TC a b" as tc1= tc2=
			tcs := make([dynamic]string, context.temp_allocator)
			// "IC=0", "IC={VREF*MODE}": VACASK's capacitor and inductor have no ic; the analysis
			// has it, for each instance (vacask_subckt_ics)
			if kind != 'r' do for i := len(kv) - 1; i >= 0; i -= 1 do if strings.has_prefix(kv[i], "ic=") {
				v := kv[i][3:]
				x, num := number_alone(v)
				if len(o.sub) == 0 && !(num && x == 0) {
					if kind == 'c' do append(o.dev_ic, vacask_ic_entry(vacask_net(plain[0]), vacask_net(plain[1]), v))
					else do append(o.dev_ic, fmt.tprintf("\"%s:flow(br)\", %s", name, v))
				}
				ordered_remove(&kv, i)
			}
			// its multiplier: that many in parallel
			for &x in kv do if strings.has_prefix(x, "m=") do x = tcat("$mfactor=", x[2:])
			given := len(val) > 0
			for x in kv do if strings.has_prefix(x, tcat(par, "=")) do given = true
			if !given do return "", fmt.tprintf("\"%s\": no value", line)
			for x, i in kv do if strings.has_prefix(x, "tc=") {
				for v, j in strings.split(x[3:], ",", context.temp_allocator) {
					if j < 2 do append(&tcs, fmt.tprintf("tc%d=%s", j + 1, vacask_value(v)))
				}
				ordered_remove(&kv, i)
				break
			}
			for x, i in plain do if i >= 3 && lower(x) == "tc" {
				for v, j in plain[i + 1:] do if j < 2 {
					if _, ok := parse_eng(v); ok do append(&tcs, fmt.tprintf("tc%d=%s", j + 1, vacask_value(v)))
				}
				resize(&plain, i)
				break
			}
			append(&kv, ..tcs[:])
			extra = tcat(" ", strings.join(kv[:], " ", context.temp_allocator)) if len(kv) > 0 else ""
		}
		// "RD 10 1 Rmod1 1.02": a resistor with a .model RES (TC1, TC2): that model, then the value
		if kind == 'r' && len(plain) > 3 && is_model(o, plain[2], local_models) {
			need_model(nl, o, plain[2], local_models)
			return tcat(
				vacask_model_resistor(name, vacask_net(plain[0]), vacask_net(plain[1]), plain[2], plain[3]), extra,
			), ""
		}
		add_unique(o.models, fmt.tprintf("model %s sp_%s", dev, osdi[6:len(osdi) - 5]))
		s := fmt.tprintf("%s (%s) %s", name, nodes(plain[:2]), dev)
		if len(val) > 0 do s = fmt.tprintf("%s %s=%s", s, par, vacask_value(val))
		return tcat(s, extra), ""
	case 'd', 'm', 'q', 'j':
		// nodes, then the model; an optional area number after it
		mi := -1
		for x, i in plain do if i >= 2 && is_model(o, x, local_models) {mi = i; break}
		if mi < 0 do return "", fmt.tprintf("\"%s\": no known model", line)
		need_model(nl, o, plain[mi], local_models)
		s := fmt.tprintf("%s (%s) %s", name, nodes(plain[:mi]), vacask_name(plain[mi]))
		return tcat(s, vacask_device_args(plain[mi + 1:], kv[:])), ""
	case 'e', 'g':
		// POLY, TABLE and VALUE: a Verilog-A module of its own
		if len(f) > 3 do switch lower(f[3]) {
		case "poly", "table", "value": return vacask_behavioural(o, line)
		}
		if len(plain) < 5 {
			return "", fmt.tprintf(
				"\"%s\": only linear E/G sources (4 nodes and a gain) and POLY / TABLE / VALUE ones can be translated",
				line,
			)
		}
		dev := "vcvs" if kind == 'e' else "vccs"
		add_unique(o.models, fmt.tprintf("model %s %s", dev, dev))
		return fmt.tprintf("%s (%s) %s gain=%s", name, nodes(plain[:4]), dev, vacask_value(plain[4])), ""
	case 'f', 'h':
		if len(f) > 4 && lower(f[3]) == "poly" do return vacask_cc_poly(o, name, f)
		if len(plain) < 4 do return "", fmt.tprintf("\"%s\": 2 nodes, a voltage source and a gain needed", line)
		dev := "cccs" if kind == 'f' else "ccvs"
		add_unique(o.models, fmt.tprintf("model %s %s", dev, dev))
		return fmt.tprintf(
			"%s (%s) %s ctlinst=\"%s\" gain=%s", name, nodes(plain[:2]), dev, sanitize(lower(plain[2])),
			vacask_value(plain[3]),
		), ""
	case 'v', 'i':
		if len(plain) < 2 do return "", fmt.tprintf("\"%s\": two nodes needed", line)
		dev := "vsource" if kind == 'v' else "isource"
		add_unique(o.models, fmt.tprintf("model %s %s", dev, dev))
		// the value as written (functions keep their parentheses)
		rest := after_words(line, 3)
		if e, ok := vacask_formula(kind, rest, plain[0], plain[1]); ok {
			return vacask_behavioural(o, fmt.tprintf("%s %s %s %s", f[0], plain[0], plain[1], e))
		}
		src, err := vacask_source(rest, nl.tran)
		if len(err) > 0 do return "", fmt.tprintf("\"%s\": %s", line, err)
		return fmt.tprintf("%s (%s) %s %s", name, nodes(plain[:2]), dev, src), ""
	case 's':
		// S<name> n+ n- nc+ nc- <SW or VSWITCH model>
		if len(plain) < 5 do return "", fmt.tprintf("\"%s\": 4 nodes and a switch model needed", line)
		if !is_model(o, plain[4], local_models) do return "", fmt.tprintf("\"%s\": no known model", line)
		need_model(nl, o, plain[4], local_models)
		return fmt.tprintf("%s (%s) %s", name, nodes(plain[:4]), vacask_name(plain[4])), ""
	case 'b':
		return vacask_behavioural(o, line)
	case 'w':
		// W<name> n+ n- <V source> <CSW model>: the current through the source as a voltage
		// (1 V per A, a CCVS into a node of its own) driving the switch, as an S switch's
		if len(plain) < 4 do return "", fmt.tprintf("\"%s\": 2 nodes, a voltage source and a switch model needed", line)
		if !is_model(o, plain[3], local_models) do return "", fmt.tprintf("\"%s\": no known model", line)
		need_model(nl, o, plain[3], local_models)
		add_unique(o.models, "model ccvs ccvs")
		ctl := tcat(name, "_i")
		return fmt.tprintf(
			"%s_c (%s 0) ccvs ctlinst=\"%s\" gain=1\n%s (%s %s 0) %s", name, ctl, sanitize(lower(plain[2])), name,
			nodes(plain[:2]), ctl, vacask_name(plain[3]),
		), ""
	case 't':
		// T<name> p1 n1 p2 n2 Z0= TD= (or F= NL=): VACASK's ideal line
		if len(plain) < 4 do return "", fmt.tprintf("\"%s\": 4 nodes and Z0=, TD= needed", line)
		add_unique(o.loads, "tline_ideal.osdi")
		add_unique(o.models, "model vspice_tl tline_ideal")
		return fmt.tprintf("%s (%s) vspice_tl%s", name, nodes(plain[:4]), extra), ""
	case 'k':
		// K<name> L1 L2 [L3 …] k: each pair of the inductors coupled by k
		if len(plain) < 3 do return "", fmt.tprintf("\"%s\": two inductors and a coupling factor needed", line)
		ls := plain[:len(plain) - 1]
		k := vacask_value(plain[len(plain) - 1])
		add_unique(o.models, "model mutual mutual")
		out := make([dynamic]string, context.temp_allocator)
		for i in 0 ..< len(ls) do for j in i + 1 ..< len(ls) {
			n := name if len(ls) == 2 else fmt.tprintf("%s_%d_%d", name, i + 1, j + 1)
			append(&out, fmt.tprintf(
				"%s () mutual k=%s ind1=\"%s\" ind2=\"%s\"", n, k, sanitize(lower(ls[i])), sanitize(lower(ls[j])),
			))
		}
		return strings.join(out[:], "\n", context.temp_allocator), ""
	case 'x':
		// PSpice's "… AND2_SAN_0 PARAMS: VDD=1": the keyword is not a node or the subcircuit
		for len(plain) > 0 && is_params_keyword(plain[len(plain) - 1]) do resize(&plain, len(plain) - 1)
		if strings.contains(lower(extra), "params:") {
			ws := strings.fields(extra, context.temp_allocator)
			for &w in ws do if strings.has_prefix(lower(w), "params:") do w = w[7:]
			extra = tcat(" ", strings.join(ws, " ", context.temp_allocator))
		}
		if len(plain) < 2 do return "", fmt.tprintf("\"%s\": nodes and a subcircuit needed", line)
		sub := plain[len(plain) - 1]
		e := model_lookup(sub, o.local, o.sub_file)
		if e == nil || !e.subckt do return "", fmt.tprintf("\"%s\": subcircuit %s not found", line, sub)
		// SPICE's multiplier of a call: VACASK has none, so copies of it in parallel
		names, _ := subckt_params(e)
		copies := 1
		if i := strings.index(extra, " m="); i >= 0 && !slice.contains(names, "m") {
			m, _, rest := strings.partition(extra[i + 3:], " ")
			n, ok := parse_eng(m)
			if !ok || n < 1 || n > 1000 || n != f64(int(n)) {
				return "", fmt.tprintf("\"%s\": VACASK takes a whole number for a subcircuit's M", line)
			}
			copies = int(n)
			extra = tcat(extra[:i], " ", rest) if len(rest) > 0 else extra[:i]
		}
		vacask_subckt(nl, o, e)
		for p in subckt_self_params(e) {
			if !strings.contains(lower(extra), tcat(" ", p, "=")) do extra = tcat(extra, " ", p, "=", p)
		}
		call := fmt.tprintf("(%s) %s%s", nodes(plain[:len(plain) - 1]), vacask_name(sub), extra)
		out := tcat(name, " ", call)
		for k in 2 ..= copies do out = fmt.tprintf("%s\n%s_m%d %s", out, name, k, call)
		return out, ""
	}
	return "", fmt.tprintf("\"%s\": this kind of element cannot be translated", line)
}

// PSpice and ngspice behavioural sources as Verilog-A: VACASK has none of its own. Each
// E/G POLY, TABLE or VALUE source and each B source becomes a module of its own (its
// expression written into it), compiled by VACASK (OpenVAF) from the netlist's embedded
// vspice_bs.va and kept by it as vspice_bs.osdi until the file changes. The module's terminals
// are the output pair and the nodes the expression reads; the parameters it reads (the
// subcircuit's, .param) are module parameters, given on the instance.
VSPICE_BS_FILE :: "vspice_bs.va"

VSPICE_BS_HEAD :: "// Vspice: behavioural sources (SPICE POLY / TABLE / VALUE / B) for VACASK\n" +
	"`include \"disciplines.vams\"\n"

// Xyce's SMOOTHBSRC (N_DEV_Bsrc.C), which Vspice sets there for netlists with IF() sources
// (xyce_fixups): a behavioural voltage source is no ideal V = expr, but its Norton form, the
// expression through 1 mΩ, with 1 MΩ and rcconst/1 mΩ (1 µF: 1 ns) across its output. The
// 1 MΩ settles TI's SR latches, which hold their state as V(Q) through 1 Ω into a capacitor:
// ideal, any V(Q) solves the operating point, and VACASK stops at a zero pivot (ngspice gets
// through by its transient operating point only, optran). The modules have both forms; the
// netlist's IF() sources choose (BS_SMOOTH_DEFINE): VACASK then runs what Xyce does.
@(private = "file")
BS_SMOOTH :: "VSPICE_SMOOTH"
@(private = "file")
BS_SMOOTH_DEFINE :: "`define VSPICE_SMOOTH\n"

@(private = "file")
bs_smoothed :: proc(p, n, body: string) -> string {
	return fmt.tprintf(
		"    I(%s,%s) <+ (V(%s,%s) - (%s))/1e-3 + V(%s,%s)/1e6 + ddt(1e-6*V(%s,%s));\n", p, n, p, n, body, p, n, p, n,
	)
}

// The differences "(a)-(b)" of the comparisons a<b, a>b … in Verilog-A code that read a voltage,
// each once: 0 where the comparison changes.
@(private = "file")
va_comparisons :: proc(code: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	// past the end of the operand at i, going by step: to a "," "?" ":" "&&" "||" "=" ";" or
	// the bracket it is in
	side :: proc(code: string, i, step: int) -> int {
		depth := 0
		k := i
		for ; k >= 0 && k < len(code); k += step {
			switch code[k] {
			case '(', ')':
				depth += 1 if (code[k] == '(') == (step > 0) else -1
				if depth < 0 do return k
			case ',', '?', ':', '&', '|', '=', ';':
				if depth == 0 do return k
			}
		}
		return k
	}
	for i in 1 ..< len(code) {
		if code[i] != '<' && code[i] != '>' do continue
		r := i + 2 if i + 1 < len(code) && code[i + 1] == '=' else i + 1
		a := strings.trim_space(code[side(code, i - 1, -1) + 1:i])
		b := strings.trim_space(code[r:side(code, r, 1)])
		if len(a) > 0 && len(b) > 0 && (strings.contains(a, "V(") || strings.contains(b, "V(")) {
			add_unique(&out, tcat("(", a, ")-(", b, ")"))
		}
	}
	return out[:]
}

// For a module with IF(): the time steps shortened toward each of its comparisons' changes, and
// only there. VACASK runs these without rejecting a step for its error (tran_redofactor=0), so a
// long step from still logic can leap over a whole pulse of it: TI's LMR36503 has the high side
// turned off by a ~10 ns one-shot (its output went to the input), and the LMR33620C never
// switched. The slope of the comparison's difference is the voltage of a node of its own
// (vspice_s0 …, scaled down so that it is no error to step by), and the next step at most half
// the time the difference has left to 0, and no less than IF_STEP. decl: the declarations;
// code: the statements for the end of the analog block.
@(private = "file")
bs_events :: proc(body: string) -> (decl, code: string) {
	if !strings.contains(body, "vspice_if(") do return "", ""
	d, c := strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
	for x, i in va_comparisons(body) {
		fmt.sbprintf(&d, "  electrical vspice_s%d;\n", i)
		fmt.sbprintf(&c, "    I(vspice_s%d) <+ V(vspice_s%d) - ddt(1e-15*(%s));\n", i, i, x)
		fmt.sbprintf(&c, "    vspice_d = %s;\n    vspice_v = V(vspice_s%d)*1e15;\n", x, i)
		fmt.sbprintf(
			&c, "    if (vspice_d*vspice_v < 0.0) $bound_step(max(%s, 0.5*abs(vspice_d/vspice_v)));\n",
			vacask_num(IF_STEP),
		)
	}
	if strings.builder_len(d) == 0 do return "", ""
	fmt.sbprintf(&d, "  real vspice_d, vspice_v;\n")
	return strings.to_string(d), strings.to_string(c)
}

// Helpers every module has: SPICE's functions VA lacks, and the rounded ramp of the tables
// (table_corners).
@(private = "file")
VSPICE_BS_FUNCS :: `  analog function real vspice_ramp; input u, e; real u, e;
    vspice_ramp = u < -e ? 0.0 : (u > e ? u : (u + e) * (u + e) / (4.0 * e));
  endfunction
  analog function real vspice_nz; input x; real x;
    vspice_nz = x >= 0.0 ? x + 1e-32 : x - 1e-32; // a divisor never 0 (va_divisions_guarded)
  endfunction
  analog function real vspice_if; input c, a, b; real c, a, b;
    vspice_if = c != 0.0 ? a : b;
  endfunction
  analog function real vspice_limit; input x, a, b; real x, a, b;
    vspice_limit = x < min(a, b) ? min(a, b) : (x > max(a, b) ? max(a, b) : x);
  endfunction
  analog function real vspice_sgn; input x; real x;
    vspice_sgn = x > 0.0 ? 1.0 : (x < 0.0 ? -1.0 : 0.0);
  endfunction
  analog function real vspice_stp; input x; real x;
    vspice_stp = x > 0.0 ? 1.0 : 0.0;
  endfunction
  analog function real vspice_uramp; input x; real x;
    vspice_uramp = x > 0.0 ? x : 0.0;
  endfunction
  analog function real vspice_hypot; input x, y; real x, y;
    vspice_hypot = sqrt(x * x + y * y + 1e-30); // finite derivatives at 0 (where the operating point starts)
  endfunction
  analog function real vspice_sqrt; input x; real x;
    vspice_sqrt = x > 0.0 ? sqrt(x) : 0.0; // a finite derivative at 0, where the operating point starts; Xyce's 0 below
  endfunction
  analog function real vspice_exp; input x; real x;
    // ngspice's: no overflow, of exp(1/V(a)) at 0, where the operating point starts
    vspice_exp = x > 227.9559242 ? 1e99 : exp(x);
  endfunction
  analog function real vspice_ln; input x; real x;
    vspice_ln = ln(max(abs(x), 1e-100)); // finite at 0, where the operating point starts; Xyce's ln|x| below
  endfunction
  analog function real vspice_log10; input x; real x;
    vspice_log10 = log(max(abs(x), 1e-100));
  endfunction
  analog function real vspice_pow; input x, y; real x, y;
    // x**y, finite at 0 too; below, 0 for a fraction (ngspice's and Xyce's)
    vspice_pow = (x < -1e-100 && floor(y) == y) ? pow(x, y) : pow(max(x, 1e-100), y);
  endfunction
  analog function real vspice_u; input x; real x;
    vspice_u = x > 0.0 ? 1.0 : (x < 0.0 ? 0.0 : 0.5); // ngspice's u(), 0.5 at 0
  endfunction
  analog function real vspice_ceil; input x; real x;
    vspice_ceil = -floor(-x); // OpenVAF does not compile ceil()
  endfunction
  analog function real vspice_int; input x; real x;
    vspice_int = x < 0.0 ? -floor(-x) : floor(x);
  endfunction
  analog function real vspice_fmod; input x, y; real x, y; real q;
    begin
      // C's: x less the whole y's in it, with x's sign (y is 0 where the operating point starts)
      q = x / (y == 0.0 ? 1.0 : y);
      vspice_fmod = x - y * (q < 0.0 ? -floor(-q) : floor(q));
    end
  endfunction
  analog function real vspice_round; input x; real x;
    vspice_round = x < 0.0 ? -floor(0.5 - x) : floor(x + 0.5); // LTspice's: halves away from 0
  endfunction
  analog function real vspice_nint; input x; real x; real r;
    begin
      r = floor(x + 0.5); // ngspice's: halves to the even one
      vspice_nint = (r - x == 0.5 && r / 2.0 != floor(r / 2.0)) ? r - 1.0 : r;
    end
  endfunction
  analog function real vspice_buf; input x; real x;
    vspice_buf = x > 0.5 ? 1.0 : 0.0; // LTspice's
  endfunction
  analog function real vspice_inv; input x; real x;
    vspice_inv = x > 0.5 ? 0.0 : 1.0;
  endfunction
  analog function real vspice_pwrs; input x, y; real x, y;
    vspice_pwrs = x > 0.0 ? pow(x, y) : (x < 0.0 ? -pow(-x, y) : 0.0);
  endfunction
`

// SPICE's initial conditions inside a subcircuit: "C_SS_C181 SS_CAP 0 1n IC={VREF*MODE}",
// ".IC V(QINT) {VSS}" (TI's LMR50410 starts with its soft-start done when MODE=1). VACASK has
// none in a subcircuit, but the analysis takes a node by its path ("x1:ss_cap") and works an
// expression out: for this instance (path; its ports' nodes as the caller names them; the
// parameters it is given, as numbers or expressions of numbers) and the instances inside it,
// each value with the parameters replaced by theirs. .ic lines go to o.dir_ic, IC= to o.dev_ic
// (used with uic); a value Vspice cannot work out is left out, with a warning. within: the
// subcircuits this one is inside; one instantiating itself (no simulator runs it) is not
// walked again, or two such lines would be 2^30 walks.
@(private = "file")
vacask_subckt_ics :: proc(
	nl: ^Netlist, o: ^Vacask_Out, e: ^Lib_Entry, path: string, ports: []string, args: map[string]string,
	within: []^Lib_Entry = nil,
) {
	if len(within) > 30 || len(e.text) == 0 || slice.contains(within, e) do return
	inside := make([]^Lib_Entry, len(within) + 1, context.temp_allocator)
	copy(inside, within)
	inside[len(within)] = e
	lines, _ := subckt_nested_split(spice_lines(subckt_gnd_resolved(e), false))
	if len(lines) == 0 do return
	sc := Ic_Scope{
		exprs = make(map[string]string, 16, context.temp_allocator),
		done = make(map[string]string, 16, context.temp_allocator),
		nodes = make(map[string]string, 8, context.temp_allocator), path = path,
	}
	for p, i in e.ports do if i < len(ports) do sc.nodes[lower(p)] = ports[i]
	// the parameters: the instance's, else the .subckt line's defaults; then the .param lines
	hf := strings.fields(replace_parens(params_spaced(lines[0])), context.temp_allocator)
	for i := 2; i + 2 < len(hf); i += 1 do if hf[i + 1] == "=" {
		n := lower(hf[i])
		if v, ok := args[n]; ok do sc.done[n] = v
		else do sc.exprs[n] = hf[i + 2]
		i += 2
	}
	for l in lines[1:] do if c := directive_cmd(l); c == ".param" || c == ".params" {
		for a in param_assignments(strings.trim_space(l)[len(c):]) do sc.exprs[lower(a[0])] = a[1]
	}
	node :: proc(n: string, data: rawptr) -> string {return ic_node((^Ic_Scope)(data), n)}
	value :: proc(v: string, data: rawptr) -> string {return ic_value((^Ic_Scope)(data), v)}
	for l in lines[1:] {
		low := lower(l)
		switch {
		case directive_cmd(low) == ".ic":
			if !node_values_into(l[3:], node, value, &sc, o.dir_ic) {
				add_unique(&nl.warnings, fmt.tprintf("VACASK: cannot read \"%s\" (subcircuit %s)", l, e.name))
			}
		case low[0] == 'c' || low[0] == 'l':
			f := strings.fields(replace_parens(l), context.temp_allocator)
			for k := 3; k + 2 < len(f); k += 1 do if lower(f[k]) == "ic" && f[k + 1] == "=" {
				v := ic_value(&sc, f[k + 2])
				if len(v) == 0 do break
				if x, ok := parse_eng(v); ok && x == 0 do break // uic starts at 0 anyway
				// (two capacitors on a node, TI's SS_CAP: one entry)
				if low[0] == 'c' do add_unique(o.dev_ic, vacask_ic_entry(ic_node(&sc, f[1]), ic_node(&sc, f[2]), v))
				else do add_unique(o.dev_ic, fmt.tprintf("\"%s:%s:flow(br)\", %s", path, sanitize(lower(f[0])), v))
				break
			}
		case low[0] == 'x':
			f := strings.fields(replace_parens(params_spaced(l)), context.temp_allocator)
			plain := make([dynamic]string, context.temp_allocator)
			sub_args := make(map[string]string, 8, context.temp_allocator)
			for i := 1; i < len(f); i += 1 {
				if i + 2 < len(f) && f[i + 1] == "=" {
					if v := ic_closed(&sc, f[i + 2]); len(v) > 0 do sub_args[lower(f[i])] = v
					i += 2
				} else if !is_params_keyword(f[i]) do append(&plain, f[i])
			}
			if len(plain) < 2 do continue
			sub := model_lookup(plain[len(plain) - 1], o.local, e.file)
			if sub == nil || !sub.subckt do continue
			sub_ports := make([]string, len(plain) - 1, context.temp_allocator)
			for x, i in plain[:len(plain) - 1] do sub_ports[i] = ic_node(&sc, x)
			vacask_subckt_ics(nl, o, sub, tcat(path, ":", sanitize(lower(f[0]))), sub_ports, sub_args, inside)
		}
	}
	if len(sc.unknown) > 0 {
		add_unique(&nl.warnings, fmt.tprintf(
			"VACASK: an initial condition in %s (subcircuit %s) left out: it uses %s, which Vspice cannot work out",
			path, e.name, sc.unknown,
		))
	}
}

// A subcircuit instance's parameters, for vacask_subckt_ics: as written (exprs), and worked out
// (done: an expression of numbers); its nodes' names in VACASK (a port: the caller's node).
@(private = "file")
Ic_Scope :: struct {
	exprs, done, nodes: map[string]string,
	path:               string,
	unknown:            string, // a name no parameter has (the first)
	busy:               [dynamic]string, // the parameters being worked out (a loop is unknown)
}

@(private = "file")
ic_node :: proc(sc: ^Ic_Scope, n: string) -> string {
	if n == "0" do return n
	if v, ok := sc.nodes[lower(n)]; ok do return v
	return tcat(sc.path, ":", vacask_net(n))
}

// A value of the subcircuit in VACASK form, its parameters replaced by numbers; "" when it uses
// a name Vspice cannot work out.
@(private = "file")
ic_value :: proc(sc: ^Ic_Scope, v: string) -> string {
	x := ic_closed(sc, v)
	return vacask_value(tcat("{", x, "}")) if len(x) > 0 else ""
}

// A SPICE expression with its parameters replaced (each in brackets) by what they are, down to
// numbers; "" when a name is no parameter.
@(private = "file")
ic_closed :: proc(sc: ^Ic_Scope, v: string) -> string {
	t, _ := strings.replace_all(strings.trim_space(v), "{", "(", context.temp_allocator)
	t, _ = strings.replace_all(t, "}", ")", context.temp_allocator)
	ok := true
	Sub :: struct {sc: ^Ic_Scope, ok: ^bool}
	sub := Sub{sc, &ok}
	out := idents_rewritten(t, proc(w: string, data: rawptr) -> string {
		s := (^Sub)(data)
		n := lower(w)
		if x, found := s.sc.done[n]; found do return tcat("(", x, ")")
		if e, found := s.sc.exprs[n]; found && !slice.contains(s.sc.busy[:], n) {
			append(&s.sc.busy, n)
			x := ic_closed(s.sc, e)
			pop(&s.sc.busy)
			if len(x) > 0 {
				s.sc.done[n] = x
				return tcat("(", x, ")")
			}
		}
		return w
	}, &sub)
	// what is left: a function's name (followed by "("), or a name no parameter has
	for i := 0; i < len(out); i += 1 {
		if !is_ident_start(out[i]) || (i > 0 && (is_ident_char(out[i - 1]) || out[i - 1] == '.')) do continue
		j := i
		for j < len(out) && is_ident_char(out[j]) do j += 1
		k := j
		for k < len(out) && out[k] == ' ' do k += 1
		if k >= len(out) || out[k] != '(' {
			if len(sc.unknown) == 0 do sc.unknown = strings.clone(out[i:j], context.temp_allocator)
			return ""
		}
		i = j
	}
	return out
}

// The initial conditions inside the subcircuits of the top-level instances, however they were
// written (a part's subcircuit, its symbol's template, a directive's X line): from their VACASK
// lines, "x1 (a b c) lmr50410x_trans mode=1.0".
@(private = "file")
vacask_top_ics :: proc(nl: ^Netlist, vb: ^Vacask_Build) {
	lines := make([dynamic]string, context.temp_allocator)
	for l in split_lines(strings.to_string(vb.body)) do append(&lines, l)
	for el in vb.elem_lines do for l in split_lines(el) do append(&lines, l)
	for l in lines {
		t := strings.trim_space(l)
		o, c := strings.index_byte(t, '('), strings.index_byte(t, ')')
		if o <= 0 || c < o do continue
		after := strings.fields(t[c + 1:], context.temp_allocator)
		if len(after) == 0 do continue
		e := model_lookup(after[0], vb.out.local)
		if e == nil || !e.subckt do continue
		args := make(map[string]string, 4, context.temp_allocator)
		for w in after[1:] do if k := strings.index_byte(w, '='); k > 0 do args[lower(w[:k])] = w[k + 1:]
		vacask_subckt_ics(
			nl, &vb.out, e, strings.trim_space(t[:o]), strings.fields(t[o + 1:c], context.temp_allocator), args,
		)
	}
}

// The analysis lines' initial conditions (IC_MARK: .ic's; IC_UIC_MARK: with the devices' IC= too).
@(private = "file")
IC_MARK :: " \x01ic"
@(private = "file")
IC_UIC_MARK :: " \x01icuic"

@(private = "file")
vacask_ics_filled :: proc(line: string, vb: ^Vacask_Build) -> string {
	uic := strings.has_suffix(line, IC_UIC_MARK)
	if !uic && !strings.has_suffix(line, IC_MARK) do return line
	a := strings.trim_suffix(line, IC_UIC_MARK if uic else IC_MARK)
	// one value a node: a device's IC= before an .ic (it takes precedence in SPICE), the first of
	// either (VACASK stops at two: "Conflicting forces for node")
	ics := make([dynamic]string, context.temp_allocator)
	seen := make(map[string]bool, 16, context.temp_allocator)
	add :: proc(ics: ^[dynamic]string, seen: ^map[string]bool, from: []string) {
		for x in from {
			// the entry's nodes: its quoted words before the value
			k := 0
			for k < len(x) && x[k] == '"' {
				e := strings.index_byte(x[k + 1:], '"')
				if e < 0 do break
				k += e + 2
				for k < len(x) && (x[k] == ',' || x[k] == ' ') do k += 1
			}
			if seen[x[:k]] do continue
			seen[x[:k]] = true
			append(ics, x)
		}
	}
	if uic do add(&ics, &seen, vb.dev_ic[:])
	add(&ics, &seen, vb.dir_ic[:])
	// a node's value also on the nodes 0 V sense sources tie it to ("vsns_x1_a (p x1_a)"): with
	// uic VACASK starts every other node at 0, so the net would start at two voltages
	net := make(map[string]int, 16, context.temp_allocator)
	members := make([dynamic][dynamic]string, context.temp_allocator)
	sensed := make([dynamic]string, context.temp_allocator)
	for l in split_lines(strings.to_string(vb.body)) do append(&sensed, l)
	for el in vb.elem_lines do for l in split_lines(el) do append(&sensed, l)
	for l in sensed {
		t := strings.trim_space(l)
		if !strings.has_prefix(t, "vsns_") || !strings.has_suffix(t, " vsource dc=0") do continue
		o, c := strings.index_byte(t, '('), strings.index_byte(t, ')')
		if o < 0 || c < o do continue
		ab := strings.fields(t[o + 1:c], context.temp_allocator)
		if len(ab) != 2 do continue
		ga, oka := net[ab[0]]
		gb, okb := net[ab[1]]
		switch {
		case oka && okb && ga != gb:
			for m in members[gb] {net[m] = ga; append(&members[ga], m)}
			clear(&members[gb])
		case oka && !okb:
			net[ab[1]] = ga; append(&members[ga], ab[1])
		case okb && !oka:
			net[ab[0]] = gb; append(&members[gb], ab[0])
		case !oka && !okb:
			net[ab[0]], net[ab[1]] = len(members), len(members)
			g := make([dynamic]string, context.temp_allocator)
			append(&g, ab[0], ab[1])
			append(&members, g)
		}
	}
	for i := 0; i < len(ics); i += 1 {
		x := ics[i]
		// "\"node\", value": one node, against ground
		if len(x) < 2 || x[0] != '"' do continue
		e := strings.index_byte(x[1:], '"') + 1
		if e <= 0 || strings.has_prefix(x[e + 1:], ", \"") do continue
		g, ok := net[x[1:e]]
		if !ok do continue
		for m in members[g] do if k := tcat("\"", m, "\", "); !seen[k] {
			seen[k] = true
			append(&ics, tcat(k, x[e + 3:]))
		}
	}
	if len(ics) > 0 do a = tcat(a, " ic={", strings.join(ics[:], ", ", context.temp_allocator), "}")
	return a
}

// OpenVAF (VACASK's Verilog-A compiler) gives an analog function one set of variables for all
// its calls: a call in an argument of a call of the same function overwrites that call's inputs
// before it uses them. TI's flip-flops ("IF(V(clk) > 0.5, IF(V(d) > 0.5, 5, -5), 0)") then set
// themselves with the clock low, and the LMR50410 never starts. Each call of a vspice_ function
// is named by how deep it lies in calls of the same function (vspice_if, vspice_if_2 …: depth
// keeps the deepest); va_func_copies gives the module those copies.
@(private = "file")
va_calls_unnested :: proc(code: string, depth: ^map[string]int) -> string {
	b := strings.builder_make(context.temp_allocator)
	open := make([dynamic]string, context.temp_allocator) // the function of each open bracket ("": none)
	for i := 0; i < len(code); {
		c := code[i]
		if is_ident_start(c) && (i == 0 || !is_ident_char(code[i - 1])) {
			j := i
			for j < len(code) && is_ident_char(code[j]) do j += 1
			w := code[i:j]
			k := j
			for k < len(code) && code[k] == ' ' do k += 1
			if k < len(code) && code[k] == '(' && strings.has_prefix(w, "vspice_") {
				d := 1
				for f in open do if f == w do d += 1
				if d > 1 {
					fmt.sbprintf(&b, "%s_%d", w, d)
					depth[w] = max(depth[w], d)
				} else do strings.write_string(&b, w)
				strings.write_string(&b, "(")
				append(&open, w)
				i = k + 1
				continue
			}
			strings.write_string(&b, w)
			i = j
			continue
		}
		if c == '(' do append(&open, "")
		if c == ')' && len(open) > 0 do pop(&open)
		strings.write_byte(&b, c)
		i += 1
	}
	return strings.to_string(b)
}

// Verilog-A code with each divisor that is no nonzero number as vspice_nz(divisor): a/b as
// a/(b ± 1e-32), as ngspice's expressions divide. TI's oscillators divide by node voltages
// ("1/V(FREQ)") that are 0 where the operating point starts: ngspice and Xyce carry on with a
// huge value, VACASK stops at "Inf found in vector" (the LM5158).
@(private = "file")
va_divisions_guarded :: proc(code: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(code); {
		if code[i] != '/' {
			strings.write_byte(&b, code[i])
			i += 1
			continue
		}
		end := va_operand_end(code, i + 1)
		d := strings.trim_space(code[i + 1:end])
		if v, ok := strconv.parse_f64(d); len(d) == 0 || ok && v != 0 do strings.write_string(&b, code[i:end])
		else do fmt.sbprintf(&b, "/vspice_nz(%s)", va_divisions_guarded(d))
		i = end
	}
	return strings.to_string(b)
}

// Past the operand of a Verilog-A operator at i: its signs, then a number, a (…), or a name with
// its call's (…), and a power of it (**).
@(private = "file")
va_operand_end :: proc(s: string, i: int) -> int {
	j := i
	skip :: proc(s: string, j: int) -> int {
		k := j
		for k < len(s) && s[k] == ' ' do k += 1
		return k
	}
	j = skip(s, j)
	for j < len(s) && (s[j] == '-' || s[j] == '+' || s[j] == '!') do j = skip(s, j + 1)
	switch {
	case j >= len(s):
		return i
	case s[j] == '(':
		e := match_paren(s, j)
		if e < 0 do return i
		j = e
	case is_ident_start(s[j]) || s[j] == '$':
		j += 1
		for j < len(s) && (is_ident_char(s[j]) || s[j] == '$') do j += 1
		if k := skip(s, j); k < len(s) && s[k] == '(' {
			e := match_paren(s, k)
			if e < 0 do return i
			j = e
		}
	case s[j] >= '0' && s[j] <= '9' || s[j] == '.':
		n, _ := scan_number(s[j:])
		j += max(n, 1)
	case:
		return i
	}
	if k := skip(s, j); k + 1 < len(s) && s[k] == '*' && s[k + 1] == '*' do return va_operand_end(s, k + 2)
	return j
}

// The copies of the functions of funcs that va_calls_unnested named: name_2 … name_<depth>.
@(private = "file")
va_func_copies :: proc(funcs: string, depth: map[string]int) -> string {
	names := make([dynamic]string, context.temp_allocator)
	for k in depth do append(&names, k)
	slice.sort(names[:]) // the same file for the same circuit (VACASK compiles it again when it changes)
	b := strings.builder_make(context.temp_allocator)
	for name in names {
		at := strings.index(funcs, tcat("analog function real ", name, ";"))
		if at < 0 do continue
		at = strings.last_index_byte(funcs[:at], '\n') + 1
		end := strings.index(funcs[at:], "endfunction\n")
		if end < 0 do continue
		fn := funcs[at:at + end + len("endfunction\n")]
		for d in 2 ..= depth[name] {
			Copy :: struct {from, to: string}
			cp := Copy{name, fmt.tprintf("%s_%d", name, d)}
			strings.write_string(&b, idents_rewritten(fn, proc(w: string, data: rawptr) -> string {
				c := (^Copy)(data)
				return c.to if w == c.from else w
			}, &cp))
		}
	}
	return strings.to_string(b)
}

// A behavioural source's module being written: its terminals (node names, in order) and the
// parameters its expression reads.
@(private = "file")
Bs_Module :: struct {
	nodes:    [dynamic]string,
	params:   [dynamic]string,
	currents: [dynamic]string, // the voltage sources whose current I(…) reads
	elem:     string,          // the element's name, for the nodes of those currents
}

// The module's terminals are n0, n1 …: a parameter of such a name gets this prefix in it.
@(private = "file")
BS_PARAM_PREFIX :: "vspice_p_"

@(private = "file")
bs_terminal_like :: proc(p: string) -> bool {
	if len(p) < 2 || p[0] != 'n' do return false
	for c in transmute([]u8)p[1:] do if c < '0' || c > '9' do return false
	return true
}

@(private = "file")
bs_port :: proc(m: ^Bs_Module, node: string) -> string {
	n := lower(strings.trim_space(node))
	for x, i in m.nodes do if x == n do return fmt.tprintf("n%d", i)
	append(&m.nodes, n)
	return fmt.tprintf("n%d", len(m.nodes) - 1)
}

// A SPICE expression in Verilog-A: V(a,b) on the module's terminals, SPICE's functions as
// VA's (log is ln, log10 is log; ^ is **), time and temp as $abstime and the temperature in °C,
// other names as parameters. "" and why not for what has no VA form (a current I(…), an
// unknown function).
@(private = "file")
bs_expr :: proc(m: ^Bs_Module, e: string) -> (string, string) {
	t := lower(strings.trim_space(e))
	if strings.has_prefix(t, "{") && group_end(t, 0) == len(t) do t = strings.trim_suffix(t[1:], "}")
	t = neg_powers_grouped(powers_for(pspice_pwr(t), .Vacask_Source)) // "PWR(V(N1),1.035)" (TI's TPS40195)
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(t) {
		ch := t[i]
		switch {
		case ch == '{' || ch == '}': // braces inside the expression group it: "V(a)*{x+1}"
			strings.write_byte(&b, '(' if ch == '{' else ')')
			i += 1
		case ch == '^':
			strings.write_string(&b, "**")
			i += 1
		case (ch == '|' || ch == '&') && (i + 1 >= len(t) || t[i + 1] != ch) && (i == 0 || t[i - 1] != ch):
			// PSpice's | and & are logical (bitwise in Verilog-A)
			strings.write_string(&b, "||" if ch == '|' else "&&")
			i += 1
		case (ch >= 'a' && ch <= 'z') || ch == '_':
			j := i
			for j < len(t) && (is_ident_char(t[j]) || t[j] == '.') do j += 1
			word := t[i:j]
			// the scale factor or exponent of a number ("359m", "1e-3"): vacask_numbers' part
			if i > 0 && ((t[i - 1] >= '0' && t[i - 1] <= '9') || t[i - 1] == '.') {
				strings.write_string(&b, word)
				i = j
				continue
			}
			k := j
			for k < len(t) && (t[k] == ' ' || t[k] == '\t') do k += 1
			call := k < len(t) && t[k] == '('
			if !call {
				switch word {
				case "time": strings.write_string(&b, "$abstime")
				case "temp": strings.write_string(&b, "($temperature - 273.15)")
				case "pi": strings.write_string(&b, "3.141592653589793")
				case:
					p := vacask_name(word)
					// a parameter named as a terminal ("n1"): renamed in the module
					if bs_terminal_like(p) do p = tcat(BS_PARAM_PREFIX, p)
					add_unique(&m.params, p)
					strings.write_string(&b, p)
				}
				i = j
				continue
			}
			if word == "v" {
				close := strings.index_byte(t[k:], ')')
				if close < 0 do return "", "a V( without its )"
				args := strings.split(t[k + 1:k + close], ",", context.temp_allocator)
				switch len(args) {
				case 1: fmt.sbprintf(&b, "V(%s)", bs_port(m, args[0]))
				case 2: fmt.sbprintf(&b, "V(%s,%s)", bs_port(m, args[0]), bs_port(m, args[1]))
				case: return "", fmt.tprintf("V(%s) has more than two nodes", t[k + 1:k + close])
				}
				i = k + close + 1
				continue
			}
			name := ""
			switch word {
			case "abs", "pow", "vspice_pow", "sin", "cos", "tan", "asin", "acos", "atan", "atan2",
			     "sinh", "cosh", "tanh", "asinh", "acosh", "atanh", "min", "max", "floor", "ddt":
				name = word
			case "sqrt", "exp", "ceil", "int", "nint", "round", "pwrs", "u", "buf", "inv", "fmod":
				name = tcat("vspice_", word)
			case "sdt", "idt": name = "idt" // LTspice's idt(x, ic) and Xyce's sdt(x) are VA's idt
			case "absdelay", "delay": name = "absdelay" // LTspice's delay(x, td) is absdelay's
			case "ternary_fcn": name = "vspice_if"
			case "ln", "log": name = "vspice_ln" // SPICE's log is the natural one
			case "log10": name = "vspice_log10"
			case "if": name = "vspice_if"
			case "limit": name = "vspice_limit"
			case "sgn", "sign": name = "vspice_sgn"
			case "stp": name = "vspice_stp"
			case "uramp": name = "vspice_uramp"
			case "hypot": name = "vspice_hypot" // as VA's, but with finite derivatives at 0 0
			case "table":
				// TABLE(x, x1, y1, x2, y2, …) in an expression (TI's REF7040: TABLE(TEMP, …)):
				// the curve of an E TABLE, its points numbers
				depth, close := 0, -1
				commas := make([dynamic]int, context.temp_allocator)
				for q in k ..< len(t) {
					switch t[q] {
					case '(': depth += 1
					case ')':
						depth -= 1
						if depth == 0 do close = q
					case ',': if depth == 1 do append(&commas, q)
					}
					if close >= 0 do break
				}
				if close < 0 || len(commas) < 2 || len(commas) % 2 != 0 do return "", "a TABLE() Vspice cannot read"
				u, err := bs_expr(m, t[k + 1:commas[0]])
				if len(err) > 0 do return "", err
				xs := make([dynamic]f64, context.temp_allocator)
				ys := make([dynamic]f64, context.temp_allocator)
				for c, ci in commas {
					end := commas[ci + 1] if ci + 1 < len(commas) else close
					v, ok := parse_eng(strings.trim_space(t[c + 1:end]))
					if !ok do return "", "a TABLE() whose points are not numbers"
					if ci % 2 == 0 do append(&xs, v)
					else do append(&ys, v)
				}
				for q in 1 ..< len(xs) do if xs[q] <= xs[q - 1] do return "", "a TABLE() whose x values do not rise"
				fmt.sbprintf(&b, "(%s", vacask_num(ys[0]))
				for c in table_corners(xs[:], ys[:]) {
					fmt.sbprintf(
						&b, " + %s*vspice_ramp((%s) - (%s), %s)", vacask_num(c.dslope), u, vacask_num(c.x),
						vacask_num(c.e),
					)
				}
				strings.write_string(&b, ")")
				i = close + 1
				continue
			case "i":
				// I(VSENSE): a module reads no other device's current, but a CCVS of gain 1
				// makes it the voltage of a node of its own (vacask_behavioural adds it)
				close := strings.index_byte(t[k:], ')')
				src := strings.trim_space(t[k + 1:k + close]) if close > 0 else ""
				if len(src) == 0 || strings.contains_rune(src, ',') || (src[0] != 'v' && src[0] != 'l') {
					return "", "it reads a current (I(…)) of a part that is no voltage source or inductor, which a " +
						"Verilog-A module cannot"
				}
				add_unique(&m.currents, src)
				fmt.sbprintf(&b, "V(%s)", bs_port(m, fmt.tprintf("%s_i_%s", m.elem, sanitize(src))))
				i = k + close + 1
				continue
			case: return "", fmt.tprintf("the function %s() has no Verilog-A form", word)
			}
			strings.write_string(&b, name)
			i = k
		case:
			strings.write_byte(&b, ch)
			i += 1
		}
	}
	return vacask_numbers(strings.to_string(b)), ""
}

// An E/G POLY, TABLE or VALUE source or a B source in VACASK form (its module into o.va).
// sub: the subcircuit it is in ("" at the top).
@(private = "file")
vacask_behavioural :: proc(o: ^Vacask_Out, line: string) -> (string, string) {
	f := strings.fields(line, context.temp_allocator)
	if len(f) < 4 do return "", fmt.tprintf("\"%s\" is too short", line)
	kind := f[0][0] | 0x20
	m: Bs_Module
	m.nodes = make([dynamic]string, context.temp_allocator)
	m.params = make([dynamic]string, context.temp_allocator)
	m.currents = make([dynamic]string, context.temp_allocator)
	m.elem = sanitize(lower(f[0]))
	p, n := bs_port(&m, f[1]), bs_port(&m, f[2])
	rest := funcs_applied(after_words(line, 3), o.funcs[:]) // what follows the two nodes
	up := upper(rest)
	voltage := kind == 'e'
	body := ""
	switch {
	case kind == 'b' || ((kind == 'v' || kind == 'i' || kind == 'r') && strings.contains_rune(rest, '=')):
		// V={expr} or I={expr} (braces or not); a V, I or R given as one (vacask_formula)
		eq := strings.index_byte(rest, '=')
		if eq < 0 do return "", fmt.tprintf("\"%s\": no V= or I=", line)
		w := strings.trim_space(up[:eq])
		if w != "V" && w != "I" do return "", fmt.tprintf("\"%s\": only V= and I= B sources can be translated", line)
		voltage = w == "V"
		e, err := bs_expr(&m, rest[eq + 1:])
		if len(err) > 0 do return "", fmt.tprintf("\"%s\": %s", line, err)
		body = e
	case strings.has_prefix(up, "POLY"):
		pl, perr := spice_poly(rest, 2)
		if len(perr) > 0 do return "", fmt.tprintf("\"%s\": %s", line, perr)
		dims := pl.dims
		xs := make([]string, dims, context.temp_allocator)
		for d in 0 ..< dims {
			xs[d] = fmt.tprintf("V(%s,%s)", bs_port(&m, pl.ctrl[2 * d]), bs_port(&m, pl.ctrl[2 * d + 1]))
		}
		coef := pl.coef
		terms := make([dynamic]string, context.temp_allocator)
		c0, ok0 := parse_eng(coef[0])
		if !ok0 do return "", fmt.tprintf("\"%s\": coefficient %s", line, coef[0])
		if c0 != 0 do append(&terms, vacask_num(c0))
		for term, k in poly_terms(dims, len(coef) - 1) {
			c, okc := parse_eng(coef[k + 1])
			if !okc do return "", fmt.tprintf("\"%s\": coefficient %s", line, coef[k + 1])
			if c == 0 do continue
			s := vacask_num(c)
			for d in term do s = tcat(s, "*", xs[d])
			append(&terms, s)
		}
		body = strings.join(terms[:], " + ", context.temp_allocator) if len(terms) > 0 else "0.0"
	case strings.has_prefix(up, "TABLE"):
		expr, xs, ys, ok := table_parse(rest[5:])
		if !ok do return "", fmt.tprintf("\"%s\": a TABLE Vspice cannot read", line)
		u, err := bs_expr(&m, expr)
		if len(err) > 0 do return "", fmt.tprintf("\"%s\": %s", line, err)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, vacask_num(ys[0]))
		for c in table_corners(xs, ys) {
			fmt.sbprintf(&b, " + %s*vspice_ramp(u - (%s), %s)", vacask_num(c.dslope), vacask_num(c.x), vacask_num(c.e))
		}
		body = strings.to_string(b)
		body = tcat("@", u, "@", body) // the control expression, set apart (see below)
	case strings.has_prefix(up, "VALUE"):
		ob := strings.index_byte(rest, '{')
		cb := strings.last_index_byte(rest, '}')
		if ob < 0 || cb < ob do return "", fmt.tprintf("\"%s\": VALUE without {{expression}}", line)
		e, err := bs_expr(&m, rest[ob:cb + 1])
		if len(err) > 0 do return "", fmt.tprintf("\"%s\": %s", line, err)
		body = e
	case:
		return "", fmt.tprintf("\"%s\": this kind of source cannot be translated", line)
	}
	pre := ""
	if strings.has_prefix(body, "@") {
		k := strings.index_byte(body[1:], '@') + 1
		pre = fmt.tprintf("    u = %s;\n", body[1:k])
		body = body[k + 1:]
	}
	name := sanitize(lower(f[0]))
	module := tcat("vspice_bs_", vacask_name(o.sub if len(o.sub) > 0 else "top"), "_", name)
	ports := make([]string, len(m.nodes), context.temp_allocator)
	for _, i in m.nodes do ports[i] = fmt.tprintf("n%d", i)
	pl := strings.join(ports, ", ", context.temp_allocator)
	fmt.sbprintf(&o.va, "\nmodule %s(%s);\n  inout %s;\n  electrical %s;\n", module, pl, pl, pl)
	// instance parameters: given on the instance line (a model parameter would go on the model line)
	for q in m.params do fmt.sbprintf(&o.va, "  (* type=\"instance\" *) parameter real %s = 0.0;\n", q)
	depth := make(map[string]int, 4, context.temp_allocator)
	pre, body = va_calls_unnested(va_divisions_guarded(pre), &depth), va_calls_unnested(
		va_divisions_guarded(body), &depth,
	)
	out := fmt.tprintf("    %s(%s,%s) <+ %s;\n", "V" if voltage else "I", p, n, body)
	if voltage && kind != 'v' {
		out = fmt.tprintf("`ifdef %s\n%s`else\n%s`endif\n", BS_SMOOTH, bs_smoothed(p, n, body), out)
	}
	decl, events := bs_events(tcat(pre, body))
	fmt.sbprintf(
		&o.va, "  real u;\n%s%s%s  analog begin\n%s%s%s  end\nendmodule\n", decl, VSPICE_BS_FUNCS,
		va_func_copies(VSPICE_BS_FUNCS, depth), pre, out, events,
	)
	add_unique(o.loads, VSPICE_BS_FILE)
	add_unique(o.models, fmt.tprintf("model %s %s", module, module))
	nodes := make([]string, len(m.nodes), context.temp_allocator)
	for x, i in m.nodes do nodes[i] = vacask_net(x)
	inst := fmt.tprintf("%s (%s) %s", name, strings.join(nodes, " ", context.temp_allocator), module)
	for q in m.params do inst = fmt.tprintf("%s %s=%s", inst, q, strings.trim_prefix(q, BS_PARAM_PREFIX))
	// the currents it reads, as the voltages of nodes of their own
	for c in m.currents {
		add_unique(o.models, "model ccvs ccvs")
		inst = fmt.tprintf(
			"%s\n  %s_i_%s (%s_i_%s 0) ccvs ctlinst=\"%s\" gain=1.0", inst, name, sanitize(c), name, sanitize(c),
			sanitize(c),
		)
	}
	return inst, ""
}

// An F or H source with a POLY of the currents of voltage sources ("FB 7 99 POLY(5) VB VC VE
// VLP VLN 0 21.04E6 -30E6 30E6 30E6 -30E6", TI's macromodels): VACASK has only linear
// current-controlled sources, so a linear POLY (no products) is one of them per current, in
// parallel (F) or in series (H, through nodes <name>_1 …), and the constant a current or
// voltage source. f: the fields of replace_parens(line).
@(private = "file")
vacask_cc_poly :: proc(o: ^Vacask_Out, name: string, f: []string) -> (string, string) {
	line := strings.join(f, " ", context.temp_allocator)
	pl, perr := spice_poly(after_words(line, 3), 1)
	if len(perr) > 0 do return "", fmt.tprintf("\"%s\": %s", line, perr)
	dims, srcs := pl.dims, pl.ctrl
	coef := make([dynamic]f64, context.temp_allocator)
	for x in pl.coef {
		c, okc := parse_eng(x)
		if !okc do return "", fmt.tprintf("\"%s\": coefficient %s", line, x)
		append(&coef, c)
	}
	for c, k in coef {
		if k > dims && c != 0 {
			return "", fmt.tprintf(
				"\"%s\": a POLY with products of currents cannot be translated (VACASK's current-controlled sources " +
				"are linear)",
				line,
			)
		}
	}
	current := (f[0][0] | 0x20) == 'f'
	out := make([dynamic]string, context.temp_allocator)
	c0 := coef[0]
	dev := "cccs" if current else "ccvs"
	add_unique(o.models, fmt.tprintf("model %s %s", dev, dev))
	if current {
		if c0 != 0 {
			add_unique(o.models, "model isource isource")
			append(&out, fmt.tprintf(
				"%s_0 (%s %s) isource dc=%s", name, vacask_net(f[1]), vacask_net(f[2]), vacask_num(c0),
			))
		}
		for k in 0 ..< dims do if k + 1 < len(coef) && coef[k + 1] != 0 {
			append(&out, fmt.tprintf(
				"%s_%d (%s %s) cccs ctlinst=\"%s\" gain=%s", name, k + 1, vacask_net(f[1]), vacask_net(f[2]),
				sanitize(lower(srcs[k])), vacask_num(coef[k + 1]),
			))
		}
	} else {
		// in series from n+ to n-
		parts := make([dynamic]string, context.temp_allocator)
		if c0 != 0 {
			add_unique(o.models, "model vsource vsource")
			append(&parts, tcat("vsource dc=", vacask_num(c0)))
		}
		for k in 0 ..< dims do if k + 1 < len(coef) && coef[k + 1] != 0 {
			append(
				&parts, fmt.tprintf("ccvs ctlinst=\"%s\" gain=%s", sanitize(lower(srcs[k])), vacask_num(coef[k + 1])),
			)
		}
		a := vacask_net(f[1])
		for p, i in parts {
			b := vacask_net(f[2]) if i == len(parts) - 1 else fmt.tprintf("%s_%d", name, i + 1)
			append(&out, fmt.tprintf("%s_%d (%s %s) %s", name, i, a, b, p))
			a = b
		}
	}
	if len(out) == 0 && !current {
		add_unique(o.models, "model vsource vsource")
		return fmt.tprintf("%s (%s %s) vsource dc=0", name, vacask_net(f[1]), vacask_net(f[2])), ""
	}
	if len(out) == 0 do return fmt.tprintf("// %s: POLY of no current (all coefficients 0)", name), ""
	return strings.join(out[:], "\n  ", context.temp_allocator), ""
}

// PSpice's pwr(x, y), |x| to the power y (TI's macromodels: ".PARAM GLF={PWR(FLW,0.25)*NLF/1164}"),
// as pow(abs(x), y), which VACASK and Verilog-A have, and Xyce (whose own PWR is x to the y: a
// negative x gave no number); pwr inside its arguments too.
pspice_pwr :: proc(e: string) -> string {return call_rewrite(e, "pwr", pwr_as_pow)}

// The parameters a subcircuit defines on its first line (with its "+" lines), in lower case, and
// their defaults as written.
@(private = "file")
subckt_params :: proc(e: ^Lib_Entry) -> (names, defaults: []string) {
	cards := spice_cards(e.text)
	if len(cards) == 0 do return
	f := strings.fields(replace_parens(params_spaced(cards[0])), context.temp_allocator)
	k, v, _ := card_params(f, 2)
	return k[:], v[:]
}

// Those whose default is themselves, "PARAMS: TAMB={TAMB}": PSpice takes the value of the
// caller's TAMB.
@(private = "file")
subckt_self_params :: proc(e: ^Lib_Entry) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	names, defaults := subckt_params(e)
	for n, i in names do if lower(strings.trim(defaults[i], "{} ")) == n do append(&out, n)
	return out[:]
}

// "r_r1 in int {delay/(0.693 * 1e-9)}" (TI's UCC27301A): the words of an element line split at
// spaces, so the spaces inside braces removed: "{delay/(0.693*1e-9)}".
@(private = "file")
brace_spaces_removed :: proc(l: string) -> string {
	if strings.index_byte(l, '{') < 0 do return l
	b := strings.builder_make(context.temp_allocator)
	depth := 0
	for i in 0 ..< len(l) {
		c := l[i]
		if c == '{' do depth += 1
		if c == '}' && depth > 0 do depth -= 1
		if depth > 0 && (c == ' ' || c == '\t') do continue
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}
