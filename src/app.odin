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
import os "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

// The application: open schematics (tabs), the window layout, menus, toolbar, status bar
// and every action (menus, toolbar and keys all go through run_action).

Tool :: enum u8 {Select, Wire, Place, Probe, Paste}

Place_Kind :: enum u8 {Part, Ground, Label, Text}

Doc :: struct {
	id:          int,
	path:        string,
	sch:         Schematic,
	shown:       Sch_Shown, // what drawing it needs of all of it (sch_cache.odin)
	dirty:       bool,
	undo, redo:  [dynamic]string,
	// view
	cam:         [2]f32, // schematic point at the centre of the view
	zoom:        f32,
	fitted:      bool,
	user_view:   bool, // zoomed or panned by hand: no automatic refit
	last_rect:   [2]f32,
	// editing
	tool:        Tool,
	place_kind:  Place_Kind,
	place_sym:   string,
	place_value: string, // the value parts being placed get ("": the symbol's own)
	place_lib:   string, // the library of place_value's model (Comp.lib)
	place_rot:   u8,
	place_mirror: bool,
	place_text:  string, // label name or text
	place_port:  Port_Kind, // the label's
	place_directive: bool,
	paste:       Schematic,
	paste_anchor: P,
	wire_active: bool,
	wire_start:  P,
	wire_flip:   bool,
	drag:        Drag,
	probe_from:  int, // net index where a probe drag started (-1)
	// edited in place: a part's name (field 1) or value (2), or a text (3: texts[ti]; ti -1: a
	// new directive at `at`, at the mouse when at_mouse)
	inline:      struct {ci, ti: int, field: u8, r: Rect, at: P, at_mouse: bool},
	// simulation
	run:         Run,
	block:       Doc_Block, // the circuit it is shown as a block of, if it is (sheets.odin)
	pins_kept:   string, // the difference between its ports and its symbol's pins left as it is (sheets.odin)
	op_check:    bool, // the circuit may differ from the one simulated: op_shown looks
	op_stale:    bool, // it does
	sim_override: string,
	pdf_path:    string, // where its PDF was exported to last ("": its results folder)
	wave:        Wave_View, // the waveforms of the shown tab (wave_tabs.odin)
	wave_tabs:   [dynamic]Wave_Tab, // the waveform tabs (none: one); the shown one's view is in wave
	wave_tab:    int,
	waves_docked: bool, // docked by hand: a run does not open their own window again (:waves-window)
	// changed outside Vspice (doc_watch.odin)
	quit_unsaved: bool, // quitting: "Don't save" was answered for it
	disk_retried: bool, // its file could not be read: looked at once more
	results_seen: i64, // its run folder when its results were last shown
	// its waveform setup as its file has it (opened, saved): a reload takes the file's when it changed
	file_waves:   string,
}

Drag_Kind :: enum u8 {None, Pending, Move, Box, Pan, Comp_Text}

Drag :: struct {
	kind:     Drag_Kind,
	start:    [2]f32, // screen
	start_p:  [2]f32, // schematic
	base:     string, // schematic before the move (EDN)
	detach:   bool, // ctrl: move without dragging the wires
	last_d:   P,
	ci:       int, // Comp_Text: the part, and 1 name / 2 value
	field:    u8,
	off0:     P, // its offset when the drag started
}

Dialog_Kind :: enum u8 {
	None, Open, Open_Results, Save_As, Export_Netlist, Export_CSV, Part_Picker, Part_Edit, Label_Name, Text_Edit,
	Sim_Command, Axes, Simulator_Pick, Text_View, Shortcuts, Confirm_Close, Message, About, Trace_Edit, Import_Model,
	Import_Veriloga, Import_Lua, Import_Models, Import_Many, Import_Asc, Import_Netlist, Pick_Program, Appearance,
	Diagnostics, Import_Repair, Model_Table, Pick_Datasheet, Datasheet_Picture, Datasheet_Save_As, Pdf_Options,
	Export_Pdf, Config_Update, Confirm, Parts_Pick, Parts_Review,
}

App :: struct {
	docs:        [dynamic]^Doc,
	cur:         int,
	changes:     int, // counts the schematics' edits and the runs' results (doc_changed)
	next_id:     int,
	show_waves:  bool,
	layout:      Layout,
	split:       f32,
	split_drag:  bool,
	hover_ctx:   Key_Ctx,
	sch_rect:    Rect,
	wave_rect:   Rect,
	status:      string,
	status_err:  bool,
	status_time: f64,
	clipboard:   string, // schematic EDN
	quit:        bool,
	quitting:    bool, // asking about unsaved changes before exit
	dlg:         Dialog_State,
	dlg_win:     int, // the dialog belongs to the waveform window of this schematic id (0: main window)
	menu_open:   string,
	import_for:  int, // the part whose editor started an import (-1: none)
	// an import waiting for the user's answer in the Import_Repair dialog
	import_path:   string,
	import_fixes:  int,
	import_checks: int,
}

app: App

doc :: proc() -> ^Doc {
	if len(app.docs) == 0 do return nil
	return app.docs[clamp(app.cur, 0, len(app.docs) - 1)]
}

doc_title :: proc(d: ^Doc) -> string {
	n := base_name(d.path) if len(d.path) > 0 else fmt.tprintf("untitled-%d", d.id)
	return tcat(n, " •" if d.dirty else "")
}

doc_new :: proc() -> ^Doc {
	d := new(Doc)
	app.next_id += 1
	d.id = app.next_id
	d.sch.comps = make([dynamic]Comp)
	d.sch.wires = make([dynamic]Wire)
	d.sch.flags = make([dynamic]Flag)
	d.sch.texts = make([dynamic]Text)
	d.zoom = S.initial_zoom
	d.probe_from = -1
	wave_init(&d.wave)
	append(&app.docs, d)
	app.cur = len(app.docs) - 1
	editor_tabs_hide()
	return d
}

doc_free :: proc(d: ^Doc) {
	run_stop(&d.run)
	run_free(&d.run)
	sch_free(&d.sch)
	sch_shown_free(&d.shown)
	sch_free(&d.paste)
	for s in d.undo do delete(s)
	for s in d.redo do delete(s)
	delete(d.undo); delete(d.redo)
	delete(d.path); delete(d.place_sym); delete(d.place_value); delete(d.place_lib); delete(d.place_text)
	doc_block_leave(d)
	delete(d.pins_kept)
	delete(d.drag.base); delete(d.sim_override); delete(d.pdf_path); delete(d.file_waves)
	wave_free(&d.wave)
	wave_tabs_free(d)
	free(d)
}

// Simulator of a schematic (of a block shown in its circuit: the circuit's): chosen in the menu, else
// the schematic's own, else settings.
doc_sim :: proc(d: ^Doc) -> ^Simulator_Def {
	c := doc_circuit(d)
	if len(c.sim_override) > 0 {
		if s := simulator_def(c.sim_override); s != nil do return s
	}
	if len(c.sch.simulator) > 0 {
		if s := simulator_def(c.sch.simulator); s != nil do return s
	}
	if s := simulator_def(S.simulator); s != nil do return s
	if len(S.simulators) > 0 do return &S.simulators[0]
	return nil
}

// ---------------------------------------------------------------------------
// Undo

doc_push_undo :: proc(d: ^Doc) {
	doc_push_undo_text(d, sch_to_edn(&d.sch))
}

// Undo snapshot taken earlier (before a drag).
doc_push_undo_text :: proc(d: ^Doc, text: string) {
	append(&d.undo, strings.clone(text))
	for len(d.undo) > S.undo_levels {
		delete(d.undo[0])
		ordered_remove(&d.undo, 0)
	}
	for s in d.redo do delete(s)
	clear(&d.redo)
	doc_changed(d)
}

// d is not as it was saved; what the tabs show of the circuits it may be in is looked at again.
doc_changed :: proc(d: ^Doc) {
	d.dirty = true
	app.changes += 1
	for x in app.docs do x.op_check = true
}

@(private = "file")
doc_restore :: proc(d: ^Doc, text: string) {
	s, err := sch_from_edn(text)
	if len(err) > 0 do return
	doc_set_sch(d, s)
}

// The tab shows s (undo, redo, a reload from disk); its waveforms' traces kept.
doc_set_sch :: proc(d: ^Doc, s: Schematic) {
	waves := strings.clone(d.sch.waves)
	sch_free(&d.sch)
	d.sch = s
	set_str(&d.sch.waves, waves)
	delete(waves)
	doc_changed(d)
	wave_mark_dirty(&d.wave)
}

doc_undo :: proc(d: ^Doc) {
	if len(d.undo) == 0 do return
	append(&d.redo, strings.clone(sch_to_edn(&d.sch)))
	t := pop(&d.undo)
	doc_restore(d, t)
	delete(t)
}

doc_redo :: proc(d: ^Doc) {
	if len(d.redo) == 0 do return
	append(&d.undo, strings.clone(sch_to_edn(&d.sch)))
	t := pop(&d.redo)
	doc_restore(d, t)
	delete(t)
}

// ---------------------------------------------------------------------------
// Files

status :: proc(msg: string, err := false) {
	set_str(&app.status, msg)
	app.status_err = err
	app.status_time = rl.GetTime()
	if err do log.warn(one_line(msg))
}

open_file :: proc(path: string) -> bool {
	p := abs_path(path)
	// simulation results, a table of values: the waveform viewer, a process of its own
	if results_file(p) do return viewer_open_files({p})
	// a device's datasheet sheet: the datasheet model editor
	if file_ext_lower(p) == "edn" {
		if head, ok := read_text(p, context.temp_allocator); ok &&
				(strings.contains(head[:min(len(head), 400)], ":vspice-datasheet") ||
				strings.contains(head[:min(len(head), 400)], ":vspice-mosfet")) {
			return dsed_open(p)
		}
	}
	for d, i in app.docs do if d.path == p {
		app.cur = i
		editor_tabs_hide()
		return true
	}
	sch, warnings, err := load_schematic_file(p)
	if len(err) > 0 {
		log.warnf("cannot open %s: %s", p, one_line(err))
		message("Cannot open", err)
		return false
	}
	// replace an empty untitled tab
	d: ^Doc
	if cd := doc(); cd != nil && len(cd.path) == 0 && !cd.dirty && len(cd.sch.comps) == 0 && len(cd.sch.wires) == 0 {
		d = cd
		sch_free(&d.sch)
	} else {
		d = doc_new()
	}
	d.sch = sch
	if file_ext_lower(p) != "edn" {
		// imported: saving writes an .edn beside it
		d.path = strings.clone(free_edn_path(with_ext(p, "edn")))
		d.dirty = true
	} else {
		d.path = strings.clone(p)
	}
	doc_watch(d)
	d.fitted = false
	doc_waves_load(d, d.sch.waves)
	set_str(&d.file_waves, d.sch.waves)
	recent_add(p)
	log.infof("opened %s%s", p, fmt.tprintf(" (%d warning(s))", len(warnings)) if len(warnings) > 0 else "")
	for w in warnings do log.warn(w)
	// copies saved in it that the library here has other versions of: kept (they are what it
	// was simulated with), but said, so that the part's editor can switch one
	differ_note := ""
	if differing := embedded_differing(
		&d.sch, sch_models(&d.sch, doc_sim(d), dir_of(p)), dir_of(p),
	); len(differing) > 0 {
		differ_note = fmt.tprintf(
			"%d saved model(s) or file(s) differ from your library (%s): File › Update models from the library, or a " +
			"part's editor, switches to the library's version",
			len(differing), copy_refs_text(differing),
		)
		log.info(differ_note)
	}
	if len(warnings) > 0 {
		text := strings.join(warnings, "\n", context.temp_allocator)
		if len(differ_note) > 0 do text = tcat(text, "\n", differ_note)
		message("Opened with warnings", text)
	} else if len(differ_note) > 0 {
		status(tcat("opened ", p, "; ", differ_note))
	} else {
		status(tcat("opened ", p))
	}
	pref_put("last-dir", dir_name(p))
	// the results of its last run, when settings.edn asks for them (nothing said when there are none)
	if S.load_last_results && !d.dirty do sim_run(d, .Load_If_Any)
	return true
}

