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

// The schematic: parts, wires, net flags (labels and grounds) and texts (comments and
// SPICE directives). Coordinates are integer schematic units (16 per grid step).

P :: [2]i32

Attr :: struct {
	key, val: string,
}

Comp :: struct {
	sym:    string,
	ref:    string,
	value:  string,
	// the library file (base name) of the model the value names, when picked from one: that
	// file's model, never another of the name (model_find); "" for the model the name finds
	// (Vspice's own, the schematic's directives)
	lib:    string,
	pos:    P,
	rot:    u8, // quarter turns clockwise
	mirror: bool,
	// a value of a name and parameters ("ferrite R=1k", "uopamp2 GBW=5Meg"): the parameters
	// written on the schematic too (else the name alone)
	show_params: bool,
	attrs:  [dynamic]Attr, // extra fields for the :spice template
	// where the name and value were dragged to, from their usual place (schematic units)
	ref_off, val_off: P,
	sel:    bool,
}

Wire :: struct {
	a, b: P,
	sel:  bool,
}

Flag :: struct {
	name: string, // "0" = ground
	pos:  P,
	rot:  u8, // label text direction / ground orientation
	sel:  bool,
	port: Port_Kind, // a pin of the schematic's own symbol (sheets.odin)
	// where it is drawn, to keep clear of the rest (flags_layout; not saved): the end of a lead
	// from pos, and quarter turns from rot
	stub: P,
	turn: u8,
}

// A label that is a port: the schematic's connection to the ones that use it as a block.
Port_Kind :: enum u8 {None, In, Out, Inout}
PORT_NAMES := [Port_Kind]string{.None = "none", .In = "in", .Out = "out", .Inout = "inout"}

flag_clone :: proc(f: Flag) -> Flag {
	r := f
	r.name = strings.clone(f.name)
	r.stub, r.turn = {}, 0
	return r
}

Text :: struct {
	pos:       P,
	text:      string,
	directive: bool,
	sel:       bool,
}

Schematic :: struct {
	comps:     [dynamic]Comp,
	wires:     [dynamic]Wire,
	flags:     [dynamic]Flag,
	texts:     [dynamic]Text,
	simulator: string, // per-schematic override ("" = settings)
	waves:     string, // EDN text of the waveform setup (panes and traces)
	// copies of what the schematic needs beyond a standard vspice (models.odin, sch_embed),
	// so that the file simulates anywhere
	embedded:     [dynamic]Embedded_Model,
	embedded_sym: [dynamic]string, // EDN maps of the symbols of imported / own parts
	// the files its Lua blocks read and the modules they require (name: the path the code gives,
	// "curve.csv", "util/interp.lua"; from: the folder it was copied from)
	embedded_files: [dynamic]Embedded_Model,
	// the schematics its parts are blocks of (name: the path their symbol gives; from: the file's
	// name; text: the schematic's EDN map)
	embedded_sheets: [dynamic]Embedded_Model,
}

Embedded_Model :: struct {
	name: string, // lower case
	from: string, // the file it was copied from (an .include's file name, or a library)
	text: string, // the .model / .subckt card
	// kept for the parts that name its library (Comp.lib) alone: their copy of a name that
	// finds another model (Lib_Entry.pinned)
	pinned: bool,
}

is_ground :: proc(f: Flag) -> bool {return f.name == "0"}

comp_free :: proc(c: ^Comp) {
	delete(c.sym); delete(c.ref); delete(c.value); delete(c.lib)
	for a in c.attrs {delete(a.key); delete(a.val)}
	delete(c.attrs)
}

// A copy of a schematic whose parts and texts can be changed for one netlist (their strings are
// the schematic's; all of it is temporary).
sch_draft :: proc(s: ^Schematic) -> ^Schematic {
	d := new_clone(s^, context.temp_allocator)
	d.comps = make([dynamic]Comp, len(s.comps), context.temp_allocator)
	copy(d.comps[:], s.comps[:])
	d.texts = make([dynamic]Text, len(s.texts), context.temp_allocator)
	copy(d.texts[:], s.texts[:])
	return d
}

sch_free :: proc(s: ^Schematic) {
	for &c in s.comps do comp_free(&c)
	for f in s.flags do delete(f.name)
	for t in s.texts do delete(t.text)
	delete(s.comps); delete(s.wires); delete(s.flags); delete(s.texts)
	delete(s.simulator); delete(s.waves)
	embedded_free(s)
	delete(s.embedded); delete(s.embedded_sym); delete(s.embedded_files); delete(s.embedded_sheets)
	s^ = {}
}

comp_clone :: proc(c: Comp) -> Comp {
	r := c
	r.sym = strings.clone(c.sym)
	r.ref = strings.clone(c.ref)
	r.value = strings.clone(c.value)
	r.lib = strings.clone(c.lib)
	r.attrs = make([dynamic]Attr)
	for a in c.attrs do append(&r.attrs, Attr{strings.clone(a.key), strings.clone(a.val)})
	return r
}

// A part's new value; one of another model name than before no longer names the library the
// old one was picked from (Comp.lib).
comp_set_value :: proc(c: ^Comp, v: string) {
	if value_name(c.value) != value_name(v) do set_str(&c.lib, "")
	set_str(&c.value, v)
}

// A value's model name (its first word), lower case; "" for none.
value_name :: proc(v: string) -> string {
	f := strings.fields(v, context.temp_allocator)
	return lower(f[0]) if len(f) > 0 else ""
}

comp_attr :: proc(c: ^Comp, key: string) -> string {
	for a in c.attrs do if a.key == key do return a.val
	return ""
}

// The part's phase option (its symbol's :phase) is on.
comp_phase_on :: proc(c: ^Comp) -> bool {return comp_attr(c, "phase") == "on"}

