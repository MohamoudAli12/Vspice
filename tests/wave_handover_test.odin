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

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:testing"
import C "../src"

// The waveforms popped out into their own window and docked again show what they showed: every
// field of the view goes along (wave_handover.odin) or is in WORKED_OUT.

// The fields worked out anew from the run, or only of the moment (the mouse), so not handed over.
// A field added is in neither list: decide which it is.
@(private = "file")
WORKED_OUT := []string {
	"Wave_View.grown", "Wave_View.x_plot", "Wave_View.x_cap", "Wave_View.swapped", "Wave_View.dirty",
	"Wave_View.hover", "Wave_View.drag", "Wave_View.drag_start", "Wave_View.drag_pane", "Wave_View.drag_y0",
	"Wave_View.drag_y1", "Wave_View.cbox_drag", "Wave_View.cbox_grab", "X_Axis.x", "X_Axis.x_name", "X_Axis.x_unit",
	"X_Axis.complex", "X_Axis.drag_x0", "X_Axis.drag_x1", "Pane.rect", "Trace.y", "Trace.ph", "Trace.unit", "Trace.err",
	"Trace.runs", "Trace.varies", "Trace.label", "Trace.plot", "Trace.y_cap", "Trace.mm", "Trace.mm_ph", "Fft_Pane.df",
	"Fft_Pane.n", "Fft_Pane.w0", "Fft_Pane.w1",
}

@(private = "file")
HANDED_OVER := []string {
	"Wave_View.panes", "Wave_View.active", "Wave_View.chosen", "Wave_View.plot_idx", "Wave_View.plot_kind",
	"Wave_View.table", "Wave_View.axis", "Wave_View.cursors", "Wave_View.markers", "Wave_View.sel",
	"Wave_View.next_color", "Wave_View.run_hidden", "Wave_View.cbox_set", "Wave_View.cbox_pos", "Wave_View.cbox_w",
	"X_Axis.log_x", // (the shared axis's from x_scale and the run)
	"X_Axis.x_scale", "X_Axis.x_step", "X_Axis.auto_x", "X_Axis.x0", "X_Axis.x1", "X_Axis.history", "Pane.traces",
	"Pane.auto_y", "Pane.y0", "Pane.y1", "Pane.r0", "Pane.r1", "Pane.p0", "Pane.p1", "Pane.log_y", "Pane.y_fixed",
	"Pane.y_step", "Pane.fft", "Trace.expr", "Trace.color", "Trace.hidden", "Fft_Pane.ax", "Fft_Pane.t0",
	"Fft_Pane.t1", "Fft_Pane.window", "Fft_Pane.db", "Cursor.on", "Cursor.x", "Cursor.pane", "Cursor.trace",
	"Cursor.run", "Marker.pane", "Marker.trace", "Marker.run", "Marker.x", "Wave_Sel.pane", "Wave_Sel.trace",
	"Wave_Sel.run",
}

@(test)
handover_knows_every_field :: proc(t: ^testing.T) {
	types := []typeid{C.Wave_View, C.X_Axis, C.Pane, C.Trace, C.Fft_Pane, C.Cursor, C.Marker, C.Wave_Sel}
	n := 0
	for id in types do for f in reflect.struct_field_names(id) {
		name := fmt.tprintf("%v.%s", id, f)
		if i := strings.last_index(name[:len(name) - len(f) - 1], "."); i >= 0 do name = name[i + 1:]
		n += 1
		testing.expectf(
			t, slice.contains(WORKED_OUT, name) != slice.contains(HANDED_OVER, name),
			"%s: hand it over to the waveforms' other window (wave_handover.odin), or put it in WORKED_OUT", name,
		)
	}
	testing.expect_value(t, n, len(WORKED_OUT) + len(HANDED_OVER)) // (no name of a field that is gone)
}

