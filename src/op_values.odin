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

// The operating point of a run: the voltage of every net and the current of every part of the
// schematic, printed on the drawing and listed in the waveform viewer's table of values.

Op_Value :: struct {
	expr:  string, // as it is plotted: V(out), I(R1), Ic(Q1) (owned)
	net:   string, // a voltage: its net ("": a current; owned)
	ref:   string, // a current: its part (owned) …
	pin:   int, //    … and the pin it flows into
	value: f64,
	unit:  string, // (owned)
	plot:  int, // the one-point plot it is from (a .step run has several)
}

op_values_free :: proc(r: ^Run) {op_values_delete(&r.op_values)}

op_values_delete :: proc(list: ^[dynamic]Op_Value) {
	for o in list {delete(o.expr); delete(o.net); delete(o.ref); delete(o.unit)}
	delete(list^)
	list^ = nil
}

// Whether a plot is an operating point with its values.
@(private = "file")
is_op_plot :: proc(p: ^Plot) -> bool {return p.npoints == 1 && plot_kind(p) == "op"}

// Reads the values of every net and part of sch from the run's operating points.
op_values_build :: proc(r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) {
	op_values_free(r)
	r.op_values = op_values_read(r, sch, sch, sim)
}

// The values of sch's nets and parts at the operating points of a run of circuit, which sch is, or is
// a block of (within: "X1.").
op_values_read :: proc(r: ^Run, sch, circuit: ^Schematic, sim: ^Simulator_Def, within := "") -> (
	out: [dynamic]Op_Value,
) {
	if len(sch.comps) == 0 do return
	ni: Net_Info
	add :: proc(
		out: ^[dynamic]Op_Value, r: ^Run, k: int, circuit: ^Schematic, sim: ^Simulator_Def, o: Op_Value,
	) {
		res := expr_eval(o.expr, &r.plots[k], circuit, sim, r.base)
		defer {delete(res.re); delete(res.im); delete(res.unit); delete(res.err)}
		if len(res.err) > 0 || len(res.re) == 0 do return // (not saved, or an open pin)
		v := o
		v.expr, v.net, v.ref = strings.clone(o.expr), strings.clone(o.net), strings.clone(o.ref)
		v.value, v.unit, v.plot = res.re[0], strings.clone(res.unit), k
		append(out, v)
	}
	for &p, k in r.plots {
		if !is_op_plot(&p) do continue
		if len(ni.names) == 0 do ni = nets_build(sch, S.net_prefix)
		for n in ni.names do if n != "0" {
			add(&out, r, k, circuit, sim, {expr = fmt.tprintf("V(%s%s)", within, n), net = n})
		}
		for &c in sch.comps {
			sym := symbol_find(c.sym)
			if sym == nil || sym.kind != .Part || sym.probe == .None do continue
			// a part with two pins: the current through it
			n := 1 if len(sym.pins) == 2 else len(sym.pins)
			for pin in 0 ..< n {
				add(&out, r, k, circuit, sim, {expr = comp_current_expr(&c, sym, pin, within), ref = c.ref, pin = pin})
			}
		}
	}
	return
}

// The expression for the current of a part into one of its pins (of two pins, or pin -1: through the
// part). within: the block it is in, "X1.".
comp_current_expr :: proc(c: ^Comp, sym: ^Symbol, pin: int, within := "") -> string {
	if sym == nil || len(sym.pins) <= 2 || pin < 0 do return fmt.tprintf("I(%s%s)", within, c.ref)
	pd := sym.pins[pin]
	return fmt.tprintf("I%s(%s%s)", pd.cur if len(pd.cur) > 0 else pd.name, within, c.ref)
}

// The voltage of a net at the operating point (a .step run: the last value's).
op_voltage :: proc(values: []Op_Value, net: string) -> (v: ^Op_Value, ok: bool) {
	#reverse for &o in values do if len(o.net) > 0 && strings.equal_fold(o.net, net) do return &o, true
	return nil, false
}

// The rows of an operating point in the table of values: the schematic's nets and parts, then
// the parts' own quantities the run saved (@m1[gm]). False for a plot without them.
op_value_rows :: proc(r: ^Run, k: int, out: ^[dynamic]Meas_Row) -> bool {
	p := &r.plots[k]
	n := len(out)
	for o in r.op_values {
		if o.plot != k do continue
		append(out, Meas_Row{
			name = o.expr, measure = "current" if len(o.net) == 0 else "temperature" if o.unit == DEG_C else "voltage",
			result = fmt_eng(o.value, o.unit, 5), analysis = p.name,
		})
	}
	if len(out) == n do return false
	for v in p.vecs {
		if len(v.re) == 0 || !strings.contains(v.name, "[") || v.unit == "A" do continue
		append(out, Meas_Row{name = v.name, measure = "value", result = fmt_eng(v.re[0], v.unit, 5), analysis = p.name})
	}
	return true
}

// ---------------------------------------------------------------------------
// On the schematic

