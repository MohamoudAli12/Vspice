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

// Non-ideal values of the parts, kept as the part's attributes and edited in its dialog: what
// is in series with a pin (resistance, inductance), what is across two pins (resistance,
// capacitance), a core that saturates, a capacitance that falls with its voltage, ratings
// that are checked after each run, and a tolerance. Empty (or 0) means ideal. A part with any
// of them keeps its own element (same name, so .meas and the probes find it), joined to inner
// nodes, with the extra elements around it (nonideal_wrap); only a saturating core and a
// derated capacitor replace the element (nonideal_element).

Nonideal_Role :: enum u8 {
	Series_R, // between pin a and the element
	Series_L,
	Shunt_R, // across the element itself, inside the series ones (a capacitor's leakage)
	Parallel_R, // across the whole part, from pin a to pin b (an inductor's core loss)
	Parallel_C,
	Temp_R, // a resistor's temperature coefficient
	Core_I, // the current at which an inductor's or a transformer's core saturates
	Half_V, // the voltage at which a capacitance has halved
	// from here on: nothing in the netlist of its own (nonideal_active)
	Core_L, // the inductance a saturated core keeps (with Core_I)
	Rating_V, // max |voltage from a to b|
	Rating_I, // max |current into a|
	Rating_P, // max |power|: a to b, with the current into a
	Note, // kept with the part, not simulated (tolerance)
}

Nonideal :: struct {
	key, label, hint: string,
	role:             Nonideal_Role,
	a, b:             string, // the pins it is at; "": the part's first (a) and second (b)
}

