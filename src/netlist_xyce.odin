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

// Xyce reads ngspice's netlists except for a few cards (models from ngspice libraries,
// netlists exported by other tools, the built-in SW card): the switch models and the
// ngspice-style .options are translated for it, and the PSpice forms of vendor macromodels
// that Xyce reads differently (E/G TABLE sources, a resistor's "TC a b").

sim_is_xyce :: proc(sim: ^Simulator_Def) -> bool {
	if lower(sim.id) == "xyce" do return true
	return len(sim.command) > 0 && strings.contains(lower(base_name(sim.command[0])), "xyce")
}

xyce_fixups :: proc(text: string) -> string {
	fx: Xyce_Fix
	// .model and .options cards as one line each (their "+" continuation lines joined)
	lines := make([dynamic]string, context.temp_allocator)
	for raw in split_lines(inner_braces_as_parens(text)) {
		// Xyce skips a line that starts with a space without a word (vendor files indent the
		// elements of their subcircuits: the op-amp was gone, and the run "worked"); PSpice's
		// bracketed control pairs ("POLY (2) (3,0) (4,0)") in the form it reads
		l := source_dc_eq(params_spaced(pspice_paren_nodes(strings.trim_left_space(strings.trim_right(raw, "\r")))))
		t := l
		if strings.has_prefix(t, "+") && len(lines) > 0 {
			prev := lower(strings.trim_left_space(lines[len(lines) - 1]))
			if strings.has_prefix(prev, ".model") || strings.has_prefix(prev, ".option") || xyce_is_table(prev) || xyce_is_poly(prev) {
				lines[len(lines) - 1] = tcat(lines[len(lines) - 1], " ", t[1:])
				continue
			}
		}
		append(&lines, l)
	}
	b := strings.builder_make(context.temp_allocator)
	in_mos := false // in a MOSFET's card: its "+" lines may hold its LEVEL
	uic := tran_uic(text)
	for l, i in lines {
		low := lower(strings.trim_space(l))
		if !strings.has_prefix(low, "+") {
			g := strings.fields(replace_parens(low), context.temp_allocator)
			in_mos = len(g) > 2 && g[0] == ".model" && (g[2] == "nmos" || g[2] == "pmos")
		}
		switch {
		case in_mos && strings.has_prefix(low, "+"): strings.write_string(&b, bsim3_level(l, "9"))
		case strings.has_prefix(low, ".model"): strings.write_string(&b, xyce_model(l, &fx))
		case strings.has_prefix(low, ".option"): strings.write_string(&b, xyce_options(l, &fx))
		case directive_cmd(low) == ".save": fmt.sbprintf(&b, "* %s (in the .print line)", strings.trim_space(l))
		case xyce_is_table(low):
			t, ok := xyce_table(l)
			if ok do fx.tables = true
			strings.write_string(&b, t)
		case strings.has_prefix(low, ".subckt"):
			if thermal_subckt(low) do fx.self_heating = true
			strings.write_string(&b, xyce_unique_ports(l))
		case len(low) > 0 && low[0] == 'r': strings.write_string(&b, xyce_resistor_tc(l))
		case !uic && len(low) > 0 && (low[0] == 'c' || low[0] == 'l'): strings.write_string(&b, xyce_ic_dropped(l))
		case xyce_is_poly(low): strings.write_string(&b, xyce_poly(l))
		case:
			if if_source_card(low) do fx.abm_if = true
			strings.write_string(&b, l)
		}
		if i < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	out := xyce_reserved_params(xyce_self_params(strings.to_string(b)))
	// the function of the translated tables, after the title line
	if fx.tables {
		nl := strings.index_byte(out, '\n')
		out = tcat(out[:nl + 1], XYCE_RAMP_FUNC, "\n", out[nl + 1:]) if nl >= 0 else tcat(out, "\n", XYCE_RAMP_FUNC)
		// the clamps of vendor macromodels (1 A in a millivolt): Newton overshoots them
		// without a line search and the operating point is not found (Microchip's MCP6021)
		if !fx.own_nonlin {
			cut := strings.last_index(lower(out), "\n.end")
			if cut >= 0 do out = tcat(out[:cut], "\n* the clamps of translated TABLE sources: a line search for the operating point\n.options nonlin searchmethod=1", out[cut:])
		}
	}
	// Xyce sizes its time steps by the local truncation error, which collapses at the
	// abrupt edges of ideal switches ("time step too small"); ERROPTION=1 steps by the
	// solver's convergence instead (and the .tran step / breakpoints), as ngspice manages them.
	if fx.switches && !fx.own_timeint do out = xyce_option_add(out, "timeint", "erroption=1", "ideal switches: time steps by convergence")
	// PSpice's logic gates are IF() sources that jump from 0 to 1 (TI's LMR50410: "E_ABMGATE1
	// YINT1 0 VALUE {IF(V(A) > 0.5, 1, 0)}" before an RC): Xyce cannot step over a jump that
	// depends on the solution and stops ("time step too small"). SMOOTHBSRC, Xyce's answer to
	// it, puts a 1 ns RC after each behavioral source; and the trapezoidal rule still fails at
	// those (the LMR50410 at 99 µs), Gear's method does not (within 1 % of ngspice's result, which
	// steps over the jumps as they are). Not where the netlist chose its own.
	// A step that leaps over a pulse of the logic is taken again only when its error counts:
	// Xyce measures it against the largest signal of the circuit (NEWLTE=1), beside which a
	// logic level is nothing, and TI's LMR33620C never switched. NEWLTE=3 measures each signal
	// against itself, ABSTOL (10 mV) leaves out the nodes at 0, MASKIVARS the currents. The first
	// step has no error to go by: IF_STEP at most.
	// Of the first order (MAXORD=1): Xyce scales a step's error by its length over the steps
	// before, so a short step after long ones passes whatever jumped in it, and the second
	// order carries the jump on by a third into the next step. That took the capacitor of a
	// latch in the LMR33620C from -2.6 V through -0.3 to +0.47 V: a fault that never was.
	if fx.abm_if {
		low := lower(out)
		if !strings.contains(low, "smoothbsrc") do out = xyce_option_add(out, "device", "smoothbsrc=1", "IF() sources (logic gates): their jumps smoothed")
		// (the netlist's own win: ".options method=trap" has become a timeint option here)
		own := strings.builder_make(context.temp_allocator)
		for l in split_lines(low) do if strings.has_prefix(l, ".options timeint") do strings.write_string(&own, l)
		own_method := strings.contains(strings.to_string(own), "method=")
		if !fx.own_timeint do for kv in ([?]string{"abstol=1e-2", "maskivars=1", "newlte=3", "maxord=1", "method=gear"}) {
			if own_method && kv == "maxord=1" do continue
			if !strings.contains(strings.to_string(own), kv[:strings.index_byte(kv, '=') + 1]) do out = xyce_option_add(out, "timeint", kv, "IF() sources: Gear's method, and each signal's error against itself, so that no pulse is stepped over")
		}
		out = tran_steps_set(out, IF_STEP)
	}
	// A device with its junction temperature a node (thermal.odin): its power, the product of a
	// voltage and a current, in watts beside microvolts. Xyce's solver stops short at switching
	// edges ("time step too small") with its tolerance for the currents, 1e-6.
	if fx.self_heating && !strings.contains(lower(out), ".options nonlin-tran") do out = xyce_option_add(out, "nonlin-tran", "abstol=3e-5", "self-heating models: the solver's tolerance at fast edges")
	return out
}

// The netlist with key=value in its ".options <group>" line (added before .end, after the
// comment, when it has none).
@(private = "file")
xyce_option_add :: proc(text, group, kv, comment: string) -> string {
	low := lower(text)
	head := tcat("\n.options ", group, " ")
	if i := strings.index(low, head); i >= 0 do return tcat(text[:i + len(head)], kv, " ", text[i + len(head):])
	cut := strings.last_index(low, "\n.end")
	if cut < 0 do return text
	return tcat(text[:cut], "\n* ", comment, "\n.options ", group, " ", kv, text[cut:])
}

// An E or G source with PSpice's TABLE: "G1 a b TABLE {V(c,d)} ((x1,y1)(x2,y2)…)".
@(private = "file")
// An E, G, F or H source with a POLY.
xyce_is_poly :: proc(low: string) -> bool {
	if len(low) == 0 || !strings.contains_rune("efgh", rune(low[0])) do return false
	return strings.has_prefix(after_words(low, 3), "poly")
}

// A POLY(n ≥ 2) with terms past the linear ones, its coefficients in Xyce's order. SPICE and
// PSpice give each product once (x1x1, x1x2, x2x2, then x1x1x1 …); Xyce takes them in every
// order (x1x1, x1x2, x2x1, x2x2 …: its reference guide, POLY expressions), so "POLY(2) a 0 b 0
// 0 0 0 0 0 1" is b² to ngspice and a·b to Xyce. Each coefficient goes to its product's place in
// Xyce's list, 0 to the others.
xyce_poly :: proc(l: string) -> string {
	f := strings.fields(l, context.temp_allocator)
	if len(f) < 4 do return l
	per := 2 if f[0][0] | 0x20 == 'e' || f[0][0] | 0x20 == 'g' else 1
	p, err := spice_poly(after_words(l, 3), per)
	if len(err) > 0 || p.dims < 2 || len(p.coef) <= p.dims + 1 do return l
	out := make([dynamic]string, 1, context.temp_allocator)
	out[0] = p.coef[0]
	for term, k in poly_terms(p.dims, len(p.coef) - 1) {
		// the products of len(term) come after those of fewer: 1 + n + n² …
		at, block := 0, 1
		for _ in 0 ..< len(term) {at += block; block *= p.dims}
		w := 1
		for i := len(term) - 1; i >= 0; i -= 1 {at += term[i] * w; w *= p.dims}
		for len(out) <= at do append(&out, "0")
		out[at] = p.coef[k + 1]
	}
	return fmt.tprintf("%s %s %s POLY(%d) %s %s", f[0], f[1], f[2], p.dims, strings.join(p.ctrl, " ", context.temp_allocator), strings.join(out[:], " ", context.temp_allocator))
}

xyce_is_table :: proc(low: string) -> bool {
	if len(low) == 0 || (low[0] != 'e' && low[0] != 'g') do return false
	f := strings.fields(low, context.temp_allocator)
	return len(f) > 3 && f[3] == "table"
}

// The function of the translated tables: a ramp max(u, 0) with its corner rounded over
// [-e, e] by a parabola, as ngspice rounds the corners of its tables.
XYCE_RAMP_FUNC :: ".func vspice_ramp(u,e) {if(u < -e, 0, if(u > e, u, (u+e)*(u+e)/(4*e)))}"

// An E or G source with a TABLE ("G1 a b TABLE {V(c,d)} ((x1,y1)(x2,y2)…)", PSpice's form, or
// Xyce's "= (x1,y1) …") as a B source of the same curve (table_parse, table_corners). Xyce's
// own TABLE has sharp corners, and vendor macromodels use tables as ideal clamps (1 nS on one
// side of a corner, 1 MS on the other): Newton jumps from side to side of such a corner and
// the operating point is never found. ok false: the line as it was.
@(private = "file")
xyce_table :: proc(l: string) -> (out: string, ok: bool) {
	f := strings.fields(l, context.temp_allocator)
	if len(f) < 5 do return l, false
	at := table_keyword_at(l)
	if at < 0 do return l, false
	expr, xs, ys, tok := table_parse(l[at + 5:])
	if !tok {
		// a parameter among the points ("TABLE {V(C)} 0 0 1 {RG1}", TI's TPS7H5020): Xyce's
		// own TABLE, which reads it ("= (0,0) (1,{RG1})")
		g, e, vals, sok := table_split(l)
		if !sok do return l, false
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, tcat(g[0], " ", g[1], " ", g[2], " TABLE {", e, "} ="))
		for k := 0; k < len(vals); k += 2 do strings.write_string(&b, tcat(" (", vals[k], ",", vals[k + 1], ")"))
		return strings.to_string(b), true
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "B%s %s %s %s={{%.9g", f[0], f[1], f[2], "V" if lower(f[0])[0] == 'e' else "I", ys[0])
	for c in table_corners(xs, ys) do fmt.sbprintf(&b, " + %.9g*vspice_ramp((%s)-(%.9g),%.9g)", c.dslope, expr, c.x, c.e)
	strings.write_string(&b, "}")
	return strings.to_string(b), true
}

