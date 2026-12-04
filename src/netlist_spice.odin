package spicy

import "core:fmt"
import "core:strings"

// The SPICE netlist (ngspice, Xyce and other SPICE simulators).

netlist_spice :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, title: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "* %s\n", title)
	strings.write_string(&b, generated_line("*", version = true))
	check_pins(nl, s)
	used_syms := make([dynamic]string, context.temp_allocator) // in the order the parts use them
	for &c, ci in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil {
			append(&nl.errors, unknown_symbol_error(&c))
			continue
		}
		if sym.kind != .Part do continue
		nodes := make([]string, len(sym.pins), context.temp_allocator)
		for k in 0 ..< len(sym.pins) do nodes[k] = nl.nets.names[nl.nets.pin_net[ci][k]]
		if e := comp_subckt(&c, sym, nl.local); e != nil {
			spice_subckt_instance(nl, &b, &c, sym, e, nodes)
			continue
		}
		if lines, ok := nonideal_lines(nl, &c, sym, nodes, false); ok do strings.write_string(&b, lines)
		else if calls_subckt(sym) {
			// its own X line (an imported subcircuit's symbol: a MOSFET's <name>_TH, an
			// op-amp): sense sources at the pins it uses, as a part whose value is a subcircuit
			strings.write_string(&b, fill_template(nl, sym.spice, &c, sym, sense_pins(&b, &c, sym, nodes, template_pins(sym)), false))
		} else if sym.probe == .Sense && len(nodes) > 0 {
			strings.write_string(&b, fill_template(nl, sym.spice, &c, sym, sense_pins(&b, &c, sym, nodes, {0}), false))
		} else do strings.write_string(&b, fill_template(nl, sym.spice, &c, sym, nodes, false))
		strings.write_byte(&b, '\n')
		add_unique(&used_syms, sym.name)
	}
	for name in used_syms {
		sym := symbol_find(name)
		if len(sym.defs) > 0 {
			strings.write_string(&b, sym.defs)
			strings.write_byte(&b, '\n')
		}
	}
	dl := directive_lines(s, sim, nl.temp)
	defined := card_names(dl)
	for &e in nl.local do if e.origin != .Embedded do defined[e.name] = true // in the directives or the files they include
	for name in used_syms {
		sym := symbol_find(name)
		if len(sym.defs) > 0 do for k, v in card_names(split_lines(sym.defs)) do defined[k] = v
	}
	cards, defaults := needed_models(s, defined, nl.local)
	emitted := make(map[string]bool, 16, context.temp_allocator)
	for e in cards {
		write_card(&b, e.text)
		emitted[e.name] = true
	}
	// what those cards and the directives use in turn (the subcircuits and models inside a
	// vendor's op-amp model …), each from the schematic's copies or the libraries
	queue := make([dynamic]string, context.temp_allocator)
	for e in cards do card_refs(&queue, e.text)
	for l in dl do card_refs(&queue, l)
	for len(queue) > 0 {
		n := pop(&queue)
		if emitted[n] || defined[n] do continue
		e := model_lookup(n, nl.local)
		if e == nil do continue // (directives and .include files are in defined: they are in the netlist already)
		write_card(&b, e.text)
		emitted[n] = true
		card_refs(&queue, e.text)
	}
	for d in defaults {
		strings.write_string(&b, d)
		strings.write_byte(&b, '\n')
	}
	for l in sim.lines do fmt.sbprintf(&b, "%s\n", l)
	for l in S.extra_lines do fmt.sbprintf(&b, "%s\n", l)
	have_analysis := false
	for l in dl {
		low := lower(strings.trim_space(l))
		if low == ".end" do continue
		if is_analysis_cmd(directive_cmd(l)) do have_analysis = true
		if p, inc := include_path(l, nl.base_dir); inc && !file_exists(p) {
			has := false
			for e in s.embedded do if e.from == base_name(p) do has = true
			if has {
				fmt.sbprintf(&b, "* %s – not found here: the copies saved in the schematic are used\n", strings.trim_space(l))
				continue
			}
		}
		fmt.sbprintf(&b, "%s\n", spice_fix_directive(l, nl.base_dir))
	}
	if sim_is_xyce(sim) do xyce_analyses(nl, &b, s, sim, dl)
	if !have_analysis && !nl.has_fra do append(&nl.errors, "no analysis: add a .tran, .ac, .dc or .op directive (Simulate › Edit simulation command)")
	strings.write_string(&b, ".end\n")
	return strings.to_string(b)
}