// path, or the first of "name-2.edn", "name-3.edn" … that no file and no tab has: an imported
// schematic is never saved over another one.
free_edn_path :: proc(path: string) -> string {
	taken :: proc(p: string) -> bool {
		for d in app.docs do if d.path == p do return true
		return file_exists(p)
	}
	p := path
	for n := 2; taken(p); n += 1 do p = tcat(path[:len(path) - len(".edn")], "-", itoa(n), ".edn")
	return p
}

save_doc :: proc(d: ^Doc, path: string) -> bool {
	set_str(&d.sch.waves, doc_waves_save(d))
	sch_embed(&d.sch, dir_of(path))
	if !write_edn(path, sch_to_edn(&d.sch)) {
		log.errorf("cannot write %s", path)
		message("Cannot save", tcat("Could not write ", path))
		return false
	}
	if d.path != path {
		doc_unwatch(d)
		set_str(&d.path, path)
	}
	doc_watch(d) // as Vspice wrote it
	set_str(&d.file_waves, d.sch.waves)
	d.dirty = false
	recent_add(path)
	pref_put("last-dir", dir_name(path))
	log.infof("saved %s", path)
	status(tcat("saved ", path))
	if S.run_on_save do sim_run(doc_circuit(d))
	return true
}

recent_add :: proc(path: string) {
	list := make([dynamic]string, context.temp_allocator)
	append(&list, path)
	for r in pref_list("recent") do if r != path && len(list) < 12 do append(&list, r)
	pref_put_list("recent", list[:])
	prefs_save()
}

doc_close :: proc(i: int) {
	d := app.docs[i]
	for x in app.docs do if x.block.circuit == d.id do doc_block_leave(x)
	if l := wave_link_of(d.id); l != nil do wave_link_close(l)
	doc_unwatch(d)
	doc_free(d)
	ordered_remove(&app.docs, i)
	if i < app.cur do app.cur -= 1 // the tab shown stays the one shown
	if len(app.docs) == 0 do doc_new()
	app.cur = clamp(app.cur, 0, max(0, len(app.docs) - 1))
}

// Closes a tab, asking about unsaved changes first.
request_close :: proc(i: int) {
	// a schematic's waveform window: its own tab closed docks it
	if viewer.linked && i == 0 {
		viewer_dock()
		return
	}
	d := app.docs[i]
	if d.dirty && S.confirm_close {
		app.cur = i
		editor_tabs_hide()
		dialog_open(.Confirm_Close)
		return
	}
	doc_close(i)
}

request_quit :: proc() {
	app.quitting = true
	for t in editors do if t.dirty {
		editor_request_close(t) // asks; then request_quit again
		return
	}
	// every question first, no tab closed: after a Cancel they are all still there. (The loop's end
	// stops their runs: quitting can happen mid-frame, whose rest still draws doc().)
	for d, i in app.docs do if d.dirty && !d.quit_unsaved && S.confirm_close {
		app.cur = i
		editor_tabs_hide()
		dialog_open(.Confirm_Close)
		return
	}
	save_session()
	app.quit = true
}

// Quitting called off (Cancel, a file that could not be saved): the tabs answered "Don't save"
// are asked about again the next time.
quit_cancel :: proc() {
	app.quitting = false
	for d in app.docs do d.quit_unsaved = false
}

save_session :: proc() {
	if viewer.on {
		// the viewer's place (the schematic's window keeps the rest of the session)
		if !rl.IsWindowState({.BORDERLESS_WINDOWED_MODE}) && !rl.IsWindowMaximized() {
			g := window_geometry(main_window())
			if g[2] > 0 && g[3] > 0 do pref_put_edn("wave-window", fmt.tprintf("[%d %d %d %d]", g[0], g[1], g[2], g[3]))
		}
		prefs_save()
		return
	}
	files := make([dynamic]string, context.temp_allocator)
	for d in app.docs do if len(d.path) > 0 && file_exists(d.path) do append(&files, d.path)
	pref_put_list("open-files", files[:])
	if !rl.IsWindowMaximized() && !rl.IsWindowFullscreen() {
		pref_put_edn("window", fmt.tprintf("[%d %d]", rl.GetScreenWidth(), rl.GetScreenHeight()))
	}
	pref_put_bool("maximized", rl.IsWindowMaximized())
	pref_put_bool("show-waves", app.show_waves)
	pref_put("layout", LAYOUT_NAMES[app.layout])
	pref_put_f64("split", f64(app.split))
	prefs_save()
}

// ---------------------------------------------------------------------------
// Simulation

// How sim_run gets the results: by running the simulator, or from the files its last run left
// in the run folder (Simulate › Load last results; on opening, silent when there are none).
Sim_Start :: enum u8 {Run, Load, Load_If_Any}

sim_run :: proc(d: ^Doc, how := Sim_Start.Run) {
	sim := doc_sim(d)
	if sim == nil {
		if how != .Load_If_Any do message("No simulator", "settings.edn has no usable :simulators.")
		return
	}
	if d.run.state == .Running do run_stop(&d.run)
	set_str(&d.sch.waves, doc_waves_save(d))
	if how != .Run {
		stale := run_load(&d.run, &d.sch, d.path, d.id, sim)
		if d.run.state == .Failed {
			if how == .Load do message(tcat(sim.name, ": no results to load"), d.run.message)
			else do run_free(&d.run)
			return
		}
		on_run_done(d)
		// said in a dialog: the status line is soon the probe's hint
		if len(stale) > 0 do message("Results of an earlier circuit", stale)
		return
	}
	run_start(&d.run, &d.sch, d.path, d.id, sim)
	wave_link_run(d)
	if d.run.state == .Failed {
		message(tcat(sim.name, ": cannot run"), d.run.message)
		return
	}
	status(fmt.tprintf("running %s …", sim.name))
}

// What a finished run gives besides its plots: the .meas results, the warnings of parts beyond
// their ratings, and the traces of the waveform viewer (first: the .plot and .meas directives
// may add warnings). The .meas and the ratings wait for vectors read in the background (a big
// raw file in the GUI): run_checks when they are read.
run_results :: proc(d: ^Doc) {
	sim := doc_sim(d)
	loaded := meas_load(&d.run, &d.sch, sim)
	if !ratings_load(&d.run, &d.sch, sim) do loaded = false
	d.run.results_waiting = !loaded && raw_busy()
	if !d.run.results_waiting do run_checks(d)
	op_values_build(&d.run, &d.sch, sim)
	d.op_check = true
	app.changes += 1
	wave_tabs_new_run(d, d.run.live_shown)
}

run_checks :: proc(d: ^Doc) {
	sim := doc_sim(d)
	meas_run(&d.run, &d.sch, sim)
	ratings_check(&d.run, &d.sch, sim)
}

// The run's summary in the status line, with its measurements and the count of its warnings.
@(private = "file")
run_status :: proc(r: ^Run) {
	status(r.message)
	if len(r.measures) > 0 do status(strings.join(r.measures[:], "  ·  ", context.temp_allocator))
	if len(r.warnings) > 0 {
		status(fmt.tprintf(
			"%s – %d warning%s (View › Simulator log)", r.message, len(r.warnings), "" if len(r.warnings) == 1 else "s",
		))
	}
}

// Once a frame: the values read in the background go to what shows them.
@(private = "file")
raw_results_poll :: proc() {
	if !raw_poll() do return
	for d in app.docs {
		d.wave.dirty = true
		if d.run.results_waiting && !raw_busy() {
			d.run.results_waiting = false
			run_checks(d)
			run_status(&d.run)
		}
	}
}

// A run of d ended: finished, failed, stopped by hand or by its timeout. Its waveform window, a
// process of its own, is told; its files are its own, not a run made outside Vspice (doc_watch).
run_ended :: proc(d: ^Doc) {
	wave_link_run(d)
	doc_results_shown(d)
}

on_run_done :: proc(d: ^Doc) {
	r := &d.run
	run_ended(d)
	if r.state == .Failed {
		// the simulator's log straight away, Vspice's summary of the error above it (a run
		// stopped by hand, or one that never started, has no log to show)
		if len(r.log_text) > 0 && !strings.contains(r.message, "stopped") {
			show_text(
				tcat(r.sim_name, " failed – log"),
				tcat(r.message, "\n\n----- ", r.sim_name, " log -----\n\n", r.log_text),
			)
			return
		}
		message(tcat(r.sim_name, " failed"), r.message)
		return
	}
	run_results(d)
	run_status(r)
	waves_show_run(d)
	// probe straight away, whatever tool was active (placing parts, drawing wires …),
	// unless the user is in the middle of a drag or a dialog
	if S.probe_after_run && d.tool != .Probe && d.drag.kind == .None && app.dlg.kind == .None {
		tool_set(d, .Probe)
		if s := doc(); s != d && doc_circuit(s) == d && s.drag.kind == .None do tool_set(s, .Probe)
	}
}

// ---------------------------------------------------------------------------
// Actions