// The expression and points of a table source, from what follows the word TABLE: "{V(c,d)}
// ((x1,y1)(x2,y2)…)" (PSpice), "{expr} = (x1,y1) …" or "V(c,d) = …". The points are the
// innermost (x,y) pairs, so stray brackets (vendor typos that PSpice and ngspice let through,
// as in Microchip's MCP6021) do not matter. false: not a table Vspice can read (no points, x
// not increasing).
table_parse :: proc(text: string) -> (expr: string, xs, ys: []f64, ok: bool) {
	rest := strings.trim_space(text)
	if strings.has_prefix(rest, "{") {
		depth := 0
		for i in 0 ..< len(rest) {
			switch rest[i] {
			case '{': depth += 1
			case '}':
				depth -= 1
				if depth == 0 {
					expr = rest[1:i]
					rest = rest[i + 1:]
				}
			}
			if len(expr) > 0 do break
		}
	} else {
		eq := strings.index_byte(rest, '=')
		if eq < 0 do return
		expr = rest[:eq]
		rest = rest[eq:]
	}
	expr = strings.trim_space(expr)
	if len(expr) == 0 do return
	// the pairs: "(x, y) …", "( 0 4.399E-10 ) ( 0.5 3.951E-10 )" (TI's CSD88599Q5DC, no comma)
	// or "x y x y …" (TI's TPS7H5020); "=" before them, tabs between
	x := make([dynamic]f64, context.temp_allocator)
	y := make([dynamic]f64, context.temp_allocator)
	words := make([dynamic]string, context.temp_allocator)
	w0 := -1
	for i in 0 ..= len(rest) {
		sep := i == len(rest) || strings.index_byte(" \t(),=\r\n", rest[i]) >= 0
		if !sep && w0 < 0 do w0 = i
		if sep && w0 >= 0 {append(&words, rest[w0:i]); w0 = -1}
	}
	if len(words) < 2 || len(words) % 2 != 0 do return
	for k := 0; k < len(words); k += 2 {
		a, oka := parse_eng(words[k])
		b, okb := parse_eng(words[k + 1])
		if !oka || !okb do return
		append(&x, a)
		append(&y, b)
	}
	if len(x) == 0 do return
	for k in 1 ..< len(x) do if x[k] <= x[k - 1] do return
	return expr, x[:], y[:], true
}