// The operating point shown on d's drawing (none: nil): there is one, it is wanted (settings.edn,
// the View menu), and the circuit is still the one that was simulated (looked at again after an
// edit: op_check). as_block: of a block, what it has in the circuit it is shown in.
op_shown :: proc(d: ^Doc, as_block := true) -> []Op_Value {
	c := doc_circuit(d) if as_block else d
	values := d.run.op_values[:] if c == d else d.block.op[:]
	if len(values) == 0 || !S.show_op_values || !pref_bool("op-values", true) do return nil
	if c.op_check && d.drag.kind == .None {
		c.op_check = false
		c.op_stale = !run_current(&c.run, &c.sch, doc_source(c))
	}
	return nil if c.op_stale else values
}

// A value written on the drawing: where, and for a current the way it flows (an arrow).
@(private = "file")
Op_Label :: struct {
	r:     Rect,
	s:     string,
	col:   Color,
	arrow: [2]f32, // {} for none
}

// A current too small to tell from the simulators' own residue is written as none.
@(private = "file")
OP_CURRENT_MIN :: 1e-12

// Writes the voltages at the net labels and on the wires of unnamed nets, and the currents beside
// the parts (two pins) or at their pins, each where it covers the least of the drawing.
draw_op_values :: proc(d: ^Doc, values: []Op_Value, v: View, ni: ^Net_Info) {
	s := &d.sch
	sz := S.text_size * v.z * 0.9
	if sz < 4 do return
	last := values[len(values) - 1].plot
	taken := drawn_rects(s, v, true)
	if in_circuit(d) do for &c in s.comps do if sym := symbol_find(c.sym); sym != nil {
		if t := param_text(v, &c, sym, d.block.params); t.show do taken_add(&taken, t.r)
	}
	pins := all_pins(s)
	labels := make([dynamic]Op_Label, context.temp_allocator)
	spots := make([dynamic]Rect, context.temp_allocator)

	// --- voltages
	volts := make(map[string]string, 64, context.temp_allocator) // by net, lower case
	for o in values do if o.plot == last && len(o.net) > 0 do volts[lower(o.net)] = fmt_eng(o.value, o.unit)
	flagged := make([]bool, len(ni.names), context.temp_allocator)
	flags := make([dynamic]Flag, context.temp_allocator)
	append(&flags, ..s.flags[:])
	append(&flags, ..ni.pin_flags[:])
	for f in ni.pin_flags do taken_add(&taken, flag_rect(v, f))
	for f in flags {
		n := ni.point_net[f.pos]
		flagged[n] = true
		t, ok := volts[lower(ni.names[n])]
		if is_ground(f) || !ok do continue
		clear(&spots)
		fr := flag_rect(v, f)
		w := text_w(t, sz)
		y := fr.y + (fr.h - sz) / 2
		right, left := Rect{fr.x + fr.w + 4, y, w, sz}, Rect{fr.x - w - 4, y, w, sz}
		to_left := flag_shown(f).rot == 2
		append(
			&spots, left if to_left else right, Rect{fr.x, fr.y - sz - 2, w, sz}, Rect{fr.x, fr.y + fr.h + 2, w, sz},
			right if to_left else left,
		)
		place_label(v, &taken, &labels, spots[:], {s = t, col = th.s_op_value})
	}
	for name, n in ni.names {
		t, ok := volts[lower(name)]
		if flagged[n] || !ok do continue
		clear(&spots)
		w := text_w(t, sz)
		// its wires, the longest first
		wires := make([dynamic]Wire, context.temp_allocator)
		for wr, i in s.wires do if ni.wire_net[i] == n do append(&wires, wr)
		slice.sort_by(wires[:], proc(a, b: Wire) -> bool {return vlen(pf(a.b - a.a)) > vlen(pf(b.b - b.a))})
		for wr in wires[:min(len(wires), 4)] {
			a, b := to_scr(v, pf(wr.a)), to_scr(v, pf(wr.b))
			for at in ([]f32{0.5, 0.25, 0.75}) {
				c := a + (b - a) * at
				if wr.a.y == wr.b.y {
					append(&spots, Rect{c.x - w / 2, c.y - sz - 3, w, sz}, Rect{c.x - w / 2, c.y + 3, w, sz})
				} else do append(&spots, Rect{c.x + 4, c.y - sz / 2, w, sz}, Rect{c.x - w - 4, c.y - sz / 2, w, sz})
			}
		}
		// pins that touch, without a wire
		if len(wires) == 0 do for pr in pins do if ni.pin_net[pr.comp][pr.pin] == n {
			p := to_scr(v, pf(pr.p))
			append(
				&spots, Rect{p.x + 4, p.y - sz - 2, w, sz}, Rect{p.x + 4, p.y + 2, w, sz},
				Rect{p.x - w - 4, p.y - sz - 2, w, sz}, Rect{p.x - w - 4, p.y + 2, w, sz},
			)
			break
		}
		place_label(v, &taken, &labels, spots[:], {s = t, col = th.s_op_value})
	}

	// --- currents
	parts := make(map[string]int, 64, context.temp_allocator)
	for c, i in s.comps do parts[c.ref] = i
	for o in values {
		if o.plot != last || len(o.ref) == 0 do continue
		ci, found := parts[o.ref]
		if !found do continue
		c := &s.comps[ci]
		sym := symbol_find(c.sym)
		if sym == nil || o.pin >= len(sym.pins) do continue
		i := o.value if abs(o.value) >= OP_CURRENT_MIN else 0
		l := Op_Label{s = fmt_eng(abs(i), o.unit), col = th.s_op_current}
		w := text_w(l.s, sz) + (sz if i != 0 else 0) // (the arrow before it)
		lo, hi := comp_bounds(c, sym)
		a, b := to_scr(v, lo), to_scr(v, hi)
		p := to_scr(v, pf(comp_pin(c, sym, o.pin)))
		clear(&spots)
		into: [2]f32
		if len(sym.pins) == 2 {
			into = axis_dir(to_scr(v, pf(comp_pin(c, sym, 1))) - p)
			// under its value, over its name, then around it
			ref, val := comp_texts(v, c, sym)
			t := val.r if val.show else ref.r
			y0, y1 := t.y, t.y + t.h
			if ref.show && val.show do y0, y1 = min(ref.r.y, val.r.y), max(ref.r.y + ref.r.h, val.r.y + val.r.h)
			if ref.show || val.show {
				x := t.x + t.w / 2 - w / 2 if c.rot % 2 == 1 else (t.x if t.x > (a.x + b.x) / 2 else t.x + t.w - w)
				append(&spots, Rect{x, y1 + 2, w, sz}, Rect{x, y0 - sz - 2, w, sz}, Rect{t.x + t.w + 6, t.y, w, sz})
			}
			m := (a + b) / 2
			append(
				&spots, Rect{a.x - w - 6, m.y - sz / 2, w, sz}, Rect{b.x + 6, m.y - sz / 2, w, sz},
				Rect{m.x - w / 2, b.y + 4, w, sz}, Rect{m.x - w / 2, a.y - sz - 4, w, sz},
			)
		} else {
			if i == 0 do continue // a gate, a thermal pin: nothing flows
			// the side of the part the pin is on: the one it is nearest to
			// (a corner: its top or bottom, a transistor's collector)
			side := [4]f32{p.y - a.y, b.y - p.y, p.x - a.x, b.x - p.x}
			inward := [4][2]f32{{0, 1}, {0, -1}, {1, 0}, {-1, 0}}
			into = inward[slice.min_index(side[:])]
			if into.x != 0 {
				x := p.x - w - 4 if into.x > 0 else p.x + 4
				append(&spots, Rect{x, p.y - sz - 3, w, sz}, Rect{x, p.y + 3, w, sz})
				for k in 1 ..= 2 {
					append(
						&spots, Rect{x - into.x * f32(k) * w, p.y - sz - 3, w, sz},
						Rect{x - into.x * f32(k) * w, p.y + 3, w, sz},
					)
				}
			} else {
				y := p.y - sz - 3 if into.y > 0 else p.y + 3
				append(&spots, Rect{p.x + 5, y, w, sz}, Rect{p.x - w - 5, y, w, sz})
				for k in 1 ..= 2 {
					append(
						&spots, Rect{p.x + 5, y - into.y * f32(k) * (sz + 3), w, sz},
						Rect{p.x - w - 5, y - into.y * f32(k) * (sz + 3), w, sz},
					)
				}
			}
		}
		if i != 0 do l.arrow = into if i > 0 else -into
		place_label(v, &taken, &labels, spots[:], l)
	}

	for l in labels {
		x := l.r.x
		if l.arrow != {} {
			draw_arrow({x + sz * 0.4, l.r.y + sz / 2}, l.arrow, sz * 0.75, l.col)
			x += sz
		}
		draw_text(l.s, x, l.r.y, l.col, sz)
	}
}

