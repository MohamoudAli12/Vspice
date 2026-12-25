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
import "core:math"
import "core:slice"
import "core:strings"

// Self-heating of the device models made from datasheets: the thermal network from the
// junction to the case or the ambient (its transient impedance, its netlist), the steady junction temperature,
// and the symbol of a <name>_TH subcircuit with its two thermal pins.

FOSTER_MAX :: 6

// A Foster network: RC stages in series, tau 0 a stage without thermal capacity. nth 0: none.
Foster :: struct {
	nth:      int,
	rth, tau: [FOSTER_MAX]f64,
	ambient:  bool, // from the junction to the ambient (RthJA), else to the case (RthJC)
}

// Its outer node, a <name>_TH subcircuit's last pin.
foster_pin :: proc(f: ^Foster) -> string {return "TA" if f.ambient else "TC"}

// Whether a subcircuit's line (lower case) is a <name>_TH's: its last pins TJ and foster_pin.
thermal_subckt :: proc(low: string) -> bool {
	return strings.has_suffix(low, " tj tc") || strings.has_suffix(low, " tj ta")
}

thermal_pins :: proc(tj, outer: string) -> bool {return thermal_subckt(tcat(" ", lower(tj), " ", lower(outer)))}

// The unit of a thermal pin or net: its voltage is a temperature, 1 V for 1 °C.
DEG_C :: "°C"

// The two thermal pins of a self-heating part's symbol (its last ones): in °C, and TJ, whose
// temperature the part works out itself, may be left open.
thermal_pins_mark :: proc(pins: []Pin_Def) {
	n := len(pins)
	if n < 2 || !thermal_pins(pins[n - 2].name, pins[n - 1].name) do return
	pins[n - 2].unit, pins[n - 1].unit = DEG_C, DEG_C
	pins[n - 2].optional = true
}

// The name of the net at pin k of a part when it has no label: a junction's temperature is
// V(TJ_Q1) ("": numbered as any other).
thermal_net_name :: proc(c: ^Comp, sym: ^Symbol, k: int) -> string {
	p := &sym.pins[k]
	return tcat("TJ_", c.ref) if p.unit == DEG_C && strings.equal_fold(p.name, "tj") else ""
}

// The thermal resistance it has, as a sheet's value (false: the other one).
foster_value :: proc(f: ^Foster, k: Sheet_Value_Kind) -> (f64, bool) {
	if f.ambient != (k == .Rthja) do return 0, false
	return foster_rth(f), true
}

// Its thermal resistance in steady state.
foster_rth :: proc(f: ^Foster) -> f64 {
	r := 0.0
	for i in 0 ..< f.nth do r += f.rth[i]
	return r
}

// Its transient thermal impedance for a pulse of length t: a single pulse (duty 0), or one of a
// train at duty cycle D (period t/D) in steady state, each stage then peaking at
// R·(1 - e^(-t/τ))/(1 - e^(-t/(D·τ))). D 1: the steady state, Rth.
foster_zth :: proc(f: ^Foster, t: f64, duty := 0.0) -> f64 {
	z := 0.0
	for i in 0 ..< f.nth {
		r, tau := f.rth[i], f.tau[i]
		if tau <= 0 || duty >= 1 {
			z += r
			continue
		}
		if t <= 0 {
			z += r * duty // (a train's average; a single pulse has done nothing yet)
			continue
		}
		rise := 1 - math.exp(-t / tau)
		if duty > 0 do rise /= 1 - math.exp(-t / (duty * tau))
		z += r * rise
	}
	return z
}

