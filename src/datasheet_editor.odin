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
import "core:log"
import "core:math"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"

// The datasheet model editor (File › Model from datasheet…): a device's model made from its
// datasheet (datasheet_model.odin: the sheet and the devices), in a tab beside the schematics
// (editor_tab.odin). On the left the datasheet's values and its curves; in the middle the
// selected curve – the picture of the datasheet's graph it was read from (digitize.odin), its
// axes set by two known points each, its lines traced or clicked on it, or typed in the table –
// with the model drawn over it once fitted; on the right the curve's conditions and points,
// and the fit's report. "Make model" fits, writes <name>.lib beside the sheet and adds it to
// the library with symbols. The sheet is a .datasheet.edn file: File › Open opens it here.

Dsed_Mode :: enum u8 {Points, X1, X2, Y1, Y2}

Dsed :: struct {
	using tab:     Editor_Tab, // active, shown, dirty, confirm, msg
	path:          string, // the .datasheet.edn ("" not saved yet)
	sheet:         Datasheet,
	sel:           int, // -1: the values, else a curve
	report:        string, // the fit's report (lines)
	check:         string, // the simulators' check
	fit_ok:        bool, // the model fits the sheet as it is now
	mode:          Dsed_Mode,
	// the picture of the selected curve
	tex:           rl.Texture2D,
	tex_file:      string, // the path it was loaded from ("" none)
	tex_ok:        bool,
	pix:           []rl.Color, // the picture's pixels, for tracing a line (row by row)
	pix_w, pix_h:  int,
	trace:         bool, // a click traces the line under it (else adds a point)
	zoom:          f32,
	off:           [2]f32,
	fitted_view:   bool,
	panning:       bool,
	drag_pt:       int,
	pts_text:      string, // the points as the table shows them
	pts_for:       int, // the curve pts_text was made for (-2: remake)
	busy:          string, // a long step waiting for the next frame ("check", "make")
}

@(private = "file")
dsed_none: Dsed

// The current sheet's editor: the one shown, or shown last (dsed_none, not active: none).
dsed: ^Dsed = &dsed_none

// The curve kinds of the open "Add a curve" menu, in its order.
@(private = "file")
dsed_menu_curves: [dynamic]Curve_Kind

@(private = "file")
set_msg :: proc(m: string, err := false) {editor_msg(&dsed.tab, m, err)}

// ---------------------------------------------------------------------------
// Open, save, close

// The tab a sheet's file is open in.
@(private = "file")
dsed_of :: proc(path: string) -> ^Editor_Tab {
	for t in editors do if t.kind == .Datasheet && len(path) > 0 && (^Dsed)(t).path == path do return t
	return nil
}

// A sheet's rows for the table: its device's values in their order (as a datasheet lists them),
// empty where the sheet has none.
@(private = "file")
sheet_rows :: proc(sh: ^Datasheet) {
	vs := make([dynamic]Sheet_Value)
	for k in device_def(sh.device).values {
		has := false
		for v in sh.values do if v.kind == k {
			append(&vs, v)
			has = true
		}
		if !has do append(&vs, Sheet_Value{kind = k, value = no_value(), cond = no_conds()})
	}
	delete(sh.values)
	sh.values = vs
}

// Opens a sheet in a tab of its own (path "": a new one); one already open is shown.
dsed_open :: proc(path: string) -> bool {
	if t := dsed_of(path); t != nil {
		editor_tab_show(t)
		return true
	}
	sh: Datasheet
	if len(path) > 0 {
		text, ok := read_text(path, context.temp_allocator)
		if !ok {
			status(tcat("cannot read ", path), true)
			return false
		}
		s, err := sheet_from_edn(text)
		if len(s.name) == 0 && len(err) > 0 {
			message("Model from datasheet", tcat(path, ": ", err))
			return false
		}
		sh = s
		if len(err) > 0 do status(err, true)
		sheet_keep_pictures(&sh, dir_of(abs_path(path))) // (a sheet that only gives their paths)
	} else {
		sh.name = strings.clone(device_def(sh.device).part)
		device_def(sh.device).model_default(&sh)
	}
	sheet_rows(&sh)
	dsed = new(Dsed)
	editor_tab_add(&dsed.tab, .Datasheet)
	dsed.sheet = sh
	dsed.path = strings.clone(path)
	dsed.sel = -1
	dsed.fit_ok = sh.fitted // the model saved with it is the last fit
	dsed.drag_pt = -1
	dsed.pts_for = -2
	log.infof(
		"datasheet model editor: opened %s (%d value(s), %d curve(s))", path if len(path) > 0 else "a new sheet",
		len(sh.values), len(sh.curves),
	)
	return true
}

dsed_new :: proc() {dsed_open("")}

dsed_close :: proc() {
	unload_picture()
	sheet_free(&dsed.sheet)
	delete(dsed.path)
	delete(dsed.report)
	delete(dsed.check)
	delete(dsed.pts_text)
	delete(dsed.busy)
	editor_tab_free(&dsed.tab)
	free(dsed)
	dsed = &dsed_none
}

dsed_use :: proc(t: ^Editor_Tab) {dsed = (^Dsed)(t)}

dsed_title :: proc(t: ^Editor_Tab) -> string {
	d := (^Dsed)(t)
	return tcat(device_def(d.sheet.device).title, ": ", d.sheet.name)
}

dsed_tip :: proc(t: ^Editor_Tab) -> string {
	d := (^Dsed)(t)
	return tcat("Model from datasheet: ", d.path if len(d.path) > 0 else "not saved yet")
}

@(private = "file")
unload_picture :: proc() {
	if dsed.tex_ok do rl.UnloadTexture(dsed.tex)
	dsed.tex_ok = false
	delete(dsed.pix)
	dsed.pix = nil
	set_str(&dsed.tex_file, "")
}

// A sheet without its empty values (the ones not given), for fitting and saving.
@(private = "file")
given_sheet :: proc() -> Datasheet {
	s := dsed.sheet
	vs := make([dynamic]Sheet_Value, context.temp_allocator)
	for v in dsed.sheet.values do if value_given(v) do append(&vs, v)
	s.values = vs
	return s
}

@(private = "file")
save_to :: proc(path: string) -> bool {
	if t := dsed_of(abs_path(path)); t != nil && t != &dsed.tab {
		set_msg(tcat(path, " is open in another tab: choose another name, or close it first"), true)
		return false
	}
	s := given_sheet()
	if !write_edn(path, sheet_to_edn(&s)) {
		set_msg(tcat("cannot write ", path), true)
		return false
	}
	if path != dsed.path do set_str(&dsed.path, abs_path(path))
	dsed.dirty = false
	set_msg(tcat("saved ", path))
	pref_put("last-dir", dir_name(path))
	return true
}

dsed_save_as :: proc(path: string) {
	if !save_to(path) {
		quit_cancel()
		return
	}
	if dsed.busy == "make-after-save" do set_str(&dsed.busy, "make")
	if app.quitting do request_quit()
}

dsed_save :: proc() -> bool {
	if len(dsed.path) == 0 {
		dialog_open(.Datasheet_Save_As)
		return false
	}
	return save_to(dsed.path)
}

@(private = "file")
dsed_line_kinds: []Curve_Kind


@(private = "file")
line_cond_ok :: proc(k: Curve_Kind) -> bool {
	_, ok := line_cond(k)
	return ok
}

// The picture of a graph, from the file dialog (Load picture…).
dsed_picture_loaded :: proc(path: string) {
	if dsed.sel < 0 || dsed.sel >= len(dsed.sheet.curves) do return
	c := &dsed.sheet.curves[dsed.sel]
	full := abs_path(path)
	data, ok := read_bytes(full, context.temp_allocator)
	if !ok || len(picture_type(data)) == 0 {
		set_msg(tcat("cannot read the picture ", full, " (PNG, JPG and BMP are read)"), true)
		return
	}
	set_str(&c.image.file, sheet_keep_picture(&dsed.sheet, full, data))
	c.image.set = {}
	dsed.fitted_view = false
	dsed.dirty = true
	sync_image(dsed.sel)
	unload_picture()
	dsed.mode = .X1
	set_msg(
		"Now set the axes: click a labelled tick of the X axis, then type its value (X1), and the same for X2, Y1 " +
		"and Y2.",
	)
	pref_put("datasheet-picture-dir", dir_name(full))
}

// ---------------------------------------------------------------------------
// Fit, make, check