comp_set_attr :: proc(c: ^Comp, key, val: string) {
	for &a in c.attrs do if a.key == key {
		set_str(&a.val, val)
		return
	}
	append(&c.attrs, Attr{strings.clone(key), strings.clone(val)})
}

comp_remove_attr :: proc(c: ^Comp, key: string) {
	for a, i in c.attrs do if a.key == key {
		delete(a.key)
		delete(a.val)
		ordered_remove(&c.attrs, i)
		return
	}
}

// ---------------------------------------------------------------------------
// Geometry

xform_f :: proc(pos: P, rot: u8, mirror: bool, p: [2]f32) -> [2]f32 {
	q := p
	if mirror do q.x = -q.x
	for _ in 0 ..< rot % 4 do q = {-q.y, q.x}
	return q + {f32(pos.x), f32(pos.y)}
}

xform_p :: proc(pos: P, rot: u8, mirror: bool, p: P) -> P {
	q := p
	if mirror do q.x = -q.x
	for _ in 0 ..< rot % 4 do q = {-q.y, q.x}
	return q + pos
}

comp_xf :: proc(c: ^Comp, p: [2]f32) -> [2]f32 {return xform_f(c.pos, c.rot, c.mirror, p)}

comp_pin :: proc(c: ^Comp, s: ^Symbol, i: int) -> P {return xform_p(c.pos, c.rot, c.mirror, s.pins[i].at)}

// A part whose symbol Vspice does not have (an LTspice chip, a symbol from elsewhere): the
// circuit cannot be simulated without it.
unknown_symbol_error :: proc(c: ^Comp) -> string {
	return fmt.tprintf(
		"%s: unknown symbol \"%s\": Vspice has no symbol of that name, so the circuit cannot run with it. Correct: " +
		"replace the part with one of Vspice's (Parts…), or make the symbol (Symbols › New symbol…)",
		c.ref, c.sym,
	)
}

// The box of a part with no symbol: its "? name" label (as sch_view draws it), so it can be
// selected, moved and deleted.
unknown_comp_bounds :: proc(c: ^Comp) -> (lo, hi: [2]f32) {
	lo = pf(c.pos)
	return lo, lo + {f32(len(c.sym) + 2) * S.text_size * 0.6, S.text_size * 1.3}
}

// A part's box: its symbol's, or the label of a part with no symbol.
comp_box :: proc(c: ^Comp) -> (lo, hi: [2]f32) {
	if sym := symbol_find(c.sym); sym != nil do return comp_bounds(c, sym)
	return unknown_comp_bounds(c)
}

// Rotated bounding box of a part (schematic units).
comp_bounds :: proc(c: ^Comp, s: ^Symbol) -> (lo, hi: [2]f32) {
	a := comp_xf(c, s.lo)
	b := comp_xf(c, s.hi)
	return {min(a.x, b.x), min(a.y, b.y)}, {max(a.x, b.x), max(a.y, b.y)}
}

// The box lo … hi grown to hold p.
box_add :: proc(lo, hi: ^[2]f32, p: [2]f32) {
	lo.x = min(lo.x, p.x); lo.y = min(lo.y, p.y)
	hi.x = max(hi.x, p.x); hi.y = max(hi.y, p.y)
}

// p lies on segment a-b (endpoints included).
on_segment :: proc(p, a, b: P) -> bool {
	if p.x < min(a.x, b.x) || p.x > max(a.x, b.x) || p.y < min(a.y, b.y) || p.y > max(a.y, b.y) do return false
	cross := i64(b.x - a.x) * i64(p.y - a.y) - i64(b.y - a.y) * i64(p.x - a.x)
	return cross == 0
}

// p lies strictly inside segment a-b.
in_segment :: proc(p, a, b: P) -> bool {return p != a && p != b && on_segment(p, a, b)}

seg_dist :: proc(p, a, b: [2]f32) -> f32 {
	d := b - a
	l2 := d.x * d.x + d.y * d.y
	if l2 < 1e-9 do return vlen(p - a)
	t := clamp(((p.x - a.x) * d.x + (p.y - a.y) * d.y) / l2, 0, 1)
	return vlen(p - (a + d * t))
}

vlen :: proc(v: [2]f32) -> f32 {return math.sqrt(v.x * v.x + v.y * v.y)}

pf :: proc(p: P) -> [2]f32 {return {f32(p.x), f32(p.y)}}

snap_to :: proc(p: [2]f32, grid: int) -> P {
	g := f32(grid)
	return {i32(math.round(p.x / g) * g), i32(math.round(p.y / g) * g)}
}

// ---------------------------------------------------------------------------
// Connectivity

Net_Info :: struct {
	names:      [dynamic]string, // net index -> name ("0" ground)
	pin_net:    [dynamic][]int, // per part, per pin
	wire_net:   [dynamic]int,
	flag_net:   [dynamic]int,
	point_net:  map[P]int,
	junctions:  [dynamic]P,
	open_pins:  [dynamic]P,
	warnings:   [dynamic]string,
	label_of:   [dynamic]bool, // net has a user-given name
	units:      [dynamic]string, // what the net's voltage stands for, by its pins ("°C"); "": volts
	pin_flags:  [dynamic]Flag, // labels drawn at open pins that name their net (thermal_net_name); not in the schematic
}

// The direction of a label at pin k of a part (Flag.rot): away from the part, on the side of it
// the pin is nearest to.
@(private = "file")
pin_label_rot :: proc(c: ^Comp, sym: ^Symbol, k: int) -> u8 {
	lo, hi := comp_box(c)
	p := pf(comp_pin(c, sym, k))
	side := [4]f32{hi.x - p.x, hi.y - p.y, p.x - lo.x, p.y - lo.y} // right, down, left, up
	return u8(slice.min_index(side[:]))
}

