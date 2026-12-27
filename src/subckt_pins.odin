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

// Subcircuits as part models: a part whose value names a .subckt becomes an X instance,
// its pins matched to the subcircuit's ports by name (from "* TERMINALS: D G S" comments, the
// port names, or the device the subcircuit holds) or else in the order of the symbol's own
// netlist line.

// Fills ports, pins (terminal names) and dev of a subcircuit entry. lines[i] is its .subckt line.
subckt_info :: proc(e: ^Lib_Entry, lines: []string, i: int) {
	head := card_words(
		card_joined(lines[i:card_end(lines, i, proc(l: string) -> string {return strings.trim_space(l)})]),
	)
	head = head[min(2, len(head)):]
	ports := make([]string, len(head))
	for t, k in head do ports[k] = strings.clone(t)
	e.ports = ports
	// terminal names from a comment: "* TERMINALS : D G S", "* pins: anode cathode",
	// "*Pin order: Drain=10, Gate=50", "*PIN_ORDER" over lines of "* 1=E1  6=C1", "*PINS C B E",
	// or a bare "*  C B E" of terminal names
	from := max(0, i - 12)
	body := split_lines(e.text)
	comments := make([dynamic]string, context.temp_allocator)
	append(&comments, ..lines[from:i])
	append(&comments, ..body)
	e.pins = e.ports
	is_comment :: proc(l: string) -> bool {
		t := strings.trim_space(l)
		return len(t) >= 2 && (t[0] == '*' || t[0] == ';')
	}
	tokens_of :: proc(s: string) -> []string {
		r, _ := strings.replace_all(s, ",", " ", context.temp_allocator)
		out := make([dynamic]string, context.temp_allocator)
		for x in strings.fields(r, context.temp_allocator) {
			y := strings.trim_right(x, ".;")
			if len(y) > 0 do append(&out, y)
		}
		return out[:]
	}
	all_pairs :: proc(toks: []string) -> bool {
		if len(toks) == 0 do return false
		for x in toks do if eq := strings.index_byte(x, '='); eq <= 0 || eq == len(x) - 1 do return false
		return true
	}
	ROLES :: []string{"d", "g", "s", "c", "b", "e", "a", "k", "bulk"}
	pins_loop: for l, li in comments {
		if !is_comment(l) do continue
		w := strings.trim_left(strings.trim_space(l), "*; \t")
		low := lower(w)
		rest := ""
		keyed := false
		// "PINOUT ORDER -IN +IN VCC VEE OUT" (LMH6642), before "pin" takes "OUT ORDER" for names
		for kw in ([]string{
			"pinout order", "pinout", "pin_order", "pin order", "pins", "pin", "terminals", "terminal", "nodes", "node",
		}) {
			if k := strings.index(low, kw); k >= 0 {
				// "PINS - D G S", but "PINOUT ORDER -IN +IN …" keeps its "-IN"
				rest = strings.trim_left(w[k + len(kw):], " \t:")
				if strings.has_prefix(rest, "- ") || strings.has_prefix(rest, "-\t") || rest == "-" {
					rest = strings.trim_left(rest[1:], " \t")
				}
				keyed = true
				break
			}
		}
		toks := make([dynamic]string, context.temp_allocator)
		append(&toks, ..tokens_of(rest if keyed else w))
		if keyed && (len(toks) == 0 || all_pairs(toks[:])) {
			// the pairs may go on over the next comment lines
			for m := li + 1; m < len(comments) && is_comment(comments[m]); m += 1 {
				more := tokens_of(strings.trim_left(strings.trim_space(comments[m]), "*; \t"))
				if !all_pairs(more) do break
				append(&toks, ..more)
			}
		}
		// "Drain=10" or "1=E1": one side is a port, the other its name
		if all_pairs(toks[:]) && len(toks) == len(ports) {
			names := make([]string, len(ports))
			ok := true
			for x in toks {
				eq := strings.index_byte(x, '=')
				a, b := x[:eq], x[eq + 1:]
				k, nm := -1, ""
				for p, j in ports {
					if strings.equal_fold(p, b) {k, nm = j, a}
					else if strings.equal_fold(p, a) {k, nm = j, b}
				}
				if k < 0 || len(names[k]) > 0 {ok = false; break}
				names[k] = strings.clone(nm)
			}
			if ok {
				e.pins = names
				break pins_loop
			}
			for n in names do delete(n)
			delete(names)
			continue
		}
		if len(toks) != len(ports) || len(toks) == 0 do continue
		// the port names again ("* PINOUT 3 2 7 4 6" over ".SUBCKT OPA227 3 2 7 4 6"): nothing new
		same := true
		for x, j in toks do if !strings.equal_fold(x, ports[j]) do same = false
		if same do continue
		if !keyed {
			// a bare comment: only terminal names ("*              C B E")
			for x in toks {
				known := false
				for r in ROLES do if pin_role(strings.trim_right(x, "0123456789")) == r do known = true
				if !known do continue pins_loop
			}
		}
		names := make([]string, len(toks))
		for x, j in toks do names[j] = strings.clone(x)
		e.pins = names
		break
	}
	// the comments right over its .subckt line (up to the previous element or .ends)
	over, top := i, max(0, i - 30)
	for over > top {
		t := strings.trim_space(lines[over - 1])
		if len(t) > 0 && t[0] != '*' do break
		over -= 1
	}
	// a comparator has an op-amp's five ports ("*LMV331 Low Voltage General Purpose Comparator")
	e.comparator = says_comparator(lines[over:i]) || says_comparator(body)
	// an op-amp macro with numbered ports (PSpice's: In+ In- V+ V- Out): from the comment over it
	// and its circuit, not from the numbers
	if len(ports) == 5 && pins_are_ports(e) {
		// PSpice's order only where nothing over it speaks of its pins: a comment Vspice could not
		// read ("-IN +IN …") may give another order, and the circuit shows which ports are the
		// inputs but not which one inverts
		order, found := opamp_comment_roles(lines[over:i])
		// (a comparator's only from its comment)
		guess := !found && !mentions_pins(lines[over:i]) && !e.comparator
		if guess do order = {"inp", "inn", "vp", "vn", "out"}
		if found || guess {
			if r := opamp_port_roles(e, order); r != nil do e.pins = r
		}
	}
	subckt_finish(e, nil)
}

