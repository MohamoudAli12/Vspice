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
import "core:slice"
import rl "vendor:raylib"

// Reading a graph from a picture of it (a datasheet's curves, for any device's model): the
// picture calibrated by two known points on each axis (linear or log), its pixels and values
// mapped both ways within the axes' limits, a line traced from a click, and the line drawn
// through a graph's points.

// A picture of a datasheet's graph, calibrated: two known points on each axis.
Graph_Picture :: struct {
	file:       string, // its name in the sheet (sheet_picture), or the path of one not kept there yet
	x, y:       [4]f64, // two calibration points per axis: pixel, value, pixel, value
	xlog, ylog: bool,
	set:        bit_set[0 ..< 4], // which calibration points are placed (x1 x2 y1 y2)
}

// Whether a picture pixel is within the axes' limits (X1…X2, Y1…Y2), and the nearest one that is.
px_in_limits :: proc(g: ^Graph_Picture, px: [2]f64) -> bool {return clamp_px(g, px) == px}

clamp_px :: proc(g: ^Graph_Picture, px: [2]f64) -> [2]f64 {
	x0, x1 := min(g.x[0], g.x[2]), max(g.x[0], g.x[2])
	y0, y1 := min(g.y[0], g.y[2]), max(g.y[0], g.y[2])
	return {clamp(px[0], x0 - 0.5, x1 + 0.5), clamp(px[1], y0 - 0.5, y1 + 0.5)}
}


axis_t :: proc(v, a, b: f64, lg: bool) -> f64 {
	if lg {
		v, a, b := v, a, b
		if a < 0 && b < 0 && v < 0 do v, a, b = -v, -a, -b // -0.001 … -100 A
		if v <= 0 || a <= 0 || b <= 0 do return math.nan_f64()
		return (math.log10(v) - math.log10(a)) / (math.log10(b) - math.log10(a))
	}
	return (v - a) / (b - a)
}

axis_v :: proc(t, a, b: f64, lg: bool) -> f64 {
	if lg && a > 0 && b > 0 do return math.pow(10, math.log10(a) + t * (math.log10(b) - math.log10(a)))
	if lg && a < 0 && b < 0 do return -math.pow(10, math.log10(-a) + t * (math.log10(-b) - math.log10(-a)))
	return a + t * (b - a)
}

// A value → its picture pixel through the calibration.
data_to_px :: proc(g: ^Graph_Picture, p: [2]f64) -> [2]f64 {
	tx := axis_t(p[0], g.x[1], g.x[3], g.xlog)
	ty := axis_t(p[1], g.y[1], g.y[3], g.ylog)
	return {g.x[0] + tx * (g.x[2] - g.x[0]), g.y[0] + ty * (g.y[2] - g.y[0])}
}

px_to_data :: proc(g: ^Graph_Picture, px: [2]f64) -> [2]f64 {
	tx := (px[0] - g.x[0]) / (g.x[2] - g.x[0])
	ty := (px[1] - g.y[0]) / (g.y[2] - g.y[0])
	return {axis_v(tx, g.x[1], g.x[3], g.xlog), axis_v(ty, g.y[1], g.y[3], g.ylog)}
}

// The calibration changed from old to g (an axis value retyped, a log scale ticked, a
// calibration point moved): the points keep their places on the picture, where they were
// read, and take the values g gives there. Nothing changes unless both are calibrated; a
// point old cannot place (on a log axis, of the other sign) stays as it is.
recalibrate_points :: proc(old, g: ^Graph_Picture, pts: [][2]f64) {
	if !calibrated(old) || !calibrated(g) do return
	for &p in pts {
		q := px_to_data(g, data_to_px(old, p))
		if !math.is_nan(q[0]) && !math.is_nan(q[1]) && !math.is_inf(q[0]) && !math.is_inf(q[1]) do p = q
	}
}

calibrated :: proc(g: ^Graph_Picture) -> bool {
	if card(g.set) < 4 do return false
	if g.x[0] == g.x[2] || g.y[0] == g.y[2] do return false
	if g.x[1] == g.x[3] || g.y[1] == g.y[3] do return false
	// a log axis: both values of one sign
	if g.xlog && !(g.x[1] > 0 && g.x[3] > 0) && !(g.x[1] < 0 && g.x[3] < 0) do return false
	if g.ylog && !(g.y[1] > 0 && g.y[3] > 0) && !(g.y[1] < 0 && g.y[3] < 0) do return false
	return true
}

