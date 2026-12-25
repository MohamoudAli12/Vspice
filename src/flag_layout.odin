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

// Where grounds and net labels are drawn: turned, or at the end of a short lead, where they would
// cover a part, a text, a wire or each other. Only the drawing: Flag.pos, where the flag connects,
// and its :rot in the file stay as they are, so the circuit is the same wherever a flag is drawn.

// The longest lead, in steps of FLAG_STEP schematic units.
@(private = "file")
FLAG_STEPS :: 8
@(private = "file")
FLAG_STEP :: 16
// An overlap (square units) too small to see.
@(private = "file")
FLAG_CLEAR :: f32(0.5)

// The flag as it is drawn: its own place and direction, changed by the layout.
flag_shown :: proc(f: Flag) -> Flag {
	g := f
	g.pos += f.stub
	g.rot = (f.rot + f.turn) % 4
	g.stub, g.turn = {}, 0
	return g
}

// Lays out all the flags of s. The ones that are clear where they are stay there; each of the
// others takes the first empty place near its point, or the one that covers the least.
flags_layout :: proc(s: ^Schematic) {
	for &f in s.flags do f.stub, f.turn = {}, 0
	if !S.avoid_overlaps || len(s.flags) == 0 do return
	v := layout_view(s)
	taken := layout_taken(s, v, false)
	// the same flag twice on one point is drawn as one
	Key :: struct {
		pos:  P,
		rot:  u8,
		name: string,
	}
	first := make(map[Key]int, len(s.flags), context.temp_allocator)
	todo := make([dynamic]int, context.temp_allocator)
	for f, i in s.flags {
		key := Key{f.pos, f.rot, f.name}
		if key in first do continue
		first[key] = i
		if flag_covers(&taken, v, f) < FLAG_CLEAR do flag_take(&taken, v, f)
		else do append(&todo, i)
	}
	for i in todo {
		flag_find_place(&taken, v, &s.flags[i])
		flag_take(&taken, v, s.flags[i])
	}
	for &f in s.flags {
		g := s.flags[first[Key{f.pos, f.rot, f.name}]]
		f.stub, f.turn = g.stub, g.turn
	}
}

// A flag that is not in the schematic yet, as it would be drawn there (while it is placed).
flag_fitted :: proc(s: ^Schematic, f: Flag) -> Flag {
	g := f
	if !S.avoid_overlaps do return g
	v := layout_view(s)
	taken := layout_taken(s, v, true)
	flag_find_place(&taken, v, &g)
	return g
}

// The nets of s, its flags and the labels of open pins (Net_Info.pin_flags) laid out: what
// drawing it needs.
nets_laid_out :: proc(s: ^Schematic) -> Net_Info {
	flags_layout(s)
	ni := nets_build(s, S.net_prefix)
	for &f in ni.pin_flags do f = flag_fitted(s, f)
	return ni
}

// A view with one pixel per schematic unit: the layout is the same at every zoom.
@(private = "file")
layout_view :: proc(s: ^Schematic) -> View {
	lo, hi, _ := sch_bounds(s)
	lo -= 512
	hi += 512
	return {r = {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}, z = 1}
}

// What flags keep clear of: the drawing, and the points where something connects (a lead over
// one would look connected to it).
@(private = "file")
layout_taken :: proc(s: ^Schematic, v: View, flags: bool) -> Taken {
	taken := drawn_rects(s, v, false)
	mark :: proc(t: ^Taken, p: P) {taken_add(t, {f32(p.x) - 2, f32(p.y) - 2, 4, 4})}
	for pr in all_pins(s) do mark(&taken, pr.p)
	for f in s.flags {
		mark(&taken, f.pos)
		if flags do flag_take(&taken, v, f)
	}
	return taken
}

// The rectangles a flag is drawn in: its body (the tag, the ground symbol), the lead to it, and
// the tag's own short line. The leads start beside the point, where wires may end.
@(private = "file")
flag_parts :: proc(v: View, f: Flag) -> (body: Rect, leads: [2]Rect, n: int) {
	g := flag_shown(f)
	a, b := pf(f.pos), pf(g.pos)
	START :: 3
	if f.stub != {} {
		d := b - a
		leads[0] = line_rect(a + d * (START + 1) / max(vlen(d), START + 1), b)
		n = 1
	}
	if is_ground(g) do return flag_rect(v, g), leads, n
	tip: [2]f32
	body, tip = label_tag(v, g)
	d := tip - b
	leads[n] = line_rect(b + d * (START + 1) / max(vlen(d), START + 1), tip)
	return body, leads, n + 1
}

@(private = "file")
flag_take :: proc(t: ^Taken, v: View, f: Flag) {
	body, leads, n := flag_parts(v, f)
	taken_add(t, body)
	for l in leads[:n] do taken_add(t, l)
}

// How much of the drawing a flag covers. A thin lead counts more than its area: it is as hard to
// read across a part as a tag is.
@(private = "file")
flag_covers :: proc(t: ^Taken, v: View, f: Flag) -> f32 {
	body, leads, n := flag_parts(v, f)
	area := taken_area(t, {body.x - 1, body.y - 1, body.w + 2, body.h + 2})
	for l in leads[:n] do area += 8 * taken_area(t, l)
	return area
}

// Turns f and gives it a lead: nearest first, the first place that covers nothing. Where all of
// them cover something: the one that covers the least, a near one before a far one.
@(private = "file")
flag_find_place :: proc(t: ^Taken, v: View, f: ^Flag) {
	// after its own direction, a label's opposite one, then up and down; a ground's sides, then
	// upside down
	turns := [4]u8{0, 1, 3, 2} if is_ground(f^) else [4]u8{0, 2, 3, 1}
	best, least, tried := f^, f32(1e30), 0
	try :: proc(t: ^Taken, v: View, f: Flag, best: ^Flag, least: ^f32, tried: ^int) -> bool {
		covered := flag_covers(t, v, f)
		if covered < FLAG_CLEAR {
			best^ = f
			return true
		}
		tried^ += 1
		if cost := covered + f32(tried^) * 4; cost < least^ do best^, least^ = f, cost
		return false
	}
	search: for k in 0 ..= i32(FLAG_STEPS) {
		g := f^
		for turn in turns { // a straight lead
			g.turn = turn
			g.stub = flag_dir(g) * k * FLAG_STEP
			if try(t, v, g, &best, &least, &tried) do break search
		}
		if k == 0 do continue
		for turn in turns { // a lead with a bend: the flag to its side
			g.turn = turn
			d := flag_dir(g)
			for side in ([2]P{{d.y, -d.x}, {-d.y, d.x}}) {
				g.stub = side * k * FLAG_STEP
				if try(t, v, g, &best, &least, &tried) do break search
			}
		}
	}
	f.stub, f.turn = best.stub, best.turn
}

// The way a flag points from where it connects: a label with no rotation to the right, a ground
// down.
@(private = "file")
flag_dir :: proc(f: Flag) -> P {
	return xform_p({}, (f.rot + f.turn) % 4, false, {0, 1} if is_ground(f) else {1, 0})
}
