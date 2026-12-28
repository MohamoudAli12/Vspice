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
import "core:strings"

// The waveforms popped out into their own window, a process of its own, and docked again look the
// same: what a view has beside its setup (wave_save_setup, which the schematic's file keeps too)
// goes along as the setup's :view: the zoom, cursors, markers, selection, colours … A field added
// to Wave_View or what is in it belongs in one of the two, or is worked out anew: the test
// handover_knows_every_field asks which.

// {:plot-index 0 :active 0 :sel [0 0 0] … :panes [{:colors [0 1] :y [y0 y1 …]} …]}
wave_view_state :: proc(w: ^Wave_View) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b, "{{:plot-index %d :active %d :chosen %v :table %d :next-color %d :sel [%d %d %d]", w.plot_idx, w.active,
		w.chosen, w.table, w.next_color, w.sel.pane, w.sel.trace, w.sel.run,
	)
	axis_state(&b, &w.axis)
	if w.cbox_set do nums_state(&b, "cursor-box", f64(w.cbox_pos.x), f64(w.cbox_pos.y), f64(w.cbox_w))
	for c, k in w.cursors do if c.on {
		nums_state(&b, CURSOR_KEYS[k], c.x, f64(c.pane), f64(c.trace), f64(c.run))
	}
	strings.write_string(&b, " :markers [")
	for m in w.markers do nums_state(&b, "", m.x, f64(m.pane), f64(m.trace), f64(m.run))
	strings.write_string(&b, "] :panes [")
	for &p in w.panes {
		strings.write_string(&b, "{:colors [")
		for t in p.traces do fmt.sbprintf(&b, " %d", t.color)
		strings.write_byte(&b, ']')
		if !p.auto_y do nums_state(&b, "y", p.y0, p.y1, p.r0, p.r1, p.p0, p.p1)
		if p.fft != nil do axis_state(&b, &p.fft.ax)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "]}")
	return strings.to_string(b)
}

@(private = "file")
CURSOR_KEYS := [2]string{"cursor-1", "cursor-2"}

// " :key [1 2.5 nil]": every digit of each; nil for one that is no number (a cursor not placed yet).
@(private = "file")
nums_state :: proc(b: ^strings.Builder, key: string, vals: ..f64) {
	if len(key) > 0 do fmt.sbprintf(b, " :%s", key)
	strings.write_string(b, " [")
	for v, i in vals {
		if i > 0 do strings.write_byte(b, ' ')
		if math.is_nan(v) || math.is_inf(v) do strings.write_string(b, "nil")
		else do fmt.sbprintf(b, "%.17g", v)
	}
	strings.write_byte(b, ']')
}

@(private = "file")
axis_state :: proc(b: ^strings.Builder, ax: ^X_Axis) {
	if !ax.auto_x do nums_state(b, "x", ax.x0, ax.x1)
	if ax.x_step > 0 do nums_state(b, "x-step", ax.x_step)
	if len(ax.history) == 0 do return
	strings.write_string(b, " :history [")
	for h in ax.history do nums_state(b, "", h[0], h[1], h[2], h[3], h[4], h[5])
	strings.write_byte(b, ']')
}

// The numbers at key of v (at v itself: ""), n of them: false when they are not there.
@(private = "file")
nums_read :: proc(v: Edn, key: string, out: []f64) -> bool {
	l := v
	if len(key) > 0 do l = edn_get(v, key) or_return
	if !edn_is_coll(l) || len(l.items) != len(out) do return false
	for x, i in l.items do out[i] = edn_num(x) if edn_is_num(x) else math.nan_f64()
	return true
}

@(private = "file")
axis_read :: proc(v: Edn, ax: ^X_Axis) {
	x: [2]f64
	ax.auto_x = !nums_read(v, "x", x[:]) || math.is_nan(x[0]) || math.is_nan(x[1])
	if !ax.auto_x do ax.x0, ax.x1 = x[0], x[1]
	step: [1]f64
	ax.x_step = step[0] if nums_read(v, "x-step", step[:]) && step[0] > 0 else 0
	clear(&ax.history)
	if hl, ok := edn_get(v, "history"); ok && edn_is_coll(hl) do for item in hl.items {
		h: [6]f64
		if nums_read(item, "", h[:]) do append(&ax.history, h)
	}
}

// wave_view_state's back, into a view with that setup's panes and traces: what names a pane or
// trace it does not have is left out.
wave_view_state_load :: proc(w: ^Wave_View, v: Edn) {
	int_of :: proc(v: Edn, key: string) -> int {return int(edn_num(edn_get(v, key) or_else Edn{}))}
	has :: proc(w: ^Wave_View, pane, trace: int) -> bool {
		return pane >= 0 && pane < len(w.panes) && trace >= 0 && trace < len(w.panes[pane].traces)
	}
	w.plot_idx = max(-1, int_of(v, "plot-index"))
	w.active = clamp(int_of(v, "active"), 0, max(0, len(w.panes) - 1))
	w.chosen = edn_bool(v, "chosen")
	w.table = clamp(int_of(v, "table"), TABLE_NONE, TABLE_VALUES)
	sel: [3]f64
	w.sel = SEL_NONE
	if nums_read(v, "sel", sel[:]) && has(w, int(sel[0]), int(sel[1])) {
		w.sel = {int(sel[0]), int(sel[1]), max(0, int(sel[2]))}
	}
	axis_read(v, &w.axis)
	box: [3]f64
	w.cbox_set = nums_read(v, "cursor-box", box[:])
	if w.cbox_set do w.cbox_pos, w.cbox_w = {f32(box[0]), f32(box[1])}, f32(box[2])
	at: [4]f64
	for &c, k in w.cursors {
		c = {}
		if !nums_read(v, CURSOR_KEYS[k], at[:]) || int(at[1]) < 0 || int(at[1]) >= len(w.panes) do continue
		// (on no trace: -1, its trace was deleted)
		tr := int(at[2]) if has(w, int(at[1]), int(at[2])) else -1
		c = {true, at[0], int(at[1]), tr, max(0, int(at[3]))}
	}
	clear(&w.markers)
	if ml, ok := edn_get(v, "markers"); ok && edn_is_coll(ml) do for item in ml.items {
		if !nums_read(item, "", at[:]) || !has(w, int(at[1]), int(at[2])) do continue
		append(&w.markers, Marker{pane = int(at[1]), trace = int(at[2]), run = max(0, int(at[3])), x = at[0]})
	}
	if pl, ok := edn_get(v, "panes"); ok && edn_is_coll(pl) do for item, i in pl.items {
		if i >= len(w.panes) do break
		p := &w.panes[i]
		if cl, has_c := edn_get(item, "colors"); has_c && edn_is_coll(cl) {
			for c, k in cl.items do if k < len(p.traces) do p.traces[k].color = max(0, int(edn_num(c)))
		}
		y: [6]f64
		p.auto_y = !nums_read(item, "y", y[:])
		if !p.auto_y do p.y0, p.y1, p.r0, p.r1, p.p0, p.p1 = y[0], y[1], y[2], y[3], y[4], y[5]
		if p.fft != nil do axis_read(item, &p.fft.ax)
	}
	w.next_color = max(0, int_of(v, "next-color"))
}
