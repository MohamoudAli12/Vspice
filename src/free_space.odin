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

// What is drawn where on a schematic, to write something new in an empty place: the values of an
// operating point (op_values.odin), the grounds and net labels (flag_layout.odin).

// The rectangles drawn in an area, by the cells of a grid they reach into: what a label covers is
// looked up in its own cells only (a large schematic has thousands).
Taken :: struct {
	r:          Rect,
	cell:       f32, // the size of a cell
	cols, rows: int,
	cells:      [][dynamic]Rect,
}
@(private = "file")
TAKEN_CELL :: f32(64)
// At most this many cells across and down: a part far away (a typing error in the file) makes
// them larger, not more.
@(private = "file")
TAKEN_CELLS_MAX :: 256

taken_make :: proc(r: Rect) -> (t: Taken) {
	t.r = r
	t.cell = max(TAKEN_CELL, r.w / TAKEN_CELLS_MAX, r.h / TAKEN_CELLS_MAX)
	t.cols, t.rows = int(r.w / t.cell) + 1, int(r.h / t.cell) + 1
	t.cells = make([][dynamic]Rect, t.cols * t.rows, context.temp_allocator)
	for &c in t.cells do c.allocator = context.temp_allocator
	return
}

// The cells r reaches into: the first and last column and row (none: outside the area).
@(private = "file")
taken_span :: proc(t: ^Taken, r: Rect) -> (x0, x1, y0, y1: int) {
	if r_overlap(r, t.r) <= 0 do return 0, -1, 0, -1
	at :: proc(v, cell: f32, n: int) -> int {return clamp(int(v / cell), 0, n - 1)}
	return at(r.x - t.r.x, t.cell, t.cols), at(r.x + r.w - t.r.x, t.cell, t.cols), at(r.y - t.r.y, t.cell, t.rows), at(
		r.y + r.h - t.r.y, t.cell, t.rows,
	)
}

taken_add :: proc(t: ^Taken, r: Rect) {
	x0, x1, y0, y1 := taken_span(t, r)
	for y in y0 ..= y1 do for x in x0 ..= x1 do append(&t.cells[y * t.cols + x], r)
}

// How much of r is taken.
taken_area :: proc(t: ^Taken, r: Rect) -> (area: f32) {
	x0, x1, y0, y1 := taken_span(t, r)
	for y in y0 ..= y1 do for x in x0 ..= x1 do for o in t.cells[y * t.cols + x] do area += r_overlap(r, o)
	return
}

// What the drawing has in the view v already: its parts and their names and values, texts and
// wires, and (with flags) its grounds and labels.
drawn_rects :: proc(s: ^Schematic, v: View, flags: bool) -> Taken {
	out := taken_make(v.r)
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil {
			lo, hi := unknown_comp_bounds(&c)
			taken_add(&out, corners_rect(to_scr(v, lo), to_scr(v, hi)))
			continue
		}
		// its shapes, not the box around them all: that is empty beside the pins
		for g in sym.gfx {
			at :: proc(v: View, c: ^Comp, p: [2]f32) -> [2]f32 {return to_scr(v, comp_xf(c, p))}
			if len(g.pts) == 0 do continue
			switch g.kind {
			case .Line: for i in 1 ..< len(g.pts) do taken_add_line(&out, at(v, &c, g.pts[i - 1]), at(v, &c, g.pts[i]))
			case .Poly, .Rect:
				lo, hi := g.pts[0], g.pts[0]
				for p in g.pts do box_add(&lo, &hi, p)
				taken_add(&out, corners_rect(at(v, &c, lo), at(v, &c, hi)))
			case .Circle, .Arc: taken_add(&out, corners_rect(at(v, &c, g.pts[0] - g.r), at(v, &c, g.pts[0] + g.r)))
			case .Text:
				p, sz := at(v, &c, g.pts[0]), g.size * v.z
				taken_add(&out, {p.x, p.y - sz / 2, text_w(g.text, sz), sz})
			}
		}
		ref, val := comp_texts(v, &c, sym)
		if ref.show do taken_add(&out, ref.r)
		if val.show do taken_add(&out, val.r)
	}
	if flags do for f in s.flags do taken_add(&out, flag_rect(v, f))
	for t in s.texts do taken_add(&out, text_rect(v, t))
	for w in s.wires do taken_add_line(&out, to_scr(v, pf(w.a)), to_scr(v, pf(w.b)))
	return out
}

// A line from a to b; a slanted one in short pieces, as the box around all of it is mostly empty.
@(private = "file")
taken_add_line :: proc(t: ^Taken, a, b: [2]f32) {
	d := b - a
	n := clamp(int(min(abs(d.x), abs(d.y)) / 8), 1, 64)
	for i in 0 ..< n do taken_add(t, line_rect(a + d * (f32(i) / f32(n)), a + d * (f32(i + 1) / f32(n))))
}

// The rectangle between two opposite corners.
@(private = "file")
corners_rect :: proc(a, b: [2]f32) -> Rect {return {min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}}

// The box around a thin line from a to b.
line_rect :: proc(a, b: [2]f32) -> Rect {
	return {min(a.x, b.x) - 1, min(a.y, b.y) - 1, abs(b.x - a.x) + 2, abs(b.y - a.y) + 2}
}