@(private = "file")
do_fit :: proc() -> bool {
	s := given_sheet()
	if !is_identifier(strings.trim_space(s.name)) {
		set_msg("The part name must be letters, digits and _ (it names the subcircuit).", true)
		return false
	}
	res := sheet_fit(&s)
	if len(res.err) > 0 {
		set_msg(res.err, true)
		return false
	}
	dsed.sheet.model = s.model
	dsed.sheet.fitted = true
	set_str(&dsed.report, strings.join(res.lines[:], "\n", context.temp_allocator))
	dsed.fit_ok = true
	dsed.dirty = true
	set_msg(fmt.tprintf("fitted: the worst curve is %.1f %% RMS from the datasheet", res.worst))
	log.infof("datasheet model editor: fitted %s, the worst curve %.1f %% RMS", s.name, res.worst)
	return true
}

@(private = "file")
lib_path :: proc() -> string {return with_ext(path_join(dir_of(dsed.path), dsed.sheet.name), "lib")}

@(private = "file")
write_lib :: proc() -> bool {
	s := given_sheet()
	lines := split_lines(dsed.report)
	text := sheet_lib_text(&s, base_name(dsed.path), lines)
	if !write_text(lib_path(), text) {
		set_msg(tcat("cannot write ", lib_path()), true)
		return false
	}
	return true
}

// Fit, save, write the library beside the sheet and add it to Vspice's.
@(private = "file")
make_model :: proc() {
	if !do_fit() do return
	if len(dsed.path) == 0 {
		set_str(&dsed.busy, "make-after-save")
		dsed_save()
		return
	}
	if !save_to(dsed.path) || !write_lib() do return
	res, ok := import_model_file(lib_path())
	if !ok {
		set_msg(res.message, true)
		return
	}
	library_reload()
	set_msg(tcat(
		strings.join(res.symbols[:], ", ", context.temp_allocator), " in the library (Place › Part…, Imported); ",
		base_name(lib_path()),
	))
}

@(private = "file")
run_check :: proc() {
	if !dsed.fit_ok && !do_fit() do return
	if len(dsed.path) == 0 {
		set_msg("Save the sheet first: the check runs the library written beside it.", true)
		return
	}
	if !write_lib() do return
	s := given_sheet()
	rows := device_def(s.device).check(&s, abs_path(lib_path()), path_join(state_dir(), "datasheet-check"))
	set_str(&dsed.check, check_rows_text(rows[:]))
	bad := 0
	for r in rows do if len(r.fail) > 0 && r.fail != "not installed" do bad += 1
	set_msg(
		"checked on the simulators" if bad == 0 else
		fmt.tprintf("%d check(s) failed on a simulator: see the report", bad),
		bad > 0,
	)
}

// ---------------------------------------------------------------------------
// Drawing

dsed_draw :: proc(r: Rect) {
	r := r
	if !dsed.active do return
	// a long step: the frame before it shows that it runs
	if len(dsed.busy) > 0 && dsed.busy != "make-after-save" {
		step := strings.clone(dsed.busy, context.temp_allocator)
		if strings.has_suffix(step, "-now") {
			set_str(&dsed.busy, "")
			if step == "check-now" do run_check()
			if step == "make-now" do make_model()
		} else {
			set_str(&dsed.busy, tcat(step, "-now"))
			idle_redraw_at(rl.GetTime())
		}
	}
	fill(r, th.bg)
	bar := cut_top(&r, fs() + 18)
	draw_bar(bar)
	if !dsed.active do return
	// the side panels give way in a narrow window
	left := cut_left(&r, min(250 * ui_scale, r.w * 0.18))
	right := cut_right(&r, min(360 * ui_scale, r.w * 0.27))
	draw_list(left)
	if dsed.sel < 0 {
		draw_values(r)
		draw_report_panel(right)
	} else {
		draw_curve_panel(right)
		if dsed.sel >= 0 do draw_canvas(r)
	}
	if !typing() && ui.popup_id == 0 && !ui.modal do keys()
}

@(private = "file")
keys :: proc() {
	editor_keys(&dsed.tab)
	if key_pressed(.ESCAPE) do dsed.mode = .Points
}

@(private = "file")
draw_bar :: proc(r: Rect) {
	r := r
	editor_bar_begin(&r)
	sh := &dsed.sheet
	lab := cut_left(&r, text_w("Part") + 12)
	text_in(lab, "Part", th.muted, 0, fs(0.9), 4)
	if commit, _, t := edit_field("dsed.name", r_inset(cut_left(&r, 150 * ui_scale), 3), sh.name); commit &&
			t != sh.name {
		set_str(&sh.name, strings.trim_space(t))
		dsed.dirty = true
	}
	cut_left(&r, 6)
	dev := device_def(sh.device)
	// the device: chosen while the sheet is empty
	{
		@(static) titles: [len(Device_Kind)]string
		for k in Device_Kind do titles[int(k)] = device_def(k).title
		di := int(sh.device)
		empty := len(sh.curves) == 0
		for v in sh.values do if value_given(v) do empty = false
		if combo("dsed.device", r_inset(cut_left(&r, 110 * ui_scale), 3), titles[:], &di, empty) &&
				Device_Kind(di) != sh.device {
			// (a new sheet's part name is its device's)
			if sh.name == dev.part do set_str(&sh.name, device_def(Device_Kind(di)).part)
			sh.device, sh.fitted, dsed.fit_ok = Device_Kind(di), false, false
			dev = device_def(sh.device)
			dev.model_default(sh)
			clear(&sh.values)
			sheet_rows(sh)
			dsed.dirty = true
		}
		cut_left(&r, 6)
	}
	ch := 1 if sh.p_type else 0
	pol := dev.polarity
	if len(pol[0]) > 0 && segmented("dsed.ch", r_inset(cut_left(&r, 200 * ui_scale), 3), pol[:], &ch) {
		sh.p_type = ch == 1
		dsed.dirty = true
		dsed.fit_ok = false
	}
	cut_left(&r, 6)
	if editor_bar_end(&dsed.tab, &r, "Ctrl+S: the sheet (.datasheet.edn)") do return
	if bar_button(
		&r, "dsed.check", "Check on simulators", true, dsed.fit_ok,
		"Run the model on ngspice, Xyce and VACASK and compare each with Vspice's own result",
	) {
		set_str(&dsed.busy, "check")
	}
	if bar_button(
		&r, "dsed.make", "Make model", true, true,
		"Fit, save, write <name>.lib beside the sheet and add it to the library (with symbols)", th.accent,
	) {
		set_str(&dsed.busy, "make")
	}
	if bar_button(&r, "dsed.fit", "Fit", true, true, "Fit the model to the values and curves") do do_fit()
	dl := "Datasheet"
	if bar_button(&r, "dsed.ds", dl, true, len(sh.datasheet) > 0, "Open the datasheet (set it in Datasheet values)") {
		if e := datasheet_open(sh.datasheet, dir_of(dsed.path)); len(e) > 0 do set_msg(e, true)
	}
	t := tcat(base_name(dsed.path) if len(dsed.path) > 0 else "not saved yet", " •" if dsed.dirty else "")
	if len(dsed.busy) > 0 && dsed.busy != "make-after-save" do t = "working …"
	text_in(r, fit_text(t, r.w - 20), th.muted, 2, fs(0.9), 10)
}

