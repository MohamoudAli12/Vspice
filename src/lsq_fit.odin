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

import "core:math"

// Fitting a model's parameters to data by least squares (Levenberg–Marquardt): device
// models from datasheets (the MOSFET's, and the next ones) and anything else with a few
// parameters and a residual per data point.

// A parameter fitted: where it lives, its bounds, and whether it is fitted by its logarithm
// (a value over decades: a current, a capacitance).
Fit_Param :: struct {
	p:      ^f64,
	lo, hi: f64,
	log:    bool,
}

// The residuals for the parameters as they are now (data: the caller's context).
Lsq_Residuals :: proc(data: rawptr, out: ^[dynamic]f64)

@(private = "file")
Lsq :: struct {
	params: []Fit_Param,
	res:    Lsq_Residuals,
	data:   rawptr,
}

@(private = "file")
encode :: proc(p: Fit_Param) -> f64 {
	v := clamp(p.p^, p.lo, p.hi)
	return math.ln(v) if p.log else v
}

@(private = "file")
decode :: proc(p: Fit_Param, u: f64) {
	p.p^ = clamp(math.exp(u) if p.log else u, p.lo, p.hi)
}

@(private = "file")
cost_of :: proc(c: ^Lsq, u: []f64, r: ^[dynamic]f64) -> f64 {
	for p, i in c.params do decode(p, u[i])
	clear(r)
	c.res(c.data, r)
	s := 0.0
	for x in r do s += x * x if !math.is_nan(x) && !math.is_inf(x) else 1e6
	return s
}

// Least squares by Levenberg–Marquardt: the parameters (each through its ^f64, within its
// bounds, a log one by its logarithm) that make res's residuals smallest. Leaves the best
// values in the parameters; returns the final cost (the sum of the squares).
lsq_fit :: proc(params: []Fit_Param, res: Lsq_Residuals, data: rawptr, max_iter := 120) -> f64 {
	c := Lsq{params, res, data}
	n := len(c.params)
	u := make([]f64, n, context.temp_allocator)
	for p, i in c.params do u[i] = encode(p)
	r := make([dynamic]f64, context.temp_allocator)
	cost := cost_of(&c, u, &r)
	if n == 0 do return cost
	m := len(r)
	J := make([]f64, m * n, context.temp_allocator)
	r2 := make([dynamic]f64, context.temp_allocator)
	A := make([]f64, n * n, context.temp_allocator)
	g := make([]f64, n, context.temp_allocator)
	un := make([]f64, n, context.temp_allocator)
	lambda := 1e-2
	r0 := make([]f64, m, context.temp_allocator)
	for iter in 0 ..< max_iter {
		_ = iter
		copy(r0, r[:])
		for j in 0 ..< n {
			h := 1e-5 * max(1, abs(u[j]))
			copy(un, u)
			un[j] += h
			cost_of(&c, un, &r2)
			for i in 0 ..< m do J[i * n + j] = ((r2[i] if i < len(r2) else 0) - r0[i]) / h
		}
		for i in 0 ..< n {
			s := 0.0
			for k in 0 ..< m do s += J[k * n + i] * r0[k]
			g[i] = -s
		}
		improved := false
		for lambda < 1e12 {
			for i in 0 ..< n do for j in 0 ..< n {
				s := 0.0
				for k in 0 ..< m do s += J[k * n + i] * J[k * n + j]
				A[i * n + j] = s
			}
			for i in 0 ..< n do A[i * n + i] += lambda * (A[i * n + i] + 1e-9)
			d := make([]f64, n, context.temp_allocator)
			copy(d, g)
			if !solve_linear(A, d, n) {
				lambda *= 10
				continue
			}
			for i in 0 ..< n do un[i] = u[i] + d[i]
			cn := cost_of(&c, un, &r2)
			if cn < cost {
				rel := (cost - cn) / max(cost, 1e-300)
				copy(u, un)
				cost = cn
				clear(&r)
				append(&r, ..r2[:])
				lambda = max(lambda / 4, 1e-9)
				improved = true
				if rel < 1e-9 do lambda = 1e13 // converged
				break
			}
			lambda *= 4
		}
		if !improved || lambda >= 1e12 do break
	}
	cost = cost_of(&c, u, &r)
	return cost
}

