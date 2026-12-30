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

import "core:strings"
import "core:testing"
import C "../src"

// The syntax and the argument at the end of the text typed so far, numbered as it is shown
// (PWL's T3); "": none.
@(private = "file")
hint :: proc(before: string) -> (name: string, arg: string) {
	s, i, round, ok := C.syntax_at(before)
	if !ok do return "", ""
	if i < 0 do return s.name, ""
	return s.name, C.syntax_arg_label(s, i, round)
}

@(private = "file")
expect_hint :: proc(t: ^testing.T, before, name, arg: string, loc := #caller_location) {
	n, a := hint(before)
	testing.expectf(t, n == name && a == arg, "%q: %q %q, expected %q %q", before, n, a, name, arg, loc = loc)
}

@(test)
syntax_hint_cards :: proc(t: ^testing.T) {
	expect_hint(t, ".tr", "", "")
	expect_hint(t, ".tran", ".tran", "")
	expect_hint(t, ".TRAN ", ".tran", "Tstep")
	expect_hint(t, ".tran 1u", ".tran", "Tstep")
	expect_hint(t, ".tran 1u ", ".tran", "Tstop")
	expect_hint(t, ".tran 1u 1m 0 10n ", ".tran", "[UIC]")
	expect_hint(t, ".tran 1u 1m 0 10n uic ", ".tran", "")
	expect_hint(t, "  .ac dec 100 1", ".ac", "Fstart")
	// a later line of a directive; a "+" line continues the one before
	expect_hint(t, ".param R=1k\n.dc V1 0 5 ", ".dc", "Step")
	expect_hint(t, ".ac dec\n+ 100 ", ".ac", "Fstart")
	// keywords by name, the others by position; V(out,ref) is one argument
	expect_hint(t, ".meas tran vmax MAX V(out) FROM=1m TO", ".meas", "[TO=x]")
	expect_hint(t, ".meas tran vmax MAX V(out) FR", ".meas", "[FROM=x]")
	expect_hint(t, ".measure tran d TRIG V(in) VAL=0.5 RIS", ".meas", "[RISE=n|FALL=n|CROSS=n]")
	expect_hint(t, ".meas tran vmax MAX V", ".meas", "Expr") // a positional one first
	expect_hint(t, ".noise V(out, ref) V1 ", ".noise", "DEC|OCT|LIN")
	expect_hint(t, ".fra 100 100k amp=", ".fra", "[amp=]")
	// repeated arguments
	expect_hint(t, ".param a=1 b=2 c", ".param", "Name=Value")
	expect_hint(t, "* a comment", "", "")
}

@(test)
syntax_hint_functions :: proc(t: ^testing.T) {
	expect_hint(t, "PULSE(", "PULSE", "V1")
	expect_hint(t, "PULSE(0 1 ", "PULSE", "Tdelay")
	expect_hint(t, "pulse(0,1,", "PULSE", "Tdelay")
	expect_hint(t, "PULSE(0 1 0 1n 1n 5u 10u)", "", "") // closed
	expect_hint(t, "SINE(0.5 1 ", "SIN", "Freq")
	expect_hint(t, "PULSE(0 {Vin*2} ", "PULSE", "Tdelay")
	// PWL: time-value pairs, numbered
	expect_hint(t, "PWL(", "PWL", "T1")
	expect_hint(t, "PWL(0 ", "PWL", "V1")
	expect_hint(t, "PWL(0 0 1m ", "PWL", "V2")
	expect_hint(t, "PWL(0 0 1m 1 ", "PWL", "T3")
	expect_hint(t, "PWL(0,0,1m,1,2m,", "PWL", "V3")
	// its options, inside or after the brackets; no more pairs after one
	expect_hint(t, "PWL(0 0 1m 1 r", "PWL", "[R=t]")
	expect_hint(t, "PWL(0 0 1m 1 r=0 TD=", "PWL", "[TD=t]")
	expect_hint(t, "PWL(0 0 1m 1 r=0 ", "PWL", "")
	expect_hint(t, "PWL(0 0 1m 1) r", "PWL", "[R=t]")
	expect_hint(t, "PWL(0 0 1m 1) r=0 td", "PWL", "[TD=t]")
	expect_hint(t, "PWL(0 0 1m 1)", "", "")
	expect_hint(t, "PWL(0 0 1m 1) ", "", "")
	expect_hint(t, "PULSE(0 1 0 1n 1n 5u 10u) ", "", "")
	// without brackets
	expect_hint(t, "PWL", "PWL", "")
	expect_hint(t, "pwl ", "PWL", "T1")
	expect_hint(t, "PWL 1m 0 1.001m ", "PWL", "V2")
	expect_hint(t, "PWL 1m 0 1.001m 1 ", "PWL", "T3")
	expect_hint(t, "PWL 0 0 1m 1 TD", "PWL", "[TD=t]")
	expect_hint(t, "PULSE 0 1 ", "PULSE", "Tdelay")
	expect_hint(t, "DC 0 PWL 0 ", "PWL", "V1")
	expect_hint(t, "V1 in 0 PWL 0 0 1m ", "PWL", "V2")
	expect_hint(t, "V1 a b SIN 0 1 ", "SIN", "Freq")
	// not a function: past it (its AC part), a node of that name, other values
	expect_hint(t, "PWL 0 0 1m 1 AC ", "", "")
	expect_hint(t, "V1 sin 0 ", "", "")
	expect_hint(t, "V1 sin 0 1", "", "")
	expect_hint(t, "uopamp2 Avol=1Meg ", "", "")
	expect_hint(t, "{exp (x)} ", "", "")
	expect_hint(t, "R1 a b 1k", "", "")
	// a source in a directive line: the function, not the card
	expect_hint(t, "V1 in 0 PULSE(0 5 ", "PULSE", "Tdelay")
	expect_hint(t, ".tran 1u {max(1m, ", ".tran", "Tstop")
}

