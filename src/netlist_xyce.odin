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
	pwl := false // in a PWL source's card
	for raw in split_lines(inner_braces_as_parens(text)) {
		// Xyce skips a line that starts with a space without a word (vendor files indent the
		// elements of their subcircuits: the op-amp was gone, and the run "worked"); PSpice's
		// bracketed control pairs ("POLY (2) (3,0) (4,0)") in the form it reads
		r := strings.trim_left_space(strings.trim_right(raw, "\r"))
		// (a comment after "$" is an error there: after ";")
		if c := inline_comment_at(r); c < len(r) && r[c] == '$' do r = tcat(r[:c], ";", r[c + 1:])
		l := source_args_read(source_dc_eq(params_spaced(pspice_paren_nodes(r))), &pwl)
		t := l
		if strings.has_prefix(t, "+") && len(lines) > 0 {
			prev := lower(strings.trim_left_space(lines[len(lines) - 1]))
			if strings.has_prefix(prev, ".model") || strings.has_prefix(prev, ".option") || xyce_is_table(prev) ||
					xyce_is_poly(prev) {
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
		in_mos = in_mosfet_card(low, in_mos)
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
			strings.write_string(&b, bsource_braced(l))
		}
		if i < len(lines) - 1 do strings.write_byte(&b, '\n')
	}
	out := xyce_self_params(strings.to_string(b))
	out = reserved_params_renamed(out, XYCE_RESERVED, XYCE_RESERVED_SUBCKT, shadowing_params(out))
	// the function of the translated tables, after the title line
	if fx.tables {
		nl := strings.index_byte(out, '\n')
		out = tcat(out[:nl + 1], XYCE_RAMP_FUNC, "\n", out[nl + 1:]) if nl >= 0 else tcat(out, "\n", XYCE_RAMP_FUNC)
		// the clamps of vendor macromodels (1 A in a millivolt): Newton overshoots them
		// without a line search and the operating point is not found (Microchip's MCP6021)
		if !fx.own_nonlin {
			cut := strings.last_index(lower(out), "\n.end")
			if cut >= 0 {
				out = tcat(
					out[:cut],
					"\n* the clamps of translated TABLE sources: a line search for the operating point\n" +
					".options nonlin searchmethod=1",
					out[cut:],
				)
			}
		}
	}
	// Xyce sizes its time steps by the local truncation error, which collapses at the
	// abrupt edges of ideal switches ("time step too small"); ERROPTION=1 steps by the
	// solver's convergence instead (and the .tran step / breakpoints), as ngspice manages them.
	if fx.switches && !fx.own_timeint {
		out = xyce_option_add(out, "timeint", "erroption=1", "ideal switches: time steps by convergence")
	}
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
		if !strings.contains(low, "smoothbsrc") {
			out = xyce_option_add(out, "device", "smoothbsrc=1", "IF() sources (logic gates): their jumps smoothed")
		}
		// (the netlist's own win: ".options method=trap" has become a timeint option here)
		own := strings.builder_make(context.temp_allocator)
		for l in split_lines(low) do if strings.has_prefix(l, ".options timeint") do strings.write_string(&own, l)
		own_method := strings.contains(strings.to_string(own), "method=")
		if !fx.own_timeint do for kv in ([?]string{
			"abstol=1e-2", "maskivars=1", "newlte=3", "maxord=1", "method=gear",
		}) {
			if own_method && kv == "maxord=1" do continue
			if !strings.contains(strings.to_string(own), kv[:strings.index_byte(kv, '=') + 1]) {
				out = xyce_option_add(
					out, "timeint", kv,
					"IF() sources: Gear's method, and each signal's error against itself, so that no pulse is " +
					"stepped over",
				)
			}
		}
		out = tran_steps_set(out, IF_STEP)
	}
	// A device with its junction temperature a node (thermal.odin): its power, the product of a
	// voltage and a current, in watts beside microvolts. Xyce's solver stops short at switching
	// edges ("time step too small") with its tolerance for the currents, 1e-6.
	if fx.self_heating && !strings.contains(lower(out), ".options nonlin-tran") {
		out = xyce_option_add(
			out, "nonlin-tran", "abstol=3e-5", "self-heating models: the solver's tolerance at fast edges",
		)
	}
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

