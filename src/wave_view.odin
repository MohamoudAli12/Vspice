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
import "core:math"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"

// The waveform viewer: panes of traces, cursors, markers, zoom.

Trace :: struct {
	expr:   string,
	color:  int,
	// evaluated (owned)
	y:      []f64, // real value, or magnitude (dB) for AC
	ph:     []f64, // phase (degrees) for AC, else nil
	unit:   string,
	err:    string,
	hidden: bool,
	runs:   [dynamic]Run_Curve, // the trace in the other runs of a .step (Monte Carlo …), drawn under it
	varies: bool, // its runs differ (V(in) of a fixed source is the same in every run)
	label:  string, // the value of the run it shows, "R=1k", when it has runs (owned)
	plot:   int, // that run's plot
	y_cap:  int, // the values y's block has room for (a run being followed: y grows, series_resize)
	mm, mm_ph: Minmax, // y and ph summed up, for drawing (minmax.odin)
}

// A trace in one run of a .step (owned).
Run_Curve :: struct {
	x, y, ph: []f64,
	label:    string, // the run's value, "R=2.2k"
	plot:     int, // the run's plot (the runs in the legend in the order of the values)
	mm, mm_ph: Minmax,
}

Pane :: struct {
	traces: [dynamic]Trace,
	auto_y: bool,
	y0, y1: f64,
	r0, r1: f64, // the right axis, for a second unit (see pane_axes)
	p0, p1: f64, // phase axis
	log_y:  bool, // the left axis logarithmic
	y_fixed: bool, // the left axis's range set in the Axes dialog: an automatic fit keeps it
	y_step: f64, // the left axis's tick spacing (0: automatic)
	rect:   Rect, // plot area of the last frame
	fft:    ^Fft_Pane, // a spectrum pane: the FFT of its traces, on a frequency axis of its own
}

// A spectrum pane. Its traces are time-domain expressions; the pane shows their amplitude
// spectra over the window [t0, t1] (0, 0: the whole run).
Fft_Pane :: struct {
	ax:     X_Axis, // the frequency axis (swapped into the Wave_View while the pane is in use)
	t0, t1: f64,
	window: int, // index into FFT_WINDOWS
	db:     bool, // amplitude in dB (re 1 V / 1 A) instead of linear
	df:     f64, // of the last evaluation
	n:      int,
	w0, w1: f64, // the window actually used
}

// The x axis of a pane. The Wave_View holds the time / frequency / sweep axis shared by
// the ordinary panes; a spectrum pane has its own, and wave_axis_swap exchanges the two
// while that pane is drawn or used, so every axis helper works on either.
X_Axis :: struct {
	x:       []f64, // owned copy of the plot's scale
	x_name:  string,
	x_unit:  string,
	complex: bool,
	log_x:   bool,
	x_scale: u8, // the user's choice: 0 automatic (log for a wide AC sweep), 1 linear, 2 log
	x_step:  f64, // tick spacing of a linear x axis (0: automatic)
	auto_x:  bool,
	x0, x1:  f64,
	history: [dynamic][6]f64, // x0 x1 + y and right-axis range of the active pane
	drag_x0: f64,
	drag_x1: f64,
}

// A cursor, a marker and the selection are on a run of their trace (trace_run): 0 the run the
// trace shows, k ≥ 1 its other run t.runs[k-1] (a .step's vgs=4).
Cursor :: struct {
	on:    bool,
	x:     f64,
	pane:  int,
	trace: int,
	run:   int,
}

Marker :: struct {
	pane, trace: int,
	run:         int,
	x:           f64,
}

Wave_Sel :: struct {
	pane, trace: int,
	run:         int,
}

SEL_NONE :: Wave_Sel{-1, -1, 0}

Wave_Drag :: enum u8 {None, Zoom, Pan, Cursor1, Cursor2}

// The tables of the viewer: the .meas results, and the one-point results (operating point, integrated noise).
TABLE_NONE :: 0
TABLE_MEAS :: 1
TABLE_VALUES :: 2

Wave_View :: struct {
	panes:      [dynamic]Pane,
	active:     int,
	chosen:     bool, // the active pane picked by the user (a click, + Pane): new traces go into it as they are
	plot_idx:   int,
	plot_kind:  string,
	// a run being followed (app.odin: run_live): grown says its plot only has more points, so
	// wave_eval adds them to x and the traces instead of evaluating everything again
	grown:      bool,
	x_plot:     int, // the plot x is of (-1: none yet)
	x_cap:      int, // the values x's block has room for (series_resize)
	table:      int, // a table shown instead of the plots: TABLE_NONE, TABLE_MEAS or TABLE_VALUES
	using axis: X_Axis,
	swapped:    int, // pane whose axis is in `axis` (-1: the shared one)
	cursors:    [2]Cursor,
	markers:    [dynamic]Marker,
	sel:        Wave_Sel,
	dirty:      bool,
	next_color: int,
	hover:      Wave_Sel, // the run under the mouse (pane -1: none), drawn thick
	run_hidden: [dynamic]string, // the .step runs not shown, by their value ("vgs=4"; owned)
	drag:       Wave_Drag,
	drag_start: [2]f32,
	drag_pane:  int,
	drag_y0:    f64,
	drag_y1:    f64,
	// the cursor readout box: moved and resized by the user (cbox_set), else in its corner
	cbox_set:   bool,
	cbox_pos:   [2]f32, // top-left, from the top-left of the plots
	cbox_w:     f32,
	cbox_drag:  u8, // 1 moving, 2 resizing
	cbox_grab:  [2]f32,
}

wave_init :: proc(w: ^Wave_View) {
	w.panes = make([dynamic]Pane)
	append(&w.panes, Pane{auto_y = true})
	w.auto_x = true
	w.sel = SEL_NONE
	w.hover = SEL_NONE
	w.plot_idx = -1
	w.x_plot = -1
	w.swapped = -1
}

// Puts pane pi's own axis into w (a spectrum pane), or back again: call it in pairs.
// Ordinary panes and invalid indices do nothing.
wave_axis_swap :: proc(w: ^Wave_View, pi: int) {
	if pi < 0 || pi >= len(w.panes) || w.panes[pi].fft == nil do return
	f := w.panes[pi].fft
	w.axis, f.ax = f.ax, w.axis
	w.swapped = pi if w.swapped != pi else -1
}

axis_free :: proc(a: ^X_Axis) {
	delete(a.x); delete(a.x_name); delete(a.x_unit); delete(a.history)
	a^ = {}
}

pane_free :: proc(p: ^Pane) {
	for &t in p.traces {trace_free_data(&t); delete(t.expr)}
	delete(p.traces)
	if p.fft != nil {
		axis_free(&p.fft.ax)
		free(p.fft)
	}
	p^ = {}
}

pane_is_fft :: proc(w: ^Wave_View, pi: int) -> bool {
	return pi >= 0 && pi < len(w.panes) && w.panes[pi].fft != nil
}

// FFT is offered for traces of a transient analysis in an ordinary pane.
wave_can_fft :: proc(w: ^Wave_View, pane: int) -> bool {
	return w.plot_kind == "tran" && !w.complex && pane >= 0 && pane < len(w.panes) && w.panes[pane].fft == nil
}

// A spectrum pane with the settings of settings.edn (:waveform :fft-…).
fft_pane_new :: proc() -> ^Fft_Pane {
	f := new(Fft_Pane)
	f.window = S.w_fft_window
	f.db = S.w_fft_db
	f.ax.log_x = S.w_fft_log
	f.ax.auto_x = true
	return f
}

// Adds a spectrum pane with the FFT of expr, over the time window shown now (the whole run
// when the view shows all of it, or with :fft-range :all).
wave_add_fft :: proc(w: ^Wave_View, expr: string) {
	f := fft_pane_new()
	if !S.w_fft_all && !w.auto_x && len(w.x) > 1 {
		lo, hi := w.x[0], w.x[len(w.x) - 1]
		if w.x0 > lo + (hi - lo) * 1e-9 || w.x1 < hi - (hi - lo) * 1e-9 do f.t0, f.t1 = w.x0, w.x1
	}
	append(&w.panes, Pane{auto_y = true, fft = f})
	pi := len(w.panes) - 1
	append(&w.panes[pi].traces, Trace{expr = strings.clone(expr), color = w.next_color})
	w.next_color += 1
	w.active = pi
	w.sel = {pi, 0, 0}
	w.dirty = true
}

trace_free_data :: proc(t: ^Trace) {
	delete(t.y); delete(t.ph); delete(t.unit); delete(t.err)
	t.y, t.ph, t.unit, t.err = nil, nil, "", ""
	t.y_cap = 0
	minmax_free(&t.mm)
	minmax_free(&t.mm_ph)
	for &c in t.runs {
		delete(c.x); delete(c.y); delete(c.ph); delete(c.label)
		minmax_free(&c.mm)
		minmax_free(&c.mm_ph)
	}
	delete(t.runs)
	delete(t.label)
	t.runs, t.label = nil, ""
	t.varies = false
}

// The plots of the other runs of a .step with the analysis of plot idx (a .step run names its
// plots "<analysis> [<value>]").
step_family :: proc(r: ^Run, idx: int) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	if r.fra.on || idx < 0 || idx >= len(r.plots) do return out[:]
	name := r.plots[idx].name
	i := strings.index(name, " [")
	if i < 0 do return out[:]
	for &p, k in r.plots {
		if k != idx && strings.has_prefix(p.name, name[:i + 2]) && plot_listed(&p) do append(&out, k)
	}
	return out[:]
}

// A trace of expr added to pane p of w (one being made), in w's next color.
pane_add_trace :: proc(w: ^Wave_View, p: ^Pane, expr: string) {
	append(&p.traces, Trace{expr = strings.clone(expr), color = w.next_color})
	w.next_color += 1
}

wave_clear_panes :: proc(w: ^Wave_View) {
	for &p in w.panes do pane_free(&p)
	clear(&w.panes)
	clear(&w.markers)
	w.cursors = {}
	w.sel = SEL_NONE
}

wave_free :: proc(w: ^Wave_View) {
	wave_clear_panes(w)
	delete(w.panes)
	axis_free(&w.axis)
	delete(w.plot_kind)
	delete(w.markers)
	wave_runs_show_all(w)
	delete(w.run_hidden)
}

wave_mark_dirty :: proc(w: ^Wave_View) {w.dirty = true}

wave_trace_count :: proc(w: ^Wave_View) -> int {
	n := 0
	for p in w.panes do n += len(p.traces)
	return n
}

wave_clear :: proc(w: ^Wave_View) {
	wave_clear_panes(w)
	append(&w.panes, Pane{auto_y = true})
	w.active = 0
	w.chosen = false
	w.next_color = 0
}

wave_select_none :: proc(w: ^Wave_View) {w.sel = SEL_NONE}

is_current_expr :: proc(e: string) -> bool {
	u := strings.trim_left(upper(e), "-+ ")
	return strings.has_prefix(u, "I")
}

wave_add_trace :: proc(w: ^Wave_View, expr: string, new_pane: bool) {
	if len(w.panes) == 0 do append(&w.panes, Pane{auto_y = true})
	w.active = clamp(w.active, 0, len(w.panes) - 1)
	pi := w.active
	if w.panes[pi].fft != nil {
		// probes go to the time-domain panes; the last one, or a new one
		pi = -1
		for p, i in w.panes do if p.fft == nil do pi = i
		if pi < 0 {
			append(&w.panes, Pane{auto_y = true})
			pi = len(w.panes) - 1
		}
	}
	empty := len(w.panes[pi].traces) == 0
	// a pane the user picked, or an empty one, takes the trace: the grouping below is
	// only for probes with no pane picked
	keep := empty || (w.chosen && pi == w.active)
	switch {
	case new_pane && !empty:
		append(&w.panes, Pane{auto_y = true})
		pi = len(w.panes) - 1
	case keep:
	case S.w_new_pane_for == "each-trace":
		append(&w.panes, Pane{auto_y = true})
		pi = len(w.panes) - 1
	case S.w_new_pane_for == "voltages-and-currents":
		cur := is_current_expr(expr)
		found := -1
		for p, i in w.panes {
			if p.fft == nil && len(p.traces) > 0 && is_current_expr(p.traces[0].expr) == cur do found = i
		}
		if found >= 0 do pi = found
		else {
			found = -1
			for p, i in w.panes do if p.fft == nil && len(p.traces) == 0 do found = i
			if found < 0 {
				append(&w.panes, Pane{auto_y = true})
				found = len(w.panes) - 1
			}
			pi = found
		}
	}
	p := &w.panes[pi]
	for t, i in p.traces do if strings.equal_fold(t.expr, expr) {
		w.sel = {pi, i, 0}
		return
	}
	append(&p.traces, Trace{expr = strings.clone(expr), color = w.next_color})
	w.next_color += 1
	p.auto_y = true
	w.active = pi
	w.sel = {pi, len(p.traces) - 1, 0}
	w.dirty = true
}

wave_add_pane :: proc(w: ^Wave_View) {
	append(&w.panes, Pane{auto_y = true})
	w.active = len(w.panes) - 1
	w.chosen = true
}

wave_delete_selected :: proc(w: ^Wave_View) {
	s := w.sel
	if s.pane < 0 || s.pane >= len(w.panes) || s.trace < 0 || s.trace >= len(w.panes[s.pane].traces) do return
	p := &w.panes[s.pane]
	t := &p.traces[s.trace]
	trace_free_data(t)
	delete(t.expr)
	ordered_remove(&p.traces, s.trace)
	// markers and cursors on it
	for i := len(w.markers) - 1; i >= 0; i -= 1 {
		m := &w.markers[i]
		if m.pane == s.pane && m.trace == s.trace do ordered_remove(&w.markers, i)
		else if m.pane == s.pane && m.trace > s.trace do m.trace -= 1
	}
	for &c in w.cursors do if c.pane == s.pane {
		if c.trace == s.trace do c.trace = -1
		else if c.trace > s.trace do c.trace -= 1
	}
	if len(p.traces) == 0 && (len(w.panes) > 1 || p.fft != nil) {
		wave_delete_pane(w, s.pane)
		return
	}
	w.active = s.pane
	p.auto_y = true
	w.sel = SEL_NONE
}

// Pane pi and its traces, markers and cursors taken away (the last pane: an empty one in its place).
wave_delete_pane :: proc(w: ^Wave_View, pi: int) {
	if pi < 0 || pi >= len(w.panes) do return
	pane_free(&w.panes[pi])
	ordered_remove(&w.panes, pi)
	if len(w.panes) == 0 do append(&w.panes, Pane{auto_y = true})
	for i := len(w.markers) - 1; i >= 0; i -= 1 {
		if w.markers[i].pane == pi do ordered_remove(&w.markers, i)
		else if w.markers[i].pane > pi do w.markers[i].pane -= 1
	}
	for &c in w.cursors {
		if c.pane == pi {c.pane = 0; c.trace = -1} else if c.pane > pi do c.pane -= 1
	}
	p2 := clamp(pi, 0, len(w.panes) - 1)
	w.active = p2
	w.panes[p2].auto_y = true
	w.sel = SEL_NONE
	w.dirty = true
}

// Pane pi's traces each in a pane of its own, after it (its first trace stays): a .step trace's
// family of curves per pane, named at their ends. Markers, cursors and the selection go with them.
wave_split_pane :: proc(w: ^Wave_View, pi: int) {
	if pi < 0 || pi >= len(w.panes) || w.panes[pi].fft != nil do return
	n := len(w.panes[pi].traces)
	if n < 2 do return
	moved := w.panes[pi].traces[1:]
	for k in 0 ..< len(moved) {
		q := Pane{auto_y = true, log_y = w.panes[pi].log_y}
		append(&q.traces, moved[k])
		inject_at(&w.panes, pi + 1 + k, q)
	}
	resize(&w.panes[pi].traces, 1)
	w.panes[pi].auto_y = true
	// where pane pi's trace ti, or a later pane, is now
	to :: proc(pane, trace, pi, n: int) -> (int, int) {
		if pane > pi do return pane + n - 1, trace
		if pane == pi && trace >= 1 do return pi + trace, 0
		return pane, trace
	}
	for &m in w.markers do m.pane, m.trace = to(m.pane, m.trace, pi, n)
	for &c in w.cursors do c.pane, c.trace = to(c.pane, c.trace, pi, n)
	w.sel.pane, w.sel.trace = to(w.sel.pane, w.sel.trace, pi, n)
	if w.active > pi do w.active += n - 1
	w.dirty = true
}

// Whether pane pi can be split by trace (wave_split_pane): a plot pane with two or more traces,
// .step families or not.
wave_pane_splittable :: proc(w: ^Wave_View, pi: int) -> bool {
	return pi >= 0 && pi < len(w.panes) && w.panes[pi].fft == nil && len(w.panes[pi].traces) >= 2
}

// Delete pane pi of the shown waveforms, asked first when it has traces.
wave_request_delete_pane :: proc(pi: int) {
	@(static) pane: int
	w := &doc_circuit(doc()).wave
	if pi < 0 || pi >= len(w.panes) do return
	n := len(w.panes[pi].traces)
	if n == 0 {
		wave_delete_pane(w, pi)
		return
	}
	pane = pi
	confirm(
		"Delete the pane", fmt.tprintf("Delete pane %d and its %d trace%s?", pi + 1, n, "" if n == 1 else "s"),
		"Delete", proc() {wave_delete_pane(&doc_circuit(doc()).wave, pane)},
	)
}

wave_fit :: proc(w: ^Wave_View) {
	wave_push_history(w)
	w.auto_x = true
	for &p in w.panes {
		p.auto_y = true
		p.y_fixed = false // everything, also over a range set in the Axes dialog
		if p.fft != nil do p.fft.ax.auto_x = true
	}
}