// The left list: the values, then each curve; Add curve.
@(private = "file")
draw_list :: proc(r: Rect) {
	fill(r, th.panel)
	line(r.x + r.w, r.y, r.x + r.w, r.y + r.h, th.border)
	b := r_inset(r, 8)
	add := cut_bottom(&b, fs() + 14)
	if button("dsed.addcurve", add, "Add a curve…") {
		items := make([dynamic]string, context.temp_allocator)
		clear(&dsed_menu_curves)
		for k in Curve_Kind do if k in device_def(dsed.sheet.device).curves {
			append(&items, CURVE_INFO[k].title)
			append(&dsed_menu_curves, k)
		}
		open_menu("dsed.addmenu", add.x, add.y + add.h, items[:])
	}
	if k := menu_result("dsed.addmenu"); k >= 0 && k < len(dsed_menu_curves) {
		kind := dsed_menu_curves[k]
		c := Curve{kind = kind, cond = no_conds()}
		c.image.xlog, c.image.ylog = CURVE_INFO[kind].xlog, CURVE_INFO[kind].ylog
		if .Tj in CURVE_INFO[kind].conds do c.cond[.Tj] = 25
		c.normalized = CURVE_INFO[kind].norm == .To_25C
		append(&dsed.sheet.curves, c)
		select(len(dsed.sheet.curves) - 1)
		dsed.dirty = true
	}
	cut_bottom(&b, 6)
	ih := fs() * 2 + 14
	sc := scroll_begin("dsed.list", b)
	y := b.y - sc
	item :: proc(r: Rect, title, sub: string, on: bool, b: Rect) -> bool {
		if r.y + r.h < b.y || r.y > b.y + b.h do return false
		h := hover(r) && r_contains(b, ui.mouse)
		if on do fill_round(r, th.sel, 4)
		else if h do fill_round(r, th.hover, 4)
		text_in({r.x, r.y + 3, r.w, fs() + 4}, fit_text(title, r.w - 16), th.fg, 0, 0, 8)
		text_in({r.x, r.y + fs() + 7, r.w, fs() + 2}, fit_text(sub, r.w - 16, fs(0.85)), th.muted, 0, fs(0.85), 8)
		return h && ui.pressed[0]
	}
	given_n := 0
	for v in dsed.sheet.values do if value_given(v) do given_n += 1
	if item({b.x, y, b.w, ih}, "Datasheet values", fmt.tprintf("%d given", given_n), dsed.sel < 0, b) do select(-1)
	y += ih + 4
	del := -1
	for &c, i in dsed.sheet.curves {
		ls := graph_lines(i)
		if ls[0] != i do continue // a graph's lines: one entry, at its first
		ir := Rect{b.x, y, b.w, ih}
		y += ih + 4
		pts := 0
		for j in ls do pts += len(dsed.sheet.curves[j].points)
		sub := fmt.tprintf("%d point(s)%s", len(c.points), curve_cond_text(&c))
		if len(ls) > 1 do sub = fmt.tprintf("%d lines, %d points", len(ls), pts)
		if dsed.fit_ok && pts > 0 {
			s := given_sheet()
			worst := 0.0
			for j in ls {
				if len(dsed.sheet.curves[j].points) > 0 do worst = max(worst, curve_error(&s, &dsed.sheet.curves[j]))
			}
			sub = fmt.tprintf("%s · %.1f %%", sub, worst)
		}
		on := false
		for j in ls do if j == dsed.sel do on = true
		if item(ir, graph_title(ls), sub, on, b) && !on do select(i)
		if hover(ir) && r_contains(b, ui.mouse) {
			xr := Rect{ir.x + ir.w - fs() - 8, ir.y + 4, fs() + 4, fs() + 4}
			if tool_button(
				tcat("dsed.del.", itoa(i)), xr, "×", true, false,
				"Remove this graph (all its lines)" if len(ls) > 1 else "Remove this curve",
			) {
				del = i
			}
		}
	}
	scroll_end("dsed.list", b, y + sc - b.y)
	if del >= 0 {
		ls := graph_lines(del)
		#reverse for j in ls do remove_curve(j)
		dsed.sel = -2
		select(-1)
		dsed.dirty = true
		dsed.fit_ok = false
	}
}

@(private = "file")
remove_curve :: proc(i: int) {
	c := &dsed.sheet.curves[i]
	delete(c.points)
	delete(c.image.file)
	ordered_remove(&dsed.sheet.curves, i)
}

// The curves of curve i's graph (the lines read from one picture): i alone when it has none.
@(private = "file")
graph_lines :: proc(i: int) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	if i < 0 || i >= len(dsed.sheet.curves) do return out[:]
	g := dsed.sheet.curves[i].graph
	if g == 0 {
		append(&out, i)
		return out[:]
	}
	for c, j in dsed.sheet.curves do if c.graph == g do append(&out, j)
	return out[:]
}

@(private = "file")
kinds_differ :: proc(ls: []int) -> bool {
	for j in ls do if dsed.sheet.curves[j].kind != dsed.sheet.curves[ls[0]].kind do return true
	return false
}

@(private = "file")
graph_title :: proc(ls: []int) -> string {
	k := dsed.sheet.curves[ls[0]].kind
	if !kinds_differ(ls) do return CURVE_INFO[k].title
	all_caps := true
	for j in ls do if CURVE_INFO[dsed.sheet.curves[j].kind].yu != "F" do all_caps = false
	return "Capacitances" if all_caps else tcat(CURVE_INFO[k].title, " …")
}

// Whether a curve of kind k may be drawn on the graph of kind of's curve: the same axes, or
// another capacitance (Cob against VCB and Cib against VEB share one).
@(private = "file")
shares_axes :: proc(k, of: Curve_Kind) -> bool {
	a, b := CURVE_INFO[k], CURVE_INFO[of]
	return k != of && a.xu == b.xu && a.yu == b.yu && (a.x == b.x || a.yu == "F")
}

@(private = "file")
has_axes_mates :: proc(of: Curve_Kind) -> bool {
	for k in device_def(dsed.sheet.device).curves do if shares_axes(k, of) do return true
	return false
}

// A line's colour: the waveform viewer's trace colours, in the order of the graph's lines.
@(private = "file")
line_color :: proc(i: int) -> Color {
	for j, n in graph_lines(i) do if j == i && len(th.traces) > 0 do return th.traces[n % len(th.traces)]
	return th.accent
}

// The condition that tells a graph's lines apart (VGS on the output characteristic …).
@(private = "file")
line_cond :: proc(k: Curve_Kind) -> (Sheet_Cond, bool) {
	c: Sheet_Cond
	#partial switch k {
	case .Output, .Rdson_Id, .Rdson_Tj: c = .Vgs
	case .Transfer, .Rdson_Vgs, .Diode, .Forward, .Reverse: c = .Tj
	case .Hfe_Ic, .Vcesat_Ic, .Vbesat_Ic, .Vbe_Ic, .Transfer_B, .Gfs_Id, .Gfs_Vgs: c = .Tj
	case .Output_B: c = .Ib
	case .Vcesat_Ib: c = .Ic
	case .Ft_Ic: c = .Vce
	case .Ciss_Vgs, .Crss_Vgs: c = .Vds
	case .Gate_Charge: c = .Vdd
	case .Zth: c = .Duty // single pulse, D 0.5, 0.2 …
	case: return {}, false
	}
	return c, c in CURVE_INFO[k].conds
}

// A condition's field label: "VGS (V)"; the duty cycle "D (duty cycle)" (empty: a single pulse).
@(private = "file")
cond_field_label :: proc(k: Sheet_Cond) -> string {
	if k == .Duty do return "D (duty cycle)"
	return tcat(SHEET_COND_LABELS[k], " (", SHEET_COND_UNITS[k], ")")
}

@(private = "file")
line_label :: proc(c: ^Curve, differ: bool) -> string {
	if k, ok := line_cond(c.kind); ok && !differ {
		if !given(c.cond[k]) || (k == .Duty && c.cond[k] == 0) {
			return "single pulse" if k == .Duty else tcat(SHEET_COND_LABELS[k], " not set")
		}
		return tcat(SHEET_COND_LABELS[k], " ", show_quantity(c.cond[k], SHEET_COND_UNITS[k]))
	}
	return tcat(CURVE_INFO[c.kind].title, curve_cond_text(c))
}

// The picture and its axes are the graph's: the same in each of its lines.
@(private = "file")
sync_image :: proc(i: int) {
	if i < 0 || i >= len(dsed.sheet.curves) do return
	src := dsed.sheet.curves[i].image
	for j in graph_lines(i) do if j != i {
		d := &dsed.sheet.curves[j]
		if d.image.file != src.file do set_str(&d.image.file, src.file)
		f := d.image.file
		d.image = src
		d.image.file = f
	}
}

// Another line on the selected curve's graph: the same curve at another VGS (Tj …), or
// another curve drawn on the same axes (Coss on the Ciss graph).
@(private = "file")
add_line :: proc(kind: Curve_Kind) {
	src := dsed.sheet.curves[dsed.sel]
	if src.graph == 0 {
		g := 0
		for c in dsed.sheet.curves do g = max(g, c.graph)
		src.graph = g + 1
		dsed.sheet.curves[dsed.sel].graph = src.graph
	}
	c := Curve{kind = kind, graph = src.graph, cond = no_conds(), normalized = CURVE_INFO[kind].norm == .To_25C}
	c.image = src.image
	c.image.file = strings.clone(src.image.file)
	focus := ""
	if kind == src.kind {
		c.cond = src.cond
		c.normalized = src.normalized
		if k, ok := line_cond(kind); ok {
			c.cond[k] = nan()
			focus = tcat("dsed.cc.", SHEET_COND_NAMES[k])
			set_msg(tcat("New line: type its ", cond_field_label(k), ", then click its points on the picture."))
		}
	} else if .Tj in CURVE_INFO[kind].conds {
		c.cond[.Tj] = 25
	}
	append(&dsed.sheet.curves, c)
	select(len(dsed.sheet.curves) - 1)
	if len(focus) > 0 do focus_field(focus)
	dsed.dirty = true
	dsed.fit_ok = false
}