// The subcircuit's device, and for a transistor with numbered ports their names from its
// circuit. file_models: the types of the .model cards of the same file (a subcircuit may use
// one defined outside it); nil for none.
subckt_finish :: proc(e: ^Lib_Entry, file_models: map[string]string) {
	if len(e.dev) == 0 {
		delete(e.dev)
		e.dev = strings.clone(subckt_device(e.text, file_models))
	}
	if (e.dev == "NPN" || e.dev == "PNP") && pins_are_ports(e) {
		if len(e.ports) == 3 {
			if r := bjt_port_roles(e); r != nil {e.pins = r; return}
		}
		if r := bjt_port_names(e); r != nil do e.pins = r
	}
	if (e.dev == "NJF" || e.dev == "PJF") && len(e.ports) == 3 && pins_are_ports(e) {
		if r := bjt_port_roles(e, 'j', {"D", "G", "S"}); r != nil {e.pins = r; return}
	}
	if e.dev == "D" && len(e.ports) == 2 && pins_are_ports(e) {
		if r := diode_port_roles(e); r != nil do e.pins = r
	}
	// "PIN_ORDER C A" on a diode: C is the cathode, not a collector
	if e.dev == "D" && len(e.pins) == 2 {
		r0, r1 := pin_role(e.pins[0]), pin_role(e.pins[1])
		if (r0 == "c" && r1 == "a") || (r0 == "a" && r1 == "c") {
			out := make([]string, 2)
			for p, k in e.pins do out[k] = strings.clone("K" if pin_role(p) == "c" else p)
			if !pins_are_ports(e) {
				for p in e.pins do delete(p)
				delete(e.pins)
			}
			e.pins = out
		}
	}
}

// A and K for a two-port diode subcircuit with numbered ports: from the first diode that sits
// across the two ports (directly or through a series R or L). nil when none does (a
// bidirectional TVS: two diodes back to back).
@(private = "file")
diode_port_roles :: proc(e: ^Lib_Entry) -> []string {
	lines := spice_lines(e.text)
	for joined in ([]bool{false, true}) {
		g := node_groups_make()
		if joined {
			// series leads (L) first, then resistors; never one that would join the two ports
			node_groups_join_series(&g, lines, "l", e.ports[0], e.ports[1])
			node_groups_join_series(&g, lines, "r", e.ports[0], e.ports[1])
		}
		p0, p1 := node_group(&g, e.ports[0]), node_group(&g, e.ports[1])
		if p0 == p1 do continue
		for l, n in lines {
			if n == 0 || (l[0] | 0x20) != 'd' do continue
			f := strings.fields(l, context.temp_allocator)
			if len(f) < 3 do continue
			a, k := node_group(&g, f[1]), node_group(&g, f[2])
			out := make([]string, 2)
			if a == p0 && k == p1 {out[0], out[1] = strings.clone("A"), strings.clone("K"); return out}
			if a == p1 && k == p0 {out[0], out[1] = strings.clone("K"), strings.clone("A"); return out}
			delete(out)
		}
	}
	return nil
}