run_action :: proc(name: string) {
	d := doc()
	// the run and the waveforms: the circuit's, when a block of it is shown
	c := doc_circuit(d)
	if strings.has_prefix(name, "wave/") || strings.has_prefix(name, "sim/") && name != "sim/probe" do d = c
	switch name {
	case "view/toggle-waves", "view/netlist", "view/log": d = c
	}
	if d == nil do return
	if viewer.on && !viewer_action(name) do return
	if d.drag.kind == .Move || d.drag.kind == .Comp_Text do drag_finish(d)
	switch name {
	case "file/new":
		doc_new()
	case "file/open":
		dialog_open(.Open_Results if viewer.on else .Open)
	case "file/open-results":
		dialog_open(.Open_Results)
	case "file/reload":
		if viewer.on do viewer_reload()
		else do status("File › Reload is the waveform viewer's: Simulate › Load last results reads a schematic's again")
	case "file/import-model":
		app.import_for = -1
		dialog_open(.Import_Model)
	case "file/import-veriloga":
		app.import_for = -1
		dialog_open(.Import_Veriloga)
	case "file/import-lua":
		app.import_for = -1
		dialog_open(.Import_Lua)
	case "lua/new":
		symed_lua_new()
	case "file/import-models":
		app.import_for = -1
		dialog_open(.Import_Models)
	case "file/model-parts":
		parts_review_open()
	case "file/import-asc":
		dialog_open(.Import_Asc)
	case "file/import-netlist":
		dialog_open(.Import_Netlist)
	case "file/update-models":
		// as vspice --embed --update: the library's versions of the copies that differ
		// (Undo goes back; saving keeps them)
		base := dir_of(d.path) if len(d.path) > 0 else ""
		differing := embedded_differing(&d.sch, sch_models(&d.sch, doc_sim(d), base), base)
		if len(differing) == 0 {
			status("the models saved in the schematic are the same as your library's")
			break
		}
		doc_push_undo(d)
		updated := make([dynamic]string, context.temp_allocator)
		for n in differing do for u in embedded_use_library(&d.sch, n.name, base, n.lib) do append(&updated, u)
		d.dirty = true
		status(tcat(
			"the library's version of ", strings.join(updated[:], ", ", context.temp_allocator),
			" (saved in the schematic when you save it)",
		))
	case "file/save":
		if t, ok := editor_shown(); ok do editor_def(t.kind).save()
		else if len(d.path) == 0 do dialog_open(.Save_As)
		else if save_doc(d, d.path) do sheet_symbol_check(d)
	case "file/save-as":
		dialog_open(.Save_As)
	case "file/close":
		if t, ok := editor_shown(); ok do editor_request_close(t)
		else do request_close(app.cur)
	case "file/export-netlist":
		dialog_open(.Export_Netlist)
	case "file/export-pdf":
		dialog_open(.Pdf_Options)
	case "file/next-tab":
		if len(app.docs) > 0 do app.cur = (app.cur + 1) % len(app.docs)
		editor_tabs_hide()
	case "file/prev-tab":
		if len(app.docs) > 0 do app.cur = (app.cur + len(app.docs) - 1) % len(app.docs)
		editor_tabs_hide()
	case "file/quit":
		request_quit()
	case "edit/undo":
		doc_undo(d)
	case "edit/redo":
		doc_redo(d)
	case "edit/cut":
		sch_copy(d)
		sch_delete_selection(d)
	case "edit/copy":
		sch_copy(d)
	case "edit/paste":
		sch_paste_start(d, app.clipboard)
	case "edit/duplicate":
		sch_copy(d)
		sch_paste_start(d, app.clipboard)
	case "edit/delete":
		sch_delete_selection(d)
	case "edit/select-all":
		sch_select_all(d, true)
	case "edit/rotate":
		sch_rotate(d)
	case "edit/mirror":
		sch_mirror(d)
	case "edit/properties":
		sch_edit_selected(d)
	case "edit/datasheet", "edit/spice-model":
		ci := sch_selected_part(&d.sch)
		ds := name == "edit/datasheet"
		if ci < 0 do status(tcat("select one part to ", "open its datasheet" if ds else "see its SPICE model"), true)
		else if ds do comp_open_datasheet(d, ci)
		else do comp_show_model(d, ci)
	case "edit/cancel":
		sch_cancel(d)
	case "place/wire":
		tool_set(d, .Wire)
	case "place/label":
		dialog_open(.Label_Name)
	case "place/directive":
		inline_text(d, -1)
	case "place/directive-dialog":
		dialog_text(d, -1, true)
	case "place/comment":
		dialog_text(d, -1, false)
	case "place/component":
		// as loomer: a dialog in the main window, or its own window when it was moved there
		if !(pref_bool("parts-own-window") && parts_window_open()) do dialog_open(.Part_Picker)
	case "symbol/new":
		symed_open(nil)
	case "file/create-symbol":
		sheet_symbol_edit(d)
	case "symbol/open-schematic":
		ci := sch_selected_part(&d.sch)
		if ci < 0 do status("select one block to open its schematic", true)
		else do sheet_open(d, ci)
	case "view/parent-schematic":
		sheet_open_parent(d)
	case "model/datasheet":
		dsed_new()
	case "symbol/edit":
		ci := sch_selected_part(&d.sch)
		if ci < 0 do status("select one part to edit its symbol", true)
		else do comp_edit_symbol(d, ci)
	case "place/flip-corner":
		d.wire_flip = !d.wire_flip
	case "view/fit":
		if app.hover_ctx == .Waves && app.show_waves do wave_fit(&c.wave)
		else do d.fitted = false
	case "view/zoom-in":
		if app.hover_ctx == .Waves do wave_zoom(&c.wave, 1 / S.w_zoom_speed)
		else do sch_zoom(d, S.zoom_speed)
	case "view/zoom-out":
		if app.hover_ctx == .Waves do wave_zoom(&c.wave, S.w_zoom_speed)
		else do sch_zoom(d, 1 / S.zoom_speed)
	case "view/toggle-waves":
		if waves_popped_out(d) do toggle_popout(d)
		else do app.show_waves = !app.show_waves
	case "view/parts-sidebar":
		if !S.parts_sidebar {
			status(
				"the parts sidebar is off: :parts-sidebar true under :ui in settings.edn (Help › Settings) turns it on",
			)
		} else do pref_put_bool("parts-sidebar", !pref_bool("parts-sidebar", true))
	case "view/op-values":
		if !S.show_op_values {
			status(
				"the operating point is not written on schematics: :show-op-values true under :schematic in " +
				"settings.edn (Help › Settings) turns it on",
			)
		} else do pref_put_bool("op-values", !pref_bool("op-values", true))
	case "wave/pop-out":
		if viewer.on {
			// the viewer of a schematic: back into its window
			if viewer.linked do viewer_dock()
		} else do toggle_popout(d)
	case "view/full-screen":
		toggle_fullscreen()
	case "view/next-layout":
		app.layout = Layout((int(app.layout) + 1) % len(Layout))
		app.show_waves = true
	case "view/netlist":
		show_netlist(d)
	case "view/log":
		show_log(d)
	case "view/appearance":
		dialog_open(.Appearance)
	case "view/theme":
		if len(themes) > 0 {
			k := 0
			for t, i in themes do if t.name == th.name do k = i
			pick_theme(themes[(k + 1) % len(themes)].name)
		}
	case "sim/run":
		if viewer.on do viewer_reload() // F5 in the waveform viewer: its results read again
		else do sim_run(d)
	case "sim/load-results":
		sim_run(d, .Load)
	case "sim/stop":
		if d.run.state == .Running {
			run_stop(&d.run)
			run_ended(d)
			status("simulation stopped")
		} else if raw_busy() {
			raw_stop()
			status("loading stopped")
		}
	case "sim/edit-command":
		dialog_open(.Sim_Command)
	case "sim/probe":
		tool_set(d, .Select if d.tool == .Probe else .Probe)
	case "sim/simulator":
		dialog_open(.Simulator_Pick)
	case "wave/zoom-back":
		wave_zoom_back(&d.wave)
	case "wave/delete-trace":
		wave_delete_selected(&d.wave)
	case "wave/log-x":
		wave_toggle_log_x(&d.wave, wave_menu_pane(&d.wave))
	case "wave/log-y":
		wave_toggle_log_y(&d.wave, wave_menu_pane(&d.wave))
	case "wave/axes":
		wave_axes_dialog(d, wave_menu_pane(&d.wave))
	case "wave/cursor1":
		wave_toggle_cursor(&d.wave, 0)
	case "wave/cursor2":
		wave_toggle_cursor(&d.wave, 1)
	case "wave/marker":
		wave_add_marker_at_mouse(&d.wave)
	case "wave/add-pane":
		wave_add_pane(&d.wave)
	case "wave/delete-pane":
		wave_request_delete_pane(wave_menu_pane(&d.wave))
	case "wave/split-pane":
		wave_split_pane(&d.wave, wave_menu_pane(&d.wave))
	case "wave/new-tab":
		// the waveforms not open: opened, with their one tab; open: a second tab
		if waves_card_shown(d) || waves_popped_out(d) || viewer.on do wave_tab_new(d)
		else {
			app.show_waves = true
			wave_tabs_ensure(d)
		}
	case "wave/close-tab":
		wave_request_close_tab(d.wave_tab)
	case "wave/clear":
		wave_clear(&d.wave)
	case "wave/export-csv":
		dialog_open(.Export_CSV)
	case "wave/next-plot":
		wave_next_plot(&d.wave, &d.run, &d.sch, doc_sim(d))
	case "help/shortcuts":
		dialog_open(.Shortcuts)
	case "help/settings":
		if e := open_text_file(settings_path); len(e) > 0 do message("Settings", e)
	case "help/config-folder":
		if e := open_folder(config_dir()); len(e) > 0 do message("Config folder", e)
	case "help/config-update":
		config_update_open()
	case "help/diagnostics":
		show_diagnostics()
	case "help/about":
		dialog_open(.About)
	case:
		if strings.has_prefix(name, "place/") {
			sym := symbol_find(name[6:])
			if sym != nil do place_symbol(d, sym)
		}
	}
}

// Places parts of a symbol with a model (picked in the model table).
// lib: the library file the model is from (Comp.lib), "" for one its name finds.
place_model :: proc(d: ^Doc, sym: ^Symbol, value, lib: string) {
	place_symbol(d, sym)
	set_str(&d.place_value, value)
	set_str(&d.place_lib, lib)
	log.infof("placing %s with the model %s", sym.name, value)
}

place_symbol :: proc(d: ^Doc, sym: ^Symbol) {
	switch sym.kind {
	case .Label:
		dialog_open(.Label_Name)
		return
	case .Ground:
		tool_set(d, .Place)
		d.place_kind = .Ground
	case .Part:
		tool_set(d, .Place)
		d.place_kind = .Part
	}
	set_str(&d.place_sym, sym.name)
	set_str(&d.place_value, "")
	set_str(&d.place_lib, "")
	d.place_rot = 0
	d.place_mirror = false
}

tool_set :: proc(d: ^Doc, t: Tool) {
	d.tool = t
	d.wire_active = false
	if d.drag.kind == .Move || d.drag.kind == .Comp_Text do drag_finish(d)
	d.drag.kind = .None
	d.probe_from = -1
	if t != .Select do sch_select_all(d, false)
}

// Items of the menus' submenus.
menu_submenu :: proc(label: string) -> []string {
	items := make([dynamic]string, context.temp_allocator)
	switch label {
	case "Open recent":
		names := recent_labels()
		for n in names do append(&items, n)
		if len(names) == 0 do append(&items, "~No recent files")
		else do append(&items, "-", "Clear the list")
	case "Theme":
		for t in themes do append(&items, tcat("✓ " if t.name == th.name else "   ", t.name))
	case "Import":
		labels := IMPORT_LABELS
		for l in labels do append(&items, l)
	}
	return items[:]
}

// The recent files as File › Open recent lists them: the name, and its folder's name when
// another has the same name.
recent_labels :: proc() -> []string {
	recent := pref_list("recent")
	out := make([]string, len(recent), context.temp_allocator)
	for r, i in recent {
		out[i] = base_name(r)
		for q in recent do if q != r && base_name(q) == out[i] {
			out[i] = tcat(out[i], "  (", base_name(dir_name(r)), ")")
			break
		}
	}
	return out
}

// File › Import ▸
IMPORT_LABELS :: [?]string{
	"SPICE model…", "Multiple SPICE models…", "Verilog-A device (.va)…", "Lua block (.lua)…", "-",
	"LTspice schematic (.asc)…", "SPICE netlist (.cir .net …)…", "-", "Parts of model files…",
}
IMPORT_ACTIONS :: [?]string{
	"file/import-model", "file/import-models", "file/import-veriloga", "file/import-lua", "", "file/import-asc",
	"file/import-netlist", "", "file/model-parts",
}

pick_theme :: proc(name: string) {
	theme_set(name)
	prefs_save()
	if len(S.theme) > 0 && S.theme != name {
		status(tcat("settings.edn sets :ui :theme \"", S.theme, "\" – change it there"), true)
	}
	if viewer.on do viewer_theme_picked(name)
	else do wave_links_theme(name)
}

app_on_settings_changed :: proc() {
	theme_apply()
	ui_scale = S.scale if S.scale > 0 else default_ui_scale()
	fonts_init()
	rl.SetTargetFPS(i32(S.fps))
	for d in app.docs do wave_mark_dirty(&d.wave)
	if len(config_errors) > 0 || len(shortcut_errors) > 0 {
		all := make([dynamic]string, context.temp_allocator)
		append(&all, ..config_errors[:])
		append(&all, ..shortcut_errors[:])
		message("Problems in the configuration files", strings.join(all[:], "\n", context.temp_allocator))
	} else {
		status("settings reloaded")
	}
}

// ---------------------------------------------------------------------------
// Keyboard