// An E, G, F or H source with a POLY.
@(private = "file")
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
	return fmt.tprintf(
		"%s %s %s POLY(%d) %s %s", f[0], f[1], f[2], p.dims, strings.join(p.ctrl, " ", context.temp_allocator),
		strings.join(out[:], " ", context.temp_allocator),
	)
}

// An E or G source with PSpice's TABLE: "G1 a b TABLE {V(c,d)} ((x1,y1)(x2,y2)…)".
@(private = "file")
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
	for c in table_corners(xs, ys) {
		fmt.sbprintf(&b, " + %.9g*vspice_ramp((%s)-(%.9g),%.9g)", c.dslope, expr, c.x, c.e)
	}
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
	keys, vals, _ := card_params(f, 3)
	typ = switch_model_type(typ, keys[:])
	if typ != "sw" && typ != "csw" do return l
	fx.switches = true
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
	// (ngspice's default; Xyce's, 1 MΩ, is no open switch in a high-impedance circuit)
	if !slice.contains(keys[:], "roff") {
		fmt.sbprintf(&b, "%sROFF=1e12", " " if n > 0 else "")
		n += 1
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
		fmt.sbprintf(&b, "%s%s={{(%s)+abs(%s)+1e-6}} %s={{(%s)-abs(%s)-1e-6}})", sep, on, ts, hs, off, ts, hs)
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
		for pk in ([?]string{
			"timeint", "device", "nonlin", "nonlin-tran", "nonlin-hb", "linsol", "linsol-hb", "output", "restart",
			"hbint", "parser", "measure", "sensitivity", "diagnostic",
		}) {
			if w == pk do return l
		}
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
	if len(timeint) > 0 {
		fmt.sbprintf(&b, ".options timeint %s\n", strings.join(timeint[:], " ", context.temp_allocator))
	}
	if len(device) > 0 do fmt.sbprintf(&b, ".options device %s\n", strings.join(device[:], " ", context.temp_allocator))
	if len(dropped) > 0 {
		fmt.sbprintf(
			&b, "* ngspice options Xyce does not have: %s\n", strings.join(dropped[:], " ", context.temp_allocator),
		)
	}
	return strings.trim_right(strings.to_string(b), "\n")
}

// Why a .print line is not given to the simulator (after the line, in quotes).
PRINT_LEFT_OUT :: "\" is left out: every signal is saved (choose them with .save), and .meas and .four measure them"

// The lines of the netlist in b (copies: b is written over by netlist_lines_set), and which of them
// are the circuit's own (not a subcircuit's).
@(private = "file")
netlist_top_lines :: proc(b: ^strings.Builder) -> (lines: []string, top: []bool) {
	lines = split_lines(strings.clone(strings.to_string(b^), context.temp_allocator))
	top = make([]bool, len(lines), context.temp_allocator)
	depth := 0
	for l, i in lines {
		depth = subckt_depth(depth, l)
		top[i] = depth == 0 && directive_cmd(l) != ".ends"
	}
	return
}

@(private = "file")
netlist_lines_set :: proc(b: ^strings.Builder, lines: []string) {
	text := strings.join(lines, "\n", context.temp_allocator)
	strings.builder_reset(b)
	strings.write_string(b, text)
}

// The netlist's lines of the cards (not a subcircuit's) made comments, with the note; the first
// line of the card keep left as it is. Their text.
@(private = "file")
cards_commented :: proc(b: ^strings.Builder, cards: []string, keep, note: string) -> []string {
	kept := false
	left_out := make([dynamic]string, context.temp_allocator)
	lines, top := netlist_top_lines(b)
	for &l, i in lines {
		cmd := directive_cmd(l)
		if !top[i] || !is_analysis_cmd(cmd, cards) do continue
		if cmd == keep && !kept {
			kept = true
			continue
		}
		append(&left_out, strings.trim_space(l))
		l = tcat("* ", l, " (", note, ")")
	}
	if len(left_out) > 0 do netlist_lines_set(b, lines)
	return left_out[:]
}