// The power into the junction (power: an expression) and the network, from TJ to foster_pin.
write_foster :: proc(b: ^strings.Builder, f: ^Foster, power: string) {
	k := foster_pin(f)
	put_line(b, "Bp ", k, " TJ I=", power)
	prev := "TJ"
	for i in 0 ..< f.nth {
		next := k if i == f.nth - 1 else fmt.tprintf("t%d", i + 1)
		fmt.sbprintf(b, "Rth%d %s %s %s\n", i + 1, prev, next, num(f.rth[i]))
		if f.tau[i] > 0 do fmt.sbprintf(b, "Cth%d %s %s %s\n", i + 1, prev, next, num(f.tau[i] / max(f.rth[i], 1e-12)))
		prev = next
	}
}

foster_to_edn :: proc(f: ^Foster) -> Edn {
	th := evec()
	for i in 0 ..< f.nth do append(&th.items, evec(ef(f.rth[i]), ef(f.tau[i])))
	return th
}

foster_from_edn :: proc(e: Edn) -> (f: Foster) {
	if !edn_is_coll(e) do return
	for r in e.items {
		if f.nth >= FOSTER_MAX || !edn_is_coll(r) || len(r.items) < 2 do continue
		f.rth[f.nth], f.tau[f.nth] = edn_num(r.items[0]), edn_num(r.items[1])
		f.nth += 1
	}
	return
}

// The steady junction temperature with the case (or the ambient) at 25 °C, for the power a device takes at a
// junction temperature: the coolest, and whether it is the only one.
Tj_State :: enum u8 {
	None, // thermal runaway
	One,
	Hotter, // a second, hotter one it may go to (a leakage that doubles every few K has one)
}
tj_steady :: proc(rth: f64, data: rawptr, power: proc(data: rawptr, tj: f64) -> f64) -> (f64, Tj_State) {
	lo, hi := T_REF, T_REF + 1.0
	for T_REF + rth * power(data, hi) > hi {
		hi += 5
		if hi > 1000 do return 0, .None
	}
	state := Tj_State.One
	for t := hi; t <= 1000 && state == .One; t += 5 do if T_REF + rth * power(data, t) > t do state = .Hotter
	At :: struct {
		rth:   f64,
		data:  rawptr,
		power: proc(data: rawptr, tj: f64) -> f64,
	}
	at := At{rth, data, power}
	return rising_root(
		&at, lo, hi, proc(at: ^At, t: f64) -> f64 {return t - T_REF - at.rth * at.power(at.data, t)},
	), state
}

// A self-heating part's symbol whose outer pin the subcircuit (its ports) now has as the other
// one, TA for TC or TC for TA (made again from RthJA, say): its EDN with that pin renamed, the
// drawing kept. "" for any other symbol.
th_symbol_repinned :: proc(old: ^Symbol, ports: []string) -> string {
	n := len(ports)
	if n < 2 || !thermal_pins(ports[n - 2], ports[n - 1]) do return ""
	now := strings.to_upper(ports[n - 1], context.temp_allocator)
	was := "TC" if now == "TA" else "TA"
	has := false
	for p in old.pins do if p.name == was do has = true
	if !has do return ""
	text, _ := strings.replace_all(old.edn, tcat("\"", was, "\""), tcat("\"", now, "\""), context.temp_allocator)
	text, _ = strings.replace_all(text, tcat("{", was, "}"), tcat("{", now, "}"), context.temp_allocator)
	return text
}

// What the symbol of a self-heating device is drawn from: the device's own symbol (its pins and
// shapes), and the block with the thermal pins TJ and TC (TA: foster_pin) at its right.
@(private = "file")
Th_Shape :: struct {
	dev, like:  string, // the device of the import's kinds, its symbol
	block:      [4]int, // x0 y0 x1 y1
	tj, tc:     [2]int, // the thermal pins
	ref, value: [2]int, // where the part's name and value are written
}

