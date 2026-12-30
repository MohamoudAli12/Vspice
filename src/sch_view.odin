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
import "core:slice"
import rl "vendor:raylib"

// The schematic editor: drawing and mouse interaction.

View :: struct {
	r:      Rect,
	c:      [2]f32, // screen centre
	cam:    [2]f32,
	z:      f32, // pixels per schematic unit
}

view_of :: proc(d: ^Doc, r: Rect) -> View {
	return {r = r, c = {r.x + r.w / 2, r.y + r.h / 2}, cam = d.cam, z = d.zoom * ui_scale}
}

to_scr :: proc(v: View, p: [2]f32) -> [2]f32 {return v.c + (p - v.cam) * v.z}
to_sch :: proc(v: View, s: [2]f32) -> [2]f32 {return v.cam + (s - v.c) / v.z}

line_w :: proc(v: View, base: f32) -> f32 {return max(1, base * ui_scale * clampf32(v.z / ui_scale / 1.5, 0.6, 2.2))}

// ---------------------------------------------------------------------------
// Symbols

// phase_on: the part's phase option (Phase_Def) is on: its :phase-on graphics are drawn, else
// its :phase-off ones.
draw_symbol_gfx :: proc(v: View, sym: ^Symbol, pos: P, rot: u8, mirror: bool, col: Color, lw: f32, phase_on := false) {
	symbol_ready(sym)
	X :: proc(v: View, pos: P, rot: u8, mirror: bool, p: [2]f32) -> rl.Vector2 {
		s := to_scr(v, xform_f(pos, rot, mirror, p))
		return {s.x, s.y}
	}
	body := th.s_symbol_fill
	// an item's own colour, unless the part is marked (selected, under the mouse, being placed)
	base, col := col, col
	marked := col == th.s_select || col == th.s_hover || col == th.s_placing
	for g in sym.gfx {
		if g.phase == (.Off if phase_on else .On) do continue
		col = g.color if g.color[3] > 0 && !marked else base
		switch g.kind {
		case .Line:
			if len(g.pts) == 2 && g.pts[0] == g.pts[1] do continue
			pts := make([]rl.Vector2, len(g.pts), context.temp_allocator)
			for p, i in g.pts do pts[i] = X(v, pos, rot, mirror, p)
			for i in 1 ..< len(pts) do line(pts[i - 1].x, pts[i - 1].y, pts[i].x, pts[i].y, col, lw)
			for i in 1 ..< len(pts) - 1 do disc(pts[i], lw / 2, col)
		case .Poly:
			pts := make([]rl.Vector2, len(g.pts), context.temp_allocator)
			for p, i in g.pts do pts[i] = X(v, pos, rot, mirror, p)
			fc := col if g.fill == .Line_Color else body
			if g.fill != .None && fc[3] > 0 do fill_poly(pts, fc)
			for i in 0 ..< len(pts) {
				a, b := pts[i], pts[(i + 1) % len(pts)]
				line(a.x, a.y, b.x, b.y, col, lw)
			}
		case .Rect:
			a := X(v, pos, rot, mirror, g.pts[0])
			b := X(v, pos, rot, mirror, g.pts[1])
			rr := Rect{min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y)}
			if g.fill == .Line_Color || (rr.w < 6 || rr.h < 6) do fill(rr, col)
			else {
				if g.fill == .Body && body[3] > 0 do fill(rr, body)
				stroke(rr, col, lw)
			}
		case .Circle:
			c := X(v, pos, rot, mirror, g.pts[0])
			rad := g.r * v.z
			if g.fill == .Line_Color do disc(c, rad, col)
			else {
				if body[3] > 0 do disc(c, rad, body)
				ring(c, rad, lw, col)
			}
		case .Arc:
			n := 16
			prev: rl.Vector2
			for i in 0 ..= n {
				a := math.to_radians(g.a0 + (g.a1 - g.a0) * f32(i) / f32(n))
				p := g.pts[0] + {g.r * math.cos(a), g.r * math.sin(a)}
				s := X(v, pos, rot, mirror, p)
				if i > 0 do line(prev.x, prev.y, s.x, s.y, col, lw)
				prev = s
			}
		case .Text:
			s := X(v, pos, rot, mirror, g.pts[0])
			sz := g.size * v.z
			if sz >= 4 do draw_text(g.text, s.x, s.y - sz / 2, col, sz)
		}
	}
}

// Where a part's name and value are written (screen rectangles), kept upright.
Comp_Text :: struct {
	r:    Rect,
	s:    string,
	show: bool,
}

// Where a part's name and value are written: their usual place, moved by where the user
// dragged them.
comp_texts :: proc(v: View, c: ^Comp, sym: ^Symbol) -> (ref, val: Comp_Text) {
	ref, val = comp_texts_usual(v, c, sym)
	ref.r.x += f32(c.ref_off.x) * v.z
	ref.r.y += f32(c.ref_off.y) * v.z
	val.r.x += f32(c.val_off.x) * v.z
	val.r.y += f32(c.val_off.y) * v.z
	return
}

@(private = "file")
comp_texts_usual :: proc(v: View, c: ^Comp, sym: ^Symbol) -> (ref, val: Comp_Text) {
	sz := S.text_size * v.z
	if sz < 5 do return
	ref.s, ref.show = c.ref, S.show_refs
	val.s, val.show = value_with_unit(c.value, sym.unit), S.show_values && len(c.value) > 0
	// a name and its parameters: the name alone, unless the part shows them
	if !c.show_params do if name, ok := value_named_params(c.value); ok do val.s = name
	if len(val.s) > 40 do val.s = tcat(val.s[:38], "…")
	lo, hi := comp_bounds(c, sym)
	a, b := to_scr(v, lo), to_scr(v, hi)
	if c.rot % 2 == 1 {
		// horizontal part: name above, value below
		cx := (a.x + b.x) / 2
		rw, vw := text_w(ref.s, sz), text_w(val.s, sz)
		ref.r = {cx - rw / 2, a.y - sz - 2, rw, sz}
		val.r = {cx - vw / 2, b.y + 2, vw, sz}
		return
	}
	centre := comp_xf(c, (sym.lo + sym.hi) / 2)
	place :: proc(v: View, c: ^Comp, at: [2]f32, centre: [2]f32, s: string, sz: f32) -> Rect {
		p := comp_xf(c, at)
		sp := to_scr(v, p)
		w := text_w(s, sz)
		x := sp.x
		if p.x < centre.x - 1 do x -= w
		return {x, sp.y - sz / 2, w, sz}
	}
	ref_at := sym.ref_at if sym.has_ref_at else [2]f32{sym.hi.x + 8, (sym.lo.y + sym.hi.y) / 2 - 10}
	val_at := sym.value_at if sym.has_value_at else [2]f32{sym.hi.x + 8, (sym.lo.y + sym.hi.y) / 2 + 10}
	ref.r = place(v, c, ref_at, centre, ref.s, sz)
	val.r = place(v, c, val_at, centre, val.s, sz)
	return
}

draw_comp_texts :: proc(v: View, c: ^Comp, sym: ^Symbol, col_ref, col_val: Color) {
	ref, val := comp_texts(v, c, sym)
	if ref.show do draw_text(ref.s, ref.r.x, ref.r.y, col_ref, ref.r.h)
	if val.show do draw_text(val.s, val.r.x, val.r.y, col_val, val.r.h)
}

// After the value of a part of a block, "{Rf}", what it is in the circuit the block is shown in.
param_text :: proc(v: View, c: ^Comp, sym: ^Symbol, params: map[string]f64) -> (t: Comp_Text) {
	_, val := comp_texts(v, c, sym)
	if !val.show || !strings.contains_rune(val.s, '{') do return
	x := param_value_shown(c.value, sym.unit, params)
	if len(x) == 0 do return
	if len(x) > 40 do x = tcat(x[:38], "…")
	t.s, t.show = tcat(" = ", x), true
	t.r = {val.r.x + val.r.w, val.r.y, text_w(t.s, val.r.h), val.r.h}
	return
}

// The part name or value text under the mouse (field 1 name, 2 value).
comp_text_at :: proc(d: ^Doc, v: View, m: [2]f32) -> (ci: int, field: u8) {
	for i := len(d.sch.comps) - 1; i >= 0; i -= 1 {
		c := &d.sch.comps[i]
		sym := symbol_find(c.sym)
		if sym == nil || sym.kind != .Part do continue
		ref, val := comp_texts(v, c, sym)
		grow :: proc(r: Rect) -> Rect {return {r.x - 3, r.y - 2, r.w + 6, r.h + 4}}
		if val.show && r_contains(grow(val.r), m) do return i, 2
		if ref.show && r_contains(grow(ref.r), m) do return i, 1
	}
	return -1, 0
}

// Editing a part's name or value where it is written (double-click on the text).
inline_start :: proc(d: ^Doc, ci: int, field: u8) {
	d.inline = {ci = ci, field = field}
	focus_field("sch.inline")
}

// Typing a text where it goes: ti, the text edited; -1 a new directive, at the mouse (the
// middle of the view when the mouse is elsewhere), starting with ".".
inline_text :: proc(d: ^Doc, ti: int) {
	d.inline = {ci = -1, ti = ti, field = 3, at_mouse = ti < 0}
	focus_field("sch.inline")
}