@(private = "file")
select :: proc(i: int) {
	if dsed.sel == i do return
	leave_fields()
	same := false
	if dsed.sel >= 0 && i >= 0 do for j in graph_lines(dsed.sel) do if j == i do same = true
	dsed.sel = i
	dsed.pts_for = -2
	dsed.drag_pt = -1
	if same do return // another line of the same picture: the view stays
	dsed.mode = .Points
	dsed.fitted_view = false
	unload_picture()
	if i >= 0 && i < len(dsed.sheet.curves) {
		c := &dsed.sheet.curves[i]
		if len(c.image.file) > 0 && card(c.image.set) < 4 do dsed.mode = next_axis(c)
	}
}

// Another line about to be selected: a field being edited ends with its text in the line it
// was typed for. (The fields are the same for every line: the points table, still focused,
// would otherwise write one line's points into the next.)
@(private = "file")
leave_fields :: proc() {
	if ui.focus == 0 do return
	c := cur_curve()
	if c != nil do for k in Sheet_Cond do if ui.focus == id_of(tcat("dsed.cc.", SHEET_COND_NAMES[k])) {
		text := strings.trim_space(string(ui.edit_buf[:]))
		if len(text) == 0 do c.cond[k] = nan()
		else if v, ok := parse_quantity(text, SHEET_COND_UNITS[k]); ok do c.cond[k] = v
		points_changed()
	}
	ui.focus = 0
}

@(private = "file")
next_axis :: proc(c: ^Curve) -> Dsed_Mode {
	for k in 0 ..< 4 do if k not_in c.image.set do return Dsed_Mode(k + 1)
	return .Points
}

@(private = "file")
show_num :: proc(v: f64, unit: string) -> string {return show_quantity(v, unit)}

// A number field: empty is "not given" (NaN).
@(private = "file")
num_field :: proc(id: string, r: Rect, v: ^f64, unit: string) -> bool {
	commit, _, text := edit_field(id, r, show_num(v^, unit))
	if !commit do return false
	if len(strings.trim_space(text)) == 0 {
		if !given(v^) do return false
		v^ = nan()
		return true
	}
	x, ok := parse_quantity(text, unit)
	if !ok {
		set_msg(tcat("not a value in ", unit, ": ", text) if len(unit) > 0 else tcat("not a number: ", text), true)
		return false
	}
	if x == v^ do return false
	v^ = x
	return true
}

// The values: one row each, their conditions beside, the model's value after a fit.
@(private = "file")
draw_values :: proc(r: Rect) {
	fill(r, th.bg)
	b := r_inset(r, 14)
	sh := &dsed.sheet
	// part data
	rr := cut_top(&b, fs() + 14)
	text_in(cut_left(&rr, 110 * ui_scale), "Description", th.muted, 0, fs(0.9), 0)
	if commit, _, t := edit_field("dsed.desc", rr, sh.desc); commit && t != sh.desc {
		set_str(&sh.desc, t)
		dsed.dirty = true
	}
	cut_top(&b, 6)
	rr = cut_top(&b, fs() + 14)
	text_in(cut_left(&rr, 110 * ui_scale), "Datasheet", th.muted, 0, fs(0.9), 0)
	if commit, _, t := edit_field("dsed.dsfile", rr, sh.datasheet); commit && t != sh.datasheet {
		set_str(&sh.datasheet, clean_path(t))
		dsed.dirty = true
	}
	cut_top(&b, 10)
	wh := draw_wrapped(
		tcat(
			"Type the datasheet's values with their test conditions, each in its column as the datasheet has it: " +
			"min, typ, max (the model is fitted to the typical values and curves, and kept within the min and max). " +
			"Leave a column empty when the datasheet does not give it. Units may be typed or left out (1.5m, 1.5 mΩ).",
			" Those of a ", device_def(sh.device).polarity[1],
			" part by magnitude." if len(device_def(sh.device).polarity[1]) > 0 else "",
		),
		b, th.muted, fs(0.9),
	)
	cut_top(&b, wh)
	cut_top(&b, 6)
	// header
	hr := cut_top(&b, fs() + 8)
	// the datasheet's columns: a field each
	FIELD_W :: 84
	COND_W :: 72 // a condition's field
	col_w := [?]f32{90, 3 * FIELD_W, 0, 150}
	for &w in col_w do w *= ui_scale
	add := cut_bottom(&b, fs() + 14)
	cut_bottom(&b, 6)
	headers := [?]string{"Value", "", "Conditions", "Model"}
	{
		h := hr
		for t, i in headers {
			w := col_w[i] if col_w[i] > 0 else h.w - col_w[3]
			hc := cut_left(&h, w)
			if i == 1 {
				for l in Value_Limit {
					text_in(cut_left(&hc, FIELD_W * ui_scale), VALUE_LIMIT_NAMES[l], th.muted, 0, fs(0.9), 4)
				}
			} else do text_in(hc, t, th.muted, 0, fs(0.9), 4)
		}
	}
	line(hr.x, hr.y + hr.h, hr.x + hr.w, hr.y + hr.h, th.border)
	cut_top(&b, 4)
	ih := fs() + 16
	sc := scroll_begin("dsed.values", b)
	y := b.y - sc
	del := -1
	for &v, i in sh.values {
		row := Rect{b.x, y, b.w, ih}
		y += ih + 2
		if row.y + row.h < b.y || row.y > b.y + b.h do continue
		info := SHEET_VALUE_INFO[v.kind]
		rw := row
		lr := cut_left(&rw, col_w[0])
		text_in(lr, info.label, th.fg, 0, 0, 4)
		if hover(lr) do tooltip(id_of(tcat("dsed.vt.", itoa(i))), info.desc)
		// the datasheet's min, typ and max
		vr := cut_left(&rw, col_w[1])
		@(static) tips := [Value_Limit]string {
			.Min = "The datasheet's min: the model is kept above it (by magnitude). Without a typical value or a " +
				"curve of this quantity, fitted to it (to the middle of min and max)",
			.Typ = "The datasheet's typical: the model is fitted to it",
			.Max = "The datasheet's max: the model is kept below it (by magnitude). Without a typical value or a " +
			"curve of this quantity, fitted to it (to the middle of min and max)",
		}
		for l in Value_Limit {
			fr := cut_left(&vr, FIELD_W * ui_scale)
			if num_field(tcat("dsed.v.", itoa(i), ".", VALUE_LIMIT_NAMES[l]), r_inset(fr, 2), &v.value[l], info.unit) {
				dsed.dirty = true
				dsed.fit_ok = false
			}
			if hover(fr) do tooltip(id_of(tcat("dsed.vlt.", itoa(i), ".", VALUE_LIMIT_NAMES[l])), tips[l])
		}
		mr := cut_right(&rw, col_w[3])
		// conditions: a field for each, its name before it (narrower ones where they are many)
		cond_w := rw.w - 4
		for k in info.conds do cond_w -= text_w(SHEET_COND_LABELS[k], fs(0.85)) + 10
		cond_w = min(cond_w / f32(max(1, card(info.conds))), COND_W * ui_scale)
		for k in info.conds {
			lw := text_w(SHEET_COND_LABELS[k], fs(0.85)) + 10
			if rw.w < lw + 30 * ui_scale do break
			text_in(cut_left(&rw, lw), SHEET_COND_LABELS[k], th.muted, 2, fs(0.85), 2)
			if num_field(
				tcat("dsed.c.", itoa(i), ".", SHEET_COND_NAMES[k]), r_inset(cut_left(&rw, cond_w), 2), &v.cond[k],
				SHEET_COND_UNITS[k],
			) {
				dsed.dirty = true
				dsed.fit_ok = false
			}
		}
		if dsed.fit_ok && value_given(v) {
			if x, ok := device_def(sh.device).value_y(sh, v); ok {
				t, off := value_fit_text(sh, v, x)
				text_in(mr, t, th.warn if off else th.muted, 0, fs(0.9), 4)
			}
		}
		if hover(row) && r_contains(b, ui.mouse) {
			xr := Rect{row.x + row.w - fs() - 6, row.y + (ih - fs() - 4) / 2, fs() + 4, fs() + 4}
			if tool_button(tcat("dsed.vdel.", itoa(i)), xr, "×", true, false, "Remove this row") do del = i
		}
	}
	scroll_end("dsed.values", b, y + sc - b.y)
	if del >= 0 {
		ordered_remove(&sh.values, del)
		dsed.dirty = true
		dsed.fit_ok = false
	}
	aw := text_w("Add a value…") + 30
	ab := cut_left(&add, aw)
	if button(
		"dsed.addvalue", ab, "Add a value…",
		tip = "Another value, or the same at other conditions (RDS(on) at VGS 4.5 V, Vth at 150 °C …)",
	) {
		items := make([dynamic]string, context.temp_allocator)
		for k in device_def(sh.device).values {
			append(&items, tcat(SHEET_VALUE_INFO[k].label, " – ", SHEET_VALUE_INFO[k].desc))
		}
		open_menu("dsed.addvmenu", ab.x, ab.y - 10, items[:])
	}
	if k := menu_result("dsed.addvmenu"); k >= 0 && k < len(device_def(sh.device).values) {
		append(&sh.values, Sheet_Value{kind = device_def(sh.device).values[k], value = no_value(), cond = no_conds()})
		dsed.dirty = true
	}
}