// The terminal names of a transistor subcircuit's three ports, from the transistor terminals
// each one reaches (directly or through a resistor or inductor in series): in a Darlington
// the collector port meets only collectors, the base port the first base, the emitter port
// an emitter. nil when that does not give one of C, B, E to each port. letter and names: a
// JFET's J lines and D, G, S (INA826's "JPF 1 2 3").
@(private = "file")
bjt_port_roles :: proc(e: ^Lib_Entry, letter: u8 = 'q', names_of: [3]string = {"C", "B", "E"}) -> []string {
	lines := spice_lines(e.text)
	for joined in ([]bool{false, true}) {
		g := node_groups_make()
		if joined do node_groups_join_series(&g, lines, "rl")
		seen := make([]u8, 3, context.temp_allocator) // bit 1 c, 2 b, 4 e
		for l, n in lines {
			if n == 0 || (l[0] | 0x20) != letter do continue
			f := strings.fields(l, context.temp_allocator)
			if len(f) < 4 do continue
			for t, k in ([]u8{1, 2, 4}) {
				net := node_group(&g, f[1 + k])
				for p, j in e.ports do if node_group(&g, p) == net do seen[j] |= t
			}
		}
		names := [3]string{}
		used: u8 = 0
		ok := true
		for x, j in seen {
			switch x {
			case 1: names[j] = names_of[0]
			case 2: names[j] = names_of[1]
			case 4: names[j] = names_of[2]
			case: ok = false
			}
			if !ok do break
			if used & x != 0 {ok = false; break}
			used |= x
		}
		if ok && used == 7 {
			out := make([]string, 3)
			for nm, j in names do out[j] = strings.clone(nm)
			return out
		}
	}
	return nil
}

// Port names of a subcircuit of several transistors (a dual BJT, "1 2 3 4 5 6"): each port
// meets one terminal of one transistor (directly or through a series R or L), named by the
// terminal and the transistor's number in the subcircuit: E1 B1 C2 …
@(private = "file")
bjt_port_names :: proc(e: ^Lib_Entry) -> []string {
	lines := spice_lines(e.text)
	for joined in ([]bool{false, true}) {
		g := node_groups_make()
		if joined do node_groups_join_series(&g, lines, "rl")
		names := make([]string, len(e.ports), context.temp_allocator)
		hits := make([]int, len(e.ports), context.temp_allocator)
		q := 0
		for l, n in lines {
			if n == 0 || (l[0] | 0x20) != 'q' do continue
			f := strings.fields(l, context.temp_allocator)
			if len(f) < 4 do continue
			q += 1
			for t, k in ([]string{"C", "B", "E"}) {
				net := node_group(&g, f[1 + k])
				for p, j in e.ports do if node_group(&g, p) == net {
					hits[j] += 1
					names[j] = fmt.tprintf("%s%d", t, q)
				}
			}
		}
		ok := q > 1
		for h in hits do if h != 1 do ok = false
		if ok {
			out := make([]string, len(names))
			for nm, j in names do out[j] = strings.clone(nm)
			return out
		}
	}
	return nil
}

// What a subcircuit is made of, to tell a transistor model from a circuit of transistors.
Subckt_Shape :: struct {
	transistors: int, // M, Q and J lines
	calls:       int, // X lines
	pairs:       []Input_Pair, // temporary
}

// An amplifier's input stage: two transistors of a kind whose sources (emitters) meet at an
// inner node, directly or through a resistor each of about the same value (a G source across
// its own nodes is one), each with its own gate (base) and drain (collector). Transistors in
// parallel (a MOSFET model's) are none.
Input_Pair :: struct {
	names:         [2]string, // the transistors' lines' names (J1 J2)
	gates, drains: [2]string,
	tail:          string,
}

// The nodes of an element line, lower case: a controlled source's output nodes only (what it
// senses is no connection), a subcircuit call's nodes before its subcircuit's name; nil for a
// line that is no element.
element_nodes :: proc(l: string) -> []string {
	if len(l) == 0 do return nil
	f := strings.fields(pspice_paren_nodes(l), context.temp_allocator)
	n := 0
	switch l[0] | 0x20 {
	case 'r', 'c', 'l', 'd', 'v', 'i', 'e', 'f', 'g', 'h', 'b', 'w': n = 2
	case 'q', 'j': n = 3
	case 'm', 's', 't': n = 4
	case 'x': n = len(card_words(l)) - 2 // the last one before the parameters is the subcircuit
	case: return nil
	}
	n = min(n, len(f) - 1)
	out := make([]string, max(n, 0), context.temp_allocator)
	for k in 0 ..< n do out[k] = lower(f[1 + k])
	return out
}