// The pixels of the line under a click (w×h, row by row): of the colour that stands out most
// from the paper near the click, and those close to it. ok false: no line there.
line_ink :: proc(pix: []rl.Color, w, h: int, at: [2]f64) -> (ink: []bool, ok: bool) {
	dist :: proc(a, b: rl.Color) -> f64 {
		dr, dg, db := f64(a.r) - f64(b.r), f64(a.g) - f64(b.g), f64(a.b) - f64(b.b)
		return math.sqrt(dr * dr + dg * dg + db * db)
	}
	// the line's colour: the pixel near the click that stands out most from the paper
	white := rl.Color{255, 255, 255, 255}
	ink_c, far := white, 0.0
	for dy in -5 ..= 5 do for dx in -5 ..= 5 {
		x, y := int(at[0]) + dx, int(at[1]) + dy
		if x < 0 || y < 0 || x >= w || y >= h do continue
		if d := dist(pix[y * w + x], white); d > far do ink_c, far = pix[y * w + x], d
	}
	if far < 60 do return nil, false
	tol := max(60, 0.45 * far)
	ink = make([]bool, w * h, context.temp_allocator)
	for p, i in pix do ink[i] = dist(p, ink_c) < tol
	return ink, true
}

// The limits a picture's calibration sets (x0 x1 y0 y1, in pixels).
picture_limits :: proc(g: ^Graph_Picture) -> [4]f64 {
	return {min(g.x[0], g.x[2]), max(g.x[0], g.x[2]), min(g.y[0], g.y[2]), max(g.y[0], g.y[2])}
}

// Tracing a datasheet curve in its picture: from a click on the line, along it to the left and
// to the right, column by column, as far as the axes' limits or until the line is lost. ink is
// the picture's pixels of the line's colour (w×h, row by row); lim the limits in pixels
// (x0 x1 y0 y1). The line's centre in each column, thinned to the points that keep its shape
// (within 0.8 pixel: not the pixels' steps). Nothing when the click is not on a line.
//
// A line is followed by where it is heading: in each column the ink nearest the prediction,
// of about the line's thickness (a vertical grid line's column of ink is not the line, nor a
// label's blob); across a gap (a crossing, a label, a dashed line) for a few columns.
trace_line :: proc(ink: []bool, w, h: int, start: [2]f64, lim: [4]f64) -> [][2]f64 {
	// within the limits, off the axes' own lines (drawn there, 1 or 2 pixels wide)
	xlo, xhi := max(0, int(math.ceil(lim[0])) + 2), min(w - 1, int(lim[1]) - 2)
	ylo, yhi := max(0, int(math.ceil(lim[2])) + 2), min(h - 1, int(lim[3]) - 2)
	if xlo >= xhi || ylo >= yhi do return nil
	// the horizontal grid lines (ink across the graph) are not the line: a line
	// crossing one is bridged, one running along it is lost there
	{
		m := make([]bool, len(ink), context.temp_allocator)
		copy(m, ink)
		for y in ylo ..= yhi {
			longest, cur := 0, 0
			for x in xlo ..= xhi {
				cur = cur + 1 if ink[y * w + x] else 0
				longest = max(longest, cur)
			}
			if f64(longest) >= 0.8 * f64(xhi - xlo) do for x in xlo ..= xhi do m[y * w + x] = false
		}
		return trace_in(m, w, h, start, xlo, xhi, ylo, yhi)
	}
}