// A corner of a table's curve: at x the slope changes by dslope, rounded over [x-e, x+e].
Table_Corner :: struct {x, dslope, e: f64}

// The curve of a table as ys[0] + the sum of dslope * ramp(u - x, e) over its corners
// (ramp(u, e): max(u, 0) with the corner rounded by a parabola over [-e, e]): ys[0] below the
// first point, the last y above the last, straight between, each corner rounded over a tenth
// of the shorter segment beside it, as ngspice rounds the corners of its tables.
table_corners :: proc(xs, ys: []f64) -> []Table_Corner {
	out := make([dynamic]Table_Corner, context.temp_allocator)
	n := len(xs)
	prev := 0.0 // the slope left of the corner
	for k in 0 ..< n {
		slope := (ys[k + 1] - ys[k]) / (xs[k + 1] - xs[k]) if k < n - 1 else 0
		w := xs[k + 1] - xs[k] if k < n - 1 else xs[k] - xs[k - 1] if k > 0 else 1
		if k > 0 && k < n - 1 do w = min(w, xs[k] - xs[k - 1])
		if d := slope - prev; d != 0 do append(&out, Table_Corner{xs[k], d, 0.1 * w})
		prev = slope
	}
	return out[:]
}

// A capacitor's or inductor's line without its IC= ("C_HK_C1 0 VCC 1n IC=0 TC=0,0" →
// "C_HK_C1 0 VCC 1n TC=0,0"), for a .tran without UIC. SPICE uses IC= only with UIC; Xyce
// holds it in the operating point too, with a voltage source, and that conflicts with a
// source on the node (TI's LMR50410: VCC at 5 V and a capacitor's IC=0 on it; two capacitors
// in parallel with an IC= each): "Numerically singular matrix", "DC Operating Point Failed".
@(private = "file")
xyce_ic_dropped :: proc(l: string) -> string {
	if !strings.contains(lower(l), "ic") do return l
	f := strings.fields(l, context.temp_allocator)
	kept := make([dynamic]string, 0, len(f), context.temp_allocator)
	changed := false
	for i := 0; i < len(f); i += 1 {
		w := lower(f[i])
		// "IC=0", "IC={a * b}", "IC = 0"
		v := ""
		if strings.has_prefix(w, "ic=") {
			v = f[i][3:]
		} else if w == "ic" && i + 2 < len(f) && f[i + 1] == "=" {
			i += 2
			v = f[i]
		} else if w == "ic" && i + 1 < len(f) && strings.has_prefix(f[i + 1], "=") {
			i += 1
			v = f[i][1:]
		} else {
			append(&kept, f[i])
			continue
		}
		changed = true
		// a braced value with spaces in it: to its "}"
		for strings.count(v, "{") > strings.count(v, "}") && i + 1 < len(f) {
			i += 1
			v = tcat(v, f[i])
		}
	}
	return strings.join(kept[:], " ", context.temp_allocator) if changed else l
}