subckt_shape :: proc(e: ^Lib_Entry) -> (sh: Subckt_Shape) {
	Leg :: struct {
		name:        string,
		kind:        u8,
		drain, gate: string,
		tail:        string, // where the source meets the other's
		r:           f64, // through a resistor of this value; 0: directly
	}
	Res :: struct {a, b: string, r: f64}
	lines := spice_lines(e.text)
	res := make([dynamic]Res, context.temp_allocator)
	for l, i in lines {
		if i == 0 || len(l) == 0 do continue
		// "GRE1 13 10 (13,10) 6.82E-4": a G source across its own nodes is a resistor (1/g)
		w := strings.fields(pspice_paren_nodes(l), context.temp_allocator)
		switch l[0] {
		case 'M', 'm', 'Q', 'q', 'J', 'j': sh.transistors += 1
		case 'X', 'x': sh.calls += 1
		case 'R', 'r':
			if len(w) >= 4 do if v, ok := parse_eng(w[3]); ok && v > 0 do append(&res, Res{lower(w[1]), lower(w[2]), v})
		case 'G', 'g':
			if len(w) < 6 do continue
			a, b, c, d := lower(w[1]), lower(w[2]), lower(w[3]), lower(w[4])
			if !(a == c && b == d) && !(a == d && b == c) do continue
			if g, ok := parse_eng(w[5]); ok && g != 0 do append(&res, Res{a, b, 1 / abs(g)})
		}
	}
	legs := make([dynamic]Leg, context.temp_allocator)
	for l, i in lines {
		if i == 0 || len(l) == 0 do continue
		switch l[0] {
		case 'M', 'm', 'Q', 'q', 'J', 'j':
		case: continue
		}
		w := strings.fields(l, context.temp_allocator)
		if len(w) < 4 do continue
		k, t := l[0] | 0x20, lower(w[3])
		append(&legs, Leg{w[0], k, lower(w[1]), lower(w[2]), t, 0})
		for r in res {
			if r.a == t do append(&legs, Leg{w[0], k, lower(w[1]), lower(w[2]), r.b, r.r})
			if r.b == t do append(&legs, Leg{w[0], k, lower(w[1]), lower(w[2]), r.a, r.r})
		}
	}
	inner :: proc(e: ^Lib_Entry, n: string) -> bool {
		if n == "0" || n == "gnd" do return false
		for p in e.ports do if lower(p) == n do return false
		return true
	}
	pairs := make([dynamic]Input_Pair, context.temp_allocator)
	for a, i in legs do for b in legs[i + 1:] {
		if a.name == b.name || a.kind != b.kind || a.tail != b.tail || a.drain == b.drain || a.gate == b.gate ||
				!inner(e, a.tail) {
			continue
		}
		// both direct, or through resistors within a factor of 2 (unequal ones model an offset)
		if (a.r == 0) != (b.r == 0) || (a.r > 0 && max(a.r, b.r) > 2 * min(a.r, b.r)) do continue
		append(&pairs, Input_Pair{{a.name, b.name}, {a.gate, b.gate}, {a.drain, b.drain}, a.tail})
	}
	sh.pairs = pairs[:]
	return
}

// What the comment over a subcircuit says its five ports are, as PSpice's op-amp macros write
// it ("* CONNECTIONS: NON-INVERTING INPUT" and under it "| INVERTING INPUT", "| | POSITIVE POWER
// SUPPLY" …, one line a port in port order): inp inn vp vn out. found false when there is no such
// comment.
@(private = "file")
opamp_comment_roles :: proc(comments: []string) -> (roles: [5]string, found: bool) {
	n := 0
	in_block := false
	for l in comments {
		t := strings.trim_space(l)
		if len(t) == 0 || t[0] != '*' {
			if in_block do break
			continue
		}
		low := lower(strings.trim_left(t, "*; \t|"))
		if strings.has_prefix(low, "connections") {
			in_block, n = true, 0
			low = strings.trim_left(low[len("connections"):], ": \t")
		}
		if !in_block do continue
		// the line of bars under the names ends it ("*  | | | | |")
		low = strings.trim(low, " \t|")
		if len(low) == 0 {
			if n > 0 do break
			continue
		}
		role := ""
		switch {
		case strings.contains(low, "non-inverting") || strings.contains(low, "noninverting") ||
			strings.contains(low, "non inverting"):
			role = "inp"
		case strings.contains(low, "inverting"): role = "inn"
		case strings.contains(low, "positive") && strings.contains(low, "supply"): role = "vp"
		case strings.contains(low, "negative") && strings.contains(low, "supply"): role = "vn"
		case low == "output" || low == "out" || low == "voltage out" || low == "open collector output": role = "out"
		case: return {}, false // a port of something else (a shutdown, a reference)
		}
		if n == 5 do return {}, false
		roles[n] = role
		n += 1
	}
	if n != 5 do return {}, false
	seen := map[string]bool{}
	seen.allocator = context.temp_allocator
	for r in roles {
		if seen[r] do return {}, false
		seen[r] = true
	}
	return roles, true
}