NONIDEAL_R := [?]Nonideal {
	{"lser", "Series inductance", "H, e.g. 5n (leads, wirewound)", .Series_L, "", ""},
	{"cpar", "Parallel capacitance", "F, e.g. 0.3p", .Parallel_C, "", ""},
	{"tc", "Temperature coefficient", "ppm/°C from 27 °C, e.g. 100", .Temp_R, "", ""},
	{"pmax", "Power rating", "W, e.g. 250m – checked after a run", .Rating_P, "", ""},
	{"tol", "Tolerance", "%, e.g. 1 – noted, not simulated", .Note, "", ""},
}
NONIDEAL_C := [?]Nonideal {
	{"esr", "ESR", "Ω, e.g. 50m", .Series_R, "", ""},
	{"esl", "ESL", "H, e.g. 2n", .Series_L, "", ""},
	{"rleak", "Leakage resistance", "Ω, e.g. 100Meg", .Shunt_R, "", ""},
	{"vhalf", "Half capacitance at", "V of DC bias, e.g. 10 (ceramic X5R, X7R)", .Half_V, "", ""},
	{"vmax", "Voltage rating", "V, e.g. 50 – checked after a run", .Rating_V, "", ""},
	{"tol", "Tolerance", "%, e.g. 10 – noted, not simulated", .Note, "", ""},
}
NONIDEAL_L := [?]Nonideal {
	{"dcr", "DC resistance", "Ω, e.g. 20m", .Series_R, "", ""},
	{"cpar", "Winding capacitance", "F, e.g. 5p (sets the self-resonance)", .Parallel_C, "", ""},
	{"rpar", "Core loss resistance", "Ω, e.g. 10k", .Parallel_R, "", ""},
	{"isat", "Saturation current", "A, e.g. 3 (inductance down about 30 %)", .Core_I, "", ""},
	{"lsat", "Saturated inductance", "% of the inductance, default 5", .Core_L, "", ""},
	{"imax", "Current rating", "A, e.g. 2 – checked after a run", .Rating_I, "", ""},
	{"tol", "Tolerance", "%, e.g. 20 – noted, not simulated", .Note, "", ""},
}
// sources: one with a voltage has its resistance in series, one with a current across it
NONIDEAL_V := [?]Nonideal {
	{"rser", "Internal resistance", "Ω, e.g. 0.1", .Series_R, "", ""},
	{"imax", "Current rating", "A – checked after a run", .Rating_I, "", ""},
}
NONIDEAL_I := [?]Nonideal {
	{"rpar", "Output resistance", "Ω, e.g. 1Meg", .Parallel_R, "", ""},
	{"vmax", "Compliance voltage", "V – checked after a run", .Rating_V, "", ""},
}
NONIDEAL_SWITCH := [?]Nonideal {
	{"lser", "Series inductance", "H, e.g. 10n", .Series_L, "P", ""},
	{"cpar", "Off capacitance", "F, e.g. 50p", .Parallel_C, "P", "N"},
	{"vmax", "Voltage rating", "V – checked after a run", .Rating_V, "P", "N"},
	{"imax", "Current rating", "A – checked after a run", .Rating_I, "P", ""},
}
// transformers and coupled inductors (the third winding's: of the parts that have one)
NONIDEAL_WINDINGS := [?]Nonideal {
	{"rp", "Primary resistance", "Ω, e.g. 50m", .Series_R, "P1", ""},
	{"rs", "Secondary resistance", "Ω, e.g. 0.2", .Series_R, "S1", ""},
	{"rt", "Third winding resistance", "Ω, e.g. 0.2", .Series_R, "T1", ""},
	{"rcore", "Core loss resistance", "Ω across the primary, e.g. 10k", .Shunt_R, "P1", "P2"},
	{"isat", "Saturation current", "A in the primary (inductance down about 30 %)", .Core_I, "P1", ""},
	{"lsat", "Saturated inductance", "% of the inductance, default 5", .Core_L, "P1", ""},
	{"cp", "Primary capacitance", "F, e.g. 20p", .Parallel_C, "P1", "P2"},
	{"cs", "Secondary capacitance", "F, e.g. 20p", .Parallel_C, "S1", "S2"},
	{"ct", "Third winding capacitance", "F, e.g. 20p", .Parallel_C, "T1", "T2"},
	{"cps", "Interwinding capacitance", "F, primary to secondary, e.g. 10p", .Parallel_C, "P1", "S1"},
	{"imax", "Primary current rating", "A – checked after a run", .Rating_I, "P1", ""},
}
NONIDEAL_TLINE := [?]Nonideal {
	{"rend1", "Resistance at end 1", "Ω: half the conductor's", .Series_R, "P1", ""},
	{"rend2", "Resistance at end 2", "Ω: the other half", .Series_R, "P2", ""},
}
// semiconductors: the package's leads around the model (or the maker's subcircuit), and ratings
NONIDEAL_DIODE := [?]Nonideal {
	{"rser", "Lead resistance", "Ω, e.g. 5m", .Series_R, "A", ""},
	{"lser", "Lead inductance", "H, e.g. 5n", .Series_L, "A", ""},
	{"vmax", "Reverse voltage rating", "V – checked after a run", .Rating_V, "K", "A"},
	{"imax", "Current rating", "A – checked after a run", .Rating_I, "A", ""},
	{"pmax", "Power rating", "W – checked after a run", .Rating_P, "A", "K"},
}
NONIDEAL_BJT := [?]Nonideal {
	{"lc", "Collector inductance", "H, e.g. 3n", .Series_L, "C", ""},
	{"lb", "Base inductance", "H, e.g. 5n", .Series_L, "B", ""},
	{"le", "Emitter inductance", "H, e.g. 5n", .Series_L, "E", ""},
	{"vmax", "VCE rating", "V – checked after a run", .Rating_V, "C", "E"},
	{"imax", "IC rating", "A – checked after a run", .Rating_I, "C", ""},
	{"pmax", "Power rating", "W – checked after a run", .Rating_P, "C", "E"},
}
NONIDEAL_FET := [?]Nonideal {
	{"rg", "Gate resistance", "Ω, e.g. 2", .Series_R, "G", ""},
	{"ld", "Drain inductance", "H, e.g. 3n", .Series_L, "D", ""},
	{"lg", "Gate inductance", "H, e.g. 5n", .Series_L, "G", ""},
	{"ls", "Source inductance", "H, e.g. 5n", .Series_L, "S", ""},
	{"vmax", "VDS rating", "V – checked after a run", .Rating_V, "D", "S"},
	{"vgmax", "VGS rating", "V – checked after a run", .Rating_V, "G", "S"},
	{"imax", "ID rating", "A – checked after a run", .Rating_I, "D", ""},
	{"pmax", "Power rating", "W – checked after a run", .Rating_P, "D", "S"},
}
NONIDEAL_IGBT := [?]Nonideal {
	{"rg", "Gate resistance", "Ω, e.g. 5", .Series_R, "G", ""},
	{"lc", "Collector inductance", "H, e.g. 5n", .Series_L, "C", ""},
	{"lg", "Gate inductance", "H, e.g. 5n", .Series_L, "G", ""},
	{"le", "Emitter inductance", "H, e.g. 5n", .Series_L, "E", ""},
	{"vmax", "VCE rating", "V – checked after a run", .Rating_V, "C", "E"},
	{"vgmax", "VGE rating", "V – checked after a run", .Rating_V, "G", "E"},
	{"imax", "IC rating", "A – checked after a run", .Rating_I, "C", ""},
	{"pmax", "Power rating", "W – checked after a run", .Rating_P, "C", "E"},
}

