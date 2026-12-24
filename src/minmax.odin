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

// Searching and summing up long sampled waveforms (millions of points) in time that does not
// grow with their length: what drawing them needs, frame after frame.

// The first index of the sorted t whose value is x or more (len(t): none).
lower_bound :: proc(t: []f64, x: f64) -> int {
	lo, hi := 0, len(t)
	for lo < hi {
		m := (lo + hi) / 2
		if t[m] < x do lo = m + 1
		else do hi = m
	}
	return lo
}

// ys made n long, its first `keep` values kept; cap: the values its block has room for. A
// block without room is replaced by one half as big again, so that a waveform growing a little
// at a time (a run being followed) is copied a few times, not at every step.
series_resize :: proc(ys: ^[]f64, cap: ^int, n, keep: int) {
	if n <= cap^ && ys^ != nil {
		ys^ = ([^]f64)(raw_data(ys^))[:n]
		return
	}
	c := max(n, cap^ + cap^ / 2, 1024)
	block := make([]f64, c)
	copy(block, ys^[:min(keep, len(ys^))])
	delete(ys^)
	ys^ = block[:n]
	cap^ = c
}

// The min and max of a waveform's values over any range of its points: blocks of MM_BLOCK
// points with their min and max, blocks of those blocks, and so on. Built as the waveform grows
// (minmax_extend): a run being followed adds only its new points. NaN and ±inf are left out.
MM_BLOCK :: 16

Minmax :: struct {
	n:      int, // the points summed up
	levels: [dynamic][dynamic][2]f64, // level k: blocks of MM_BLOCK^(k+1) points, {min, max} ({+inf, -inf}: none)
	// of the waveform's x values: how many were looked at, and whether one goes back (x_sorted)
	x_n:    int,
	x_back: bool,
}

// Whether the x values of the waveform summed up in m never go back, so that they can be searched:
// not those of a loop (a sweep up and down in a table). Looks at each value once.
x_sorted :: proc(m: ^Minmax, xs: []f64) -> bool {
	if len(xs) < m.x_n do m.x_n, m.x_back = 0, false
	for i in max(m.x_n, 1) ..< len(xs) do if xs[i] < xs[i - 1] {
		m.x_back = true
		break
	}
	m.x_n = len(xs)
	return !m.x_back
}

minmax_free :: proc(m: ^Minmax) {
	for l in m.levels do delete(l)
	delete(m.levels)
	m^ = {}
}

// Sums up ys, whose first m.n points are those already summed up (unchanged): the rest are added.
minmax_extend :: proc(m: ^Minmax, ys: []f64) {
	n := len(ys)
	if n == m.n do return
	if n < m.n {
		minmax_free(m)
	}
	from := m.n // the first point not summed up: its block, and those after it, made again
	count := n
	for k := 0; count > 1; k += 1 {
		nb := (count + MM_BLOCK - 1) / MM_BLOCK
		if k == len(m.levels) do append(&m.levels, [dynamic][2]f64{})
		lv := &m.levels[k]
		first := min(from / MM_BLOCK, len(lv))
		resize(lv, nb)
		for b in first ..< nb {
			lo, hi := math.INF_F64, math.NEG_INF_F64
			a, e := b * MM_BLOCK, min((b + 1) * MM_BLOCK, count)
			if k == 0 {
				for v in ys[a:e] do if !math.is_nan(v) && !math.is_inf(v) {
					lo = min(lo, v)
					hi = max(hi, v)
				}
			} else {
				for p in m.levels[k - 1][a:e] {
					lo = min(lo, p[0])
					hi = max(hi, p[1])
				}
			}
			lv[b] = {lo, hi}
		}
		from /= MM_BLOCK
		count = nb
	}
	m.n = n
}

// The values from point i on changed: summed up again by the next minmax_extend.
minmax_changed :: proc(m: ^Minmax, i: int) {
	m.n = min(m.n, max(i, 0))
}

// The min and max of ys[i:j] (ys summed up in m, minmax_extend); ok false when it has no finite value.
minmax_range :: proc(m: ^Minmax, ys: []f64, i, j: int) -> (lo, hi: f64, ok: bool) {
	lo, hi = math.INF_F64, math.NEG_INF_F64
	a, b := max(i, 0), min(j, len(ys), m.n)
	if a >= b do return lo, hi, false
	// the ends point by point (level -1), the middle from the largest blocks that fit in it
	for k := -1; a < b; k += 1 {
		if k + 1 >= len(m.levels) || b - a <= 2 * MM_BLOCK {
			minmax_take(m, ys, k, a, b, &lo, &hi)
			break
		}
		ha := min((a + MM_BLOCK - 1) / MM_BLOCK * MM_BLOCK, b)
		tb := max(b / MM_BLOCK * MM_BLOCK, ha)
		minmax_take(m, ys, k, a, ha, &lo, &hi)
		minmax_take(m, ys, k, tb, b, &lo, &hi)
		a, b = ha / MM_BLOCK, tb / MM_BLOCK
	}
	return lo, hi, lo <= hi
}

// Level k's items a..b into lo, hi (level -1: the points themselves).
@(private = "file")
minmax_take :: proc(m: ^Minmax, ys: []f64, k, a, b: int, lo, hi: ^f64) {
	if k < 0 {
		for v in ys[a:b] do if !math.is_nan(v) && !math.is_inf(v) {
			lo^ = min(lo^, v)
			hi^ = max(hi^, v)
		}
		return
	}
	for p in m.levels[k][a:b] {
		lo^ = min(lo^, p[0])
		hi^ = max(hi^, p[1])
	}
}
