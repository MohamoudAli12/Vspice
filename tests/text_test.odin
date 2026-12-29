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
	for c in ([]Case{
		{0.1, "0.1"}, {f64(f32(0.1)), "0.1"}, {1234567.5, "1234567.5"}, {3.7e-12, "3.7e-12"}, {2, "2.0"},
		{-1.0 / 3, "-0.333333333333"}, {1e300, "1e+300"}, {math.inf_f64(1), "##Inf"}, {math.inf_f64(-1), "##-Inf"},
	}) {
		s := C.edn_float_str(c.f)
		testing.expect_value(t, s, c.s)
		v, err := C.edn_parse(s, context.temp_allocator)
		testing.expectf(
			t, len(err) == 0 && v.kind == .Float && (v.f == c.f || abs(v.f - c.f) <= abs(c.f) * 1.5e-8),
			"%s reads back as %v (%s)", s, v.f, err,
		)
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
	// a character of two \u's, and halves of one that are alone
	for c in ([][2]string{{`"\ud83d\ude00"`, "😀"}, {`"\u00b5\ud83dx"`, "µ\ufffdx"}, {`"\ud83d\u0041"`, "\ufffdA"}}) {
		s, serr := C.edn_parse(c[0], context.temp_allocator)
		testing.expect_value(t, serr, "")
		testing.expect_value(t, s.s, c[1])
	}
	bad_hex, herr := C.edn_parse(`["\u12" "\uzzzz!" "a"]`, context.temp_allocator)
	testing.expect(t, len(herr) == 0 && len(bad_hex.items) == 3 && bad_hex.items[1].s == "\\uzzzz!", herr)
	testing.expect_value(t, C.utf8_text("1 µ \xb5 \xe9"), "1 µ µ é") // some of each
	// a schematic in Latin-1: its texts kept, as UTF-8
	sch, lerr := C.sch_from_edn("{:vspice-schematic 1 :texts [{:at [0 0] :text \"10 \xb5F caf\xe9\"}]}")
	defer C.sch_free(&sch)
	testing.expect_value(t, lerr, "")
	testing.expect(t, len(sch.texts) == 1 && sch.texts[0].text == "10 µF café")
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
	fixed, _ := C.model_repair(
		"*SRC=A;E;x\n.MODEL E NPN (BF=100)\n*SRC=B;E2;x\n.MODEL E NPN (BF=200)\n.SUBCKT S 1 2\nR1 1 2 1k\n.ENDS S\n" +
		"*SRC=B;S8;x\n.SUBCKT S 1 2\nR1 1 2 2k\n.ENDS S\n",
	)
	for w in ([]string{".MODEL E NPN", ".MODEL E2 NPN", ".SUBCKT S 1 2", ".ENDS S\n", ".SUBCKT S8 1 2", ".ENDS S8"}) {
		testing.expectf(t, strings.contains(fixed, w), "no %q in:\n%s", w, fixed)
	}
	// PSpice's tolerances may be on a card more than once
	dev, _ := C.model_repair(".model QD NPN(IS=1e-15 DEV=10% BF=100 DEV=50%)\n")
	testing.expect(t, strings.count(dev, "DEV=") == 2, dev)
}

// A model card left open: a ")" is added once; an open "{" or "'" is listed to check, and stays.
@(test)
repair_open_cards :: proc(t: ^testing.T) {
	setup()
	for open in ([]string{".model D1 D(IS=1e-14 N={x*(2+1)\n", ".model D1 D(IS=1e-14 N='x*(2+1)\n"}) {
		kept, rep := C.model_repair(open)
		testing.expect_value(t, kept, open)
		testing.expect(t, len(rep.fixes) == 0 && len(rep.checks) == 1)
		if len(rep.checks) == 1 do testing.expect_value(t, rep.checks[0].kind, C.Repair_Kind.Unclosed_Expression)
	}
	once, _ := C.model_repair(".model D1 D(IS=1e-14 N={2+1}\n")
	testing.expect_value(t, once, ".model D1 D(IS=1e-14 N={2+1} )\n")
	twice, _ := C.model_repair(once)
	testing.expect_value(t, twice, once)
}

// A file's building blocks renamed: a model made from one (AKO:) names it by its new name.
@(test)
blocks_ako :: proc(t: ^testing.T) {
	text, n, _ := C.blocks_renamed_as(
		".MODEL Q0 NPN(BF=100)\n.MODEL Q1 AKO:Q0 NPN(BF=50)\n.SUBCKT PART C B E\nQ1 C B E Q1\nQ2 C B E Q0\n.ENDS\n",
		"PART",
	)
	testing.expect_value(t, n, 2)
	testing.expect(t, strings.contains(text, ".MODEL PART__Q1 AKO:PART__Q0 NPN"), text)
}