@(private = "file")
draw_inline_edit :: proc(d: ^Doc, v: View, over: bool, msnap: P) {
	in_ := &d.inline
	if in_.field == 0 do return
	if in_.field == 3 {
		draw_inline_text(d, v, over, msnap)
		return
	}
	if in_.ci < 0 || in_.ci >= len(d.sch.comps) {
		in_.field = 0
		return
	}
	c := &d.sch.comps[in_.ci]
	sym := symbol_find(c.sym)
	if sym == nil {
		in_.field = 0
		return
	}
	ref, val := comp_texts(v, c, sym)
	t := val if in_.field == 2 else ref
	init := c.value if in_.field == 2 else c.ref
	focused := field_focused("sch.inline")
	h := fs() + 10
	w := max(text_w(string(ui.edit_buf[:]) if focused else init) + 30, 140 * ui_scale)
	r := Rect{t.r.x - 6, t.r.y + t.r.h / 2 - h / 2, w, h}
	in_.r = r
	commit, cancelled, text := edit_field("sch.inline", r, init)
	if in_.field == 2 do syntax_hint("sch.inline")
	if commit {
		ns := strings.trim_space(text)
		old := c.value if in_.field == 2 else c.ref
		if ns != old && (len(ns) > 0 || in_.field == 2) {
			doc_push_undo(d)
			if in_.field == 2 do comp_set_value(c, ns)
			else do set_str(&c.ref, ns)
		}
		in_.field = 0
	} else if cancelled || (focused && !field_focused("sch.inline")) {
		in_.field = 0
	}
}

// A text edited where it is (inline_text): in its place and size, the syntax hint under the
// cursor of a directive. Emptied, an existing text is deleted.
@(private = "file")
draw_inline_text :: proc(d: ^Doc, v: View, over: bool, msnap: P) {
	in_ := &d.inline
	s := &d.sch
	if in_.ti >= len(s.texts) {
		in_.field = 0
		return
	}
	if in_.at_mouse {
		in_.at = msnap if over else snap_to(d.cam, S.grid)
		in_.at_mouse = false
	}
	t := s.texts[in_.ti] if in_.ti >= 0 else Text{pos = in_.at, text = ".", directive = true}
	focused := field_focused("sch.inline")
	sz := max(S.text_size * v.z, fs(0.85))
	lh := sz + 3
	pad := [2]f32{6, 4} * ui_scale
	shown := string(ui.edit_buf[:]) if focused else t.text
	w: f32 = 0
	lines := split_lines(shown)
	for l in lines do w = max(w, mono_w(l, sz) if t.directive else text_w(l, sz))
	p := to_scr(v, pf(t.pos))
	r := Rect{p.x - pad.x, p.y - pad.y, max(w + 2 * pad.x + sz, 160 * ui_scale), f32(len(lines)) * lh + 2 * pad.y}
	in_.r = r
	commit, cancelled, text := edit_lines("sch.inline", r, t.text, sz, lh, pad, t.directive)
	if t.directive do syntax_hint("sch.inline")
	if commit {
		ns := strings.trim_right_space(text)
		empty := len(strings.trim_space(ns)) == 0 || (in_.ti < 0 && strings.trim_space(ns) == ".")
		if in_.ti < 0 {
			if !empty {
				doc_push_undo(d)
				sch_select_all(d, false)
				append(&s.texts, Text{pos = t.pos, text = strings.clone(ns), directive = true, sel = true})
			}
		} else if ns != t.text {
			doc_push_undo(d)
			if empty {
				delete(s.texts[in_.ti].text)
				ordered_remove(&s.texts, in_.ti)
			} else do set_str(&s.texts[in_.ti].text, ns)
		}
		in_.field = 0
	} else if cancelled || (focused && !field_focused("sch.inline")) {
		in_.field = 0
	}
}

// A flag where the layout puts it (flag_shown), with the lead to it.
draw_flag :: proc(v: View, flag: Flag, col: Color, lw: f32) {
	f := flag_shown(flag)
	p := to_scr(v, pf(f.pos))
	if f.pos != flag.pos {
		a := to_scr(v, pf(flag.pos))
		line(a.x, a.y, p.x, p.y, col, lw)
		disc(p, lw / 2, col)
	}
	if is_ground(f) {
		if g := symbol_find("ground"); g != nil do draw_symbol_gfx(v, g, f.pos, f.rot, false, col, lw)
		return
	}
	sz := S.text_size * v.z
	if sz < 4 do return
	r, tip := label_tag(v, f)
	line(p.x, p.y, tip.x, tip.y, col, lw)
	pad := sz * LABEL_PAD
	if f.port != .None {
		pts, at := port_shape(r, f, sz)
		fill_poly(pts[:len(pts) - 1], alpha(th.s_bg, 220))
		polyline(pts, max(1, lw * 0.7), col)
		draw_text(f.name, at.x + pad, at.y + pad / 2, col, sz)
		return
	}
	fill_round(r, alpha(th.s_bg, 220), 3)
	stroke_round(r, col, 3, max(1, lw * 0.7))
	draw_text(f.name, r.x + pad, r.y + pad / 2, col, sz)
}

// Which ends of a port's tag are pointed: the one at its net (in), the other one (out).
@(private = "file")
port_points :: proc(p: Port_Kind) -> (near, far: bool) {return p == .In || p == .Inout, p == .Out || p == .Inout}

// The length of a port tag's point.
@(private = "file")
port_point_len :: proc(sz: f32) -> f32 {return sz * (1 + LABEL_PAD) / 2}

// The outline (closed) of a port's tag in its box r, and the corner its text starts from.
@(private = "file")
port_shape :: proc(r: Rect, f: Flag, sz: f32) -> (pts: [][2]f32, at: [2]f32) {
	near, far := port_points(f.port)
	q := port_point_len(sz)
	// pointed at the low end (left, top) and at the high end (right, bottom)
	a, b := near, far
	if f.rot % 4 >= 2 do a, b = far, near
	upright := f.rot % 2 == 1
	// along the lead (u) and across it (v)
	lo, hi := [2]f32{r.x, r.y}, [2]f32{r.x + r.w, r.y + r.h}
	if upright do lo, hi = lo.yx, hi.yx
	mid := (lo.y + hi.y) / 2
	out := make([dynamic][2]f32, context.temp_allocator)
	if a do append(&out, [2]f32{lo.x, mid})
	append(&out, [2]f32{lo.x + (q if a else 0), lo.y}, [2]f32{hi.x - (q if b else 0), lo.y})
	if b do append(&out, [2]f32{hi.x, mid})
	append(&out, [2]f32{hi.x - (q if b else 0), hi.y}, [2]f32{lo.x + (q if a else 0), hi.y})
	append(&out, out[0])
	at = {lo.x + (q if a else 0), lo.y}
	if upright {
		for &p in out do p = p.yx
		at = at.yx
	}
	return out[:], at
}

// The space around a label's text in its tag, of the text's size.
@(private = "file")
LABEL_PAD :: 0.3

// A label's tag at its point (f as shown), and where the line from the point meets the tag.
label_tag :: proc(v: View, f: Flag) -> (r: Rect, tip: [2]f32) {
	p := to_scr(v, pf(f.pos))
	sz := S.text_size * v.z
	h := sz * (1 + LABEL_PAD)
	w := text_w(f.name, sz) + 2 * sz * LABEL_PAD
	near, far := port_points(f.port)
	points := port_point_len(sz) * f32(int(near) + int(far))
	if f.rot % 2 == 0 do w += points
	switch f.rot % 4 {
	case 2: return {p.x - w - h / 2, p.y - h / 2, w, h}, {p.x - h / 2, p.y}
	case 1: return {p.x - w / 2, p.y + h / 2, w, h + points}, {p.x, p.y + h / 2}
	case 3: return {p.x - w / 2, p.y - h * 1.5 - points, w, h + points}, {p.x, p.y - h / 2}
	}
	return {p.x + h / 2, p.y - h / 2, w, h}, {p.x + h / 2, p.y}
}