@(private = "file")
uf_find :: proc(parent: []int, i: int) -> int {
	r := i
	for parent[r] != r do r = parent[r]
	x := i
	for parent[x] != r {
		n := parent[x]
		parent[x] = r
		x = n
	}
	return r
}

@(private = "file")
uf_union :: proc(parent: []int, a, b: int) {
	ra, rb := uf_find(parent, a), uf_find(parent, b)
	if ra != rb do parent[max(ra, rb)] = min(ra, rb)
}

// The net a label names: "GND" (any case) is ground, "0", as SPICE users write it.
net_label_name :: proc(name: string) -> string {return "0" if strings.equal_fold(name, "gnd") else name}

// Works out the nets. All results use the temp allocator.
nets_build :: proc(s: ^Schematic, net_prefix := "N") -> Net_Info {
	ni: Net_Info
	ta := context.temp_allocator
	ni.names = make([dynamic]string, ta)
	ni.pin_net = make([dynamic][]int, ta)
	ni.wire_net = make([dynamic]int, ta)
	ni.flag_net = make([dynamic]int, ta)
	ni.point_net = make(map[P]int, 256, ta)
	ni.junctions = make([dynamic]P, ta)
	ni.open_pins = make([dynamic]P, ta)
	ni.warnings = make([dynamic]string, ta)
	ni.label_of = make([dynamic]bool, ta)

	idx := make(map[P]int, 256, ta)
	pts := make([dynamic]P, ta)
	add_pt :: proc(idx: ^map[P]int, pts: ^[dynamic]P, p: P) -> int {
		if i, ok := idx[p]; ok do return i
		idx[p] = len(pts)
		append(pts, p)
		return len(pts) - 1
	}
	for w in s.wires {
		add_pt(&idx, &pts, w.a)
		add_pt(&idx, &pts, w.b)
	}
	pin_pts := make([dynamic][]P, ta)
	optional_pts := make([dynamic]P, ta) // pins that may be left open (Pin_Def.optional)
	for &c in s.comps {
		sym := symbol_find(c.sym)
		n := len(sym.pins) if sym != nil else 0
		pp := make([]P, n, ta)
		for i in 0 ..< n {
			pp[i] = comp_pin(&c, sym, i)
			add_pt(&idx, &pts, pp[i])
			if sym.pins[i].optional do append(&optional_pts, pp[i])
		}
		append(&pin_pts, pp)
	}
	for f in s.flags do add_pt(&idx, &pts, f.pos)

	parent := make([]int, len(pts), ta)
	for i in 0 ..< len(parent) do parent[i] = i
	for w in s.wires do uf_union(parent, idx[w.a], idx[w.b])
	// a point inside a wire connects to it (T junctions, pins on wires)
	inside := make([]int, len(pts), ta) // how many wires pass through the point
	// only the wires of the point's row and column, and the slanted ones, can
	rows, cols := make(map[i32][dynamic]int, 64, ta), make(map[i32][dynamic]int, 64, ta)
	slanted := make([dynamic]int, ta)
	put :: proc(m: ^map[i32][dynamic]int, key: i32, k: int) {
		if key not_in m^ do m[key] = make([dynamic]int, context.temp_allocator)
		append(&m[key], k)
	}
	for w, k in s.wires {
		if w.a.y == w.b.y do put(&rows, w.a.y, k)
		else if w.a.x == w.b.x do put(&cols, w.a.x, k)
		else do append(&slanted, k)
	}
	for p, i in pts {
		row, col := rows[p.y], cols[p.x]
		for near in ([3][]int{row[:], col[:], slanted[:]}) {
			for k in near {
				w := s.wires[k]
				if in_segment(p, w.a, w.b) {
					uf_union(parent, i, idx[w.a])
					inside[i] += 1
				}
			}
		}
	}
	// labels with the same name are one net
	first_of := make(map[string]int, 16, ta)
	for f in s.flags {
		i := idx[f.pos]
		// (any case: the simulators read "OUT" and "out" as one node; "GND" is ground)
		name := lower(net_label_name(f.name))
		if j, ok := first_of[name]; ok do uf_union(parent, i, j)
		else do first_of[name] = i
	}
	// net names
	root_net := make(map[int]int, 64, ta)
	root_name := make(map[int]string, 64, ta)
	for f in s.flags {
		r := uf_find(parent, idx[f.pos])
		name := net_label_name(f.name)
		if old, ok := root_name[r]; ok {
			if !strings.equal_fold(old, name) {
				if old == "0" || name == "0" {
					append(&ni.warnings, fmt.tprintf(
						"net label \"%s\" is connected to ground", name if old == "0" else old,
					))
					root_name[r] = "0"
				} else {
					append(&ni.warnings, fmt.tprintf(
						"one net has two names: \"%s\" and \"%s\" (\"%s\" is used)", old, name, min(old, name),
					))
					root_name[r] = min(old, name)
				}
			}
		} else {
			root_name[r] = name
		}
	}
	// unnamed nets numbered from top-left to bottom-right
	order := make([dynamic]int, ta)
	for i in 0 ..< len(pts) do if uf_find(parent, i) == i do append(&order, i)
	// sort the roots by the position of their point
	slice.sort_by_with_data(order[:], proc(a, b: int, data: rawptr) -> bool {
		at := ([^]P)(data)
		pa, pb := at[a], at[b]
		return pa.y < pb.y || (pa.y == pb.y && pa.x < pb.x)
	}, raw_data(pts))
	used := make(map[string]bool, 64, ta)
	for _, n in root_name do used[lower(n)] = true
	// a net without a label that a pin names (a junction's temperature)
	pin_name := make(map[int]string, 8, ta)
	for &c, ci in s.comps do for p, k in pin_pts[ci] {
		r := uf_find(parent, idx[p])
		n := thermal_net_name(&c, symbol_find(c.sym), k)
		if len(n) == 0 || r in root_name || r in pin_name || used[lower(n)] do continue
		pin_name[r] = n
		used[lower(n)] = true
	}
	auto_n := 1
	for r in order {
		name, named := root_name[r]
		if !named do name = pin_name[r]
		if len(name) == 0 {
			for {
				name = fmt.tprintf("%s%03d", net_prefix, auto_n)
				auto_n += 1
				if !used[lower(name)] do break
			}
		}
		root_net[r] = len(ni.names)
		append(&ni.names, name)
		append(&ni.label_of, named)
	}
	net_of :: proc(parent: []int, root_net: map[int]int, i: int) -> int {return root_net[uf_find(parent, i)]}
	for p, i in pts do ni.point_net[p] = net_of(parent, root_net, i)
	for pp in pin_pts {
		nets := make([]int, len(pp), ta)
		for p, k in pp do nets[k] = ni.point_net[p]
		append(&ni.pin_net, nets)
	}
	ni.units = make([dynamic]string, len(ni.names), ta)
	for &c, ci in s.comps do for net, k in ni.pin_net[ci] {
		if u := symbol_find(c.sym).pins[k].unit; len(u) > 0 && ni.names[net] != "0" do ni.units[net] = u
	}
	for w in s.wires do append(&ni.wire_net, ni.point_net[w.a])
	for f in s.flags do append(&ni.flag_net, ni.point_net[f.pos])

	// junction dots and unconnected pins
	ends := make([]int, len(pts), ta)
	pins_at := make([]int, len(pts), ta)
	flags_at := make([]int, len(pts), ta)
	for w in s.wires {
		ends[idx[w.a]] += 1
		ends[idx[w.b]] += 1
	}
	for pp in pin_pts do for p in pp do pins_at[idx[p]] += 1
	for f in s.flags do flags_at[idx[f.pos]] += 1
	optional_at := make([]int, len(pts), ta)
	for p in optional_pts do optional_at[idx[p]] += 1
	for p, i in pts {
		n := ends[i] + 2 * inside[i] + pins_at[i]
		if ends[i] + inside[i] > 0 && n >= 3 do append(&ni.junctions, p)
		if pins_at[i] == 1 && optional_at[i] == 0 && ends[i] + inside[i] + flags_at[i] == 0 do append(&ni.open_pins, p)
	}
	ni.pin_flags = make([dynamic]Flag, ta)
	for &c, ci in s.comps do for p, k in pin_pts[ci] {
		i := idx[p]
		if pins_at[i] != 1 || ends[i] + inside[i] + flags_at[i] > 0 do continue
		sym := symbol_find(c.sym)
		name := ni.names[ni.point_net[p]]
		if name == thermal_net_name(&c, sym, k) {
			append(&ni.pin_flags, Flag{name = name, pos = p, rot = pin_label_rot(&c, sym, k)})
		}
	}
	return ni
}