wave_push_history :: proc(w: ^Wave_View) {
	y0, y1, r0, r1: f64
	if w.active >= 0 && w.active < len(w.panes) {
		p := &w.panes[w.active]
		y0, y1, r0, r1 = p.y0, p.y1, p.r0, p.r1
	}
	append(&w.history, [6]f64{w.x0, w.x1, y0, y1, r0, r1})
	if len(w.history) > 50 do ordered_remove(&w.history, 0)
}

wave_zoom_back :: proc(w: ^Wave_View) {
	if w.swapped < 0 && pane_is_fft(w, w.active) {
		a := w.active
		wave_axis_swap(w, a)
		defer wave_axis_swap(w, a)
		wave_zoom_back(w)
		return
	}
	if len(w.history) == 0 {
		wave_fit(w)
		clear(&w.history)
		return
	}
	h := pop(&w.history)
	w.x0, w.x1 = h[0], h[1]
	// (a zoom from before the axis was made logarithmic; one with nothing above 0: all of it)
	if w.log_x && w.x0 <= 0 do w.x0 = x_log_start(w, w.x1)
	w.auto_x = w.log_x && w.x1 <= 0
	if w.active >= 0 && w.active < len(w.panes) {
		p := &w.panes[w.active]
		p.y0, p.y1, p.r0, p.r1 = h[2], h[3], h[4], h[5]
		p.auto_y = false
	}
}

// Zooms the x axis by f about its centre (f > 1 zooms out).
wave_zoom :: proc(w: ^Wave_View, f: f64) {
	if w.swapped < 0 && pane_is_fft(w, w.active) {
		a := w.active
		wave_axis_swap(w, a)
		defer wave_axis_swap(w, a)
		wave_zoom(w, f)
		return
	}
	if len(w.x) == 0 do return
	wave_push_history(w)
	a, b := xv(w, w.x0), xv(w, w.x1)
	c := (a + b) / 2
	h := (b - a) / 2 * f
	w.x0, w.x1 = xi(w, c - h), xi(w, c + h)
	w.auto_x = false
}

// x to the drawing scale (log for AC)
xv :: proc(w: ^Wave_View, x: f64) -> f64 {
	if w.log_x do return math.log10(max(x, 1e-300))
	return x
}
xi :: proc(w: ^Wave_View, v: f64) -> f64 {
	if w.log_x do return math.pow(10, v)
	return v
}

wave_toggle_cursor :: proc(w: ^Wave_View, k: int) {
	c := &w.cursors[k]
	if c.on {
		c.on = false
		return
	}
	c.on = true
	c.pane = w.sel.pane if w.sel.pane >= 0 else w.active
	c.trace = w.sel.trace if w.sel.pane >= 0 else
		(0 if c.pane < len(w.panes) && len(w.panes[c.pane].traces) > 0 else -1)
	c.run = w.sel.run if w.sel.pane >= 0 else 0
	c.x = math.nan_f64() // placed when the axis is known
}

wave_mouse_x: f64
wave_mouse_pane := -1

wave_add_marker_at_mouse :: proc(w: ^Wave_View) {
	if wave_mouse_pane < 0 || wave_mouse_pane >= len(w.panes) do return
	if len(w.panes[wave_mouse_pane].traces) == 0 do return
	tr, run := wave_run_at_mouse(w, wave_mouse_pane)
	wave_place(w, 0, wave_mouse_pane, tr, run, wave_mouse_x)
}

// The plots the viewer lists, by index into r.plots. With :step-runs :together, of a .step run's
// plots of one analysis only the first, which shows every run.
wave_listed_plots :: proc(r: ^Run) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	outer: for &p, i in r.plots {
		if !plot_listed(&p) do continue
		if S.w_step_runs == .Together do for o in out do if slice.contains(step_family(r, o), i) do continue outer
		append(&out, i)
	}
	return out[:]
}

// Tab: the next analysis, then the measurement table (when the run has results), then the first again.
wave_next_plot :: proc(w: ^Wave_View, r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) {
	// the cycle: the plots (their index), then the tables (-1, -2)
	cycle := make([dynamic]int, context.temp_allocator)
	for pi in wave_listed_plots(r) do append(&cycle, pi)
	if len(r.meas_rows) > 0 do append(&cycle, -1)
	if len(wave_value_rows(r)) > 0 do append(&cycle, -2)
	if len(cycle) < 2 do return
	cur := w.plot_idx
	if w.table == TABLE_MEAS do cur = -1
	if w.table == TABLE_VALUES do cur = -2
	next := 0
	for c, k in cycle do if c == cur do next = (k + 1) % len(cycle)
	if cycle[next] < 0 {
		w.table = TABLE_MEAS if cycle[next] == -1 else TABLE_VALUES
		return
	}
	w.table = TABLE_NONE
	w.plot_idx = cycle[next]
	set_str(&w.plot_kind, plot_kind(&r.plots[w.plot_idx]))
	w.dirty = true
	w.auto_x = true
	for &p in w.panes do p.auto_y = true
	wave_refit_plot_traces(w, r, sch, sim)
}

// The .plot traces that the current analysis can show: the others are left out (no error
// lines), and they appear when their analysis is shown (Tab).
@(private = "file")
wave_plot_trace_ok :: proc(w: ^Wave_View, r: ^Run, sch: ^Schematic, sim: ^Simulator_Def, e: string) -> bool {
	if w.plot_idx < 0 || w.plot_idx >= len(r.plots) do return false
	return len(plot_expr_error(e, &r.plots[w.plot_idx], sch, sim, r.base)) == 0
}

@(private = "file")
wave_refit_plot_traces :: proc(w: ^Wave_View, r: ^Run, sch: ^Schematic, sim: ^Simulator_Def) {
	for &p in w.panes {
		if p.fft != nil do continue
		for i := len(p.traces) - 1; i >= 0; i -= 1 {
			if !wave_is_plot_trace(r, p.traces[i].expr) || wave_plot_trace_ok(w, r, sch, sim, p.traces[i].expr) {
				continue
			}
			trace_free_data(&p.traces[i])
			delete(p.traces[i].expr)
			ordered_remove(&p.traces, i)
			w.sel = SEL_NONE
		}
	}
	for e in r.plot_traces {
		if !wave_plot_trace_ok(w, r, sch, sim, e) || wave_trace_shown(w, e) do continue
		wave_add_trace(w, e, false)
	}
}

@(private = "file")
wave_is_plot_trace :: proc(r: ^Run, expr: string) -> bool {
	for e in r.plot_traces do if e == expr do return true
	return false
}

// Where the trace of expr is (not in a spectrum pane): {-1, -1} if it is not shown.
wave_find_trace :: proc(w: ^Wave_View, expr: string) -> Wave_Sel {
	for &p, pi in w.panes {
		if p.fft == nil do for t, ti in p.traces do if strings.equal_fold(t.expr, expr) do return {pi, ti, 0}
	}
	return SEL_NONE
}

@(private = "file")
wave_trace_shown :: proc(w: ^Wave_View, expr: string) -> bool {return wave_find_trace(w, expr).pane >= 0}

// The plot of r to show in w: the same kind of analysis as before, else the first that is not
// an operating point (-1: none).
wave_plot_of_kind :: proc(w: ^Wave_View, r: ^Run) -> int {
	idx := -1
	if len(w.plot_kind) > 0 {
		for &p, i in r.plots do if plot_kind(&p) == w.plot_kind && plot_listed(&p) && idx < 0 do idx = i
	}
	if idx < 0 do for &p, i in r.plots do if plot_kind(&p) != "op" && plot_listed(&p) && idx < 0 do idx = i
	if idx < 0 && len(r.plots) > 0 do idx = 0
	return idx
}

// A run finished, or its first plots were written (run_live): show its results. shown: the run's
// plots were shown while it ran (its traces, probed meanwhile, stay).
// plot_traces: the traces of the .plot directives added (the shown tab's view; the others:
// none, they are the user's own)
wave_new_run :: proc(
	w: ^Wave_View, r: ^Run, sch: ^Schematic, sim: ^Simulator_Def, shown := false, plot_traces := true,
) {
	w.table = wave_own_table(r)
	if !S.w_keep_traces && !shown do wave_clear(w)
	idx := wave_plot_of_kind(w, r)
	// .plot directives: the analysis they can be shown in
	if plot_traces do idx = plot_pick(r, sch, sim, idx)
	kind_changed := idx >= 0 && plot_kind(&r.plots[idx]) != w.plot_kind
	w.plot_idx = idx
	if idx >= 0 do set_str(&w.plot_kind, plot_kind(&r.plots[idx]))
	w.dirty = true
	if kind_changed || (w.auto_x && !shown) {
		w.auto_x = true
		clear(&w.history)
	}
	// (a zoom made while it ran stays)
	if !shown do for &p in w.panes {
		p.auto_y = true
		if p.fft != nil do p.fft.ax.auto_x = true
	}
	if plot_traces do wave_refit_plot_traces(w, r, sch, sim)
}

// Re-evaluates every trace against the current plot. A plot that only has more points (a run
// being followed, w.grown): its new points added to x, and to each trace that can be (tail_eval).
wave_eval :: proc(w: ^Wave_View, d: ^Doc) {
	w.dirty = false
	grown := w.grown
	w.grown = false
	r := &d.run
	if w.plot_idx < 0 || w.plot_idx >= len(r.plots) do return
	plot := &r.plots[w.plot_idx]
	if len(plot.vecs) == 0 do return
	sim := doc_sim(d)
	// the values of the vectors the traces show, and of the sweep: one pass over the raw file
	// (the run's other vectors stay unread)
	exprs := make([dynamic]string, context.temp_allocator)
	for &p in w.panes do for t in p.traces do append(&exprs, t.expr)
	others := step_family(r, w.plot_idx) if S.w_step_runs == .Together else nil
	plot_load_for(plot, exprs[:], &d.sch, sim, r.base)
	for k in others do plot_load_for(&r.plots[k], exprs[:], &d.sch, sim, r.base)
	sc := plot.vecs[0]
	xs := plot_scale(plot)
	n_old := len(w.x)
	// the same plot, longer: its points so far are those x has
	tail := grown && w.x_plot == w.plot_idx && !plot.complex && len(others) == 0 && n_old > TAIL_OVERLAP &&
		len(xs) >= n_old && xs[n_old - 1] == w.x[n_old - 1]
	if tail {
		series_resize(&w.x, &w.x_cap, len(xs), n_old)
		copy(w.x[n_old:], xs[n_old:])
	} else {
		delete(w.x)
		w.x = make([]f64, len(xs))
		w.x_cap = len(xs)
		copy(w.x, xs)
	}
	w.x_plot = w.plot_idx
	set_str(&w.x_name, sc.name)
	set_str(&w.x_unit, sc.unit)
	w.complex = plot.complex
	w.log_x = false
	if plot.complex && len(w.x) > 2 && w.x[0] > 0 {
		// AC: log x when the points are spread logarithmically
		ra := w.x[len(w.x) - 1] / w.x[0]
		if ra > 20 do w.log_x = true
	}
	// the user's choice of scale (log needs x values above 0)
	switch w.x_scale {
	case 1: w.log_x = false
	case 2: if len(w.x) > 0 && w.x[len(w.x) - 1] > 0 do w.log_x = true
	}
	for &p in w.panes {
		if p.fft != nil do fft_eval(w, &p, plot, d, sim)
	}
	for &p in w.panes do if p.fft == nil do for &t in p.traces {
		if tail && len(t.y) == n_old && t.ph == nil && len(t.err) == 0 &&
				tail_eval(&t, plot, n_old, &d.sch, sim, r.base) {
			continue
		}
		trace_free_data(&t)
		res := expr_eval(t.expr, plot, &d.sch, sim, r.base)
		if len(res.err) > 0 {
			t.err = strings.clone(trace_error_text(r, w.plot_idx, t.expr, res.err, &d.sch, sim))
			delete(res.err)
			delete(res.unit)
			continue
		}
		t.y, t.ph, t.unit = trace_values(res)
		t.y_cap = len(t.y)
		if len(others) > 0 do t.label, t.plot = strings.clone(plot_step_label(plot)), w.plot_idx
		for k in others {
			rk := expr_eval(t.expr, &r.plots[k], &d.sch, sim, r.base)
			if len(rk.err) > 0 {
				delete(rk.err); delete(rk.unit); delete(rk.re); delete(rk.im)
				continue
			}
			y, ph, u := trace_values(rk)
			delete(u)
			xk := plot_scale(&r.plots[k])
			x := make([]f64, len(xk))
			copy(x, xk)
			append(&t.runs, Run_Curve{
				x = x, y = y, ph = ph, label = strings.clone(plot_step_label(&r.plots[k])), plot = k,
			})
			if !t.varies do t.varies = curves_differ(plot_scale(plot), t.y, x, y)
		}
	}
}

// How deep d() may be nested for tail_eval to be exact. d() of a point needs its neighbours on
// both sides: at the run's last points it had only those before them (its values there change
// as points come), and the first points evaluated again have only those after them. So the last
// TAIL_OVERLAP values are evaluated again, from TAIL_OVERLAP points before them.
TAIL_OVERLAP :: 4

// The values of a real trace at the points plot has beyond its first n_old (those t.y has),
// added to t.y, its last TAIL_OVERLAP made again: its expression evaluated over those points
// only, from 2·TAIL_OVERLAP before them. False, nothing changed, when it cannot be: int() (its
// value at a point is a sum over every point before it), or a vector it reads that does not have
// all the plot's points.
tail_eval :: proc(t: ^Trace, plot: ^Plot, n_old: int, sch: ^Schematic, sim: ^Simulator_Def, base: Sch_Base) -> bool {
	if expr_calls(t.expr, "int") do return false
	n := len(plot_scale(plot))
	from := n_old - 2 * TAIL_OVERLAP
	if from < 0 do return false
	used := make([dynamic]int, context.temp_allocator)
	append(&used, 0)
	if len(expr_vectors(t.expr, plot, sch, sim, base, &used)) > 0 do return false
	for k in used do if len(plot.vecs[k].re) < n do return false
	// the plot from point `from` on: its vectors' values from there (those it reads have them),
	// none of them to be read from the file (pending: the file is still being written)
	part := plot^
	part.vecs = make([dynamic]Vec, len(plot.vecs), context.temp_allocator)
	for v, k in plot.vecs {
		part.vecs[k] = v
		part.vecs[k].re = v.re[from:n] if len(v.re) >= n else nil
		part.vecs[k].im = nil
		part.vecs[k].pending = false
	}
	part.npoints, part.partial, part.avail, part.live = n - from, false, 0, nil
	res := expr_eval(t.expr, &part, sch, sim, base)
	defer {
		delete(res.re); delete(res.im); delete(res.unit); delete(res.err)
	}
	if len(res.err) > 0 || res.im != nil || len(res.re) != n - from do return false
	series_resize(&t.y, &t.y_cap, n, n_old)
	copy(t.y[n_old - TAIL_OVERLAP:], res.re[TAIL_OVERLAP:])
	minmax_changed(&t.mm, n_old - TAIL_OVERLAP)
	return true
}

// Whether curve 1 leaves curve 0 anywhere (by more than a millionth of curve 0's span), at up to
// 200 of its points; the x points of the two may differ (the time steps of two transient runs).
curves_differ :: proc(x0, y0, x1, y1: []f64) -> bool {
	if len(y0) == 0 || len(y1) == 0 do return len(y0) != len(y1)
	lo, hi := y0[0], y0[0]
	for v in y0 do lo, hi = min(lo, v), max(hi, v)
	tol := max((hi - lo) * 1e-6, abs(hi) * 1e-9, 1e-30)
	n := min(len(x1), len(y1))
	step := max(n / 200, 1)
	for i := 0; i < n; i += step do if abs(interp(x0, y0, x1[i]) - y1[i]) > tol do return true
	return false
}

// What a trace shows of an expression's values (taking them over): real ones as they are,
// complex ones as set in :ac-display (dB and the phase for a Bode plot …).
@(private = "file")
trace_values :: proc(res: Eval_Result) -> (y, ph: []f64, unit: string) {
	unit = res.unit
	if res.im == nil do return res.re, nil, unit
	n := len(res.re)
	y = make([]f64, n)
	mode := S.w_ac_display
	if ac_bode() || mode == "phase" do ph = make([]f64, n)
	prev := 0.0
	for i in 0 ..< n {
		re, im := res.re[i], res.im[i]
		mag := abs_c(re, im)
		switch mode {
		case "magnitude": y[i] = mag
		case "real-imag": y[i] = re
		case: y[i] = 20 * math.log10(mag) if mag > 0 else math.nan_f64()
		}
		if ph != nil {
			p := phase_deg(re, im)
			if S.w_phase_unwrap && i > 0 {
				for p - prev > 180 do p -= 360
				for p - prev < -180 do p += 360
			}
			ph[i] = p
			prev = p
		}
	}
	if mode == "phase" {
		delete(y)
		y, ph = ph, nil
		set_str(&unit, "°")
	} else if mode != "magnitude" && mode != "real-imag" {
		set_str(&unit, "dB")
	}
	delete(res.re); delete(res.im)
	return
}

