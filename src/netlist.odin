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
import "core:unicode/utf8"

// Netlist generation, the parts every simulator shares: the netlist of a schematic is built
// by netlist_spice (ngspice, Xyce …, netlist_spice.odin) or netlist_vacask (VACASK's own
// language, netlist_vacask.odin), after the checks that stop a run before it starts.

Netlist :: struct {
	text:     string,
	errors:   [dynamic]string,
	warnings: [dynamic]string,
	nets:     Net_Info,
	base_dir: string, // folder of the schematic (relative .include paths)
	lua_files: string, // the schematic's copies of its Lua blocks' files, written out ("": none)
	has_lua:  bool, // a SPICE netlist with Lua blocks (ngspice needs LUA_NGSPICE_MIN for them)
	local:    []Lib_Entry, // models and subcircuits the schematic defines itself
	ngbehavior: string, // ngspice compatibility mode the netlist needs ("psa": PSpice models), or ""
	// Xyce: the netlist writes its results itself, with a .print … format=raw line (Xyce's -r
	// raw file has no device currents: no I(R1)). Xyce names that file <netlist>.raw.
	xyce_print_raw: bool,
	xyce_noise_only: bool, // a Xyce netlist whose only analysis is .noise (Xyce runs just that one)
	plot_traces: []string, // the expressions of the .plot directives: shown after the run
	// the arguments of the .meas directives, and the .four lines (FOUR_CARD …): measured after the run
	meas_lines:  []string,
	steps:       []Step_Value, // the .step values: one simulator run each
	has_fra:     bool, // a .fra line, right or wrong (its own errors say what is wrong)
	fra:         Fra_Run, // a .fra: one simulator run per frequency (its slices temporary)
	random:      bool, // values with mc(), gauss(), flat() or wc(): drawn for each run (random_values.odin)
	tran:        Tran_Times, // VACASK: the times of the .tran, for the sources' defaults (vacask_source)
	temp:        string, // the temperature (°C) of a temperature .step's run, "" for the schematic's
	draw:        Random_Run, // what the random functions' numbers depend on
	wc:          int, // the wc() calls drawn so far
	startup:     bool, // LTspice's .tran … startup
	// blocks: schematics used as parts (sheets.odin)
	sch:         ^Schematic, // the schematic being written: the one netlisted, or a block
	sheet:       Sheet_Use, // the block being written (its name "": the schematic itself)
	sheet_uses:  [dynamic]Sheet_Use, // the blocks the parts are, in the order they are met
	sheets_ok:   bool, // the blocks can be written (sheets_check)
}

// Builds the netlist of a schematic for a simulator.
// With a .fra, the netlist of its fra_point-th frequency; draw: what the random functions'
// numbers depend on (a .step run's value).
netlist_build :: proc(
	s: ^Schematic, sim: ^Simulator_Def, title: string, base_dir := "", fra_point := 0, draw := Random_Run{}, temp := "",
) -> Netlist {
	nl: Netlist
	nl.base_dir = base_dir
	nl.lua_files = lua_files_dir(s)
	nl.temp, nl.draw, nl.sch = temp, draw, s
	nl.errors = make([dynamic]string, context.temp_allocator)
	nl.warnings = make([dynamic]string, context.temp_allocator)
	nl.sheet_uses = make([dynamic]Sheet_Use, context.temp_allocator)
	nl.sheets_ok = sheets_check(&nl, s, sim, base_dir)
	nl.local = sch_models(s, sim, base_dir)
	nl.nets = nets_build(s, S.net_prefix)
	for w in nl.nets.warnings do append(&nl.warnings, w)
	nl.plot_traces = plot_requests(s, sim)
	plot_validate(&nl, s)
	names_check(&nl, s, sim)
	// the .four lines among them, marked (meas_items)
	meas := make([dynamic]string, context.temp_allocator)
	append(&meas, ..card_lines(s, sim, ".meas"))
	for args in card_lines(s, sim, ".four") do append(&meas, tcat(FOUR_CARD, args))
	nl.meas_lines = meas[:]
	meas_check(&nl, s)
	step_check(&nl, sim, card_lines(s, sim, ".step"), card_lines(s, sim, ".temp"))
	analysis_check(&nl, s, sim)
	sw := netlist_values(&nl, s, sim, fra_point)
	if sim.dialect == .Vacask {
		nl.text = netlist_vacask(&nl, sw, sim, title)
	} else {
		nl.text = netlist_spice(&nl, sw, sim, title)
		// the .include'd files into the netlist, for the fixes below; PSpice's aliases as
		// subcircuits
		ng := sim_is_ngspice(sim)
		nl.text = gnd_nodes_resolved(pspice_aliases(inline_includes(nl.text, base_dir)))
		if ng || sim_is_xyce(sim) do nl.text = sim_funcs_rewritten(nl.text, .Xyce if sim_is_xyce(sim) else .Ngspice)
		if sim_is_xyce(sim) do nl.text = xyce_fixups(nl.text)
		if ng do nl.text = x_args_outside(reserved_params_renamed(nl.text, NGSPICE_RESERVED))
		if tm, ok := sch_tran_times(s, sim); ng && ok do nl.text = pulse_widths_given(nl.text, tm.stop)
		nl.text = temp_node_renamed(ratings_dropped(nl.text))
		cards := netlist_cards_deep(nl.text, base_dir)
		if sim_is_ngspice(sim) {
			nl.text = dollar_nodes_renamed(nl.text)
			nl.text = pi_param_added(nl.text)
			nl.text = rcl_tc_split(nl.text)
			nl.text = odd_subckt_names_renamed(nl.text)
			nl.text = normally_closed_swapped(switch_defaults_added(nl.text))
			nl.text = if_loops_delayed(nl.text)
			nl.text = if_optran_added(nl.text, cards)
			nl.text = param_tables_as_pwl(nl.text)
			nl.text = func_spaces_closed(nl.text)
			nl.text = braced_area_named(nl.text)
			nl.text = bsim3_as_level49(nl.text)
			nl.text = ic_node_spaces_removed(nl.text)
			// its compatibility modes for the whole netlist ("a": "ps" or "lt" alone only covers
			// .include'd files, and Vspice writes the models into the netlist): "psa" for PSpice
			// models, "lta" for LTspice's, "ltpsa" for both
			ps := pspice_feature(nl.text)
			if len(ps) == 0 do ps = pspice_func_feature(cards)
			lt := ltspice_feature(cards)
			if len(ps) > 0 || len(lt) > 0 {
				nl.ngbehavior = tcat("lt" if len(lt) > 0 else "", "ps" if len(ps) > 0 else "", "a")
				why := ""
				if len(ps) > 0 do why = tcat("PSpice models (", ps, ")")
				if len(lt) > 0 do why = tcat(why, " and " if len(why) > 0 else "", "LTspice models (", lt, ")")
				nl_ := strings.index_byte(nl.text, '\n')
				note := fmt.tprintf("* %s: Vspice runs ngspice -D ngbehavior=%s\n", why, nl.ngbehavior)
				nl.text = tcat(nl.text[:nl_ + 1], note, nl.text[nl_ + 1:]) if nl_ >= 0 else tcat(note, nl.text)
			}
		}
		lt_check_netlist(&nl, cards, sim)
	}
	nl.text = micro_to_u(nl.text)
	check_models(&nl, s, sim)
	encrypted_check(&nl)
	if len(s.comps) == 0 do append(&nl.errors, "the schematic has no parts")
	ground := false
	for n in nl.nets.names do if n == "0" do ground = true
	if !ground && len(s.comps) > 0 do append(&nl.errors, "there is no ground (press G to place one)")
	return nl
}