@(test)
syntax_arg_labels :: proc(t: ^testing.T) {
	pwl := C.syntax_find("PWL", false)
	testing.expect_value(t, C.syntax_arg_label(pwl, 0, 0), "T1")
	testing.expect_value(t, C.syntax_arg_label(pwl, 1, 4), "V5")
	testing.expect_value(t, C.syntax_arg_label(pwl, 2, 3), "[R=t]") // (not numbered)
	param := C.syntax_find(".param", true)
	testing.expect_value(t, C.syntax_arg_label(param, 0, 3), "Name=Value")
}

// The part editor's source fields read from a value and the value made from them again: the
// same source, its function in brackets, its options after them.
@(test)
source_editor_round_trip :: proc(t: ^testing.T) {
	Case :: struct {
		value, kind, built: string,
	}
	cases := []Case {
		{"PWL 1m 0 1.001m 1", "PWL", "PWL(1m 0 1.001m 1)"},
		{"PWL(1m 0 1.001m 1)", "PWL", "PWL(1m 0 1.001m 1)"},
		{"PULSE 0 1 0 1n 1n 5u 10u", "PULSE", "PULSE(0 1 0 1n 1n 5u 10u)"},
		{"pulse(0 5 0 1n 1n 1u 2u)", "PULSE", "PULSE(0 5 0 1n 1n 1u 2u)"},
		{"DC 1 SIN 0 1 1k AC 1", "SIN", "1 SIN(0 1 1k) AC 1"},
		{"SINE(0 1 1k)", "SIN", "SIN(0 1 1k)"},
		{"PWL(0 0 1m 1) r=0 td=1m", "PWL", "PWL(0 0 1m 1) r=0 td=1m"},
		{"PWL 0 0 1m 1 R=0 AC 1", "PWL", "PWL(0 0 1m 1) R=0 AC 1"},
		{"5", "DC", "5"},
		{"DC 2 AC 1 0", "DC", "2 AC 1 0"},
		{"{vdd}", "DC", "{vdd}"},
	}
	for c in cases {
		C.source_parse(c.value)
		kind := C.SRC_KINDS[C.app.dlg.part.src.kind]
		built := C.source_build()
		testing.expectf(
			t, kind == c.kind && built == c.built, "%q: %s %q, expected %s %q", c.value, kind, built, c.kind, c.built,
		)
	}
}

@(test)
syntax_source_fields :: proc(t: ^testing.T) {
	// the part editor's source fields come from the same table
	testing.expect_value(t, len(C.src_fields(0)), 0)
	testing.expect_value(t, len(C.src_fields(1)), 8)
	testing.expect_value(t, C.src_fields(1)[5].name, "Ton")
	testing.expect_value(t, len(C.src_fields(4)), 1)
}

// Different functions nested in each other, each writing its argument several times: the
// expression stays as it was when it would become megabytes; a usual one is rewritten.
@(test)
nested_funcs_bounded :: proc(t: ^testing.T) {
	e := "V(a)"
	for _ in 0 ..< 6 do e = C.tcat("atan2(round(fmod(u(", e, "),2)),1)")
	testing.expect(
		t, len(C.expr_funcs_rewritten(e, .Ngspice)) <= C.REWRITE_MAX, "a nested expression grew without bound",
	)
	testing.expect(
		t, !strings.contains(C.expr_funcs_rewritten("u(uramp(V(a)))", .Ngspice), "uramp"),
		"a usual expression is not rewritten",
	)
}