// The box of a flag where it is drawn (without its lead), to click on.
flag_rect :: proc(v: View, flag: Flag) -> Rect {
	f := flag_shown(flag)
	p := to_scr(v, pf(f.pos))
	if is_ground(f) {
		// the lead and the triangle (below the pin, then turned with the symbol), not the pin
		a := to_scr(v, pf(xform_p(f.pos, f.rot, false, {-20, 3})))
		b := to_scr(v, pf(xform_p(f.pos, f.rot, false, {20, 38})))
		return {min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}
	}
	if f.port != .None {
		r, _ := label_tag(v, f)
		lo, hi := [2]f32{min(r.x, p.x), min(r.y, p.y)}, [2]f32{max(r.x + r.w, p.x), max(r.y + r.h, p.y)}
		return {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
	}
	sz := S.text_size * v.z
	tw := text_w(f.name, sz)
	h := sz * 1.3
	switch f.rot % 4 {
	case 2: return {p.x - tw - h * 1.2, p.y - h / 2, tw + h * 1.2, h}
	case 1: return {p.x - tw / 2 - 4, p.y, tw + 8, h * 1.6}
	case 3: return {p.x - tw / 2 - 4, p.y - h * 1.6, tw + 8, h * 1.6}
	}
	return {p.x - 4, p.y - h / 2, tw + h * 1.2, h}
}

text_rect :: proc(v: View, t: Text) -> Rect {
	sz := S.text_size * v.z
	lines := split_lines(t.text)
	w: f32 = 0
	for l in lines do w = max(w, mono_w(l, sz) if t.directive else text_w(l, sz))
	p := to_scr(v, pf(t.pos))
	return {p.x, p.y, max(w, 10), f32(len(lines)) * (sz + 3)}
}

draw_text_item :: proc(v: View, t: Text, col: Color) {
	sz := S.text_size * v.z
	if sz < 4 do return
	p := to_scr(v, pf(t.pos))
	for l, i in split_lines(t.text) {
		y := p.y + f32(i) * (sz + 3)
		if t.directive do draw_mono(l, p.x, y, col, sz)
		else do draw_text(l, p.x, y, col, sz)
	}
}

// ---------------------------------------------------------------------------
// Hit testing

Hit_Kind :: enum u8 {None, Comp, Wire, Flag, Text}

Hit :: struct {
	kind: Hit_Kind,
	idx:  int,
}

sch_hit :: proc(d: ^Doc, v: View, m: [2]f32) -> Hit {
	s := &d.sch
	p := to_sch(v, m)
	tol := 6 / v.z
	best_w, bw := f32(1e9), -1
	for w, i in s.wires {
		dd := seg_dist(p, pf(w.a), pf(w.b))
		if dd < best_w {best_w = dd; bw = i}
	}
	// a ground's whole body first: the wire to it runs right up to its lead
	for i := len(s.flags) - 1; i >= 0; i -= 1 {
		if is_ground(s.flags[i]) && r_contains(flag_rect(v, s.flags[i]), m) do return {.Flag, i}
	}
	if bw >= 0 && best_w <= tol * 0.8 do return {.Wire, bw}
	for i := len(s.texts) - 1; i >= 0; i -= 1 do if r_contains(text_rect(v, s.texts[i]), m) do return {.Text, i}
	for i := len(s.flags) - 1; i >= 0; i -= 1 do if r_contains(flag_rect(v, s.flags[i]), m) do return {.Flag, i}
	best_area, bc := f32(1e18), -1
	for &c, i in s.comps {
		lo, hi := comp_box(&c)
		lo -= 4
		hi += 4
		if p.x >= lo.x && p.x <= hi.x && p.y >= lo.y && p.y <= hi.y {
			area := (hi.x - lo.x) * (hi.y - lo.y)
			if area < best_area {best_area = area; bc = i}
		}
	}
	if bc >= 0 do return {.Comp, bc}
	if bw >= 0 && best_w <= tol do return {.Wire, bw}
	return {}
}

// Net index at the mouse (wire, pin or flag), -1 if none.
net_at :: proc(d: ^Doc, v: View, ni: ^Net_Info, m: [2]f32) -> int {
	p := to_sch(v, m)
	tol := 7 / v.z
	for w, i in d.sch.wires do if seg_dist(p, pf(w.a), pf(w.b)) <= tol do return ni.wire_net[i]
	for pr in all_pins(&d.sch) {
		if vlen(pf(pr.p) - p) <= tol * 1.3 do return ni.pin_net[pr.comp][pr.pin]
	}
	for f, i in d.sch.flags do if r_contains(flag_rect(v, f), m) do return ni.flag_net[i]
	for f in ni.pin_flags do if r_contains(flag_rect(v, f), m) do return ni.point_net[f.pos]
	return -1
}

// A point where a new wire would connect (pin, wire, flag).
is_connection :: proc(s: ^Schematic, p: P) -> bool {
	for w in s.wires do if on_segment(p, w.a, w.b) do return true
	for f in s.flags do if f.pos == p do return true
	for pr in all_pins(s) do if pr.p == p do return true
	return false
}

// ---------------------------------------------------------------------------
// Selection and edits

sch_select_all :: proc(d: ^Doc, on: bool) {
	for &c in d.sch.comps do c.sel = on
	for &w in d.sch.wires do w.sel = on
	for &f in d.sch.flags do f.sel = on
	for &t in d.sch.texts do t.sel = on
}

sel_count :: proc(s: ^Schematic) -> int {
	n := 0
	for c in s.comps do if c.sel do n += 1
	for w in s.wires do if w.sel do n += 1
	for f in s.flags do if f.sel do n += 1
	for t in s.texts do if t.sel do n += 1
	return n
}

// Whether the item is still there (an index kept from an earlier frame).
hit_valid :: proc(s: ^Schematic, h: Hit) -> bool {
	switch h.kind {
	case .Comp: return h.idx < len(s.comps)
	case .Wire: return h.idx < len(s.wires)
	case .Flag: return h.idx < len(s.flags)
	case .Text: return h.idx < len(s.texts)
	case .None:
	}
	return true
}

hit_selected :: proc(s: ^Schematic, h: Hit) -> bool {
	switch h.kind {
	case .Comp: return s.comps[h.idx].sel
	case .Wire: return s.wires[h.idx].sel
	case .Flag: return s.flags[h.idx].sel
	case .Text: return s.texts[h.idx].sel
	case .None:
	}
	return false
}

hit_set_sel :: proc(s: ^Schematic, h: Hit, on: bool) {
	switch h.kind {
	case .Comp: s.comps[h.idx].sel = on
	case .Wire: s.wires[h.idx].sel = on
	case .Flag: s.flags[h.idx].sel = on
	case .Text: s.texts[h.idx].sel = on
	case .None:
	}
}

sch_delete_selection :: proc(d: ^Doc) {
	if sel_count(&d.sch) == 0 do return
	doc_push_undo(d)
	s := &d.sch
	for i := len(s.comps) - 1; i >= 0; i -= 1 do if s.comps[i].sel {
		comp_free(&s.comps[i])
		ordered_remove(&s.comps, i)
	}
	for i := len(s.wires) - 1; i >= 0; i -= 1 do if s.wires[i].sel do ordered_remove(&s.wires, i)
	for i := len(s.flags) - 1; i >= 0; i -= 1 {
		if s.flags[i].sel {delete(s.flags[i].name); ordered_remove(&s.flags, i)}
	}
	for i := len(s.texts) - 1; i >= 0; i -= 1 {
		if s.texts[i].sel {delete(s.texts[i].text); ordered_remove(&s.texts, i)}
	}
	wires_cleanup(s)
}

// Copy of the selected items (whole schematic structure, sel kept).
sch_selection :: proc(s: ^Schematic) -> Schematic {
	r: Schematic
	r.comps = make([dynamic]Comp)
	r.wires = make([dynamic]Wire)
	r.flags = make([dynamic]Flag)
	r.texts = make([dynamic]Text)
	for c in s.comps do if c.sel do append(&r.comps, comp_clone(c))
	for w in s.wires do if w.sel do append(&r.wires, w)
	for f in s.flags do if f.sel do append(&r.flags, flag_clone(f))
	for t in s.texts {
		if t.sel {
			append(&r.texts, Text{pos = t.pos, text = strings.clone(t.text), directive = t.directive, sel = true})
		}
	}
	return r
}

// Deep copy that keeps the selection.
sch_copy_full :: proc(s: ^Schematic) -> Schematic {
	r: Schematic
	r.comps = make([dynamic]Comp)
	r.wires = make([dynamic]Wire)
	r.flags = make([dynamic]Flag)
	r.texts = make([dynamic]Text)
	for c in s.comps do append(&r.comps, comp_clone(c))
	for w in s.wires do append(&r.wires, w)
	for f in s.flags do append(&r.flags, flag_clone(f))
	for t in s.texts {
		append(&r.texts, Text{pos = t.pos, text = strings.clone(t.text), directive = t.directive, sel = t.sel})
	}
	r.simulator = strings.clone(s.simulator)
	r.waves = strings.clone(s.waves)
	embedded_copy(&r, s)
	return r
}

sch_copy :: proc(d: ^Doc) {
	if sel_count(&d.sch) == 0 do return
	sel := sch_selection(&d.sch)
	// with the copies the selected parts need: another schematic, or computer, may lack them
	embedded_copy(&sel, &d.sch)
	sch_embed(&sel, dir_of(d.path))
	text := sch_to_edn(&sel)
	sch_free(&sel)
	set_str(&app.clipboard, text)
	rl.SetClipboardText(cstr(text))
	status("copied")
}

sch_paste_start :: proc(d: ^Doc, fallback: string) {
	text := string(rl.GetClipboardText())
	if !strings.contains(text, ":vspice-schematic") do text = fallback
	s, err := sch_from_edn(text)
	if len(err) > 0 || (len(s.comps) + len(s.wires) + len(s.flags) + len(s.texts)) == 0 {
		status("nothing to paste", true)
		return
	}
	sch_free(&d.paste)
	d.paste = s
	register_embedded_symbols(&d.paste, d.path)
	lo, hi, _ := sch_bounds(&s)
	d.paste_anchor = snap_to((lo + hi) / 2, S.grid)
	tool_set(d, .Paste)
}

// Point p rotated a quarter turn clockwise about c.
rot_about :: proc(p, c: P) -> P {return {c.x - (p.y - c.y), c.y + (p.x - c.x)}}

// Rotates (or mirrors) the selection about its centre.
@(private = "file")
transform_selection :: proc(s: ^Schematic, mirror: bool) {
	lo := [2]f32{1e9, 1e9}
	hi := [2]f32{-1e9, -1e9}
	add :: proc(lo, hi: ^[2]f32, p: [2]f32) {
		lo^ = {min(lo.x, p.x), min(lo.y, p.y)}
		hi^ = {max(hi.x, p.x), max(hi.y, p.y)}
	}
	for &c in s.comps do if c.sel {
		a, b := comp_box(&c)
		add(&lo, &hi, a); add(&lo, &hi, b)
	}
	for w in s.wires do if w.sel {add(&lo, &hi, pf(w.a)); add(&lo, &hi, pf(w.b))}
	for f in s.flags do if f.sel do add(&lo, &hi, pf(f.pos))
	for t in s.texts do if t.sel do add(&lo, &hi, pf(t.pos))
	if lo.x > hi.x do return
	c := snap_to((lo + hi) / 2, S.grid)
	tf :: proc(p, c: P, mirror: bool) -> P {
		if mirror do return {2 * c.x - p.x, p.y}
		return rot_about(p, c)
	}
	for &x in s.comps do if x.sel {
		x.ref_off, x.val_off = {}, {}
		x.pos = tf(x.pos, c, mirror)
		if mirror {
			x.rot = (4 - x.rot) % 4
			x.mirror = !x.mirror
		} else do x.rot = (x.rot + 1) % 4
	}
	for &w in s.wires do if w.sel {w.a = tf(w.a, c, mirror); w.b = tf(w.b, c, mirror)}
	for &f in s.flags do if f.sel {
		f.pos = tf(f.pos, c, mirror)
		if mirror {if f.rot % 2 == 0 do f.rot = (f.rot + 2) % 4} else do f.rot = (f.rot + 1) % 4
	}
	for &t in s.texts do if t.sel do t.pos = tf(t.pos, c, mirror)
}

// The selection rotated or mirrored where it is (undo).
@(private = "file")
turn_selection :: proc(d: ^Doc, mirror: bool) {
	if sel_count(&d.sch) == 0 do return
	doc_push_undo(d)
	was := sch_copy_full(&d.sch)
	defer sch_free(&was)
	transform_selection(&d.sch, mirror)
	cut_wires_at_moved(&d.sch, &was)
	wires_cleanup(&d.sch)
}

// The selected parts, moved from where they are in `was`, go in series with the wires they are
// on now. Only wires that were there already count, not those that moved along.
@(private = "file")
cut_wires_at_moved :: proc(s, was: ^Schematic) {
	if !S.cut_through do return
	under := make([dynamic]Wire, context.temp_allocator)
	for w in was.wires do if !w.sel do append(&under, w)
	for c, i in s.comps do if c.sel do cut_wires_at_part(s, i, under[:], was, i)
}

sch_rotate :: proc(d: ^Doc) {
	#partial switch d.tool {
	case .Place: d.place_rot = (d.place_rot + 1) % 4
	case .Paste:
		sch_select_all_in(&d.paste)
		transform_selection(&d.paste, false)
	case:
		turn_selection(d, false)
	}
}

