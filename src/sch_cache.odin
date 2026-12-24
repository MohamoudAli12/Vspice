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

import "core:hash"
import "core:mem/virtual"
import "core:slice"

// What drawing a schematic needs of all of it, whatever is in view: its nets and where its flags
// go. Kept from frame to frame, made again when the schematic (or a setting they depend on) is
// another than before.
Sch_Shown :: struct {
	arena: virtual.Arena, // nets' memory
	ready: bool,
	key:   u64, // sch_key of the schematic they are of
	nets:  Net_Info,
}

// The nets of d's schematic, its flags laid out. Valid until the next call for d.
sch_shown :: proc(d: ^Doc) -> ^Net_Info {
	c := &d.shown
	if c.ready && c.key == sch_key(&d.sch) do return &c.nets
	flags_layout(&d.sch)
	if !c.ready {
		_ = virtual.arena_init_growing(&c.arena)
		c.ready = true
	} else do virtual.arena_free_all(&c.arena)
	{
		context.temp_allocator = virtual.arena_allocator(&c.arena)
		c.nets = nets_build(&d.sch, S.net_prefix)
	}
	c.key = sch_key(&d.sch) // (with the places the flags have now)
	return &c.nets
}

sch_shown_free :: proc(c: ^Sch_Shown) {
	if c.ready do virtual.arena_destroy(&c.arena)
	c^ = {}
}

// A number that changes with anything the nets and the flags' places depend on. The strings count
// by where they are too: the nets' names may be the flags' own.
@(private = "file")
sch_key :: proc(s: ^Schematic) -> u64 {
	add :: proc(h: ^u64, b: []u8) {h^ = hash.fnv64a(b, h^)}
	str :: proc(h: ^u64, t: string) {add(h, transmute([]u8)t)}
	h := hash.fnv64a(nil)
	add(&h, slice.to_bytes(s.comps[:]))
	add(&h, slice.to_bytes(s.wires[:]))
	add(&h, slice.to_bytes(s.flags[:]))
	add(&h, slice.to_bytes(s.texts[:]))
	for c in s.comps {
		str(&h, c.sym)
		str(&h, c.ref)
		str(&h, c.value)
		for a in c.attrs {
			str(&h, a.key)
			str(&h, a.val)
		}
	}
	for f in s.flags do str(&h, f.name)
	for t in s.texts do str(&h, t.text)
	str(&h, S.net_prefix)
	numbers := [?]f64 {
		f64(symbols_gen), f64(models_gen), f64(S.text_size), 1 if S.avoid_overlaps else 0, 1 if S.show_refs else 0,
		1 if S.show_values else 0, f64(text_w("Wgi0", 100)), f64(mono_w("Wgi0", 100)), // the fonts
	}
	add(&h, slice.to_bytes(numbers[:]))
	return h
}

// Whether something in the box lo … hi (schematic units), with texts beside it of up to `chars`
// characters, may be in the view v. A PDF gets everything.
in_view :: proc(v: View, lo, hi: [2]f32, chars := 0) -> bool {
	if pdf_out != nil do return true
	a, b := to_sch(v, {v.r.x, v.r.y}), to_sch(v, {v.r.x + v.r.w, v.r.y + v.r.h})
	m := 64 + f32(chars + 2) * S.text_size * 1.3
	return min(lo.x, hi.x) - m <= b.x && max(lo.x, hi.x) + m >= a.x && min(lo.y, hi.y) - m <= b.y && max(lo.y, hi.y) + m >= a.y
}