// A subcircuit's parameters: values in braces with spaces and parentheses are whole.
@(test)
subckt_parameters :: proc(t: ^testing.T) {
	setup()
	list := make([dynamic]C.Lib_Entry, context.temp_allocator)
	context.allocator = context.temp_allocator
	C.parse_lib_into(
		&list, ".subckt P1 a b PARAMS: R1 = 1k\n+ G={2*(R1 + 3)} T=25\nR1 a b {R1}\n.ends\n", .Library, "p.lib",
	)
	ps := C.entry_params(&list[0])
	testing.expect_value(t, len(ps), 3)
	if len(ps) == 3 {
		testing.expectf(
			t, ps[0].name == "R1" && ps[0].def == "1k" && ps[1].def == "2*(R1 + 3)" && ps[2].def == "25", "%v", ps,
		)
	}
}

// A .PARAM over several lines, a comment among them: all of it goes into the subcircuit that uses it.
@(test)
library_params_continued :: proc(t: ^testing.T) {
	list := make([dynamic]C.Lib_Entry, context.temp_allocator)
	context.allocator = context.temp_allocator
	C.parse_lib_into(&list, ".PARAM A=1\n* why\n+ B={A*2}\n.SUBCKT P a b\nR1 a b {B}\n.ENDS\n", .Library, "p.lib")
	testing.expect(
		t, len(list) == 1 && strings.contains(list[0].text, ".PARAM A=1\n.PARAM B={A*2}"),
		list[0].text if len(list) > 0 else "",
	)
}

// The layout of the EDN files Vspice writes: lines of at most 120 columns where the text allows,
// read back as the same values, the same after a second pass.
@(test)
edn_file_layout :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "{:name \"x\" :points [")
	for _ in 0 ..< 60 do strings.write_string(&b, "[0.0001234 642.25] ")
	strings.write_string(
		&b, "] :text \"line one\\nline two \\\"quoted\\\" \\\\ back\" :attrs {\"a\" \"1\"   \"b\" \"2\"}",
	)
	strings.write_string(&b, " :long \"")
	for _ in 0 ..< 30 do strings.write_string(&b, "word ")
	strings.write_string(&b, "\" :image {:file \"a-rather-long-name-of-a-picture-file.png\" :xlog true}}")
	text := strings.to_string(b)
	out := C.edn_pretty(text)
	a, e1 := C.edn_parse(text, context.temp_allocator)
	o, e2 := C.edn_parse(out, context.temp_allocator)
	testing.expect(t, len(e1) == 0 && len(e2) == 0 && C.edn_to_string(a) == C.edn_to_string(o), out)
	testing.expect_value(t, C.edn_pretty(out), out)
	for l in strings.split_lines(out, context.temp_allocator) {
		if strings.contains(l, "word word") do continue // a line of a string, too long alone
		testing.expectf(t, strings.rune_count(l) <= 120, "%d columns: %s", strings.rune_count(l), l)
		// a pair of numbers is kept together; a key with its value
		testing.expectf(
			t, !strings.has_suffix(l, "[0.0001234") && !strings.has_suffix(l, ":file"), "broken inside: %s", l,
		)
	}
	testing.expect(t, strings.contains(out, "\"line one\nline two \\\"quoted\\\" \\\\ back\""), out)
	// a datasheet's picture: its base64 in lines of 100, read back the same
	data := make([]u8, 1000, context.temp_allocator)
	copy(data, "\x89PNG\r\n\x1a\n")
	for i in 8 ..< len(data) do data[i] = u8(i * 7)
	s, e0 := C.sheet_from_edn(
		`{:vspice-datasheet 1 :device :diode :name "P" :curves [{:kind :forward :points [[0.5 0.001] [0.8 0.1]]}]}`,
	)
	defer C.sheet_free(&s)
	testing.expect(t, len(e0) == 0, e0)
	s.curves[0].image.file = C.sheet_keep_picture(&s, "p.png", data)
	file := C.edn_pretty(C.sheet_to_edn(&s))
	for l in strings.split_lines(file, context.temp_allocator) {
		testing.expectf(t, strings.rune_count(l) <= 120, "%s", l)
	}
	s2, err := C.sheet_from_edn(file)
	defer C.sheet_free(&s2)
	testing.expect(t, len(err) == 0 && len(s2.pictures) == 1 && string(s2.pictures[0].data) == string(data), err)
}