// Where two views differ in what is handed over ("" nowhere), field by field, so that it does not
// rest on what the handover itself writes. Fields that mean nothing now are left out: the range of
// an automatic axis, a cursor that is off.
@(private = "file")
differ :: proc(a, b: any, path: string) -> string {
	info := reflect.type_info_base(type_info_of(a.id))
	#partial switch v in info.variant {
	case reflect.Type_Info_Struct:
		skip: []string
		switch s in a {
		case C.X_Axis: if s.auto_x do skip = {"x0", "x1"}
		case C.Pane:
			if s.auto_y do skip = {"r0", "r1", "p0", "p1"}
			if s.auto_y && !s.y_fixed do skip = {"y0", "y1", "r0", "r1", "p0", "p1"}
		case C.Cursor: if !s.on do skip = {"x", "pane", "trace", "run"}
		case C.Wave_View: if !s.cbox_set do skip = {"cbox_pos", "cbox_w"}
		}
		type_name := fmt.tprintf("%v", a.id)
		type_name = type_name[strings.last_index(type_name, ".") + 1:]
		for f in reflect.struct_field_names(a.id) {
			name := strings.concatenate({type_name, ".", f}, context.temp_allocator)
			if slice.contains(WORKED_OUT, name) || slice.contains(skip, f) do continue
			// (worked out from x_scale when the run is evaluated; a spectrum's is its own)
			if name == "X_Axis.log_x" && !strings.contains(path, "fft") do continue
			at := strings.concatenate({path, ".", f}, context.temp_allocator)
			d := differ(reflect.struct_field_value_by_name(a, f), reflect.struct_field_value_by_name(b, f), at)
			if len(d) > 0 do return d
		}
		return ""
	case reflect.Type_Info_Dynamic_Array, reflect.Type_Info_Array:
		if reflect.length(a) != reflect.length(b) {
			return fmt.tprintf("%s: %d and %d", path, reflect.length(a), reflect.length(b))
		}
		for i in 0 ..< reflect.length(a) {
			d := differ(reflect.index(a, i), reflect.index(b, i), fmt.tprintf("%s[%d]", path, i))
			if len(d) > 0 do return d
		}
		return ""
	case reflect.Type_Info_Pointer:
		if reflect.is_nil(a) || reflect.is_nil(b) {
			return "" if reflect.is_nil(a) == reflect.is_nil(b) else fmt.tprintf("%s: nil", path)
		}
		return differ(reflect.deref(a), reflect.deref(b), path)
	case reflect.Type_Info_Float:
		x, _ := reflect.as_f64(a)
		y, _ := reflect.as_f64(b)
		if math.is_nan(x) && math.is_nan(y) || abs(x - y) <= 1e-11 * max(abs(x), abs(y)) do return ""
	case:
		if fmt.tprint(a) == fmt.tprint(b) do return ""
	}
	return fmt.tprintf("%s: %v and %v", path, a, b)
}

@(private = "file")
doc_new :: proc() -> ^C.Doc {
	d := new(C.Doc)
	C.wave_init(&d.wave)
	return d
}

@(private = "file")
doc_del :: proc(d: ^C.Doc) {
	C.wave_free(&d.wave)
	C.wave_tabs_free(d)
	free(d)
}

// Something a user does to the waveforms, at random.
@(private = "file")
act :: proc(d: ^C.Doc) -> string {
	EXPRS := []string{"V(out)", "V(in)", "I(R1)", "Id(M1)", "V(a)/V(b)",
		`V("odd \ name")`, "db(V(µ))", "V({x})", ":hidden"}
	RUNS := []string{"R=1k", "R=2.2k", "vgs=4", `a="b c"`, "temp=-40", "run 7"}
	w := &d.wave
	some :: proc() -> f64 {
		return (rand.float64() - 0.5) * math.pow(10, f64(rand.int_max(24) - 14))
	}
	pi := rand.int_max(max(1, len(w.panes)))
	n := len(w.panes[pi].traces) if pi < len(w.panes) else 0
	tr := rand.int_max(max(1, n))
	k := rand.int_max(24)
	switch k {
	case 0, 1, 2: C.wave_add_trace(w, EXPRS[rand.int_max(len(EXPRS))], rand.int_max(3) == 0)
	case 3: C.wave_add_pane(w)
	case 4: C.wave_add_fft(w, EXPRS[rand.int_max(len(EXPRS))])
	case 5: if rand.int_max(3) == 0 do C.wave_delete_pane(w, pi)
	case 6:
		if n > 0 do w.sel = {pi, tr, rand.int_max(3)}
		C.wave_delete_selected(w)
	case 7: C.wave_split_pane(w, pi)
	case 8, 9: C.wave_run_toggle(w, RUNS[rand.int_max(len(RUNS))])
	case 10: if n > 0 do w.panes[pi].traces[tr].hidden = !w.panes[pi].traces[tr].hidden
	case 11: C.wave_toggle_cursor(w, rand.int_max(2))
	case 12: C.wave_place(w, rand.int_max(3), pi, tr, rand.int_max(4), some())
	case 13: if n > 0 do w.sel = {pi, tr, rand.int_max(4)}
	case 14: w.active, w.chosen = pi, rand.int_max(2) == 0
	case 15, 16:
		// a zoom
		C.wave_push_history(w)
		p := &w.panes[pi]
		w.x0 = some()
		w.x1 = w.x0 + abs(some()) + abs(w.x0) * 1e-3 + 1e-30
		w.auto_x = false
		p.y0, p.y1, p.r0, p.r1, p.p0, p.p1 = some(), some(), some(), some(), some(), some()
		p.auto_y = false
		if p.fft != nil do p.fft.ax.x0, p.fft.ax.x1, p.fft.ax.auto_x = 1, 1e3 + abs(some()), false
	case 17: C.wave_zoom_back(w)
	case 18: C.wave_fit(w)
	case 19:
		// the Axes dialog
		p := &w.panes[pi]
		w.x_scale, w.x_step = u8(rand.int_max(3)), abs(some()) if rand.int_max(2) == 0 else 0
		p.log_y, p.y_step = rand.int_max(2) == 0, abs(some()) if rand.int_max(2) == 0 else 0
		p.y_fixed = rand.int_max(2) == 0
		p.auto_y = true
		if p.y_fixed do p.y0, p.y1 = -abs(some()), abs(some())
	case 20:
		w.cbox_set = rand.int_max(3) > 0
		w.cbox_pos, w.cbox_w = {f32(rand.int_max(900)), f32(rand.float64() * 500)}, f32(80 + rand.int_max(300))
	case 21: w.table, w.plot_idx = rand.int_max(3), rand.int_max(5) - 1
	case 22:
		if rand.int_max(2) == 0 do C.wave_tab_new(d)
		else do C.wave_tab_show(d, rand.int_max(C.wave_tab_count(d)))
	case 23:
		if rand.int_max(3) == 0 do C.wave_tab_close(d, rand.int_max(C.wave_tab_count(d)))
		if f := w.panes[pi].fft if pi < len(w.panes) else nil; f != nil {
			f.t0, f.t1, f.window, f.db = 1e-6, 2e-6, rand.int_max(len(C.FFT_WINDOWS)), !f.db
			f.ax.log_x, f.ax.x_step = !f.ax.log_x, 250
		}
	}
	return fmt.tprintf("%d(%d,%d)", k, pi, tr)
}