handle_keys :: proc() {
	if ui.modal || ui.popup_id != 0 do return
	if editor_tab_shown() && cur_popout == nil do return // the editors in tabs have keys of their own
	for &a in actions {
		if a.ctx != .Global && a.ctx != app.hover_ctx do continue
		if viewer.on && !viewer_action(a.name) do continue
		for c in a.keys {
			plain := !c.ctrl && !c.alt && !(c.key >= .F1 && c.key <= .F12)
			if typing() && (plain || c.ctrl) do continue
			if chord_pressed(c, a.repeat, ui.ctrl, ui.shift, ui.alt) {
				run_action(a.name)
				return
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Window

// One item of a menu-bar menu: the text the menu draws and what picking it does.
Menu_Entry :: struct {
	item:   string, // as the menu draws it: "-" a line, "~" disabled, "✓ " checked, then "\t" and the keys
	action: string, // the action it runs (run_action), or else
	pick:   proc(arg: string), // what it does, with arg
	arg:    string,
	sub:    proc(i: int), // a submenu (its items from menu_submenu): what picking its item i does
}

MENUS := [?]string{"File", "Edit", "Place", "Symbols", "View", "Simulate", "Waveforms", "Help"}
OPEN_RESULTS :: "Open results (.raw, .csv)…" // File › (the schematics' window and the viewer's)
VIEWER_MENUS := [?]string{"File", "View", "Waveforms", "Help"}

// The menu bar's menus: the waveform viewer has those of the waveforms.
menu_names :: proc() -> []string {return VIEWER_MENUS[:] if viewer.on else MENUS[:]}

menu_entries :: proc(name: string) -> []Menu_Entry {
	d := doc()
	items := make([dynamic]Menu_Entry, context.temp_allocator)
	// an action, with its keys; checked: a tick before it; enabled false: greyed out
	act :: proc(items: ^[dynamic]Menu_Entry, label, action: string, checked := false, enabled := true) {
		t := action_item(tcat("✓ ", label) if checked else label, action)
		append(items, Menu_Entry{item = t if enabled else tcat("~", t), action = action})
	}
	other :: proc(items: ^[dynamic]Menu_Entry, text: string, pick: proc(arg: string), arg := "") {
		append(items, Menu_Entry{item = text, pick = pick, arg = arg})
	}
	sep :: proc(items: ^[dynamic]Menu_Entry) {append(items, Menu_Entry{item = "-"})}
	// a file or a folder
	open :: proc(path: string) {
		e := open_folder(path) if dir_exists(path) else open_text_file(path)
		if len(e) > 0 do message("Open", e)
	}
	// the end of both windows' View menus: the theme, and the scale and text sizes in one dialog
	view_look :: proc(items: ^[dynamic]Menu_Entry) {
		append(
			items, Menu_Entry{item = "Theme\t▸", sub = proc(i: int) {if i < len(themes) do pick_theme(themes[i].name)}},
		)
		act(items, "Appearance (scale, text size)…", "view/appearance")
	}
	if viewer.on do switch name {
	case "File":
		act(&items, OPEN_RESULTS, "file/open-results"); act(&items, "Reload", "file/reload", enabled = len(d.path) > 0)
		sep(&items)
		act(&items, "Close", "file/close"); act(&items, "Quit", "file/quit")
		return items[:]
	case "View":
		act(&items, "Full screen", "view/full-screen")
		sep(&items)
		view_look(&items)
		return items[:]
	}
	switch name {
	case "File":
		act(&items, "New", "file/new"); act(&items, "Open…", "file/open")
		act(&items, OPEN_RESULTS, "file/open-results")
		append(&items, Menu_Entry{item = "Open recent\t▸", sub = proc(i: int) {
			recent := pref_list("recent")
			switch {
			case i < len(recent): open_file(recent[i])
			case i == len(recent) + 1:
				pref_put_list("recent", {})
				prefs_save()
				status("recent files cleared")
			}
		}})
		act(&items, "Save", "file/save"); act(&items, "Save as…", "file/save-as")
		sep(&items)
		append(&items, Menu_Entry{item = "Import\t▸", sub = proc(i: int) {
			actions := IMPORT_ACTIONS
			if i < len(actions) && len(actions[i]) > 0 do run_action(actions[i])
		}})
		act(&items, "Update models from the library", "file/update-models")
		act(&items, "Model from datasheet…", "model/datasheet")
		sep(&items)
		// (the waveforms' CSV: Waveforms › Export CSV…)
		act(&items, "Export PDF…", "file/export-pdf"); act(&items, "Export netlist…", "file/export-netlist")
		sep(&items)
		act(&items, "Close", "file/close"); act(&items, "Quit", "file/quit")
	case "Edit":
		act(&items, "Undo", "edit/undo", enabled = len(d.undo) > 0)
		act(&items, "Redo", "edit/redo", enabled = len(d.redo) > 0)
		sep(&items)
		act(&items, "Cut", "edit/cut"); act(&items, "Copy", "edit/copy"); act(&items, "Paste", "edit/paste")
		act(&items, "Duplicate", "edit/duplicate"); act(&items, "Delete", "edit/delete")
		sep(&items)
		act(&items, "Select all", "edit/select-all")
		sep(&items)
		act(&items, "Rotate", "edit/rotate"); act(&items, "Mirror", "edit/mirror")
		sep(&items)
		act(&items, "Properties…", "edit/properties"); act(&items, "Datasheet", "edit/datasheet")
		act(&items, "SPICE model", "edit/spice-model")
	case "Place":
		// what goes on the schematic (importing models and files: File › Import)
		act(&items, "Part…", "place/component"); act(&items, "Wire", "place/wire")
		act(&items, "Ground", "place/ground"); act(&items, "Net label…", "place/label")
		sep(&items)
		act(&items, "SPICE directive…", "place/directive-dialog"); act(&items, "Comment…", "place/comment")
	case "Symbols":
		// making symbols, then the selected part's, then their files (importing models: File › Import)
		ci := sch_selected_part(&d.sch)
		act(&items, "New symbol…", "symbol/new")
		act(&items, "Create symbol from schematic…", "file/create-symbol")
		act(&items, "New Lua block…", "lua/new")
		sep(&items)
		act(&items, "Edit the selected part's symbol…", "symbol/edit", enabled = ci >= 0)
		act(
			&items, "Open the selected block's schematic", "symbol/open-schematic",
			enabled = ci >= 0 && block_symbol(&d.sch.comps[ci]) != nil,
		)
		act(&items, "Back from the block", "view/parent-schematic", enabled = in_circuit(d))
		sep(&items)
		other(&items, "Symbols folder", open, user_symbols_dir())
	case "View":
		act(&items, "Fit to window", "view/fit"); act(&items, "Zoom in", "view/zoom-in")
		act(&items, "Zoom out", "view/zoom-out")
		sep(&items)
		act(&items, "Waveforms", "view/toggle-waves", checked = app.show_waves)
		act(&items, "Move the waveforms", "view/next-layout")
		// (on in settings.edn)
		if S.parts_sidebar {
			act(&items, "Parts sidebar", "view/parts-sidebar", checked = pref_bool("parts-sidebar", true))
		}
		// (on in settings.edn)
		if S.show_op_values do act(&items, "Operating point", "view/op-values", checked = pref_bool("op-values", true))
		act(&items, "Full screen", "view/full-screen") // (the waveforms in their own window: the Waveforms menu)
		sep(&items)
		act(&items, "Netlist", "view/netlist"); act(&items, "Simulator log", "view/log")
		sep(&items)
		view_look(&items)
	case "Simulate":
		act(&items, "Run", "sim/run")
		act(&items, "Stop", "sim/stop", enabled = doc_circuit(d).run.state == .Running || raw_busy())
		act(&items, "Load last results", "sim/load-results")
		act(&items, "Edit simulation command…", "sim/edit-command")
		sep(&items)
		act(&items, "Probe", "sim/probe", checked = doc().tool == .Probe)
		sep(&items)
		cur := doc_sim(d)
		for sim in S.simulators {
			other(&items, tcat(
				"✓ " if cur != nil && cur.id == sim.id else "   ", "Simulator: ", sim.name,
			), proc(id: string) {
				set_str(&doc_circuit(doc()).sim_override, id)
				status(tcat("simulator: ", simulator_def(id).name))
			}, sim.id)
		}
		act(&items, "Simulators and their programs…", "sim/simulator")
	case "Waveforms":
		// traces, tabs, panes, the axes, cursors, then the window and the export
		c := doc_circuit(d)
		wp := wave_menu_pane(&c.wave)
		other(&items, "Add trace…", proc(_: string) {dialog_trace(doc_circuit(doc()), -1, -1)})
		act(&items, "Remove all traces", "wave/clear")
		act(&items, "Next analysis", "wave/next-plot")
		sep(&items)
		act(&items, "New waveform tab", "wave/new-tab"); act(&items, "Close waveform tab", "wave/close-tab")
		act(&items, "Add plot pane", "wave/add-pane"); act(&items, "Delete plot pane", "wave/delete-pane")
		act(&items, "Split by trace", "wave/split-pane", enabled = wave_pane_splittable(&c.wave, wp))
		sep(&items)
		// (view/fit fits whatever the mouse is over, here the menu)
		other(&items, action_item("Fit", "view/fit"), proc(_: string) {wave_fit(&doc_circuit(doc()).wave)})
		act(&items, "Previous zoom", "wave/zoom-back")
		act(&items, "Logarithmic x axis", "wave/log-x", checked = c.wave.log_x)
		act(&items, "Logarithmic y axis", "wave/log-y", checked = wp < len(c.wave.panes) && c.wave.panes[wp].log_y)
		act(&items, "Axes…", "wave/axes")
		sep(&items)
		act(&items, "Cursor 1", "wave/cursor1"); act(&items, "Cursor 2", "wave/cursor2")
		act(&items, "Marker at the mouse", "wave/marker")
		sep(&items)
		if viewer.linked do act(&items, "Back into the schematic's window", "wave/pop-out")
		else if !viewer.on do act(&items, "In their own window", "wave/pop-out", checked = waves_popped_out(c))
		act(&items, "Export CSV…", "wave/export-csv")
	case "Help":
		// the same layout as zapped's and loomer's Help menus
		act(&items, "Keyboard shortcuts…", "help/shortcuts")
		sep(&items)
		act(&items, "Settings (settings.edn)", "help/settings")
		other(&items, "Themes (themes.edn)", open, themes_file)
		other(&items, "Shortcuts (shortcuts.edn)", open, shortcuts_file)
		act(&items, "Config folder", "help/config-folder")
		act(&items, "Check for new settings…", "help/config-update")
		sep(&items)
		act(&items, "Diagnostics…", "help/diagnostics"); act(&items, "About Vspice", "help/about")
	}
	return items[:]
}

// The items of a menu as the menu widget draws them.
menu_items :: proc(name: string) -> []string {
	entries := menu_entries(name)
	items := make([]string, len(entries), context.temp_allocator)
	for e, i in entries do items[i] = e.item
	return items
}

// Does what item idx of a menu does (the submenu item picked, ui.sub_result, for a submenu).
menu_pick :: proc(name: string, idx: int) {
	entries := menu_entries(name)
	if idx < 0 || idx >= len(entries) do return
	e := entries[idx]
	switch {
	case e.sub != nil:
		if ui.sub_result >= 0 do e.sub(ui.sub_result)
		ui.sub_result = -1
	case e.pick != nil: e.pick(e.arg)
	case len(e.action) > 0: run_action(e.action)
	}
}

// For the test hook: picks the item of a menu by its label (without its marks and keys), and
// for a submenu the item of the submenu.
test_menu_pick :: proc(path: string) {
	parts := strings.split(path, "/", context.temp_allocator)
	if len(parts) < 2 do return
	for it, i in menu_items(parts[0]) {
		label, _ := menu_split(it)
		if strings.trim_left(label, "✓ ~") != parts[1] do continue
		if len(parts) > 2 {
			for x, j in menu_submenu(parts[1]) do if strings.trim_left(x, "✓ ") == parts[2] do ui.sub_result = j
			if ui.sub_result < 0 do break
		}
		menu_pick(parts[0], i)
		return
	}
	log.warnf("test: no menu item %s", path)
}

draw_menubar :: proc(r: Rect) {
	fill(r, th.bar)
	line(r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h - 1, th.border)
	x := r.x + 4
	for m in menu_names() {
		w := text_w(m) + 20
		mr := Rect{x, r.y + 2, w, r.h - 4}
		id := tcat("menu.", m)
		open := app.menu_open == m && ui.popup_id == id_of(id)
		if hover(mr) || open {
			fill_round(mr, th.pressed if open else th.hover, 4)
			// sliding between menus while one is open
			if ui.popup_id != 0 && len(app.menu_open) > 0 && app.menu_open != m && r_contains(mr, ui.mouse) {
				app.menu_open = m
				open_menu(id, mr.x, mr.y + mr.h + 2, menu_items(m))
			}
		}
		if hover(mr) && ui.pressed[0] {
			app.menu_open = m
			open_menu(id, mr.x, mr.y + mr.h + 2, menu_items(m))
		}
		text_in(mr, m, th.fg, 1)
		if idx := menu_result(id); idx >= 0 do menu_pick(m, idx)
		x += w
	}
	// theme picker in the top-right corner, as in loomer
	rr := r
	if len(themes) > 0 && r.w > x + 260 * ui_scale {
		names := make([dynamic]string, context.temp_allocator)
		sel := 0
		for t, i in themes {
			append(&names, t.name)
			if t.name == th.name do sel = i
		}
		cw: f32 = 0
		for n in names do cw = max(cw, text_w(n))
		cw = min(cw + 40, 220 * ui_scale)
		cr := cut_right(&rr, cw + 6)
		cr = {cr.x, r.y + 3, cw, r.h - 6}
		// "Theme" before the box, as in loomer
		lw := text_w("Theme") + 8
		lr := cut_right(&rr, lw)
		text_in({lr.x, r.y, lw, r.h}, "Theme", th.muted, 2, 0, 4)
		if combo("menubar.theme", cr, names[:], &sel) do pick_theme(names[sel])
		if hover(cr) do tooltip(id_of("menubar.theme"), "Theme (also in the View menu; themes.edn)")
	}
	// run state on the right
	d := doc_circuit(doc())
	if d.run.state == .Running {
		s := fmt.tprintf("%s running  %.1f s", d.run.sim_name, d.run.elapsed)
		text_in(rr, s, th.warn, 2, fs(0.9), 12)
	} else if what, done, ok := raw_progress(); ok {
		// a big raw file's values, read in the background
		s := fmt.tprintf("loading %s  %d %%", what, int(done * 100))
		text_in(rr, fit_text(s, rr.w - 24, fs(0.9)), th.warn, 2, fs(0.9), 12)
	}
}

// The toolbar: a card under the menu bar (r has room for CARD_GAP above it and at the sides).
draw_toolbar :: proc(r: Rect) {
	g := CARD_GAP * ui_scale
	cr := Rect{r.x + g, r.y + g, r.w - 2 * g, r.h - g}
	card_panel(cr)
	d := doc()
	b := r_inset(cr, 3)
	b = {b.x + 4 * ui_scale, b.y, b.w - 8 * ui_scale, b.h}
	h := b.h
	tb :: proc(
		b: ^Rect, id, label, tip: string, enabled := true, selected := false, col: Color = {}, icon := Icon.None,
	) -> bool {
		w := max(text_w(label) + 18 + (fs(0.8) + (6 if len(label) > 0 else 0) if icon != .None else 0), b.h)
		if w > b.w {
			// no room: neither it nor the items after it (not drawn over each other)
			b.w = 0
			return false
		}
		r := cut_left(b, w)
		cut_left(b, 2)
		return tool_button(id, r, label, enabled, selected, tip, col, icon)
	}
	sep :: proc(b: ^Rect) {
		r := cut_left(b, 10)
		line(r.x + 5, r.y + 4, r.x + 5, r.y + r.h - 4, th.border)
	}
	ks :: with_keys
	// the waveform pane, on the right: once there are results to show
	if len(d.run.plots) > 0 && b.w > 260 {
		// named for what a click does; as wide as the longer label, so it does not jump
		label := "Hide waveforms" if app.show_waves else "Show waveforms"
		wr := cut_right(&b, max(text_w("Hide waveforms"), text_w("Show waveforms")) + 18)
		cut_right(&b, 6)
		if tool_button("tb.waves", wr, label, true, false, ks("Show / hide the waveform pane", "view/toggle-waves")) {
			run_action("view/toggle-waves")
		}
	}
	// the items of :ui :toolbar in settings.edn, in their order
	for it, n in S.toolbar_items {
		if b.w < 24 do break
		switch it.kind {
		case .Sep:
			sep(&b)
		case .Part:
			sym := symbol_find(it.name)
			if sym == nil do continue // reported by the settings check (toolbar_unknown)
			// Vspice's own parts by their letter (R, C, D …), others by their short name
			short := sym.prefix if len(sym.prefix) > 0 && symbol_is_builtin(sym) else sym.name
			if sym.kind == .Ground {
				if tb_part(
					&b, tcat("tb.p.", it.name), sym, "GND", ks(sym.desc, "place/ground"),
					d.tool == .Place && d.place_kind == .Ground,
				) {
					run_action("place/ground")
				}
			} else if tb_part(
				&b, tcat("tb.p.", it.name), sym, short, ks(sym.desc, tcat("place/", it.name)),
				d.tool == .Place && d.place_kind == .Part && d.place_sym == it.name,
			) {
				place_symbol(d, sym)
			}
		case .Action:
			if tb(&b, fmt.tprintf("tb.a.%d", n), it.label, ks(action_desc(it.name), it.name)) do run_action(it.name)
		case .Button:
			switch it.name {
			case "new": if tb(&b, "tb.new", "New", ks("New schematic", "file/new")) do run_action("file/new")
			case "open":
				if tb(&b, "tb.open", "Open", ks("Open a schematic (.edn or LTspice .asc)", "file/open")) {
					run_action("file/open")
				}
			case "save": if tb(&b, "tb.save", "Save", ks("Save", "file/save")) do run_action("file/save")
			case "undo":
				if tb(&b, "tb.undo", "Undo", ks("Undo", "edit/undo"), len(d.undo) > 0) do run_action("edit/undo")
			case "redo":
				if tb(&b, "tb.redo", "Redo", ks("Redo", "edit/redo"), len(d.redo) > 0) do run_action("edit/redo")
			// the parts as their own symbols, with a short name beside them (as KiPI's toolbar)
			case "wire":
				if tb_part(&b, "tb.wire", nil, "Wire", ks("Draw wires", "place/wire"), d.tool == .Wire) {
					run_action("place/wire")
				}
			case "ground":
				if tb_part(
					&b, "tb.gnd", symbol_find("ground"), "GND", ks("Ground", "place/ground"),
					d.tool == .Place && d.place_kind == .Ground,
				) {
					run_action("place/ground")
				}
			case "label":
				if tb_part(
					&b, "tb.label", nil, "Label", ks("Net label", "place/label"),
					d.tool == .Place && d.place_kind == .Label,
				) {
					run_action("place/label")
				}
			case "parts":
				if tb(&b, "tb.parts", "Parts…", ks("Part picker", "place/component")) do run_action("place/component")
			case "directive":
				if tb(&b, "tb.dir", ".op", ks("SPICE directive", "place/directive")) do run_action("place/directive")
			case "sim-command":
				if tb(&b, "tb.cmd", "Sim cmd…", ks("Edit the simulation command", "sim/edit-command")) {
					run_action("sim/edit-command")
				}
			case "probe":
				if tb(
					&b, "tb.probe", "Probe",
					ks("Probe mode: click a wire for its voltage, a part for its current", "sim/probe"), true,
					d.tool == .Probe,
				) {
					run_action("sim/probe")
				}
			case "simulator": toolbar_simulator(&b, d, h)
			case "run":
				cut_left(&b, 4)
				if doc_circuit(d).run.state == .Running {
					if tb(&b, "tb.stop", "Stop", ks("Stop the simulation", "sim/stop"), true, false, th.err, .Stop) {
						run_action("sim/stop")
					}
				} else {
					if tb(&b, "tb.run", "Run", ks("Run the simulation", "sim/run"), true, false, th.ok, .Play) {
						run_action("sim/run")
					}
				}
			}
		}
	}
}

// The toolbar's simulator choice, and the button of the simulators dialog beside it.
@(private = "file")
toolbar_simulator :: proc(b: ^Rect, d: ^Doc, h: f32) {
	cut_left(b, 6)
	names := make([dynamic]string, context.temp_allocator)
	sel := 0
	cur := doc_sim(d)
	for s, i in S.simulators {
		append(&names, s.name)
		if cur != nil && s.id == cur.id do sel = i
	}
	if len(names) == 0 || b.w <= 140 do return
	cr := cut_left(b, 120 * ui_scale)
	if combo("tb.sim", {cr.x, cr.y + 2, cr.w, h - 4}, names[:], &sel) {
		set_str(&doc_circuit(d).sim_override, S.simulators[sel].id)
		status(tcat("simulator: ", S.simulators[sel].name))
	}
	// marked when the chosen simulator's program is missing
	missing := cur == nil || len(cur.command) == 0
	if !missing {
		_, found := find_program(cur.command[0])
		missing = !found
	}
	tip := tcat(cur.name, ": program not found – set its path here") if missing && cur != nil else
		"Simulators and their programs"
	k := action_keys_text("sim/simulator")
	if len(k) > 0 do tip = tcat(tip, "  (", k, ")")
	w := max(text_w("" if missing else "…") + 18 + (fs(0.8) + 6 if missing else 0), b.h)
	r := cut_left(b, w)
	cut_left(b, 2)
	if tool_button(
		"tb.simset", r, "" if missing else "…", true, false, tip, th.warn if missing else {},
		.Warn if missing else .None,
	) {
		run_action("sim/simulator")
	}
}

// A toolbar button that shows a part as its symbol (sym nil: a wire or a net label, drawn
// here), then a short name. The full name and the shortcut are in the tooltip.
tb_part :: proc(b: ^Rect, id: string, sym: ^Symbol, short, tip: string, selected: bool) -> bool {
	is := b.h - 6 * ui_scale // the icon's height
	// a tall part (a resistor) lies on its side, in a wider box, so it reads at this size
	ext := sym.hi - sym.lo if sym != nil else {}
	rot: u8 = 3 if sym != nil && sym.kind == .Part && ext.y > ext.x * 1.3 else 0
	iw := is * 1.4 if rot != 0 else is
	r := cut_left(b, iw + 5 * ui_scale + text_w(short) + 14 * ui_scale)
	cut_left(b, 2)
	clicked := tool_button(id, r, "", true, selected, tip)
	ir := Rect{r.x + 7 * ui_scale, r.y + (r.h - is) / 2, iw, is}
	col := th.fg
	lw := max(1, 1.4 * ui_scale)
	if sym != nil {
		e := ext.yx if rot != 0 else ext
		z := min(ir.w / max(e.x, 0.01), ir.h / max(e.y, 0.01))
		v := View{
			r = ir, c = {ir.x + ir.w / 2, ir.y + ir.h / 2}, cam = xform_f({0, 0}, rot, false, (sym.lo + sym.hi) / 2),
			z = z,
		}
		draw_symbol_gfx(v, sym, {0, 0}, rot, false, col, lw)
	} else if short == "Wire" {
		// a wire with a bend and a junction dot
		x0, x1, xm := ir.x, ir.x + ir.w, ir.x + ir.w / 2
		y0, y1 := ir.y + ir.h * 0.8, ir.y + ir.h * 0.2
		line(x0, y0, xm, y0, col, lw)
		line(xm, y0, xm, y1, col, lw)
		line(xm, y1, x1, y1, col, lw)
		rl.DrawCircleV({xm, y0}, 2.5 * ui_scale, rlc(col))
	} else {
		// a net label: a tag pointing right
		x0, x1 := ir.x, ir.x + ir.w
		yt, ym, yb := ir.y + ir.h * 0.28, ir.y + ir.h / 2, ir.y + ir.h * 0.72
		xp := x1 - ir.h * 0.22
		line(x0, yt, xp, yt, col, lw)
		line(xp, yt, x1, ym, col, lw)
		line(x1, ym, xp, yb, col, lw)
		line(xp, yb, x0, yb, col, lw)
		line(x0, yb, x0, yt, col, lw)
	}
	draw_text(short, ir.x + iw + 5 * ui_scale, r.y + (r.h - fs()) / 2, col)
	return clicked
}

// The tabs in r: a strip of its own on the window's colour (strip), or on a card's header.
draw_tabs :: proc(r: Rect, strip := true) {
	if strip do fill(r, th.bg) // the window's colour, as around the cards
	x := r.x + CARD_GAP * ui_scale
	for d, i in app.docs {
		title := doc_title(d)
		if in_circuit(d) do title = tcat(title, " (", d.block.refs, ")")
		sel := i == app.cur && !editor_tab_shown()
		// on the card: the schematic's colour
		switch tab_item(
			tcat("tab.", itoa(d.id)), r, &x, title, sel, d.path if len(d.path) > 0 else "not saved yet",
			{} if strip else th.s_bg,
		) {
		case .Close:
			request_close(i)
			return
		case .Open:
			app.cur = i
			editor_tabs_leave(title)
		case .None:
		}
	}
	draw_editor_tabs(r, &x)
	if viewer.on {
		if tool_button(
			"tab.new", {x + 2, r.y + 3, r.h - 3, r.h - 3}, "+", true, false,
			with_keys(OPEN_RESULTS, "file/open-results"),
		) {
			run_action("file/open-results")
		}
	} else if tool_button("tab.new", {x + 2, r.y + 3, r.h - 3, r.h - 3}, "+", true, false, "New schematic") {
		run_action("file/new")
	}
}

tool_hint :: proc(d: ^Doc) -> string {
	if viewer.on {
		return "Drag: zoom · middle-drag or Space+drag: pan · wheel: zoom · 1 and 2: cursors · right-click: the " +
			"pane's menu · F5: read the results again"
	}
	switch d.tool {
	case .Select:
		return "Click to select, drag to move (Ctrl+drag detaches wires), drag on empty space to select an area. " +
			"Drag a part's name or value to move it. Double-click to edit. Letters place parts (R C L D V I Q M …)."
	case .Wire:
		if d.wire_active {
			return "Click to add a corner, click a pin or wire to finish. Space flips the corner, right-click or Esc " +
				"ends the wire."
		}
		return "Click to start a wire. Wires may run through parts: they connect only at the pins."
	case .Place:
		return "Click to place. Ctrl+R rotates, Ctrl+E mirrors, right-click or Esc stops."
	case .Paste:
		return "Click to paste. Ctrl+R rotates, Esc cancels."
	case .Probe:
		return "Probe: click a wire for its voltage, drag from one wire to another for the difference, click a part " +
			"for its current (Alt+click: power). Ctrl+click: new pane. Esc stops."
	}
	return ""
}

draw_statusbar :: proc(r: Rect) {
	fill(r, th.bar)
	line(r.x, r.y, r.x + r.w, r.y, th.border)
	d := doc()
	msg := app.status
	col := th.err if app.status_err else th.muted
	if len(msg) == 0 || rl.GetTime() - app.status_time > 8 {
		msg = tool_hint(d)
		col = th.muted
	} else do idle_redraw_at(app.status_time + 8.001)
	right := ""
	if sim := doc_sim(d); sim != nil && !(viewer.on && !viewer.linked) do right = sim.name
	if r := &doc_circuit(d).run; r.state == .Done {
		right = tcat(right, "  ·  ", r.message) if len(right) > 0 else r.message
	}
	// the version in the lower-right corner, as in loomer
	ver := tcat("vspice ", VSPICE_VERSION)
	vw := text_w(ver, fs(0.9)) + 20
	text_in(r, ver, th.muted, 2, fs(0.9), 10)
	line(r.x + r.w - vw, r.y + 4, r.x + r.w - vw, r.y + r.h - 4, th.border)
	rr := Rect{r.x, r.y, r.w - vw, r.h}
	rw := text_w(right, fs(0.9)) + 20
	text_in({r.x, r.y, rr.w - rw, r.h}, fit_text(msg, rr.w - rw - 20, fs(0.9)), col, 0, fs(0.9), 10)
	text_in(rr, right, th.muted, 2, fs(0.9), 10)
}

// Split the main area between the schematic and the waveforms.
draw_main :: proc(rect: Rect) {
	if t, ok := editor_shown(); ok {
		editor_draw(t, rect)
		return
	}
	d := doc()
	doc_block_refresh(d)
	c := doc_circuit(d) // whose waveforms are shown
	has_waves := waves_card_shown(c)
	popped := waves_popped_out(c)
	// cards on the window's colour, CARD_GAP apart: the parts on the left, the schematic and
	// its waveforms
	g := CARD_GAP * ui_scale
	r := Rect{rect.x + g, rect.y + g / 2, rect.w - 2 * g, rect.h - g * 1.5}
	if parts_sidebar(&r, d) do cut_left(&r, g)
	sr, wr := r, Rect{}
	div, hide_btn: Rect
	vert_layout := app.layout == .Waves_Left || app.layout == .Waves_Right
	// collapsed waveform pane: a thin card on its side that opens it again (as loomer's panes)
	if !has_waves && !popped && !app.show_waves && len(c.run.plots) > 0 {
		t := fs() + 10
		strip: Rect
		#partial switch app.layout {
		case .Waves_Bottom: strip = cut_bottom(&sr, t); cut_bottom(&sr, g)
		case .Waves_Left: strip = cut_left(&sr, t); cut_left(&sr, g)
		case .Waves_Right: strip = cut_right(&sr, t); cut_right(&sr, g)
		case: strip = cut_top(&sr, t); cut_top(&sr, g)
		}
		hv := hover(strip)
		card_panel(strip, th.hover if hv else th.panel)
		icon: Icon
		#partial switch app.layout {
		case .Waves_Bottom: icon = .Up
		case .Waves_Left: icon = .Right
		case .Waves_Right: icon = .Left
		case: icon = .Down
		}
		if vert_layout do draw_icon(icon, strip.x + strip.w / 2, strip.y + strip.h / 2, fs(0.7), th.muted)
		else {
			lw := text_w("Waveforms", fs(0.9))
			x := strip.x + (strip.w - lw - fs()) / 2
			draw_icon(icon, x + fs(0.35), strip.y + strip.h / 2, fs(0.7), th.muted)
			draw_text("Waveforms", x + fs(), strip.y + (strip.h - fs(0.9)) / 2, th.muted, fs(0.9))
		}
		if hv {
			ui.cursor = .POINTING_HAND
			tooltip(id_of("waves.strip"), "Show the waveforms")
			if ui.pressed[0] {
				ui.pressed[0] = false
				run_action("view/toggle-waves")
			}
		}
	}
	if has_waves {
		k := app.split
		#partial switch app.layout {
		// the gap between the two cards is the divider that is dragged
		case .Waves_Bottom:
			h := r.h * k
			sr = {r.x, r.y, r.w, r.h - h - g}
			div = {r.x, sr.y + sr.h, r.w, g}
			wr = {r.x, div.y + g, r.w, h}
		case .Waves_Left:
			w := r.w * k
			wr = {r.x, r.y, w, r.h}
			div = {r.x + w, r.y, g, r.h}
			sr = {div.x + g, r.y, r.w - w - g, r.h}
		case .Waves_Right:
			w := r.w * k
			sr = {r.x, r.y, r.w - w - g, r.h}
			div = {sr.x + sr.w, r.y, g, r.h}
			wr = {div.x + g, r.y, w, r.h}
		case:
			h := r.h * k
			wr = {r.x, r.y, r.w, h}
			div = {r.x, r.y + h, r.w, g}
			sr = {r.x, div.y + g, r.w, r.h - h - g}
		}
		vertical := vert_layout
		// the button that hides the waveforms, in the middle of the divider (drawn last, over the cards)
		bs := fs() + 4
		hide_btn = Rect{div.x + div.w / 2 - bs / 2, div.y + div.h / 2 - bs / 2, bs, bs}
		if vertical {hide_btn.h = bs * 1.6; hide_btn.y = div.y + div.h / 2 - hide_btn.h / 2}
		else {hide_btn.w = bs * 1.6; hide_btn.x = div.x + div.w / 2 - hide_btn.w / 2}
		if !hover(hide_btn) && hover({div.x - 2, div.y - 2, div.w + 4, div.h + 4}) {
			ui.cursor = .RESIZE_EW if vertical else .RESIZE_NS
			if ui.pressed[0] do app.split_drag = true
		}
		if app.split_drag {
			ui.cursor = .RESIZE_EW if vertical else .RESIZE_NS
			#partial switch app.layout {
			case .Waves_Bottom: app.split = (r.y + r.h - ui.mouse.y) / r.h
			case .Waves_Left: app.split = (ui.mouse.x - r.x) / r.w
			case .Waves_Right: app.split = (r.x + r.w - ui.mouse.x) / r.w
			case: app.split = (ui.mouse.y - r.y) / r.h
			}
			app.split = clampf32(app.split, 0.12, 0.88)
			if !ui.down[0] do app.split_drag = false
		}
	}
	// the cards: their headers cut off, the bodies inside the border
	sch_card, wave_card := sr, wr
	card_panel(sch_card)
	// its header: the badge, then the schematics' tabs (no title: the tabs name them)
	sch_head := card_header(&sr, .Resistor, th.s_value, "", "")
	sr = {sr.x + 1, sr.y, sr.w - 2, sr.h - 1}
	block_bar := cut_top(&sr, fs() + 14) if c != d else Rect{}
	wave_head: Rect
	if has_waves {
		card_panel(wave_card)
		wave_head = card_header(&wr, .Wave, th.accent, "Waveforms", waves_subtitle(c))
		wr = {wr.x + 1, wr.y, wr.w - 2, wr.h - 1}
		// the analysis choice and the buttons: a row in the header
		rh := min(wave_head.h, S.w_font_size * ui_scale + 12)
		wave_head = {wave_head.x, wave_head.y + (wave_head.h - rh) / 2, wave_head.w, rh}
	}
	app.sch_rect = sr
	app.wave_rect = wr
	if !app.split_drag && !ui.modal {
		if has_waves && r_contains(wr, ui.mouse) do app.hover_ctx = .Waves
		else if r_contains(sr, ui.mouse) do app.hover_ctx = .Schematic
	}
	draw_schematic(d, sr)
	card_corners(sch_card)
	if c != d do draw_block_bar(d, block_bar)
	id := c.id // (it is freed when its tab's × closes it)
	{
		fh := min(sch_head.h, fs() + 10)
		fr := cut_right(&sch_head, text_w("Fit") + 22 * ui_scale)
		fr = {fr.x, fr.y + (fr.h - fh) / 2, fr.w, fh}
		if tool_button("sch.fit", fr, "Fit", true, false, with_keys("Fit the schematic in its card", "view/fit")) {
			run_action("view/fit")
		}
		// its parts and simulator, then the tabs in what is left
		info := schematic_subtitle(d)
		iw := min(text_w(info, fs(0.85)) + 16 * ui_scale, sch_head.w * 0.35)
		text_in(
			cut_right(&sch_head, iw), fit_text(info, iw - 16 * ui_scale, fs(0.85)), th.muted, 2, fs(0.85), 8 * ui_scale,
		)
		// (draw_tabs starts CARD_GAP in: the first tab close to the badge; a tab is 3 px
		// shorter than its strip)
		tabs := Rect{
			sch_head.x - (CARD_GAP - 2) * ui_scale, sch_head.y - 2 * ui_scale, sch_head.w, sch_head.h + 3 * ui_scale,
		}
		push_clip(tabs)
		draw_tabs(tabs, false)
		pop_clip()
	}
	// (a tab's × may have just closed it: its waveforms are not drawn)
	if doc_index(id) < 0 do return
	if has_waves {
		draw_waves(c, wr, wave_head)
		card_corners(wave_card)
		// the button that hides them, over the divider: its arrow points the way they fold
		glyph: Icon
		#partial switch app.layout {
		case .Waves_Bottom: glyph = .Down
		case .Waves_Left: glyph = .Left
		case .Waves_Right: glyph = .Right
		case: glyph = .Up
		}
		fill_round(hide_btn, th.bar)
		stroke_round(hide_btn, th.border)
		if tool_button(
			"waves.collapse", hide_btn, "", true, false, with_keys("Hide the waveforms", "view/toggle-waves"), {},
			glyph,
		) {
			run_action("view/toggle-waves")
		}
	}
}