// The most values a part has (the dialog's fields).
NONIDEAL_MAX :: 16

// The pin's place in the symbol, or -1.
@(private = "file")
pin_at :: proc(sym: ^Symbol, name: string) -> int {
	for p, k in sym.pins do if p.name == name do return k
	return -1
}

@(private = "file")
has_pins :: proc(sym: ^Symbol, names: ..string) -> bool {
	for n in names do if pin_at(sym, n) < 0 do return false
	return true
}

// The places of a value's two pins in the symbol.
@(private = "file")
nonideal_pins :: proc(sym: ^Symbol, p: Nonideal) -> (a, b: int) {
	return pin_at(sym, p.a) if len(p.a) > 0 else 0, pin_at(sym, p.b) if len(p.b) > 0 else 1
}

// The non-ideal values a symbol offers, by its prefix and pins: so the imported symbols of a
// kind have them too. subckt: the part's value is a subcircuit, which has its own (an op-amp's
// offset, a capacitor's ESR); a semiconductor's leads and ratings are still the part's.
nonideal_params :: proc(sym: ^Symbol, subckt := false) -> []Nonideal {
	if sym == nil || sym.kind != .Part do return nil
	prefix := upper(sym.prefix)
	switch {
	case prefix == "D" && len(sym.pins) == 2 && has_pins(sym, "A", "K"): return NONIDEAL_DIODE[:]
	case has_pins(sym, "C", "B", "E"): return NONIDEAL_BJT[:]
	case has_pins(sym, "D", "G", "S"): return NONIDEAL_FET[:]
	case has_pins(sym, "C", "G", "E"): return NONIDEAL_IGBT[:]
	}
	if subckt do return nil
	if len(sym.pins) == 2 {
		switch prefix {
		case "R": if sym.editor == .Text do return NONIDEAL_R[:]
		case "C": if sym.editor == .Text do return NONIDEAL_C[:]
		case "L": if sym.editor == .Text do return NONIDEAL_L[:]
		case "V": if sym.editor == .Source do return NONIDEAL_V[:]
		case "I": if sym.editor == .Source do return NONIDEAL_I[:]
		case "B": return NONIDEAL_I[:] if strings.has_prefix(upper(sym.value), "I") else NONIDEAL_V[:]
		}
		return nil
	}
	switch {
	case (prefix == "S" || prefix == "W") && has_pins(sym, "P", "N"): return NONIDEAL_SWITCH[:]
	case (prefix == "E" || prefix == "H") && has_pins(sym, "P", "N"): return NONIDEAL_V[:]
	case (prefix == "G" || prefix == "F") && has_pins(sym, "P", "N"): return NONIDEAL_I[:]
	case prefix == "T" && has_pins(sym, "P1", "N1", "P2", "N2"): return NONIDEAL_TLINE[:]
	case has_pins(sym, "P1", "P2", "S1", "S2") && len(sym.pins[0].element) > 0:
		out := make([dynamic]Nonideal, context.temp_allocator)
		for p in NONIDEAL_WINDINGS {
			if a, b := nonideal_pins(sym, p); a >= 0 && b >= 0 do append(&out, p)
		}
		return out[:]
	}
	return nil
}

// A non-ideal value of a part, when it is set and not 0.
nonideal_value :: proc(c: ^Comp, key: string) -> (string, bool) {
	v := strings.trim_space(comp_attr(c, key))
	if len(v) == 0 do return "", false
	if x, ok := number_alone(v); ok && x == 0 do return "", false // ("0,05" and "0R05" are not 0)
	return v, true
}