// Spectra of a spectrum pane's traces: each expression is evaluated in the time domain,
// then transformed over the pane's window. All traces share the window, so they share
// the frequency grid as well.
@(private = "file")
fft_eval :: proc(w: ^Wave_View, p: ^Pane, plot: ^Plot, d: ^Doc, sim: ^Simulator_Def) {
	f := p.fft
	delete(f.ax.x)
	f.ax.x = nil
	set_str(&f.ax.x_name, "frequency")
	set_str(&f.ax.x_unit, "Hz")
	f.ax.complex = false
	f.df, f.n = 0, 0
	t := w.x
	ok_plot := plot_kind(plot) == "tran" && !plot.complex && len(t) >= 4
	t0, t1 := f.t0, f.t1
	if ok_plot {
		lo, hi := t[0], t[len(t) - 1]
		// the stored window, if it still lies inside this run; else the whole run
		if t1 <= t0 || t0 < lo - (hi - lo) * 1e-9 || t1 > hi + (hi - lo) * 1e-9 do t0, t1 = lo, hi
	}
	f.w0, f.w1 = t0, t1
	for &tr in p.traces {
		trace_free_data(&tr)
		if !ok_plot {
			tr.err = strings.clone("FFT needs a transient analysis")
			continue
		}
		res := expr_eval(tr.expr, plot, &d.sch, sim, d.run.base)
		if len(res.err) > 0 {
			tr.err = res.err
			delete(res.unit)
			continue
		}
		defer {delete(res.re); delete(res.im); delete(res.unit)}
		sp, ok := spectrum_of(t, res.re, t0, t1, f.window, S.w_fft_max_points)
		if !ok {
			tr.err = strings.clone("too few points for an FFT")
			continue
		}
		if f.ax.x == nil {
			f.ax.x = sp.f
			f.df, f.n = sp.df, sp.n
		} else {
			delete(sp.f)
		}
		tr.y = sp.amp
		if f.db {
			for &a in tr.y do a = 20 * math.log10(a) if a > 0 else math.nan_f64()
			tr.unit = strings.concatenate({"dB", res.unit})
		} else {
			tr.unit = strings.clone(res.unit)
		}
	}
}

// ---------------------------------------------------------------------------
// Axes

nice_step :: proc(span: f64, n: int) -> f64 {
	if span <= 0 do return 1
	raw := span / f64(max(n, 1))
	e := math.floor(math.log10(raw))
	b := math.pow(10, e)
	f := raw / b
	s := 10.0
	if f <= 1 do s = 1
	else if f <= 2 do s = 2
	else if f <= 2.5 do s = 2.5
	else if f <= 5 do s = 5
	return s * b
}

// The range of ys over x0 … x1 (and the points just outside it, so that lines leaving it count);
// mm: ys summed up (minmax.odin), used when xs is sorted.
data_range :: proc(xs, ys: []f64, mm: ^Minmax, x0, x1: f64) -> (lo, hi: f64, ok: bool) {
	n := min(len(xs), len(ys))
	if mm != nil && n > 1 && x_sorted(mm, xs[:n]) {
		minmax_extend(mm, ys)
		i0, i1 := view_range(xs[:n], x0, x1)
		return minmax_range(mm, ys, i0, i1 + 1)
	}
	lo, hi = math.INF_F64, -math.INF_F64
	for i in 0 ..< n {
		if xs[i] < x0 || xs[i] > x1 {
			// keep the neighbours of the window so lines leaving it count
			in_next := i + 1 < n && xs[i + 1] >= x0 && xs[i] < x0
			in_prev := i > 0 && xs[i - 1] <= x1 && xs[i] > x1
			if !in_next && !in_prev do continue
		}
		y := ys[i]
		if math.is_nan(y) || math.is_inf(y) do continue
		lo = min(lo, y)
		hi = max(hi, y)
	}
	return lo, hi, lo <= hi
}

pad_range :: proc(lo, hi: f64) -> (f64, f64) {
	a, b := lo, hi
	if b - a < 1e-30 + abs(a) * 1e-9 {
		d := max(abs(a) * 0.1, 1e-12)
		if a == 0 && b == 0 do d = 1
		return a - d, b + d
	}
	m := (b - a) * S.w_y_margin
	return a - m, b + m
}

interp :: proc(xs, ys: []f64, x: f64) -> f64 {
	n := min(len(xs), len(ys))
	if n == 0 do return math.nan_f64()
	if n == 1 do return ys[0]
	lo, hi := 0, n - 1
	if xs[hi] < xs[lo] {
		// decreasing x (DC sweeps downwards)
		for i in 0 ..< n - 1 {
			a, b := xs[i], xs[i + 1]
			if (x <= a && x >= b) {
				t := (x - a) / (b - a) if b != a else 0
				return ys[i] + (ys[i + 1] - ys[i]) * t
			}
		}
		return ys[0] if abs(x - xs[0]) < abs(x - xs[n - 1]) else ys[n - 1]
	}
	if x <= xs[0] do return ys[0]
	if x >= xs[n - 1] do return ys[n - 1]
	for hi - lo > 1 {
		m := (lo + hi) / 2
		if xs[m] <= x do lo = m
		else do hi = m
	}
	a, b := xs[lo], xs[hi]
	t := (x - a) / (b - a) if b != a else 0
	return ys[lo] + (ys[hi] - ys[lo]) * t
}

// A Bode display: gain and phase together, on one plot or with the phase below.
ac_bode :: proc() -> bool {return S.w_ac_display == "bode" || S.w_ac_display == "bode-split"}

// The phase of a pane's traces in a plot of its own (r), under the gain, on the same frequency
// axis: degrees on the left axis, solid lines.
@(private = "file")
draw_phase_plot :: proc(w: ^Wave_View, p: ^Pane, r: Rect, fsz: f32, pi: int) {
	fill(r, th.w_plot)
	step := 45.0
	ny := max(2, int(r.h / (fsz * 2.2)))
	for (p.p1 - p.p0) / step > f64(ny) do step *= 2
	for v := math.ceil(p.p0 / step) * step; v <= p.p1 + 1e-9; v += step {
		sy := r.y + r.h - f32((v - p.p0) / (p.p1 - p.p0)) * r.h
		if S.w_grid do grid_line(r.x, sy, r.x + r.w, sy)
		lab := fmt.tprintf("%.0f°", v)
		draw_text(lab, r.x - text_w(lab, fsz) - 6, sy - fsz / 2, th.w_text, fsz)
	}
	for xt in x_ticks(w, r, fsz) {
		sx := x_to_scr(w, r, xt.x)
		if sx <= r.x + 1 || sx >= r.x + r.w - 1 do continue
		if xt.major do grid_line(sx, r.y, sx, r.y + r.h)
		else if S.w_minor_grid do line(sx, r.y, sx, r.y + r.h, alpha(th.w_grid, th.w_grid[3] / 2), 1)
	}
	stroke(r, th.w_axis, 1)
	push_clip(r)
	for &t, ti in p.traces {
		if t.hidden || t.ph == nil do continue
		wid := S.w_line_width
		if w.sel.pane == pi && w.sel.trace == ti do wid = S.w_line_hover
		for &c, j in t.runs {
			if c.ph != nil {
				polyline(
					trace_points(w, c.ph, &c.mm_ph, r, p.p0, p.p1, xs_in = c.x), wid * RUN_WIDTH, run_color(p, &t, j),
				)
			}
		}
		polyline(trace_points(w, t.ph, &t.mm_ph, r, p.p0, p.p1), wid, trace_color(t.color))
	}
	pop_clip()
	draw_text("phase", r.x + 6, r.y + 3, th.muted, fsz)
}

// The other runs of a .step: thinner than the chosen one.
RUN_WIDTH :: 0.8

// The colour of the j-th other run of a .step under trace t. With one such trace in the pane every
// run gets a colour of its own, as LTspice draws a .step (the chosen run keeps the trace's colour,
// the others take the rest of the palette in turn). With several whose runs differ, each run a
// shade of its trace's colour, from darker to lighter in the order of the step's values (the
// trace's own run among them, as the legend's key): the runs stay apart and stay with their
// trace. A trace the same in every run (the input source) is no other one.
run_color :: proc(p: ^Pane, t: ^Trace, j: int) -> Color {
	if runs_shaded(p) do return run_shade(trace_color(t.color), run_rank(t, j + 1), trace_run_count(t))
	return trace_color(t.color + 1 + j %% (len(th.traces) - 1))
}

// Where run k of t (Cursor.run) comes in the order of the step's values: its plot's place
// among its runs' plots.
run_rank :: proc(t: ^Trace, k: int) -> int {
	plot_of :: proc(t: ^Trace, k: int) -> int {return t.runs[k - 1].plot if k >= 1 && k <= len(t.runs) else t.plot}
	n := 0
	for o in 0 ..< trace_run_count(t) do if plot_of(t, o) < plot_of(t, k) do n += 1
	return n
}

// Shade j of n of colour c, from darker (0) to lighter (n - 1).
run_shade :: proc(c: Color, j, n: int) -> Color {
	s := 2 * f32(j) / f32(max(n - 1, 1)) - 1 // −1 … 1
	if s >= 0 do return mix(c, {255, 255, 255, 255}, 0.6 * s)
	return mix(c, {0, 0, 0, 255}, -0.5 * s)
}

// Whether the pane's runs take shades of their trace's colour (several traces that vary), not
// colours of their own (run_color).
runs_shaded :: proc(p: ^Pane) -> bool {
	stepped := 0
	for &o in p.traces do if !o.hidden && o.varies do stepped += 1
	return stepped > 1 || len(th.traces) < 2
}

// Run k of trace t (Cursor.run): 0 the run it shows, k ≥ 1 its other run t.runs[k-1]; one
// the trace no longer has (fewer runs after a new one): the run it shows.
trace_run :: proc(w: ^Wave_View, t: ^Trace, k: int) -> (x, y, ph: []f64, label: string) {
	if k < 1 || k > len(t.runs) do return w.x, t.y, t.ph, t.label
	c := &t.runs[k - 1]
	return c.x, c.y, c.ph, c.label
}

// The summaries (minmax.odin) of run k of t's values and phase, as trace_run gives them.
trace_run_minmax :: proc(t: ^Trace, k: int) -> (y, ph: ^Minmax) {
	if k < 1 || k > len(t.runs) do return &t.mm, &t.mm_ph
	return &t.runs[k - 1].mm, &t.runs[k - 1].mm_ph
}

trace_run_count :: proc(t: ^Trace) -> int {return 1 + len(t.runs)}

trace_run_color :: proc(p: ^Pane, t: ^Trace, k: int) -> Color {
	if k >= 1 && k <= len(t.runs) do return run_color(p, t, k - 1)
	// its own run: the trace's colour, or its shade among its runs'
	if len(t.runs) > 0 && runs_shaded(p) do return run_shade(trace_color(t.color), run_rank(t, 0), trace_run_count(t))
	return trace_color(t.color)
}

// The value of run k of t at x.
trace_run_at :: proc(w: ^Wave_View, t: ^Trace, k: int, x: f64) -> f64 {
	rx, ry, _, _ := trace_run(w, t, k)
	return interp(rx, ry, x)
}

// A run's name for the read-outs: "Id(M2) · vgs=4" (the trace's name when its runs are not named).
trace_run_name :: proc(w: ^Wave_View, t: ^Trace, k: int) -> string {
	_, _, _, lab := trace_run(w, t, k)
	if !runs_named(t) || len(lab) == 0 do return t.expr
	return tcat(t.expr, " · ", lab)
}

// Whether the runs of a .step's value are shown (the step key hides them).
wave_run_shown :: proc(w: ^Wave_View, label: string) -> bool {
	return len(label) == 0 || !slice.contains(w.run_hidden[:], label)
}

wave_runs_show_all :: proc(w: ^Wave_View) {
	for s in w.run_hidden do delete(s)
	clear(&w.run_hidden)
}

wave_run_toggle :: proc(w: ^Wave_View, label: string) {
	if i, found := slice.linear_search(w.run_hidden[:], label); found {
		delete(w.run_hidden[i])
		ordered_remove(&w.run_hidden, i)
	} else do append(&w.run_hidden, strings.clone(label))
	for &p in w.panes do p.auto_y = true
}

// ---------------------------------------------------------------------------
// Drawing

@(private = "file")
dash_line :: proc(pts: [][2]f32, width: f32, col: Color) {
	dash, gap: f32 = 7, 5
	on := true
	left := dash
	for i in 1 ..< len(pts) {
		a, b := pts[i - 1], pts[i]
		d := b - a
		l := math.sqrt(d.x * d.x + d.y * d.y)
		if l < 0.01 do continue
		u := d / l
		pos: f32 = 0
		for pos < l {
			step := min(left, l - pos)
			p0 := a + u * pos
			p1 := a + u * (pos + step)
			if on do line(p0.x, p0.y, p1.x, p1.y, col, width)
			pos += step
			left -= step
			if left <= 0.001 {
				on = !on
				left = dash if on else gap
			}
		}
	}
}

// The units of a pane's y axes. The first unit of its visible traces goes on the left axis,
// a second one on a right axis of its own. With a third unit, or a second one while the Bode
// phase axis takes the right side, the axis shows plain numbers (mixed) and the units are in
// the legend and the readouts. Traces without a unit go on the left axis.
Pane_Axes :: struct {
	left, right: string,
	dual, mixed: bool,
}

pane_axes :: proc(w: ^Wave_View, p: ^Pane) -> Pane_Axes {
	a: Pane_Axes
	phase := false
	for t in p.traces {
		if t.hidden || t.y == nil do continue
		if t.ph != nil do phase = true
		if len(t.unit) == 0 do continue
		switch {
		case len(a.left) == 0: a.left = t.unit
		case t.unit == a.left:
		case len(a.right) == 0: a.right = t.unit
		case t.unit != a.right: a.mixed = true
		}
	}
	// (phase below: the right side is free)
	if len(a.right) > 0 && w.complex && S.w_ac_display == "bode" && phase do a.mixed = true
	a.dual = len(a.right) > 0 && !a.mixed
	return a
}

// The y range of the axis a trace is drawn on, and whether it is logarithmic (the left axis
// can be; the right axis, of a second unit, is linear).
trace_y_range :: proc(p: ^Pane, a: Pane_Axes, t: Trace) -> (f64, f64, bool) {
	if a.dual && t.unit == a.right do return p.r0, p.r1, false
	return p.y0, p.y1, p.log_y
}

// A value on a y axis's drawing scale: log10 on a logarithmic axis (0 and below: far under it).
yv :: proc(y: f64, lg: bool) -> f64 {
	if !lg do return y
	return math.log10(y) if y > 0 else -300
}

// Screen height of the value y on an axis showing y0 … y1 in plot.
y_to_scr :: proc(plot: Rect, y, y0, y1: f64, lg := false) -> f32 {
	a, b := yv(y0, lg), yv(y1, lg)
	return plot.y + plot.h - f32(clamp((yv(y, lg) - a) / (b - a), -1e4, 1e4)) * plot.h
}

// The value at screen height sy on an axis showing y0 … y1 in plot.
scr_to_y :: proc(plot: Rect, sy: f32, y0, y1: f64, lg := false) -> f64 {
	a, b := yv(y0, lg), yv(y1, lg)
	v := a + f64((plot.y + plot.h - sy) / plot.h) * (b - a)
	return math.pow(10, v) if lg else v
}

// Zooms the left axis by f about the value my (on its own scale: in decades when logarithmic).
pane_zoom_y :: proc(p: ^Pane, my, f: f64) {
	if !p.log_y {
		pane_set_y(p, my - (my - p.y0) * f, my + (p.y1 - my) * f)
		return
	}
	m, a, b := yv(my, true), yv(p.y0, true), yv(p.y1, true)
	p.y0, p.y1 = math.pow(10, m - (m - a) * f), math.pow(10, m + (b - m) * f)
	p.auto_y = false
	p.y_fixed = false
}

// Shows y0 … y1 on the left axis; the right axis zooms and pans with it by the same fractions.
pane_set_y :: proc(p: ^Pane, y0, y1: f64) {
	if p.y1 != p.y0 {
		k := (p.r1 - p.r0) / (p.y1 - p.y0)
		p.r0, p.r1 = p.r0 + (y0 - p.y0) * k, p.r0 + (y1 - p.y0) * k
	}
	p.y0, p.y1 = y0, y1
	p.auto_y = false
	p.y_fixed = false
}

// The points of a sorted xs in view (x0 … x1), with one more on each side so that lines leaving
// the view are drawn: i0 … i1, both in.
@(private = "file")
view_range :: proc(xs: []f64, x0, x1: f64) -> (i0, i1: int) {
	n := len(xs)
	i0 = max(lower_bound(xs, x0) - 1, 0)
	i1 = lower_bound(xs, x1)
	if i1 < n && xs[i1] == x1 do i1 += 1
	return i0, min(i1, n - 1)
}

// Screen points of a trace, min/max per pixel column when there are many: those of a column from
// mm (ys summed up, minmax.odin), so that a trace of millions of points costs about what one of
// a few thousand does. xs_in: the x values of another run of a .step (nil: the plot's).
@(private = "file")
trace_points :: proc(
	w: ^Wave_View, ys: []f64, mm: ^Minmax, pr: Rect, y0_in, y1_in: f64, lg := false, xs_in: []f64 = nil,
) -> []rl.Vector2 {
	xs := xs_in if xs_in != nil else w.x
	// a logarithmic axis: the values on its scale (0 and below far under the plot, clipped); yv
	// keeps their order, so a column's min and max are those of its values
	y0, y1 := yv(y0_in, lg), yv(y1_in, lg)
	n := min(len(xs), len(ys))
	a, b := xv(w, w.x0), xv(w, w.x1)
	sx := f64(pr.w) / (b - a) if b != a else 1
	sy := f64(pr.h) / (y1 - y0) if y1 != y0 else 1
	X :: proc(w: ^Wave_View, x, a, sx: f64, pr: Rect) -> f32 {return pr.x + f32((xv(w, x) - a) * sx)}
	Y :: proc(y, y0, sy: f64, pr: Rect, lg: bool) -> f32 {
		v := f64(pr.y + pr.h) - (yv(y, lg) - y0) * sy
		return f32(clamp(v, -1e5, 1e5))
	}
	out := make([dynamic]rl.Vector2, 0, min(n, int(pr.w) * 4 + 8), context.temp_allocator)
	if n == 0 do return out[:]
	i0, i1 := 0, n - 1
	monotonic := n > 1 && x_sorted(mm, xs[:n])
	if monotonic do i0, i1 = view_range(xs[:n], w.x0, w.x1)
	if i1 < i0 do return out[:]
	if !S.w_decimate || (i1 - i0) < int(pr.w) * 3 || !monotonic {
		for i in i0 ..= i1 {
			if math.is_nan(ys[i]) do continue
			append(&out, rl.Vector2{X(w, xs[i], a, sx, pr), Y(ys[i], y0, sy, pr, lg)})
		}
		return out[:]
	}
	minmax_extend(mm, ys)
	// column by column: its points are those up to the first whose x is on the next column
	for i := i0; i <= i1; {
		c := math.floor(f64(X(w, xs[i], a, sx, pr)))
		j := i + 1 + lower_bound(xs[i + 1:i1 + 1], xi(w, a + (c + 1 - f64(pr.x)) / sx))
		lo, hi, ok := minmax_range(mm, ys, i, j)
		if ok {
			first, last := ys[i], ys[j - 1]
			if math.is_nan(first) || math.is_inf(first) do first = lo
			if math.is_nan(last) || math.is_inf(last) do last = hi
			cx := f32(c) + 0.5
			append(&out, rl.Vector2{cx, Y(first, y0, sy, pr, lg)})
			if first < last {
				append(&out, rl.Vector2{cx, Y(lo, y0, sy, pr, lg)}, rl.Vector2{cx, Y(hi, y0, sy, pr, lg)})
			} else {
				append(&out, rl.Vector2{cx, Y(hi, y0, sy, pr, lg)}, rl.Vector2{cx, Y(lo, y0, sy, pr, lg)})
			}
			append(&out, rl.Vector2{cx, Y(last, y0, sy, pr, lg)})
		}
		i = j
	}
	return out[:]
}

