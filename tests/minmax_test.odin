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
import "core:math/rand"
import "core:testing"
import C "../src"

// The min/max summary of long waveforms (minmax.odin): any range's min and max as a scan of its
// points gives them, as the waveform grows in steps of any size.
@(test)
minmax_ranges :: proc(t: ^testing.T) {
	N :: 50_000
	ys := make([]f64, N, context.temp_allocator)
	for &v, i in ys do v = math.sin(f64(i) * 0.013) * 3 + rand.float64() - 0.5
	// values to leave out
	ys[7] = math.nan_f64()
	ys[20_000] = math.inf_f64(1)
	for i in 30_000 ..< 30_100 do ys[i] = math.nan_f64()

	m: C.Minmax
	defer C.minmax_free(&m)
	// grown in uneven steps, as a run being followed is read
	n := 0
	for step in ([?]int{1, 15, 16, 17, 255, 4097, 9000, 36599}) {
		n = min(n + step, N)
		C.minmax_extend(&m, ys[:n])
		testing.expect_value(t, m.n, n)
	}
	testing.expect_value(t, n, N)
	scan :: proc(ys: []f64, i, j: int) -> (lo, hi: f64, ok: bool) {
		lo, hi = math.INF_F64, math.NEG_INF_F64
		for v in ys[i:j] do if !math.is_nan(v) && !math.is_inf(v) {lo = min(lo, v); hi = max(hi, v)}
		return lo, hi, lo <= hi
	}
	for k in 0 ..< 2000 {
		i := rand.int_max(N)
		j := i + rand.int_max(N - i + 1)
		if k % 4 == 0 do j = min(i + rand.int_max(40), N) // short ranges too
		lo, hi, ok := C.minmax_range(&m, ys, i, j)
		wlo, whi, wok := scan(ys, i, j)
		testing.expectf(
			t, ok == wok && (!ok || (lo == wlo && hi == whi)), "[%d, %d): got %v %v %v, want %v %v %v", i, j, lo, hi,
			ok, wlo, whi, wok,
		)
	}
	_, _, ok := C.minmax_range(&m, ys, 30_010, 30_090)
	testing.expect(t, !ok, "a range of NaN only has no min and max")

	// the last values changed in place (a run's last points evaluated again): summed up again
	for i in N - 40 ..< N do ys[i] = 100 + f64(i % 3)
	C.minmax_changed(&m, N - 40)
	C.minmax_extend(&m, ys)
	clo, chi, _ := C.minmax_range(&m, ys, 0, N)
	slo, shi, _ := scan(ys, 0, N)
	testing.expect(t, clo == slo && chi == shi && chi == 102, "changed values summed up again")

	// values replaced by fewer: summed up again
	C.minmax_extend(&m, ys[:100])
	lo, hi, _ := C.minmax_range(&m, ys, 0, 100)
	wlo, whi, _ := scan(ys, 0, 100)
	testing.expect(t, m.n == 100 && lo == wlo && hi == whi)

	// a waveform grown in place keeps its values (series_resize)
	s: []f64
	cap := 0
	for i in 0 ..< 5000 {
		C.series_resize(&s, &cap, i + 1, i)
		s[i] = f64(i)
	}
	good := len(s) == 5000 && cap >= 5000
	for v, i in s do if v != f64(i) do good = false
	testing.expect(t, good, "series_resize keeps the values")
	delete(s)

	testing.expect(
		t,
		C.lower_bound([]f64{1, 2, 2, 3}, 2) == 1 && C.lower_bound([]f64{1, 2}, 5) == 2 &&
		C.lower_bound([]f64{1, 2}, 0) == 0,
	)
}

// A plot read in full: time and V(a) (its vectors in the temp allocator).
@(private = "file")
whole_plot :: proc(tm, va: []f64) -> C.Plot {
	p := C.Plot{npoints = len(tm)}
	p.vecs = make([dynamic]C.Vec, context.temp_allocator)
	append(&p.vecs, C.Vec{name = "time", re = tm}, C.Vec{name = "V(a)", re = va})
	return p
}