// Whether comment lines speak of pins or inputs ("PINOUT", "-IN", "INVERTING INPUT").
@(private = "file")
mentions_pins :: proc(lines: []string) -> bool {
	for l in lines {
		t := strings.trim_space(l)
		if len(t) == 0 || t[0] != '*' do continue
		low := lower(t)
		for w in ([]string{
			"pinout", "pin order", "pin_order", "pins:", "connections", "inverting", "input", "in+", "+in", "in-",
			"-in",
		}) {
			if strings.contains(low, w) do return true
		}
	}
	return false
}

// Whether comment lines call it a comparator, or speak of what only a comparator has: an open
// collector (drain) output, a propagation delay (tpd), hysteresis (Vhys). The comments are read
// as one text ("… AND OPEN\n* DRAIN OFF OUTPUT LEAKAGE"), in words.
@(private = "file")
says_comparator :: proc(lines: []string) -> bool {
	b := strings.builder_make(context.temp_allocator)
	for l in lines {
		t := strings.trim_space(l)
		if len(t) == 0 do continue
		if t[0] != '*' {
			k := strings.index_byte(t, ';') // a comment after an element
			if k < 0 do continue
			t = t[k + 1:]
		}
		for c in lower(t) {
			strings.write_rune(&b, c if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') else ' ')
		}
		strings.write_byte(&b, ' ')
	}
	words := strings.fields(strings.to_string(b), context.temp_allocator)
	for w, k in words {
		switch w {
		case "comparator", "comparators", "tpd", "vhys", "hysteresis": return true
		case "open":
			if k + 1 < len(words) && (words[k + 1] == "collector" || words[k + 1] == "drain") do return true
		case "propagation":
			if k + 1 < len(words) && words[k + 1] == "delay" do return true
		}
	}
	return false
}

// The op-amp roles of a subcircuit's five numbered ports (".SUBCKT TL071 1 2 3 4 5"), in the
// order its comment gives or else PSpice's (In+ In- V+ V- Out), when its circuit shows them: an
// input pair whose two inputs are reached one each from the two input ports; the pair's tail or
// loads reached from both supplies (and from neither input); the output reached from none of
// that, and connected. "Reached": the same node or one element between (the pair's own
// transistors aside). nil otherwise: numbered ports alone say nothing.
@(private = "file")
opamp_port_roles :: proc(e: ^Lib_Entry, order: [5]string) -> []string {
	if len(e.ports) != 5 do return nil
	at: [5]string // by role: the port node
	for r, k in order {
		j := -1
		switch r {
		case "inp": j = 0
		case "inn": j = 1
		case "vp": j = 2
		case "vn": j = 3
		case "out": j = 4
		}
		if j < 0 do return nil
		at[j] = lower(e.ports[k])
	}
	sh := subckt_shape(e)
	lines := spice_lines(e.text)
	// a voltage source in series is a wire with an offset (TLE2071's loads reach V- through
	// "VAD 60 4 -.6"): its two nodes one, unless that would join two ports
	g := node_groups_make()
	for l, i in lines {
		if i == 0 || (l[0] | 0x20) != 'v' do continue
		ns := element_nodes(l)
		if len(ns) != 2 do continue
		a, b := node_group(&g, ns[0]), node_group(&g, ns[1])
		pa, pb := false, false
		for p in e.ports {
			q := node_group(&g, p)
			pa ||= q == a
			pb ||= q == b
		}
		if a != b && !(pa && pb) do g.parent[a] = b
	}
	for &x in at do x = node_group(&g, x)
	for pr in sh.pairs {
		// groups one element apart, the pair's transistors aside
		near := make(map[string]map[string]bool, 64, context.temp_allocator)
		link :: proc(near: ^map[string]map[string]bool, a, b: string) {
			if a not_in near do near[a] = make(map[string]bool, 8, context.temp_allocator)
			(&near[a])[b] = true
		}
		used := make(map[string]bool, 64, context.temp_allocator)
		for l, i in lines {
			if i == 0 do continue
			f := strings.fields(l, context.temp_allocator)
			if len(f) == 0 || f[0] == pr.names[0] || f[0] == pr.names[1] do continue
			ns := element_nodes(l)
			for &n in ns do n = node_group(&g, n)
			for a in ns {
				used[a] = true
				for b in ns do if a != b do link(&near, a, b)
			}
		}
		reach :: proc(
			near: map[string]map[string]bool, a, b: string,
		) -> bool {return a == b || (a in near && near[a][b])}
		pr := pr
		for &x in pr.gates do x = node_group(&g, x)
		for &x in pr.drains do x = node_group(&g, x)
		pr.tail = node_group(&g, pr.tail)
		// the inputs: one gate each
		ins := (reach(near, at[0], pr.gates[0]) && reach(near, at[1], pr.gates[1])) ||
			(reach(near, at[0], pr.gates[1]) && reach(near, at[1], pr.gates[0]))
		if !ins do continue
		stage := [3]string{pr.tail, pr.drains[0], pr.drains[1]}
		touches :: proc(near: map[string]map[string]bool, port: string, stage: [3]string) -> bool {
			for s in stage do if reach(near, port, s) do return true
			return false
		}
		if !touches(near, at[2], stage) || !touches(near, at[3], stage) do continue
		if touches(near, at[0], stage) || touches(near, at[1], stage) do continue
		if touches(near, at[4], stage) || reach(near, at[4], pr.gates[0]) || reach(near, at[4], pr.gates[1]) ||
				!used[at[4]] {
			continue
		}
		names := [5]string{"In+", "In-", "V+", "V-", "Out"}
		out := make([]string, 5)
		for r, k in order {
			for x, j in ([5]string{"inp", "inn", "vp", "vn", "out"}) do if x == r do out[k] = strings.clone(names[j])
		}
		return out
	}
	return nil
}

// Nodes of a subcircuit joined into groups (union-find over node names, any case): the nodes
// that series elements connect count as one.
@(private = "file")
Node_Groups :: struct {
	parent: map[string]string,
}

@(private = "file")
node_groups_make :: proc() -> Node_Groups {return {parent = make(map[string]string, 16, context.temp_allocator)}}

// The group a node belongs to (its root name).
@(private = "file")
node_group :: proc(g: ^Node_Groups, node: string) -> string {
	r := lower(node)
	for {
		p, ok := g.parent[r]
		if !ok || p == r do return r
		r = p
	}
}

// Joins the two nodes of every element whose letter is in letters ("rl": resistors and
// inductors), except one that would join apart_a and apart_b.
@(private = "file")
node_groups_join_series :: proc(g: ^Node_Groups, lines: []string, letters: string, apart_a := "", apart_b := "") {
	for l, n in lines {
		if n == 0 || strings.index_byte(letters, l[0] | 0x20) < 0 do continue
		f := strings.fields(l, context.temp_allocator)
		if len(f) < 3 do continue
		a, b := node_group(g, f[1]), node_group(g, f[2])
		if len(apart_a) > 0 {
			q0, q1 := node_group(g, apart_a), node_group(g, apart_b)
			if (a == q0 && b == q1) || (a == q1 && b == q0) do continue
		}
		if a != b do g.parent[a] = b
	}
}

// The main device of a subcircuit (NMOS, PMOS, NPN, PNP, NJF, PJF, D) from its first
// transistor and the model that transistor uses (or the source a datasheet's transistor is made of);
// "" when there is none.
@(private = "file")
subckt_device :: proc(text: string, file_models: map[string]string) -> string {
	types := make(map[string]string, 8, context.temp_allocator)
	lines := spice_lines(text)
	for l in lines {
		low := lower(l)
		if !strings.has_prefix(low, ".model") do continue
		f := strings.fields(replace_parens(l), context.temp_allocator)
		if len(f) < 3 do continue
		t := upper(f[2])
		if t == "VDMOS" do t = "PMOS" if strings.contains(low, "pchan") else "NMOS"
		types[lower(f[1])] = t
	}
	diode := false
	for l, n in lines {
		if n == 0 || len(l) == 0 do continue
		switch l[0] {
		case 'M', 'm', 'Q', 'q', 'J', 'j':
			f := strings.fields(replace_parens(l), context.temp_allocator)
			// the model after the nodes (J d g s, Q c b e [sub], M d g s b): a node named D is no
			// model D of the library (JFE2325's "J_J1 D G S NJFE2325")
			first := 5 if l[0] | 0x20 == 'm' else 4
			if len(f) <= first do continue
			for x in f[first:] {
				if t, ok := types[lower(x)]; ok do return t
				if t, ok := file_models[lower(x)]; ok do return t
				if e := lib_find_index(x); e != nil && !e.subckt do return e.model_type
			}
		case 'D', 'd':
			diode = true
		case 'B', 'b':
			// a transistor of fet_channel.odin or bjt_model.odin
			for type in ([]proc(l: string) -> string{channel_type, bjt_type}) do if t := type(l); len(t) > 0 do return t
		}
	}
	return "D" if diode else ""
}

// The role of a pin or terminal name: "drain" and "D" are both "d" …
pin_role :: proc(s: string) -> string {
	l := lower(strings.trim_space(s))
	switch l {
	case "drain": return "d"
	case "gate": return "g"
	case "source": return "s"
	case "bulk", "body", "sub", "substrate": return "bulk"
	case "collector", "col": return "c"
	case "base": return "b"
	case "emitter", "emit", "emtr": return "e"
	case "anode", "+": return "a"
	case "cathode", "-": return "k"
	}
	return l
}

// What an op-amp terminal name means: "inp" (non-inverting input), "inn", "out", "vp"
// (positive supply), "vn", or "" (none of them). IN+, +IN, NONINV, V+, VCC, VS- …
opamp_port :: proc(name: string) -> string {
	switch sanitize(strings.trim_space(name)) {
	// "+" and "-" (OPA350's "+ - V+ V- OUT"), "+V" and "-V" (OPA227's "PINOUT ORDER +IN -IN +V -V OUT")
	case "inp", "pin", "in_p", "ip", "vinp", "pvin", "nonin", "noninv", "non_inv", "ninv", "inplus", "in_plus", "plus",
		"p":
		return "inp"
	case "inn", "nin", "in_n", "im", "vinn", "nvin", "inv", "inm", "inminus", "in_minus", "minus", "n": return "inn"
	case "out", "vout", "vo", "o", "output", "op_out", "outa": return "out"
	case "vp", "vcc", "vdd", "vsp", "pvs", "vpos", "v_p", "vplus", "vs_p", "pvcc", "vccp", "vs", "pv": return "vp"
	case "vn", "vee", "vss", "vsn", "nvs", "vneg", "v_n", "vminus", "vs_n", "nvcc", "gnd", "nv": return "vn"
	}
	return ""
}

// Symbol pin indices in the order they first appear in the symbol's SPICE line.
template_pins :: proc(sym: ^Symbol) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	t := sym.spice
	for i := 0; i < len(t); i += 1 {
		if t[i] != '{' do continue
		j := strings.index_byte(t[i:], '}')
		if j < 0 do break
		key := t[i + 1:i + j]
		for p, k in sym.pins do if p.name == key {
			seen := false
			for x in out do if x == k do seen = true
			if !seen do append(&out, k)
		}
		i += j
	}
	return out[:]
}

