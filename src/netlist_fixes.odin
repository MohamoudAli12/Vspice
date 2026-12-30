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

// What is changed in a SPICE netlist once it is written, so that each engine reads it as it is meant:
// the fixes, in the order they are made. Each takes the netlist's text and gives it back changed; what
// it does and for which models is said at its proc. The order counts (a fix sees what those before it
// wrote); where one is known to need another before it, that is said here.

// What a fix may need beside the text.
Fix_In :: struct {
	base_dir: string, // the folder of the netlist's relative .include paths
	engine:   Engine,
	stop:     string, // the .tran's stop time ("": no .tran)
	cards:    []string, // the netlist's with its .include'd files' (NGSPICE_FIXES)
}

Netlist_Fix :: struct {
	on:   bit_set[Engine],
	run:  proc(text: string) -> string, // one of the two
	with: proc(text: string, x: ^Fix_In) -> string,
}

@(private = "file")
EVERY :: bit_set[Engine]{.Other, .Ngspice, .Xyce}

SPICE_FIXES := [?]Netlist_Fix {
	// first: the fixes below are for the .include'd files too
	{on = EVERY, with = proc(text: string, x: ^Fix_In) -> string {return inline_includes(text, x.base_dir)}},
	{on = EVERY, run = pspice_aliases},
	{on = EVERY, run = gnd_nodes_resolved},
	{on = {.Ngspice, .Xyce}, with = proc(text: string, x: ^Fix_In) -> string {
		return sim_funcs_rewritten(text, .Xyce if x.engine == .Xyce else .Ngspice)
	}},
	{on = {.Xyce}, run = xyce_fixups},
	{on = {.Ngspice}, with = proc(text: string, _: ^Fix_In) -> string {
		return reserved_params_renamed(text, NGSPICE_RESERVED)
	}},
	{on = {.Ngspice}, run = x_args_outside}, // after the renaming: the arguments by their new names
	{on = {.Ngspice}, with = proc(text: string, x: ^Fix_In) -> string {
		return pulse_widths_given(text, x.stop) if len(x.stop) > 0 else text
	}},
	{on = EVERY, run = ratings_dropped},
	{on = EVERY, run = temp_node_renamed},
}

// After SPICE_FIXES: they look at the cards those leave.
NGSPICE_FIXES := [?]Netlist_Fix {
	{on = {.Ngspice}, run = dollar_nodes_renamed},
	{on = {.Ngspice}, run = pi_param_added},
	{on = {.Ngspice}, run = rcl_tc_split},
	{on = {.Ngspice}, run = odd_subckt_names_renamed},
	{on = {.Ngspice}, run = switch_defaults_added},
	{on = {.Ngspice}, run = normally_closed_swapped}, // after the defaults: it reads VON and VOFF
	{on = {.Ngspice}, run = if_loops_delayed},
	{on = {.Ngspice}, with = proc(text: string, x: ^Fix_In) -> string {return if_optran_added(text, x.cards)}},
	{on = {.Ngspice}, run = param_tables_as_pwl},
	{on = {.Ngspice}, run = func_spaces_closed},
	{on = {.Ngspice}, run = braced_area_named},
	{on = {.Ngspice}, run = bsim3_as_level49},
	{on = {.Ngspice}, run = ic_node_spaces_removed},
}

fixes_run :: proc(nl: ^Netlist, sim: ^Simulator_Def, fixes: []Netlist_Fix, cards: []string) {
	x := Fix_In{base_dir = nl.base.dir, engine = sim.engine, cards = cards}
	if tm, ok := sch_tran_times(nl.sch, sim); ok do x.stop = tm.stop
	for f in fixes do if sim.engine in f.on do nl.text = f.run(nl.text) if f.run != nil else f.with(nl.text, &x)
}

// ngspice's compatibility modes for the whole netlist ("a": "ps" or "lt" alone only covers
// .include'd files, and Vspice writes the models into the netlist): "psa" for PSpice
// models, "lta" for LTspice's, "ltpsa" for both.
ngspice_modes :: proc(nl: ^Netlist, cards: []string) {
	ps := pspice_feature(nl.text)
	if len(ps) == 0 do ps = pspice_func_feature(cards)
	lt := ltspice_feature(cards)
	if len(ps) == 0 && len(lt) == 0 do return
	nl.ngbehavior = tcat("lt" if len(lt) > 0 else "", "ps" if len(ps) > 0 else "", "a")
	why := ""
	if len(ps) > 0 do why = tcat("PSpice models (", ps, ")")
	if len(lt) > 0 do why = tcat(why, " and " if len(why) > 0 else "", "LTspice models (", lt, ")")
	note := fmt.tprintf("* %s: Vspice runs ngspice -D ngbehavior=%s\n", why, nl.ngbehavior)
	title := strings.index_byte(nl.text, '\n')
	nl.text = tcat(nl.text[:title + 1], note, nl.text[title + 1:]) if title >= 0 else tcat(note, nl.text)
}