sch_mirror :: proc(d: ^Doc) {
	#partial switch d.tool {
	case .Place:
		d.place_mirror = !d.place_mirror
	case .Paste:
		sch_select_all_in(&d.paste)
		transform_selection(&d.paste, true)
	case:
		turn_selection(d, true)
	}
}

sch_select_all_in :: proc(s: ^Schematic) {
	for &c in s.comps do c.sel = true
	for &w in s.wires do w.sel = true
	for &f in s.flags do f.sel = true
	for &t in s.texts do t.sel = true
}

sch_edit_selected :: proc(d: ^Doc) {
	s := &d.sch
	for c, i in s.comps do if c.sel {
		dialog_part(d, i)
		return
	}
	for f, i in s.flags do if f.sel && !is_ground(f) {
		dialog_label(d, i)
		return
	}
	for t, i in s.texts do if t.sel {
		inline_text(d, i)
		return
	}
}

sch_cancel :: proc(d: ^Doc) {
	if d.tool == .Wire && d.wire_active {
		d.wire_active = false
		return
	}
	if d.tool != .Select {
		tool_set(d, .Select)
		return
	}
	if app.hover_ctx == .Waves {
		wave_select_none(&d.wave)
		return
	}
	sch_select_all(d, false)
}

sch_zoom :: proc(d: ^Doc, f: f32) {
	d.zoom = clampf32(d.zoom * f, S.zoom_min, S.zoom_max)
	d.user_view = true
}

sch_fit :: proc(d: ^Doc, r: Rect) {
	lo, hi, ok := sch_bounds(&d.sch)
	if !ok {
		d.cam = {0, 0}
		d.zoom = S.initial_zoom
		return
	}
	d.cam = (lo + hi) / 2
	w := max(hi.x - lo.x, 64) + 96
	h := max(hi.y - lo.y, 64) + 96
	d.zoom = clampf32(min(r.w / w, r.h / h) / ui_scale, S.zoom_min, min(S.zoom_max, 3))
}

// ---------------------------------------------------------------------------
// Drawing + interaction

draw_schematic :: proc(d: ^Doc, r: Rect) {
	s := &d.sch
	// refit when the view changes size (the waveforms appear) unless zoomed by hand
	if d.fitted && !d.user_view && (abs(d.last_rect.x - r.w) > 2 || abs(d.last_rect.y - r.h) > 2) do d.fitted = false
	d.last_rect = {r.w, r.h}
	ni := sch_shown(d)
	if !d.fitted {
		if S.fit_on_open || len(s.comps) > 0 do sch_fit(d, r)
		d.fitted = true
		d.user_view = false
	}
	fill(r, th.s_bg)
	push_clip(r)
	defer pop_clip()
	v := view_of(d, r)
	over := hover(r) && !app.split_drag
	m := ui.mouse
	mp := to_sch(v, m)
	msnap := snap_to(mp, S.grid)

	// --- view: zoom and pan
	if over && ui.wheel != 0 && !ui.ctrl {
		before := to_sch(v, m)
		f := math.pow(S.zoom_speed, ui.wheel)
		d.zoom = clampf32(d.zoom * f, S.zoom_min, S.zoom_max)
		v = view_of(d, r)
		after := to_sch(v, m)
		d.cam += before - after
		v = view_of(d, r)
		d.user_view = true
	}
	pan_start := over &&
		(ui.pressed[2] || (ui.pressed[0] && key_down(.SPACE) && !typing()) || (S.pan_right_drag && ui.pressed[1]))
	if pan_start {
		d.drag = {kind = .Pan, start = m}
		d.user_view = true
	}
	if d.drag.kind == .Pan {
		d.cam -= ui.delta / v.z
		v = view_of(d, r)
		ui.cursor = .RESIZE_ALL
		if !ui.down[0] && !ui.down[1] && !ui.down[2] do d.drag.kind = .None
	}

	// --- grid
	g := f32(S.grid)
	if S.grid_style != "none" && g * v.z >= 5 {
		lo := to_sch(v, {r.x, r.y})
		hi := to_sch(v, {r.x + r.w, r.y + r.h})
		x0 := math.floor(lo.x / g) * g
		y0 := math.floor(lo.y / g) * g
		if S.grid_style == "lines" {
			for x := x0; x <= hi.x; x += g {
				sx := to_scr(v, {x, 0}).x
				major := int(math.round(x / g)) % S.grid_major == 0
				line(sx, r.y, sx, r.y + r.h, th.s_grid_major if major else th.s_grid, 1)
			}
			for y := y0; y <= hi.y; y += g {
				sy := to_scr(v, {0, y}).y
				major := int(math.round(y / g)) % S.grid_major == 0
				line(r.x, sy, r.x + r.w, sy, th.s_grid_major if major else th.s_grid, 1)
			}
		} else {
			dot := max(1, 1.2 * ui_scale)
			for x := x0; x <= hi.x; x += g {
				sx := to_scr(v, {x, 0}).x
				for y := y0; y <= hi.y; y += g {
					sy := to_scr(v, {0, y}).y
					rl.DrawRectangleV({sx - dot / 2, sy - dot / 2}, {dot, dot}, rlc(th.s_grid))
				}
			}
		}
	}

	hit := sch_hit(d, v, m) if over && d.drag.kind == .None else Hit{}
	hover_net := -1
	if over && (d.tool == .Probe || S.highlight_net && ui.alt) do hover_net = net_at(d, v, ni, m)
	if d.tool == .Probe && hover_net >= 0 do hit = {}
	paint_schematic(d, v, ni, hit, hover_net, true)
	n_texts := len(s.texts)
	draw_inline_edit(d, v, over, msnap)
	// an emptied text is gone: what is under the mouse, found before, may be another one now
	if len(s.texts) != n_texts do hit = sch_hit(d, v, m) if hit.kind != .None else Hit{}
	// op voltage of the net under the mouse (before the tools: they change the wires ni is of)
	if op := op_shown(d); over && d.drag.kind == .None && len(op) > 0 {
		n := hover_net if hover_net >= 0 else net_at(d, v, ni, m)
		if n >= 0 {
			name := ni.names[n]
			if o, ok := op_voltage(op, name); ok {
				tooltip(id_of(tcat("op.", name)), fmt.tprintf("%s = %s", o.expr, fmt_eng(o.value, o.unit, 5)))
			} else if name == "0" do tooltip(id_of("op.0"), "ground (0 V)")
		}
	}

	// --- tools
	if !over && d.drag.kind == .None {
		draw_overlays(d, v, r)
		return
	}
	switch d.tool {
	case .Select: interact_select(d, v, r, hit, msnap, mp)
	case .Wire: interact_wire(d, v, msnap, over)
	case .Place: interact_place(d, v, msnap, mp, over)
	case .Paste: interact_paste(d, v, msnap, over)
	case .Probe: interact_probe(d, v, ni, hit, hover_net, over)
	}
	draw_overlays(d, v, r)
}