// A resistor's temperature coefficients written "TC 3.11M 4.51U" (PSpice lets the "=" out)
// as "TC=3.11M,4.51U".
@(private = "file")
xyce_resistor_tc :: proc(l: string) -> string {
	f := strings.fields(l, context.temp_allocator)
	for x, i in f do if i >= 3 && strings.equal_fold(x, "tc") && i + 1 < len(f) && f[i + 1][0] != '=' {
		vals := make([dynamic]string, context.temp_allocator)
		j := i + 1
		for ; j < len(f) && len(vals) < 2; j += 1 {
			if _, ok := parse_eng(f[j]); !ok do break
			append(&vals, f[j])
		}
		if len(vals) == 0 do return l
		out := make([dynamic]string, context.temp_allocator)
		append(&out, ..f[:i])
		append(&out, tcat("TC=", strings.join(vals[:], ",", context.temp_allocator)))
		append(&out, ..f[j:])
		return strings.join(out[:], " ", context.temp_allocator)
	}
	return l
}

@(private = "file")
Xyce_Fix :: struct {
	switches:    bool, // ngspice switch models were translated
	own_timeint: bool, // the netlist sets Xyce's time integration options itself
	own_nonlin:  bool, // the netlist sets Xyce's nonlinear solver options itself
	tables:      bool, // E/G TABLE sources were translated (XYCE_RAMP_FUNC is needed)
	abm_if:      bool, // a behavioral source with IF(): a jump (PSpice's logic gates)
	self_heating: bool, // a <name>_TH model of thermal.odin (thermal_subckt)
}