@(private = "file")
trace_in :: proc(ink: []bool, w, h: int, start: [2]f64, xlo, xhi, ylo, yhi: int) -> [][2]f64 {
	at :: proc(ink: []bool, w, h, x, y: int) -> bool {return x >= 0 && y >= 0 && x < w && y < h && ink[y * w + x]}
	// the line's ink nearest the click
	sx, sy := -1, -1
	best := f64(1e9)
	for dy in -6 ..= 6 do for dx in -6 ..= 6 {
		x, y := int(start[0]) + dx, int(start[1]) + dy
		if x < xlo || x > xhi || y < ylo || y > yhi || !at(ink, w, h, x, y) do continue
		d := f64(dx * dx + dy * dy)
		if d < best do sx, sy, best = x, y, d
	}
	if sx < 0 do return nil
	run :: proc(ink: []bool, w, h, x, y, ylo, yhi: int) -> (a, b: int) {
		a, b = y, y
		for a > ylo && at(ink, w, h, x, a - 1) do a -= 1
		for b < yhi && at(ink, w, h, x, b + 1) do b += 1
		return
	}
	a, b := run(ink, w, h, sx, sy, ylo, yhi)
	thick := b - a + 1
	if thick > 14 {
		// on a steep part or a vertical grid line: the thickness from the row instead
		l, r := sx, sx
		for l > xlo && at(ink, w, h, l - 1, sy) do l -= 1
		for r < xhi && at(ink, w, h, r + 1, sy) do r += 1
		thick = r - l + 1
		if thick > 14 do return nil
		a, b = sy, sy
	}
	y0 := f64(a + b) / 2
	// the line's slope at the click, from its centre a few columns either side
	centre :: proc(ink: []bool, w, h, x: int, y: f64, thick, ylo, yhi: int) -> (f64, bool) {
		best, bd := 0.0, f64(3 * thick + 6)
		for yy := max(ylo, int(y) - 3 * thick - 6); yy <= min(yhi, int(y) + 3 * thick + 6); yy += 1 {
			if !at(ink, w, h, x, yy) do continue
			ra, rb := run(ink, w, h, x, yy, ylo, yhi)
			yy = rb
			c := f64(ra + rb) / 2
			if abs(c - y) < bd do best, bd = c, abs(c - y)
		}
		return best, bd < f64(3 * thick + 6)
	}
	slope0 := 0.0
	{
		cl, okl := centre(ink, w, h, sx - 3, y0, thick, ylo, yhi)
		cr, okr := centre(ink, w, h, sx + 3, y0, thick, ylo, yhi)
		if okl && okr do slope0 = (cr - cl) / 6
		else if okr do slope0 = (cr - y0) / 3
		else if okl do slope0 = (y0 - cl) / 3
	}
	walk :: proc(
		ink: []bool, w, h, sx: int, y0, slope0: f64, thick, dir, xlo, xhi, ylo, yhi: int, out: ^[dynamic][2]f64,
	) {
		lx, ly := f64(sx), y0
		slope := slope0
		gap := 0
		for x := sx + dir; x >= xlo && x <= xhi; x += dir {
			pred := ly + slope * (f64(x) - lx)
			if pred < f64(ylo) || pred > f64(yhi) do break // out of the limits
			win := f64(max(4, 2 * thick)) + abs(slope) * f64(1 + gap)
			maxlen := 2 * f64(thick) + 1.5 * abs(slope) + 3
			// the column's runs of ink near the prediction (runs a pixel apart are one line's)
			Run :: struct {a, b: int}
			runs := make([dynamic]Run, context.temp_allocator)
			for y := max(ylo, int(pred - win)); y <= min(yhi, int(pred + win)); y += 1 {
				if !at(ink, w, h, x, y) do continue
				ra, rb := run(ink, w, h, x, y, ylo, yhi)
				y = rb // the next run
				if n := len(runs); n > 0 && ra - runs[n - 1].b <= 2 do runs[n - 1].b = rb
				else do append(&runs, Run{ra, rb})
			}
			bc, bd, bi := 0.0, f64(1e9), -1
			for r, i in runs {
				if f64(r.b - r.a + 1) > maxlen do continue
				c := f64(r.a + r.b) / 2
				if abs(c - pred) < bd do bc, bd, bi = c, abs(c - pred), i
			}
			// where lines run together (the output characteristics near the origin) the line
			// is not known: another line's ink beside it, or two lines in one run. A crossing
			// is passed like a gap; lines running together end the trace.
			together := false
			// a run too long to be the line where the line should be: lines merged there (or a
			// vertical grid line, passed like a gap)
			for r in runs {
				if f64(r.b - r.a + 1) > maxlen && pred >= f64(r.a) - f64(thick) - 1 &&
						pred <= f64(r.b) + f64(thick) + 1 {
					together = true
				}
			}
			if bi >= 0 && bd <= win {
				r := runs[bi]
				expect := f64(thick) + abs(slope)
				if f64(r.b - r.a + 1) > 1.6 * expect + 2 do together = true
				for o, i in runs {
					if i != bi && (abs(f64(o.a) - f64(r.b)) <= expect + 2 || abs(f64(r.a) - f64(o.b)) <= expect + 2) {
						together = true
					}
				}
			}
			if bd > win || together {
				gap += 1
				if gap > 3 * thick + 6 do break
				continue
			}
			s := (bc - ly) / (f64(x) - lx)
			slope = 0.6 * slope + 0.4 * s
			lx, ly = f64(x), bc
			gap = 0
			append(out, [2]f64{lx, ly})
		}
	}
	left := make([dynamic][2]f64, context.temp_allocator)
	right := make([dynamic][2]f64, context.temp_allocator)
	walk(ink, w, h, sx, y0, slope0, thick, -1, xlo, xhi, ylo, yhi, &left)
	walk(ink, w, h, sx, y0, slope0, thick, 1, xlo, xhi, ylo, yhi, &right)
	all := make([dynamic][2]f64, 0, len(left) + len(right) + 1, context.temp_allocator)
	#reverse for p in left do append(&all, p)
	append(&all, [2]f64{f64(sx), y0})
	append(&all, ..right[:])
	return thin_line(all[:], 0.8) // (the pixels' steps smoothed)
}