// The schematic's wires, parts, labels, texts and junctions in the view v. live: on the screen,
// with the selection, the part under the mouse (hit) and the net hover_net marked; not live (a
// PDF): as they are.
paint_schematic :: proc(d: ^Doc, v: View, ni: ^Net_Info, hit_in: Hit, hover_in: int, live: bool) {
	s := &d.sch
	hit := hit_in if live else Hit{}
	hover_net := hover_in if live else -1
	lw := line_w(v, S.line_width)
	ww := line_w(v, S.wire_width)

	// --- wires
	for w, i in s.wires {
		if !in_view(v, pf(w.a), pf(w.b)) do continue
		col := th.s_wire
		width := ww
		if w.sel && live do col = th.s_select
		else if hit.kind == .Wire && hit.idx == i && S.hover_highlight && d.tool == .Select do col = th.s_hover
		if hover_net >= 0 && ni.wire_net[i] == hover_net {
			col = th.s_net_highlight
			width = ww * 1.8
		}
		a, b := to_scr(v, pf(w.a)), to_scr(v, pf(w.b))
		line(a.x, a.y, b.x, b.y, col, width)
		disc(a, width / 2, col)
		disc(b, width / 2, col)
	}
	// --- parts: their symbols, then their texts. Shapes and texts are of different textures, and each
	// change from one to the other is a draw call of its own: thousands of them on a large schematic.
	Part_Shown :: struct {ci: int, sym: ^Symbol, col: Color}
	shown := make([dynamic]Part_Shown, 0, len(s.comps), context.temp_allocator)
	for &c, i in s.comps {
		sym := symbol_find(c.sym)
		// its box, and that where its texts were dragged to
		b0, b1 := comp_box(&c)
		lo, hi := b0, b1
		for off in ([2]P{c.ref_off, c.val_off}) {
			box_add(&lo, &hi, b0 + pf(off))
			box_add(&lo, &hi, b1 + pf(off))
		}
		if !in_view(v, lo, hi, max(len(c.ref), min(len(c.value), 44))) do continue
		if sym == nil {
			p := to_scr(v, pf(c.pos))
			draw_text(tcat("? ", c.sym), p.x, p.y, th.s_select if c.sel && live else th.err, S.text_size * v.z)
			continue
		}
		col := th.s_symbol
		if c.sel && live do col = th.s_select
		else if hit.kind == .Comp && hit.idx == i && S.hover_highlight && (d.tool == .Select || d.tool == .Probe) {
			col = th.s_hover
		}
		draw_symbol_gfx(v, sym, c.pos, c.rot, c.mirror, col, lw, comp_phase_on(&c))
		append(&shown, Part_Shown{i, sym, col})
		if hover_net >= 0 do for k in 0 ..< len(sym.pins) do if ni.pin_net[i][k] == hover_net {
			pp := to_scr(v, pf(comp_pin(&c, sym, k)))
			disc(pp, ww * 1.4, th.s_net_highlight)
		}
	}
	for p in shown {
		c := &s.comps[p.ci]
		marked := c.sel && live
		draw_comp_texts(v, c, p.sym, p.col if marked else th.s_ref, p.col if marked else th.s_value)
		if live && in_circuit(d) {
			t := param_text(v, c, p.sym, d.block.params)
			if t.show do draw_text(t.s, t.r.x, t.r.y, th.s_op_value, t.r.h)
		}
	}
	// --- flags
	for f, i in s.flags {
		if !in_view(v, pf(f.pos), pf(f.pos + f.stub), len(f.name)) do continue
		col := th.s_ground if is_ground(f) else th.s_label
		if f.sel && live do col = th.s_select
		else if hit.kind == .Flag && hit.idx == i && S.hover_highlight do col = th.s_hover
		if hover_net >= 0 && ni.flag_net[i] == hover_net do col = th.s_net_highlight
		draw_flag(v, f, col, ww if !is_ground(f) else lw)
	}
	for f in ni.pin_flags {
		if !in_view(v, pf(f.pos), pf(f.pos + f.stub), len(f.name)) do continue
		draw_flag(v, f, th.s_net_highlight if hover_net >= 0 && ni.point_net[f.pos] == hover_net else th.s_label, ww)
	}
	// --- texts
	for t, i in s.texts {
		if d.inline.field == 3 && d.inline.ti == i do continue // in its editor
		col := th.s_directive if t.directive else th.s_text
		if t.sel && live do col = th.s_select
		else if hit.kind == .Text && hit.idx == i && S.hover_highlight do col = th.s_hover
		draw_text_item(v, t, col)
	}
	// --- junctions and open pins
	jr := max(2, S.junction_radius * ui_scale * clampf32(v.z / ui_scale / 1.5, 0.6, 2))
	for j in ni.junctions {
		if !in_view(v, pf(j), pf(j)) do continue
		p := to_scr(v, pf(j))
		disc(p, jr, th.s_junction)
	}
	if S.pin_radius > 0 {
		pr := S.pin_radius * ui_scale * clampf32(v.z / ui_scale / 1.5, 0.6, 2)
		for op in ni.open_pins {
			if !in_view(v, pf(op), pf(op)) do continue
			p := to_scr(v, pf(op))
			stroke({p.x - pr, p.y - pr, 2 * pr, 2 * pr}, th.s_pin, max(1, lw * 0.7))
		}
	}
	if op := op_shown(d, live); len(op) > 0 do draw_op_values(d, op, v, ni)
}

draw_overlays :: proc(d: ^Doc, v: View, r: Rect) {
	// empty schematic: a hint
	s := &d.sch
	if len(s.comps) == 0 && len(s.wires) == 0 && len(s.texts) == 0 && d.tool == .Select {
		// the keys as shortcuts.edn sets them
		lines := [?]string{
			"Empty schematic",
			tcat(
				action_keys_line(
					"place/res", "place/cap", "place/ind", "place/diode", "place/voltage", "place/current",
				),
				"  place a resistor, capacitor, inductor, diode, voltage or current source",
			),
			tcat(
				action_keys_line("place/npn", "place/nmos", "place/opamp", "place/e", "place/bv"),
				"  transistors, MOSFETs, op-amp, controlled and behavioural sources (",
				action_hint_line({"all parts", "place/component"}), ")",
			),
			action_hint_line(
				{"ground", "place/ground"}, {"wire", "place/wire"}, {"net label", "place/label"},
				{"SPICE directive", "place/directive"}, {"run", "sim/run"},
			),
		}
		y := r.y + r.h / 2 - 50 * ui_scale
		for l, i in lines {
			sz := fs(1.3) if i == 0 else fs(0.95)
			text_in({r.x, y, r.w, sz + 6}, l, th.fg if i == 0 else th.muted, 1, sz)
			y += sz + 12
		}
	}
	// probe mode badge
	if d.tool == .Probe {
		t := "PROBE  –  click a wire or part   (Esc: back to editing)"
		w := text_w(t, fs(0.85)) + 20
		br := Rect{r.x + r.w - w - 10, r.y + 10, w, fs(0.85) + 10}
		fill_round(br, alpha(th.accent, 220), 4)
		text_in(br, t, th.accent_fg, 1, fs(0.85))
	}
	if run := &doc_circuit(d).run; run.state == .Running {
		t := fmt.tprintf("%s running …  %.1f s", run.sim_name, run.elapsed)
		w := text_w(t, fs(0.9)) + 20
		br := Rect{r.x + 10, r.y + 10, w, fs(0.9) + 10}
		fill_round(br, alpha(th.warn, 230), 4)
		text_in(br, t, {0, 0, 0, 255}, 1, fs(0.9))
	}
}

// Ends a drag of the selection, or of a part's name or value, where it is now, with its undo: the
// button released, or an action in the middle of it (a tool's key, undo, another tab).
drag_finish :: proc(d: ^Doc) {
	s := &d.sch
	kind := d.drag.kind
	d.drag.kind = .None
	#partial switch kind {
	case .Move:
		if d.drag.last_d != {} {
			moved := make(map[P]bool, 32, context.temp_allocator)
			for &c in s.comps do if c.sel {
				if sym := symbol_find(c.sym); sym != nil do for _, k in sym.pins do moved[comp_pin(&c, sym, k)] = true
			}
			for w in s.wires do if w.sel {moved[w.a] = true; moved[w.b] = true}
			for f in s.flags do if f.sel do moved[f.pos] = true
			if S.rubber_band && !d.drag.detach do wires_orthogonalize(s, moved)
			wires_cleanup(s)
			doc_push_undo_text(d, d.drag.base)
		}
		sch_free(&move_base)
	case .Comp_Text:
		if d.drag.ci >= len(s.comps) do return
		c := &s.comps[d.drag.ci]
		if (c.ref_off if d.drag.field == 1 else c.val_off) != d.drag.off0 do doc_push_undo_text(d, d.drag.base)
	}
}