// The ticks of a pane's left axis: decades (and 2, 5 within few decades) on a log axis, the
// user's spacing when set, else about n nice steps.
y_ticks :: proc(p: ^Pane, n: int) -> []f64 {
	if p.log_y && p.y0 > 0 && p.y1 > p.y0 {
		out := make([dynamic]f64, context.temp_allocator)
		d0, d1 := math.floor(math.log10(p.y0)), math.ceil(math.log10(p.y1))
		decades := d1 - d0
		every := max(1.0, math.ceil(decades / f64(max(n, 2))))
		for e := d0; e <= d1; e += 1 {
			base := math.pow(10, e)
			for k in ([]f64{1, 2, 5}) {
				if k != 1 && decades > 3 do continue
				if k == 1 && math.mod(e - d0, every) != 0 do continue
				v := base * k
				if v >= p.y0 * 0.999 && v <= p.y1 * 1.001 do append(&out, v)
			}
		}
		return out[:]
	}
	return ticks_step(p.y0, p.y1, p.y_step, n)
}

// Ticks every step from lo to hi when step is set (and gives no more than 200), else about n
// nice steps.
ticks_step :: proc(lo, hi, step: f64, n: int) -> []f64 {
	if step > 0 && (hi - lo) / step <= 200 {
		out := make([dynamic]f64, context.temp_allocator)
		v := math.ceil(lo / step - 1e-9) * step
		for v <= hi + step * 1e-9 {
			append(&out, 0 if abs(v) < step * 1e-9 else v)
			v += step
		}
		return out[:]
	}
	return ticks_lin(lo, hi, n)
}

ticks_lin :: proc(lo, hi: f64, n: int) -> []f64 {
	out := make([dynamic]f64, context.temp_allocator)
	st := nice_step(hi - lo, n)
	v := math.ceil(lo / st) * st
	for v <= hi + st * 1e-9 && len(out) < 100 {
		append(&out, 0 if abs(v) < st * 1e-9 else v)
		v += st
	}
	return out[:]
}

// head: where the analysis choice and the buttons go, in a card's header (the main window);
// none: a row of their own at the top of r.
draw_waves :: proc(d: ^Doc, r: Rect, head := Rect{}) {
	w := &d.wave
	fsz := S.w_font_size * ui_scale
	hdr, body := head, r
	if head.w <= 0 {
		// header: analysis choice and buttons, a row of their own
		hdr = Rect{r.x, r.y, r.w, fsz + 12}
		body = Rect{r.x, r.y + hdr.h, r.w, r.h - hdr.h}
	}
	fill(r, th.w_bg)
	push_clip(r)
	defer pop_clip()
	// the tabs first: the tab picked is the one evaluated and drawn
	body = draw_wave_tabs(d, body)
	// (a run that goes: its results so far, run_live)
	if w.dirty && (d.run.state != .Running || d.run.live_shown) do wave_eval(w, d)
	if head.w > 0 {
		pop_clip()
		draw_wave_header(d, hdr, false) // (in the card's header, outside r)
		push_clip(r)
	} else do draw_wave_header(d, hdr)
	if w.table != TABLE_NONE {
		rows := wave_table_rows(&d.run, w.table)
		if w.table == TABLE_VALUES do rows = wave_trace_rows(w, &d.run, rows)
		if len(rows) > 0 {
			draw_meas_table(rows, body, fsz)
			wave_mouse_pane = -1 // the wheel scrolls the table, it zooms no plot
			return
		}
	}
	if len(w.panes) == 0 do append(&w.panes, Pane{auto_y = true})
	if wave_trace_count(w) == 0 {
		msg := "Run the simulation (F5), then click on wires and parts to see their waveforms."
		if d.run.state == .Done {
			msg = "Click a wire for its voltage, a part for its current. Drag between two wires for a difference."
		}
		if d.run.state == .Running do msg = "Simulating …"
		if viewer_results_doc(d) {
			msg = "Open a raw file (.raw) or a table (.csv): File › Open results…, or drop it here."
			if d.run.state == .Done && w.plot_idx >= 0 && w.plot_idx < len(d.run.plots) {
				msg = "Pick a signal to plot from the Signals list above (+ Trace for an expression of them: " +
					"V(out)/V(in), db(…) …)."
			}
			if d.run.state == .Failed do msg = d.run.message
		} else if viewer.linked && viewer.waiting do msg = "Simulating …"
		text_in(body, msg, th.w_text, 1, fsz * 1.1)
		w.panes[0].rect = body
		wave_mouse_pane = -1
		return
	}
	paint_waves(d, body, fsz, true)
	// cursor readout
	if w.cursors[0].on || w.cursors[1].on do draw_cursor_box(w, body, fsz, true)
	draw_pane_close(w)
	wave_interact(d, w)
}

// A × at the top right of the pane under the mouse (two or more panes), in its legend's row
// (paint_waves' leg_h): deletes it.
@(private = "file")
draw_pane_close :: proc(w: ^Wave_View) {
	if len(w.panes) < 2 || w.drag != .None do return
	leg: f32 = S.w_font_size * ui_scale + 8 if S.w_legend else 0
	for p, pi in w.panes {
		pr := p.rect
		if !hover({pr.x, pr.y - leg, pr.w, pr.h + leg}) do continue
		xs := leg - 4 if leg > 0 else fs() + 4
		xr := Rect{pr.x + pr.w - xs, pr.y - leg + 2, xs, xs} if leg > 0 else
			Rect{pr.x + pr.w - xs - 4, pr.y + 4, xs, xs}
		fill_round(xr, alpha(th.w_bg, 220), 4)
		if hover(xr) do wave_box_grab = true // (the plot under it takes no click)
		if tool_button(
			tcat("wave.pane.x.", itoa(pi)), xr, "", true, false, with_keys("Delete this pane", "wave/delete-pane"),
			th.w_text, .Cross,
		) {
			wave_request_delete_pane(pi)
		}
		return
	}
}

// The panes of the waveform viewer in body, with their axes, traces, legends, markers and
// cursors. live: on the screen, with the selected trace and the active pane marked and the
// legend taking clicks; not live (a PDF): as they are.
paint_waves :: proc(d: ^Doc, body: Rect, fsz: f32, live: bool) {
	w := &d.wave
	wave_auto_x(w)
	bode := w.complex && ac_bode()
	split := bode && S.w_ac_display == "bode-split" // the phase in a plot of its own under the gain
	lm := fsz * 5.2
	rm := fsz * 4.2 if bode && !split else fsz * 1.2
	for &p in w.panes do if pane_axes(w, &p).dual do rm = fsz * 4.2
	// room for the runs' names at their ends (draw_run_ends)
	for pi in 0 ..< len(w.panes) do if t := run_ends_trace(w, pi); t >= 0 {
		for k in 0 ..< trace_run_count(&w.panes[pi].traces[t]) {
			_, _, _, lab := trace_run(w, &w.panes[pi].traces[t], k)
			rm = max(rm, text_w(lab, fsz) + fsz * 1.4)
		}
	}
	bm := fsz * 2.2
	np := len(w.panes)
	ph := (body.h - bm) / f32(np)
	over_any := live && hover(body)
	m := ui.mouse
	if live do wave_mouse_pane = -1
	for pi in 0 ..< np {
		p := &w.panes[pi]
		// a spectrum pane draws on its own frequency axis
		wave_axis_swap(w, pi)
		defer wave_axis_swap(w, pi)
		if p.fft != nil do wave_auto_x(w)
		pr := Rect{body.x, body.y + f32(pi) * ph, body.w, ph}
		leg_h: f32 = fsz + 8 if S.w_legend else 4
		plot := Rect{pr.x + lm, pr.y + leg_h, pr.w - lm - rm, ph - leg_h - 6}
		// x labels under every pane whose axis differs from the next one's (the last pane's
		// go into the bottom margin)
		x_labels := pi == np - 1 || p.fft != nil || w.panes[pi + 1].fft != nil
		if pi < np - 1 && x_labels do plot.h -= fsz + 6
		if plot.w < 20 || plot.h < 10 do continue
		p.rect = plot
		has_phase := false
		for t in p.traces do if t.ph != nil && !t.hidden do has_phase = true
		// phase below: the lower part of the pane, on the same frequency axis
		phr: Rect
		if split && has_phase {
			gap := fsz * 0.8
			hh := (plot.h - gap) * 0.45
			phr = Rect{plot.x, plot.y + plot.h - hh, plot.w, hh}
			plot.h -= hh + gap
			p.rect = plot
		}
		// y range
		axes := pane_axes(w, p)
		if p.auto_y || p.y1 <= p.y0 || (axes.dual && p.r1 <= p.r0) {
			fixed0, fixed1 := p.y0, p.y1
			lo, hi := math.INF_F64, -math.INF_F64
			rlo, rhi := math.INF_F64, -math.INF_F64
			plo, phi := math.INF_F64, -math.INF_F64
			for &t in p.traces {
				if t.hidden || t.y == nil do continue
				if a, b, ok := data_range(w.x, t.y, &t.mm, w.x0, w.x1); ok {
					if axes.dual && t.unit == axes.right {rlo = min(rlo, a); rhi = max(rhi, b)}
					else {lo = min(lo, a); hi = max(hi, b)}
				}
				if t.ph != nil {
					if a, b, ok := data_range(w.x, t.ph, &t.mm_ph, w.x0, w.x1); ok {
						plo = min(plo, a)
						phi = max(phi, b)
					}
				}
				// the other runs of a .step: all of them in view
				for &c in t.runs {
					if a, b, ok := data_range(c.x, c.y, &c.mm, w.x0, w.x1); ok {
						if axes.dual && t.unit == axes.right {rlo = min(rlo, a); rhi = max(rhi, b)}
						else {lo = min(lo, a); hi = max(hi, b)}
					}
					if c.ph != nil {
						if a, b, ok := data_range(c.x, c.ph, &c.mm_ph, w.x0, w.x1); ok {
							plo = min(plo, a)
							phi = max(phi, b)
						}
					}
				}
			}
			if lo > hi {lo, hi = -1, 1}
			// spectra in dB: the top 120 dB, not the numerical noise floor far below
			if p.fft != nil && p.fft.db && S.w_fft_db_range > 0 do lo = max(lo, hi - S.w_fft_db_range)
			p.y0, p.y1 = pad_range(lo, hi)
			if p.log_y {
				// whole decades around the positive values (at most 12 decades below the top)
				plo2, phi2 := math.INF_F64, -math.INF_F64
				for t in p.traces {
					if t.hidden || t.y == nil || (axes.dual && t.unit == axes.right) do continue
					for v, i in t.y {
						if v > 0 && !math.is_inf(v) && i < len(w.x) && w.x[i] >= w.x0 && w.x[i] <= w.x1 {
							plo2 = min(plo2, v)
							phi2 = max(phi2, v)
						}
					}
				}
				if plo2 > phi2 {plo2, phi2 = 1e-3, 1}
				p.y1 = math.pow(10, math.ceil(math.log10(phi2) + 1e-9))
				p.y0 = max(math.pow(10, math.floor(math.log10(plo2) - 1e-9)), p.y1 * 1e-12)
				if p.y0 >= p.y1 do p.y0 = p.y1 / 10
			}
			if rlo > rhi {rlo, rhi = -1, 1}
			p.r0, p.r1 = pad_range(rlo, rhi)
			if plo > phi {plo, phi = -180, 180}
			// phase on multiples of 45°
			p.p0 = math.floor(plo / 45) * 45
			p.p1 = math.ceil(phi / 45) * 45
			if p.p1 - p.p0 < 45 do p.p1 = p.p0 + 45
			// the range set in the Axes dialog stays
			if p.y_fixed do p.y0, p.y1 = fixed0, fixed1
		}
		fill(plot, th.w_plot)
		// grid + y labels
		ny := max(2, int(plot.h / (fsz * 3)))
		yt := y_ticks(p, ny)
		// with two axes each one's labels take the colour of its first trace
		lcol, rcol := th.w_text, th.w_text
		if axes.dual {
			for t in p.traces do if !t.hidden && t.y != nil && t.unit == axes.left {lcol = trace_color(t.color); break}
			for t in p.traces do if !t.hidden && t.y != nil && t.unit == axes.right {rcol = trace_color(t.color); break}
		}
		for y in yt {
			sy := y_to_scr(plot, y, p.y0, p.y1, p.log_y)
			if S.w_grid do grid_line(plot.x, sy, plot.x + plot.w, sy)
			lab := fmt_eng(y, "" if axes.mixed else axes.left, 3)
			draw_text(lab, plot.x - text_w(lab, fsz) - 6, sy - fsz / 2, lcol, fsz)
		}
		if axes.dual {
			for y in ticks_lin(p.r0, p.r1, ny) {
				sy := y_to_scr(plot, y, p.r0, p.r1)
				lab := fmt_eng(y, axes.right, 3)
				draw_text(lab, plot.x + plot.w + 6, sy - fsz / 2, rcol, fsz)
			}
		}
		if bode && has_phase && !split {
			step := 45.0
			if (p.p1 - p.p0) / step > 8 do step = 90
			for v := p.p0; v <= p.p1 + 1e-9; v += step {
				sy := plot.y + plot.h - f32((v - p.p0) / (p.p1 - p.p0)) * plot.h
				draw_text(fmt.tprintf("%.0f°", v), plot.x + plot.w + 6, sy - fsz / 2, th.w_text, fsz)
			}
		}
		// x grid
		xticks := x_ticks(w, plot, fsz)
		for xt in xticks {
			sx := x_to_scr(w, plot, xt.x)
			if S.w_grid || xt.major do if sx > plot.x + 1 && sx < plot.x + plot.w - 1 {
				if xt.major do grid_line(sx, plot.y, sx, plot.y + plot.h)
				else if S.w_minor_grid do line(sx, plot.y, sx, plot.y + plot.h, alpha(th.w_grid, th.w_grid[3] / 2), 1)
			}
			if x_labels && xt.major {
				lab := fmt_eng(xt.x, w.x_unit, 3)
				ly := phr.y + phr.h + 6 if phr.h > 0 else plot.y + plot.h + 6
				draw_text(lab, sx - text_w(lab, fsz) / 2, ly, th.w_text, fsz)
			}
		}
		stroke(plot, th.w_axis, 1)
		// the pane new traces go to, when there are several
		if live && np > 1 && pi == w.active do stroke(plot, th.accent, 2 * ui_scale)
		// traces
		push_clip(plot)
		lw := S.w_line_width // screen pixels, not scaled: thin clean traces as in zapped
		focus := wave_focus(w, pi) if live else -1
		for &t, ti in p.traces {
			if t.hidden || t.y == nil do continue
			ty0, ty1, tlg := trace_y_range(p, axes, t)
			named := runs_named(&t)
			// another trace in focus: this one faded
			faded := focus >= 0 && ti != focus && t.varies
			// its runs: the other runs of a .step under it (thinner), then the one it shows
			for k := trace_run_count(&t) - 1; k >= 0; k -= 1 {
				rx, ry, rph, lab := trace_run(w, &t, k)
				if !wave_run_shown(w, lab) do continue
				col := trace_run_color(p, &t, k)
				if faded do col = alpha(col, 90)
				wid := lw if k == 0 else lw * RUN_WIDTH
				// the selected run, and the one under the mouse: thick (no named runs: the trace's)
				sel := w.sel.pane == pi && w.sel.trace == ti && (w.sel.run == k || !named)
				hov := w.hover.pane == pi && w.hover.trace == ti && (w.hover.run == k || !named)
				if live && (sel || hov) do wid = S.w_line_hover
				mm, mm_ph := trace_run_minmax(&t, k)
				pts := trace_points(w, ry, mm, plot, ty0, ty1, tlg, rx)
				if len(pts) >= 2 do polyline(pts, wid, col)
				else if len(pts) == 1 do disc(pts[0], wid, col)
				if rph != nil && bode && !split {
					pp := trace_points(w, rph, mm_ph, plot, p.p0, p.p1, xs_in = rx)
					if S.w_phase_dashed do dash_line(pp, wid * 0.8, col)
					else do polyline(pp, wid * 0.8, col)
				}
			}
		}
		pop_clip()
		// the runs of the trace in focus (or of the pane's one stepped trace) named at their ends
		draw_run_ends(w, pi, plot, axes, fsz)
		if phr.h > 0 do draw_phase_plot(w, p, phr, fsz, pi if live else -1)
		// legend
		if S.w_legend {
			lr := Rect{pr.x + lm, pr.y + 2, plot.w, leg_h - 2}
			if f := p.fft; f != nil && f.n > 0 {
				info := fmt.tprintf(
					"FFT %s … %s · %s · Δf %s · %d points", fmt_eng(f.w0, "s", 4), fmt_eng(f.w1, "s", 4),
					FFT_WINDOW_NAMES[f.window], fmt_eng(f.df, "Hz", 3), f.n,
				)
				iw := text_w(info, fsz)
				if iw < lr.w * 0.6 {
					draw_text(info, lr.x + lr.w - iw, lr.y + (lr.h - fsz) / 2, th.muted, fsz)
					lr.w -= iw + 12
				}
			}
			draw_legend(w, pi, lr, fsz, live)
		}
		// markers
		for mk in w.markers {
			if mk.pane != pi || mk.trace < 0 || mk.trace >= len(p.traces) do continue
			t := &p.traces[mk.trace]
			_, _, _, rlab := trace_run(w, t, mk.run)
			if t.y == nil || !wave_run_shown(w, rlab) do continue
			y := trace_run_at(w, t, mk.run, mk.x)
			sx := x_to_scr(w, plot, mk.x)
			my0, my1, mlg := trace_y_range(p, axes, t^)
			sy := y_to_scr(plot, y, my0, my1, mlg)
			if sx < plot.x || sx > plot.x + plot.w do continue
			col := trace_run_color(p, t, mk.run)
			disc({sx, sy}, S.w_marker_radius * ui_scale, th.w_marker)
			disc({sx, sy}, S.w_marker_radius * ui_scale * 0.55, col)
			lab := fmt.tprintf("%s, %s", fmt_eng(mk.x, w.x_unit, 4), fmt_eng(y, t.unit, 4))
			// on a .step's run: which one
			if runs_named(t) do lab = tcat(trace_run_name(w, t, mk.run), " · ", lab)
			lw2 := text_w(lab, fsz)
			lx := sx + 8
			if lx + lw2 > plot.x + plot.w do lx = sx - 8 - lw2
			fill_round({lx - 3, sy - fsz - 8, lw2 + 6, fsz + 4}, alpha(th.w_readout, 220), 3)
			draw_text(lab, lx, sy - fsz - 6, th.w_text, fsz)
		}
		// cursors
		for k in 0 ..< 2 {
			// a cursor turned on before the pane had traces: on the first one that comes
			if w.cursors[k].on && w.cursors[k].pane == pi && w.cursors[k].trace < 0 && len(p.traces) > 0 {
				w.cursors[k].trace = 0
			}
			if math.is_nan(w.cursors[k].x) && w.cursors[k].pane == pi && len(w.x) > 0 {
				a, b := xv(w, w.x0), xv(w, w.x1)
				w.cursors[k].x = xi(w, a + (b - a) * (0.33 if k == 0 else 0.66))
			}
			c := w.cursors[k]
			if !c.on || c.pane != pi do continue
			sx := x_to_scr(w, plot, c.x)
			if sx < plot.x || sx > plot.x + plot.w do continue
			col := th.w_cursor1 if k == 0 else th.w_cursor2
			line(sx, plot.y, sx, plot.y + plot.h, col, 1.5 * ui_scale)
			if phr.h > 0 do line(sx, phr.y, sx, phr.y + phr.h, col, 1.5 * ui_scale)
			draw_text(fmt.tprintf("%d", k + 1), sx + 3, plot.y + 2, col, fsz)
			if c.trace >= 0 && c.trace < len(p.traces) && p.traces[c.trace].y != nil {
				y := trace_run_at(w, &p.traces[c.trace], c.run, c.x)
				cy0, cy1, clg := trace_y_range(p, axes, p.traces[c.trace])
				sy := y_to_scr(plot, y, cy0, cy1, clg)
				line(plot.x, sy, plot.x + plot.w, sy, alpha(col, 110), 1)
				ring({sx, sy}, 5 * ui_scale, 1, col)
			}
		}
		// mouse
		if over_any && (r_contains(plot, m) || (phr.h > 0 && r_contains(phr, m))) {
			wave_mouse_pane = pi
			wave_mouse_x = scr_to_x(w, plot, m.x)
		}
	}
}