// The right panel of the values page: the fit's report and the simulators' check.
@(private = "file")
draw_report_panel :: proc(r: Rect) {
	fill(r, th.panel)
	line(r.x, r.y, r.x, r.y + r.h, th.border)
	b := r_inset(r, 12)
	panel_heading(&b, "Fit")
	if h := draw_editor_msg(&dsed.tab, {b.x, b.y, b.w, fs() * 4}, th.muted); h > 0 do cut_top(&b, h + 8)
	text := dsed.report
	if len(dsed.check) > 0 do text = tcat(text, "\n\nSimulators (the same model run on each):\n", dsed.check)
	if len(text) == 0 {
		text = "Fit (or Make model) fits the model to the values and curves; how well it fits each shows here. The " +
			"model is made from the datasheet alone: what it does not give is left out of the model (listed here), " +
			"and a value or curve without its test conditions is not used."
	}
	fill_round(b, th.input, 4)
	tr := r_inset(b, 6)
	sc := scroll_begin("dsed.report", tr)
	selectable_begin("dsed.reportsel", tr, sc, text)
	h := draw_wrapped(text, {tr.x, tr.y - sc, tr.w, 100000}, th.fg, fs(0.9))
	selectable_end()
	scroll_end("dsed.report", tr, h + 6)
}

@(private = "file")
panel_heading :: proc(b: ^Rect, t: string) {
	r := cut_top(b, fs() + 8)
	text_in(r, t, th.fg, 0, fs(), 0)
	line(r.x, r.y + r.h, r.x + r.w, r.y + r.h, th.border)
	cut_top(b, 8)
}

// ---------------------------------------------------------------------------
// A curve: its conditions, axes, points

@(private = "file")
cur_curve :: proc() -> ^Curve {
	if dsed.sel < 0 || dsed.sel >= len(dsed.sheet.curves) do return nil
	return &dsed.sheet.curves[dsed.sel]
}

@(private = "file")
points_text :: proc(c: ^Curve) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p in c.points do strings.write_string(&b, fmt.tprintf("%.6g\t%.6g\n", p[0], p[1]))
	return strings.to_string(b)
}

// Points typed or pasted: "x y" a line, by spaces, tabs, commas or semicolons (with ";",
// a comma is a decimal point: 1,5;2,3): table_rows.
parse_points :: proc(text: string) -> (out: [dynamic][2]f64, bad: int) {
	out = make([dynamic][2]f64, context.temp_allocator)
	for row in table_rows(text) {
		f := row.cells
		if len(f) < 2 {
			bad += 1
			continue
		}
		x, ok1 := parse_eng(f[0])
		y, ok2 := parse_eng(f[1])
		if !ok1 || !ok2 {
			bad += 1
			continue
		}
		append(&out, [2]f64{x, y})
	}
	return
}

@(private = "file")
sort_points :: proc(c: ^Curve) {
	slice.sort_by(c.points[:], proc(a, b: [2]f64) -> bool {return a[0] < b[0]})
}

@(private = "file")
points_changed :: proc() {
	dsed.dirty = true
	dsed.fit_ok = false
	dsed.pts_for = -2
}