// The schematic with its values as the simulator gets them (a copy where one changes): the one
// netlisted, or a block of it (sheet_enter).
netlist_values :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def, fra_point: int) -> ^Schematic {
	// the parts that name their library: its model, under a name of its own where needed
	sl := pinned_schematic(nl, passive_values_read(nl, s, sim))
	// the FRA part a 0 V source; with a .fra the transient of one frequency
	sf := fra_schematic(nl, sl, sim, fra_point)
	// LTspice's .tran … startup: the sources ramped up in a copy of the schematic
	if len(nl.sheet.name) == 0 do nl.startup = tran_startup(sf, sim)
	sw := startup_schematic(nl, sf) if nl.startup else sf
	// mc(), gauss() …: their numbers drawn
	return random_schematic(nl, sw, nl.draw)
}

// The names ngspice reads as its own variables and functions in an expression, so that a parameter
// of that name is not found, or is the temperature without a word ("{TEMP}").
NGSPICE_RESERVED := []string{"temp", "temper", "time", "hertz", "abs", "min", "max"}

// "µ" (as LTspice writes it, "1µ") and Greek "μ" after a number: "u", which every simulator
// reads (Xyce stops at "1µ", VACASK at "2µ" in its parameters). In words and paths they stay.
micro_to_u :: proc(text: string) -> string {
	if !strings.contains(text, "µ") && !strings.contains(text, "μ") do return text
	b := strings.builder_make(context.temp_allocator)
	prev: rune = 0
	for r in text {
		if (r == 'µ' || r == 'μ') && ((prev >= '0' && prev <= '9') || prev == '.') {
			strings.write_byte(&b, 'u')
		} else do strings.write_rune(&b, r)
		prev = r
	}
	return strings.to_string(b)
}

// Directive blocks can be limited to one simulator or dialect with a first line such as
// "#vacask", "#ngspice", "#xyce" or "#spice".
directive_for :: proc(text: string, sim: ^Simulator_Def) -> (body: string, ok: bool) {
	t := strings.trim_left_space(text)
	if !strings.has_prefix(t, "#") do return text, true
	nl := strings.index_byte(t, '\n')
	tag := lower(strings.trim_space(t[1:nl] if nl >= 0 else t[1:]))
	rest := t[nl + 1:] if nl >= 0 else ""
	if tag == sim.id || tag == DIALECT_NAMES[sim.dialect] do return rest, true
	return "", false
}

// The lines of the schematic's directives for the simulator, a card with its "+" lines as one
// (a simulator's own language, in a #vacask block, as it is).
directive_cards :: proc(s: ^Schematic, sim: ^Simulator_Def) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for t in s.texts {
		if !t.directive do continue
		body, ok := directive_for(t.text, sim)
		if !ok do continue
		if sim.dialect != .Vacask || body == t.text do body = cards_joined(tcat("\n", body)) // (after a title line)
		for l in split_lines(body) do if !is_blank(l) do append(&out, strings.trim_right_space(l))
	}
	return out[:]
}

// The schematic's directive lines for the simulator. temp: the temperature of a temperature
// .step's run, which replaces the schematic's .temp.
directive_lines :: proc(s: ^Schematic, sim: ^Simulator_Def, temp := "") -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for l in directive_cards(s, sim) {
		if vspice_card_line(l) do continue // .plot, .meas, .step: for Vspice, not the simulator
		tl, is := temp_line(l, temp)
		if !is do append(&out, l)
		else if len(tl) > 0 do append(&out, tl)
	}
	if len(temp) > 0 do append(&out, tcat(".options temp=", temp))
	return out[:]
}

// The nodes of a part's pins with its phase option applied: on, the two pins of its symbol's
// :swap trade nodes (a winding the other way round).
phase_nodes :: proc(c: ^Comp, sym: ^Symbol, pin_nodes: []string) -> []string {
	sw := sym.phase.swap
	if len(sw[0]) == 0 || !comp_phase_on(c) do return pin_nodes
	a, b := -1, -1
	for p, k in sym.pins {
		if p.name == sw[0] do a = k
		if p.name == sw[1] do b = k
	}
	if a < 0 || b < 0 || a >= len(pin_nodes) || b >= len(pin_nodes) do return pin_nodes
	out := slice.clone(pin_nodes, context.temp_allocator)
	out[a], out[b] = out[b], out[a]
	return out
}