@(private = "file")
grid_line :: proc(x0, y0, x1, y1: f32) {
	col := th.w_grid
	switch S.w_grid_style {
	case "solid":
		line(x0, y0, x1, y1, col, 1)
	case "dotted": dashes(x0, y0, x1, y1, col, 1.4, 3.6)
	case: dashes(x0, y0, x1, y1, col, 4, 4)
	}
}

X_Tick :: struct {
	x:     f64,
	major: bool,
}

// Where a logarithmic x axis up to hi starts when 0 or less is asked for: at the lowest x above 0
// (a spectrum's DC bin is at 0 Hz, a transient starts at 0 s).
x_log_start :: proc(w: ^Wave_View, hi: f64) -> f64 {
	lo := hi
	for x in w.x do if x > 0 && x < lo do lo = x
	return lo if lo < hi else hi / 1e3
}

// The x range when it follows the data.
wave_auto_x :: proc(w: ^Wave_View) {
	if !w.auto_x && w.x1 > w.x0 do return
	if len(w.x) == 0 {
		w.x0, w.x1 = 0, 1
		return
	}
	lo, hi := w.x[0], w.x[len(w.x) - 1]
	if hi < lo do lo, hi = hi, lo
	if w.log_x && lo <= 0 do lo = x_log_start(w, hi)
	if hi <= lo do hi = lo + 1 if !w.log_x else lo * 10
	w.x0, w.x1 = lo, hi
}

x_to_scr :: proc(w: ^Wave_View, plot: Rect, x: f64) -> f32 {
	a, b := xv(w, w.x0), xv(w, w.x1)
	if b == a do return plot.x
	return plot.x + f32((xv(w, x) - a) / (b - a)) * plot.w
}

scr_to_x :: proc(w: ^Wave_View, plot: Rect, sx: f32) -> f64 {
	a, b := xv(w, w.x0), xv(w, w.x1)
	return xi(w, a + f64((sx - plot.x) / plot.w) * (b - a))
}

@(private = "file")
x_ticks :: proc(w: ^Wave_View, plot: Rect, fsz: f32) -> []X_Tick {
	out := make([dynamic]X_Tick, context.temp_allocator)
	if w.log_x {
		d0 := math.floor(math.log10(max(w.x0, 1e-300)))
		d1 := math.ceil(math.log10(max(w.x1, 1e-300)))
		decades := d1 - d0
		for e := d0; e <= d1; e += 1 {
			base := math.pow(10, e)
			for k in 1 ..= 9 {
				x := base * f64(k)
				if x < w.x0 * 0.999 || x > w.x1 * 1.001 do continue
				major := k == 1 || (decades <= 2 && (k == 2 || k == 5))
				append(&out, X_Tick{x, major})
			}
		}
		return out[:]
	}
	n := max(2, int(plot.w / (fsz * 7)))
	for x in ticks_step(w.x0, w.x1, w.x_step, n) do append(&out, X_Tick{x, true})
	return out[:]
}

@(private = "file")
draw_legend :: proc(w: ^Wave_View, pi: int, r: Rect, fsz: f32, live: bool) {
	p := &w.panes[pi]
	axes := pane_axes(w, p)
	focus := wave_focus(w, pi) if live else -1
	x := r.x
	for &t, ti in p.traces {
		lab := t.expr
		if axes.mixed && len(t.unit) > 0 do lab = tcat(lab, " [", t.unit, "]")
		// its runs named in the key after the traces, else counted (a Monte Carlo's many)
		if len(t.runs) > 0 && !runs_named(&t) do lab = fmt.tprintf("%s  (%d runs)", lab, len(t.runs) + 1)
		if len(t.err) > 0 do lab = tcat(t.expr, "  – ", t.err)
		tw := text_w(lab, fsz) + 22
		lr := Rect{x, r.y, tw, r.h}
		col := trace_color(t.color)
		sel := live && w.sel.pane == pi && w.sel.trace == ti
		h := live && hover(lr)
		if sel do fill_round(lr, alpha(col, 50), 3)
		else if h do fill_round(lr, alpha(th.w_text, 25), 3)
		// another trace in focus: this one faded, as its curves
		tc := (th.err if len(t.err) > 0 else col) if !t.hidden else th.muted
		if focus >= 0 && ti != focus && t.varies do tc = alpha(tc, 110)
		fill({x + 4, r.y + r.h / 2 - 1.5, 12, 3}, col if !t.hidden else th.muted)
		draw_text(lab, x + 20, r.y + (r.h - fsz) / 2, tc, fsz)
		if h {
			ui.hot = id_of(tcat("leg", itoa(pi), itoa(ti)))
			ui.cursor = .POINTING_HAND
			tooltip(
				ui.hot,
				"Click: select (its .step runs: in focus, click again: all) · Double-click: edit · Middle-click: " +
				"hide · Right-click: menu",
			)
			if ui.pressed[0] {
				// a second click on the one selected: none (the focus off)
				w.sel = SEL_NONE if sel && !ui.double else Wave_Sel{pi, ti, 0}
				w.active = pi
				w.chosen = true
				if ui.double do dialog_trace(doc_circuit(doc()), pi, ti)
			}
			if ui.pressed[2] do t.hidden = !t.hidden
			if ui.pressed[1] {
				w.sel = {pi, ti, 0}
				legend_menu_sel = {pi, ti, 0}
				menu_open("wave.leg", ui.mouse.x, ui.mouse.y, legend_entries(w, pi))
			}
		}
		x += tw + 6
		if x > r.x + r.w do break
	}
	// the .step's values once, after the traces: every trace has those runs
	for &t in p.traces do if runs_named(&t) {
		draw_run_key(w, pi, &t, x, r, fsz, live)
		break
	}
}

// A .step run's label split into the parameter and its value: "vgs=4" → "vgs", "4" (a label
// of another form: no parameter, the whole label).
run_label_parts :: proc(label: string) -> (param, value: string) {
	if i := strings.index_byte(label, '='); i > 0 && !strings.contains_any(label, " ,") {
		return label[:i], label[i + 1:]
	}
	return "", label
}

// The parameter every run's label names ("vgs"), "" when they do not name one and the same.
runs_param :: proc(keys: []Run_Key) -> string {
	param := ""
	if len(keys) > 0 do param, _ = run_label_parts(keys[0].label)
	for k in keys do if p2, _ := run_label_parts(k.label); p2 != param do return ""
	return param
}

// A run's value as the key and the tables show it: "4" under the parameter, else its label.
run_key_value :: proc(label, param: string) -> string {
	if len(param) == 0 do return label
	_, v := run_label_parts(label)
	return v
}

// The trace of pane pi whose runs are named at their ends: the one in focus, else the pane's
// only trace with named runs; -1: none (nor when the right margin has an axis of its own).
run_ends_trace :: proc(w: ^Wave_View, pi: int) -> int {
	p := &w.panes[pi]
	if p.fft != nil || pane_axes(w, p).dual || (w.complex && ac_bode() && S.w_ac_display != "bode-split") do return -1
	if f := wave_focus(w, pi); f >= 0 do return f
	only := -1
	for &t, ti in p.traces do if runs_named(&t) {
		if only >= 0 do return -1
		only = ti
	}
	return only
}

// The names of the runs of run_ends_trace at the right of the plot, beside where each curve
// leaves it, in its colour; moved apart when they would overlap.
@(private = "file")
draw_run_ends :: proc(w: ^Wave_View, pi: int, plot: Rect, axes: Pane_Axes, fsz: f32) {
	ti := run_ends_trace(w, pi)
	if ti < 0 do return
	p := &w.panes[pi]
	t := &p.traces[ti]
	ty0, ty1, tlg := trace_y_range(p, axes, t^)
	End :: struct {y, at: f32, lab: string, col: Color, k: int}
	ends := make([dynamic]End, context.temp_allocator)
	for k in 0 ..< trace_run_count(t) {
		_, _, _, lab := trace_run(w, t, k)
		if len(lab) == 0 || !wave_run_shown(w, lab) do continue
		v := trace_run_at(w, t, k, w.x1)
		if math.is_nan(v) do continue
		at := clampf32(y_to_scr(plot, v, ty0, ty1, tlg), plot.y, plot.y + plot.h)
		append(&ends, End{at, at, lab, trace_run_color(p, t, k), k})
	}
	// top to bottom, each at least a line below the one above, then back up if past the bottom
	slice.sort_by(ends[:], proc(a, b: End) -> bool {return a.at < b.at})
	gap := fsz + 2
	for i in 1 ..< len(ends) do ends[i].y = max(ends[i].y, ends[i - 1].y + gap)
	if n := len(ends); n > 0 && ends[n - 1].y > plot.y + plot.h {
		ends[n - 1].y = plot.y + plot.h
		for i := n - 2; i >= 0; i -= 1 do ends[i].y = min(ends[i].y, ends[i + 1].y - gap)
	}
	x := plot.x + plot.w
	for e in ends {
		line(x, e.at, x + fsz * 0.5, e.y, e.col, 1)
		bold := (w.hover.pane == pi && w.hover.trace == ti && w.hover.run == e.k) ||
			(w.sel.pane == pi && w.sel.trace == ti && w.sel.run == e.k)
		draw_text(e.lab, x + fsz * 0.6, e.y - fsz / 2, e.col if bold else alpha(e.col, 220), fsz)
	}
}

// The most runs of a trace the legend names one by one.
LEGEND_RUNS :: 16

// Whether the legend and the cursor readout name a trace's runs one by one: a .step trace that
// differs from run to run, with not too many (a Monte Carlo's are counted).
runs_named :: proc(t: ^Trace) -> bool {
	return len(t.runs) > 0 && t.varies && !t.hidden && len(t.err) == 0 && len(t.runs) < LEGEND_RUNS
}

// A run of a .step trace: its value, its colour, its curve (-1: the trace's own run).
Run_Key :: struct {
	plot:  int,
	label: string,
	col:   Color,
	run:   int,
}

// The runs of a .step trace, the trace's own among them, in the order of the values.
run_keys :: proc(p: ^Pane, t: ^Trace) -> []Run_Key {
	keys := make([dynamic]Run_Key, context.temp_allocator)
	append(&keys, Run_Key{t.plot, t.label, trace_run_color(p, t, 0), -1})
	for c, j in t.runs do append(&keys, Run_Key{c.plot, c.label, run_color(p, t, j), j})
	slice.sort_by(keys[:], proc(a, b: Run_Key) -> bool {return a.plot < b.plot})
	return keys[:]
}

// The key to the .step's runs, once for every trace of the pane: the parameter, then each run's
// value in the order of the values ("vgs  3  3.5  4  4.5  5"). Each in its colour when the runs
// have colours of their own, else in a shade from light to dark, as their curves; a click hides
// or shows that run in every trace.
@(private = "file")
draw_run_key :: proc(w: ^Wave_View, pi: int, t: ^Trace, x0: f32, r: Rect, fsz: f32, live: bool) {
	p := &w.panes[pi]
	keys := run_keys(p, t)
	x := x0 + 4
	line(x, r.y + 3, x, r.y + r.h - 3, th.w_grid, 1)
	x += 10
	param := runs_param(keys)
	if len(param) > 0 {
		draw_text(param, x, r.y + (r.h - fsz) / 2, th.muted, fsz)
		x += text_w(param, fsz) + 8
	}
	shaded := runs_shaded(p)
	for k, i in keys {
		if len(k.label) == 0 do continue
		val := run_key_value(k.label, param)
		tw := text_w(val, fsz) + 14
		kr := Rect{x, r.y + 2, tw, r.h - 4}
		if kr.x + kr.w > r.x + r.w do break
		col := run_shade(th.w_text, i, len(keys)) if shaded else k.col
		shown := wave_run_shown(w, k.label)
		h := live && hover(kr)
		fill_round(kr, alpha(col, 40 if shown else 0), 3)
		stroke_round(kr, alpha(col, 200 if shown else 70), 3)
		text_in(kr, val, th.w_text if shown else th.muted, 1, fsz)
		if h {
			ui.hot = id_of(tcat("legrun", itoa(pi), k.label))
			ui.cursor = .POINTING_HAND
			tooltip(ui.hot, tcat(k.label, ": click to ", "hide" if shown else "show", " this run in every trace"))
			if ui.pressed[0] do wave_run_toggle(w, k.label)
		}
		x += tw + 4
	}
}

legend_menu_sel: Wave_Sel

// The values at x of the runs of t and of the pane's other traces with the same runs, as lines
// of cells split by tabs: "vgs 3 3.5 4", then "Id(M1) 87 mA 228 mA 438 mA" for each trace, in
// its colour. A trace's run of each value: the one with that label (the bode phase: not shown).
@(private = "file")
run_table :: proc(w: ^Wave_View, p: ^Pane, t: ^Trace, x: f64, lines: ^[dynamic]string, cols: ^[dynamic]Color) {
	keys := run_keys(p, t)
	param := runs_param(keys)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, param if len(param) > 0 else "run")
	for k in keys do fmt.sbprintf(&b, "\t%s", run_key_value(k.label, param))
	append(lines, strings.to_string(b))
	append(cols, th.muted)
	for &u in p.traces {
		if !runs_named(&u) || trace_run_count(&u) != len(keys) do continue
		r := strings.builder_make(context.temp_allocator)
		strings.write_string(&r, u.expr)
		for k in keys {
			v := math.nan_f64()
			for j in 0 ..< trace_run_count(&u) {
				if _, _, _, lab := trace_run(w, &u, j); lab == k.label {
					v = trace_run_at(w, &u, j, x)
					break
				}
			}
			fmt.sbprintf(&r, "\t%s", fmt_eng(v, u.unit, 4))
		}
		append(lines, strings.to_string(r))
		append(cols, trace_color(u.color))
	}
}

