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

import "core:strings"

// The simulators Vspice knows by name, its engines. What differs between them and is asked in more
// than one place is in this table; the code asks it, and what one engine alone needs is in its own
// file (netlist_spice.odin, netlist_xyce.odin, netlist_vacask.odin). A simulator of settings.edn is
// one of them (:engine, else engine_guess), or .Other: plain SPICE, with no fixes.

Engine :: enum u8 {Other, Ngspice, Xyce, Vacask}
ENGINE_KEYS := [Engine]string{.Other = "other", .Ngspice = "ngspice", .Xyce = "xyce", .Vacask = "vacask"}

Engine_Def :: struct {
	name:     string, // in messages ("": .Other, the simulator's own)
	// in the results: a net (its name in lower case), a part's element, the element of a part that
	// is a subcircuit
	net:      proc(net: string) -> string,
	element:  proc(ref: string, sym: ^Symbol) -> string,
	instance: proc(ref: string, sym: ^Symbol) -> string,
	lua:      bool, // runs Lua blocks (lua_block.odin)
	veriloga: bool, // runs Verilog-A modules (veriloga.odin)
}

ENGINES := [Engine]Engine_Def {
	.Other = {net = spice_net, element = spice_element, instance = spice_instance},
	.Ngspice = {
		name = "ngspice", net = ngspice_name, lua = true,
		element = proc(ref: string, sym: ^Symbol) -> string {return ngspice_name(spice_element(ref, sym))},
		instance = proc(ref: string, sym: ^Symbol) -> string {return ngspice_name(spice_instance(ref, sym))},
	},
	.Xyce = {name = "Xyce", net = spice_net, element = spice_element, instance = spice_instance},
	.Vacask = {
		name = "VACASK", net = vacask_net, element = vacask_element_name, instance = vacask_element_name, lua = true,
		veriloga = true,
	},
}

@(private = "file")
spice_net :: proc(net: string) -> string {return lower(net)}
@(private = "file")
spice_element :: proc(ref: string, sym: ^Symbol) -> string {return element_name(ref, sym, false)}
@(private = "file")
spice_instance :: proc(ref: string, _: ^Symbol) -> string {return subckt_element_name(ref)}
@(private = "file")
vacask_element_name :: proc(ref: string, sym: ^Symbol) -> string {return element_name(ref, sym, true)}

// What a simulator without an :engine is: by its netlist language, its id, then its program.
engine_guess :: proc(id: string, command: []string, dialect: Dialect) -> Engine {
	if dialect == .Vacask do return .Vacask
	program := lower(base_name(command[0])) if len(command) > 0 else ""
	for e in ([?]Engine{.Ngspice, .Xyce}) do if strings.equal_fold(id, ENGINE_KEYS[e]) do return e
	for e in ([?]Engine{.Ngspice, .Xyce}) do if strings.contains(program, ENGINE_KEYS[e]) do return e
	return .Other
}