// The points of a line that keep its shape within tol (Ramer–Douglas–Peucker), ends kept.
thin_line :: proc(ps: [][2]f64, tol: f64) -> [][2]f64 {
	if len(ps) < 3 do return ps
	keep := make([]bool, len(ps), context.temp_allocator)
	keep[0], keep[len(ps) - 1] = true, true
	stack := make([dynamic][2]int, context.temp_allocator)
	append(&stack, [2]int{0, len(ps) - 1})
	for len(stack) > 0 {
		seg := pop(&stack)
		i, j := seg[0], seg[1]
		if j - i < 2 do continue
		d := ps[j] - ps[i]
		n := math.sqrt(d[0] * d[0] + d[1] * d[1])
		far, fd := -1, tol
		for k in i + 1 ..< j {
			e := ps[k] - ps[i]
			dist := abs(d[0] * e[1] - d[1] * e[0]) / n if n > 0 else math.sqrt(e[0] * e[0] + e[1] * e[1])
			if dist > fd do far, fd = k, dist
		}
		if far < 0 do continue
		keep[far] = true
		append(&stack, [2]int{i, far}, [2]int{far, j})
	}
	out := make([dynamic][2]f64, context.temp_allocator)
	for p, k in ps do if keep[k] do append(&out, p)
	return out[:]
}

// The line through a graph's points, as it is drawn: a smooth curve (monotone cubic, no
// overshoot) or straight lines, on the graph's axes (a log axis in decades). At least n
// points: the given ones and the line between them. n points or more, or fewer than 2: the
// points.
join_points :: proc(pts: [][2]f64, xlog, ylog, straight: bool, n := 24) -> [][2]f64 {
	if len(pts) < 2 || len(pts) >= n do return pts
	ps := make([dynamic][2]f64, 0, len(pts), context.temp_allocator)
	append(&ps, ..pts)
	slice.sort_by(ps[:], proc(a, b: [2]f64) -> bool {return a[0] < b[0]})
	// a log axis: the values of one sign, read in decades
	one_sign :: proc(ps: [][2]f64, k: int) -> bool {
		pos, neg := true, true
		for p in ps {
			if p[k] <= 0 do pos = false
			if p[k] >= 0 do neg = false
		}
		return pos || neg
	}
	lg := [2]bool{xlog && one_sign(ps[:], 0), ylog && one_sign(ps[:], 1)}
	sg := [2]f64{1 if ps[0][0] > 0 else -1, 1 if ps[0][1] > 0 else -1}
	m := len(ps)
	u := make([][2]f64, m, context.temp_allocator)
	for p, i in ps do for k in 0 ..< 2 do u[i][k] = math.log10(abs(p[k])) if lg[k] else p[k]
	back :: proc(v: f64, lg: bool, sg: f64) -> f64 {return sg * math.pow(10, v) if lg else v}
	// the slopes: the chords', and at the points Fritsch–Butland's (monotone)
	d := make([]f64, m, context.temp_allocator)
	for i in 0 ..< m - 1 {
		h := u[i + 1][0] - u[i][0]
		d[i] = (u[i + 1][1] - u[i][1]) / h if h > 0 else 0
	}
	t := make([]f64, m, context.temp_allocator)
	t[0], t[m - 1] = d[0], d[m - 2]
	for i in 1 ..< m - 1 {
		h0, h1 := u[i][0] - u[i - 1][0], u[i + 1][0] - u[i][0]
		if d[i - 1] * d[i] <= 0 || h0 <= 0 || h1 <= 0 do t[i] = 0
		else do t[i] = 3 * (h0 + h1) / ((2 * h1 + h0) / d[i - 1] + (h1 + 2 * h0) / d[i])
	}
	span := u[m - 1][0] - u[0][0]
	out := make([dynamic][2]f64, 0, n + m, context.temp_allocator)
	for i in 0 ..< m - 1 {
		append(&out, ps[i])
		h := u[i + 1][0] - u[i][0]
		if h <= 0 || span <= 0 do continue
		k := int(math.round(f64(n - m) * h / span))
		for j in 1 ..= k {
			s := f64(j) / f64(k + 1)
			y: f64
			if straight {
				y = u[i][1] + s * (u[i + 1][1] - u[i][1])
			} else {
				// cubic Hermite
				s2, s3 := s * s, s * s * s
				y = (2 * s3 - 3 * s2 +
					1) * u[i][1] + (s3 - 2 * s2 + s) * h * t[i] + (- 2 * s3 +
					3 * s2) * u[i + 1][1] + (s3 - s2) * h * t[i + 1]
			}
			append(&out, [2]f64{back(u[i][0] + s * h, lg[0], sg[0]), back(y, lg[1], sg[1])})
		}
	}
	append(&out, ps[m - 1])
	return out[:]
}