// For every port of the subcircuit, the symbol pin connected to it.
subckt_pin_map :: proc(e: ^Lib_Entry, sym: ^Symbol, c: ^Comp) -> (order: []int, err: string) {
	n := len(e.ports)
	order = make([]int, n, context.temp_allocator)
	names := e.pins
	explicit := comp_attr(c, "pinmap")
	if entry_is_sheet(e) && len(explicit) == 0 do return sheet_pin_map(e, sym)
	if len(explicit) > 0 {
		names = strings.fields(explicit, context.temp_allocator)
		if len(names) != n {
			return nil, fmt.tprintf(
				"the pinmap attribute must name %d pins (one per port of %s: %s)", n, e.name,
				strings.join(e.ports, " ", context.temp_allocator),
			)
		}
	}
	has_role :: proc(sym: ^Symbol, r: string) -> bool {
		for p in sym.pins do if pin_role(p.name) == r do return true
		return false
	}
	ok := true
	used := make([]bool, len(sym.pins), context.temp_allocator)
	for t, i in names {
		r := pin_role(t)
		k := -1
		// a pin not taken yet: a name given to two ports ("* 5=C1  6=C1" on a dual transistor)
		// has a pin each, the second named c1_6 (its place in the port list) by auto_symbol
		for p, j in sym.pins do if !used[j] && pin_role(p.name) == r {k = j; break}
		if k < 0 {
			for p, j in sym.pins {
				if !used[j] && strings.equal_fold(p.name, fmt.tprintf("%s_%d", t, i + 1)) {k = j; break}
			}
		}
		if k < 0 do for p, j in sym.pins do if pin_role(p.name) == r {k = j; break}
		// a MOSFET's bulk terminal goes to the source when the symbol has no bulk pin
		if k < 0 && (r == "bulk" || r == "b") && !has_role(sym, "b") && !has_role(sym, "bulk") {
			for p, j in sym.pins do if pin_role(p.name) == "s" do k = j
		}
		if k < 0 {
			ok = false
			if len(explicit) > 0 {
				return nil, fmt.tprintf("pinmap: \"%s\" is not a pin of the symbol (%s)", t, pin_list(sym))
			}
			break
		}
		order[i] = k
		used[k] = true
	}
	if ok do return order, ""
	tp := template_pins(sym)
	if len(tp) == n {
		copy(order, tp)
		return order, ""
	}
	return nil, fmt.tprintf(
		"subcircuit %s has %d ports (%s) and the symbol %d pins (%s); set the attribute pinmap to the symbol pins in " +
		"port order",
		e.name, n, strings.join(e.ports, " ", context.temp_allocator), len(sym.pins), pin_list(sym),
	)
}