// The way along the drawing's axis closest to v.
@(private = "file")
axis_dir :: proc(v: [2]f32) -> [2]f32 {
	if abs(v.x) > abs(v.y) do return {1 if v.x > 0 else -1, 0}
	return {0, 1 if v.y > 0 else -1}
}

// An arrow of length n centred on c, pointing along the axis dir.
@(private = "file")
draw_arrow :: proc(c, dir: [2]f32, n: f32, col: Color) {
	side := [2]f32{-dir.y, dir.x}
	tip, tail := c + dir * n / 2, c - dir * n / 2
	neck := c + dir * n * 0.05
	line(tail.x, tail.y, neck.x, neck.y, col, max(1, n * 0.12))
	fill_poly({tip, neck + side * n * 0.3, neck - side * n * 0.3}, col)
}

// Places a label at the first of its spots that covers nothing, else where it covers the least.
@(private = "file")
place_label :: proc(v: View, taken: ^Taken, labels: ^[dynamic]Op_Label, spots: []Rect, label: Op_Label) {
	best, least := -1, f32(0)
	seen := false
	for s, i in spots {
		if r_overlap(s, v.r) > 0 do seen = true
		covered := taken_area(taken, s)
		if best < 0 || covered < least do best, least = i, covered
		if covered == 0 do break
	}
	if best < 0 || !seen do return
	l := label
	l.r = spots[best]
	append(labels, l)
	taken_add(taken, l.r)
}