fill_template :: proc(nl: ^Netlist, tmpl: string, c: ^Comp, sym: ^Symbol, pin_nodes: []string, vacask: bool) -> string {
	tmpl := tmpl
	// the value typed with its unit ("25 °C"): the number
	c := c
	if len(sym.unit) > 0 {
		plain := new_clone(c^, context.temp_allocator)
		plain.value = value_without_unit(c.value, sym.unit)
		c = plain
	}
	pin_nodes := pin_nodes
	pin_nodes = phase_nodes(c, sym, pin_nodes)
	// a VDMOS (power MOSFET) has three nodes, d g s: the body is inside it. A fourth is its
	// thermal node, which VACASK holds at 0 V when the thermal model is off (the source, tied
	// there, shorted to ground: a singular matrix)
	if strings.contains(tmpl, "{S} {S}") {
		name := strings.trim_space(c.value)
		if sp := strings.index_any(name, " \t"); sp >= 0 do name = name[:sp]
		if e := model_lookup(name, nl.local); e != nil && upper(e.model_type) == "VDMOS" {
			tmpl, _ = strings.replace(tmpl, "{S} {S}", "{S}", 1, context.temp_allocator)
		}
	}
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(tmpl) {
		ch := tmpl[i]
		if ch != '{' {
			strings.write_byte(&b, ch)
			i += 1
			continue
		}
		j := strings.index_byte(tmpl[i:], '}')
		if j < 0 {
			strings.write_string(&b, tmpl[i:])
			break
		}
		key := tmpl[i + 1:i + j]
		i += j + 1
		val, found := "", false
		// a pin of that name first: a gate driver's SOURCE pin is not a source's value
		for p, k in sym.pins do if p.name == key && key != "ref" && key != "value" {
			val, found = pin_nodes[k], true
			break
		}
		if !found do switch key {
		case "ref":
			val, found = sanitize(c.ref) if vacask else c.ref, true
			// the element's name at the start of a line: with the letter of its kind
			if i == len(key) + 2 || tmpl[i - len(key) - 3] == '\n' do val = element_name(c.ref, sym, vacask)
		case "value":
			val, found = vacask_value(c.value) if vacask else c.value, true
			// a model name ("DI_BC807-16"): as its model line names it
			if vacask && model_lookup(strings.trim_space(c.value), nl.local) != nil {
				val = vacask_name(strings.trim_space(c.value))
			}
			// a subcircuit and its parameters ("uopamp2 Avol=1Meg GBW=10Meg"): VACASK's names are
			// lower case, as Vspice writes the subcircuit's parameters
			if vacask && strings.contains_rune(c.value, '=') do val = vacask_inst_value(c.value, nl.local)
			// a diode's or a transistor's model and the words after it ("DA 3 M=2", "QN OFF"), as
			// on a SPICE line in a subcircuit
			if vacask && len(sym.prefix) == 1 && strings.contains_rune("DQJMdqjm", rune(sym.prefix[0])) {
				ws := strings.fields(vacask_inst_value(c.value, nl.local), context.temp_allocator)
				first, _, _ := strings.partition(strings.trim_space(c.value), " ")
				if e := model_lookup(first, nl.local); len(ws) > 1 && e != nil && !e.subckt {
					plain := make([dynamic]string, context.temp_allocator)
					kv := make([dynamic]string, context.temp_allocator)
					for w in ws[1:] do append(&kv if strings.contains_rune(w, '=') else &plain, w)
					val = tcat(ws[0], vacask_device_args(plain[:], kv[:]))
				}
			}
		case "source":
			v, err := vacask_source(c.value, nl.tran)
			if len(err) > 0 do append(&nl.errors, fmt.tprintf("%s: %s", c.ref, err))
			val, found = v, true
		case "expr":
			v := strings.trim_space(c.value)
			if len(v) > 2 && v[1] == '=' do v = tcat(lower(v[:1]), v[1:])
			val, found = v, true
		}
		if !found {
			for p, k in sym.pins do if p.name == key {
				val, found = pin_nodes[k], true
			}
		}
		if !found {
			for a in c.attrs do if a.key == key {
				val, found = a.val, true
			}
		}
		// "name=value" fields of the value ("Lp=1m Ls=100u k=0.99"); {kps|k}: kps, else k
		if !found {
			for alt in strings.split(key, "|", context.temp_allocator) {
				if v, ok := value_field(c.value, alt); ok {
					val, found = vacask_value(v) if vacask else v, true
					break
				}
			}
		}
		if !found {
			alts := strings.split(key, "|", context.temp_allocator)
			missing := alts[len(alts) - 1]
			append(&nl.errors, fmt.tprintf(
				"%s: the value has no %s=… (it needs %s)", c.ref, missing, template_fields(tmpl, sym),
			))
			continue
		}
		strings.write_string(&b, val)
	}
	return strings.to_string(b)
}

AC_CORRECT :: "Correct: .ac dec 100 1k 1G (dec, oct or lin; points per decade, per octave or in all; the start and " +
	"stop frequency)"
NOISE_CORRECT :: "Correct: .noise V(out) V1 dec 100 1 1Meg"
DC_CORRECT :: "Correct: .dc V1 0 5 0.1"