@(private = "file")
pin_list :: proc(sym: ^Symbol) -> string {
	names := make([dynamic]string, context.temp_allocator)
	for p in sym.pins do append(&names, p.name)
	return strings.join(names[:], " ", context.temp_allocator)
}

// The subcircuit a part's value names, when the part becomes an X instance of it; or the
// Verilog-A module it names.
comp_subckt :: proc(c: ^Comp, sym: ^Symbol, local: []Lib_Entry) -> ^Lib_Entry {
	if sym.kind != .Part do return nil
	e := comp_entry(c, local)
	if !entry_has_ports(e) do return nil
	// a device (a Verilog-A module, a Lua block): always as one (the pins in its :spice
	// line's order)
	if entry_is_device(e) || entry_is_sheet(e) do return e
	// a symbol whose own line already calls a subcircuit with as many pins keeps its line
	t := strings.trim_space(sym.spice)
	if len(t) > 0 && (t[0] == 'X' || t[0] == 'x') && len(template_pins(sym)) == len(e.ports) &&
			len(comp_attr(c, "pinmap")) == 0 {
		return nil
	}
	return e
}

// Whether a part with this symbol can use the model or subcircuit: a .model card of a type
// the symbol takes, a subcircuit of its device (or with as many ports as it has pins).
entry_fits_symbol :: proc(e: ^Lib_Entry, sym: ^Symbol) -> bool {
	if !entry_has_ports(e) {
		// a VDMOS card is either channel ("pchan" in it, else N): only on the symbol of its
		// channel (the nmos and pmos symbols both take VDMOS)
		if upper(e.model_type) == "VDMOS" {
			entry_load(e)
			dev := "PMOS" if strings.contains(lower(e.text), "pchan") else "NMOS"
			if !sym_dev_matches(sym, dev) do return false
		}
		for k in sym.models do if e.model_type == k do return true
		return false
	}
	for k in sym.models {
		if e.dev == k || (k == "VDMOS" && (e.dev == "NMOS" || e.dev == "PMOS") && sym_dev_matches(sym, e.dev)) {
			return true
		}
	}
	return len(sym.models) == 0 && len(e.ports) == (sym.pin_count if sym.stub else len(sym.pins))
}

