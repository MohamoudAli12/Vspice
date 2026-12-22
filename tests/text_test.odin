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

import "core:math"
import "core:strings"
import "core:testing"
import C "../src"

// The text files Vspice reads and writes: EDN, tables, model cards.

@(test)
edn_numbers_and_discards :: proc(t: ^testing.T) {
	Case :: struct {f: f64, s: string}
	for c in ([]Case{{0.1, "0.1"}, {f64(f32(0.1)), "0.1"}, {1234567.5, "1234567.5"}, {3.7e-12, "3.7e-12"}, {2, "2.0"}, {-1.0 / 3, "-0.333333333333"}, {1e300, "1e+300"}, {math.inf_f64(1), "##Inf"}, {math.inf_f64(-1), "##-Inf"}}) {
		s := C.edn_float_str(c.f)
		testing.expect_value(t, s, c.s)
		v, err := C.edn_parse(s, context.temp_allocator)
		testing.expectf(t, len(err) == 0 && v.kind == .Float && (v.f == c.f || abs(v.f - c.f) <= abs(c.f) * 1.5e-8), "%s reads back as %v (%s)", s, v.f, err)
	}
	nan, nerr := C.edn_parse("##NaN", context.temp_allocator)
	testing.expect(t, len(nerr) == 0 && math.is_nan(nan.f))
	// "#_" leaves out the form after it; with none after it, the file is cut short
	v, err := C.edn_parse("[1 #_ #_ 2 3 4]", context.temp_allocator)
	testing.expect(t, len(err) == 0 && len(v.items) == 2, err)
	for bad in ([]string{"[1 2] #_", "[1 #_]", "{:a #_ [}", "[1 ##Foo]"}) {
		_, e := C.edn_parse_all(bad, context.temp_allocator)
		testing.expectf(t, len(e) > 0, "%s: read without an error", bad)
	}
	// a hostile file is an error, no stack overflow
	_, e := C.edn_parse(strings.repeat("#_", 200000, context.temp_allocator), context.temp_allocator)
	testing.expect(t, len(e) > 0)
}

@(test)
text_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, C.text_start("aµb", 2), "a") // not cut inside the µ
	testing.expect_value(t, C.text_start("aµb", 3), "aµ")
	testing.expect_value(t, C.text_start("ab", 9), "ab")
	testing.expect_value(t, C.tsv_field("a\tb\r\nc µ"), "a b  c µ")
	_, big := C.parse_int_str("99999999999999999999999")
	testing.expect(t, !big)
	f := C.Foster{nth = 1, rth = {0 = 2}, tau = {0 = 1e-3}}
	testing.expect_value(t, C.foster_zth(&f, 0), 0.0)
	testing.expect(t, abs(C.foster_zth(&f, 1) - 2) < 1e-9)
}

// Two models or subcircuits of one name in a file: each its own, the keywords of their cards
// untouched, whatever the name.
@(test)
repair_same_names :: proc(t: ^testing.T) {
	setup()
	fixed, _ := C.model_repair("*SRC=A;E;x\n.MODEL E NPN (BF=100)\n*SRC=B;E2;x\n.MODEL E NPN (BF=200)\n.SUBCKT S 1 2\nR1 1 2 1k\n.ENDS S\n*SRC=B;S8;x\n.SUBCKT S 1 2\nR1 1 2 2k\n.ENDS S\n")
	for w in ([]string{".MODEL E NPN", ".MODEL E2 NPN", ".SUBCKT S 1 2", ".ENDS S\n", ".SUBCKT S8 1 2", ".ENDS S8"}) do testing.expectf(t, strings.contains(fixed, w), "no %q in:\n%s", w, fixed)
	// PSpice's tolerances may be on a card more than once
	dev, _ := C.model_repair(".model QD NPN(IS=1e-15 DEV=10% BF=100 DEV=50%)\n")
	testing.expect(t, strings.count(dev, "DEV=") == 2, dev)
}

// A file's building blocks renamed: a model made from one (AKO:) names it by its new name.
@(test)
blocks_ako :: proc(t: ^testing.T) {
	text, n, _ := C.blocks_renamed_as(".MODEL Q0 NPN(BF=100)\n.MODEL Q1 AKO:Q0 NPN(BF=50)\n.SUBCKT PART C B E\nQ1 C B E Q1\nQ2 C B E Q0\n.ENDS\n", "PART")
	testing.expect_value(t, n, 2)
	testing.expect(t, strings.contains(text, ".MODEL PART__Q1 AKO:PART__Q0 NPN"), text)
}

// A subcircuit's parameters: values in braces with spaces and parentheses are whole.
@(test)
subckt_parameters :: proc(t: ^testing.T) {
	setup()
	list := make([dynamic]C.Lib_Entry, context.temp_allocator)
	context.allocator = context.temp_allocator
	C.parse_lib_into(&list, ".subckt P1 a b PARAMS: R1 = 1k\n+ G={2*(R1 + 3)} T=25\nR1 a b {R1}\n.ends\n", .Library, "p.lib")
	ps := C.entry_params(&list[0])
	testing.expect_value(t, len(ps), 3)
	if len(ps) == 3 do testing.expectf(t, ps[0].name == "R1" && ps[0].def == "1k" && ps[1].def == "2*(R1 + 3)" && ps[2].def == "25", "%v", ps)
}

// A .PARAM over several lines, a comment among them: all of it goes into the subcircuit that uses it.
@(test)
library_params_continued :: proc(t: ^testing.T) {
	list := make([dynamic]C.Lib_Entry, context.temp_allocator)
	context.allocator = context.temp_allocator
	C.parse_lib_into(&list, ".PARAM A=1\n* why\n+ B={A*2}\n.SUBCKT P a b\nR1 a b {B}\n.ENDS\n", .Library, "p.lib")
	testing.expect(t, len(list) == 1 && strings.contains(list[0].text, ".PARAM A=1\n.PARAM B={A*2}"), list[0].text if len(list) > 0 else "")
}