@(private = "file")
interact_select :: proc(d: ^Doc, v: View, r: Rect, hit: Hit, msnap: P, mp: [2]f32) {
	s := &d.sch
	m := ui.mouse
	over := hover(r)
	if over && hit.kind != .None && d.drag.kind == .None do ui.cursor = .POINTING_HAND
	// press
	if d.inline.field != 0 && r_contains(d.inline.r, m) do return // clicks in the inline editor
	if over && ui.pressed[0] && d.drag.kind == .None && !key_down(.SPACE) {
		// double-click on a part's name or value: edit it there
		if ui.double {
			if ci, field := comp_text_at(d, v, m); field != 0 {
				sch_select_all(d, false)
				s.comps[ci].sel = true
				inline_start(d, ci, field)
				return
			}
		}
		if ui.double && hit.kind != .None {
			sch_select_all(d, false)
			hit_set_sel(s, hit, true)
			sch_edit_selected(d)
			return
		}
		// a part's name or value: drag it to another place (the part stays)
		if !ui.double && !ui.shift && !ui.alt {
			if ci, field := comp_text_at(d, v, m); field != 0 {
				sch_select_all(d, false)
				s.comps[ci].sel = true
				c := &s.comps[ci]
				d.drag = {
					kind = .Comp_Text, start = m, start_p = mp, ci = ci, field = field,
					off0 = c.ref_off if field == 1 else c.val_off,
				}
				set_str(&d.drag.base, sch_to_edn(s))
				return
			}
		}
		if ui.alt && hit.kind == .None {
			// Alt+click probes in the select tool too
			return
		}
		if hit.kind != .None {
			if ui.shift {
				hit_set_sel(s, hit, !hit_selected(s, hit))
			} else if !hit_selected(s, hit) {
				sch_select_all(d, false)
				hit_set_sel(s, hit, true)
			}
			d.drag = {kind = .Pending, start = m, start_p = mp, detach = ui.ctrl}
		} else {
			d.drag = {kind = .Box, start = m, start_p = mp}
		}
	}
	switch d.drag.kind {
	case .Pending:
		if vlen(m - d.drag.start) > 4 * ui_scale && hit_any_selected(s) {
			d.drag.kind = .Move
			set_str(&d.drag.base, sch_to_edn(s))
			d.drag.last_d = {}
			move_base = sch_copy_full(s)
		}
		if !ui.down[0] do d.drag.kind = .None
	case .Move:
		ui.cursor = .RESIZE_ALL
		// the dragged item lands on the grid: a part placed off it (by hand in the file, or an
		// import) is brought onto it by a move, so wires can reach its pins
		anchor := drag_anchor(&move_base)
		raw := mp - d.drag.start_p
		delta := snap_to(pf(anchor) + raw, S.grid) - anchor
		if delta != d.drag.last_d {
			d.drag.last_d = delta
			apply_move(d, delta)
		}
		if !ui.down[0] do drag_finish(d)
	case .Box:
		a := d.drag.start
		rr := Rect{min(a.x, m.x), min(a.y, m.y), abs(m.x - a.x), abs(m.y - a.y)}
		if rr.w > 3 || rr.h > 3 {
			fill(rr, th.s_select_box)
			stroke(rr, alpha(th.accent, 200), 1)
		}
		if !ui.down[0] {
			d.drag.kind = .None
			if rr.w <= 3 && rr.h <= 3 {
				if !ui.shift do sch_select_all(d, false)
			} else {
				if !ui.shift do sch_select_all(d, false)
				lo := to_sch(v, {rr.x, rr.y})
				hi := to_sch(v, {rr.x + rr.w, rr.y + rr.h})
				inside :: proc(p, lo, hi: [2]f32) -> bool {
					return p.x >= lo.x && p.x <= hi.x && p.y >= lo.y && p.y <= hi.y
				}
				for &c in s.comps {
					a2, b2 := comp_box(&c)
					if inside((a2 + b2) / 2, lo, hi) do c.sel = true
				}
				for &w in s.wires do if inside(pf(w.a), lo, hi) && inside(pf(w.b), lo, hi) do w.sel = true
				for &f in s.flags do if inside(pf(f.pos), lo, hi) do f.sel = true
				for &t in s.texts do if inside(pf(t.pos), lo, hi) do t.sel = true
			}
		}
	case .Comp_Text:
		ui.cursor = .RESIZE_ALL
		if d.drag.ci >= len(s.comps) {
			d.drag.kind = .None
			break
		}
		c := &s.comps[d.drag.ci]
		dd := mp - d.drag.start_p
		off := d.drag.off0 + P{i32(math.round(dd.x)), i32(math.round(dd.y))}
		if d.drag.field == 1 do c.ref_off = off
		else do c.val_off = off
		if !ui.down[0] do drag_finish(d)
	case .None, .Pan:
	}
	// context menu
	if over && ui.pressed[1] && d.drag.kind == .None && !S.pan_right_drag {
		ctx_hit = hit
		ctx_point = msnap
		ctx_at = mp
		if hit.kind != .None && !hit_selected(s, hit) {
			sch_select_all(d, false)
			hit_set_sel(s, hit, true)
		}
		menu_open("sch.ctx", m.x, m.y, context_entries(d, hit, mp))
	}
	menu_run("sch.ctx", hit_valid(&d.sch, ctx_hit))
}

ctx_hit: Hit
ctx_point: P // on the grid
ctx_at: [2]f32 // where the mouse was, in schematic units

move_base: Schematic

// The one part selected (its index), -1 when none or more than one is.
sch_selected_part :: proc(s: ^Schematic) -> int {
	ci := -1
	for c, i in s.comps do if c.sel {
		if ci >= 0 do return -1
		ci = i
	}
	return ci
}

// Part ci's symbol in the symbol editor.
comp_edit_symbol :: proc(d: ^Doc, ci: int) {
	if sym := symbol_find(d.sch.comps[ci].sym); sym != nil && sym.kind == .Part do symed_open(sym, d, ci)
}

hit_any_selected :: proc(s: ^Schematic) -> bool {return sel_count(s) > 0}

// The right-click menu on what was hit (ctx_hit when an item is picked), the mouse at `at`.
context_entries :: proc(d: ^Doc, hit: Hit, at: [2]f32) -> []Menu_Entry {
	items := make([dynamic]Menu_Entry, context.temp_allocator)
	switch hit.kind {
	case .Comp:
		c := &d.sch.comps[hit.idx]
		menu_other(&items, "Edit…", proc(_: string) {dialog_part(doc(), ctx_hit.idx)}, keys = "edit/properties")
		menu_act(&items, "Rotate", "edit/rotate"); menu_act(&items, "Mirror", "edit/mirror")
		menu_act(&items, "Copy", "edit/copy"); menu_act(&items, "Delete", "edit/delete")
		menu_line(&items)
		menu_other(&items, tcat("Probe ", probe_current_name(d, c, at)), proc(_: string) {
			d := doc()
			probe_comp(d, ctx_hit.idx, probe_pin(&d.sch.comps[ctx_hit.idx], ctx_at), false, false)
		})
		menu_other(&items, "Probe voltages at the pins", proc(_: string) {
			ni := nets_build(&doc().sch, S.net_prefix)
			for n in ni.pin_net[ctx_hit.idx] do probe_net(doc(), ni.names[n])
		})
		menu_line(&items)
		menu_other(
			&items, "Edit symbol…", proc(_: string) {comp_edit_symbol(doc(), ctx_hit.idx)}, keys = "symbol/edit",
		)
		menu_other(&items, "Reset name and value positions", proc(_: string) {
			d := doc()
			doc_push_undo(d)
			for &c in d.sch.comps do if c.sel {c.ref_off = {}; c.val_off = {}}
		})
		menu_line(&items)
		menu_other(
			&items, "Open datasheet", proc(_: string) {comp_open_datasheet(doc(), ctx_hit.idx)},
			keys = "edit/datasheet",
		)
		menu_other( // Show SPICE model / Lua code
			&items, comp_model_item(&d.sch, hit.idx, doc_sim(d), editor_base(d.path)),
			proc(_: string) {comp_show_model(doc(), ctx_hit.idx)}, keys = "edit/spice-model",
		)
		if block_symbol(c) != nil {
			menu_other(
				&items, "Open its schematic", proc(_: string) {sheet_open(doc(), ctx_hit.idx)},
				keys = "symbol/open-schematic",
			)
		}
	case .Wire:
		menu_other(&items, "Probe voltage", proc(_: string) {
			ni := nets_build(&doc().sch, S.net_prefix)
			probe_net(doc(), ni.names[ni.wire_net[ctx_hit.idx]])
		})
		menu_other(&items, "Name this net…", proc(_: string) {
			w := doc().sch.wires[ctx_hit.idx]
			dialog_open(.Label_Name)
			// a grid point on the wire near the click
			app.dlg.label.at = ctx_point if on_segment(ctx_point, w.a, w.b) else w.a
			app.dlg.label.place_now = true
		})
		menu_line(&items)
		menu_act(&items, "Delete", "edit/delete")
	case .Flag:
		menu_other(&items, "Edit…", proc(_: string) {dialog_label(doc(), ctx_hit.idx)}, keys = "edit/properties")
		menu_act(&items, "Rotate", "edit/rotate"); menu_act(&items, "Delete", "edit/delete")
	case .Text:
		menu_other(&items, "Edit", proc(_: string) {inline_text(doc(), ctx_hit.idx)}, keys = "edit/properties")
		menu_other(&items, "Edit in a dialog…", proc(_: string) {
			dialog_text(doc(), ctx_hit.idx, doc().sch.texts[ctx_hit.idx].directive)
		})
		menu_act(&items, "Delete", "edit/delete")
	case .None:
		menu_act(&items, "Place part…", "place/component"); menu_act(&items, "Wire", "place/wire")
		menu_act(&items, "Ground", "place/ground"); menu_act(&items, "Net label…", "place/label")
		menu_act(&items, "SPICE directive…", "place/directive-dialog"); menu_act(&items, "Comment…", "place/comment")
		menu_line(&items)
		menu_act(&items, "Create symbol from schematic…", "file/create-symbol")
		menu_act(&items, "New Lua block…", "lua/new"); menu_act(&items, "Import Lua block…", "file/import-lua")
		menu_line(&items)
		menu_act(&items, "Paste", "edit/paste"); menu_act(&items, "Select all", "edit/select-all")
		// (view/fit fits whatever the mouse is over)
		menu_other(&items, "Fit to window", proc(_: string) {doc().fitted = false}, keys = "view/fit")
		menu_line(&items)
		menu_act(&items, "Edit simulation command…", "sim/edit-command"); menu_act(&items, "Run", "sim/run")
	}
	return items[:]
}