// Model names a part can use (part editor): library and schematic models of the symbol's
// types, and subcircuits of the same device or with as many ports as the symbol has pins.
models_for_symbol :: proc(sym: ^Symbol, local: []Lib_Entry) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	seen := make(map[string]bool, 16, context.temp_allocator)
	add :: proc(out: ^[dynamic]string, seen: ^map[string]bool, e: ^Lib_Entry, sym: ^Symbol) {
		if seen[e.name] || !entry_offered(e, sym) do return
		seen[e.name] = true
		append(out, entry_display_name(e))
	}
	for &e in local do add(&out, &seen, &e, sym)
	for &e in model_lib do add(&out, &seen, &e, sym)
	return out[:]
}

@(private = "file")
sym_dev_matches :: proc(sym: ^Symbol, dev: string) -> bool {
	for k in sym.models do if k == dev do return true
	return false
}

Entry_Param :: struct {
	name, def: string,
	tip:       string, // what it is, with its unit ("" for a subcircuit's)
}

// The parameters of a subcircuit's .subckt line with their defaults ("params: a=1 b=2", or
// "a=1" without "params:"), in their order; a Verilog-A module's from its declarations.
entry_params :: proc(e: ^Lib_Entry) -> []Entry_Param {
	out := make([dynamic]Entry_Param, context.temp_allocator)
	if entry_is_lua(e) do return lua_entry_params(e)
	if entry_is_va(e) {
		for p in va_params(e) {
			tip := p.desc
			if len(p.units) > 0 do tip = tcat(tip, " [", p.units, "]") if len(tip) > 0 else tcat("[", p.units, "]")
			append(&out, Entry_Param{p.name, p.def, tip})
		}
		return out[:]
	}
	if e == nil || !e.subckt do return out[:]
	lines := spice_lines(e.text)
	for l in lines {
		if !strings.has_prefix(lower(l), ".subckt") do continue
		// from the first name with "=" (after the ports)
		s := strings.index_byte(l, '=')
		for s > 0 && (l[s - 1] == ' ' || l[s - 1] == '\t') do s -= 1
		for s > 0 && is_ident_char(l[s - 1]) do s -= 1
		if s > 0 do for a in param_assignments(l[s:]) {
			v := a[1]
			if len(v) > 1 && v[0] == '{' && group_end(v, 0) == len(v) do v = strings.trim_space(v[1:len(v) - 1])
			append(&out, Entry_Param{a[0], v, ""})
		}
		break
	}
	return out[:]
}