// ---------------------------------------------------------------------------
// Editing helpers

// Next free name for a prefix: R1, R2 …
next_ref :: proc(s: ^Schematic, prefix: string) -> string {
	n := 0
	for c in s.comps {
		if len(c.ref) > len(prefix) && strings.equal_fold(c.ref[:len(prefix)], prefix) {
			if v, ok := parse_int_str(c.ref[len(prefix):]); ok do n = max(n, v)
		}
	}
	return fmt.tprintf("%s%d", prefix, n + 1)
}

parse_int_str :: proc(s: string) -> (int, bool) {
	if len(s) == 0 do return 0, false
	v := 0
	for ch in s {
		if ch < '0' || ch > '9' do return 0, false
		v = v * 10 + int(ch - '0')
		if v > 1 << 53 do return 0, false // too long to count from
	}
	return v, true
}

// All pin positions with their part index.
Pin_Ref :: struct {
	p:    P,
	comp: int,
	pin:  int,
}

all_pins :: proc(s: ^Schematic) -> []Pin_Ref {
	out := make([dynamic]Pin_Ref, context.temp_allocator)
	for &c, ci in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil do continue
		for _, k in sym.pins do append(&out, Pin_Ref{comp_pin(&c, sym, k), ci, k})
	}
	return out[:]
}

// Adds a wire segment. With cut_through, it connects to the parts it runs through at their pins
// and does not short them (cut_wires_at_part).
add_wire :: proc(s: ^Schematic, a, b: P, cut_through: bool) {
	if a == b do return
	append(&s.wires, Wire{a = a, b = b})
	if cut_through do for ci in 0 ..< len(s.comps) do cut_wires_at_part(s, ci, {{a = a, b = b}})
	wires_cleanup(s)
}

// Puts part ci in series with the wires it lies on, instead of shorted by them: where the wires
// `under` run straight from one of its pins to the next, they are cut between the two. Pins that
// were joined already (part wi of `was`, the schematic before a move or the one pasted) stay so.
cut_wires_at_part :: proc(s: ^Schematic, ci: int, under: []Wire, was: ^Schematic = nil, wi := 0) {
	sym := symbol_find(s.comps[ci].sym)
	if sym == nil || len(under) == 0 do return
	Touch :: struct {
		p:   P,
		pin: int,
	}
	pins := make([dynamic]Touch, context.temp_allocator)
	for _, k in sym.pins {
		p := comp_pin(&s.comps[ci], sym, k)
		for w in under do if on_segment(p, w.a, w.b) {
			append(&pins, Touch{p, k})
			break
		}
	}
	nets: []int // of its pins in `was`, when needed
	for x, i in pins do next: for y in pins[i + 1:] {
		if x.p == y.p do continue
		for z in pins do if in_segment(z.p, x.p, y.p) do continue next // not neighbours
		if !wires_span(under, x.p, y.p) || !wires_span(s.wires[:], x.p, y.p) do continue
		if was != nil {
			if nets == nil do nets = nets_build(was).pin_net[wi]
			if nets[x.pin] == nets[y.pin] do continue
		}
		cut_wires_between(s, x.p, y.p)
	}
}