// The analyses' lines that miss what every simulator needs: errors before the run, the same on
// each (".ac dec 1 100Meg", with no stop frequency, gave 4 points of nothing on ngspice, an
// error on Xyce). .dc only by its length: the simulators sweep in many forms (LIST, DEC, two
// sources, TEMP).
analysis_check :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def) {
	for args in card_lines(s, sim, ".ac") {
		// Xyce's .ac DATA=<table>
		if strings.has_prefix(lower(strings.trim_space(args)), "data") do continue
		if err := sweep_check(strings.fields(args, context.temp_allocator), AC_CORRECT); len(err) > 0 {
			append(&nl.errors, fmt.tprintf(".ac \"%s\": %s", strings.trim_space(args), err))
		}
	}
	for args in card_lines(s, sim, ".noise") {
		// V(out) or V(out,ref), spaces in it too: the source and the sweep after its ")"
		rest := strings.trim_space(args)
		if close := strings.index_byte(rest, ')'); close >= 0 && strings.has_prefix(lower(rest), "v(") {
			rest = rest[close + 1:]
		} else do rest = ""
		f := strings.fields(rest, context.temp_allocator)
		err := ""
		if len(rest) == 0 do err = tcat("needs the output, V(out). ", NOISE_CORRECT)
		else if len(f) < 5 {
			err = tcat(
				"needs a source, then dec, oct or lin, the points, the start and stop frequency. ", NOISE_CORRECT,
			)
		} else do err = sweep_check(f[1:5], NOISE_CORRECT) // ngspice's points per summary may follow
		if len(err) > 0 do append(&nl.errors, fmt.tprintf(".noise \"%s\": %s", strings.trim_space(args), err))
	}
	for args in card_lines(s, sim, ".dc") {
		if len(strings.fields(args, context.temp_allocator)) < 4 {
			append(&nl.errors, fmt.tprintf(
				".dc \"%s\": needs a source, a start, a stop and a step. %s", strings.trim_space(args), DC_CORRECT,
			))
		}
	}
	// the analyses only ngspice has: said here, not as the simulator's "no analysis"
	if sim_is_ngspice(sim) do return
	name := "VACASK" if sim.dialect == .Vacask else "Xyce" if sim_is_xyce(sim) else ""
	if len(name) == 0 do return
	for a in NGSPICE_ONLY_ANALYSES {
		for args in card_lines(s, sim, a.card) {
			// Xyce's own .sens: .sens objfunc={V(out)} param=R1:R
			if a.card == ".sens" && name == "Xyce" && strings.contains(lower(args), "objfunc") do continue
			append(&nl.errors, fmt.tprintf(
				"%s \"%s\": %s has no %s. Correct: run it on ngspice, or %s", a.card, strings.trim_space(args), name,
				a.what, a.instead,
			))
		}
	}
}

// The analyses ngspice runs and Xyce and VACASK do not (Xyce's .sens has a syntax of its own),
// with what can be used instead.
NGSPICE_ONLY_ANALYSES :: [?]struct {
	card, what, instead: string,
}{
	{".tf", "DC transfer function (.tf)", "a .dc sweep of the source (the slope of V(out) is the gain)"},
	{".pz", "pole-zero analysis (.pz)", "an .ac sweep"},
	{".disto", "small-signal distortion analysis (.disto)", ".four on a .tran (the harmonics and THD)"},
	{
		".sens", "sensitivity analysis in ngspice's form (.sens V(out))",
		"on Xyce: .sens objfunc={V(out)} param=R1:R with .dc or .ac",
	},
}

// A frequency sweep's fields, "dec 100 1k 1G": what is wrong with them ("" for nothing).
// A value in braces or a parameter's name is left to the simulator.
@(private = "file")
sweep_check :: proc(f: []string, correct: string) -> string {
	if len(f) == 0 do return tcat("needs dec, oct or lin, the points, the start and stop frequency. ", correct)
	mode := lower(f[0])
	if mode != "dec" && mode != "oct" && mode != "lin" {
		return fmt.tprintf("\"%s\" is not dec, oct or lin. %s", f[0], correct)
	}
	if len(f) < 4 {
		missing := [?]string{
			"the points, the start and stop frequency", "the start and stop frequency", "the stop frequency",
		}
		return fmt.tprintf("needs %s after %s. %s", missing[len(f) - 1], mode, correct)
	}
	if len(f) > 4 {
		return fmt.tprintf(
			"\"%s\" is more than the sweep needs. %s", strings.join(f[4:], " ", context.temp_allocator), correct,
		)
	}
	n, n_ok := parse_eng(f[1])
	f1, f1_ok := parse_eng(f[2])
	f2, f2_ok := parse_eng(f[3])
	if n_ok && n < 1 do return fmt.tprintf("%s points: at least 1. %s", f[1], correct)
	if f1_ok && mode != "lin" && f1 <= 0 {
		return fmt.tprintf("the start frequency %s: above 0 for a %s sweep. %s", f[2], mode, correct)
	}
	if f1_ok && f2_ok && f2 < f1 {
		return fmt.tprintf("the stop frequency %s is below the start, %s. %s", f[3], f[2], correct)
	}
	return ""
}

// A value of a subcircuit and its parameters, "uopamp2 Avol=1Meg", in VACASK's form:
// "uopamp2 avol=1e+06". The parameters can be written "k = v" too.
// A value that is a name and its parameters, "ferrite R=1k", "uopamp2 GBW = 5Meg",
// "X_AMP PARAMS: gain=2": the name, and whether it is one. Not "1k", "PULSE(0 1 1u)",
// "V=…", "Lp=1m Ls=1m k=0.999" (only parameters), "SIN(0 1 1k) AC 1".
value_named_params :: proc(v: string) -> (name: string, ok: bool) {
	f := strings.fields(v, context.temp_allocator)
	if len(f) < 2 || strings.contains_rune(f[0], '=') || is_params_keyword(f[0]) do return "", false
	want := false // after "k=" or "k =": its value
	found := false
	for i := 1; i < len(f); i += 1 {
		w := f[i]
		if want {
			want = false
			if !strings.contains_rune(w, '=') do continue
		}
		if i == 1 && is_params_keyword(w) do continue
		if strings.contains_rune(w, '=') {
			found = true
			want = strings.has_suffix(w, "=")
			continue
		}
		// "k" of "k =v" or "k = v"
		if i + 1 < len(f) && strings.has_prefix(f[i + 1], "=") do continue
		return "", false
	}
	if !found || want do return "", false
	return f[0], true
}

// PSpice's keyword before a subcircuit's parameters, "PARAMS:" (or "PARAM:").
is_params_keyword :: proc(w: string) -> bool {
	l := lower(w)
	return l == "params:" || l == "param:"
}

// A part's value on VACASK's instance line: the model's name and the parameters as VACASK writes them.
vacask_inst_value :: proc(v: string, local: []Lib_Entry) -> string {
	f := strings.fields(replace_parens(params_spaced(v)), context.temp_allocator)
	out := make([dynamic]string, context.temp_allocator)
	// a subcircuit's parameters as reals (vacask_param_value)
	e := model_lookup(f[0], local) if len(f) > 0 else nil
	val :: proc(x: string, sub: bool) -> string {return vacask_param_value(x) if sub else vacask_value(x)}
	sub := entry_has_ports(e)
	for i := 0; i < len(f); i += 1 {
		w := f[i]
		if is_params_keyword(w) do continue // VACASK has none
		if i + 2 < len(f) && f[i + 1] == "=" {
			append(&out, fmt.tprintf("%s=%s", lower(w), val(f[i + 2], sub)))
			i += 2
		} else if eq := strings.index_byte(w, '='); eq > 0 {
			append(&out, fmt.tprintf("%s=%s", lower(w[:eq]), val(w[eq + 1:], sub)))
		} else if model_lookup(w, local) != nil {
			append(&out, vacask_name(w))
		} else {
			append(&out, vacask_value(w))
		}
	}
	return strings.join(out[:], " ", context.temp_allocator)
}