// ngspice's SW / CSW switch models as Xyce's VSWITCH / ISWITCH. ngspice switches abruptly at
// VT ± VH (with hysteresis); Xyce goes smoothly from VOFF to VON, so VON = VT + |VH| and
// VOFF = VT - |VH|, a little apart when there is no hysteresis.
@(private = "file")
xyce_model :: proc(l: string, fx: ^Xyce_Fix) -> string {
	f := strings.fields(replace_parens(l), context.temp_allocator)
	if len(f) < 3 do return l
	typ := lower(f[2])
	if typ == "nmos" || typ == "pmos" do return bsim3_level(l, "9")
	if typ != "sw" && typ != "csw" do return l
	fx.switches = true
	keys, vals, _ := card_params(f, 3)
	th, hy := "vt", "vh"
	on, off := "VON", "VOFF"
	if typ == "csw" do th, hy, on, off = "it", "ih", "ION", "IOFF"
	t_s, h_s := "0", "0"
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, ".model %s %s(", f[1], "VSWITCH" if typ == "sw" else "ISWITCH")
	n := 0
	for k, i in keys {
		switch k {
		case th: t_s = vals[i]
		case hy: h_s = vals[i]
		case "ron", "roff":
			fmt.sbprintf(&b, "%s%s=%s", " " if n > 0 else "", upper(k), vals[i])
			n += 1
		}
	}
	sep := " " if n > 0 else ""
	t, tok := parse_eng(t_s)
	h, hok := parse_eng(h_s)
	if tok && hok {
		h = abs(h)
		if h == 0 do h = 1e-3 * max(abs(t), 1e-3)
		fmt.sbprintf(&b, "%s%s=%.9g %s=%.9g)", sep, on, t + h, off, t - h)
	} else {
		// expressions: let Xyce work them out
		ts := strings.trim(t_s, "{}")
		hs := strings.trim(h_s, "{}")
		fmt.sbprintf(&b, "%s%s={(%s)+abs(%s)+1e-6} %s={(%s)-abs(%s)-1e-6})", sep, on, ts, hs, off, ts, hs)
	}
	return strings.to_string(b)
}

// ngspice's ".options k=v …" as Xyce's ".options <package> k=v …"; what Xyce has no
// equivalent for is left out (in a comment). Xyce's own ".options timeint …" stays.
@(private = "file")
xyce_options :: proc(l: string, fx: ^Xyce_Fix) -> string {
	f := strings.fields(replace_parens(l), context.temp_allocator)
	if len(f) < 2 do return l
	if len(f) < 3 || f[2] != "=" {
		// ".options timeint method=gear" (Xyce) or ".options savecurrents" (an ngspice flag)
		w := lower(f[1])
		if w == "timeint" do fx.own_timeint = true
		if w == "nonlin" do fx.own_nonlin = true
		for pk in ([?]string{"timeint", "device", "nonlin", "nonlin-tran", "nonlin-hb", "linsol", "linsol-hb", "output", "restart", "hbint", "parser", "measure", "sensitivity", "diagnostic"}) do if w == pk do return l
	}
	keys, vals, flags := card_params(f, 1)
	timeint := make([dynamic]string, context.temp_allocator)
	device := make([dynamic]string, context.temp_allocator)
	dropped := make([dynamic]string, context.temp_allocator)
	for k, i in keys {
		kv := tcat(k, "=", vals[i])
		switch k {
		case "method", "reltol", "abstol", "maxord": append(&timeint, kv)
		case "temp", "tnom", "gmin": append(&device, kv)
		case: append(&dropped, kv)
		}
	}
	append(&dropped, ..flags[:]) // such as savecurrents
	b := strings.builder_make(context.temp_allocator)
	if len(timeint) > 0 do fmt.sbprintf(&b, ".options timeint %s\n", strings.join(timeint[:], " ", context.temp_allocator))
	if len(device) > 0 do fmt.sbprintf(&b, ".options device %s\n", strings.join(device[:], " ", context.temp_allocator))
	if len(dropped) > 0 do fmt.sbprintf(&b, "* ngspice options Xyce does not have: %s\n", strings.join(dropped[:], " ", context.temp_allocator))
	return strings.trim_right(strings.to_string(b), "\n")
}