@(private = "file")
draw_curve_panel :: proc(r: Rect) {
	fill(r, th.panel)
	line(r.x, r.y, r.x, r.y + r.h, th.border)
	c := cur_curve()
	if c == nil do return
	info := CURVE_INFO[c.kind]
	b := r_inset(r, 12)
	ls := graph_lines(dsed.sel)
	differ := kinds_differ(ls)
	panel_heading(&b, graph_title(ls))
	// the graph's lines: one selected, its points the ones clicked and in the table
	if len(ls) > 1 || line_cond_ok(c.kind) || has_axes_mates(c.kind) {
		del := -1
		for j in ls {
			lr := cut_top(&b, fs() + 10)
			cut_top(&b, 2)
			on := j == dsed.sel
			h := hover(lr)
			if on do fill_round(lr, th.sel, 4)
			else if h do fill_round(lr, th.hover, 4)
			rl.DrawCircleV({lr.x + 12 * ui_scale, lr.y + lr.h / 2}, 5 * ui_scale, rlc(line_color(j)))
			lc := &dsed.sheet.curves[j]
			t := fmt.tprintf("%s · %d point(s)", line_label(lc, differ), len(lc.points))
			text_in(
				{lr.x + 24 * ui_scale, lr.y, lr.w - 24 * ui_scale - fs() - 10, lr.h},
				fit_text(t, lr.w - 30 * ui_scale - fs() - 10), th.fg if on else th.muted, 0, fs(0.9), 0,
			)
			xr := Rect{lr.x + lr.w - fs() - 6, lr.y + (lr.h - fs() - 2) / 2, fs() + 2, fs() + 2}
			if len(ls) > 1 && h && tool_button(tcat("dsed.ldel.", itoa(j)), xr, "×", true, false, "Remove this line") {
				del = j
			} else if h && ui.pressed[0] && !on {
				// drawn from the next frame on: c, the table and the fields are this line's
				select(j)
				return
			}
		}
		ar := cut_top(&b, fs() + 12)
		cut_top(&b, 8)
		ab := cut_left(&ar, text_w("Add a line…") + 30)
		if button(
			"dsed.addline", ab, "Add a line…",
			tip = "Another line of this graph: the same curve at another VGS (Tj …), or another curve drawn on the " +
			"same axes (Coss and Crss on the Ciss graph). The lines share the picture and its axes.",
		) {
			@(static) kinds: [len(Curve_Kind)]Curve_Kind
			items := make([dynamic]string, context.temp_allocator)
			n := 0
			if k, ok := line_cond(c.kind); ok {
				append(&items, tcat(info.title, " at another ", SHEET_COND_LABELS[k]))
				kinds[n] = c.kind
				n += 1
			}
			for k in device_def(dsed.sheet.device).curves do if shares_axes(k, c.kind) {
				append(&items, CURVE_INFO[k].title)
				kinds[n] = k
				n += 1
			}
			if n == 0 do set_msg("No other curve is drawn on these axes.", true)
			else do open_menu("dsed.addlinemenu", ab.x, ab.y + ab.h, items[:])
			@(static) nk: int
			nk = n
			dsed_line_kinds = kinds[:nk]
		}
		if k := menu_result("dsed.addlinemenu"); k >= 0 && k < len(dsed_line_kinds) {
			add_line(dsed_line_kinds[k])
			return
		}
		if del >= 0 {
			g := dsed.sheet.curves[del].graph
			remove_curve(del)
			// another line of the graph selected (the picture reloads)
			next := -1
			for cv, j in dsed.sheet.curves do if cv.graph == g && next < 0 do next = j
			dsed.sel = -2
			select(next)
			points_changed()
			return
		}
		if len(ls) > 1 do panel_heading(&b, tcat("Line: ", line_label(c, differ)))
	}
	prow :: proc(b: ^Rect, label: string) -> Rect {
		r := cut_top(b, fs() + 12)
		cut_top(b, 6)
		text_in(cut_left(&r, 120 * ui_scale), label, th.muted, 0, fs(0.9), 0)
		return r
	}
	for k in info.conds {
		if num_field(
			tcat("dsed.cc.", SHEET_COND_NAMES[k]), prow(&b, cond_field_label(k)), &c.cond[k], SHEET_COND_UNITS[k],
		) {
			points_changed()
		}
	}
	if info.norm != .None {
		if checkbox("dsed.norm", prow(&b, ""), CURVE_NORM_TEXT[info.norm], &c.normalized) do points_changed()
		if c.normalized && curve_norm_missing(&dsed.sheet, c) {
			wh := draw_wrapped(
				tcat(
					"Give ", CURVE_NORM_NEEDS[info.norm],
					" in the values: the curve is relative to it (without it, not used).",
				),
				b, th.warn, fs(0.85),
			)
			cut_top(&b, wh + 6)
		}
	}
	// a Zth: to the case or the ambient, the whole graph, where RthJC and RthJA do not say
	if jc, ja := sheet_rths(&dsed.sheet); c.kind == .Zth && jc == ja {
		to := 1 if c.ambient else 0
		if segmented("dsed.zth.to", prow(&b, "Junction to"), {"Case", "Ambient"}, &to) {
			for j in graph_lines(dsed.sel) do dsed.sheet.curves[j].ambient = to == 1
			points_changed()
		}
	}
	// how the points are joined on the picture (the fit is to the points: the model fills in)
	jr := prow(&b, "Join points")
	jw := (jr.w - 6) / 2
	if button(
		"dsed.join.curve", cut_left(&jr, jw), "Curve", selected = !c.straight,
		tip = "The points joined by a smooth curve, to check them against the picture's line: a few clicks where the " +
		"line bends are enough (the model fills in between)",
	) && c.straight {
		c.straight = false
		points_changed()
	}
	cut_left(&jr, 6)
	if button(
		"dsed.join.straight", jr, "Straight", selected = c.straight,
		tip = "The points joined by straight lines: two clicks for a straight part of the line (straight on log axes " +
		"too)",
	) && !c.straight {
		c.straight = true
		points_changed()
	}
	// the picture and its axes
	cut_top(&b, 4)
	panel_heading(&b, "Picture of the graph")
	pr := cut_top(&b, fs() + 12)
	cut_top(&b, 6)
	if button(
		"dsed.pic", cut_left(&pr, text_w("Load picture…") + 30), "Load picture…",
		tip = "A screenshot of the datasheet's graph (PNG, JPG, BMP); it is saved in the sheet",
	) {
		app.dlg.name = strings.clone("")
		dialog_open(.Datasheet_Picture)
	}
	if len(c.image.file) > 0 {
		cut_left(&pr, 6)
		if button("dsed.nopic", cut_left(&pr, text_w("Remove") + 24), "Remove") {
			set_str(&c.image.file, "")
			c.image.set = {}
			sync_image(dsed.sel)
			unload_picture()
			dsed.mode = .Points
			dsed.dirty = true
		}
	}
	if len(c.image.file) > 0 {
		names := [4]string{"X1", "X2", "Y1", "Y2"}
		for k in 0 ..< 4 {
			rr := prow(&b, tcat(names[k], " value" if k < 2 else " value"))
			axis := &c.image.x if k < 2 else &c.image.y
			vi := 1 if k % 2 == 0 else 3
			v := axis[vi]
			if k in c.image.set || v != 0 {
				vv := v
				if num_field(tcat("dsed.ax.", names[k]), cut_left(&rr, rr.w - 80 * ui_scale), &vv, "") {
					old := c.image
					axis[vi] = vv if given(vv) else 0
					calibration_changed(old)
				}
			} else {
				vv := nan()
				if num_field(tcat("dsed.ax.", names[k]), cut_left(&rr, rr.w - 80 * ui_scale), &vv, "") && given(vv) {
					axis[vi] = vv
					dsed.dirty = true
				}
			}
			cut_left(&rr, 6)
			placing := dsed.mode == Dsed_Mode(k + 1)
			lab := "Click it" if placing else "Place" if k not_in c.image.set else "Move"
			if button(
				tcat("dsed.place.", names[k]), rr, lab, selected = placing,
				tip = "Click the picture where this value is on the axis",
			) {
				dsed.mode = Dsed_Mode(k + 1)
			}
		}
		lr := prow(&b, "Log scale")
		xl, yl := c.image.xlog, c.image.ylog
		if checkbox("dsed.xlog", cut_left(&lr, lr.w / 2), "X", &xl) {
			old := c.image
			c.image.xlog = xl
			calibration_changed(old)
		}
		if checkbox("dsed.ylog", lr, "Y", &yl) {
			old := c.image
			c.image.ylog = yl
			calibration_changed(old)
		}
	}
	// the points, as text
	cut_top(&b, 4)
	yu := curve_y_unit(c)
	panel_heading(
		&b, fmt.tprintf("Points (%s %s, %s%s)", info.x, info.xu, info.y, tcat(" ", yu) if len(yu) > 0 else ""),
	)
	if dsed.tex_ok {
		ar := prow(&b, "Add points by")
		aw := (ar.w - 6) / 2
		if button(
			"dsed.add.click", cut_left(&ar, aw), "Clicking", selected = !dsed.trace,
			tip = "Each click on the picture adds a point",
		) {
			dsed.trace = false
		}
		cut_left(&ar, 6)
		if button(
			"dsed.add.trace", ar, "Tracing", selected = dsed.trace,
			tip = "A click on a line follows it across the picture, to the axes' limits or until it is lost (where " +
			"lines meet or cross)",
		) {
			dsed.trace = true
		}
	}
	hint := "Click the curve on the picture to add points (a few along a curve, its two ends for a straight line); " +
		"drag to move, right-click to remove. Or type or paste \"x y\" lines (a CSV from WebPlotDigitizer)."
	if dsed.tex_ok && dsed.trace {
		hint = "Click on a line in the picture: Vspice follows it to the axes' limits. Check it where lines meet or " +
			"cross; drag a point to move it, right-click to remove, click a part again to redo it. Or type or paste " +
			"\"x y\" lines."
	}
	hh := draw_wrapped(hint, {b.x, b.y, b.w, fs() * 4}, th.muted, fs(0.85))
	cut_top(&b, hh + 6)
	if dsed.pts_for != dsed.sel {
		set_str(&dsed.pts_text, points_text(c))
		dsed.pts_for = dsed.sel
	}
	before := strings.clone(dsed.pts_text, context.temp_allocator)
	tb := b
	text_area("dsed.points", tb, &dsed.pts_text)
	if dsed.pts_text != before {
		pts, _ := parse_points(dsed.pts_text)
		clear(&c.points)
		append(&c.points, ..pts[:])
		dsed.dirty = true
		dsed.fit_ok = false
	}
	sync_image(dsed.sel)
}

// ---------------------------------------------------------------------------
// The canvas: the picture (or plain axes), the points, the model

Plot_Map :: struct {
	r:          Rect, // the plot area on screen
	x0, x1:     f64,
	y0, y1:     f64,
	xlog, ylog: bool,
	pic:        bool, // through the picture's calibration
}

// The selected curve's calibration changed from old: the points of each line of its graph
// keep their places on the picture (where they were read), so their values follow (a Y1
// typed 10 where 10p was meant, then corrected, corrects the points read with it).
@(private = "file")
calibration_changed :: proc(old: Graph_Picture) {
	old := old
	c := cur_curve()
	if c == nil do return
	for j in graph_lines(dsed.sel) do recalibrate_points(&old, &c.image, dsed.sheet.curves[j].points[:])
	points_changed()
}

@(private = "file")
pic_to_screen :: proc(px: [2]f64) -> [2]f32 {
	return {f32(px[0]) * dsed.zoom + dsed.off.x, f32(px[1]) * dsed.zoom + dsed.off.y}
}
@(private = "file")
screen_to_pic :: proc(s: [2]f32) -> [2]f64 {
	return {f64((s.x - dsed.off.x) / dsed.zoom), f64((s.y - dsed.off.y) / dsed.zoom)}
}

@(private = "file")
draw_canvas :: proc(r: Rect) {
	c := cur_curve()
	if c == nil do return
	fill(r, th.s_bg)
	// the picture, loaded when first shown
	if len(c.image.file) > 0 && !dsed.tex_ok && dsed.tex_file != c.image.file {
		set_str(&dsed.tex_file, c.image.file)
		if p := sheet_picture(&dsed.sheet, c.image.file); p != nil {
			img := rl.LoadImageFromMemory(cstr(picture_type(p.data)), raw_data(p.data), i32(len(p.data)))
			if img.data != nil {
				dsed.tex = rl.LoadTextureFromImage(img)
				rl.SetTextureFilter(dsed.tex, .BILINEAR)
				cols := rl.LoadImageColors(img)
				dsed.pix_w, dsed.pix_h = int(img.width), int(img.height)
				dsed.pix = make([]rl.Color, dsed.pix_w * dsed.pix_h)
				copy(dsed.pix, cols[:dsed.pix_w * dsed.pix_h])
				rl.UnloadImageColors(cols)
				rl.UnloadImage(img)
				dsed.tex_ok = true
			} else do set_msg(tcat("cannot read the picture ", p.file, " (PNG, JPG and BMP are read)"), true)
		} else do set_msg(tcat("picture not found: ", c.image.file), true)
	}
	if dsed.tex_ok {
		draw_picture_canvas(r, c)
	} else {
		draw_plain_canvas(r, c)
	}
}