// The value of a "name=value" field in a part's value ("Lp=1m Ls=100u k=0.99"), any case.
value_field :: proc(value, name: string) -> (string, bool) {
	for w in strings.fields(value, context.temp_allocator) {
		eq := strings.index_byte(w, '=')
		if eq > 0 && strings.equal_fold(w[:eq], name) do return w[eq + 1:], true
	}
	return "", false
}

// The value fields a template asks for, for messages: "Lp=… Ls=… k=…".
template_fields :: proc(tmpl: string, sym: ^Symbol) -> string {
	out := make([dynamic]string, context.temp_allocator)
	rest := tmpl
	for {
		i := strings.index_byte(rest, '{')
		if i < 0 do break
		j := strings.index_byte(rest[i:], '}')
		if j < 0 do break
		k := rest[i + 1:i + j]
		rest = rest[i + j + 1:]
		if k == "ref" || k == "value" || k == "source" || k == "expr" || strings.contains(k, "|") do continue
		is_pin := false
		for pd in sym.pins do if pd.name == k do is_pin = true
		if is_pin do continue
		f := tcat(k, "=…")
		dup := false
		for o in out do if o == f do dup = true
		if !dup do append(&out, f)
	}
	return strings.join(out[:], " ", context.temp_allocator)
}

check_pins :: proc(nl: ^Netlist, s: ^Schematic) {
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part do continue
		// a pin off the grid: a wire, which snaps to the grid, cannot end on it
		if g := i32(S.grid); g > 1 && len(sym.pins) > 0 {
			p := comp_pin(&c, sym, 0)
			if p.x % g != 0 || p.y % g != 0 {
				append(&nl.warnings, fmt.tprintf(
					"%s is off the %d-unit grid, so wires cannot reach its pins. Correct: drag it a little, and it " +
					"lands on the grid",
					c.ref, g,
				))
			}
		}
		for k in 0 ..< len(sym.pins) {
			p := comp_pin(&c, sym, k)
			for op in nl.nets.open_pins do if op == p {
				append(&nl.warnings, fmt.tprintf("%s: pin %s is not connected", c.ref, sym.pins[k].name))
			}
		}
	}
}

// Library cards for the models and subcircuits the parts use (first word of the value).
needed_models :: proc(
	s: ^Schematic, defined: map[string]bool, local: []Lib_Entry,
) -> (cards: []^Lib_Entry, defaults: []string) {
	out := make([dynamic]^Lib_Entry, context.temp_allocator)
	defs := make([dynamic]string, context.temp_allocator)
	seen := make(map[string]bool, 16, context.temp_allocator)
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part do continue
		f := strings.fields(c.value, context.temp_allocator)
		if len(f) == 0 do continue
		name := lower(f[0])
		if seen[name] || defined[name] do continue
		seen[name] = true
		if e := model_lookup(name, local); e != nil {
			append(&out, e)
			continue
		}
		if S.default_models && (sym.editor == .Model) {
			for d in DEFAULT_MODEL_CARDS do if d[0] == name do append(&defs, d[1])
		}
	}
	return out[:], defs[:]
}

// A device's line whose model is one of Vspice's own subcircuits ("D9 a k 1N4148": its models of
// real parts are subcircuits) as the call of it: "XD9 a k 1N4148". A node more than the
// subcircuit has (a MOSFET's bulk, a transistor's substrate) is left out; an area or M= after the
// model is the call's M=. Another line, or one whose model defined names, as it is.
device_line_as_call :: proc(line: string, local: []Lib_Entry, user: string, defined: map[string]bool) -> string {
	t := strings.trim_space(line)
	if len(t) == 0 do return line
	switch t[0] | 0x20 {
	case 'd', 'q', 'j', 'm':
	case: return line
	}
	f := strings.fields(replace_parens(t), context.temp_allocator)
	keys, vals, words := card_params(f, 1)
	for w, n in words {
		if n < 2 || defined[lower(w)] do continue
		e := model_lookup(w, local, user)
		if e == nil || !e.subckt do continue
		ours := e.origin == .Builtin || (e.origin == .Embedded && e.file == FROM_BUILTIN)
		if !ours || (n != len(e.ports) && n != len(e.ports) + 1) do continue
		m := ""
		for k, i in keys do if k == "m" || k == "area" do m = vals[i]
		if n + 1 < len(words) {
			if _, num := parse_quantity(words[n + 1], ""); num do m = words[n + 1]
		}
		call := tcat("X", f[0], " ", strings.join(words[:len(e.ports)], " ", context.temp_allocator), " ", w)
		return tcat(call, " M=", m) if len(m) > 0 else call
	}
	return line
}

// The lines of a card's text (a library's subcircuit) so.
device_lines_as_calls :: proc(text: string, local: []Lib_Entry, user: string) -> string {
	lines := split_lines(text)
	defined := card_names(lines)
	out := make([]string, len(lines), context.temp_allocator)
	for l, i in lines do out[i] = device_line_as_call(l, local, user, defined)
	return strings.join(out, "\n", context.temp_allocator)
}

