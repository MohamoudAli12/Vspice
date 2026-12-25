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
import "core:strconv"
import "core:strings"
import "core:testing"
import C "../src"

// A schematic of resistors with these values and one directive.
@(private = "file")
values_sch :: proc(values: []string, directive := "") -> C.Schematic {
	s: C.Schematic
	s.comps = make([dynamic]C.Comp, context.temp_allocator)
	s.texts = make([dynamic]C.Text, context.temp_allocator)
	for v, i in values do append(&s.comps, C.Comp{ref = C.tcat("R", C.itoa(i + 1)), sym = "res", value = v})
	if len(directive) > 0 do append(&s.texts, C.Text{text = directive, directive = true})
	return s
}

@(private = "file")
drawn :: proc(values: []string, rr: C.Random_Run, directive := "") -> (out: ^C.Schematic, random: bool) {
	s := new_clone(values_sch(values, directive), context.temp_allocator)
	nl: C.Netlist
	out = C.random_schematic(&nl, s, rr)
	return out, nl.random
}

@(test)
random_mc_test :: proc(t: ^testing.T) {
	r, random := drawn({"{mc(1k,0.05)}", "{mc(1k,0.05)}", "mc(1k, 0.05)"}, {seed = "run=1"})
	testing.expect(t, random)
	for c in r.comps {
		v := strings.trim(c.value, "{}")
		x, ok := strconv.parse_f64(v)
		testing.expectf(t, ok && x >= 950 && x <= 1050, "%s: %s is not in 950 … 1050", c.ref, c.value)
	}
	// each place its own number; the same .step value the same numbers, another other ones
	testing.expect(t, r.comps[0].value != r.comps[1].value)
	again, _ := drawn({"{mc(1k,0.05)}"}, {seed = "run=1"})
	testing.expect_value(t, again.comps[0].value, r.comps[0].value)
	other, _ := drawn({"{mc(1k,0.05)}"}, {seed = "run=2"})
	testing.expect(t, other.comps[0].value != r.comps[0].value)
}

@(test)
random_wc_test :: proc(t: ^testing.T) {
	nominal, _ := drawn({"{wc(1k,0.1)}", "{wc(1k,0.1)}"}, {})
	testing.expect_value(t, nominal.comps[0].value, "{1000}")
	// the first wc() takes bit 0 of the run, the second bit 1
	r0, _ := drawn({"{wc(1k,0.1)}", "{wc(1k,0.1)}"}, {run = 0})
	testing.expect_value(t, r0.comps[0].value, "{900}")
	testing.expect_value(t, r0.comps[1].value, "{900}")
	r1, _ := drawn({"{wc(1k,0.1)}", "{wc(1k,0.1)}"}, {run = 1})
	testing.expect_value(t, r1.comps[0].value, "{1100}")
	testing.expect_value(t, r1.comps[1].value, "{900}")
	r2, _ := drawn({"{wc(1k,0.1)}", "{wc(1k,0.1)}"}, {run = 2})
	testing.expect_value(t, r2.comps[0].value, "{900}")
	testing.expect_value(t, r2.comps[1].value, "{1100}")
}

@(test)
random_forms_test :: proc(t: ^testing.T) {
	// a parameter in the arguments: an expression with the number in it, in braces outside them
	r, _ := drawn({"{mc(1k,tol)}", "mc(R0, tol)", "{gauss(1k*0.01)}"}, {seed = "x"}, ".param R=flat(1)")
	testing.expectf(t, strings.has_prefix(r.comps[0].value, "{((1k)*(1+(tol)*("), "%s", r.comps[0].value)
	testing.expectf(t, strings.has_prefix(r.comps[1].value, "{((R0)*(1+(tol)*("), "%s", r.comps[1].value)
	testing.expectf(t, strings.has_prefix(r.comps[2].value, "{((1k*0.01)*("), "%s", r.comps[2].value)
	testing.expectf(
		t, strings.has_prefix(r.texts[0].text, ".param R=") && !strings.contains(r.texts[0].text, "flat"), "%s",
		r.texts[0].text,
	)
	// not these: ngspice's gauss of three values, a model's mc parameter, no random function
	same, random := drawn({"{gauss(1k, 0.1, 3)}", "QMOD mc=0.33", "1k"}, {seed = "x"})
	testing.expect(t, !random)
	testing.expect_value(t, same.comps[0].value, "{gauss(1k, 0.1, 3)}")
	testing.expect_value(t, same.comps[1].value, "QMOD mc=0.33")
}

@(test)
stats_test :: proc(t: ^testing.T) {
	st := C.stats_of({1, 2, 3})
	testing.expect_value(t, st.n, 3)
	testing.expect_value(t, st.mean, 2.0)
	testing.expect(t, math.abs(st.sigma - 1) < 1e-12)
	testing.expect_value(t, st.lo, 1.0)
	testing.expect_value(t, st.hi, 3.0)
}

// Every run its own numbers, however long the stepped parameter's name is.
@(test)
random_long_name :: proc(t: ^testing.T) {
	seen := make(map[string]bool, context.temp_allocator)
	for k in 1 ..= 200 {
		r, _ := drawn({"{mc(1k,0.05)}"}, {seed = C.tcat("a_rather_long_monte_carlo_run_number=", C.itoa(k))})
		seen[r.comps[0].value] = true
	}
	testing.expectf(t, len(seen) >= 198, "%d different values in 200 runs", len(seen))
}