@(private = "file")
draw_picture_canvas :: proc(r: Rect, c: ^Curve) {
	tw, tht := f32(dsed.tex.width), f32(dsed.tex.height)
	if !dsed.fitted_view {
		dsed.zoom = min((r.w - 20) / tw, (r.h - 20) / tht)
		dsed.off = {r.x + (r.w - tw * dsed.zoom) / 2, r.y + (r.h - tht * dsed.zoom) / 2}
		dsed.fitted_view = true
	}
	over := hover(r)
	// zoom at the mouse, pan with the middle or right button dragged
	if over && ui.wheel != 0 {
		before := screen_to_pic(ui.mouse)
		dsed.zoom = clamp(dsed.zoom * (1.15 if ui.wheel > 0 else 1 / 1.15), 0.05, 40)
		after := pic_to_screen(before)
		dsed.off += ui.mouse - after
	}
	if over && ui.pressed[2] do dsed.panning = true
	if dsed.panning {
		dsed.off += ui.delta
		if !ui.down[2] do dsed.panning = false
	}
	push_clip(r)
	defer pop_clip()
	rl.DrawTexturePro(
		dsed.tex, {0, 0, tw, tht}, {dsed.off.x, dsed.off.y, tw * dsed.zoom, tht * dsed.zoom}, {0, 0}, 0, rl.WHITE,
	)
	// calibration lines
	ac := th.accent
	for k in 0 ..< 4 do if k in c.image.set {
		names := [4]string{"X1", "X2", "Y1", "Y2"}
		if k < 2 {
			px := c.image.x[0] if k == 0 else c.image.x[2]
			s := pic_to_screen({px, 0})
			line(s.x, r.y, s.x, r.y + r.h, ac, 1)
			val := c.image.x[1] if k == 0 else c.image.x[3]
			draw_text(tcat(names[k], " = ", fmt.tprintf("%.4g", val)), s.x + 4, r.y + 6, ac, fs(0.85))
		} else {
			py := c.image.y[0] if k == 2 else c.image.y[2]
			s := pic_to_screen({0, py})
			line(r.x, s.y, r.x + r.w, s.y, ac, 1)
			val := c.image.y[1] if k == 2 else c.image.y[3]
			draw_text(tcat(names[k], " = ", fmt.tprintf("%.4g", val)), r.x + 6, s.y - fs(0.85) - 4, ac, fs(0.85))
		}
	}
	cal := calibrated(&c.image)
	ls := graph_lines(dsed.sel)
	if cal {
		// outside the axes' limits: shaded (no points there)
		a := pic_to_screen({min(c.image.x[0], c.image.x[2]), min(c.image.y[0], c.image.y[2])})
		z := pic_to_screen({max(c.image.x[0], c.image.x[2]), max(c.image.y[0], c.image.y[2])})
		sh := Color{th.s_bg[0], th.s_bg[1], th.s_bg[2], 120}
		fill({r.x, r.y, r.w, a.y - r.y}, sh)
		fill({r.x, z.y, r.w, r.y + r.h - z.y}, sh)
		fill({r.x, a.y, a.x - r.x, z.y - a.y}, sh)
		fill({z.x, a.y, r.x + r.w - z.x, z.y - a.y}, sh)
	}
	// the model over it
	pic_map :: proc(c: ^Curve, p: [2]f64) -> ([2]f32, bool) {
		px := data_to_px(&c.image, p)
		if math.is_nan(px[0]) || math.is_nan(px[1]) do return {}, false
		return pic_to_screen(px), true
	}
	if cal && dsed.fit_ok do for j in ls do draw_model(&dsed.sheet.curves[j], line_color(j), pic_map)
	if cal do for j in ls do draw_joined(&dsed.sheet.curves[j], line_color(j), j == dsed.sel, pic_map)
	// points: every line's; the selected line's larger
	pr := 4 * ui_scale
	hot, hot_line := -1, -1
	if cal {
		for j in ls {
			act := j == dsed.sel
			for p, i in dsed.sheet.curves[j].points {
				s := pic_to_screen(data_to_px(&c.image, p))
				if math.is_nan(s.x) || math.is_nan(s.y) do continue
				d := ui.mouse - s
				if d.x * d.x + d.y * d.y < (pr + 4) * (pr + 4) && (hot < 0 || act) do hot, hot_line = i, j
			}
		}
		for j in ls {
			act := j == dsed.sel
			col := line_color(j)
			for p, i in dsed.sheet.curves[j].points {
				s := pic_to_screen(data_to_px(&c.image, p))
				if math.is_nan(s.x) || math.is_nan(s.y) do continue
				rad := pr if act else pr * 0.7
				if (j == hot_line && i == hot) || (act && i == dsed.drag_pt) do rad += 2
				rl.DrawCircleV(s, rad, rlc(col))
				rl.DrawCircleLinesV(s, rad + 1, rlc(th.s_bg))
			}
		}
	}
	// the mode's hint
	hint := ""
	switch dsed.mode {
	case .X1, .X2, .Y1, .Y2:
		names := [4]string{
			"X1: a labelled tick on the X axis (near its left end)",
			"X2: another tick on the X axis (near its right end)",
			"Y1: a labelled tick on the Y axis (near its bottom)", "Y2: another tick on the Y axis (near its top)",
		}
		hint = tcat(
			"Click ", names[int(dsed.mode) - 1], ", then type its value at the right. Wheel: zoom, right-drag: move.",
		)
	case .Points:
		hint = "Set the axes first: X1, X2, Y1 and Y2 at the right."
		if cal && len(ls) > 1 {
			hint = tcat(
				"Click the line ", line_label(c, kinds_differ(ls)),
				" to add its points, within the axes' limits; drag a point to move it, right-click to remove. Wheel: " +
				"zoom, right-drag: move.",
			)
		} else if cal {
			hint = "Click the curve to add a point, within the axes' limits; drag a point to move it, right-click it " +
				"to remove it. Wheel: zoom, right-drag: move."
		}
		if cal && dsed.trace {
			hint = "Click on the line to trace it (again on a part to redo it); drag a point to move it, right-click " +
				"to remove. Wheel: zoom, right-drag: move."
		}
	}
	hr := Rect{r.x, r.y + r.h - fs() - 12, r.w, fs() + 12}
	fill(hr, {th.panel[0], th.panel[1], th.panel[2], 220})
	text_in(hr, fit_text(hint, hr.w - 20, fs(0.9)), th.fg, 0, fs(0.9), 10)
	if !over || r_contains(hr, ui.mouse) || ui.popup_id != 0 || ui.modal do return
	// clicks
	pic := screen_to_pic(ui.mouse)
	switch dsed.mode {
	case .X1, .X2, .Y1, .Y2:
		ui.cursor = .CROSSHAIR
		if ui.pressed[0] {
			k := int(dsed.mode) - 1
			old := c.image
			switch k {
			case 0: c.image.x[0] = pic[0]
			case 1: c.image.x[2] = pic[0]
			case 2: c.image.y[0] = pic[1]
			case 3: c.image.y[2] = pic[1]
			}
			c.image.set += {k}
			calibration_changed(old)
			sync_image(dsed.sel)
			axn := [4]string{"X1", "X2", "Y1", "Y2"}
			focus_field(tcat("dsed.ax.", axn[k]))
			dsed.mode = next_axis(c)
		}
	case .Points:
		if !cal do return
		inside := px_in_limits(&c.image, pic)
		// outside the limits: the arrow (X11's cursor themes may have no "not allowed" shape)
		ui.cursor = .CROSSHAIR if inside || hot >= 0 || dsed.drag_pt >= 0 else .ARROW
		if ui.pressed[0] {
			if hot >= 0 {
				// a point of another line: that line is selected
				if hot_line != dsed.sel do select(hot_line)
				dsed.drag_pt = hot
			} else if inside && dsed.trace {
				trace_at(c, pic)
			} else if inside {
				append(&c.points, px_to_data(&c.image, pic))
				sort_points(c)
				points_changed()
			} else {
				set_msg("Outside the axes' limits: a point goes between X1 and X2 and between Y1 and Y2.", true)
			}
		}
		cc := cur_curve()
		if dsed.drag_pt >= 0 && dsed.drag_pt < len(cc.points) {
			if ui.down[0] {
				// a point dragged stays within the limits
				cc.points[dsed.drag_pt] = px_to_data(&c.image, clamp_px(&c.image, pic))
				points_changed()
			} else {
				sort_points(cc)
				dsed.drag_pt = -1
			}
		}
		if ui.pressed[1] && hot >= 0 {
			ordered_remove(&dsed.sheet.curves[hot_line].points, hot)
			points_changed()
		}
	}
}