draw_cursor_box :: proc(w: ^Wave_View, body: Rect, fsz: f32, live: bool) {
	lines := make([dynamic]string, context.temp_allocator)
	cols := make([dynamic]Color, context.temp_allocator) // each line's colour
	vals: [2][2]f64
	have: [2]bool
	units: [2]string
	x_unit := w.x_unit
	for k in 0 ..< 2 {
		c := w.cursors[k]
		if !c.on do continue
		// a cursor in a spectrum pane reads on that pane's frequency axis
		wave_axis_swap(w, c.pane)
		defer wave_axis_swap(w, c.pane)
		x_unit = w.x_unit
		y := math.nan_f64()
		name := ""
		ccol := th.w_cursor1 if k == 0 else th.w_cursor2
		if c.pane >= 0 && c.pane < len(w.panes) && c.trace >= 0 && c.trace < len(w.panes[c.pane].traces) {
			p := &w.panes[c.pane]
			t := &p.traces[c.trace]
			if t.y != nil {
				y = trace_run_at(w, t, c.run, c.x)
				units[k] = t.unit
				name = trace_run_name(w, t, c.run)
				rx, _, rph, _ := trace_run(w, t, c.run)
				if rph != nil && ac_bode() {
					append(&lines, fmt.tprintf(
						"Cursor %d  %s:  %s   %s,  %.2f°", k + 1, name, fmt_eng(c.x, w.x_unit, 5),
						fmt_eng(y, t.unit, 5), interp(rx, rph, c.x),
					))
				} else {
					append(&lines, fmt.tprintf(
						"Cursor %d  %s:  %s   %s", k + 1, name, fmt_eng(c.x, w.x_unit, 5), fmt_eng(y, units[k], 5),
					))
				}
				append(&cols, ccol)
				// the .step's runs at the same x: a table, the step's values across and the
				// pane's stepped traces down (lines of tab-separated cells, laid out below)
				if runs_named(t) do run_table(w, p, t, c.x, &lines, &cols)
				vals[k] = {c.x, y}
				have[k] = true
				continue
			}
		}
		append(&lines, fmt.tprintf(
			"Cursor %d  %s:  %s   %s", k + 1, name, fmt_eng(c.x, w.x_unit, 5), fmt_eng(y, units[k], 5),
		))
		append(&cols, ccol)
		vals[k] = {c.x, y}
		have[k] = true
	}
	// differences only between cursors on the same axis
	same_axis := w.cursors[0].pane == w.cursors[1].pane ||
		(!pane_is_fft(w, w.cursors[0].pane) && !pane_is_fft(w, w.cursors[1].pane))
	if have[0] && have[1] && same_axis {
		dx := vals[1][0] - vals[0][0]
		dy := vals[1][1] - vals[0][1]
		unit := units[0] if units[0] == units[1] else ""
		append(&lines, fmt.tprintf("Δx %s   Δy %s", fmt_eng(dx, x_unit, 5), fmt_eng(dy, unit, 5)))
		append(&cols, th.w_text)
		if dx != 0 {
			su := unit_div(unit, x_unit) if len(unit) > 0 && len(x_unit) > 0 else ""
			append(&lines, fmt.tprintf(
				"slope %s   1/Δx %s", fmt_eng(dy / dx, su, 4), fmt_eng(1 / abs(dx), unit_div("", x_unit), 4),
			))
			append(&cols, th.w_text)
		}
	}
	if S.w_cursor_box != true {
		st, _ := strings.replace_all(
			strings.join(lines[:], "   |   ", context.temp_allocator), "\t", "  ", context.temp_allocator,
		)
		status(st)
		return
	}
	// the lines of tab-separated cells (run_table): columns, as wide as their widest cell
	cgap := fsz * 1.2
	colw := make([dynamic]f32, context.temp_allocator)
	for l in lines do if strings.contains_rune(l, '\t') {
		for cell, ci in strings.split(l, "\t", context.temp_allocator) {
			if ci >= len(colw) do append(&colw, 0)
			colw[ci] = max(colw[ci], text_w(cell, fsz))
		}
	}
	tablew: f32 = 0
	for cw in colw do tablew += cw + cgap
	// width: as set by the user, else the widest line (at most 60% of the plots); the text wraps
	pad: f32 = 8
	bw: f32 = 0
	if w.cbox_set && w.cbox_w > 0 {
		bw = w.cbox_w
	} else {
		for l in lines do if !strings.contains_rune(l, '\t') do bw = max(bw, text_w(l, fsz))
		bw = min(max(bw, tablew - cgap) + 2 * pad, max(body.w * 0.6, tablew + 2 * pad))
	}
	bw = clamp(bw, min(fsz * 8, body.w), max(body.w, fsz * 8))
	Piece :: struct {text: string, line: int}
	pieces := make([dynamic]Piece, context.temp_allocator)
	for l, i in lines {
		// a table's row: one piece, not wrapped
		if strings.contains_rune(l, '\t') {
			append(&pieces, Piece{l, i})
			continue
		}
		ln := ""
		// split at single spaces: the double spaces between the values stay
		for word in strings.split(l, " ", context.temp_allocator) {
			t := word if len(ln) == 0 else tcat(ln, " ", word)
			if text_w(t, fsz) > bw - 2 * pad && len(ln) > 0 {
				append(&pieces, Piece{ln, i})
				ln = word
			} else do ln = t
		}
		append(&pieces, Piece{ln, i})
	}
	bh := f32(len(pieces)) * (fsz + 4) + 10
	br := Rect{body.x + body.w - bw - 12, body.y + body.h - bh - fsz * 2.6, bw, bh}
	if w.cbox_set do br.x, br.y = body.x + w.cbox_pos.x, body.y + w.cbox_pos.y
	// kept inside the plots
	br.x = clamp(br.x, body.x, max(body.x, body.x + body.w - br.w))
	br.y = clamp(br.y, body.y, max(body.y, body.y + body.h - br.h))
	// drag the box to move it, its lower-right corner to resize it; a double-click puts it back
	grip := Rect{br.x + br.w - 14 * ui_scale, br.y + br.h - 14 * ui_scale, 14 * ui_scale, 14 * ui_scale}
	m := ui.mouse
	if live do wave_box_grab = w.cbox_drag != 0
	if live && w.cbox_drag == 0 && hover(br) {
		wave_box_grab = true
		on_grip := r_contains(grip, m)
		ui.cursor = .RESIZE_NWSE if on_grip else .RESIZE_ALL
		if ui.pressed[0] {
			if ui.double {
				w.cbox_set = false
				w.cbox_w = 0
			} else {
				w.cbox_set = true
				w.cbox_pos = {br.x - body.x, br.y - body.y}
				w.cbox_w = bw
				w.cbox_drag = 2 if on_grip else 1
				w.cbox_grab = m - {br.x, br.y} if !on_grip else m - {br.x + br.w, 0}
			}
		}
	}
	if live && w.cbox_drag != 0 {
		if w.cbox_drag == 1 {
			ui.cursor = .RESIZE_ALL
			w.cbox_pos = m - w.cbox_grab - {body.x, body.y}
		} else {
			ui.cursor = .RESIZE_NWSE
			w.cbox_w = max(fsz * 8, m.x - w.cbox_grab.x - br.x)
		}
		if !ui.down[0] do w.cbox_drag = 0
	}
	fill_round(br, alpha(th.w_readout, 235), 4)
	stroke_round(br, th.w_readout_border, 4)
	for pc, k in pieces {
		y := br.y + 5 + f32(k) * (fsz + 4)
		if !strings.contains_rune(pc.text, '\t') {
			draw_text(pc.text, br.x + pad, y, cols[pc.line], fsz)
			continue
		}
		// the first cell to the left, the values right-aligned in their columns
		// (the names in their trace's colour, the values in the text's; the header row muted)
		vc := th.muted if cols[pc.line] == th.muted else th.w_text
		cx := br.x + pad
		for cell, ci in strings.split(pc.text, "\t", context.temp_allocator) {
			if ci == 0 do draw_text(cell, cx, y, cols[pc.line], fsz)
			else do draw_text(cell, cx + colw[ci] - text_w(cell, fsz), y, vc, fsz)
			cx += colw[ci] + cgap
		}
	}
	// the resize grip: three short diagonal lines (shapes, not a glyph the font may lack)
	gc := alpha(th.w_text, 110)
	for k in 1 ..= 3 {
		o := f32(k) * 3.5 * ui_scale
		line(
			br.x + br.w - 3 * ui_scale - o, br.y + br.h - 3 * ui_scale, br.x + br.w - 3 * ui_scale,
			br.y + br.h - 3 * ui_scale - o, gc, 1,
		)
	}
}

// The mouse is on the cursor box (or drags it): the plots under it take no clicks.
wave_box_grab: bool

@(private = "file")
// The rows of a table: the .meas results, or the one-point results of the run.
wave_table_rows :: proc(r: ^Run, table: int) -> []Meas_Row {
	if table == TABLE_MEAS do return r.meas_rows[:]
	if table == TABLE_VALUES do return wave_value_rows(r)
	return nil
}

// What a run is shown as at first: its plots, or the table of values of a run that has nothing to
// draw (an operating point).
wave_own_table :: proc(r: ^Run) -> int {
	if r.state != .Done || len(wave_listed_plots(r)) > 0 || len(wave_value_rows(r)) == 0 do return TABLE_NONE
	return TABLE_VALUES
}

// The traces added by hand (V(a)*I(R1)), as rows of the table of values of a run that has nothing
// to draw: first, for those the table does not have.
@(private = "file")
wave_trace_rows :: proc(w: ^Wave_View, r: ^Run, rows: []Meas_Row) -> []Meas_Row {
	if wave_own_table(r) != TABLE_VALUES || w.plot_idx < 0 || w.plot_idx >= len(r.plots) do return rows
	out := make([dynamic]Meas_Row, context.temp_allocator)
	for p in w.panes do if p.fft == nil do trace: for t in p.traces {
		for row in rows do if strings.equal_fold(row.name, t.expr) do continue trace
		res := t.err
		if len(t.y) > 0 && len(t.err) == 0 do res = fmt_eng(t.y[0], t.unit, 5)
		append(&out, Meas_Row{name = t.expr, measure = "trace", result = res, analysis = r.plots[w.plot_idx].name})
	}
	append(&out, ..rows)
	return out[:]
}

// One row per value of each one-point plot (an operating point, the integrated noise).
wave_value_rows :: proc(r: ^Run) -> []Meas_Row {
	out := make([dynamic]Meas_Row, context.temp_allocator)
	for &p, k in r.plots {
		if plot_listed(&p) || op_value_rows(r, k, &out) do continue
		for v in p.vecs do if len(v.re) > 0 {
			append(&out, Meas_Row{
				name = v.name, measure = "value", result = fmt_eng(v.re[0], v.unit, 5), analysis = p.name,
			})
		}
	}
	return out[:]
}

// The heads of a table of results, and a row's cells (draw_meas_table, the PDF's tables).
MEAS_HEADS := [4]string{"Name", "Measurement", "Result", "Analysis"}
meas_cells :: proc(row: Meas_Row) -> []string {
	return slice.clone([]string{row.name, row.measure, row.result, row.analysis}, context.temp_allocator)
}

// A table: one row per result (.meas or one-point).
draw_meas_table :: proc(rows: []Meas_Row, body: Rect, fsz: f32) {
	heads := MEAS_HEADS
	rh := fsz + 8
	cells := make([dynamic][]string, context.temp_allocator)
	for row in rows do append(&cells, meas_cells(row))
	cw := column_widths(heads[:], cells[:], fsz, 24)
	y := body.y + 8
	x := body.x + 8
	for h, c in heads {
		draw_text(h, x, y, th.muted, fsz)
		x += cw[c]
	}
	// the rows under the heads, scrolled with the wheel or the scrollbar when there are more than fit
	area := Rect{body.x, y + rh, body.w, body.y + body.h - y - rh}
	sc := scroll_begin("wave.table", area)
	for row, i in cells {
		ry := area.y + f32(i) * rh - sc
		if ry + rh < area.y || ry > area.y + area.h do continue
		x = body.x + 8
		for s, c in row {
			draw_text(s, x, ry, th.w_text, fsz)
			x += cw[c]
		}
	}
	scroll_end("wave.table", area, f32(len(rows)) * rh + 8)
}

// bar: drawn as a bar of its own (else on the card's header).
draw_wave_header :: proc(d: ^Doc, r: Rect, bar := true) {
	w := &d.wave
	if bar {
		fill(r, mix(th.w_bg, th.bar, 0.6))
		line(r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h - 1, th.border)
	}
	b := r_inset(r, 2)
	fsz := S.w_font_size * ui_scale
	// analysis selector
	listed := wave_listed_plots(&d.run)
	names := make([dynamic]string, context.temp_allocator)
	sel := 0
	for pi, k in listed {
		p := &d.run.plots[pi]
		n := p.name
		family := step_family(&d.run, pi) if S.w_step_runs == .Together else nil
		if len(family) > 0 {
			// a .step run: one entry, "Transient Analysis (50 runs)"
			n = fmt.tprintf("%s (%d runs)", plot_base_name(n), len(family) + 1)
		} else if len(p.file) > 0 && len(d.run.plots) > 1 {
			n = tcat(p.name, " (", base_name(p.file), ")")
		}
		append(&names, n)
		if pi == w.plot_idx || slice.contains(family, w.plot_idx) do sel = k
	}
	if len(names) > 0 {
		cr := cut_left(&b, min(300 * ui_scale, b.w / 3))
		// a pick leaves a table, also for the analysis it was shown over
		if ui.popup_result_id == id_of("wave.plot") && ui.popup_result >= 0 do w.table = TABLE_NONE
		if combo("wave.plot", cr, names[:], &sel) {
			w.plot_idx = listed[sel]
			set_str(&w.plot_kind, plot_kind(&d.run.plots[w.plot_idx]))
			w.dirty = true
			w.auto_x = true
			for &p in w.panes do p.auto_y = true
		}
		cut_left(&b, 6)
	}
	// the tables, next to the analysis: a button each, for the table in place of the plots, and back
	Table_Button :: struct {
		table:          int,
		id, label, tip: string,
	}
	buttons := [?]Table_Button {
		{TABLE_MEAS, "wave.meas", "Measurements", "The .meas results in place of the plots (again: back to the plots)"},
		{
			TABLE_VALUES, "wave.values", "Values",
			"The operating point and other one-point results in place of the plots (again: back to the plots)",
		},
	}
	has_table := false
	for t in buttons {
		if len(wave_table_rows(&d.run, t.table)) == 0 do continue
		has_table = true
		on := w.table == t.table
		if tool_button(t.id, cut_left(&b, text_w(t.label) + 16), t.label, true, on, t.tip) {
			w.table = wave_own_table(&d.run) if on else t.table
		}
		cut_left(&b, 6)
	}
	if len(names) > 0 {
		// a results file: its signals in a list, a pick plots one (or takes it away again)
		if viewer_results_doc(d) && w.table == TABLE_NONE && w.plot_idx >= 0 && w.plot_idx < len(d.run.plots) {
			sigs := plot_signals(&d.run.plots[w.plot_idx])
			items := make([dynamic]string, context.temp_allocator)
			append(&items, "Signals…")
			// a dot for those plotted, a ring for the others (menu_text)
			for s in sigs do append(&items, tcat("✓ " if wave_find_trace(w, s).pane >= 0 else "   ", s))
			k := 0
			if len(sigs) > 0 && combo("wave.signal", cut_left(&b, min(220 * ui_scale, b.w / 3)), items[:], &k) &&
					k > 0 {
				s := sigs[k - 1]
				if at := wave_find_trace(w, s); at.pane >= 0 {
					w.sel = at
					wave_delete_selected(w)
				} else {
					wave_add_trace(w, s, false)
				}
			}
			cut_left(&b, 6)
		}
	} else if bar && !has_table {
		// (in the card's header its subtitle says so)
		text_in(cut_left(&b, 200 * ui_scale), "no results yet", th.muted, 0, fsz)
	}
	tbw :: proc(b: ^Rect, id, label, tip: string, sel := false) -> bool {
		w := text_w(label) + 16
		r := cut_right(b, w)
		cut_right(b, 2)
		return tool_button(id, r, label, true, sel, tip)
	}
	if viewer.on {
		if viewer.linked &&
				tbw(
					&b, "wave.dock", "Dock",
					"Put the waveforms back into the schematic's window (or close this window)",
				) {
			run_action("wave/pop-out")
		}
		fs_label := "Exit full screen" if rl.IsWindowState({.BORDERLESS_WINDOWED_MODE}) else "Full screen"
		if tbw(&b, "wave.full", fs_label, with_keys(fs_label, "view/full-screen")) do run_action("view/full-screen")
	} else {
		if tbw(
			&b, "wave.popout", "Pop out",
			with_keys("Waveforms in their own window, for another monitor or full screen", "wave/pop-out"),
		) {
			run_action("wave/pop-out")
		}
	}
	cut_right(&b, 8)
	// (the keys in the tips: the actions', as shortcuts.edn has them)
	if tbw(&b, "wave.fit", "Fit", with_keys("Show everything (or double-click the plot)", "view/fit")) do wave_fit(w)
	if tbw(&b, "wave.back", "Back", with_keys("Previous zoom", "wave/zoom-back")) do run_action("wave/zoom-back")
	if tbw(&b, "wave.c2", "C2", with_keys("Cursor 2", "wave/cursor2"), w.cursors[1].on) do run_action("wave/cursor2")
	if tbw(&b, "wave.c1", "C1", with_keys("Cursor 1", "wave/cursor1"), w.cursors[0].on) do run_action("wave/cursor1")
	if tbw(
		&b, "wave.pane", "+ Pane", with_keys("Add a plot pane (new probes go to the selected pane)", "wave/add-pane"),
	) {
		run_action("wave/add-pane")
	}
	// a pane of several .step traces: each in a pane of its own
	if wave_pane_splittable(w, wave_menu_pane(w)) &&
			tbw(
				&b, "wave.split", "Split by trace",
				with_keys(
					"Each trace of the selected pane in a pane of its own (a .step trace's runs named at their ends)",
					"wave/split-pane",
				),
			) {
		run_action("wave/split-pane")
	}
	if tbw(&b, "wave.add", "+ Trace", "Add a trace by expression: V(out), I(R1), V(a,b), db(V(out)), V(out)*I(R1) …") {
		dialog_trace(d, -1, -1)
	}
	if w.complex {
		modes := [?]string{"bode", "bode-split", "db", "magnitude", "phase", "real-imag"}
		labels := [?]string{"Bode", "Bode, phase below", "dB", "Magnitude", "Phase", "Real"}
		k := 0
		for m, i in modes do if m == S.w_ac_display do k = i
		cr := cut_right(&b, 150 * ui_scale)
		if combo("wave.acmode", cr, labels[:], &k) {
			set_str(&S.w_ac_display, modes[k])
			w.dirty = true
			for &p in w.panes do p.auto_y = true
		}
	}
}

