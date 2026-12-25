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
import "core:testing"
import C "../src"

// A line traced in a picture of a graph: an output characteristic drawn 2 pixels thick over
// a grid (horizontal and vertical lines) with a second line beneath it; the trace follows the
// line from one click, through the grid, within a pixel, and stays off the other line.
@(test)
line_traced_in_a_picture :: proc(t: ^testing.T) {
	W, H :: 400, 300
	ink := make([]bool, W * H)
	defer delete(ink)
	set :: proc(ink: []bool, x, y: int) {if x >= 0 && y >= 0 && x < W && y < H do ink[y * W + x] = true}
	// the line: y = 250 - 180·(1 - exp(-x/40)) from x 20 to 380; another 60 pixels lower
	line_y :: proc(x: f64) -> f64 {return 250 - 180 * (1 - math.exp(-(x - 20) / 40))}
	other :: proc(x: f64) -> f64 {return line_y(x) + (250 - line_y(x)) * 0.35 + 60}
	for x in 20 ..= 380 {
		// each column: the ink from where the line enters it to where it leaves, 2 pixels thick
		for f in ([]proc(x: f64) -> f64{line_y, other}) {
			a, b := f(f64(x)), f(f64(x) + 1)
			for y in int(min(a, b)) ..= int(max(a, b)) + 1 do set(ink, x, y)
		}
	}
	for g := 20; g <= 380; g += 60 do for y in 20 ..= 280 do set(ink, g, y) // vertical grid
	for g := 20; g <= 280; g += 45 do for x in 20 ..= 380 do set(ink, x, g) // horizontal grid
	pts := C.trace_line(ink, W, H, {300, line_y(300)}, {20, 380, 20, 280})
	testing.expectf(t, len(pts) >= 5, "%d points", len(pts))
	if len(pts) < 2 do return
	testing.expectf(
		t, pts[0][0] < 40 && pts[len(pts) - 1][0] > 360, "traced from x %.0f to %.0f", pts[0][0], pts[len(pts) - 1][0],
	)
	for p in pts {
		// the distance across the line (on a steep part, a pixel down is a fraction across)
		slope := line_y(p[0] + 1) - line_y(p[0])
		d := abs(p[1] - line_y(p[0] + 0.5) - 0.5) / math.sqrt(1 + slope * slope)
		testing.expectf(
			t, d < 1.2, "at x %.0f: y %.1f, the line %.1f (%.1f px across)", p[0], p[1], line_y(p[0] + 0.5) + 0.5, d,
		)
	}
	// a click on nothing: nothing
	testing.expectf(
		t, len(C.trace_line(ink, W, H, {110, 120}, {20, 380, 20, 280})) == 0, "a click off the lines traced something",
	)
}

// A calibration corrected (Y1 typed 10 where 10 pF was meant, on a log axis; X2 typed 20
// where 20 nC was meant): the points keep their places on the picture and take the
// corrected values. With the old calibration incomplete, nothing moves.
@(test)
points_follow_a_corrected_calibration :: proc(t: ^testing.T) {
	old := C.Graph_Picture{x = {100, 0, 900, -30}, y = {800, 10, 100, 1e-8}, ylog = true, set = {0, 1, 2, 3}}
	fixed := old
	fixed.y[1] = 1e-11
	// 806 pF at -15 V, as read with the wrong axis: its pixel, then its value then
	px := [2]f64{500, 800 + (100 - 800) * 0.7}
	pts := [][2]f64{C.px_to_data(&old, px)}
	C.recalibrate_points(&old, &fixed, pts)
	want := C.px_to_data(&fixed, px)
	testing.expectf(t, abs(pts[0][0] + 15) < 1e-9, "x %g, wanted -15", pts[0][0])
	testing.expectf(t, abs(pts[0][1] / want[1] - 1) < 1e-9, "y %g, wanted %g", pts[0][1], want[1])
	testing.expectf(t, pts[0][1] > 1e-11 && pts[0][1] < 1e-8, "y %g within 10p…10n", pts[0][1])
	// a linear axis: the value scaled with the axis
	lin := C.Graph_Picture{x = {200, 0, 1200, 20}, y = {850, 0, 150, -10}, set = {0, 1, 2, 3}}
	lin_fixed := lin
	lin_fixed.x[3] = 20e-9
	q := [][2]f64{{18.4, -9.96}}
	C.recalibrate_points(&lin, &lin_fixed, q)
	testing.expectf(t, abs(q[0][0] - 18.4e-9) < 1e-18 && abs(q[0][1] + 9.96) < 1e-9, "%v, wanted 18.4n -9.96", q[0])
	// not calibrated before (an axis not placed yet): the points stay
	part := lin
	part.set = {0, 1}
	r := [][2]f64{{18.4, -9.96}}
	C.recalibrate_points(&part, &lin_fixed, r)
	testing.expectf(t, r[0] == [2]f64{18.4, -9.96}, "%v moved", r[0])
}