// Adds the trace of a net's voltage (ground has none).
@(private = "file")
probe_net :: proc(d: ^Doc, net: string) {
	if net != "0" do doc_add_trace(d, fmt.tprintf("V(%s)", doc_name(d, net)), false)
}

// Something that is not being moved touches p: a pin, a label, or the middle of a wire.
@(private = "file")
anchored_at :: proc(s: ^Schematic, p: P) -> bool {
	for &c in s.comps do if !c.sel {
		sym := symbol_find(c.sym)
		if sym == nil do continue
		for k in 0 ..< len(sym.pins) do if comp_pin(&c, sym, k) == p do return true
	}
	for f in s.flags do if !f.sel && f.pos == p do return true
	// the middle of a wire, or a wire end that stayed
	for w in s.wires do if !w.sel && (in_segment(p, w.a, w.b) || w.a == p || w.b == p) do return true
	return false
}

// A point of the selection that a move puts on the grid: the first pin of the first selected
// part, else the first selected wire end, label or text.
@(private = "file")
drag_anchor :: proc(s: ^Schematic) -> P {
	for &c in s.comps do if c.sel {
		if sym := symbol_find(c.sym); sym != nil && len(sym.pins) > 0 do return comp_pin(&c, sym, 0)
		return c.pos
	}
	for w in s.wires do if w.sel do return w.a
	for f in s.flags do if f.sel do return f.pos
	for t in s.texts do if t.sel do return t.pos
	return {}
}

// Moves the selection by delta from move_base; connected wire ends follow (rubber band).
@(private = "file")
apply_move :: proc(d: ^Doc, delta: P) {
	sch_free(&d.sch)
	d.sch = sch_copy_full(&move_base)
	s := &d.sch
	moved := make(map[P]bool, 32, context.temp_allocator)
	for &c in s.comps do if c.sel {
		if sym := symbol_find(c.sym); sym != nil do for _, k in sym.pins do moved[comp_pin(&c, sym, k)] = true
		c.pos += delta
	}
	for &f in s.flags do if f.sel {
		moved[f.pos] = true
		f.pos += delta
	}
	for &w in s.wires do if w.sel {
		moved[w.a] = true
		moved[w.b] = true
		w.a += delta
		w.b += delta
	}
	for &t in s.texts do if t.sel do t.pos += delta
	if S.rubber_band && !d.drag.detach && delta != {} {
		// points that connect through the middle of wires: pins, labels and wire ends that stay
		taps := make([dynamic]P, context.temp_allocator)
		for &c in s.comps do if !c.sel {
			if sym := symbol_find(c.sym); sym != nil {
				for k in 0 ..< len(sym.pins) do append(&taps, comp_pin(&c, sym, k))
			}
		}
		for f in s.flags do if !f.sel do append(&taps, f.pos)
		for w in s.wires do append(&taps, w.a, w.b)
		// a wire end on a moved pin follows it, unless the shorter wire would leave a tap behind
		for &w in s.wires {
			if w.sel do continue
			na, nb := w.a, w.b
			if moved[w.a] do na += delta
			if moved[w.b] do nb += delta
			if na == w.a && nb == w.b do continue
			keeps := true
			for t in taps do if in_segment(t, w.a, w.b) && !on_segment(t, na, nb) do keeps = false
			if keeps do w.a, w.b = na, nb
		}
		// a moved pin that was joined to something staying behind (a pin, a label, the middle of
		// a wire) keeps the connection: a new wire from there to where it went
		stubs := make([dynamic]P, context.temp_allocator)
		for p in moved do if anchored_at(s, p) do append(&stubs, p)
		for p in stubs do append(&s.wires, Wire{a = p, b = p + delta})
		// straight horizontal and vertical wires while dragging, not only at the end
		ends := make(map[P]bool, 32, context.temp_allocator)
		for p in moved do ends[p + delta] = true
		wires_orthogonalize(s, ends)
	}
	cut_wires_at_moved(s, &move_base)
	d.dirty = true
}

wire_corner :: proc(d: ^Doc, a, b: P) -> P {
	if S.wire_routing == "direct" do return a
	return {a.x, b.y} if d.wire_flip else {b.x, a.y}
}

@(private = "file")
interact_wire :: proc(d: ^Doc, v: View, msnap: P, over: bool) {
	s := &d.sch
	ui.cursor = .CROSSHAIR
	ww := line_w(v, S.wire_width)
	mp := to_scr(v, pf(msnap))
	// snap marker
	if over {
		col := th.s_net_highlight if is_connection(s, msnap) else alpha(th.s_wire, 160)
		rl.DrawCircleLinesV({mp.x, mp.y}, 5 * ui_scale, rlc(col))
	}
	if d.wire_active {
		corner := wire_corner(d, d.wire_start, msnap)
		a, c := to_scr(v, pf(d.wire_start)), to_scr(v, pf(corner))
		col := alpha(th.s_wire, 200)
		rl.DrawLineEx({a.x, a.y}, {c.x, c.y}, ww, rlc(col))
		rl.DrawLineEx({c.x, c.y}, {mp.x, mp.y}, ww, rlc(col))
	}
	if !over do return
	if ui.pressed[0] && !key_down(.SPACE) {
		if !d.wire_active {
			d.wire_active = true
			d.wire_start = msnap
			d.wire_flip = false
			return
		}
		if msnap == d.wire_start {
			if ui.double do d.wire_active = false
			return
		}
		ends := S.auto_end_wire && is_connection(s, msnap)
		doc_push_undo(d)
		corner := wire_corner(d, d.wire_start, msnap)
		add_wire(s, d.wire_start, corner, S.cut_through)
		add_wire(s, corner, msnap, S.cut_through)
		d.wire_start = msnap
		if ends || ui.double do d.wire_active = false
	}
	if ui.pressed[1] {
		if d.wire_active do d.wire_active = false
		else do tool_set(d, .Select)
	}
}

@(private = "file")
interact_place :: proc(d: ^Doc, v: View, msnap: P, mp: [2]f32, over: bool) {
	s := &d.sch
	if !over do return
	ui.cursor = .CROSSHAIR
	lw := line_w(v, S.line_width)
	col := th.s_placing
	switch d.place_kind {
	case .Part, .Ground:
		sym := symbol_find(d.place_sym)
		if sym == nil {
			tool_set(d, .Select)
			return
		}
		// the symbol's middle follows the mouse, pins stay on the grid
		rot := d.place_rot
		mid := xform_f({0, 0}, rot, d.place_mirror, (sym.lo + sym.hi) / 2)
		pos := snap_to(mp - mid, S.grid)
		if d.place_kind == .Ground do pos = msnap
		else if S.cut_through {
			// over a wire: along it, to go in series
			if p, r, ok := place_on_wire(s, sym, mp, rot, d.place_mirror, S.grid); ok do pos, rot = p, r
		}
		// (a ground where it will be drawn)
		if d.place_kind == .Ground do draw_flag(v, flag_fitted(s, {name = "0", pos = pos, rot = rot}), col, lw)
		else do draw_symbol_gfx(v, sym, pos, rot, d.place_mirror, col, lw)
		for p in sym.pins {
			pp := to_scr(v, pf(xform_p(pos, rot, d.place_mirror, p.at)))
			rl.DrawCircleLinesV({pp.x, pp.y}, 3 * ui_scale, rlc(th.s_pin))
		}
		if ui.pressed[0] && !key_down(.SPACE) {
			doc_push_undo(d)
			if d.place_kind == .Ground {
				append(&s.flags, Flag{name = strings.clone("0"), pos = pos, rot = rot})
			} else {
				own := len(d.place_value) == 0 // the symbol's own value
				c := Comp{
					sym = strings.clone(sym.name), ref = strings.clone(next_ref(s, sym.prefix)),
					value = strings.clone(sym.value if own else d.place_value),
					lib = strings.clone(symbol_lib(sym) if own else d.place_lib), pos = pos, rot = rot,
					mirror = d.place_mirror, attrs = make([dynamic]Attr),
				}
				append(&s.comps, c)
				if S.cut_through {
					cut_wires_at_part(s, len(s.comps) - 1, slice.clone(s.wires[:], context.temp_allocator))
					wires_cleanup(s)
				}
			}
			if !S.continue_placing do tool_set(d, .Select)
		}
	case .Label:
		f := Flag{name = d.place_text, pos = msnap, rot = d.place_rot, port = d.place_port}
		draw_flag(v, flag_fitted(s, f), col, line_w(v, S.wire_width))
		if ui.pressed[0] {
			doc_push_undo(d)
			append(&s.flags, flag_clone(f))
			if !S.continue_placing do tool_set(d, .Select)
		}
	case .Text:
		t := Text{pos = msnap, text = d.place_text, directive = d.place_directive}
		draw_text_item(v, t, col)
		if ui.pressed[0] {
			doc_push_undo(d)
			append(&s.texts, Text{pos = msnap, text = strings.clone(d.place_text), directive = d.place_directive})
			tool_set(d, .Select)
		}
	}
	if ui.pressed[1] do tool_set(d, .Select)
}