// What the schematic card's header says of it (beside its tabs): its parts, its simulator.
schematic_subtitle :: proc(d: ^Doc) -> string {
	n := len(d.sch.comps)
	sim := doc_sim(d)
	return fmt.tprintf("%d part%s%s", n, "" if n == 1 else "s", tcat(" · ", sim.name) if sim != nil else "")
}

// The waveforms' card in the main window: shown (View › Waveforms), unless settings.edn shows it
// only after a run and there is nothing to show yet, or they are in their own window. (Tabs
// made before a run, Waveforms › New waveform tab: shown, to probe into after it.)
waves_card_shown :: proc(d: ^Doc) -> bool {
	if !app.show_waves || S.show_waves == .Never || waves_window_up(d) do return false
	if S.show_waves == .After_Run && len(d.run.plots) == 0 && len(d.wave.panes) <= 1 &&
			wave_trace_count(&d.wave) == 0 && len(d.wave_tabs) == 0 {
		return false
	}
	return true
}

// The line under the waveform card's title: the run's state, what is plotted.
waves_subtitle :: proc(d: ^Doc) -> string {
	switch d.run.state {
	case .Running: return "simulating …"
	case .Failed:
		// (run_stop's: by hand, its timeout)
		return "stopped" if strings.has_prefix(d.run.message, "stopped") else "the run failed"
	case .Done:
		n := wave_trace_count(&d.wave)
		return fmt.tprintf("%d trace%s · %s", n, "" if n == 1 else "s", d.run.sim_name)
	case .Idle:
	}
	return "no results yet"
}