// Xyce runs one analysis per netlist, and writes resistor, capacitor, diode … currents only
// when asked for them: the .print line for the results of a .tran (else a .dc, or a .op by itself) asks for every
// voltage and two-pin current (V(*) I(*)) and the pin currents of transistors (IC(Q1) …).
// Written before the .end; nl says what the run then reads (xyce_print_raw, xyce_noise_only).
xyce_analyses :: proc(nl: ^Netlist, b: ^strings.Builder, s: ^Schematic, sim: ^Simulator_Def, dl: []string) {
	// Xyce runs one analysis per netlist: with a .noise, the other analyses are not run
	noise, others := false, 0
	for l in dl {
		low := lower(strings.trim_space(l))
		if strings.has_prefix(low, ".noise") {
			noise = true
			// Xyce 7.10 rejects a reference node, V(out,ref), with a message about PTS_PER_SUMMARY
			open := strings.index_byte(low, '(')
			close := strings.index_byte(low, ')')
			if open >= 0 && close > open && strings.contains(low[open:close], ",") {
				append(&nl.errors, tcat(".noise \"", strings.trim_space(strings.trim_space(l)[len(".noise"):]), "\": Xyce does not accept a reference node in the output. Correct: .noise V(out) V1 dec 10 10 1Meg (or run V(out,ref) on ngspice)"))
			}
		} else if is_analysis_cmd(directive_cmd(low), {".tran", ".ac", ".dc", ".op"}) do others += 1
	}
	nl.xyce_noise_only = noise && others == 0
	if noise && others > 0 do append(&nl.warnings, "Xyce runs only the .noise analysis of this schematic: its .tran, .ac, .dc and .op are not run (use ngspice or VACASK to run them together)")
	// the results of a .tran (else of a .dc or .op) with every current, unless the simulator
	// is set to write one raw file per analysis itself
	analysis, op := "", false
	for l in dl {
		low := lower(strings.trim_space(l))
		if directive_cmd(low) == ".tran" do analysis = "tran"
		else if directive_cmd(low) == ".dc" && len(analysis) == 0 do analysis = "dc"
		else if directive_cmd(low) == ".op" do op = true
	}
	// an operating point by itself: to Xyce a .dc of one point
	if op && others == 1 && !noise do analysis = "dc"
	if len(analysis) > 0 && sim.raw != .Per_Analysis {
		nl.xyce_print_raw = true
		// .save V(out) I(L1): those (Xyce's .SAVE is something else: the operating point to a file)
		if sl := save_list(dl); sl.given && !sl.all {
			if len(sl.other) > 0 do append(&nl.warnings, tcat("Xyce: .save ", strings.join(sl.other[:], " ", context.temp_allocator), " is ngspice's: not saved"))
			fmt.sbprintf(b, ".print %s format=raw", analysis)
			elements := spice_elements(strings.to_string(b^))
			for sg in sl.signals {
				if sg.kind == 'i' do if el := saved_current_element(s, sim, sg.nodes[0], elements); len(el) > 0 {
					fmt.sbprintf(b, " I(%s)", upper(el))
					continue
				}
				fmt.sbprintf(b, " %c(%s)", sg.kind - 32, strings.join(sg.nodes, ",", context.temp_allocator))
			}
			if len(sl.signals) == 0 do strings.write_string(b, " V(*)")
			strings.write_byte(b, '\n')
			return
		}
		fmt.sbprintf(b, ".print %s format=raw V(*) I(*)", analysis)
		for &c in s.comps {
			sym := symbol_find(c.sym)
			if sym == nil || sym.kind != .Part || comp_subckt(&c, sym, nl.local) != nil do continue
			if len(c.ref) == 0 || !strings.contains_rune("QqMmJj", rune(c.ref[0])) do continue
			for pd in sym.pins do if len(pd.cur) > 0 && len(pd.element) == 0 do fmt.sbprintf(b, " I%s(%s)", strings.to_upper(pd.cur, context.temp_allocator), c.ref)
		}
		strings.write_byte(b, '\n')
	}
}

// "PARAMS:VDD=1" (Diodes' AL8860): Xyce and VACASK read "PARAMS:VDD" as a name; "PARAMS: VDD=1".
params_spaced :: proc(l: string) -> string {
	low := lower(l)
	k := strings.index(low, "params:")
	if k < 0 || k + 7 >= len(l) || l[k + 7] == ' ' || l[k + 7] == '\t' do return l
	return tcat(l[:k + 7], " ", params_spaced(l[k + 7:]))
}

// ".subckt DGD2117 VCC IN COM NC NC VS HO VB": Xyce stops at a port named twice ("Duplicate
// nodes in .subckt"), so the second is its own node, joined to the first by a 0 V source.
@(private = "file")
xyce_unique_ports :: proc(l: string) -> string {
	f := strings.fields(l, context.temp_allocator)
	if len(f) < 4 do return l
	seen := make(map[string]bool, 8, context.temp_allocator)
	joins := strings.builder_make(context.temp_allocator)
	changed := false
	for i in 2 ..< len(f) {
		w := f[i]
		lw := lower(w)
		if strings.contains(w, "=") || lw == "params:" || lw == "param:" do break
		if seen[lw] {
			d := fmt.tprintf("%s__%d", w, i)
			fmt.sbprintf(&joins, "\nVJOIN_%s %s %s 0", d, d, w)
			f[i] = d
			changed = true
		}
		seen[lw] = true
	}
	if !changed do return l
	return tcat(strings.join(f, " ", context.temp_allocator), strings.to_string(joins))
}

// The names Xyce keeps for its own variables, refused as a parameter's ("Parameter name FREQ is
// a reserved variable name and is not permitted").
XYCE_RESERVED :: [?]string{"time", "freq", "hertz", "vt", "temp", "temper", "gmin"}