// Whether the part has non-ideal values that change its netlist.
nonideal_active :: proc(c: ^Comp, sym: ^Symbol) -> bool {
	for p in nonideal_params(sym) {
		if p.role >= .Core_L do continue
		if _, ok := nonideal_value(c, p.key); ok do return true
	}
	return false
}

// Whether the part named ref has non-ideal values that change its netlist.
comp_nonideal :: proc(sch: ^Schematic, ref: string) -> bool {
	if sch == nil do return false
	for &c in sch.comps do if strings.equal_fold(c.ref, ref) do return nonideal_active(&c, symbol_find(c.sym))
	return false
}

// What a part's non-ideal values put in the netlist.
Nonideal_Wrap :: struct {
	text:    string, // the elements around the part's own, each line ended
	nodes:   []string, // the nodes the part's own element joins, in the order of its pins
	element: string, // SPICE lines in place of the part's own (nonideal_element); "": its own
	suffix:  string, // what its own element's line ends with (" tc1=…")
	sensed:  bool, // text has the 0 V sources that measure the current at its pins
}

// The elements of a part's non-ideal values (SPICE, or VACASK when vacask). nodes are the
// part's pin nets (for VACASK, after the sense sources the caller puts at its pins); subckt:
// its value is a subcircuit. needs gets the symbols whose VACASK devices it uses.
nonideal_wrap :: proc(
	nl: ^Netlist, c: ^Comp, sym: ^Symbol, nodes: []string, subckt, vacask: bool, needs: ^[dynamic]string = nil,
) -> (w: Nonideal_Wrap) {
	w.nodes = nodes
	set := make([dynamic]Nonideal, context.temp_allocator)
	// something across the pins: the current at a pin is not the element's (a transformer's
	// always from its pins: ngspice gives no winding current in .ac)
	around := len(sym.pins) > 0 && len(sym.pins[0].element) > 0
	for p in nonideal_params(sym, subckt) {
		if p.role >= .Core_L do continue
		if _, ok := nonideal_value(c, p.key); !ok do continue
		append(&set, p)
		#partial switch p.role {
		case .Shunt_R, .Parallel_R, .Parallel_C, .Core_I, .Half_V: around = true
		}
	}
	if len(set) == 0 do return
	b := strings.builder_make(context.temp_allocator)
	lref := sanitize(c.ref)
	two := len(sym.pins) == 2
	outer := slice.clone(nodes, context.temp_allocator)
	// SPICE: 0 V sources that measure the currents at the pins, as on a real part (VACASK has
	// them already, a subcircuit's are the caller's, a V source is its own current)
	if !vacask && !subckt && !calls_subckt(sym) && sym.probe != .None && (around || (two && sym.probe != .Source)) {
		w.sensed = true
		for pd, k in sym.pins {
			if two && k > 0 do break
			sn := own_node(
				nl, fmt.tprintf("n_%s_s", lref) if two else fmt.tprintf("n_%s_%s_s", lref, lower(sanitize(pd.name))),
			)
			fmt.sbprintf(&b, "%s %s %s 0\n", sense_source(c.ref, pd.name), outer[k], sn)
			outer[k] = sn
		}
	}
	elem :: proc(b: ^strings.Builder, kind: u8, ref, key, n1, n2, val: string, vacask: bool, needs: ^[dynamic]string) {
		if vacask {
			model, param, sym := "vspice_r", "r", "res"
			if kind == 'L' do model, param, sym = "vspice_l", "l", "ind"
			if kind == 'C' do model, param, sym = "vspice_c", "c", "cap"
			fmt.sbprintf(
				b, "%c%s_%s (%s %s) %s %s=%s\n", kind + ('a' - 'A'), sanitize(ref), key, n1, n2, model, param,
				vacask_value(val),
			)
			if needs != nil do append(needs, sym)
		} else {
			fmt.sbprintf(b, "%c%s_%s %s %s %s\n", kind, ref, key, n1, n2, val)
		}
	}
	// a field's value as a part of that kind has it ("0R05")
	element_value :: proc(nl: ^Netlist, c: ^Comp, p: Nonideal, kind: u8, vacask: bool) -> string {
		v, _ := nonideal_value(c, p.key)
		x, _, err := passive_value(kind | 0x20, v, vacask)
		if len(err) > 0 do append(&nl.errors, fmt.tprintf("%s, %s: %s", c.ref, in_sentence(p.label), err))
		return x
	}
	// the series chain from each pin to the element
	inner := slice.clone(outer, context.temp_allocator)
	count := make([]int, len(sym.pins), context.temp_allocator)
	for p in set {
		if p.role != .Series_R && p.role != .Series_L do continue
		kind: u8 = 'R' if p.role == .Series_R else 'L'
		v := element_value(nl, c, p, kind, vacask)
		k, _ := nonideal_pins(sym, p)
		count[k] += 1
		nx := own_node(nl, fmt.tprintf("n_%s_%d", lref, count[k]) if two else
			fmt.tprintf("n_%s_%s_%d", lref, lower(sanitize(sym.pins[k].name)), count[k]))
		elem(&b, kind, c.ref, p.key, inner[k], nx, v, vacask, needs)
		inner[k] = nx
	}
	for p in set {
		v, _ := nonideal_value(c, p.key)
		i, j := nonideal_pins(sym, p)
		#partial switch p.role {
		case .Shunt_R:
			elem(&b, 'R', c.ref, p.key, inner[i], inner[j], element_value(nl, c, p, 'R', vacask), vacask, needs)
		case .Parallel_R:
			elem(&b, 'R', c.ref, p.key, outer[i], outer[j], element_value(nl, c, p, 'R', vacask), vacask, needs)
		case .Parallel_C:
			elem(&b, 'C', c.ref, p.key, outer[i], outer[j], element_value(nl, c, p, 'C', vacask), vacask, needs)
		case .Temp_R:
			x, ok := parse_eng(v)
			if !ok do append(&nl.errors, not_a_number(c, p, v))
			else do w.suffix = fmt.tprintf(" tc1=%s", vacask_num(x * 1e-6) if vacask else num(x * 1e-6, 12))
		case .Core_I, .Half_V:
			err: string
			w.element, err = nonideal_element(c, sym, p, v, inner)
			if len(err) > 0 do append(&nl.errors, err)
		}
	}
	w.text, w.nodes = strings.to_string(b), inner
	return
}