// The waveforms the menus' picks work on: the shown schematic's (or the viewer's).
@(private = "file")
menu_wave :: proc() -> ^Wave_View {return &doc_circuit(doc()).wave}

// The right-click menu of a trace in the legend (legend_menu_sel).
@(private = "file")
legend_entries :: proc(w: ^Wave_View, pane: int) -> []Menu_Entry {
	trace :: proc() -> ^Trace {
		s := legend_menu_sel
		return &menu_wave().panes[s.pane].traces[s.trace]
	}
	remove :: proc(_: string) {
		menu_wave().sel = legend_menu_sel
		wave_delete_selected(menu_wave())
	}
	items := make([dynamic]Menu_Entry, context.temp_allocator)
	menu_other(&items, "Edit expression…", proc(_: string) {
		dialog_trace(doc_circuit(doc()), legend_menu_sel.pane, legend_menu_sel.trace)
	})
	menu_other(&items, "Hide / show", proc(_: string) {trace().hidden = !trace().hidden})
	menu_other(&items, "Move to a new pane", proc(_: string) {
		e := strings.clone(trace().expr, context.temp_allocator)
		remove("")
		wave_add_pane(menu_wave())
		wave_add_trace(menu_wave(), e, false)
	})
	menu_other(&items, "Cursor 1 on this trace", proc(_: string) {cursor_on_trace(menu_wave(), 0, legend_menu_sel)})
	menu_other(&items, "Cursor 2 on this trace", proc(_: string) {cursor_on_trace(menu_wave(), 1, legend_menu_sel)})
	menu_line(&items)
	menu_other(&items, "Remove", remove, keys = "wave/delete-trace")
	menu_line(&items)
	menu_other(&items, "FFT", proc(_: string) {
		if w := menu_wave(); wave_can_fft(w, legend_menu_sel.pane) do wave_add_fft(w, trace().expr)
	}, enabled = wave_can_fft(w, pane))
	return items[:]
}

// Cursor k on a trace: where it is, or a third (cursor 2: two thirds) along the pane when it was off
// or in another pane.
@(private = "file")
cursor_on_trace :: proc(w: ^Wave_View, k: int, s: Wave_Sel) {
	c := &w.cursors[k]
	if !c.on || c.pane != s.pane {
		wave_axis_swap(w, s.pane)
		a, b := xv(w, w.x0), xv(w, w.x1)
		c.x = xi(w, a + (b - a) * (0.33 if k == 0 else 0.66))
		wave_axis_swap(w, s.pane)
	}
	c.on, c.pane, c.trace, c.run = true, s.pane, s.trace, 0
}

// Places a marker (0) or a cursor (1, 2) where a double-click or right-click was (wave_ctx_pick).
@(private = "file")
place_at_click :: proc(what: int) {
	wave_place(menu_wave(), what, wave_ctx_pane, wave_ctx_trace, wave_ctx_run, wave_ctx_x)
}

// The menu of a double-click on a plot (:double-click :menu).
@(private = "file")
double_click_entries :: proc(w: ^Wave_View, pane, trace, run: int) -> []Menu_Entry {
	name := ""
	if trace >= 0 do name = tcat("  (", trace_run_name(w, &w.panes[pane].traces[trace], run), ")")
	items := make([dynamic]Menu_Entry, context.temp_allocator)
	menu_other(&items, tcat("Marker here", name), proc(_: string) {place_at_click(0)}, keys = "wave/marker")
	menu_other(&items, "Cursor 1 here", proc(_: string) {place_at_click(1)}, keys = "wave/cursor1")
	menu_other(&items, "Cursor 2 here", proc(_: string) {place_at_click(2)}, keys = "wave/cursor2")
	menu_line(&items)
	menu_other(&items, "Fit", proc(_: string) {wave_fit(menu_wave())}, keys = "view/fit")
	return items[:]
}

// The right-click menu of a plot. trace: the one a pick works on (wave_ctx_pick).
@(private = "file")
plot_entries :: proc(w: ^Wave_View, pane, trace: int) -> []Menu_Entry {
	// on the run right-clicked (off again when it is on)
	toggle_cursor :: proc(k: int) {
		if c := &menu_wave().cursors[k]; c.on do c.on = false
		else do place_at_click(k + 1)
	}
	// "✓ " or as wide a space, before the spectrum's settings
	tick :: proc(on: bool, s: string) -> string {return tcat("✓ " if on else "    ", s)}
	// the pane's spectrum, to change a setting of it (nil: the pane has none any more)
	spectrum :: proc() -> ^Fft_Pane {
		w := menu_wave()
		if !pane_is_fft(w, wave_ctx_pane) do return nil
		p := &w.panes[wave_ctx_pane]
		p.auto_y = true
		w.dirty = true
		return p.fft
	}
	items := make([dynamic]Menu_Entry, context.temp_allocator)
	menu_other(&items, "Fit", proc(_: string) {wave_fit(menu_wave())}, keys = "view/fit")
	menu_act(&items, "Previous zoom", "wave/zoom-back")
	menu_other(&items, "Marker here", proc(_: string) {place_at_click(0)}, keys = "wave/marker")
	menu_other(&items, "Cursor 1", proc(_: string) {toggle_cursor(0)}, keys = "wave/cursor1")
	menu_other(&items, "Cursor 2", proc(_: string) {toggle_cursor(1)}, keys = "wave/cursor2")
	menu_line(&items)
	menu_other(&items, "Add trace…", proc(_: string) {dialog_trace(doc_circuit(doc()), -1, -1)})
	menu_act(&items, "Add pane", "wave/add-pane")
	menu_other(&items, "Remove markers", proc(_: string) {clear(&menu_wave().markers)})
	menu_line(&items)
	menu_act(&items, "Remove all traces", "wave/clear"); menu_act(&items, "Export CSV…", "wave/export-csv")
	menu_line(&items)
	if f := w.panes[pane].fft; f != nil {
		menu_other(&items, "FFT window", nil, enabled = false)
		for name, i in FFT_WINDOW_NAMES do menu_other(&items, tick(f.window == i, name), proc(name: string) {
			if f := spectrum(); f != nil do for n, k in FFT_WINDOW_NAMES do if n == name do f.window = k
		}, name)
		menu_line(&items)
		menu_other(&items, tick(w.log_x, "Logarithmic frequency axis"), proc(_: string) {
			if f := spectrum(); f != nil do f.ax.log_x, f.ax.auto_x = !f.ax.log_x, true
		})
		menu_other(&items, tick(f.db, "Amplitude in dB"), proc(_: string) {
			if f := spectrum(); f != nil do f.db = !f.db
		})
		// the time window shown in the time-domain panes now
		menu_other(&items, "FFT of the time range shown now", proc(_: string) {
			w, f := menu_wave(), spectrum()
			if f == nil do return
			f.t0, f.t1 = 0, 0
			if !w.auto_x do f.t0, f.t1 = w.x0, w.x1
		})
	} else {
		menu_other(&items, "FFT", proc(_: string) {
			w := menu_wave()
			if ts := w.panes[wave_ctx_pane].traces; wave_ctx_trace >= 0 && wave_ctx_trace < len(ts) {
				wave_add_fft(w, ts[wave_ctx_trace].expr)
			}
		}, enabled = wave_can_fft(w, pane) && trace >= 0)
	}
	menu_line(&items)
	menu_other(
		&items, "Logarithmic x axis", proc(_: string) {wave_toggle_log_x(menu_wave(), wave_ctx_pane)},
		keys = "wave/log-x", checked = w.log_x,
	)
	menu_other(
		&items, "Logarithmic y axis", proc(_: string) {wave_toggle_log_y(menu_wave(), wave_ctx_pane)},
		keys = "wave/log-y", checked = w.panes[pane].log_y,
	)
	menu_other(
		&items, "Axes…", proc(_: string) {wave_axes_dialog(doc_circuit(doc()), wave_ctx_pane)}, keys = "wave/axes",
	)
	menu_line(&items)
	menu_other(
		&items, "Delete pane", proc(_: string) {wave_request_delete_pane(wave_ctx_pane)}, keys = "wave/delete-pane",
	)
	menu_act(&items, "New waveform tab", "wave/new-tab")
	return items[:]
}

// The mouse pressed in pane pi, on cursor near_cursor's line (-1: on none): a drag begins, a trace is
// picked, or a menu opens.
@(private = "file")
wave_press :: proc(w: ^Wave_View, pi, near_cursor: int) {
	m := ui.mouse
	if ui.pressed[0] {
		w.active = pi
		w.chosen = true
		if ui.double {
			// the trace nearest the mouse gets the marker / cursor
			tr, run := wave_ctx_pick(w, pi, m.y)
			switch S.w_double_click {
			case "marker": wave_place(w, 0, pi, tr, run, wave_mouse_x)
			case "cursor":
				wave_place(
					w, 1 if w.cursors[0].on && !w.cursors[1].on else 2 if w.cursors[0].on else 1, pi, tr, run,
					wave_mouse_x,
				)
			case "fit": wave_fit(w)
			case:
				menu_open("wave.dbl", m.x, m.y, double_click_entries(w, pi, tr, run))
			}
		} else if near_cursor >= 0 {
			w.drag = .Cursor1 if near_cursor == 0 else .Cursor2
		} else {
			w.drag = .Zoom
			w.drag_start = m
			w.drag_pane = pi
			// click on a trace selects it (its run)
			if bt, run := wave_trace_near(w, pi, m.y, 8 * ui_scale); bt >= 0 do w.sel = {pi, bt, run}
		}
	}
	if ui.pressed[2] || (ui.pressed[0] && key_down(.SPACE)) {
		w.drag = .Pan
		w.drag_start = m
		w.drag_pane = pi
		w.drag_x0, w.drag_x1 = w.x0, w.x1
		w.drag_y0, w.drag_y1 = w.panes[pi].y0, w.panes[pi].y1
		wave_push_history(w)
	}
	if ui.pressed[1] {
		w.active = pi
		w.chosen = true
		tr, _ := wave_ctx_pick(w, pi, m.y)
		menu_open("wave.ctx", m.x, m.y, plot_entries(w, pi, tr))
	}
}

// The wheel over pane pi: zoom x about the mouse (Ctrl: y, Shift: pan).
@(private = "file")
wave_wheel :: proc(w: ^Wave_View, pi: int) {
	f := math.pow(S.w_zoom_speed, -f64(ui.wheel))
	p := &w.panes[pi]
	if ui.ctrl {
		pane_zoom_y(p, scr_to_y(p.rect, ui.mouse.y, p.y0, p.y1, p.log_y), f)
	} else if ui.shift {
		a, b := xv(w, w.x0), xv(w, w.x1)
		sh := (b - a) * 0.1 * f64(ui.wheel)
		w.x0, w.x1 = xi(w, a - sh), xi(w, b - sh)
		w.auto_x = false
	} else {
		mx := xv(w, wave_mouse_x)
		a, b := xv(w, w.x0), xv(w, w.x1)
		w.x0 = xi(w, mx - (mx - a) * f)
		w.x1 = xi(w, mx + (b - mx) * f)
		w.auto_x = false
		for &q in w.panes do q.auto_y = true
	}
}

// A box dragged over a pane: it is zoomed to when the button is let go.
@(private = "file")
wave_drag_zoom :: proc(w: ^Wave_View) {
	m := ui.mouse
	pane := w.drag_pane
	if pane < 0 || pane >= len(w.panes) {w.drag = .None; return}
	wave_axis_swap(w, pane)
	defer wave_axis_swap(w, pane)
	plot := w.panes[pane].rect
	a := w.drag_start
	mm := [2]f32{clampf32(m.x, plot.x, plot.x + plot.w), clampf32(m.y, plot.y, plot.y + plot.h)}
	dx, dy := abs(mm.x - a.x), abs(mm.y - a.y)
	// a mostly horizontal drag zooms only x
	only_x := dy < 12 * ui_scale || dy < dx * 0.15
	zr := Rect{min(a.x, mm.x), plot.y if only_x else min(a.y, mm.y), dx, plot.h if only_x else dy}
	if dx > 4 {
		fill(zr, th.w_zoom_box)
		stroke(zr, alpha(th.w_text, 120), 1)
	}
	if !ui.down[0] {
		w.drag = .None
		if dx > 6 {
			wave_push_history(w)
			nx0 := scr_to_x(w, plot, zr.x)
			nx1 := scr_to_x(w, plot, zr.x + zr.w)
			w.x0, w.x1 = nx0, nx1
			w.auto_x = false
			p := &w.panes[pane]
			if !only_x {
				pane_set_y(
					p, scr_to_y(plot, zr.y + zr.h, p.y0, p.y1, p.log_y), scr_to_y(plot, zr.y, p.y0, p.y1, p.log_y),
				)
			} else {
				for &q in w.panes do q.auto_y = true
			}
		} else if dx <= 3 && dy <= 3 {
			if w.sel.pane != pane do w.sel = SEL_NONE
		}
	}
}

@(private = "file")
wave_drag_pan :: proc(w: ^Wave_View) {
	pane := w.drag_pane
	if pane >= len(w.panes) {w.drag = .None; return}
	wave_axis_swap(w, pane)
	defer wave_axis_swap(w, pane)
	plot := w.panes[pane].rect
	dd := ui.mouse - w.drag_start
	a, b := xv(w, w.drag_x0), xv(w, w.drag_x1)
	sh := -f64(dd.x / plot.w) * (b - a)
	w.x0, w.x1 = xi(w, a + sh), xi(w, b + sh)
	w.auto_x = false
	p := &w.panes[pane]
	if p.log_y {
		k := math.pow(10, f64(dd.y / plot.h) * (yv(w.drag_y1, true) - yv(w.drag_y0, true)))
		p.y0, p.y1 = w.drag_y0 * k, w.drag_y1 * k
		p.auto_y = false
	} else {
		ys := f64(dd.y / plot.h) * (w.drag_y1 - w.drag_y0)
		pane_set_y(p, w.drag_y0 + ys, w.drag_y1 + ys)
	}
	ui.cursor = .RESIZE_ALL
	if !ui.down[0] && !ui.down[2] do w.drag = .None
}

@(private = "file")
wave_drag_cursor :: proc(w: ^Wave_View) {
	m := ui.mouse
	k := 0 if w.drag == .Cursor1 else 1
	c := &w.cursors[k]
	wave_axis_swap(w, c.pane)
	defer wave_axis_swap(w, c.pane)
	if c.pane < len(w.panes) {
		plot := w.panes[c.pane].rect
		c.x = scr_to_x(w, plot, clampf32(m.x, plot.x, plot.x + plot.w))
		// snap to a data point
		if S.w_snap && len(w.x) > 0 {
			best, bi := math.INF_F64, -1
			for x, i in w.x do if abs(x - c.x) < best {best = abs(x - c.x); bi = i}
			if bi >= 0 && abs(x_to_scr(w, plot, w.x[bi]) - m.x) < 4 do c.x = w.x[bi]
		}
	}
	ui.cursor = .RESIZE_EW
	if !ui.down[0] do w.drag = .None
}

// The values under the mouse in pane pi, as a tooltip with a line through the pane.
@(private = "file")
wave_hover_readout :: proc(w: ^Wave_View, pi: int) {
	m := ui.mouse
	wave_axis_swap(w, pi)
	defer wave_axis_swap(w, pi)
	p := &w.panes[pi]
	plot := p.rect
	axes := pane_axes(w, p)
	line(m.x, plot.y, m.x, plot.y + plot.h, alpha(th.w_hover, 120), 1)
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, "%s", fmt_eng(wave_mouse_x, w.x_unit, 5))
	// only the run under the mouse (none: no trace's value)
	if w.hover.pane == pi && w.hover.trace >= 0 && w.hover.trace < len(p.traces) {
		t := &p.traces[w.hover.trace]
		run := w.hover.run
		y := trace_run_at(w, t, run, wave_mouse_x)
		hy0, hy1, hlg := trace_y_range(p, axes, t^)
		sy := y_to_scr(plot, y, hy0, hy1, hlg)
		if sy >= plot.y && sy <= plot.y + plot.h {
			rl.DrawCircleV({m.x, sy}, 3.5 * ui_scale, rlc(trace_run_color(p, t, run)))
		}
		fmt.sbprintf(&sb, "\n%s = %s", trace_run_name(w, t, run), fmt_eng(y, t.unit, 5))
		if rx, _, ph, _ := trace_run(w, t, run); ph != nil && ac_bode() {
			fmt.sbprintf(&sb, ", %.2f°", interp(rx, ph, wave_mouse_x))
		}
	}
	// the y value under the mouse
	my := scr_to_y(plot, m.y, p.y0, p.y1, p.log_y)
	fmt.sbprintf(&sb, "\n(mouse y %s", fmt_eng(my, "" if axes.mixed else axes.left, 4))
	if axes.dual do fmt.sbprintf(&sb, ", %s", fmt_eng(scr_to_y(plot, m.y, p.r0, p.r1), axes.right, 4))
	fmt.sbprintf(&sb, ")")
	ui.tip = strings.to_string(sb)
	if ui.tip_id != id_of("wave.hover") {
		ui.tip_id = id_of("wave.hover")
		ui.tip_since = ui.time - S.tooltip_delay
	}
}