// Parameters with one of those names (TI's LMR50410: ".PARAM freq=700k" in its subcircuits)
// renamed with a "_" after it: where it is defined (a .param, a subcircuit's PARAMS:) and where
// it is used, which is that subcircuit (everywhere for one at the top level), and the X lines
// that set it. Elsewhere TIME, TEMP … are Xyce's own; a node of that name stays, also in V(…).
@(private = "file")
xyce_reserved_params :: proc(text: string) -> string {
	low := lower(text)
	found := false
	for r in XYCE_RESERVED do if strings.contains(low, r) do found = true
	if !found do return text
	// (a .PARAM's names may be on its "+" lines: TI's LMR33620C, "+  freq=2100k")
	lines := split_lines(cards_joined(text))
	// where each is defined: "<scope>|<name>", the scope "" (the top level) or a subcircuit's name
	defs := make(map[string]bool, 8, context.temp_allocator)
	scope := make([dynamic]string, context.temp_allocator)
	for l in lines {
		t := strings.trim_space(l)
		tl := lower(t)
		if strings.has_prefix(tl, ".ends") {
			if len(scope) > 0 do pop(&scope)
			continue
		}
		f := strings.fields(tl, context.temp_allocator)
		if len(f) == 0 do continue
		here := scope[len(scope) - 1] if len(scope) > 0 else ""
		switch {
		case f[0] == ".subckt" && len(f) > 1:
			append(&scope, f[1])
			for n in assigned_names(tl) do if reserved_name(n) do defs[tcat(f[1], "|", n)] = true
		case f[0] == ".param" || f[0] == ".params":
			for n in assigned_names(tl) do if reserved_name(n) do defs[tcat(here, "|", n)] = true
		}
	}
	if len(defs) == 0 do return text
	// the new names: not one the netlist has
	renamed := make(map[string]string, 8, context.temp_allocator)
	for k in defs {
		n := k[strings.index_byte(k, '|') + 1:]
		if n in renamed do continue
		nn := tcat(n, "_")
		for strings.contains(low, nn) do nn = tcat(nn, "_")
		renamed[n] = nn
	}
	Scope :: struct {
		defs:    ^map[string]bool,
		renamed: ^map[string]string,
		scopes:  []string, // the top level, and the subcircuits it is in
	}
	rename :: proc(w: string, data: rawptr) -> string {
		sc := (^Scope)(data)
		n := lower(w)
		if n not_in sc.renamed do return w
		for s in sc.scopes do if tcat(s, "|", n) in sc.defs do return sc.renamed[n]
		return w
	}
	clear(&scope)
	changed := false
	for &l in lines {
		t := strings.trim_space(l)
		if len(t) == 0 || t[0] == '*' do continue
		tl := lower(t)
		if strings.has_prefix(tl, ".ends") {
			if len(scope) > 0 do pop(&scope)
			continue
		}
		f := strings.fields(t, context.temp_allocator)
		if lower(f[0]) == ".subckt" && len(f) > 1 do append(&scope, lower(f[1]))
		scopes := make([dynamic]string, context.temp_allocator)
		append(&scopes, "")
		append(&scopes, ..scope[:])
		sc := Scope{defs = &defs, renamed = &renamed, scopes = scopes[:]}
		out := t
		is_def := lower(f[0]) == ".param" || lower(f[0]) == ".params" || lower(f[0]) == ".subckt"
		names := assignments(t)
		switch {
		case (is_def || f[0][0] == 'x' || f[0][0] == 'X') && len(names) > 0:
			// the names it sets and their values (not the nodes, nor the subcircuit's name). An X
			// line's names are its subcircuit's: "X1 a b SUB PARAMS: FREQ={FREQ}"
			named := &sc
			callee: Scope
			if !is_def {
				sub := ""
				head := strings.fields(t[:names[0][0]], context.temp_allocator)
				for k := len(head) - 1; k >= 1; k -= 1 do if lower(head[k]) != "params:" {sub = lower(head[k]); break}
				callee = Scope{defs = &defs, renamed = &renamed, scopes = {"", sub}}
				named = &callee
			}
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, t[:names[0][0]])
			for n, k in names {
				strings.write_string(&b, rename(t[n[0]:n[1]], named))
				end := names[k + 1][0] if k + 1 < len(names) else len(t)
				strings.write_string(&b, idents_rewritten(t[n[1]:end], rename, &sc, true))
			}
			out = strings.to_string(b)
		case strings.contains(t, "{"):
			// an element's or a .model's values: the expressions in {…}
			b := strings.builder_make(context.temp_allocator)
			depth, from := 0, 0
			for c, i in t {
				if c == '{' {
					if depth == 0 {
						strings.write_string(&b, t[from:i + 1])
						from = i + 1
					}
					depth += 1
				} else if c == '}' && depth > 0 {
					depth -= 1
					if depth == 0 {
						strings.write_string(&b, idents_rewritten(t[from:i], rename, &sc, true))
						from = i
					}
				}
			}
			strings.write_string(&b, t[from:])
			out = strings.to_string(b)
		}
		if out != t {
			l = out
			changed = true
		}
	}
	return strings.join(lines, "\n", context.temp_allocator) if changed else text
}