// The scale when settings.edn has :scale :auto: VSPICE_SCALE (1.5 or 150%), else from the monitor.
default_ui_scale :: proc() -> f32 {
	if env := os.get_env("VSPICE_SCALE", context.temp_allocator); len(env) > 0 {
		t := strings.trim_suffix(env, "%")
		if v, ok := strconv.parse_f64(t); ok && v > 0 {
			return clamp(f32(v / 100 if strings.has_suffix(env, "%") else v), 0.5, 4)
		}
	}
	return auto_ui_scale()
}

auto_ui_scale :: proc() -> f32 {
	when ODIN_OS == .Darwin do return 1 // macOS scales the window itself
	m := rl.GetCurrentMonitor()
	h := f32(rl.GetMonitorHeight(m))
	w := f32(rl.GetMonitorWidth(m))
	s := h / 1080
	if mm := f32(rl.GetMonitorPhysicalWidth(m)); mm > 50 && w > 0 do s = max(s, w / (mm / 25.4) / 112)
	if d := main_window_scale(); d > 1 do s = max(s, d)
	return clamp(math.round(s * 4) / 4, 1, 4)
}

// ---------------------------------------------------------------------------

// The windows, once load_settings has run (the symbols and models are read here).
gui_main :: proc(files: []string) {
	app_settings_changed_hook = app_on_settings_changed
	flags: rl.ConfigFlags = {.WINDOW_RESIZABLE}
	// macOS: a Retina framebuffer. Elsewhere raylib's HighDPI mode draws in logical pixels and
	// stretches the frame by the screen's scale (Windows at 125 %: blurry text, and the UI
	// scaled twice, as ui_scale holds that scale too): drawn 1:1 in screen pixels instead,
	// as the pop-out windows are (GLFW makes the process DPI-aware on Windows)
	when ODIN_OS == .Darwin do flags += {.WINDOW_HIGHDPI}
	if S.antialias do flags += {.MSAA_4X_HINT}
	if S.vsync do flags += {.VSYNC_HINT}
	// Windows: shown once the title bar has the theme's colours (below), never white first
	// a waveform viewer: everywhere, shown once placed and drawn (viewer_show_when_ready)
	when ODIN_OS == .Windows do flags += {.WINDOW_HIDDEN}
	else do if viewer.on do flags += {.WINDOW_HIDDEN}
	rl.SetConfigFlags(flags)
	log.infof(
		"vspice %s starting (%s/%s, log level %s%s)", VSPICE_VERSION, ODIN_OS, ODIN_ARCH, level_name(log_level()),
		tcat(", log file ", log_file_path()) if len(log_file_path()) > 0 else "",
	)
	rl.SetTraceLogLevel(.INFO) // its INFO lines go to the log at DEBUG (GPU details for the diagnostics)
	w, h := i32(1400), i32(900)
	sized := false // a size saved or asked for (else the default, grown to the screen's scale)
	// (a waveform viewer has a size of its own: window_place)
	if wv, ok := pref_value("window"); ok && !viewer.on && edn_is_coll(wv) && len(wv.items) == 2 {
		w, h = i32(edn_num(wv.items[0])), i32(edn_num(wv.items[1]))
		sized = true
	}
	if env := os.get_env("VSPICE_WINDOW", context.temp_allocator); len(env) > 0 {
		parts := strings.split(env, "x", context.temp_allocator)
		if len(parts) == 2 {
			a, _ := strconv.parse_int(parts[0])
			b, _ := strconv.parse_int(parts[1])
			if a > 200 && b > 200 {
				w, h = i32(a), i32(b)
				sized = true
			}
		}
	}
	libraries := load_libraries_start()
	rl.InitWindow(max(w, 640), max(h, 400), "Vspice waves" if viewer.on else "Vspice")
	startup_step("window")
	load_libraries_wait(libraries)
	if !rl.IsWindowReady() {
		// (every raylib call after this needs the window)
		log.error("cannot open a window: no display, or no OpenGL (the commands of vspice --help work without)")
		log_shutdown()
		os.exit(1)
	}
	rl.SetExitKey(.KEY_NULL)
	rl.SetWindowMinSize(400 if viewer.on else 640, 250 if viewer.on else 400)
	popouts_init()
	when ODIN_OS != .Darwin {
		// the window is in screen pixels: the default size as large on a scaled screen as at 100 %
		if sc := main_window_scale(); !sized && sc > 1 do rl.SetWindowSize(i32(f32(w) * sc), i32(f32(h) * sc))
	}
	// the waveform viewer: where its window was last, else beside the schematic's
	if viewer.on {
		window_place(
			main_window(), "wave-window", i32(1100 * default_ui_scale()), i32(700 * default_ui_scale()), viewer.beside,
		)
	}
	rl.SetTargetFPS(i32(S.fps))
	// the test hooks count frames: no sleeping then
	idle_init(
		len(os.get_env("VSPICE_SCREENSHOT", context.temp_allocator)) == 0 &&
		len(os.get_env("VSPICE_ACTIONS", context.temp_allocator)) == 0,
	)
	if !viewer.on && pref_bool("maximized") do rl.MaximizeWindow()
	when ODIN_OS == .Windows {
		titlebar_apply_all()
		// one frame in the theme's background, then show it: no white window either
		rl.BeginDrawing()
		rl.ClearBackground(rlc(th.bg))
		rl.EndDrawing()
		if !viewer.on do rl.ClearWindowState({.WINDOW_HIDDEN})
	}
	ui_scale = S.scale if S.scale > 0 else default_ui_scale()
	ui.submenu_fn = menu_submenu
	fonts_init()
	app.show_waves = pref_bool("show-waves", true)
	// a copy: the prefs and settings strings are freed when they change
	// the last layout used, unless settings.edn names another than the default
	app.layout, _ = enum_from_name(LAYOUT_NAMES, pref_get("layout", LAYOUT_NAMES[S.layout]))
	if S.layout != .Waves_Top do app.layout = S.layout
	app.split = f32(pref_f64("split", f64(S.split)))
	opened := false
	if viewer.on {
		app.show_waves = true
		for f in files do if viewer_open_file(f) do opened = true
		if viewer.linked && S.w_popout_fullscreen do rl.ToggleBorderlessWindowed()
	} else {
		for f in files {
			if open_file(f) do opened = true
		}
		if !opened && S.reopen_files do for f in pref_list("open-files") do if file_exists(f) do open_file(f)
	}
	if len(app.docs) == 0 {
		doc_new()
		// only a datasheet sheet opened: its editor stays in front
		if len(editors) > 0 do editor_tab_show(editors[len(editors) - 1])
	}
	app.cur = len(app.docs) - 1 if opened else 0
	if len(config_errors) > 0 || len(shortcut_errors) > 0 do app_on_settings_changed()
	// the first start of a new version: settings, actions, themes the files lack or no longer need
	if !viewer.on do config_update_check()
	startup_step("fonts, layout")
	log.infof(
		"GUI ready: %dx%d window, UI scale %.0f%%, theme %s, %d schematic(s)", rl.GetScreenWidth(),
		rl.GetScreenHeight(), ui_scale * 100, th.name, len(app.docs),
	)
	shot := os.get_env("VSPICE_SCREENSHOT", context.allocator)
	frames := 0
	test_actions := os.get_env("VSPICE_ACTIONS", context.allocator)
	raw_background = true // the window keeps drawing while a big raw file is read
	for !app.quit {
		if rl.WindowShouldClose() && !app.quitting {
			// a schematic's waveform window closed: its waveforms go back into its window
			if viewer.linked do viewer_dock()
			else do request_quit()
		}
		if app.quit do break
		// a raw file's vectors that were not read (more than the free memory) or that took more
		// than half of it: said in the frame after (raw.odin)
		if notes := raw_notes_take(); len(notes) > 0 {
			message("Memory", strings.join(notes, "\n\n", context.temp_allocator))
			idle_redraw_at(0)
		}
		// a big raw file read in the background: its progress shown, its end seen
		if raw_busy() do idle_redraw_at(rl.GetTime() + 0.1)
		idle_wait() // sleeps while nothing happens; checks the config files
		frame_start := time.tick_now()
		raw_results_poll()
		if viewer.on {
			viewer_poll()
			if !viewer.shown && viewer.opened do startup_step("schematic and results read")
			// hidden till the schematic's waveforms have come: nothing drawn, its pipe read
			if viewer.linked && !viewer.opened && !app.quit {
				free_all(context.temp_allocator)
				continue
			}
		} else {
			wave_links_poll()
			// files dropped on the window: schematics opened, models imported, results in the
			// waveform viewer
			if rl.IsFileDropped() {
				files := rl.LoadDroppedFiles()
				paths := make([dynamic]string, context.temp_allocator)
				for i in 0 ..< int(files.count) {
					append(&paths, strings.clone(string(files.paths[i]), context.temp_allocator))
				}
				rl.UnloadDroppedFiles(files)
				open_dropped(paths[:])
			}
		}
		for d in app.docs {
			if run_poll(&d.run) do on_run_done(d)
			// the results written so far, drawn as they come
			if appeared, changed := run_live(&d.run); appeared && !d.run.live_shown {
				d.run.live_shown = true
				log.debugf("%s: results shown while it runs", doc_title(d))
				wave_tabs_new_run(d)
				waves_show_run(d)
			} else if appeared || changed {
				d.wave.dirty = true
				if !appeared do d.wave.grown = true // its plots only have more points
			}
			if d.run.state == .Running do idle_redraw_at(rl.GetTime() + 0.1) // the elapsed time
		}
		fonts_refresh()
		ui_begin_frame()
		handle_keys()
		rl.BeginDrawing()
		rl.ClearBackground(rlc(th.bg))
		sw, sh := screen_w(), screen_h()
		full := Rect{0, 0, sw, sh}
		mb := cut_top(&full, fs() + 12)
		if S.toolbar && !viewer.on do draw_toolbar(cut_top(&full, fs() + 18 + CARD_GAP * ui_scale))
		// the waveform viewer: a tab per results file (a schematic's: its waveforms only)
		// (the main window's schematic tabs are in the schematic's card, draw_main; here while
		// an editor tab is shown instead, to get back)
		show_tabs := (!viewer.linked || len(app.docs) > 1) && (viewer.on || editor_tab_shown())
		tabs_r := cut_top(&full, fs() + 14) if show_tabs else Rect{}
		sb := Rect{}
		if S.statusbar do sb = cut_bottom(&full, fs() + 10)
		if viewer.on do draw_viewer(full)
		else do draw_main(full)
		if show_tabs do draw_tabs(tabs_r)
		if S.statusbar do draw_statusbar(sb)
		draw_menubar(mb)
		draw_dialog()
		draw_syntax_hint()
		draw_popup()
		draw_tooltip()
		ui_end_frame()
		rl.EndDrawing()
		// a frame that keeps the window from answering (a click in it can be lost): in the debug log
		if ms := time.duration_milliseconds(time.tick_since(frame_start)); ms > 100 {
			log.debugf("frame took %.0f ms", ms)
		}
		if viewer.on {
			if !viewer.shown do startup_step("first frame")
			viewer_show_when_ready()
		}
		popouts_frame()
		free_all(context.temp_allocator)
		frames += 1
		// test hook: VSPICE_ACTIONS="sim/run;trace:V(out);trace:I(R1)" runs once at start
		if frames == 3 && len(test_actions) > 0 {
			for a in strings.split(test_actions, ";", context.temp_allocator) {
				// after a click or typing, an action waits its turn (file/save after an edit)
				is_event := strings.has_prefix(a, "click:") || strings.has_prefix(a, "dblclick:") ||
					strings.has_prefix(a, "rclick:") || strings.has_prefix(a, "drag:") ||
					strings.has_prefix(a, "type:") || strings.has_prefix(a, "key:") || strings.has_prefix(a, "wait:")
				if !is_event && len(test_events) > 0 {
					append(&test_events, Test_Event{kind = .Action, text = strings.clone(a)})
					continue
				}
				test_action(a)
			}
		}
		busy := false
		for d in app.docs do if d.run.state == .Running do busy = true
		if raw_busy() do busy = true // the screenshot when the results are read
		if viewer.waiting || (viewer.linked && !viewer.opened) do busy = true // a schematic's results to come
		if wave_links_acting() do busy = true // actions run in a waveform window
		if busy && frames > 20 do frames = 20
		if test_ev_frame == -1 && frames == 22 do test_ev_frame = 0
		if test_events_pending() && frames > 25 do frames = 25 // the screenshot after the last event
		if len(shot) > 0 && frames == 29 do for p in popouts {
			p.shot = strings.concatenate({strings.trim_suffix(shot, ".png"), "-parts.png"})
		}
		if len(shot) > 0 && frames == 30 {
			img := rl.LoadImageFromScreen()
			rl.ExportImage(img, cstr(shot))
			rl.UnloadImage(img)
			app.quit = true
		}
	}
	for d in app.docs do run_stop(&d.run) // no simulator goes on without its schematic
	import_many_quit() // the symbols of the files an import of many has copied so far
	popouts_shutdown() // remembers the parts window's place
	wave_links_shutdown() // the waveform windows of the schematics
	if viewer.on do viewer_out_flush() // a viewer: its last messages to its schematic
	// request_quit saved the session before closing the tabs; only the popout places are new
	if app.quitting do prefs_save()
	else do save_session()
	rl.CloseWindow()
}