// The wires that lie on the grid line through a and b run from a to b without a gap.
@(private = "file")
wires_span :: proc(wires: []Wire, a, b: P) -> bool {
	at := a
	for at != b {
		next := at
		for w in wires {
			if !wire_on_line(w, a, b) || !on_segment(at, w.a, w.b) do continue
			for e in ([2]P{w.a, w.b}) {
				if along(e, a, b) >= along(b, a, b) do return true
				if along(e, a, b) > along(next, a, b) do next = e
			}
		}
		if next == at do return false
		at = next
	}
	return true
}

// Cuts the wires between a and b at one place, so that what connects to them in between stays
// connected to one of the two: the longest piece is taken out.
@(private = "file")
cut_wires_between :: proc(s: ^Schematic, a, b: P) {
	stops := wire_stops(s, a, b)
	u, v := a, a
	for p, i in stops[1:] {
		if along(p, a, b) - along(stops[i], a, b) > along(v, a, b) - along(u, a, b) do u, v = stops[i], p
	}
	for i := len(s.wires) - 1; i >= 0; i -= 1 {
		w := s.wires[i]
		if !wire_on_line(w, a, b) do continue
		lo, hi := w.a, w.b
		if along(lo, a, b) > along(hi, a, b) do lo, hi = hi, lo
		if along(hi, a, b) <= along(u, a, b) || along(lo, a, b) >= along(v, a, b) do continue
		ordered_remove(&s.wires, i)
		if along(lo, a, b) < along(u, a, b) do append(&s.wires, Wire{a = lo, b = u, sel = w.sel})
		if along(hi, a, b) > along(v, a, b) do append(&s.wires, Wire{a = v, b = hi, sel = w.sel})
	}
}

// a, b and the points between them where something connects to a wire from a to b (a pin, a
// label, a branch), in order from a.
wire_stops :: proc(s: ^Schematic, a, b: P) -> []P {
	out := make([dynamic]P, context.temp_allocator)
	append(&out, a, b)
	for pr in all_pins(s) do if in_segment(pr.p, a, b) do append(&out, pr.p)
	for f in s.flags do if in_segment(f.pos, a, b) do append(&out, f.pos)
	for w in s.wires {
		on := wire_on_line(w, a, b)
		for e in ([2]P{w.a, w.b}) {
			if !in_segment(e, a, b) do continue
			branch := !on
			// the end of a piece of the wire itself: a connection when another wire crosses there
			if on do for x in s.wires do if !wire_on_line(x, a, b) && on_segment(e, x.a, x.b) do branch = true
			if branch do append(&out, e)
		}
	}
	context.user_ptr = &[2]P{a, b}
	slice.sort_by(out[:], proc(x, y: P) -> bool {
		l := (^[2]P)(context.user_ptr)
		return along(x, l[0], l[1]) < along(y, l[0], l[1])
	})
	return out[:]
}

// How far p is along the line from a to b (times the line's length).
@(private = "file")
along :: proc(p, a, b: P) -> i64 {return i64(p.x - a.x) * i64(b.x - a.x) + i64(p.y - a.y) * i64(b.y - a.y)}

@(private = "file")
wire_on_line :: proc(w: Wire, a, b: P) -> bool {return on_line(w.a, a, b - a) && on_line(w.b, a, b - a)}

// Where a two-pin part placed with its middle at m goes when m is on a wire: turned along the
// wire, both pins on it, clear of the wire's ends and of what connects to it. ok false: there is
// no wire at m, or no room on it.
place_on_wire :: proc(
	s: ^Schematic, sym: ^Symbol, m: [2]f32, rot: u8, mirror: bool, grid: int,
) -> (pos: P, r: u8, ok: bool) {
	if len(sym.pins) != 2 do return
	pins :: proc(sym: ^Symbol, rot: u8, mirror: bool) -> (a, d: P) {
		a = xform_p({}, rot, mirror, sym.pins[0].at)
		return a, xform_p({}, rot, mirror, sym.pins[1].at) - a
	}
	first, d := pins(sym, rot, mirror)
	if (d.x == 0) == (d.y == 0) do return // not a straight part
	best := f32(grid) * 0.75
	wire: Wire
	for w in s.wires {
		if (w.a.x == w.b.x) == (w.a.y == w.b.y) do continue
		// at a corner or a crossing: the wire that runs the part's way
		dist := seg_dist(m, pf(w.a), pf(w.b)) + (0 if (w.a.x == w.b.x) == (d.x == 0) else 0.01)
		if dist < best do best, wire, ok = dist, w, true
	}
	if !ok do return
	ok = false
	r = rot
	if (wire.a.x == wire.b.x) != (d.x == 0) {
		r = (rot + 3) % 4
		first, d = pins(sym, r, mirror)
	}
	axis := 0 if d.y == 0 else 1
	if wire.a[axis] > wire.b[axis] do wire.a, wire.b = wire.b, wire.a
	span := abs(d[axis])
	stops := wire_stops(s, wire.a, wire.b)
	for hi, i in stops[1:] {
		lo := stops[i]
		if m[axis] > f32(hi[axis]) && i + 2 < len(stops) do continue
		if hi[axis] - lo[axis] < span do return
		at := wire.a // the pin nearer wire.a
		at[axis] = clamp(snap_to(m - f32(span) / 2, grid)[axis], lo[axis], hi[axis] - span)
		if d[axis] < 0 do at[axis] += span // pin 1 is the far one
		return at - first, r, true
	}
	return
}