@(private = "file")
reserved_name :: proc(n: string) -> bool {
	for r in XYCE_RESERVED do if n == r do return true
	return false
}

// The names a line assigns (lower case).
@(private = "file")
assigned_names :: proc(l: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for n in assignments(l) do append(&out, lower(l[n[0]:n[1]]))
	return out[:]
}

// Where the names a line assigns are (start, end): those before an "=" (not "==", "<=", ">=",
// "!=") outside (…) and {…}.
@(private = "file")
assignments :: proc(l: string) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	depth := 0
	for i in 0 ..< len(l) {
		switch l[i] {
		case '(', '{': depth += 1
		case ')', '}': depth = max(0, depth - 1)
		case '=':
			if depth > 0 || (i + 1 < len(l) && l[i + 1] == '=') || (i > 0 && strings.index_byte("=<>!", l[i - 1]) >= 0) do continue
			j := i
			for j > 0 && (l[j - 1] == ' ' || l[j - 1] == '\t') do j -= 1
			k := j
			for k > 0 && is_ident_char(l[k - 1]) do k -= 1
			if k < j do append(&out, [2]int{k, j})
		}
	}
	return out[:]
}

// A subcircuit default that is the parameter itself, ".SUBCKT IC_TEMP_0 Ta PD IC_TEMP PARAMS:
// TAMB={TAMB}" (Diodes' AL3353): PSpice takes the caller's TAMB, Xyce cannot resolve it. The
// default 0, and the X lines that call it without the parameter pass the caller's: "TAMB={TAMB}".
@(private = "file")
xyce_self_params :: proc(text: string) -> string {
	if !strings.contains(lower(text), "params:") do return text
	lines := split_lines(text)
	self := make(map[string][dynamic]string, 8, context.temp_allocator) // subckt -> names
	for &l in lines {
		if !strings.has_prefix(lower(strings.trim_space(l)), ".subckt") do continue
		f := strings.fields(l, context.temp_allocator)
		changed := false
		for &w in f {
			k := strings.index_byte(w, '=')
			if k <= 0 do continue
			if lower(strings.trim(w[k + 1:], "{} ")) == lower(w[:k]) {
				if lower(f[1]) not_in self do self[lower(f[1])] = make([dynamic]string, context.temp_allocator)
				append(&self[lower(f[1])], w[:k])
				w = tcat(w[:k], "=0")
				changed = true
			}
		}
		if changed do l = strings.join(f, " ", context.temp_allocator)
	}
	if len(self) == 0 do return text
	for &l in lines {
		t := strings.trim_space(l)
		if len(t) == 0 || (t[0] != 'x' && t[0] != 'X') do continue
		f := strings.fields(t, context.temp_allocator)
		sub := ""
		for k := len(f) - 1; k >= 1; k -= 1 do if !strings.contains(f[k], "=") && lower(f[k]) != "params:" {sub = lower(f[k]); break}
		names, ok := self[sub]
		if !ok do continue
		add := ""
		for n in names do if !strings.contains(lower(t), tcat(lower(n), "=")) do add = tcat(add, " ", n, "={", n, "}")
		if len(add) == 0 do continue
		has_kw := strings.contains(lower(t), "params:")
		l = tcat(t, add if has_kw else tcat(" PARAMS:", add))
	}
	return strings.join(lines, "\n", context.temp_allocator)
}

// "Vosc 20 gnd DC=200m" (TI's UCC2813): Xyce reads "DC" and then the value ("Invalid DC value
// \"=\""); "DC 200m". AC too.
@(private = "file")
source_dc_eq :: proc(l: string) -> string {
	if len(l) == 0 || (l[0] | 0x20 != 'v' && l[0] | 0x20 != 'i') do return l
	f := strings.fields(l, context.temp_allocator)
	changed := false
	out := make([dynamic]string, 0, len(f), context.temp_allocator)
	for k := 0; k < len(f); k += 1 {
		w := f[k]
		lw := lower(w)
		if k >= 3 && (lw == "dc" || lw == "ac") && k + 2 < len(f) && f[k + 1] == "=" {
			append(&out, w, f[k + 2]); k += 2; changed = true; continue
		}
		if k >= 3 && (strings.has_prefix(lw, "dc=") || strings.has_prefix(lw, "ac=")) {
			if len(w) > 3 do append(&out, w[:2], w[3:])
			else if k + 1 < len(f) {append(&out, w[:2], f[k + 1]); k += 1}
			changed = true
			continue
		}
		append(&out, w)
	}
	if !changed do return l
	return strings.join(out[:], " ", context.temp_allocator)
}