// The names a card or directive uses: an X line's subcircuit (the word before PARAMS:), a
// device's model (D, Q, J, M …: the last word that is not an area or OFF; PSpice's digital U
// lines name two, a timing and an I/O model), an R, C or L's model (PSpice's "RD 10 1 Rmod
// 1.02"), a coupling's core model ("K1 L1 L2 0.99 KMOD"), an AKO model's base (".model Q2
// AKO:Q1 NPN"). Not the nodes: a node d1 is not a model D1. Nor what a subcircuit defines inside
// itself, unless inside asks for it.
card_refs :: proc(queue: ^[dynamic]string, text: string, inside := false) {
	lines := split_lines(text)
	own: map[string]bool
	if !inside && len(lines) > 1 && directive_cmd(lines[0]) == ".subckt" do own = card_names(lines[1:])
	use :: proc(queue: ^[dynamic]string, own: map[string]bool, name: string) {
		if n := lower(name); !own[n] do append(queue, n)
	}
	// a name, not a number, an expression or a device's ON / OFF
	name_like :: proc(w: string) -> bool {
		if len(w) == 0 || w[0] == '{' do return false
		switch lower(w) {
		case "off", "on": return false
		}
		_, num := parse_quantity(w, "")
		return !num
	}
	for l in spice_cards(text) {
		f := strings.fields(replace_parens(l), context.temp_allocator)
		if len(f) == 0 do continue
		if lower(f[0]) == ".model" {
			for w in f[min(2, len(f)):] do if len(w) > 4 && lower(w[:4]) == "ako:" do use(queue, own, w[4:])
			continue
		}
		if f[0][0] == '.' do continue
		_, _, pos := card_params(f, 1) // the nodes, the model, an area … without the k=v
		switch f[0][0] | 0x20 {
		case 'x':
			if sub := x_line_subckt(l); len(sub) > 0 do use(queue, own, sub)
		case 'd', 'q', 'j', 'm', 'z', 's', 'w', 'o', 'a', 'n', 'y', 'u':
			want := 2 if f[0][0] | 0x20 == 'u' else 1
			for i := len(pos) - 1; i >= 0 && want > 0; i -= 1 do if name_like(pos[i]) {
				use(queue, own, pos[i])
				want -= 1
			}
		case 'r', 'c', 'l':
			if len(pos) > 2 && name_like(pos[2]) do use(queue, own, pos[2])
		case 'k':
			if n := len(pos); n >= 2 && name_like(pos[n - 1]) && !name_like(pos[n - 2]) {
				use(queue, own, pos[n - 1])
			}
		}
	}
}

// The parts that name their library (Comp.lib) whose model's name finds another model (a
// manufacturer's BSS84 beside Vspice's): SPICE knows a model by its name alone, so theirs is
// written under the library's name in front, as an import names a file's building blocks
// ("diodes_mosfets__bss84"), in a copy of the schematic; nl.local gets the renamed card.
// The schematic itself when no part needs it.
pinned_schematic :: proc(nl: ^Netlist, s: ^Schematic) -> ^Schematic {
	local := make([dynamic]Lib_Entry, context.temp_allocator)
	sr: ^Schematic
	for &c, i in s.comps {
		name := value_name(c.value)
		if len(c.lib) == 0 || len(name) == 0 do continue
		e := model_find(name, c.lib, nl.local)
		if e == nil do continue // (check_models: not found)
		b := model_lookup(name, nl.local)
		// no other model of the name: its own (but a pinned card, which no lookup by name finds)
		if (b == nil && (!e.pinned || entry_is_device(e))) || b == e ||
				(b != nil && entry_lib(b) == entry_lib(e) && strings.trim_space(b.text) == strings.trim_space(e.text)) {
			continue
		}
		if entry_is_device(e) {
			append(&nl.errors, fmt.tprintf(
				"%s: %s of %s has the name of another model, and a netlist tells devices apart by their names alone: " +
				"rename the module in its file",
				c.ref, entry_display_name(e), c.lib,
			))
			continue
		}
		renamed := tcat(blocks_prefix(stem_name(c.lib)), entry_display_name(e))
		have := false
		for x in local do if x.name == lower(renamed) do have = true
		if !have {
			x := e^
			x.name, x.shown, x.text = lower(renamed), renamed, card_named(e.text, renamed)
			x.origin, x.pinned = .Embedded, false // (a card to write: not one the directives have)
			append(&local, x)
		}
		if sr == nil do sr = sch_draft(s)
		// the name replaced, its parameters kept
		v := strings.trim_space(c.value)
		sp := strings.index_any(v, " \t")
		sr.comps[i].value = tcat(renamed, v[sp:] if sp >= 0 else "")
	}
	if sr == nil do return s
	append(&local, ..nl.local)
	nl.local = local[:]
	return sr
}

// A transistor whose model is of the other polarity than its symbol (an N-channel MOSFET on
// the P-channel symbol, an NPN on the PNP …): the simulator goes by the model, so the part
// works the other way round from what the drawing shows. "" when it fits (or is no transistor).
model_polarity_error :: proc(c: ^Comp, sym: ^Symbol, local: []Lib_Entry) -> string {
	POLAR :: [?]string{"NPN", "PNP", "NMOS", "PMOS", "NJF", "PJF"}
	NAMES :: [?]string{
		"an NPN transistor", "a PNP transistor", "an N-channel MOSFET", "a P-channel MOSFET", "an N-channel JFET",
		"a P-channel JFET",
	}
	e := comp_entry(c, local)
	if e == nil do return ""
	dev := e.dev if e.subckt else upper(e.model_type)
	if dev == "VDMOS" do dev = "PMOS" if strings.contains(lower(e.text), "pchan") else "NMOS"
	polar, names := POLAR, NAMES
	mi, si := -1, -1
	for p, i in polar {
		if p == dev do mi = i
		for k in sym.models do if upper(k) == p && si < 0 do si = i
	}
	if mi < 0 || si < 0 do return ""
	for k in sym.models do if upper(k) == dev do return ""
	return fmt.tprintf(
		"%s: model %s is %s, but the symbol is %s: the simulator goes by the model, so the part works the other way " +
		"round. Correct: choose a model that fits (Choose model… lists only those), or use %s's symbol",
		c.ref, entry_display_name(e), names[mi], names[si], names[mi],
	)
}

// A simulator has one model of a name: these two would be mixed up.
two_models_error :: proc(a, b: ^Lib_Entry) -> string {
	return fmt.tprintf(
		"%s is in %s and, another one, in %s: a netlist has one model of a name. Rename it in one of them",
		entry_display_name(a), base_name(entry_from(a)), base_name(entry_from(b)),
	)
}