// Joins collinear wires that overlap, or that meet end to end where nothing else connects,
// and removes zero-length and duplicate wires.
wires_cleanup :: proc(s: ^Schematic) {
	for i := len(s.wires) - 1; i >= 0; i -= 1 do if s.wires[i].a == s.wires[i].b do ordered_remove(&s.wires, i)
	// the pins and labels, which merging wires does not change: looked up once
	fixed := make(map[P]bool, 64, context.temp_allocator)
	for f in s.flags do fixed[f.pos] = true
	for pr in all_pins(s) do fixed[pr.p] = true
	for changed := true; changed; {
		changed = false
		for i := 0; i < len(s.wires); i += 1 {
			for j := i + 1; j < len(s.wires); {
				m, ok := try_merge(s, s.wires[i], s.wires[j], fixed)
				if !ok {
					j += 1
					continue
				}
				m.sel = s.wires[i].sel || s.wires[j].sel
				s.wires[i] = m
				ordered_remove(&s.wires, j)
				changed = true
				j = i + 1 // (longer now: those passed over may join it)
			}
		}
	}
}

@(private = "file")
try_merge :: proc(s: ^Schematic, w1, w2: Wire, fixed: map[P]bool) -> (Wire, bool) {
	// collinear?
	d1 := w1.b - w1.a
	if !(on_line(w2.a, w1.a, d1) && on_line(w2.b, w1.a, d1)) do return {}, false
	// parametrise along d1
	axis := 0 if abs(d1.x) >= abs(d1.y) else 1
	lo1, hi1 := min(w1.a[axis], w1.b[axis]), max(w1.a[axis], w1.b[axis])
	lo2, hi2 := min(w2.a[axis], w2.b[axis]), max(w2.a[axis], w2.b[axis])
	if hi1 < lo2 || hi2 < lo1 do return {}, false
	if hi1 == lo2 || hi2 == lo1 {
		// end to end: only when the shared point has no other connection
		shared := w1.b if (w1.b == w2.a || w1.b == w2.b) else w1.a
		if fixed[shared] || point_busy(s, shared, w1, w2) do return {}, false
	}
	// the union: the two extreme endpoints
	ps := [4]P{w1.a, w1.b, w2.a, w2.b}
	lo, hi := ps[0], ps[0]
	for p in ps {
		if p[axis] < lo[axis] do lo = p
		if p[axis] > hi[axis] do hi = p
	}
	return Wire{a = lo, b = hi}, true
}

@(private = "file")
on_line :: proc(p, a: P, d: P) -> bool {
	return i64(d.x) * i64(p.y - a.y) - i64(d.y) * i64(p.x - a.x) == 0
}

// Another wire than w1 and w2 connects at p.
@(private = "file")
point_busy :: proc(s: ^Schematic, p: P, w1, w2: Wire) -> bool {
	for w in s.wires {
		if (w.a == w1.a && w.b == w1.b) || (w.a == w2.a && w.b == w2.b) do continue
		if on_segment(p, w.a, w.b) do return true
	}
	return false
}

// Wires made diagonal by dragging become two straight segments (an L).
wires_orthogonalize :: proc(s: ^Schematic, moved_ends: map[P]bool) {
	n := len(s.wires)
	for i in 0 ..< n {
		w := s.wires[i]
		if w.a.x == w.b.x || w.a.y == w.b.y do continue
		// the moved end is the one that left its line; bend near it
		corner: P
		if moved_ends[w.b] {
			corner = {w.b.x, w.a.y} if abs(w.b.x - w.a.x) >= abs(w.b.y - w.a.y) else {w.a.x, w.b.y}
		} else {
			corner = {w.a.x, w.b.y} if abs(w.b.x - w.a.x) >= abs(w.b.y - w.a.y) else {w.b.x, w.a.y}
		}
		s.wires[i].b = corner
		append(&s.wires, Wire{a = corner, b = w.b, sel = w.sel})
	}
	wires_cleanup(s)
}

// ---------------------------------------------------------------------------
// EDN file format