// Imports a SPICE model file (File › Import SPICE model…): copies it into the models folder,
// makes symbols for its subcircuits and starts placing the first one, or – when the import
// was started from a part's editor – makes the part use the imported model.
import_model :: proc(d: ^Doc, path: string) {
	text, tok := read_text(path, context.temp_allocator)
	if tok && is_circuit_netlist(text) {
		// a whole circuit (elements, not only .model / .subckt): open it as a schematic
		app.import_for = -1
		if open_file(path) {
			status(tcat("opened the netlist ", base_name(path), " as a schematic – Save writes it as .edn"))
		}
		return
	}
	// encrypted libraries and other binary files: refused, before a repair report of
	// their bytes
	if tok {
		if why := unreadable_library(text); len(why) > 0 {
			message("Import SPICE model", tcat(base_name(path), why))
			return
		}
	}
	// faults: the user decides (draw_import_repair), then import_model_apply
	if tok {
		_, rep := model_repair(text, import_dest(path))
		if len(rep.fixes) + len(rep.checks) > 0 {
			set_str(&app.import_path, path)
			app.import_fixes, app.import_checks = len(rep.fixes), len(rep.checks)
			set_str(&app.dlg.title, tcat("Problems in ", base_name(path)))
			set_str(&app.dlg.text, repair_report_text(&rep))
			dialog_open(.Import_Repair)
			return
		}
	}
	import_model_apply(d, path, false)
}

