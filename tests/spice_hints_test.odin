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

import "core:testing"
import C "../src"

// The syntax and the argument at the end of the text typed so far ("" and -2: none).
@(private = "file")
hint :: proc(before: string) -> (name: string, arg: string) {
	s, i, ok := C.syntax_at(before)
	if !ok do return "", ""
	if i < 0 do return s.name, ""
	return s.name, s.args[i].name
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
	// PWL: time-value pairs
	expect_hint(t, "PWL(0 0 1m ", "PWL", "V1")
	expect_hint(t, "PWL(0 0 1m 1 ", "PWL", "T1")
	// a source in a directive line: the function, not the card
	expect_hint(t, "V1 in 0 PULSE(0 5 ", "PULSE", "Tdelay")
	expect_hint(t, ".tran 1u {max(1m, ", ".tran", "Tstop")
}

@(test)
syntax_source_fields :: proc(t: ^testing.T) {
	// the part editor's source fields come from the same table
	testing.expect_value(t, len(C.src_fields(0)), 0)
	testing.expect_value(t, len(C.src_fields(1)), 8)
	testing.expect_value(t, C.src_fields(1)[5].name, "Ton")
	testing.expect_value(t, len(C.src_fields(4)), 1)
}