// A .four reads a transient's points: Xyce's steps are not held to the .tran's step (ngspice's
// and VACASK's are), and are too far apart for the harmonics (0.4 % off a clipped sine's). That
// step as the step ceiling of a .tran that gives none ".tran 10u 5m" -> ".tran 10u 5m 0 10u".
@(private = "file")
xyce_tran_ceiling :: proc(b: ^strings.Builder) {
	lines, top := netlist_top_lines(b)
	changed := false
	for &l, i in lines {
		if !top[i] || directive_cmd(l) != ".tran" do continue
		f := strings.fields(l, context.temp_allocator)
		nums := 0 // the times: before NOOP, UIC
		for nums + 1 < len(f) && (is_number_token(f[nums + 1]) || strings.has_prefix(f[nums + 1], "{")) do nums += 1
		if nums < 2 || nums > 3 do continue
		times := strings.join(f[1:nums + 1], " ", context.temp_allocator)
		rest := strings.join(f[nums + 1:], " ", context.temp_allocator)
		l = strings.trim_space(tcat(f[0], " ", times, " 0 " if nums == 2 else " ", f[1], " ", rest))
		changed = true
	}
	if changed do netlist_lines_set(b, lines)
}

// Xyce runs one analysis per netlist, and writes resistor, capacitor, diode … currents only
// when asked for them: the .print line for the results of a .tran (else a .dc, or a .op by
// itself) asks for every voltage and two-pin current (V(*) I(*)) and the pin currents of
// transistors (IC(Q1) …). Written before the .end; nl says what the run then reads
// (xyce_print_raw, xyce_noise_only).
xyce_analyses :: proc(nl: ^Netlist, b: ^strings.Builder, s: ^Schematic, sim: ^Simulator_Def, dl: []string) {
	// of several analyses the first of these, the others comments (Xyce runs the last one, and
	// writes no results when the .print line is for another; an .op goes with any)
	runs := ""
	for a in ([?]string{".noise", ".tran", ".dc", ".ac"}) {
		for l in dl do if len(runs) == 0 && directive_cmd(l) == a do runs = a
	}
	for l in nl.meas_lines do if strings.has_prefix(l, FOUR_CARD) {
		xyce_tran_ceiling(b)
		break
	}
	if left_out := cards_commented(
		b, {".noise", ".tran", ".dc", ".ac"}, runs, "not run: Xyce runs one analysis per netlist",
	); len(left_out) > 0 {
		append(&nl.warnings, fmt.tprintf(
			"Xyce runs only the %s analysis of this schematic: \"%s\" is not run (use ngspice or VACASK to run them " +
			"together)",
			runs, strings.join(left_out, "\", \"", context.temp_allocator),
		))
	}
	noise, others := false, 0
	for l in dl {
		low := lower(strings.trim_space(l))
		if strings.has_prefix(low, ".noise") {
			noise = true
			// Xyce 7.10 rejects a reference node, V(out,ref), with a message about PTS_PER_SUMMARY
			open := strings.index_byte(low, '(')
			close := strings.index_byte(low, ')')
			if open >= 0 && close > open && strings.contains(low[open:close], ",") {
				append(&nl.errors, tcat(
					".noise \"", strings.trim_space(strings.trim_space(l)[len(".noise"):]),
					"\": Xyce does not accept a reference node in the output. Correct: .noise V(out) V1 dec 10 10 " +
					"1Meg (or run V(out,ref) on ngspice)",
				))
			}
		} else if is_analysis_cmd(directive_cmd(low), {".tran", ".ac", ".dc", ".op"}) do others += 1
	}
	nl.xyce_noise_only = noise
	// the results of a .tran (else of a .dc or .op) with every current, unless the simulator
	// is set to write one raw file per analysis itself
	analysis := runs[1:] if runs == ".tran" || runs == ".dc" else ""
	// an operating point by itself: to Xyce a .dc of one point
	if others == 1 && len(runs) == 0 do analysis = "dc"
	if len(analysis) > 0 && sim.raw != .Per_Analysis {
		nl.xyce_print_raw = true
		// the schematic's own .print lines: Xyce stops at a second .print to the same file
		// ("multiple print statements to this file with differing …")
		if dropped := cards_commented(
			b, {".print"}, "", "left out: Vspice writes the results itself",
		); len(dropped) > 0 {
			append(
				&nl.warnings, tcat("Xyce: \"", strings.join(dropped, "\", \"", context.temp_allocator), PRINT_LEFT_OUT),
			)
		}
		// .save V(out) I(L1): those (Xyce's .SAVE is something else: the operating point to a file)
		if sl := save_list(dl); sl.given && !sl.all {
			if len(sl.other) > 0 {
				append(&nl.warnings, tcat(
					"Xyce: .save ", strings.join(sl.other[:], " ", context.temp_allocator), " is ngspice's: not saved",
				))
			}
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
		xyce_pin_currents(b, {sch = s, base_dir = nl.base_dir}, nl.local, sim, nl.sheets_ok)
		strings.write_byte(b, '\n')
	}
}

// The pin currents of the transistors of a schematic, " ID(M1)", and of its blocks, " ID(X1:M1)".
@(private = "file")
xyce_pin_currents :: proc(
	b: ^strings.Builder, at: Sheet_Place, local: []Lib_Entry, sim: ^Simulator_Def, blocks: bool,
) {
	for &c, ci in at.sch.comps {
		if block_symbol(&c) != nil {
			if !blocks do continue
			if in_, ok := sheet_place_comp(at, ci, sim); ok {
				xyce_pin_currents(b, in_, sch_models(in_.sch, sim, in_.base_dir), sim, true)
			}
			continue
		}
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part || comp_subckt(&c, sym, local) != nil do continue
		el := element_name(c.ref, sym, false)
		if len(el) == 0 || !strings.contains_rune("QqMmJj", rune(el[0])) do continue
		for pd in sym.pins do if len(pd.cur) > 0 && len(pd.element) == 0 {
			fmt.sbprintf(b, " I%s(", strings.to_upper(pd.cur, context.temp_allocator))
			for e in at.path do fmt.sbprintf(b, "%s:", e)
			fmt.sbprintf(b, "%s)", el)
		}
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
		if strings.contains(w, "=") || is_params_keyword(w) do break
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

// The names Xyce keeps for its own variables and constants: refused as a parameter's ("Parameter
// name FREQ is a reserved variable name and is not permitted"), or taken for the constant without
// a word (pi); of a subcircuit's, M is the number of them in parallel.
XYCE_RESERVED := []string{"time", "freq", "hertz", "vt", "temp", "temper", "gmin", "pi", "true", "false"}
XYCE_RESERVED_SUBCKT := []string{"m"}

// A subcircuit default that is the parameter itself, ".SUBCKT IC_TEMP_0 Ta PD IC_TEMP PARAMS:
// TAMB={TAMB}" (Diodes' AL3353): PSpice takes the caller's TAMB, Xyce cannot resolve it. The
// default 0, and the X lines that call it without the parameter pass the caller's: "TAMB={TAMB}".
@(private = "file")
xyce_self_params :: proc(text: string) -> string {
	lines := split_lines(cards_joined(text)) // (its parameters may be on "+" lines)
	self := make(map[string][dynamic]string, 8, context.temp_allocator) // subckt -> names
	for &l in lines {
		if !strings.has_prefix(lower(strings.trim_space(l)), ".subckt") do continue
		w := card_words(l)
		if len(w) < 2 do continue
		sub := lower(w[1])
		b := strings.builder_make(context.temp_allocator)
		set := assignments(l)
		from := 0
		for n, k in set {
			name := l[n[0]:n[1]]
			end := set[k + 1][0] if k + 1 < len(set) else len(l)
			if !strings.equal_fold(strings.trim(l[n[1]:end], "={} \t"), name) do continue
			if sub not_in self do self[sub] = make([dynamic]string, context.temp_allocator)
			append(&self[sub], name)
			fmt.sbprintf(&b, "%s=0 ", l[from:n[1]])
			from = end
		}
		if from > 0 do l = tcat(strings.to_string(b), l[from:])
	}
	if len(self) == 0 do return text
	for &l in lines {
		t := strings.trim_space(l)
		if len(t) == 0 || (t[0] != 'x' && t[0] != 'X') do continue
		names, ok := self[lower(x_line_subckt(t))]
		if !ok do continue
		add := ""
		for n in names do if !slice.contains(assigned_names(t), lower(n)) do add = tcat(add, " ", n, "={", n, "}")
		if len(add) == 0 do continue
		has_kw := strings.contains(lower(t), "params:")
		l = tcat(t, add if has_kw else tcat(" PARAMS:", add))
	}
	return strings.join(lines, "\n", context.temp_allocator)
}

// "B1 out 0 V=V(a) * 2" with its expression in braces: Xyce stops at the spaces.
@(private = "file")
bsource_braced :: proc(l: string) -> string {
	if len(l) == 0 || l[0] | 0x20 != 'b' do return l
	value := after_words(l[:inline_comment_at(l)], 3)
	if len(value) < 3 || strings.index_byte("viVI", value[0]) < 0 do return l
	e := strings.trim_left_space(value[1:])
	if len(e) == 0 || e[0] != '=' do return l
	e = strings.trim_space(e[1:])
	if strings.index_any(e, " \t") < 0 || strings.index_any(e, "{=") >= 0 do return l
	return tcat(strings.trim_suffix(strings.trim_right_space(l[:inline_comment_at(l)]), value), value[:1], "={", e, "}")
}

// A source's "PWL((0,0) (10u,5))" as the list Xyce reads, "PWL 0 0 10u 5" (its "+" lines too:
// pwl, in such a card), and "SIN(0 1)" with the frequency it wants, 0: as in ngspice, one period
// in the .tran.
@(private = "file")
source_args_read :: proc(l: string, pwl: ^bool) -> string {
	if strings.has_prefix(l, "+") {
		return tcat("+ ", strings.join(pwl_words(l[1:]), " ", context.temp_allocator)) if pwl^ else l
	}
	pwl^ = false
	if len(l) == 0 || (l[0] | 0x20 != 'v' && l[0] | 0x20 != 'i') do return l
	low := lower(l[:inline_comment_at(l)]) // (a comment's "pwl" or "sin" is none)
	at := min(len(l) - len(after_words(l, 3)), len(low)) // (the value: a name may have "sin(" in it)
	if k := strings.index(low[at:], "pwl"); k >= 0 {
		k += at + 3
		rest := strings.trim_left(low[k:], "( \t")
		if strings.has_prefix(rest, "file") || (k < len(l) && is_ident_char(l[k])) do return l
		pwl^ = true
		return tcat(l[:k], " ", strings.join(pwl_words(l[k:inline_comment_at(l)]), " ", context.temp_allocator))
	}
	if k := strings.index(low[at:], "sin"); k >= 0 {
		// LTspice's and ngspice's SINE: Xyce knows it as SIN ("Invalid DC value \"SINE\"")
		e := at + k + 3
		if e < len(low) && e + 1 < len(l) && low[e] == 'e' &&
				(l[e + 1] == '(' || l[e + 1] == ' ' || l[e + 1] == '\t') &&
				(at + k == 0 || !is_ident_char(l[at + k - 1])) {
			return source_args_read(tcat(l[:e], l[e + 1:]), pwl)
		}
		o := strings.index_byte(l[at + k:len(low)], '(')
		if o < 0 do return l
		o += at + k
		c := group_end(l, o)
		if l[c - 1] == ')' && len(pwl_words(l[o + 1:c - 1])) == 2 do return tcat(l[:c - 1], " 0", l[c - 1:])
	}
	return l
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