@(private = "file")
TH_SHAPES := [?]Th_Shape {
	{"NMOS", "nmos", {64, 20, 92, 76}, {112, 32}, {112, 64}, {120, 8}, {120, 96}},
	{"PMOS", "pmos", {64, 20, 92, 76}, {112, 32}, {112, 64}, {120, 8}, {120, 96}},
	{"NJF", "njf", {64, 20, 92, 76}, {112, 32}, {112, 64}, {120, 8}, {120, 96}},
	{"PJF", "pjf", {64, 20, 92, 76}, {112, 32}, {112, 64}, {120, 8}, {120, 96}},
	{"NPN", "npn", {80, 20, 108, 76}, {128, 32}, {128, 64}, {136, 8}, {136, 96}},
	{"PNP", "pnp", {80, 20, 108, 76}, {128, 32}, {128, 64}, {136, 8}, {136, 96}},
	{"D", "diode", {44, 4, 72, 60}, {96, 16}, {96, 48}, {104, 0}, {104, 72}},
}

// The symbol of a self-heating subcircuit (<name>_TH, its device's pins then TJ and TC or TA), for a
// device of the import's kinds (TH_SHAPES); "" for another, or other pins (roles: its
// subcircuit's, by pin_role).
th_symbol :: proc(name, file, dev: string, roles: []string) -> string {
	for s in TH_SHAPES {
		if s.dev != dev do continue
		like := symbol_find(s.like)
		if like == nil || len(roles) != len(like.pins) + 2 || !slice.contains(roles, "tj") do return ""
		outer := "TA" if slice.contains(roles, "ta") else "TC"
		if !slice.contains(roles, lower(outer)) do return ""
		own, err := edn_parse(like.edn)
		graphics, ok := edn_get(own, "graphics")
		if len(err) > 0 || !ok do return ""
		pins, nodes: [dynamic]string
		pins.allocator, nodes.allocator = context.temp_allocator, context.temp_allocator
		for p in like.pins {
			if !slice.contains(roles, pin_role(p.name)) do return ""
			append(&pins, fmt.tprintf("{{:name \"%s\" :at [%v %v]}}", p.name, int(p.at.x), int(p.at.y)))
			append(&nodes, tcat("{", p.name, "}"))
		}
		spice := strings.join(nodes[:], " ", context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, " {:name ")
		edn_quote(&b, name)
		strings.write_string(&b, " :desc ")
		edn_quote(&b, fmt.tprintf("%s – %s, self-heating (%s)", name, like.desc, file))
		fmt.sbprintf(&b, " :category \"Imported\" :prefix \"%s\" :editor :text :value ", like.prefix)
		edn_quote(&b, name)
		w, bx, by, tj, tc := strings.write_string, s.block[0], s.block[3], s.tj, s.tc
		w(&b, fmt.tprintf(
			"\n  :pins [%s {{:name \"TJ\" :at [%d %d]}} {{:name \"%s\" :at [%d %d]}}]",
			strings.join(pins[:], " ", context.temp_allocator), tj.x, tj.y, outer, tc.x, tc.y,
		))
		w(&b, tcat(
			"\n  :spice \"X{ref} ", spice, " {TJ} {", outer, "} {value}\" :vacask {:line \"{ref} (", spice, " {TJ} {",
			outer, "}) {value}\"}",
		))
		w(&b, fmt.tprintf("\n  :ref-at [%d %d] :value-at [%d %d]", s.ref.x, s.ref.y, s.value.x, s.value.y))
		w(&b, "\n  :graphics [")
		for g in graphics.items {
			edn_write(&b, g)
			w(&b, " ")
		}
		w(&b, fmt.tprintf(
			"\n             [:rect %d %d %d %d :body] [:line %d %d %d %d] [:line %d %d %d %d] [:text %d %d \"TJ\" " +
			":size 8] [:text %d %d \"%s\" :size 8]]}}",
			bx, s.block[1], s.block[2], by, s.block[2], tj.y, tj.x, tj.y, s.block[2], tc.y, tc.x, tc.y, bx + 3,
			tj.y - 6, bx + 3, tc.y - 6, outer,
		))
		return strings.to_string(b)
	}
	return ""
}