check_models :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def) {
	// .include / .lib files
	for t in s.texts {
		if !t.directive do continue
		body, ok := directive_for(t.text, sim)
		if !ok do continue
		for l in split_lines(body) {
			p, inc := include_path(l, nl.base_dir)
			if !inc || file_exists(p) do continue
			has_copies := false
			for e in s.embedded do if e.from == base_name(p) do has_copies = true
			if has_copies {
				append(&nl.warnings, fmt.tprintf(
					"%s: file not found here; using the copies of its models saved in the schematic",
					strings.trim_space(l),
				))
				continue
			}
			note := "" if is_abs(
				strings.trim(strings.fields(strings.trim_space(l), context.temp_allocator)[1], "\"'"),
			) || len(nl.base_dir) > 0 else " (save the schematic first: relative paths are read from its folder)"
			append(&nl.errors, fmt.tprintf("%s: file not found: %s%s", strings.trim_space(l), p, note))
		}
	}
	// a part in two of them (what they use inside is kept apart: included_files)
	in_file := make(map[string]^Lib_Entry, 16, context.temp_allocator)
	for &e in nl.local do if e.origin == .Library {
		o := in_file[e.name]
		if o == nil do in_file[e.name] = &e
		else if o.file != e.file && strings.trim_space(o.text) != strings.trim_space(e.text) {
			append(&nl.errors, two_models_error(o, &e))
		}
	}
	// names defined in the schematic's directives and the parts' own definitions
	defined := make(map[string]bool, 16, context.temp_allocator)
	for e in nl.local do defined[e.name] = true
	for t in s.texts do if t.directive do for k in card_names(split_lines(t.text)) do defined[k] = true
	reported := make(map[string]bool, 8, context.temp_allocator)
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part || len(sym.schematic) > 0 do continue // (a block: sheets_check)
		// parts whose value is a model or subcircuit name
		t := strings.trim_space(sym.spice)
		uses_model := sym.editor == .Model || (len(t) > 0 && (t[0] == 'X' || t[0] == 'x'))
		if !uses_model do continue
		f := strings.fields(c.value, context.temp_allocator)
		if len(f) == 0 {
			append(&nl.errors, fmt.tprintf("%s: no model given", c.ref))
			continue
		}
		name := lower(f[0])
		if err := model_polarity_error(&c, sym, nl.local); len(err) > 0 do append(&nl.errors, err)
		if len(c.lib) > 0 {
			// that library's model, nothing else of the name
			if comp_entry(&c, nl.local) == nil && hidden_model_file(name) == c.lib {
				append(&nl.errors, hidden_model_error(&c, name, c.lib))
			} else if comp_entry(&c, nl.local) == nil {
				append(&nl.errors, fmt.tprintf(
					"%s: model %s of %s not found – the file is not in your libraries and the schematic has no copy " +
					"of it: import it (File › Import › SPICE model…), or choose another model (Choose model…)",
					c.ref, f[0], c.lib,
				))
			}
			continue
		}
		if defined[name] || lib_find_index(name) != nil do continue
		if card_names(split_lines(sym.defs), vacask = true)[name] ||
				card_names(split_lines(sym.vacask.defs), vacask = true)[name] {
			continue
		}
		if S.default_models && sym.editor == .Model {
			builtin := false
			for d in DEFAULT_MODEL_CARDS do if d[0] == name do builtin = true
			if builtin do continue
		}
		if reported[name] do continue
		reported[name] = true
		if f := hidden_model_file(name); len(f) > 0 {
			append(&nl.errors, hidden_model_error(&c, name, f))
			continue
		}
		hint := "add it with File › Import › SPICE model…, a .model / .subckt / .include directive, or " +
			":model-libraries in settings.edn"
		if strings.has_suffix(sym.source, "imported.edn") {
			hint = fmt.tprintf(
				"its model file is gone from %s; import it again with File › Import › SPICE model…", user_models_dir(),
			)
		}
		append(&nl.errors, fmt.tprintf("%s: model %s not found – %s", c.ref, f[0], hint))
	}
}

// The 0 V sources Vspice puts in series with a pin to measure its current: the source
// vsns_<ref>_<pin> runs from the pin's net to the node <ref>_<pin>, which the pin then
// connects to (lower case, the pin name made an identifier by sanitize). The probe
// templates of settings.edn ("vsns_{ref}_{pin}:flow(br)") name them the same way.
// The name of a part's element in the netlist. SPICE: its name, with the letter of its kind in
// front when it does not start with it ("Loadstep", a current source: "ILoadstep"), as LTspice
// writes it; SPICE takes the kind from the first letter ("Loadstep" would be an inductor). Only
// for symbols whose line starts with the name ("{ref} …"; not "X{ref} …"). VACASK: its name in
// lower case, with the letter in front when that is one of VACASK's keywords ("Load": "rload";
// "load …" at the start of a line loads a device file).
element_name :: proc(ref: string, sym: ^Symbol, vacask: bool) -> string {
	if vacask {
		l := sanitize(ref) // ("R-1", "R.1": an identifier)
		// a name must start with a letter: "1" (X1 of an imported netlist, its X taken as
		// the prefix) is "x1"
		if len(l) > 0 && l[0] >= '0' && l[0] <= '9' {
			return tcat(lower(sym.prefix[:1]) if sym != nil && len(sym.prefix) > 0 else "x", l)
		}
		for k in VACASK_KEYWORDS do if l == k {
			p := lower(sym.prefix[:1]) if sym != nil && len(sym.prefix) > 0 else "x"
			return tcat(p, l)
		}
		return l
	}
	if sym == nil || len(sym.prefix) == 0 || len(ref) == 0 do return ref
	if !strings.has_prefix(strings.trim_space(sym.spice), "{ref}") do return ref
	if lower(ref[:1]) == lower(sym.prefix[:1]) do return ref
	return tcat(sym.prefix[:1], ref)
}

// The words VACASK reads at the start of a line (its lexer, lib/dfllexer.l of VACASK 0.3.4).
VACASK_KEYWORDS := [?]string{
	"include", "section", "endsection", "model", "global", "ground", "analysis", "sweep", "load", "embed", "subckt",
	"ends", "parameters", "control", "endc", "save",
}