// A dropped file is a model to import (not a file to open): a Verilog-A or Lua file, or a
// SPICE file of models that is not a circuit (.cir, .sp … are either). A .txt is a table
// of results unless it defines models.
@(private = "file")
dropped_model :: proc(path: string) -> bool {
	if device_kind_of_file(path) != nil do return true
	ext := file_ext_lower(path)
	model := false
	for x in MODEL_EXTS do if ext == x do model = true
	if !model do return false
	text, ok := read_text(path, context.temp_allocator)
	if !ok || len(unreadable_library(text)) > 0 do return true // the import says why not
	text = cr_only_lines(text)
	if is_circuit_netlist(text) do return false
	if results_file(path) do return defines_models(spice_lines(text))
	return true
}

// Files dropped on the window: schematics, netlists and results opened as File › Open opens
// them; models imported as File › Import does: one file with its repair dialog, several as
// Import multiple SPICE models.
open_dropped :: proc(paths: []string) {
	models := make([dynamic]string, context.temp_allocator)
	for p in paths {
		if dropped_model(p) do append(&models, p)
		else do open_file(p)
	}
	app.import_for = -1
	switch len(models) {
	case 0:
	case 1: if d := doc(); d != nil do import_model(d, models[0])
	case: import_many_start(models[:])
	}
}

// The libraries and symbols read again after a file of them changed (an import, a Lua block
// saved), and what depends on them.
library_reload :: proc() {
	models_load()
	clear(&config_errors)
	symbols_load()
	app_settings_changed()
}

// The import, the copy repaired or not: of a file whose parts are not certain the user says first
// which they are.
import_model_apply :: proc(d: ^Doc, path: string, repair: bool) {
	if f, ok := import_preview(path, repair); ok && f.state != .Clear {
		parts_pick_import(&f, path, repair)
		return
	}
	import_model_finish(d, path, repair)
}

import_model_finish :: proc(d: ^Doc, path: string, repair: bool) {
	res, ok := import_model_file(path, repair)
	if !ok {
		message("Import SPICE model", res.message)
		return
	}
	library_reload()
	if len(res.module) > 0 {
		users, bad := lua_module_users(base_name(res.file))
		msg := fmt.tprintf(
			"imported the Lua module %s → %s: blocks require it as \"%s\"", base_name(path), res.file, res.module,
		)
		if len(users) > 0 do msg = tcat(msg, "; checked again: ", strings.join(users, ", ", context.temp_allocator))
		if len(bad) > 0 do msg = tcat(msg, "; ", bad)
		status(msg, len(bad) > 0)
		return
	}
	names := make([dynamic]string, context.temp_allocator)
	append(&names, ..res.symbols[:])
	append(&names, ..res.models[:])
	summary := fmt.tprintf("%s → %s", base_name(path), res.file)
	if res.repaired > 0 do summary = fmt.tprintf("%s, %d fault(s) repaired", summary, res.repaired)
	if c := import_clashes_text(&res); len(c) > 0 do summary = tcat(summary, "; ", c)
	// started from a part's editor: that part gets the model
	if ci := app.import_for; ci >= 0 && ci < len(d.sch.comps) {
		app.import_for = -1
		c := &d.sch.comps[ci]
		sym := symbol_find(c.sym)
		if sym != nil {
			fits := models_for_symbol(sym, sch_models(&d.sch, doc_sim(d), dir_of(d.path)))
			for n in names do for f in fits do if strings.equal_fold(n, f) {
				doc_push_undo(d)
				set_str(&c.value, f)
				set_str(&c.lib, base_name(res.file)) // that file's model, whatever else has the name
				// the imported file replaces the schematic's copies of the same names
				replaced := drop_embedded(&d.sch, res.file)
				dialog_part(d, ci)
				note := fmt.tprintf("; it replaces %d model(s) saved in the schematic", replaced) if replaced > 0 else
					""
				status(tcat(c.ref, " uses ", f, " (", summary, ")", note))
				return
			}
		}
		message("Import SPICE model", fmt.tprintf(
			"Imported %s, but none of it (%s) fits %s.\nIt is in the part picker, on the Imported tab.", summary,
			strings.join(names[:], ", ", context.temp_allocator), c.ref,
		))
		return
	}
	app.import_for = -1
	if len(res.symbols) > 0 {
		if sym := symbol_find(res.symbols[0]); sym != nil {
			place_symbol(d, sym)
			k := device_kind_of_file(res.file)
			tab := tcat(parts_tab_name(k.tab) if k != nil else "Imported", " tab")
			more := fmt.tprintf(
				" (+%d more in the part picker, %s)", len(res.symbols) - 1, tab,
			) if len(res.symbols) > 1 else ""
			status(tcat("imported ", summary, ": placing ", sym.name, more, " – click to place, Esc to stop"))
			return
		}
	}
	if len(names) == 0 {
		message("Import SPICE model", fmt.tprintf(
			"Imported %s.\nNothing in it is offered as a part. File › Import › Parts of model files… changes that.",
			summary,
		))
		return
	}
	message("Import SPICE model", fmt.tprintf(
		"Imported %s.\nModels: %s\n\nThey are now offered in the model list of the matching parts (double-click a " +
		"diode or transistor).",
		summary, strings.join(res.models[:], ", ", context.temp_allocator),
	))
}

// A test hook of VSPICE_ACTIONS (or a menu action by its name).
test_action :: proc(a: string) {
	switch {
	case strings.has_prefix(a, "trace:"): doc_add_trace(doc(), a[6:], false)
	case strings.has_prefix(a, "pane:"): doc_add_trace(doc(), a[5:], true)
	case strings.has_prefix(a, "fft:"):
		wave_add_fft(&doc_circuit(doc()).wave, a[4:])
		if l := wave_link_of(doc_circuit(doc()).id); l != nil do link_send(l.to, "fft", a[4:])
	case strings.has_prefix(a, "import:"): // File › Import SPICE model… of a file
		import_model(doc(), a[7:])
	case strings.has_prefix(a, "edit:"): // open the editor of a part by name
		for c, i in doc().sch.comps do if c.ref == a[5:] do dialog_part(doc(), i)
	case strings.has_prefix(a, "choose:"): // the model table of a part, as its editor's Choose model… opens it
		for c, i in doc().sch.comps do if c.ref == a[7:] {
			dialog_part(doc(), i)
			if sym := symbol_find(c.sym); sym != nil do model_table_open_part(sym, c.ref, c.value, c.lib)
		}
	case strings.has_prefix(a, "scroll:"): // scroll:parts.grid:600: a list scrolled down by so many pixels
		if k := strings.last_index_byte(a, ':'); k > 7 {
			px, _ := parse_eng(a[k + 1:])
			ui.scroll[id_of(a[7:k])] = f32(px)
		}
	case strings.has_prefix(a, "models:"): // models:Diodes/Zener: a kind's tile of the built-in tab clicked
		fk := strings.split_n(a[7:], "/", 2, context.temp_allocator)
		if len(fk) == 2 do model_table_open_place(fk[0], fk[1], "", true)
	case strings.has_prefix(a, "click:"), strings.has_prefix(a, "dblclick:"), strings.has_prefix(a, "rclick:"),
		strings.has_prefix(a, "drag:"):
		// a click, double- or right-click at x,y (fractions of the window), or a drag from x,y to
		// x2,y2, after the run
		kind := Test_Event_Kind.Click
		if strings.has_prefix(a, "dblclick:") do kind = .Double
		if strings.has_prefix(a, "rclick:") do kind = .Right
		if strings.has_prefix(a, "drag:") do kind = .Drag
		xy := strings.split(a[strings.index_byte(a, ':') + 1:], ",", context.temp_allocator)
		if len(xy) == (4 if kind == .Drag else 2) {
			v: [4]f32
			for x, i in xy {
				n, _ := parse_eng(x)
				v[i] = f32(n)
			}
			append(&test_events, Test_Event{kind = kind, pos = v.xy, to = v.zw})
			if test_ev_frame == -2 do test_ev_frame = -1 // (not while playing: it would wait for frame 22 again)
		}
	case strings.has_prefix(a, "type:"): // type:1N4742: typed into the focused field, in turn with the clicks
		append(&test_events, Test_Event{kind = .Type, text = strings.clone(a[5:])})
		if test_ev_frame == -2 do test_ev_frame = -1
	// key:enter, key:. (any key name a shortcut uses): pressed, in turn with the clicks
	case strings.has_prefix(a, "key:"):
		ch, ok := parse_chord(a[4:]) // any key name a shortcut can use
		k := ch.key
		if ok && !ch.ctrl && !ch.shift && !ch.alt {
			append(&test_events, Test_Event{kind = .Key, key = k})
			if test_ev_frame == -2 do test_ev_frame = -1
		} else do log.warnf("VSPICE_ACTIONS: unknown key %s", a[4:])
	case strings.has_prefix(a, "wait:"): // wait:1.5: the next events after that many seconds
		secs, _ := strconv.parse_f64(a[5:])
		append(&test_events, Test_Event{kind = .Wait, pos = {f32(secs), 0}})
		if test_ev_frame == -2 do test_ev_frame = -1
	case strings.has_prefix(a, "menu:"): // menu:View/Theme/Dark: picks a menu item as a click does
		test_menu_pick(a[5:])
	case a == "wave-state": // the waveforms as handed over to their other window, into the log
		log.infof("wave state: %s", doc_waves_save(doc_circuit(doc()), handover = true))
	case strings.has_prefix(a, "in-waves:"): // run inside the waveform window (its process)
		for l in wave_links {
			l.acting += 1
			link_send(l.to, "action", a[9:])
		}
	case strings.has_prefix(a, "in-parts:"): // run inside the parts window (in-parts:models:Diodes/Zener)
		for p in popouts do if p.kind == .Parts do p.test_action = strings.clone(a[9:])
	case: run_action(a)
	}
}