sch_to_edn :: proc(s: ^Schematic) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, ";; Vspice schematic (EDN)\n")
	strings.write_string(&b, generated_line(";;"))
	strings.write_string(&b, "{:vspice-schematic 1")
	if len(s.simulator) > 0 do fmt.sbprintf(&b, "\n :simulator :%s", s.simulator)
	strings.write_string(&b, "\n :components [")
	for c, i in s.comps {
		if i > 0 do strings.write_string(&b, "\n              ")
		fmt.sbprintf(&b, "{{:symbol %s :ref %s :value %s", edn_quoted(c.sym), edn_quoted(c.ref), edn_quoted(c.value))
		if len(c.lib) > 0 do fmt.sbprintf(&b, " :lib %s", edn_quoted(c.lib))
		fmt.sbprintf(&b, " :at [%d %d]", c.pos.x, c.pos.y)
		if c.rot != 0 do fmt.sbprintf(&b, " :rot %d", int(c.rot) * 90)
		if c.mirror do strings.write_string(&b, " :mirror true")
		if c.show_params do strings.write_string(&b, " :show-params true")
		if c.ref_off != {} do fmt.sbprintf(&b, " :ref-offset [%d %d]", c.ref_off.x, c.ref_off.y)
		if c.val_off != {} do fmt.sbprintf(&b, " :value-offset [%d %d]", c.val_off.x, c.val_off.y)
		if len(c.attrs) > 0 {
			strings.write_string(&b, " :attrs {")
			for a, k in c.attrs {
				if k > 0 do strings.write_byte(&b, ' ')
				fmt.sbprintf(&b, "%s %s", edn_quoted(a.key), edn_quoted(a.val))
			}
			strings.write_string(&b, "}")
		}
		strings.write_string(&b, "}")
	}
	strings.write_string(&b, "]\n :wires [")
	for w, i in s.wires {
		if i > 0 do strings.write_string(&b, (i % 4 == 0) ? "\n         " : " ")
		fmt.sbprintf(&b, "[%d %d %d %d]", w.a.x, w.a.y, w.b.x, w.b.y)
	}
	strings.write_string(&b, "]\n :flags [")
	for f, i in s.flags {
		if i > 0 do strings.write_string(&b, "\n         ")
		fmt.sbprintf(&b, "{{:name %s :at [%d %d]", edn_quoted(f.name), f.pos.x, f.pos.y)
		if f.rot != 0 do fmt.sbprintf(&b, " :rot %d", int(f.rot) * 90)
		if f.port != .None do fmt.sbprintf(&b, " :port :%s", PORT_NAMES[f.port])
		strings.write_string(&b, "}")
	}
	strings.write_string(&b, "]\n :texts [")
	for t, i in s.texts {
		if i > 0 do strings.write_string(&b, "\n         ")
		fmt.sbprintf(&b, "{{:at [%d %d] :text %s", t.pos.x, t.pos.y, edn_quoted(t.text))
		if t.directive do strings.write_string(&b, " :directive true")
		strings.write_string(&b, "}")
	}
	strings.write_string(&b, "]")
	if len(s.waves) > 0 do fmt.sbprintf(&b, "\n :waves %s", s.waves)
	if len(s.embedded) + len(s.embedded_sym) + len(s.embedded_files) + len(s.embedded_sheets) > 0 {
		strings.write_string(
			&b,
			"\n ;; copies of the models and symbols this schematic uses, so that it simulates on any\n" +
			" ;; computer with Vspice (used before the models of the computer that opens it; refreshed on\n" +
			" ;; every save, keeping the copies; :schematic :embed-models in settings.edn); :files, the files\n" +
			" ;; and modules its Lua blocks read (used where the computer has none of the name)",
		)
		copies :: proc(b: ^strings.Builder, list: []Embedded_Model) {
			for e, i in list {
				if i > 0 do strings.write_string(b, "\n                     ")
				fmt.sbprintf(b, "{{:name %s :from %s", edn_quoted(e.name), edn_quoted(e.from))
				if e.pinned do strings.write_string(b, " :pinned true")
				fmt.sbprintf(b, "\n                      :text %s}", edn_quoted(e.text))
			}
		}
		strings.write_string(&b, "\n :embedded {:models [")
		copies(&b, s.embedded[:])
		strings.write_string(&b, "]\n            :symbols [")
		for t, i in s.embedded_sym {
			if i > 0 do strings.write_string(&b, "\n                      ")
			strings.write_string(&b, t)
		}
		strings.write_string(&b, "]")
		if len(s.embedded_files) > 0 {
			strings.write_string(&b, "\n            :files [")
			copies(&b, s.embedded_files[:])
			strings.write_string(&b, "]")
		}
		if len(s.embedded_sheets) > 0 {
			strings.write_string(&b, "\n            ;; the schematics its blocks are (used where their files are not)")
			strings.write_string(&b, "\n            :sheets [")
			for e, i in s.embedded_sheets {
				if i > 0 do strings.write_string(&b, "\n                     ")
				fmt.sbprintf(&b, "{{:name %s :from %s\n                      ", edn_quoted(e.name), edn_quoted(e.from))
				fmt.sbprintf(&b, ":schematic %s}", e.text)
			}
			strings.write_string(&b, "]")
		}
		strings.write_string(&b, "}")
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(private = "file")
edn_p :: proc(m: Edn, key: string) -> P {
	v, ok := edn_get(m, key)
	if !ok || !edn_is_coll(v) || len(v.items) < 2 do return {}
	return {i32(math.round(edn_num(v.items[0]))), i32(math.round(edn_num(v.items[1])))}
}

@(private = "file")
edn_rot :: proc(m: Edn) -> u8 {
	r, ok := edn_f64(m, "rot")
	if !ok do return 0
	q := int(math.round(r / 90))
	return u8(((q % 4) + 4) % 4)
}

sch_from_edn :: proc(text: string) -> (s: Schematic, err: string) {
	v, perr := edn_parse(utf8_text(text), context.temp_allocator)
	if len(perr) > 0 do return {}, perr
	if v.kind != .Map || !edn_has(v, "vspice-schematic") {
		return {}, "not a Vspice schematic (no :vspice-schematic key)"
	}
	s.comps = make([dynamic]Comp)
	s.wires = make([dynamic]Wire)
	s.flags = make([dynamic]Flag)
	s.texts = make([dynamic]Text)
	s.simulator = strings.clone(edn_str(v, "simulator"))
	if cv, ok := edn_get(v, "components"); ok && edn_is_coll(cv) {
		for m in cv.items {
			c := Comp{
				sym = strings.clone(edn_str(m, "symbol")),
				ref = strings.clone(edn_str(m, "ref")),
				value = strings.clone(edn_str(m, "value")),
				lib = strings.clone(edn_str(m, "lib")),
				pos = edn_p(m, "at"),
				rot = edn_rot(m),
				mirror = edn_bool(m, "mirror"),
				show_params = edn_bool(m, "show-params"),
				attrs = make([dynamic]Attr),
				ref_off = edn_p(m, "ref-offset"),
				val_off = edn_p(m, "value-offset"),
			}
			if av, ok2 := edn_get(m, "attrs"); ok2 && av.kind == .Map {
				for i := 0; i + 1 < len(av.items); i += 2 {
					append(&c.attrs, Attr{strings.clone(av.items[i].s), strings.clone(edn_str_of(av.items[i + 1]))})
				}
			}
			append(&s.comps, c)
		}
	}
	if wv, ok := edn_get(v, "wires"); ok && edn_is_coll(wv) {
		for w in wv.items {
			if !edn_is_coll(w) || len(w.items) < 4 do continue
			n :: proc(e: Edn) -> i32 {return i32(math.round(edn_num(e)))}
			append(&s.wires, Wire{a = {n(w.items[0]), n(w.items[1])}, b = {n(w.items[2]), n(w.items[3])}})
		}
	}
	if fv, ok := edn_get(v, "flags"); ok && edn_is_coll(fv) {
		for m in fv.items {
			port, _ := enum_from_name(PORT_NAMES, edn_str(m, "port"))
			append(&s.flags, Flag{
				name = strings.clone(edn_str(m, "name")), pos = edn_p(m, "at"), rot = edn_rot(m), port = port,
			})
		}
	}
	if tv, ok := edn_get(v, "texts"); ok && edn_is_coll(tv) {
		for m in tv.items {
			append(&s.texts, Text{
				pos = edn_p(m, "at"), text = strings.clone(edn_str(m, "text")), directive = edn_bool(m, "directive"),
			})
		}
	}
	if wv, ok := edn_get(v, "waves"); ok && wv.kind == .Map {
		s.waves = strings.clone(edn_to_string(wv))
	}
	s.embedded = make([dynamic]Embedded_Model)
	s.embedded_sym = make([dynamic]string)
	s.embedded_files = make([dynamic]Embedded_Model)
	s.embedded_sheets = make([dynamic]Embedded_Model)
	if ev, ok := edn_get(v, "embedded"); ok && ev.kind == .Map {
		if hv, ok2 := edn_get(ev, "sheets"); ok2 && edn_is_coll(hv) {
			for m in hv.items do if t, has := edn_get(m, "schematic"); has && t.kind == .Map {
				append(&s.embedded_sheets, Embedded_Model{
					name = strings.clone(edn_str(m, "name")), from = strings.clone(edn_str(m, "from")),
					text = strings.clone(edn_to_string(t)),
				})
			}
		}
		if fv, ok2 := edn_get(ev, "files"); ok2 && edn_is_coll(fv) {
			for m in fv.items do if m.kind == .Map {
				append(&s.embedded_files, Embedded_Model{
					name = strings.clone(edn_str(m, "name")), from = strings.clone(edn_str(m, "from")),
					text = strings.clone(edn_str(m, "text")),
				})
			}
		}
		if mv, ok2 := edn_get(ev, "models"); ok2 && edn_is_coll(mv) {
			for m in mv.items {
				t := edn_str(m, "text")
				if len(t) == 0 do continue
				append(&s.embedded, Embedded_Model{
					strings.clone(lower(edn_str(m, "name"))), strings.clone(edn_str(m, "from")), strings.clone(t),
					edn_bool(m, "pinned"),
				})
			}
		}
		if sv, ok2 := edn_get(ev, "symbols"); ok2 && edn_is_coll(sv) {
			for m in sv.items do if m.kind == .Map do append(&s.embedded_sym, strings.clone(edn_to_string(m)))
		}
	}
	return s, ""
}

edn_str_of :: proc(v: Edn) -> string {
	#partial switch v.kind {
	case .String, .Keyword, .Symbol: return v.s
	case .Int: return fmt.tprintf("%d", v.i)
	case .Float: return fmt.tprintf("%v", v.f)
	case .Bool: return "true" if v.b else "false"
	}
	return ""
}