@(private = "file")
not_a_number :: proc(c: ^Comp, p: Nonideal, v: string) -> string {
	return fmt.tprintf("%s: the %s \"%s\" is not a number", c.ref, in_sentence(p.label), v)
}

// cosh⁻¹(√(1/0.7)): where tanh's slope is down to 70 %
@(private = "file")
SAT_KNEE :: 0.6151

// The element of a part whose inductance or capacitance is not constant, as SPICE lines (which
// VACASK's netlist translates): charge and flux, not L and C, so that none is gained or lost.
// The flux (or charge), as a function of the current (or voltage) and divided by the L (or C)
// at rest, is the voltage of a node with a capacitor of that L (or C) to ground: the
// capacitor's current is the flux's derivative, the winding's voltage (or the part's current).
//   an inductor or a transformer: flux/L = r·i + (1-r)·I0·tanh(i/I0), L down to r when
//     saturated. i is the windings' current referred to the first; its flux, the coupled part,
//     is in every winding by its turns, the rest (1-k) is each one's leakage inductance.
//   a capacitor: charge/C = V0·atan(v/V0), so that C(v) = C/(1 + (v/V0)²)
@(private = "file")
nonideal_element :: proc(c: ^Comp, sym: ^Symbol, p: Nonideal, v: string, nodes: []string) -> (text, err: string) {
	limit, ok := parse_eng(v)
	if !ok || limit <= 0 {
		return "", fmt.tprintf("%s: the %s \"%s\" is not a number above 0", c.ref, in_sentence(p.label), v)
	}
	b := strings.builder_make(context.temp_allocator)
	lref := sanitize(c.ref)
	derivative :: proc(b: ^strings.Builder, ref, lref, expr: string, at_rest: f64) {
		write_charge_sense(b, tcat(ref, "_x"), tcat("n_", lref, "_x"), tcat("n_", lref, "_dx"), expr, at_rest, 12)
	}
	if p.role == .Half_V {
		x, xok := parse_eng(c.value)
		if !xok || x <= 0 {
			return "", fmt.tprintf(
				"%s: with a \"%s\" the value must be a plain capacitance, not \"%s\"", c.ref, in_sentence(p.label),
				c.value,
			)
		}
		fmt.sbprintf(&b, "F%s_x %s %s V%s_x 1\n", c.ref, nodes[0], nodes[1], c.ref)
		derivative(
			&b, c.ref, lref, fmt.tprintf("%s*atan(V(%s,%s)/%s)", num(limit, 12), nodes[0], nodes[1], num(limit, 12)), x,
		)
		return strings.trim_right_space(strings.to_string(b)), ""
	}
	// the windings: a plain inductor is one
	Winding :: struct {name, a, b: string, l: f64}
	ws := make([dynamic]Winding, context.temp_allocator)
	k := 1.0
	if len(sym.pins[0].element) == 0 {
		append(&ws, Winding{"", nodes[0], nodes[1], 0})
		ws[0].l, ok = parse_eng(c.value)
		if !ok || ws[0].l <= 0 {
			return "", fmt.tprintf(
				"%s: with a %s the value must be a plain inductance, not \"%s\"", c.ref, in_sentence(p.label), c.value,
			)
		}
	} else {
		for f in ([?]string{"kps", "kpt", "kst"}) do if _, has := value_field(c.value, f); has {
			return "", fmt.tprintf(
				"%s: with a %s the windings have one coupling, k= (not %s=)", c.ref, in_sentence(p.label), f,
			)
		}
		pn := phase_nodes(c, sym, nodes)
		for pd, i in sym.pins do for q, j in sym.pins[i + 1:] do if q.element == pd.element {
			name := pd.element[len(pd.element) - 1:]
			field := tcat("L", lower(name))
			t, _ := value_field(c.value, field)
			l, lok := parse_eng(t)
			if !lok || l <= 0 {
				return "", fmt.tprintf(
					"%s: with a %s, %s= must be a plain inductance, not \"%s\"", c.ref, in_sentence(p.label), field, t,
				)
			}
			append(&ws, Winding{tcat("_", name), pn[i], pn[i + 1 + j], l})
		}
		t, _ := value_field(c.value, "k")
		k, ok = parse_eng(t)
		if !ok || k <= 0 || k > 1 {
			return "", fmt.tprintf(
				"%s: with a %s, k= must be a number above 0, up to 1, not \"%s\"", c.ref, in_sentence(p.label), t,
			)
		}
	}
	r := 0.05
	if t, has := nonideal_value(c, "lsat"); has {
		x, xok := parse_eng(strings.trim_space(strings.trim_suffix(t, "%")))
		if !xok || x < 0 || x > 100 {
			return "", fmt.tprintf("%s: the saturated inductance \"%s\" is not a percentage (0 to 100)", c.ref, t)
		}
		r = x / 100
	}
	i_sum := strings.builder_make(context.temp_allocator)
	for w, i in ws {
		turns := math.sqrt(w.l / ws[0].l)
		a := w.a
		if leak := (1 - k) * w.l; leak > 0 {
			nx := fmt.tprintf("n_%s%s_k", lref, lower(w.name))
			fmt.sbprintf(&b, "L%s%s_k %s %s %s\n", c.ref, w.name, a, nx, num(leak, 12))
			a = nx
		}
		nh := fmt.tprintf("n_%s%s_h", lref, lower(w.name))
		fmt.sbprintf(&b, "V%s%s_i %s %s 0\n", c.ref, w.name, a, nh)
		fmt.sbprintf(&b, "H%s%s_x %s %s V%s_x %s\n", c.ref, w.name, nh, w.b, c.ref, num(turns, 12))
		if i > 0 do strings.write_byte(&i_sum, '+')
		fmt.sbprintf(&i_sum, "%s*I(V%s%s_i)", num(turns, 12), c.ref, w.name)
	}
	i0 := num(limit / SAT_KNEE, 12)
	im := strings.to_string(i_sum)
	derivative(
		&b, c.ref, lref, fmt.tprintf("%s*(%s)+%s*%s*tanh((%s)/%s)", num(r, 12), im, num(1 - r, 12), i0, im, i0),
		k * ws[0].l,
	)
	return strings.trim_right_space(strings.to_string(b)), ""
}