// A run being followed: a trace's values added a piece at a time (tail_eval) are those of the
// whole run evaluated at once, d() across the seams too; int() is refused (evaluated in full).
@(test)
trace_tail_eval :: proc(t: ^testing.T) {
	N :: 3000
	tm := make([]f64, N, context.temp_allocator)
	va := make([]f64, N, context.temp_allocator)
	for i in 0 ..< N {
		tm[i] = f64(i) * 1e-6 + f64(i * i) * 1e-12 // uneven steps
		va[i] = math.sin(tm[i] * 2e4) + 0.1 * math.cos(tm[i] * 3e5)
	}
	// a live plot: the vectors hold the points read so far, still marked pending
	plot := C.Plot{partial = true}
	append(&plot.vecs, C.Vec{name = "time", pending = true}, C.Vec{name = "V(a)", pending = true})
	defer delete(plot.vecs)
	for expr in ([?]string{"V(a)*2+1", "d(V(a))", "d(d(V(a)))", "max(V(a), 0)"}) {
		whole := whole_plot(tm, va)
		full := C.expr_eval(expr, &whole, nil, nil, {})
		testing.expect_value(t, full.err, "")
		tr := C.Trace{expr = expr}
		n := 0
		for step in ([?]int{100, 1, 7, 9, 500, 1383, 1000}) {
			n += step
			plot.vecs[0].re, plot.vecs[1].re = tm[:n], va[:n]
			plot.avail, plot.npoints = n, n
			if tr.y == nil {
				so_far := whole_plot(tm[:n], va[:n])
				first := C.expr_eval(expr, &so_far, nil, nil, {})
				tr.y, tr.y_cap = first.re, len(first.re)
				delete(first.unit)
				continue
			}
			testing.expectf(t, C.tail_eval(&tr, &plot, len(tr.y), nil, nil, {}), "%s: added at %d", expr, n)
		}
		testing.expect_value(t, len(tr.y), N)
		worst := 0.0
		for v, i in tr.y do worst = max(worst, abs(v - full.re[i]) / max(abs(full.re[i]), 1))
		testing.expectf(t, worst < 1e-12, "%s: off by %v from the whole run's", expr, worst)
		delete(tr.y); delete(full.re); delete(full.im); delete(full.unit)
	}
	plot.vecs[0].re, plot.vecs[1].re = tm, va
	plot.avail, plot.npoints = N, N
	tr := C.Trace{expr = "int(V(a))", y = make([]f64, 100)}
	testing.expect(t, !C.tail_eval(&tr, &plot, 100, nil, nil, {}) && len(tr.y) == 100, "int() is evaluated in full")
	delete(tr.y)
}

@(test)
expr_calls_names :: proc(t: ^testing.T) {
	testing.expect(t, C.expr_calls("int(V(out))", "int"))
	testing.expect(t, C.expr_calls("2*INT (I(R1))", "int"))
	testing.expect(t, !C.expr_calls("V(int)", "int"), "a net named int")
	testing.expect(t, !C.expr_calls("print(V(a))", "int"), "part of a longer name")
	testing.expect(t, !C.expr_calls("d(V(out))", "int"))
}

// Whether x can be searched: not of a loop that ends where it began or above (a hysteresis sweep).
@(test)
sorted_x :: proc(t: ^testing.T) {
	m, up: C.Minmax
	testing.expect(t, C.x_sorted(&m, {0, 1, 1, 2}))
	testing.expect(t, !C.x_sorted(&m, {0, 1, 1, 2, 1, 0}), "a loop taken as sorted")
	testing.expect(t, !C.x_sorted(&m, {0, 1, 1, 2, 1, 0, 3}))
	testing.expect(t, C.x_sorted(&up, {0, 1, 2}) && C.x_sorted(&up, {0, 1, 2, 3, 4}))
}
