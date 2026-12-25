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

import C "../src"

// Datasheets made from a known model, for the tests of each device's fit.

// A curve of the sheet as the model m of its device draws it.
add_curve :: proc(
	s: ^C.Datasheet, m: ^$T, kind: C.Curve_Kind, xs: []f64, conds: [C.Sheet_Cond]f64, normalized := false,
) {
	s.model = m^
	c := C.Curve{kind = kind, cond = conds, normalized = normalized}
	for x in xs do append(&c.points, [2]f64{x, C.device_def(s.device).curve_y(s, &c, x)})
	append(&s.curves, c)
}

// A typical value as the model m has it.
add_value :: proc(s: ^C.Datasheet, m: ^$T, kind: C.Sheet_Value_Kind, conds: [C.Sheet_Cond]f64) {
	s.model = m^
	v := C.Sheet_Value{kind = kind, cond = conds, value = C.no_value()}
	v.value[.Typ], _ = C.device_def(s.device).value_y(s, v)
	append(&s.values, v)
}

// Its conditions.
cond :: proc(pairs: ..struct {
		k: C.Sheet_Cond,
		v: f64,
	}) -> [C.Sheet_Cond]f64 {
	c := C.no_conds()
	for p in pairs do c[p.k] = p.v
	return c
}

range_of :: proc(a, b: f64, n: int) -> []f64 {
	out := make([]f64, n, context.temp_allocator)
	for i in 0 ..< n do out[i] = a + (b - a) * f64(i) / f64(n - 1)
	return out
}

// A row with one column given.
column :: proc(l: C.Value_Limit, x: f64) -> [C.Value_Limit]f64 {
	v := C.no_value()
	v[l] = x
	return v
}