// (a node's name starts with a letter for VACASK: the node of X1 of an imported netlist, whose
// ref is "1", is n1_<pin>)
sense_node :: proc(nl: ^Netlist, ref, pin: string) -> string {
	l := sanitize(ref)
	if len(l) > 0 && l[0] >= '0' && l[0] <= '9' do l = tcat("n", l)
	return own_node(nl, tcat(l, "_", sanitize(pin)))
}

// A node that Vspice adds: name, with "_" after it as long as a net of the schematic has that name (a
// label "R1_A" is not the node between R1 and its sense source).
own_node :: proc(nl: ^Netlist, name: string) -> string {
	name := name
	again: for {
		for n in nl.nets.names do if strings.equal_fold(n, name) || strings.equal_fold(vacask_net(n), name) {
			name = tcat(name, "_")
			continue again
		}
		return name
	}
}

// The symbol of a part the netlist has lines for; nil for others (a ground), and for a part with no
// symbol, which is an error.
part_symbol :: proc(nl: ^Netlist, c: ^Comp) -> ^Symbol {
	sym := symbol_find(c.sym)
	if sym == nil do append(&nl.errors, unknown_symbol_error(c))
	return sym if sym != nil && sym.kind == .Part else nil
}

// The 0 V source that measures the current into a pin.
sense_source :: proc(ref, pin: string) -> string {return tcat("vsns_", sanitize(ref), "_", sanitize(pin))}

// How many pins of a part, from its first, a sense source each gives all its currents: one of a
// two-pin part's, none of a V source (its own current) or a part without a current to probe.
sensed_pins :: proc(sym: ^Symbol) -> int {
	if sym.kind != .Part || sym.probe == .None || sym.probe == .Source do return 0
	return 1 if len(sym.pins) == 2 else len(sym.pins)
}

// A net's name (lower case) as the simulator writes it in its results.
result_net_name :: proc(net: string, sim: ^Simulator_Def) -> string {
	if sim.dialect == .Vacask do return vacask_net(net)
	return ngspice_name(net) if sim_is_ngspice(sim) else lower(net)
}

// A name as ngspice has it: lower case, "µ" (U+00B5) as "u" and every other byte outside ASCII as
// "_" ("Ωm": "__m"); a "$" in front is "_" (dollar_nodes_renamed).
ngspice_name :: proc(name: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r, i in lower(name) {
		switch {
		case r == 'µ': strings.write_byte(&b, 'u')
		case r >= 0x80: for _ in 0 ..< utf8.rune_size(r) do strings.write_byte(&b, '_')
		case r == '$' && i == 0 && len(name) > 1: strings.write_byte(&b, '_')
		case: strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

// The labels and part names the simulator cannot tell apart, or cannot read.
names_check :: proc(nl: ^Netlist, s: ^Schematic, sim: ^Simulator_Def) {
	SPLIT :: " \t(),;={}'\"" // what ends a name in SPICE
	seen := make(map[string]string, 32, context.temp_allocator)
	for n in nl.nets.names {
		if n == "0" do continue
		w := result_net_name(n, sim)
		if other, twice := seen[w]; twice && !strings.equal_fold(other, n) {
			append(&nl.errors, fmt.tprintf(
				"the labels \"%s\" and \"%s\" are one net to %s, which reads both as \"%s\": rename one of them " +
				"(letters a to z, digits and _)",
				other, n, sim.name, w,
			))
		}
		seen[w] = n
		if sim.dialect != .Vacask do if k := strings.index_any(n, SPLIT); k >= 0 {
			append(&nl.errors, fmt.tprintf(
				"the label \"%s\": \"%s\" cannot be in a net's name (it ends the name in a netlist). Correct: \"%s\"",
				n, n[k:k + 1], vacask_name(n),
			))
		}
		if sim_is_ngspice(sim) && w == "temper" {
			append(&nl.errors, fmt.tprintf(
				"the label \"%s\" is ngspice's own name for the temperature: rename it, e.g. \"%s_n\"", n, n,
			))
		}
	}
	blocks := make(map[string]string, 8, context.temp_allocator)
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part do continue
		// ("1" and "X1": both the subcircuit X1; parts of the same name are check_pins')
		if sym.prefix == "X" || comp_subckt(&c, sym, nl.local) != nil {
			el := lower(element_name(c.ref, sym, true) if sim.dialect == .Vacask else subckt_element_name(c.ref))
			if other, twice := blocks[el]; twice && !strings.equal_fold(other, c.ref) {
				append(&nl.errors, fmt.tprintf(
					"the parts \"%s\" and \"%s\" are both \"%s\" in the netlist: rename one of them", other, c.ref,
					upper(el),
				))
			}
			blocks[el] = c.ref
		}
		if sim.dialect == .Vacask do continue
		if k := strings.index_any(c.ref, SPLIT); k >= 0 {
			append(&nl.errors, fmt.tprintf(
				"the part \"%s\": \"%s\" cannot be in a part's name (it ends the name in a netlist). Correct: \"%s\"",
				c.ref, c.ref[k:k + 1], upper(vacask_name(c.ref)),
			))
		}
	}
}

// A subcircuit encrypted for PSpice ("$CDNENCSTART" and lines of hex: Diodes' AL5814, ZXLD1371):
// to every other simulator an empty subcircuit, so the part "works" and no current flows. An
// error that names it.
@(private = "file")
encrypted_check :: proc(nl: ^Netlist) {
	if !strings.contains(lower(nl.text), "cdnenc") do return
	sub := ""
	seen := make(map[string]bool, 4, context.temp_allocator)
	for l in split_lines(nl.text) {
		t := strings.trim_left(strings.trim_space(l), "*/ ")
		low := lower(t)
		if strings.has_prefix(low, ".subckt ") || strings.has_prefix(low, "subckt ") {
			f := strings.fields(replace_parens(t), context.temp_allocator)
			if len(f) > 1 do sub = f[1]
			continue
		}
		if strings.contains(low, "cdnenc") && len(sub) > 0 && !seen[lower(sub)] {
			seen[lower(sub)] = true
			append(&nl.errors, fmt.tprintf(
				"subcircuit %s is encrypted for PSpice ($CDNENCSTART): no simulator here can read it, and it would " +
				"run as an empty part",
				sub,
			))
		}
	}
}