@(private = "file")
docs_differ :: proc(a, b: ^C.Doc) -> string {
	if len(a.wave_tabs) != len(b.wave_tabs) || a.wave_tab != b.wave_tab do return "tabs"
	for i in 0 ..< C.wave_tab_count(a) {
		if len(a.wave_tabs) > 0 && a.wave_tabs[i].name != b.wave_tabs[i].name do return "a tab's name"
		va := &a.wave if i == a.wave_tab else &a.wave_tabs[i].view
		vb := &b.wave if i == b.wave_tab else &b.wave_tabs[i].view
		if d := differ(va^, vb^, fmt.tprintf("tab %d", i)); len(d) > 0 do return d
	}
	return ""
}

// Random waveforms popped out, changed there, docked, changed here … : at each step both windows
// have the same.
@(test)
handover_fuzz :: proc(t: ^testing.T) {
	setup()
	rand.reset(20261228)
	for round in 0 ..< 400 {
		here, there := doc_new(), doc_new()
		done := strings.builder_make(context.temp_allocator)
		for step in 0 ..< 12 {
			for _ in 0 ..< 1 + rand.int_max(10) {
				strings.write_byte(&done, ' ')
				strings.write_string(&done, act(here))
			}
			strings.write_string(&done, " |")
			text := strings.clone(C.doc_waves_save(here, handover = true), context.temp_allocator)
			C.doc_waves_load(there, text)
			if d := docs_differ(here, there); len(d) > 0 {
				testing.expectf(
					t, false, "round %d, step %d: %s\nafter%s\n%s", round, step, d, strings.to_string(done), text,
				)
				return
			}
			again := C.doc_waves_save(there, handover = true)
			if again != text {
				testing.expectf(t, false, "round %d: sent back it is another:\n%s\n%s", round, text, again)
				return
			}
			// what the schematic's file keeps has the setup only
			if strings.contains(C.doc_waves_save(here), ":view") {
				testing.expect(t, false, "the file has the zoom and cursors")
				return
			}
			here, there = there, here
		}
		doc_del(here)
		doc_del(there)
		free_all(context.temp_allocator)
	}
}

// A setup damaged at random (a file edited by hand): no crash, and nothing points outside the view.
@(test)
handover_damaged :: proc(t: ^testing.T) {
	setup()
	rand.reset(7)
	for _ in 0 ..< 3000 {
		d, e := doc_new(), doc_new()
		for _ in 0 ..< 12 do act(d)
		text := transmute([]u8)strings.clone(C.doc_waves_save(d, handover = true), context.temp_allocator)
		for _ in 0 ..< 1 + rand.int_max(6) {
			BYTES := "0123456789-.e[]{}\" :nil"
			text[rand.int_max(len(text))] = BYTES[rand.int_max(len(BYTES))]
		}
		if rand.int_max(8) == 0 do text = text[:rand.int_max(len(text))]
		C.doc_waves_load(e, string(text))
		w := &e.wave
		ok := len(w.panes) > 0 && w.active >= 0 && w.active < len(w.panes) && w.plot_idx >= -1
		on :: proc(w: ^C.Wave_View, pane, trace: int) -> bool {
			return pane >= 0 && pane < len(w.panes) && trace < len(w.panes[pane].traces)
		}
		for m in w.markers do if m.trace < 0 || m.run < 0 || !on(w, m.pane, m.trace) do ok = false
		for c in w.cursors do if c.on && (c.run < 0 || !on(w, c.pane, c.trace)) do ok = false
		if w.sel.pane >= 0 && !on(w, w.sel.pane, w.sel.trace) do ok = false
		if !ok {
			testing.expectf(t, false, "points outside the view: %s", string(text))
			return
		}
		for _ in 0 ..< 6 do act(e) // it can still be worked with
		doc_del(d)
		doc_del(e)
		free_all(context.temp_allocator)
	}
}
