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

import "core:fmt"
import "core:slice"
import "core:strings"

// A .dc of two sources (".dc VD 0 5 0.1 VG 1 4 1"): the simulators write one plot whose sweep
// starts again for each value of the second source. It is made a plot per value here, labelled with
// it as the plots of a .step are ("[VG=2]"), so that everything takes each curve by itself: the
// traces, a zoom, the cursors, the .meas.

// The second source of a .dc: its name ("" without one, or in a form not read here) and values.
Dc_Outer :: struct {
	name:        string,
	start, step: f64,
}

// The second source of each .dc of the schematic, in their order. The names on the heap.
dc_outers :: proc(sch: ^Schematic, sim: ^Simulator_Def) -> []Dc_Outer {
	out := make([dynamic]Dc_Outer)
	for args in card_lines(sch, sim, ".dc") {
		f := strings.fields(args, context.temp_allocator)
		if len(f) > 0 && lower(f[0]) == "lin" do f = f[1:] // Xyce's
		o: Dc_Outer
		if len(f) >= 8 {
			start, ok1 := parse_eng(f[5])
			stop, ok2 := parse_eng(f[6])
			step, ok3 := parse_eng(f[7])
			if ok1 && ok2 && ok3 {
				if (stop - start) * step < 0 do step = -step
				o = {strings.clone(f[4]), start, step}
			}
		}
		append(&out, o)
	}
	return out[:]
}

dc_outers_free :: proc(d: []Dc_Outer) {
	for o in d do delete(o.name)
	delete(d)
}

// The plots of .dc's of two sources in out made a plot per value of the second. outers: the
// schematic's .dc's (none for a raw file by itself: the curves are numbered then).
plots_split_sweeps :: proc(out: ^[dynamic]Plot, outers: []Dc_Outer = nil) {
	raw_now()
	k := 0
	for i := 0; i < len(out); i += 1 {
		if plot_kind(&out[i]) != "dc" || out[i].npoints < 2 do continue
		o := outers[k] if k < len(outers) else Dc_Outer{}
		k += 1
		p := out[i]
		values := sweep_outer_first(&p)
		m := sweep_length(plot_scale(&p))
		if m == 0 || (values != nil || !p.src.binary) && !plot_load_all(&p) {
			out[i] = p
			continue
		}
		parts := make([dynamic]Plot, context.temp_allocator)
		for at := 0; at < p.npoints; at += m {
			q := plot_part(&p, at, min(m, p.npoints - at))
			q.part = len(parts) + 1
			label: string
			switch {
			case values != nil:
				label = fmt.tprintf("%s=%.12g", o.name if len(o.name) > 0 else p.vecs[1].name, values[at])
			case len(o.name) > 0: label = fmt.tprintf("%s=%.12g", o.name, o.start + f64(len(parts)) * o.step)
			case: label = fmt.tprintf("sweep=%d", len(parts) + 1)
			}
			plot_label(&q, label)
			append(&parts, q)
		}
		plot_free(&p)
		ordered_remove(out, i)
		inject_at(out, i, ..parts[:])
		i += len(parts) - 1
	}
}

// The points of one curve of a sweep that starts again and again: from its first value to the next
// time it has that value. 0 when it does not, or not every time after as many points.
@(private = "file")
sweep_length :: proc(x: []f64) -> int {
	if len(x) < 4 || x[1] == x[0] do return 0
	eps := 1e-9 * abs(x[1] - x[0])
	m := 0
	for i in 1 ..< len(x) {
		if abs(x[i] - x[0]) > eps {
			if m > 0 && i % m == 0 do return 0
			continue
		}
		if m == 0 do m = i
		if i % m != 0 do return 0
	}
	return m if m > 1 else 0
}

// VACASK writes the second source's values first, constant over each curve, then the sweep: the
// two are exchanged in p, as the others have them, and the second source's values given. nil for
// a plot not written so.
@(private = "file")
sweep_outer_first :: proc(p: ^Plot) -> []f64 {
	if len(p.vecs) < 3 do return nil
	x := plot_scale(p)
	m := 1
	for m < len(x) && x[m] == x[0] do m += 1
	if m < 2 || m >= len(x) do return nil
	for i in m ..< len(x) do if (x[i] == x[i - 1]) == (i % m == 0) do return nil
	if !plot_load_all(p) || sweep_length(p.vecs[1].re) != m do return nil
	slice.swap(p.vecs[:], 0, 1)
	return p.vecs[1].re
}

// The n points of p from `at` on, as a plot of their own: the vectors read are copied, the others
// stay in the (binary) raw file.
@(private = "file")
plot_part :: proc(p: ^Plot, at, n: int) -> Plot {
	q := p^
	q.title, q.name, q.file, q.load_err = strings.clone(p.title), strings.clone(p.name), strings.clone(p.file),
		strings.clone(p.load_err)
	q.npoints = n
	row := i64(len(p.vecs) * (16 if p.complex else 8))
	q.src.offset += i64(at) * row
	q.src.span = i64(n) * row
	q.vecs = make([dynamic]Vec, 0, len(p.vecs))
	for v in p.vecs {
		w := v
		w.name, w.unit = strings.clone(v.name), strings.clone(v.unit)
		if v.re != nil do w.re = slice.clone(v.re[at:at + n])
		if v.im != nil do w.im = slice.clone(v.im[at:at + n])
		append(&q.vecs, w)
	}
	return q
}

// The plots that plot k's analysis was made into: itself, or all the curves of its .dc of two sources.
plot_parts :: proc(plots: []Plot, k: int) -> []Plot {
	if plots[k].part == 0 do return plots[k:k + 1]
	a := k - plots[k].part + 1
	b := k + 1
	for b < len(plots) && plots[b].part > 1 do b += 1
	return plots[a:b]
}
