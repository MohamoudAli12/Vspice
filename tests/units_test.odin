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

// Units of trace expressions: products, quotients, powers, and numbers that carry a unit;
// quantities typed with their units.

@(test)
unit_algebra :: proc(t: ^testing.T) {
	testing.expect_value(t, C.unit_mul("V", "A"), "W")
	testing.expect_value(t, C.unit_div("V", "A"), "Ω")
	testing.expect_value(t, C.unit_div("A", "V"), "S")
	testing.expect_value(t, C.unit_mul("A", "s"), "C")
	testing.expect_value(t, C.unit_div("C", "F"), "V")
	testing.expect_value(t, C.unit_div("C", "V"), "F")
	testing.expect_value(t, C.unit_mul("V", "s"), "V·s")
	testing.expect_value(t, C.unit_div("V", "s"), "V/s")
	testing.expect_value(t, C.unit_div("", "s"), "Hz")
	testing.expect_value(t, C.unit_div("", "Hz"), "s")
	testing.expect_value(t, C.unit_mul("V/s", "s"), "V")
	testing.expect_value(t, C.unit_mul("Ω", "A"), "V")
	testing.expect_value(t, C.unit_mul("W", "s"), "J")
	testing.expect_value(t, C.unit_pow("V", 2), "V²")
	testing.expect_value(t, C.unit_pow("V²/Hz", 0.5), "V/√Hz")
	testing.expect_value(t, C.unit_mul("V/√Hz", "V/√Hz"), "V²/Hz")
	testing.expect_value(t, C.unit_div("V", "A·s"), "V/(A·s)")
	// a shared unit, a plain number, or no unit for a mismatch
	testing.expect_value(t, C.unit_sum("V", "V"), "V")
	testing.expect_value(t, C.unit_sum("V", ""), "V")
	testing.expect_value(t, C.unit_sum("", "A"), "A")
	testing.expect_value(t, C.unit_sum("V", "A"), "")
	testing.expect_value(t, C.unit_sum("Ω", "V/A"), "Ω")
	// units outside the algebra: kept with a plain number, written out over a unit
	testing.expect_value(t, C.unit_mul("dB", ""), "dB")
	testing.expect_value(t, C.unit_div("dB", "Hz"), "dB/Hz")
	testing.expect_value(t, C.unit_div("°", "Hz"), "°/Hz")
	testing.expect_value(t, C.unit_mul("dB", "dB"), "")
	testing.expect_value(t, C.unit_sum("dB", "V"), "")
}

// The letters after a number's SPICE scale factor give its unit; SPICE reads the scale first.
@(test)
number_units :: proc(t: ^testing.T) {
	cases := [?]struct {
		s, unit: string,
	} {
		{"1", ""},
		{"1k", ""},
		{"1kohm", "Ω"},
		{"1us", "s"},
		{"1nF", "F"},
		{"1F", ""}, // femto
		{"1V", "V"},
		{"2.5mA", "A"},
		{"1Hz", "Hz"},
		{"1MHz", "Hz"}, // milli hertz, as in SPICE
		{"1megHz", "Hz"},
		{"1e3ohm", "Ω"},
		{"10uH", "H"},
		{"1kx", ""},
	}
	for c in cases {
		testing.expectf(t, C.number_unit(c.s) == c.unit, "%q: unit %q, want %q", c.s, C.number_unit(c.s), c.unit)
	}
}