@(private = "file")
wave_interact :: proc(d: ^Doc, w: ^Wave_View) {
	m := ui.mouse
	pi := wave_mouse_pane
	// the mouse on the cursor box: the plots under it take no clicks or wheel
	if wave_box_grab do pi = -1
	wave_box_grab = false
	leg := legend_menu_sel
	menu_run("wave.leg", leg.pane < len(w.panes) && leg.trace < len(w.panes[leg.pane].traces))
	menu_run("wave.dbl")
	menu_run("wave.ctx", wave_ctx_pane < len(w.panes))
	// a menu pick above may have taken panes away (Remove of a pane's last trace, Clear): the
	// pane found under the mouse before it may be gone
	if pi >= len(w.panes) do pi = -1
	// the pane under the mouse works on its own axis (spectrum panes)
	wave_axis_swap(w, pi)
	// cursor drags
	near_cursor := -1
	if pi >= 0 {
		plot := w.panes[pi].rect
		for k in 0 ..< 2 {
			c := w.cursors[k]
			if !c.on || c.pane != pi do continue
			if abs(x_to_scr(w, plot, c.x) - m.x) < 5 * ui_scale do near_cursor = k
		}
	}
	if w.drag == .None && near_cursor >= 0 && pi >= 0 do ui.cursor = .RESIZE_EW
	if pi >= 0 && w.drag == .None && mouse_free() {
		wave_press(w, pi, near_cursor)
		if ui.wheel != 0 do wave_wheel(w, pi)
	}
	wave_axis_swap(w, pi)
	switch w.drag {
	case .Zoom: wave_drag_zoom(w)
	case .Pan: wave_drag_pan(w)
	case .Cursor1, .Cursor2: wave_drag_cursor(w)
	case .None:
	}
	// the run under the mouse (drawn thick in the next frame), and the hover readout
	w.hover = SEL_NONE
	if pi >= 0 && w.drag == .None && mouse_free() && near_cursor < 0 {
		if ht, hr := wave_trace_near(w, pi, m.y, 12 * ui_scale); ht >= 0 do w.hover = {pi, ht, hr}
		if S.w_hover_readout do wave_hover_readout(w, pi)
	}
}

wave_ctx_pane: int
wave_ctx_x: f64
wave_ctx_trace := -1
wave_ctx_run: int

// The trace and run a double-click or right-click at screen height y in pane pi works on (the
// one nearest, else the selected one, else the first), kept for the menu's pick.
@(private = "file")
wave_ctx_pick :: proc(w: ^Wave_View, pi: int, y: f32) -> (tr, run: int) {
	tr, run = wave_trace_near(w, pi, y, 24 * ui_scale)
	if tr < 0 && w.sel.pane == pi do tr, run = w.sel.trace, w.sel.run
	if tr < 0 && len(w.panes[pi].traces) > 0 do tr, run = 0, 0
	wave_ctx_pane, wave_ctx_x, wave_ctx_trace, wave_ctx_run = pi, wave_mouse_x, tr, run
	return
}

// The visible trace of a pane, and its run (Cursor.run), whose curve passes nearest the screen
// height y at the mouse's x (within tol pixels); trace -1: none. With a trace in focus
// (wave_focus) the faded ones take no part.
wave_trace_near :: proc(w: ^Wave_View, pane: int, y: f32, tol: f32) -> (trace, run: int) {
	if pane < 0 || pane >= len(w.panes) do return -1, 0
	p := &w.panes[pane]
	plot := p.rect
	axes := pane_axes(w, p)
	focus := wave_focus(w, pane)
	best := tol
	trace = -1
	for &t, ti in p.traces {
		ty0, ty1, tlg := trace_y_range(p, axes, t)
		if t.y == nil || t.hidden || ty1 == ty0 || (focus >= 0 && ti != focus && t.varies) do continue
		for k in 0 ..< trace_run_count(&t) {
			_, _, _, lab := trace_run(w, &t, k)
			if !wave_run_shown(w, lab) do continue
			sy := y_to_scr(plot, trace_run_at(w, &t, k, wave_mouse_x), ty0, ty1, tlg)
			if abs(sy - y) < best {best = abs(sy - y); trace, run = ti, k}
		}
	}
	return
}

// The trace of pane pi in focus: the selected one when its .step runs are named (the other
// stepped traces fade, its runs are labelled at their ends); -1: none.
wave_focus :: proc(w: ^Wave_View, pi: int) -> int {
	if w.sel.pane != pi || pi < 0 || pi >= len(w.panes) || w.sel.trace < 0 || w.sel.trace >= len(w.panes[pi].traces) {
		return -1
	}
	return w.sel.trace if runs_named(&w.panes[pi].traces[w.sel.trace]) else -1
}

// Puts a marker (what = 0) or cursor 1 / 2 (what = 1 / 2) on a trace's run at x.
wave_place :: proc(w: ^Wave_View, what: int, pane, trace, run: int, x: f64) {
	if pane < 0 || pane >= len(w.panes) || trace < 0 || trace >= len(w.panes[pane].traces) do return
	if what == 0 {
		append(&w.markers, Marker{pane = pane, trace = trace, run = run, x = x})
		return
	}
	c := &w.cursors[what - 1]
	c.on = true
	c.pane = pane
	c.trace = trace
	c.run = run
	c.x = x
	w.sel = {pane, trace, run}
}

// The run a marker or cursor at the mouse goes on in pane pi: the one under the mouse, else the
// selected one, else the first trace's.
wave_run_at_mouse :: proc(w: ^Wave_View, pi: int) -> (trace, run: int) {
	if w.hover.pane == pi && w.hover.trace >= 0 do return w.hover.trace, w.hover.run
	if w.sel.pane == pi && w.sel.trace >= 0 do return w.sel.trace, w.sel.run
	return 0, 0
}

// ---------------------------------------------------------------------------
// Saved with the schematic: {:plot "tran" :panes [["V(out)" "I(R1)"] ["V(in)"]]}. A spectrum
// pane is a map: {:fft ["V(in)"] :t0 0 :t1 0 :window :hann :db true :log true}. A hidden trace has
// :hidden after it (["V(out)" :hidden "I(R1)"]), and :hidden-runs ["R=1k"] are the .step runs not
// shown. One view (a tab: with its :name); the tabs of a schematic: doc_waves_save (wave_tabs.odin).
// handover: for the waveforms' other window, with all the view shows (:view, wave_handover.odin).

wave_save_setup :: proc(w: ^Wave_View, name := "", handover := false) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "{:plot ")
	strings.write_string(&b, edn_quoted(w.plot_kind))
	strings.write_string(&b, " :panes [")
	for p, i in w.panes {
		if len(p.traces) == 0 && !handover do continue
		if i > 0 do strings.write_byte(&b, ' ')
		// a pane with axis settings is a map ({:traces [...] :log-y true …}), else its traces
		axis := p.log_y || p.y_step > 0 || p.y_fixed
		if p.fft != nil do strings.write_string(&b, "{:fft ")
		else if axis do strings.write_string(&b, "{:traces ")
		strings.write_byte(&b, '[')
		for t, k in p.traces {
			if k > 0 do strings.write_byte(&b, ' ')
			strings.write_string(&b, edn_quoted(t.expr))
			if t.hidden do strings.write_string(&b, " :hidden")
		}
		strings.write_byte(&b, ']')
		if axis {
			if p.log_y do strings.write_string(&b, " :log-y true")
			if p.y_step > 0 do fmt.sbprintf(&b, " :y-step %.12g", p.y_step)
			if p.y_fixed do fmt.sbprintf(&b, " :y [%.12g %.12g]", p.y0, p.y1)
		}
		if f := p.fft; f != nil {
			fmt.sbprintf(
				&b, " :t0 %.12g :t1 %.12g :window :%s :db %v :log %v}", f.t0, f.t1, FFT_WINDOWS[f.window], f.db,
				f.ax.log_x,
			)
		} else if axis do strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "]")
	if w.x_scale != 0 do fmt.sbprintf(&b, " :x-scale :%s", "linear" if w.x_scale == 1 else "log")
	if w.x_step > 0 do fmt.sbprintf(&b, " :x-step %.12g", w.x_step)
	if len(w.run_hidden) > 0 {
		strings.write_string(&b, " :hidden-runs [")
		for s, i in w.run_hidden {
			if i > 0 do strings.write_byte(&b, ' ')
			strings.write_string(&b, edn_quoted(s))
		}
		strings.write_byte(&b, ']')
	}
	if handover do fmt.sbprintf(&b, " :view %s", wave_view_state(w))
	if len(name) > 0 do fmt.sbprintf(&b, " :name %s", edn_quoted(name))
	strings.write_string(&b, "}")
	return strings.to_string(b)
}

wave_load_setup :: proc(w: ^Wave_View, text: string) {
	if len(strings.trim_space(text)) == 0 do return
	v, err := edn_parse(text, context.temp_allocator)
	if len(err) > 0 || v.kind != .Map do return
	wave_clear_panes(w)
	w.next_color = 0
	set_str(&w.plot_kind, edn_str(v, "plot"))
	if pv, ok := edn_get(v, "panes"); ok && edn_is_coll(pv) {
		for pane in pv.items {
			p := Pane{auto_y = true}
			list := pane
			if pane.kind == .Map {
				// axis settings (any pane)
				p.log_y = edn_bool(pane, "log-y", false)
				if st, has := edn_get(pane, "y-step"); has && edn_is_num(st) do p.y_step = edn_num(st)
				if yr, has := edn_get(pane, "y"); has && edn_is_coll(yr) && len(yr.items) == 2 &&
						edn_is_num(yr.items[0]) && edn_is_num(yr.items[1]) {
					p.y0, p.y1, p.y_fixed = edn_num(yr.items[0]), edn_num(yr.items[1]), true
				}
				if !edn_has(pane, "fft") {
					tl, has_tr := edn_get(pane, "traces")
					if !has_tr || !edn_is_coll(tl) do continue
					list = tl
				}
			}
			if pane.kind == .Map && edn_has(pane, "fft") {
				fl, _ := edn_get(pane, "fft")
				if !edn_is_coll(fl) do continue
				list = fl
				// what the file leaves out comes from settings.edn
				f := fft_pane_new()
				if t0, has := edn_get(pane, "t0"); has && edn_is_num(t0) do f.t0 = edn_num(t0)
				if t1, has := edn_get(pane, "t1"); has && edn_is_num(t1) do f.t1 = edn_num(t1)
				if k := fft_window_index(edn_str(pane, "window")); k >= 0 do f.window = k
				f.db = edn_bool(pane, "db", f.db)
				f.ax.log_x = edn_bool(pane, "log", f.ax.log_x)
				p.fft = f
			} else if pane.kind != .Map && !edn_is_coll(pane) do continue
			for t in list.items {
				if t.kind == .String do pane_add_trace(w, &p, t.s)
				else if t.kind == .Keyword && t.s == "hidden" && len(p.traces) > 0 {
					p.traces[len(p.traces) - 1].hidden = true
				}
			}
			append(&w.panes, p)
		}
	}
	if len(w.panes) == 0 do append(&w.panes, Pane{auto_y = true})
	switch edn_str(v, "x-scale") {
	case "linear": w.x_scale = 1
	case "log": w.x_scale = 2
	case: w.x_scale = 0
	}
	wave_runs_show_all(w)
	if hl, has := edn_get(v, "hidden-runs"); has && edn_is_coll(hl) {
		for r in hl.items do if r.kind == .String && wave_run_shown(w, r.s) do wave_run_toggle(w, r.s)
	}
	w.x_step = 0
	if st, has := edn_get(v, "x-step"); has && edn_is_num(st) do w.x_step = edn_num(st)
	if state, has := edn_get(v, "view"); has do wave_view_state_load(w, state)
	w.dirty = true
}

// CSV of the shown traces.
wave_export_csv :: proc(w: ^Wave_View, path: string) -> bool {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, edn_quoted(w.x_name))
	cols := make([dynamic][]f64, context.temp_allocator)
	// spectra have a frequency axis of their own: not in this table
	for p in w.panes do if p.fft == nil do for t in p.traces {
		if t.y == nil do continue
		fmt.sbprintf(&b, ",%s", edn_quoted(t.expr))
		append(&cols, t.y)
		if t.ph != nil {
			fmt.sbprintf(&b, ",%s", edn_quoted(tcat("ph(", t.expr, ")")))
			append(&cols, t.ph)
		}
	}
	strings.write_byte(&b, '\n')
	for x, i in w.x {
		fmt.sbprintf(&b, "%.12g", x)
		for c in cols do fmt.sbprintf(&b, ",%.12g", c[i] if i < len(c) else math.nan_f64())
		strings.write_byte(&b, '\n')
	}
	return write_text(path, strings.to_string(b))
}

// ---------------------------------------------------------------------------
// The axes of a pane: range, tick spacing and log scale (right-click › Axes…)

// Pane pn's x axis between linear and logarithmic (a spectrum pane has its own; the others share one).
wave_toggle_log_x :: proc(w: ^Wave_View, pn: int) {
	if pn < 0 || pn >= len(w.panes) do return
	wave_axis_swap(w, pn)
	if pane_is_fft(w, pn) {
		w.log_x = !w.log_x
	} else {
		w.x_scale = 1 if w.log_x else 2
		w.dirty = true
	}
	w.auto_x = true
	wave_axis_swap(w, pn)
}

wave_toggle_log_y :: proc(w: ^Wave_View, pn: int) {
	if pn < 0 || pn >= len(w.panes) do return
	w.panes[pn].log_y = !w.panes[pn].log_y
	w.panes[pn].y_fixed = false
	w.panes[pn].auto_y = true
}

// The pane the Waveforms menu works on: the active one.
wave_menu_pane :: proc(w: ^Wave_View) -> int {return clamp(w.active, 0, max(0, len(w.panes) - 1))}

wave_axes_dialog :: proc(d: ^Doc, pn: int) {
	w := &d.wave
	if pn < 0 || pn >= len(w.panes) do return
	dl := &app.dlg
	dl.axes.pane = pn
	for &f in dl.axes.f do set_str(&f, "")
	num :: proc(v: f64) -> string {return fmt.tprintf("%.6g", v)}
	wave_axis_swap(w, pn)
	if !w.auto_x {set_str(&dl.axes.f[0], num(w.x0)); set_str(&dl.axes.f[1], num(w.x1))}
	if w.x_step > 0 do set_str(&dl.axes.f[2], num(w.x_step))
	dl.axes.logx = w.log_x
	wave_axis_swap(w, pn)
	p := &w.panes[pn]
	if !p.auto_y {set_str(&dl.axes.f[3], num(p.y0)); set_str(&dl.axes.f[4], num(p.y1))}
	if p.y_step > 0 do set_str(&dl.axes.f[5], num(p.y_step))
	dl.axes.logy = p.log_y
	dl.axes.logx0 = dl.axes.logx
	set_str(&dl.text, "")
	dialog_open(.Axes)
}

// Applies the Axes dialog; "" when done, else what is wrong.
wave_axes_apply :: proc(d: ^Doc) -> string {
	w := &d.wave
	dl := &app.dlg
	pn := dl.axes.pane
	if pn < 0 || pn >= len(w.panes) do return ""
	Val :: struct {v: f64, set: bool}
	get :: proc(s: string, what: string, err: ^string) -> Val {
		t := strings.trim_space(s)
		if len(t) == 0 do return {}
		v, ok := parse_eng(t)
		if !ok && len(err^) == 0 do err^ = fmt.tprintf("%s: \"%s\" is not a number (e.g. 10k, 2.5m, 1e-3)", what, t)
		return {v, ok}
	}
	err := ""
	ax := &dl.axes
	x0, x1, xs := get(ax.f[0], "x from", &err), get(ax.f[1], "x to", &err), get(ax.f[2], "x tick spacing", &err)
	y0, y1, ys := get(ax.f[3], "y from", &err), get(ax.f[4], "y to", &err), get(ax.f[5], "y tick spacing", &err)
	if len(err) > 0 do return err
	if x0.set != x1.set || y0.set != y1.set do return "give both ends of a range, or leave both empty (automatic)"
	if x0.set && x1.v <= x0.v do return "x: \"to\" must be above \"from\""
	if y0.set && y1.v <= y0.v do return "y: \"to\" must be above \"from\""
	if dl.axes.logx && x0.set && x0.v <= 0 do return "a logarithmic x axis starts above 0"
	if dl.axes.logy && y0.set && y0.v <= 0 do return "a logarithmic y axis starts above 0"
	if (xs.set && xs.v <= 0) || (ys.set && ys.v <= 0) do return "a tick spacing is above 0 (or empty: automatic)"
	wave_push_history(w)
	wave_axis_swap(w, pn)
	if dl.axes.logx != dl.axes.logx0 {
		if pane_is_fft(w, pn) do w.log_x = dl.axes.logx
		else {
			w.x_scale = 2 if dl.axes.logx else 1
			w.dirty = true
		}
	}
	w.x_step = xs.v if xs.set else 0
	if x0.set {
		w.x0, w.x1 = x0.v, x1.v
		w.auto_x = false
	} else do w.auto_x = true
	wave_axis_swap(w, pn)
	p := &w.panes[pn]
	p.log_y = dl.axes.logy
	p.y_step = ys.v if ys.set else 0
	if y0.set {
		p.auto_y = true // the right axis and the phase fitted afresh, then the left axis as given
		p.y0, p.y1 = y0.v, y1.v
		p.y_fixed = true
	} else {
		p.y_fixed = false
		p.auto_y = true
	}
	for &q in w.panes do if !q.y_fixed do q.auto_y = true
	return ""
}