// A rating of a part, and what the run is measured by for it.
@(private = "file")
Rating_Check :: struct {
	ref, label, expr, unit, what: string,
	limit:                        f64,
}

// The ratings the parts are checked against (warn: a rating that is not a number is a warning).
@(private = "file")
rating_checks :: proc(r: ^Run, sch: ^Schematic, warn: bool) -> []Rating_Check {
	checks := make([dynamic]Rating_Check, context.temp_allocator)
	ni := nets_build(sch, S.net_prefix)
	for &c, ci in sch.comps {
		sym := symbol_find(c.sym)
		params := nonideal_params(sym)
		if len(params) == 0 || ci >= len(ni.pin_net) do continue
		for p in params {
			if p.role != .Rating_V && p.role != .Rating_I && p.role != .Rating_P do continue
			v, ok := nonideal_value(&c, p.key)
			if !ok do continue
			limit, lok := parse_eng(v)
			if !lok {
				if warn do append(&r.warnings, strings.clone(not_a_number(&c, p, v)))
				continue
			}
			pa, pb := nonideal_pins(sym, p)
			volts := fmt.tprintf("V(%s,%s)", ni.names[ni.pin_net[ci][pa]], ni.names[ni.pin_net[ci][pb]])
			amps := comp_current_expr(&c, sym, pa)
			ck := Rating_Check{ref = c.ref, label = in_sentence(p.label), limit = abs(limit)}
			#partial switch p.role {
			case .Rating_V: ck.expr, ck.unit, ck.what = volts, "V", "across it"
			case .Rating_I: ck.expr, ck.unit, ck.what = amps, "A", "through it"
			case .Rating_P: ck.expr, ck.unit, ck.what = tcat(volts, "*", amps), "W", "in it"
			}
			append(&checks, ck)
		}
	}
	return checks[:]
}