// The unit of evaluated expressions over a plot with a voltage, a current and time.
@(test)
expr_units :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	p := C.Plot{name = "Transient Analysis", npoints = 3}
	append(&p.vecs, C.Vec{name = "time", unit = "s", re = f64s(0, 1, 2)})
	append(&p.vecs, C.Vec{name = "v(out)", unit = "V", re = f64s(1, 2, 3)})
	append(&p.vecs, C.Vec{name = "i(r1)", unit = "A", re = f64s(1, 1, 1)})
	cases := [?]struct {
		e, unit: string,
	} {
		{"V(out)", "V"},
		{"V(out) * 2", "V"},
		{"V(out) * i(r1)", "W"},
		{"V(out) / i(r1)", "Ω"},
		{"i(r1) * 1kohm", "V"},
		{"i(r1) * 1k", "A"},
		{"V(out) / 1kohm", "A"},
		{"d(V(out))", "V/s"},
		{"d(V(out)) * 1us", "V"},
		{"int(i(r1))", "C"},
		{"int(i(r1)) / 1nF", "V"},
		{"V(out)^2", "V²"},
		{"sqrt(V(out)^2)", "V"},
		{"V(out) + 1", "V"},
		{"V(out) + i(r1)", ""},
		{"-V(out)", "V"},
		{"V(out) > 1", ""},
		{"if(V(out) > 1, V(out), 0)", "V"},
		{"max(V(out), 1)", "V"},
		{"1 / 1us", "Hz"},
		{"db(V(out))", "dB"},
		{"ph(V(out))", "°"},
		{"ln(V(out))", ""},
	}
	for c in cases {
		res := C.expr_eval(c.e, &p, nil, ng, {})
		testing.expectf(t, len(res.err) == 0, "%q: %s", c.e, res.err)
		testing.expectf(t, res.unit == c.unit, "%q: unit %q, want %q", c.e, res.unit, c.unit)
	}
}

// Quantities typed as a datasheet writes them: compound units with prefixes on both
// sides, K and °C alike in °C/W, nS for ns; a unit that is not the field's is refused.
@(test)
quantities_read_with_their_units :: proc(t: ^testing.T) {
	Case :: struct {
		text, unit: string,
		want:       f64,
		ok:         bool,
	}
	cases := []Case {
		{"100A/us", "A/s", 100e6, true},
		{"100 A/µs", "A/s", 100e6, true},
		{"50 A/ns", "A/s", 50e9, true},
		{"1e8", "A/s", 1e8, true},
		{"100°C/W", "°C/W", 100, true},
		{"100 C/W", "°C/W", 100, true},
		{"0.5 K/W", "°C/W", 0.5, true},
		{"0.5 K/W", "K/W", 0.5, true},
		{"3 nK", "C", 0, false},
		{"25°C", "°C", 25, true},
		{"-55 C", "°C", -55, true},
		{"12 nS", "s", 12e-9, true},
		{"12ns", "s", 12e-9, true},
		{"3.4nC", "C", 3.4e-9, true},
		{"250µA", "A", 250e-6, true},
		{"250u", "A", 250e-6, true},
		{"-4.2A", "A", -4.2, true},
		{"41 mΩ", "Ω", 41e-3, true},
		{"7.4 ohm", "Ω", 7.4, true},
		{"806pF", "F", 806e-12, true},
		{"14 S", "S", 14, true},
		{"1.5m", "", 1.5e-3, true},
		{"100 V/us", "A/s", 0, false},
		{"100A", "A/s", 0, false},
		{"5 V", "A", 0, false},
		{"abc", "V", 0, false},
	}
	for c in cases {
		v, ok := C.parse_quantity(c.text, c.unit)
		testing.expectf(t, ok == c.ok, "%q in %s: ok %v", c.text, c.unit, ok)
		if ok && c.ok {
			testing.expectf(
				t, abs(v - c.want) <= 1e-9 * abs(c.want), "%q in %s: %g, wanted %g", c.text, c.unit, v, c.want,
			)
		}
	}
	v, _ := C.parse_quantity(C.show_quantity(100e6, "A/s"), "A/s")
	testing.expectf(t, C.show_quantity(100, "°C/W") == "100 °C/W", "RthJC shown as %q", C.show_quantity(100, "°C/W"))
	testing.expectf(t, C.show_quantity(0.6, "°C/W") == "0.6 °C/W", "RthJC shown as %q", C.show_quantity(0.6, "°C/W"))
	testing.expectf(t, abs(v - 100e6) < 1, "di/dt shown and read back: %g", v)
}
