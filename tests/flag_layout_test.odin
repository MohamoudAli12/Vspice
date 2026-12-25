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

package vspice_tests

import "core:fmt"
import "core:math/rand"
import "core:testing"
import "core:time"
import C "../src"

// Grounds and net labels drawn clear of the rest of the schematic (flag_layout.odin).

// The texts measured with the PDF's fonts: the tests have no window.
@(private = "file")
layout_setup :: proc() {
	setup()
	C.pdf_out = C.pdf_page_new(595, 842)
}

@(private = "file")
flagged :: proc(edn: string) -> C.Schematic {
	s, err := C.sch_from_edn(C.tcat("{:vspice-schematic 1 ", edn, "}"))
	assert(len(err) == 0, err)
	return s
}

// How much of the parts, wires and texts a flag's tag or ground symbol covers.
@(private = "file")
covered :: proc(s: ^C.Schematic, f: C.Flag) -> f32 {
	v := C.View{r = {-4096, -4096, 8192, 8192}, z = 1}
	taken := C.drawn_rects(s, v, false)
	g := C.flag_shown(f)
	if C.is_ground(g) do return C.taken_area(&taken, C.flag_rect(v, g))
	r, _ := C.label_tag(v, g)
	return C.taken_area(&taken, r)
}

@(test)
flags_keep_clear :: proc(t: ^testing.T) {
	layout_setup()
	defer C.pdf_out = nil
	// flags straight on the pins of sources and transistors, side by side; a label and a ground
	// in the middle of wires; a text right of a pin
	s := flagged(`:components [{:symbol "voltage" :ref "VCE" :value "0" :at [0 0]}
	  {:symbol "current" :ref "IB1" :value "{ib}" :at [160 0]}
	  {:symbol "npn" :ref "Q1" :value "2N3904" :at [272 0]}
	  {:symbol "current" :ref "IB2" :value "{ib}" :at [416 0]}
	  {:symbol "npn" :ref "Q2" :value "2N2222" :at [528 0] :rot 90}]
	 :wires [[0 400 400 400] [600 300 600 500]]
	 :flags [{:name "0" :at [0 96]} {:name "vce" :at [0 16]} {:name "vce" :at [336 0]} {:name "0" :at [336 96]}
	  {:name "0" :at [160 0]} {:name "b1" :at [160 80]} {:name "b1" :at [272 48]} {:name "0" :at [416 0]}
	  {:name "b2" :at [416 80]} {:name "mid" :at [200 400]} {:name "0" :at [600 400]} {:name "end" :at [400 400]}]
	 :texts [{:at [410 392] :text "a comment here"}]`)
	names := C.nets_build(&s).names
	file := C.sch_to_edn(&s)
	C.flags_layout(&s)
	for f in s.flags {
		testing.expectf(
			t, covered(&s, f) < 0.5, "%s at %v: drawn at %v, rot %d, covers %v", f.name, f.pos, C.flag_shown(f).pos,
			C.flag_shown(f).rot, covered(&s, f),
		)
	}
	// no two flags on each other
	v := C.View{z = 1}
	for a, i in s.flags do for b in s.flags[i + 1:] {
		testing.expectf(
			t, C.r_overlap(C.flag_rect(v, a), C.flag_rect(v, b)) < 0.5, "%s %v on %s %v", a.name, a.pos, b.name, b.pos,
		)
	}
	// clear where they are: not moved
	for i in ([]int{0, 2, 3}) do testing.expectf(t, s.flags[i].stub == {} && s.flags[i].turn == 0, "flag %d moved", i)
	// the file and the nets are the same
	testing.expect_value(t, C.sch_to_edn(&s), file)
	after := C.nets_build(&s).names
	testing.expect_value(t, len(after), len(names))
	for n, i in after do testing.expect_value(t, n, names[i])
	// again: the same drawing
	was := make([]C.Flag, len(s.flags), context.temp_allocator)
	copy(was, s.flags[:])
	C.flags_layout(&s)
	for f, i in s.flags do testing.expect(t, f.stub == was[i].stub && f.turn == was[i].turn, "the layout changed")
	// switched off: as the file has them
	C.S.avoid_overlaps = false
	defer C.S.avoid_overlaps = true
	C.flags_layout(&s)
	for f in s.flags do testing.expect(t, f.stub == {} && f.turn == 0, "moved with :avoid-overlaps false")
}

@(test)
flags_layout_of_odd_schematics :: proc(t: ^testing.T) {
	layout_setup()
	defer C.pdf_out = nil
	empty := flagged("")
	C.flags_layout(&empty)
	// flags alone, the same one twice (drawn as one), nameless, at the ends of the number range,
	// on an unknown part, on a wire of no length
	s := flagged(`:components [{:symbol "no such part" :ref "X1" :at [0 0]}]
	 :wires [[64 64 64 64] [-2147483648 -2147483648 2147483647 2147483647]]
	 :flags [{:name "0" :at [0 0]} {:name "0" :at [0 0]} {:name "a" :at [0 0]} {:name "" :at [64 64]}
	  {:name "far" :at [2147483647 2147483647]} {:name "0" :at [-2147483648 -2147483648] :rot 270}]`)
	C.flags_layout(&s)
	testing.expect(
		t, s.flags[0].stub == s.flags[1].stub && s.flags[0].turn == s.flags[1].turn,
		"the same flag twice is drawn twice",
	)
	C.flag_fitted(&s, {name = "new", pos = {0, 0}})
	// many different labels on one point: no empty place for most
	pile := flagged("")
	for i in 0 ..< 300 do append(&pile.flags, C.Flag{name = fmt.aprintf("n%d", i)})
	C.flags_layout(&pile)
	// anything anywhere
	rand.reset(7)
	syms := [?]string{"res", "npn", "voltage", "nmos", "nothing"}
	for _ in 0 ..< 40 {
		r := flagged("")
		at :: proc() -> C.P {return {i32(rand.int_max(40)) * 16 - 320, i32(rand.int_max(40)) * 16 - 320}}
		for i in 0 ..< 30 {
			append(&r.comps, C.Comp{
				sym = syms[rand.int_max(len(syms))], ref = "X", value = "10k", pos = at(), rot = u8(rand.int_max(4)),
				mirror = i % 2 == 0,
			})
			append(&r.wires, C.Wire{a = at(), b = at()})
			append(&r.flags, C.Flag{name = "0" if i % 3 == 0 else "net", pos = at(), rot = u8(rand.int_max(4))})
		}
		C.flags_layout(&r)
		for f in r.flags {
			testing.expect(
				t, f.turn < 4 && max(abs(f.stub.x), abs(f.stub.y)) <= 128 && (f.stub.x == 0 || f.stub.y == 0),
			)
		}
	}
}

// Laid out at every frame: a large schematic must stay quick to draw.
@(test)
flags_layout_speed :: proc(t: ^testing.T) {
	layout_setup()
	defer C.pdf_out = nil
	s := flagged("")
	for i in 0 ..< 2000 {
		p := C.P{i32(i % 50) * 160, i32(i / 50) * 160}
		append(&s.comps, C.Comp{sym = "voltage", ref = "V1", value = "10", pos = p})
		append(&s.flags, C.Flag{name = "0", pos = p + {0, 16}}, C.Flag{name = "net", pos = p + {0, 96}})
	}
	C.flags_layout(&s)
	start := time.tick_now()
	C.flags_layout(&s)
	ms := time.duration_milliseconds(time.tick_since(start))
	fmt.printfln("flags_layout: 2000 parts, 4000 flags to move: %.1f ms", ms)
	testing.expectf(t, ms < 2000, "%.0f ms", ms)
}