@(private = "file")
interact_paste :: proc(d: ^Doc, v: View, msnap: P, over: bool) {
	if !over do return
	p := &d.paste
	delta := msnap - d.paste_anchor
	lw := line_w(v, S.line_width)
	col := th.s_placing
	for w in p.wires {
		a, b := to_scr(v, pf(w.a + delta)), to_scr(v, pf(w.b + delta))
		rl.DrawLineEx({a.x, a.y}, {b.x, b.y}, line_w(v, S.wire_width), rlc(col))
	}
	for &c in p.comps {
		if sym := symbol_find(c.sym); sym != nil {
			draw_symbol_gfx(v, sym, c.pos + delta, c.rot, c.mirror, col, lw, comp_phase_on(&c))
		}
	}
	for f in p.flags {
		g := f
		g.pos += delta
		draw_flag(v, g, col, lw)
	}
	for t in p.texts {
		g := t
		g.pos += delta
		draw_text_item(v, g, col)
	}
	if ui.pressed[0] {
		s := &d.sch
		doc_push_undo(d)
		sch_select_all(d, false)
		under := slice.clone(s.wires[:], context.temp_allocator)
		first := len(s.comps)
		for c in p.comps {
			n := comp_clone(c)
			n.pos += delta
			n.sel = true
			// fresh names when they are taken
			taken := false
			for x in s.comps do if strings.equal_fold(x.ref, n.ref) do taken = true
			if taken {
				if sym := symbol_find(n.sym); sym != nil do set_str(&n.ref, next_ref(s, sym.prefix))
			}
			append(&s.comps, n)
		}
		for w in p.wires do append(&s.wires, Wire{a = w.a + delta, b = w.b + delta, sel = true})
		for f in p.flags {
			n := flag_clone(f)
			n.pos += delta
			n.sel = true
			append(&s.flags, n)
		}
		for t in p.texts {
			append(
				&s.texts, Text{pos = t.pos + delta, text = strings.clone(t.text), directive = t.directive, sel = true},
			)
		}
		embedded_add_missing(s, p, doc_sim(d), editor_base(d.path))
		if S.cut_through do for _, i in p.comps do cut_wires_at_part(s, first + i, under, p, i)
		wires_cleanup(s)
		tool_set(d, .Select)
		sch_reselect_last(d, len(p.comps), len(p.flags), len(p.texts))
	}
	if ui.pressed[1] do tool_set(d, .Select)
}

// tool_set clears the selection; select the items just pasted again. Not the wires:
// wires_cleanup may have merged them with others, so the last ones are not the pasted ones.
@(private = "file")
sch_reselect_last :: proc(d: ^Doc, nc, nf, nt: int) {
	s := &d.sch
	for i in max(0, len(s.comps) - nc) ..< len(s.comps) do s.comps[i].sel = true
	for i in max(0, len(s.flags) - nf) ..< len(s.flags) do s.flags[i].sel = true
	for i in max(0, len(s.texts) - nt) ..< len(s.texts) do s.texts[i].sel = true
}

// The pin whose current a probe at p (schematic units) measures: the nearest one of a part with
// more than two; -1, the part's own current, of any other. A gate's or base's bar divides the
// part: its pin has all of its side, and nothing past it.
probe_pin :: proc(c: ^Comp, p: [2]f32) -> int {
	sym := symbol_find(c.sym)
	if sym == nil || len(sym.pins) <= 2 do return -1
	best, pin, best_rank := f32(1e18), -1, 3
	for _, k in sym.pins {
		at := pf(comp_pin(c, sym, k))
		rank := 1 // 0: p is on the side of its bar, 2: past it
		if end, ok := pin_bar(sym, k); ok {
			e := comp_xf(c, end)
			d := (p - e) * (e - at)
			rank = 0 if d.x + d.y <= 0 else 2
		}
		dd := vlen(at - p)
		if rank < best_rank || rank == best_rank && dd < best do best, pin, best_rank = dd, k, rank
	}
	return pin
}

// Where the straight lead of pin k ends on a bar drawn across it (a transistor's gate or base), in
// the symbol's coordinates.
pin_bar :: proc(sym: ^Symbol, k: int) -> (end: [2]f32, ok: bool) {
	BAR_MIN :: 24 // shorter: a piece of a MOSFET's channel, a tick
	BAR_THICK :: 6 // a bar drawn as a rectangle; thicker: a body
	at := pf(sym.pins[k].at)
	for lead in sym.gfx {
		if lead.kind != .Line || len(lead.pts) != 2 do continue
		if lead.pts[0] == at do end = lead.pts[1]
		else if lead.pts[1] == at do end = lead.pts[0]
		else do continue
		d := end - at
		if (d.x == 0) == (d.y == 0) do continue
		along := 0 if d.x != 0 else 1
		across := 1 - along
		for bar in sym.gfx {
			if bar.kind != .Line && bar.kind != .Rect || len(bar.pts) != 2 do continue
			a, b := bar.pts[0], bar.pts[1]
			if abs(a[along] - b[along]) > (BAR_THICK if bar.kind == .Rect else 0) ||
					abs(a[across] - b[across]) < BAR_MIN {
				continue
			}
			if end[along] < min(a[along], b[along]) || end[along] > max(a[along], b[along]) do continue
			if end[across] < min(a[across], b[across]) || end[across] > max(a[across], b[across]) do continue
			return end, true
		}
	}
	return {}, false
}

// The current a probe at p measures, as its trace is named: Ic(Q1), Id(M1), I(R1).
probe_current_name :: proc(d: ^Doc, c: ^Comp, p: [2]f32) -> string {
	return comp_current_expr(c, symbol_find(c.sym), probe_pin(c, p), doc_name(d, ""))
}

// Adds the current of part ci (pin k, -1 = the part) to the waveforms.
probe_comp :: proc(d: ^Doc, ci, pin: int, power, new_pane: bool) {
	c := &d.sch.comps[ci]
	sym := symbol_find(c.sym)
	if sym == nil || sym.probe == .None {
		status(tcat(c.ref, ": no current to probe for this part"), true)
		return
	}
	expr := ""
	if pin >= 0 && len(sym.pins) > 2 {
		expr = comp_current_expr(c, sym, pin, doc_name(d, ""))
	} else {
		ref := doc_name(d, c.ref)
		expr = fmt.tprintf("I(%s)", ref)
		if power && len(sym.pins) == 2 {
			ni := nets_build(&d.sch, S.net_prefix)
			a, b := doc_name(d, ni.names[ni.pin_net[ci][0]]), doc_name(d, ni.names[ni.pin_net[ci][1]])
			expr = fmt.tprintf("V(%s,%s)*I(%s)", a, b, ref)
			if b == "0" do expr = fmt.tprintf("V(%s)*I(%s)", a, ref)
		}
	}
	doc_add_trace(d, expr, new_pane)
}

@(private = "file")
interact_probe :: proc(d: ^Doc, v: View, ni: ^Net_Info, hit: Hit, hover_net: int, over: bool) {
	m := ui.mouse
	if over {
		// probe cursor: a little pen tip
		ui.cursor = .CROSSHAIR
		col := th.s_net_highlight if hover_net >= 0 else (th.s_hover if hit.kind == .Comp else th.muted)
		rl.DrawLineEx({m.x + 4, m.y - 4}, {m.x + 16, m.y - 16}, 3, rlc(col))
		rl.DrawCircleV({m.x + 3, m.y - 3}, 3, rlc(col))
		if hover_net >= 0 {
			draw_text(tcat("V(", doc_name(d, ni.names[hover_net]), ")"), m.x + 18, m.y - 30, col, fs(0.9))
		} else if hit.kind == .Comp {
			draw_text(probe_current_name(d, &d.sch.comps[hit.idx], to_sch(v, m)), m.x + 18, m.y - 30, col, fs(0.9))
		}
	}
	if over && ui.pressed[0] {
		d.probe_from = hover_net
		probe_press_comp = hit.idx if hit.kind == .Comp else -1
		probe_press_pos = m
	}
	if d.probe_from >= 0 && ui.down[0] && hover_net != d.probe_from && hover_net >= 0 {
		// differential probe: a line from the first net
		a := probe_press_pos
		rl.DrawLineEx({a.x, a.y}, {m.x, m.y}, 2, rlc(th.s_net_highlight))
		draw_text(
			fmt.tprintf("V(%s,%s)", doc_name(d, ni.names[d.probe_from]), doc_name(d, ni.names[hover_net])),
			m.x + 18, m.y - 50, th.s_net_highlight, fs(0.9),
		)
	}
	if ui.released[0] && (d.probe_from >= 0 || probe_press_comp >= 0) {
		new_pane := ui.ctrl
		if d.probe_from >= 0 {
			a := doc_name(d, ni.names[d.probe_from])
			if hover_net >= 0 && hover_net != d.probe_from {
				b := doc_name(d, ni.names[hover_net])
				if b == "0" do doc_add_trace(d, fmt.tprintf("V(%s)", a), new_pane)
				else if a == "0" do doc_add_trace(d, fmt.tprintf("-V(%s)", b), new_pane)
				else do doc_add_trace(d, fmt.tprintf("V(%s,%s)", a, b), new_pane)
			} else if a != "0" {
				doc_add_trace(d, fmt.tprintf("V(%s)", a), new_pane)
			} else {
				status("that is ground (0 V)")
			}
		} else if probe_press_comp >= 0 && hit.kind == .Comp && hit.idx == probe_press_comp {
			c := &d.sch.comps[hit.idx]
			probe_comp(d, hit.idx, probe_pin(c, to_sch(v, m)), ui.alt, new_pane)
		}
		d.probe_from = -1
		probe_press_comp = -1
	}
	if over && ui.pressed[1] do tool_set(d, .Select)
}

probe_press_comp := -1
probe_press_pos: [2]f32