// The values of the vectors of every check: one pass over each raw file. False when some are not
// read (yet: raw_busy).
ratings_load :: proc(r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) -> bool {
	if len(r.plots) == 0 do return true
	checks := rating_checks(r, sch, false)
	if len(checks) == 0 do return true
	exprs := make([]string, len(checks), context.temp_allocator)
	for ck, i in checks do exprs[i] = ck.expr
	all := true
	for &pl in r.plots {
		k := plot_kind(&pl)
		if (k == "tran" || k == "dc" || k == "op") && !plot_load_for(&pl, exprs, sch, sim, r.base) do all = false
	}
	return all
}

// Compares the parts' ratings with the run's results (transient, DC sweep, operating
// point) and adds a warning for each one exceeded.
ratings_check :: proc(r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) {
	if len(r.plots) == 0 do return
	checks := rating_checks(r, sch, true)
	if len(checks) == 0 do return
	ratings_load(r, sch, sim)
	for ck in checks {
		worst, at, plot_name := 0.0, 0.0, ""
		for &pl in r.plots {
			k := plot_kind(&pl)
			if k != "tran" && k != "dc" && k != "op" do continue
			res := expr_eval(ck.expr, &pl, sch, sim, r.base)
			defer {delete(res.re); delete(res.im); delete(res.unit); delete(res.err)}
			if len(res.err) > 0 do continue
			for y, i in res.re do if abs(y) > worst {
				worst = abs(y)
				x := plot_scale(&pl)
				at = x[i] if k != "op" && i < len(x) else math.nan_f64()
				plot_name = pl.name
			}
		}
		if worst <= ck.limit do continue
		where_ := "" if math.is_nan(at) else
			fmt.tprintf(" at %s", fmt_eng(at, "s" if strings.contains(lower(plot_name), "transient") else "", 4))
		append(&r.warnings, strings.clone(
			fmt.tprintf(
				"%s: %s %s%s (%s), above its %s of %s", ck.ref, fmt_eng(worst, ck.unit, 4), ck.what, where_, plot_name,
				ck.label, fmt_eng(ck.limit, ck.unit, 4),
			),
		))
	}
}