// The command of a directive line, lowercase (".tran" of ".TRAN 1m 10m"); "" for a blank line.
directive_cmd :: proc(l: string) -> string {
	t := strings.trim_left_space(l)
	end := 0
	for end < len(t) && t[end] != ' ' && t[end] != '\t' && t[end] != '\r' do end += 1
	return lower(t[:end])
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
@(private = "file")
calls_subckt :: proc(sym: ^Symbol) -> bool {
	t := strings.trim_left_space(sym.spice)
	return len(t) > 0 && (t[0] == 'X' || t[0] == 'x')
}

// 0 V sense sources in series with a subcircuit instance's pins (the ones it uses), written to
// b: SPICE has no current at a subcircuit's pin, the probe reads its sense source's. The nodes
// with the instance's side of each (the part's own when its probe is none).
@(private = "file")
sense_pins :: proc(b: ^strings.Builder, c: ^Comp, sym: ^Symbol, nodes: []string, used_pins: []int) -> []string {
	inner := make([]string, len(nodes), context.temp_allocator)
	copy(inner, nodes)
	if sym.probe == .None do return inner
	used := make([]bool, len(nodes), context.temp_allocator)
	for k in used_pins do if k >= 0 && k < len(used) do used[k] = true
	for k in 0 ..< len(nodes) do if used[k] {
		inner[k] = sense_node(c.ref, sym.pins[k].name)
		fmt.sbprintf(b, "%s %s %s 0\n", sense_source(c.ref, sym.pins[k].name), nodes[k], inner[k])
	}
	return inner
}

// A part whose value is a subcircuit: "X<ref> <nodes in port order> <name> [params]", with
// 0 V sense sources in series with its pins so that its currents can be probed.
@(private = "file")
spice_subckt_instance :: proc(nl: ^Netlist, b: ^strings.Builder, c: ^Comp, sym: ^Symbol, e: ^Lib_Entry, nodes: []string) {
	order, err := subckt_pin_map(e, sym, c)
	if len(err) > 0 {
		append(&nl.errors, fmt.tprintf("%s: %s", c.ref, err))
		return
	}
	inner := sense_pins(b, c, sym, nodes, order)
	inst := c.ref if len(c.ref) > 0 && (c.ref[0] == 'X' || c.ref[0] == 'x') else tcat("X", c.ref)
	strings.write_string(b, inst)
	for k in order do fmt.sbprintf(b, " %s", inner[k])
	fmt.sbprintf(b, " %s\n", strings.trim_space(c.value))
}

// LTspice accepts ".tran <stop>"; SPICE needs ".tran <step> <stop>".
spice_fix_directive :: proc(line: string, base_dir := "") -> string {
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
	// relative .include / .lib paths: from the schematic's folder (the run may be elsewhere)
	if p, ok := include_path(l, base_dir); ok && len(base_dir) > 0 && file_exists(p) {
		cmd := f[0]
		if lower(cmd) == ".lib" && len(f) >= 3 do return fmt.tprintf("%s \"%s\" %s", cmd, p, strings.join(f[2:], " ", context.temp_allocator))
		return fmt.tprintf("%s \"%s\"", cmd, p)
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

// The step of a .tran that gives none: a thousandth of its stop time (a number or {expression});
// "" for another stop time.
@(private = "file")
spice_tran_step :: proc(stop: string) -> string {
	if v, ok := parse_eng(stop); ok do return fmt_spice(v / 1000)
	if strings.has_prefix(stop, "{") && strings.has_suffix(stop, "}") do return tcat("{(", stop[1:len(stop) - 1], ")/1000}")
	return ""
}

sim_is_ngspice :: proc(sim: ^Simulator_Def) -> bool {
	if lower(sim.id) == "ngspice" do return true
	return len(sim.command) > 0 && strings.contains(lower(base_name(sim.command[0])), "ngspice")
}

// What in a netlist only ngspice's PSpice compatibility mode reads (vendor models are mostly
// written for PSpice): VSWITCH / ISWITCH models, TEMP in expressions, VALUE / TABLE / LAPLACE
// sources. "" when there is none.
pspice_feature :: proc(text: string, base_dir := "", depth := 0) -> string {
	for l in spice_cards(text) {
		low := lower(l)
		// the files it .include's (their paths are absolute in a netlist spicy wrote)
		if p, inc := include_path(l, base_dir); inc {
			if depth < 4 {
				if t, ok := read_text(p, context.temp_allocator); ok {
					if why := pspice_feature(t, dir_of(p), depth + 1); len(why) > 0 do return tcat(why, " in ", base_name(p))
				}
			}
			continue
		}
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
			for w in strings.fields(spaced, context.temp_allocator)[1:] do if w == "value" || w == "table" || w == "laplace" || w == "freq" do return tcat(upper(w), " sources")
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