// Traces the line under a click on the picture into the selected line's points: they replace
// its points over the traced part (a line traced again, or a part of it, is redone).
@(private = "file")
trace_at :: proc(c: ^Curve, pic: [2]f64) {
	if len(dsed.pix) == 0 do return
	w, h := dsed.pix_w, dsed.pix_h
	ink, ok := line_ink(dsed.pix, w, h, pic)
	if !ok {
		set_msg("No line under the click: click on the line itself.", true)
		return
	}
	lim := picture_limits(&c.image)
	pts := trace_line(ink, w, h, pic, lim)
	if len(pts) < 2 {
		set_msg("No line under the click: click on the line itself.", true)
		return
	}
	data := make([dynamic][2]f64, context.temp_allocator)
	for p in pts do append(&data, px_to_data(&c.image, p))
	lo, hi := min(data[0][0], data[len(data) - 1][0]), max(data[0][0], data[len(data) - 1][0])
	for i := len(c.points) - 1; i >= 0; i -= 1 {
		if c.points[i][0] >= lo && c.points[i][0] <= hi do ordered_remove(&c.points, i)
	}
	append(&c.points, ..data[:])
	sort_points(c)
	points_changed()
	set_msg(fmt.tprintf(
		"Traced %d points; drag one to move it, right-click to remove it. Where lines meet or cross, check the trace.",
		len(data),
	))
}

// The model's curve over the points' x range, through to_screen.
@(private = "file")
draw_model :: proc(c: ^Curve, col: Color, to_screen: proc(c: ^Curve, p: [2]f64) -> ([2]f32, bool)) {
	if len(c.points) == 0 do return
	lo, hi := c.points[0][0], c.points[0][0]
	for p in c.points {
		lo = min(lo, p[0])
		hi = max(hi, p[0])
	}
	if hi <= lo do return
	// a P-channel or PNP part's curves drawn with the datasheet's signs (not against Tj)
	sg := -1.0 if c.points[len(c.points) / 2][1] < 0 else 1.0
	s := given_sheet()
	N :: 80
	pts: [N + 1][2]f64
	for i in 0 ..= N {
		x := axis_v(f64(i) / N, lo, hi, c.image.xlog && (lo > 0 || hi < 0))
		y := device_def(s.device).curve_y(&s, c, curve_point(c, {x, 0})[0]) // at the x the fit takes it at
		pts[i] = {x, y if c.kind in TJ_CURVES else sg * abs(y)}
	}
	draw_mapped_line(c, pts[:], to_screen, col, 2)
}

// A line through values, mapped to the screen by to_screen; broken where a point does not map.
@(private = "file")
draw_mapped_line :: proc(
	c: ^Curve, pts: [][2]f64, to_screen: proc(c: ^Curve, p: [2]f64) -> ([2]f32, bool), col: Color, width: f32,
) {
	prev: [2]f32
	have := false
	for p in pts {
		s, ok := to_screen(c, p)
		if !ok || math.is_nan(p[1]) || math.is_nan(s.x) || math.is_nan(s.y) {
			have = false
			continue
		}
		if have do line(prev.x, prev.y, s.x, s.y, col, width)
		prev = s
		have = true
	}
}

// The line through a curve's points, as the datasheet draws it: thin, the model's is thicker.
@(private = "file")
draw_joined :: proc(c: ^Curve, col: Color, active: bool, to_screen: proc(c: ^Curve, p: [2]f64) -> ([2]f32, bool)) {
	pts := curve_line_points(c, 160)
	draw_mapped_line(c, pts, to_screen, {col[0], col[1], col[2], 230 if active else 140}, 1.25)
}

// No picture: the points and the model on axes of their own.
@(private = "file")
draw_plain_canvas :: proc(r: Rect, c: ^Curve) {
	info := CURVE_INFO[c.kind]
	pad := r_inset(r, 10)
	pa := pad
	cut_left(&pa, 70 * ui_scale)
	cut_bottom(&pa, fs() * 2 + 10)
	cut_top(&pa, 10)
	cut_right(&pa, 20)
	fill(pa, th.bg)
	stroke(pa, th.border)
	ls := graph_lines(dsed.sel)
	npts := 0
	for j in ls do npts += len(dsed.sheet.curves[j].points)
	if npts == 0 {
		draw_wrapped(
			"No points yet. Load a picture of the datasheet's graph (at the right) and click its curve, or type the " +
			"points in the table.",
			r_inset(pa, 20), th.muted,
		)
		return
	}
	xlog, ylog := c.image.xlog, c.image.ylog
	x0, x1, y0, y1 := math.inf_f64(1), math.inf_f64(-1), math.inf_f64(1), math.inf_f64(-1)
	for j in ls do for p in dsed.sheet.curves[j].points {
		x0, x1 = min(x0, p[0]), max(x1, p[0])
		y0, y1 = min(y0, p[1]), max(y1, p[1])
	}
	// a log axis needs values of one sign
	if xlog && !(x0 > 0 || x1 < 0) do xlog = false
	if ylog && !(y0 > 0 || y1 < 0) do ylog = false
	if x1 == x0 {x0 -= 1; x1 += 1}
	if y1 == y0 {y0 -= abs(y0) * 0.1 + 1e-12; y1 += abs(y1) * 0.1 + 1e-12}
	if !ylog {
		m, lowest := (y1 - y0) * 0.08, y0
		y0, y1 = y0 - m, y1 + m
		if lowest >= 0 do y0 = max(y0, 0)
	} else if y0 > 0 {
		y0, y1 = y0 / 1.5, y1 * 1.5
	} else {
		y0, y1 = y0 * 1.5, y1 / 1.5
	}
	@(static) pm: Plot_Map
	pm = Plot_Map{r = pa, x0 = x0, x1 = x1, y0 = y0, y1 = y1, xlog = xlog, ylog = ylog}
	to_screen :: proc(c: ^Curve, p: [2]f64) -> ([2]f32, bool) {
		tx := axis_t(p[0], pm.x0, pm.x1, pm.xlog)
		ty := axis_t(p[1], pm.y0, pm.y1, pm.ylog)
		if math.is_nan(tx) || math.is_nan(ty) do return {}, false
		return {pm.r.x + f32(tx) * pm.r.w, pm.r.y + pm.r.h - f32(ty) * pm.r.h}, true
	}
	// ticks: 5 on a linear axis, the decades on a log one
	for k in 0 ..= 4 {
		t := f64(k) / 4
		xv := axis_v(t, x0, x1, xlog)
		sx := pa.x + f32(t) * pa.w
		line(sx, pa.y, sx, pa.y + pa.h, th.w_grid, 1)
		lab := show_quantity(xv, info.xu, 3)
		draw_text(lab, sx - text_w(lab, fs(0.8)) / 2, pa.y + pa.h + 4, th.muted, fs(0.8))
		yv := axis_v(t, y0, y1, ylog)
		sy := pa.y + pa.h - f32(t) * pa.h
		line(pa.x, sy, pa.x + pa.w, sy, th.w_grid, 1)
		lab = show_quantity(yv, curve_y_unit(c), 3)
		draw_text(lab, pa.x - text_w(lab, fs(0.8)) - 6, sy - fs(0.8) / 2, th.muted, fs(0.8))
	}
	draw_text(tcat(info.x, " (", info.xu, ")"), pa.x + pa.w / 2 - 30, pa.y + pa.h + fs(0.8) + 8, th.muted, fs(0.85))
	push_clip(pa)
	defer pop_clip()
	if dsed.fit_ok do for j in ls do draw_model(&dsed.sheet.curves[j], line_color(j), to_screen)
	for j in ls do draw_joined(&dsed.sheet.curves[j], line_color(j), j == dsed.sel, to_screen)
	pr := 4 * ui_scale
	for j in ls do for p in dsed.sheet.curves[j].points {
		s, ok := to_screen(c, p)
		if !ok do continue
		rl.DrawCircleV(s, pr if j == dsed.sel else pr * 0.7, rlc(line_color(j)))
	}
	text_in(
		{pa.x, pa.y, pa.w, fs() + 8},
		"data: dots and thin line · model: thick line" if dsed.fit_ok else
		"data: dots and thin line (Fit draws the model)",
		th.muted, 2, fs(0.85), 8,
	)
}