// Bounding box of everything (schematic units).
sch_bounds :: proc(s: ^Schematic) -> (lo, hi: [2]f32, ok: bool) {
	lo = {1e9, 1e9}
	hi = {-1e9, -1e9}
	for &c in s.comps {
		a, b := comp_box(&c)
		box_add(&lo, &hi, a); box_add(&lo, &hi, b)
		ok = true
	}
	for w in s.wires {box_add(&lo, &hi, pf(w.a)); box_add(&lo, &hi, pf(w.b)); ok = true}
	for f in s.flags {
		for p in ([2]P{f.pos, flag_shown(f).pos}) {box_add(&lo, &hi, pf(p) - 16); box_add(&lo, &hi, pf(p) + 16)}
		ok = true
	}
	for t in s.texts {
		lines := split_lines(t.text)
		w: f32 = 0
		for l in lines do w = max(w, f32(len(l)) * 8)
		box_add(&lo, &hi, pf(t.pos))
		box_add(&lo, &hi, pf(t.pos) + {w, f32(len(lines)) * 18})
		ok = true
	}
	return
}

// Opens a schematic file (.edn, or .asc imported).
load_schematic_file :: proc(path: string) -> (s: Schematic, warnings: []string, err: string) {
	data, ok := read_bytes(path, context.temp_allocator)
	if !ok do return {}, nil, fmt.tprintf("cannot read %s", path)
	if file_ext_lower(path) == "asc" {
		sch, w, e := asc_import(data)
		return sch, w[:], e
	}
	if why := unreadable_library(string(data)); len(why) > 0 && file_ext_lower(path) != "edn" {
		return {}, nil, tcat(base_name(path), why)
	}
	if is_netlist_ext(path) || (file_ext_lower(path) != "edn" && is_circuit_netlist(string(data))) {
		sch, w, e := netlist_import(string(data))
		return sch, w[:], e
	}
	sch, e := sch_from_edn(string(data))
	if len(e) > 0 do return {}, nil, fmt.tprintf("%s: %s", path, e)
	register_embedded_symbols(&sch, path)
	unknown := make([dynamic]string, context.temp_allocator)
	for &c in sch.comps do if symbol_find(c.sym) == nil do append(&unknown, unknown_symbol_error(&c))
	return sch, unknown[:], ""
}
