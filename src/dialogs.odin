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
import "core:time"
import rl "vendor:raylib"

// Modal dialogs: files, part properties, labels, directives, the simulation command …

Dialog_State :: struct {
	kind:        Dialog_Kind,
	title:       string,
	text:        string, // message / viewer text, a comment's or directive's, the axes' error
	first_frame: bool,
	// each dialog's own
	files:       File_Dialog,
	sheet_pick:  Datasheet_Pick,
	part:        Part_Edit,
	label:       Label_Edit,
	note:        Text_Edit,
	sim:         Sim_Command_Edit,
	programs:    Programs_Edit,
	trace:       Trace_Edit,
	axes:        Axes_Edit,
	pdf:         Pdf_Edit,
	question:    Question,
	keys_search: string, // the shortcuts' search
}

// The file browser, and what is done with the file it gives.
File_Dialog :: struct {
	dir:         string,
	name:        string,
	// several files picked (Import_Models): their names in multi_dir
	multi:       map[string]bool,
	multi_dir:   string,
	multi_last:  int, // the file clicked last (shift-click picks the files between)
	native:      bool, // the system's file dialog is open (file_picker.odin), not the built-in browser
	close_saved: int, // Save as: the tab (Doc.id) to close once it is written
	replace:     string, // the file the user said may be written over
}

// The datasheet picker: the dialog it goes back to, and the folder it starts in.
Datasheet_Pick :: struct {
	back:  Dialog_Kind,
	start: string,
}

// The part editor.
Part_Edit :: struct {
	idx:           int, // the part (Schematic.comps)
	ref, value:    string,
	// the library of the value's model (Comp.lib) while the value names lib_name: another name
	// typed is the one that name finds (dlg_lib)
	lib, lib_name: string,
	show_params:   bool, // the part's parameters written on the schematic
	phase_on:      bool, // the part's phase option (its symbol's :phase)
	attr_keys:     [dynamic]string,
	attr_vals:     [dynamic]string,
	pinmap:        string,
	datasheet:     string, // the part's own
	src:           Source_Edit,
	ni_vals:       [NONIDEAL_MAX]string, // the part's non-ideal values (nonideal_params)
	// the parameters of the subcircuit the value names (its .subckt line's), as the part has
	// them: its own value, else the subcircuit's default
	sp_model:      string,
	sp_keys:       [dynamic]string,
	sp_defs:       [dynamic]string,
	sp_vals:       [dynamic]string,
	sp_tips:       [dynamic]string, // what each is (a Verilog-A module's desc and units)
}

// A source's value, in fields.
Source_Edit :: struct {
	kind: int, // SRC_KINDS
	args: [8]string,
	dc:   string,
	ac:   string,
}

Label_Edit :: struct {
	idx:       int, // the label (Schematic.flags), -1: a new one
	name:      string,
	port:      int, // Port_Kind
	at:        P,
	place_now: bool, // a new one goes to at; else it is placed with the mouse
}

Text_Edit :: struct {
	idx:       int, // the text (Schematic.texts), -1: a new one
	directive: bool,
}

Sim_Command_Edit :: struct {
	tab: int, // ANALYSES
	f:   [12]string, // its fields (8 … 11: the .fra's amp=, settle=, cycles= and other words)
}

// The programs of the simulators, editable.
Programs_Edit :: struct {
	idx: int, // the simulator whose Browse… is open
	f:   [12]string,
}

Trace_Edit :: struct {
	pane, trace: int, // trace -1: a new one
	expr:        string,
}

Axes_Edit :: struct {
	pane:               int,
	f:                  [6]string, // from, to and tick spacing of x, then y
	logx, logy, logx0: bool, // logx0: x's as the dialog was opened
}

Pdf_Edit :: struct {
	options: Pdf_Options, // what goes into the PDF
	path:    string, // and where (Export_Pdf: the picker of Browse…)
}

// A question (confirm): its buttons and what they do.
Question :: struct {
	ok_label:     string,
	cancel_label: string,
	on_ok:        proc(),
	on_cancel:    proc(),
	by_click:     bool, // Enter does not press the OK button
}

// The schematic a dialog works on: the one shown, for its run and waveforms its circuit.
@(private = "file")
dialog_doc :: proc(k: Dialog_Kind) -> ^Doc {
	#partial switch k {
	case .Sim_Command, .Simulator_Pick, .Trace_Edit, .Axes, .Export_CSV, .Export_Netlist: return doc_circuit(doc())
	}
	return doc()
}

dialog_open :: proc(k: Dialog_Kind) {
	d := dialog_doc(k)
	dl := &app.dlg
	dl.kind = k
	dl.first_frame = true
	dl.files.native = false
	// The click that opened the dialog (a double-click on a part) is not a click in it: a button
	// under the mouse must not take it.
	ui.pressed[0] = false
	ui.active = 0
	// a dialog asked for in the parts window shows in the main one, but for the model table (a
	// group of models clicked there) and its datasheet picker: the main window may be behind the
	// parts window, or on another screen
	app.dlg_win = 0
	if p := cur_popout; p != nil && (k == .Model_Table || k == .Pick_Datasheet) do app.dlg_win = p.doc_id
	dl.files.close_saved = 0
	set_str(&dl.files.replace, "")
	switch k {
	case .Open, .Open_Results, .Save_As, .Export_Netlist, .Export_CSV, .Export_Pdf, .Import_Model, .Import_Veriloga,
		.Import_Lua, .Import_Models, .Import_Asc, .Import_Netlist, .Pick_Program, .Pick_Datasheet, .Datasheet_Picture,
		.Datasheet_Save_As:
		clear(&dl.files.multi)
		dl.files.multi_last = -1
		start := pref_get("last-dir", "")
		if len(d.path) > 0 do start = dir_name(d.path)
		if k == .Pick_Datasheet {
			// the folder of the datasheet now, else the last one a datasheet came from
			if last := pref_get("datasheet-dir", ""); len(last) > 0 && dir_exists(last) do start = last
			if dir_exists(dl.sheet_pick.start) do start = dl.sheet_pick.start
		}
		if k == .Datasheet_Picture {
			// the folder of the last picture, else the sheet's
			if len(dsed.path) > 0 do start = dir_name(dsed.path)
			if last := pref_get("datasheet-picture-dir", ""); len(last) > 0 && dir_exists(last) do start = last
		}
		if k == .Datasheet_Save_As && len(dsed.path) > 0 do start = dir_name(dsed.path)
		// the folder of the path in the Export PDF dialog (the results folder: there once run)
		if k == .Export_Pdf && dir_exists(dir_name(pdf_path_of(d, dl.pdf.path))) {
			start = dir_name(pdf_path_of(d, dl.pdf.path))
		}
		if k == .Pick_Program {
			// where the program is now, else the home folder
			start = home_dir()
			if i := dl.programs.idx; i >= 0 && i < len(S.simulators) && len(S.simulators[i].command) > 0 {
				if p, ok := find_program(S.simulators[i].command[0]); ok do start = dir_name(p)
			}
		}
		if len(start) == 0 || !dir_exists(start) do start = cwd()
		set_str(&dl.files.dir, start)
		nm := ""
		stem := stem_name(d.path) if len(d.path) > 0 else fmt.tprintf("untitled-%d", d.id)
		#partial switch k {
		case .Save_As: nm = tcat(stem, ".edn")
		case .Datasheet_Save_As: nm = tcat(dsed.sheet.name, ".datasheet.edn")
		case .Export_Netlist: nm = tcat(stem, ".cir")
		case .Export_CSV: nm = tcat(stem, ".csv")
		case .Export_Pdf: nm = base_name(pdf_path_of(d, dl.pdf.path))
		}
		set_str(&dl.files.name, nm)
		focus_field("dlg.name")
		// the system's file dialog, where there is one (:ui :file-picker)
		dl.files.native = file_dialog_system(k)
	case .Part_Picker:
		// the picker's own search (the last one, selected: typing replaces it)
		focus_field("parts.search")
	case .Label_Name:
		set_str(&dl.label.name, "")
		dl.label.idx = -1
		dl.label.place_now = false
		dl.label.port = 0
		focus_field("dlg.label")
	case .Sim_Command:
		sim_cmd_load(d)
	case .Simulator_Pick:
		// the program of each simulator, editable
		for i in 0 ..< len(dl.programs.f) do set_str(&dl.programs.f[i], "")
		for s, i in S.simulators do if i < len(dl.programs.f) && len(s.command) > 0 {
			set_str(&dl.programs.f[i], s.command[0])
		}
	case .Appearance:
		appearance_open()
	case .Pdf_Options:
		dl.pdf.options = pdf_options_load()
		set_str(&dl.pdf.path, d.pdf_path if len(d.pdf_path) > 0 else pdf_default_path(d))
	case .None, .Axes, .Part_Edit, .Text_Edit, .Text_View, .Shortcuts, .Confirm_Close, .Message, .About, .Diagnostics,
		.Trace_Edit, .Import_Repair, .Import_Many, .Model_Table, .Config_Update, .Confirm, .Parts_Pick, .Parts_Review:
	}
}

message :: proc(title, text: string) {
	set_str(&app.dlg.title, title)
	set_str(&app.dlg.text, text)
	dialog_open(.Message)
}

// A question: ok_label does on_ok, Cancel on_cancel (what they work on: kept by the caller).
// by_click: Enter is no answer (an Enter too many must not write over a file).
confirm :: proc(
	title, text, ok_label: string, on_ok: proc(), on_cancel: proc() = nil, by_click := false, cancel_label := "Cancel",
) {
	set_str(&app.dlg.title, title)
	set_str(&app.dlg.text, text)
	set_str(&app.dlg.question.ok_label, ok_label)
	set_str(&app.dlg.question.cancel_label, cancel_label)
	app.dlg.question.on_ok, app.dlg.question.on_cancel, app.dlg.question.by_click = on_ok, on_cancel, by_click
	dialog_open(.Confirm)
}

// Asks before a file that is there is written over: yes writes it, no goes back to where the
// file was chosen.
@(private = "file")
confirm_replace :: proc(path: string, yes, no: proc()) {
	confirm(
		"Replace the file?",
		tcat(
			base_name(path), " is already in ", dir_name(path),
			".\n\nReplacing it writes over what it holds. Click Replace to do so.",
		),
		"Replace", yes, no, by_click = true,
	)
}

@(private = "file")
draw_confirm :: proc() {
	dl := &app.dlg
	b := dialog_frame(520, 200)
	title(&b, dl.title)
	bot := cut_bottom(&b, fs() + 16)
	draw_wrapped(dl.text, b, th.fg)
	switch buttons(&bot, dl.question.ok_label, enter = !dl.question.by_click, cancel_label = dl.question.cancel_label) {
	case 1:
		dialog_close()
		if dl.question.on_ok != nil do dl.question.on_ok()
	case -1:
		dialog_close()
		if dl.question.on_cancel != nil do dl.question.on_cancel()
	}
}

// Shows a text in a window. lang: the code it is highlighted as; .None: a log. A netlist starts
// with its warnings (the first warns lines) and errors (the errs lines after them).
show_text :: proc(title, text: string, lang := Code_Lang.None, warns := 0, errs := 0) {
	log.infof("shown: %s", title)
	set_str(&app.dlg.title, title)
	set_str(&app.dlg.text, text)
	v := &text_view
	delete(v.states)
	delete(v.lines)
	delete(v.text)
	v.text = strings.clone(unix_lines(text))
	v.lines = strings.split(v.text, "\n")
	v.states = code_line_states(lang, v.lines)
	v.lang, v.warns, v.errs = lang, warns, errs
	dialog_open(.Text_View)
}

// The text the text window shows, cut into lines once: a frame draws those on the screen only.
@(private = "file")
text_view: struct {
	text:        string,
	lines:       []string, // of text
	states:      []Hl_State, // what each line starts in (code_line_states)
	lang:        Code_Lang,
	warns, errs: int,
}

show_netlist :: proc(d: ^Doc) {
	sim := doc_sim(d)
	if sim == nil do return
	nl := netlist_build(&d.sch, sim, len(d.path) > 0 ? base_name(d.path) : "untitled", editor_base(d.path))
	notes :: proc(head: string, list: []string) -> string {
		if len(list) == 0 do return ""
		return tcat("* ", head, ":\n* ", strings.join(list, "\n* ", context.temp_allocator), "\n\n")
	}
	warns, errs := notes("warnings", nl.warnings[:]), notes("ERRORS", nl.errors[:])
	show_text(
		tcat("Netlist for ", sim.name), tcat(warns, errs, nl.text), .Vacask if sim.dialect == .Vacask else .Spice,
		strings.count(warns, "\n"), strings.count(errs, "\n"),
	)
}

show_log :: proc(d: ^Doc) {
	if len(d.run.log_text) == 0 {
		message("Simulator log", "Nothing yet: run the simulation first (F5).")
		return
	}
	show_text(tcat(d.run.sim_name, " log"), d.run.log_text)
}

// The part editor's value's model is from lib (Comp.lib).
dlg_set_lib :: proc(value, lib: string) {
	set_str(&app.dlg.part.lib, lib)
	set_str(&app.dlg.part.lib_name, value_name(value))
}

// The library of the part editor's value's model: "" once another name is typed.
dlg_lib :: proc() -> string {
	dl := &app.dlg
	return dl.part.lib if value_name(dl.part.value) == dl.part.lib_name else ""
}

dialog_part :: proc(d: ^Doc, ci: int) {
	dl := &app.dlg
	c := &d.sch.comps[ci]
	dl.part.idx = ci
	set_str(&dl.part.ref, c.ref)
	set_str(&dl.part.value, c.value)
	dlg_set_lib(c.value, c.lib)
	dl.part.show_params = c.show_params
	dl.part.phase_on = comp_phase_on(c)
	for s in dl.part.attr_keys do delete(s)
	for s in dl.part.attr_vals do delete(s)
	clear(&dl.part.attr_keys)
	clear(&dl.part.attr_vals)
	set_str(&dl.part.pinmap, comp_attr(c, "pinmap"))
	set_str(&dl.part.datasheet, comp_attr(c, "datasheet"))
	sym := symbol_find(c.sym)
	params := nonideal_params(sym)
	for &v, i in dl.part.ni_vals do set_str(&v, comp_attr(c, params[i].key) if i < len(params) else "")
	attrs: for a in c.attrs {
		if a.key == "pinmap" || a.key == "datasheet" || a.key == "phase" do continue // their own fields
		for p in params do if p.key == a.key do continue attrs // the non-ideal section
		append(&dl.part.attr_keys, strings.clone(a.key))
		append(&dl.part.attr_vals, strings.clone(a.val))
	}
	is_src := sym != nil && sym.editor == .Source
	if is_src do source_parse(c.value)
	part_params_load(nil, "") // loaded by the dialog for the model the value names
	dialog_open(.Part_Edit)
	// a source has no value field: its value is made from the source editor's fields
	focus_field("dlg.src.dc" if is_src else "dlg.value")
}

dialog_label :: proc(d: ^Doc, fi: int) {
	dialog_open(.Label_Name)
	app.dlg.label.idx = fi
	set_str(&app.dlg.label.name, d.sch.flags[fi].name)
	app.dlg.label.port = int(d.sch.flags[fi].port)
}

dialog_text :: proc(d: ^Doc, ti: int, directive: bool) {
	dl := &app.dlg
	dl.note.idx = ti
	dl.note.directive = directive
	set_str(&dl.text, d.sch.texts[ti].text if ti >= 0 else "")
	dialog_open(.Text_Edit)
	focus_field("dlg.textarea")
}

dialog_trace :: proc(d: ^Doc, pane, trace: int) {
	dl := &app.dlg
	dl.trace.pane, dl.trace.trace = pane, trace
	e := ""
	if pane >= 0 && pane < len(d.wave.panes) && trace >= 0 && trace < len(d.wave.panes[pane].traces) {
		e = d.wave.panes[pane].traces[trace].expr
	}
	set_str(&dl.trace.expr, e)
	dialog_open(.Trace_Edit)
	focus_field("dlg.expr")
}

// ---------------------------------------------------------------------------
// Independent source editor

SRC_KINDS := [?]string{"DC", "PULSE", "SIN", "EXP", "PWL"}
@(private = "file")
PWL_FIELD := [?]Syntax_Arg{{"Points", "t1 v1 t2 v2 …"}}

// The fields of a source kind: its function's arguments (spice_hints.odin), PWL's pairs in one.
src_fields :: proc(kind: int) -> []Syntax_Arg {
	s := syntax_find(SRC_KINDS[kind], false)
	if s == nil do return nil
	if s.repeat > 0 do return PWL_FIELD[:]
	return s.args
}

source_parse :: proc(v: string) {
	dl := &app.dlg
	dl.part.src.kind = 0
	for &a in dl.part.src.args do set_str(&a, "")
	set_str(&dl.part.src.dc, "")
	set_str(&dl.part.src.ac, "")
	toks := source_tokens(v)
	i := 0
	for i < len(toks) {
		t := toks[i]
		u := upper(t)
		switch {
		case u == "DC" && i + 1 < len(toks):
			set_str(&dl.part.src.dc, toks[i + 1])
			i += 2
			continue
		case u == "AC" && i + 1 < len(toks):
			ac := toks[i + 1]
			if i + 2 < len(toks) && is_number_token(toks[i + 2]) {
				ac = tcat(ac, " ", toks[i + 2])
				i += 1
			}
			set_str(&dl.part.src.ac, ac)
			i += 2
			continue
		case strings.contains(t, "("):
			// its options after the brackets too ("PWL(0 0 1m 5) r=0")
			p := strings.index_byte(t, '(')
			args := make([dynamic]string, context.temp_allocator)
			append(&args, ..strings.fields(strings.trim_suffix(t[p + 1:], ")"), context.temp_allocator))
			for i + 1 < len(toks) && source_option(toks[i + 1]) {
				append(&args, toks[i + 1])
				i += 1
			}
			source_parse_func(t[:p], args[:])
		case source_kind(t) > 0:
			// a function without its brackets ("PWL 0 0 1m 5"): its arguments up to AC or DC
			j := i + 1
			for j < len(toks) && upper(toks[j]) != "AC" && upper(toks[j]) != "DC" do j += 1
			source_parse_func(t, toks[i + 1:j])
			i = j
			continue
		case:
			if len(dl.part.src.dc) == 0 do set_str(&dl.part.src.dc, t)
		}
		i += 1
	}
}

// The source kind of a function's name (SRC_KINDS; SINE is SIN), or -1.
@(private = "file")
source_kind :: proc(name: string) -> int {
	f := syntax_find(strings.trim_space(name), false)
	if f == nil do return -1
	for k, i in SRC_KINDS do if k == f.name do return i
	return -1
}

// Whether a word is a source function's option: R=0, TD=1m.
@(private = "file")
source_option :: proc(w: string) -> bool {return len(w) > 0 && is_ident_start(w[0]) && strings.contains_rune(w, '=')}

// The source editor's fields from a function and its arguments (PWL's in one, its options too).
@(private = "file")
source_parse_func :: proc(name: string, args: []string) {
	dl := &app.dlg
	kind := source_kind(name)
	if kind <= 0 do return
	dl.part.src.kind = kind
	if syntax_find(SRC_KINDS[kind], false).repeat > 0 {
		set_str(&dl.part.src.args[0], strings.join(args, " ", context.temp_allocator))
		return
	}
	for a, ai in args do if ai < len(dl.part.src.args) do set_str(&dl.part.src.args[ai], a)
}

source_build :: proc() -> string {
	dl := &app.dlg
	b := strings.builder_make(context.temp_allocator)
	if len(dl.part.src.dc) > 0 || dl.part.src.kind == 0 {
		strings.write_string(&b, dl.part.src.dc if len(dl.part.src.dc) > 0 else "0")
	}
	if dl.part.src.kind > 0 {
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, SRC_KINDS[dl.part.src.kind])
		strings.write_byte(&b, '(')
		n := len(src_fields(dl.part.src.kind))
		last := -1
		for k in 0 ..< n do if len(strings.trim_space(dl.part.src.args[k])) > 0 do last = k
		options := make([dynamic]string, context.temp_allocator) // (after the brackets: R=0 TD=1m)
		for k in 0 ..= last {
			a := strings.trim_space(dl.part.src.args[k])
			if n == 1 {
				// PWL's points, its options after them
				words := make([dynamic]string, context.temp_allocator)
				for w in strings.fields(a, context.temp_allocator) {
					append(&options if source_option(w) else &words, w)
				}
				a = strings.join(words[:], " ", context.temp_allocator)
			}
			if k > 0 do strings.write_byte(&b, ' ')
			strings.write_string(&b, a if len(a) > 0 else "0")
		}
		strings.write_byte(&b, ')')
		for o in options {
			strings.write_byte(&b, ' ')
			strings.write_string(&b, o)
		}
	}
	if len(strings.trim_space(dl.part.src.ac)) > 0 {
		strings.write_string(&b, " AC ")
		strings.write_string(&b, strings.trim_space(dl.part.src.ac))
	}
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// Simulation command

ANALYSES := [?]string{"Transient", "AC sweep", "DC sweep", "Operating point", "FRA (loop gain)"}

is_analysis_line :: proc(l: string) -> bool {
	return is_analysis_cmd(directive_cmd(l), {".tran", ".ac", ".dc", ".op"})
}

// The directive text and the line in it that is asks for, or -1.
@(private = "file")
find_directive_line :: proc(s: ^Schematic, is: proc(l: string) -> bool) -> (ti, li: int) {
	for t, i in s.texts {
		if !t.directive do continue
		for l, k in split_lines(t.text) do if is(l) do return i, k
	}
	return -1, -1
}

// The analysis of the schematic: its text and line, or -1.
find_analysis :: proc(s: ^Schematic) -> (ti, li: int) {return find_directive_line(s, is_analysis_line)}

sim_cmd_load :: proc(d: ^Doc) {
	dl := &app.dlg
	for &f in dl.sim.f do set_str(&f, "")
	dl.sim.tab = 0
	set_str(&dl.sim.f[1], "1m")
	set_str(&dl.sim.f[3], "dec")
	set_str(&dl.sim.f[4], "100")
	set_str(&dl.sim.f[5], "1")
	set_str(&dl.sim.f[6], "1Meg")
	defer sim_cmd_load_fra(d)
	ti, li := find_analysis(&d.sch)
	if ti < 0 do return
	l := strings.trim_space(split_lines(d.sch.texts[ti].text)[li])
	tok := strings.fields(l, context.temp_allocator)
	cmd := lower(tok[0])
	args := tok[1:]
	switch {
	case cmd == ".tran":
		dl.sim.tab = 0
		// .tran [tstep] tstop [tstart [tmax]]
		if len(args) == 1 do set_str(&dl.sim.f[1], args[0])
		if len(args) >= 2 {
			set_str(&dl.sim.f[0], args[0]); set_str(&dl.sim.f[1], args[1])
		}
		if len(args) >= 3 do set_str(&dl.sim.f[2], args[2])
		if len(args) >= 4 do set_str(&dl.sim.f[7], args[3])
	case cmd == ".ac":
		dl.sim.tab = 1
		if len(args) >= 4 {
			set_str(&dl.sim.f[3], lower(args[0])); set_str(&dl.sim.f[4], args[1]); set_str(&dl.sim.f[5], args[2])
			set_str(&dl.sim.f[6], args[3])
		}
	case cmd == ".dc":
		dl.sim.tab = 2
		for a, i in args do if i < 4 do set_str(&dl.sim.f[i], a)
	case cmd == ".op":
		dl.sim.tab = 3
	}
}

// The .fra line of the schematic: its text and line, or -1.
find_fra :: proc(s: ^Schematic) -> (ti, li: int) {
	return find_directive_line(s, proc(l: string) -> bool {
		_, ok := card_args(l, ".fra")
		return ok
	})
}

// A .fra in the schematic: the FRA tab, with its sweep and options.
@(private = "file")
sim_cmd_load_fra :: proc(d: ^Doc) {
	dl := &app.dlg
	ti, li := find_fra(&d.sch)
	if ti < 0 do return
	args, _ := card_args(split_lines(d.sch.texts[ti].text)[li], ".fra")
	dl.sim.tab = 4
	nums := make([dynamic]string, context.temp_allocator)
	rest := make([dynamic]string, context.temp_allocator)
	set_str(&dl.sim.f[3], "dec")
	for w in strings.fields(args, context.temp_allocator) {
		lw := lower(w)
		switch {
		case lw == "dec" || lw == "oct" || lw == "lin": set_str(&dl.sim.f[3], lw)
		case strings.has_prefix(lw, "amp="): set_str(&dl.sim.f[8], w[4:])
		case strings.has_prefix(lw, "settle="): set_str(&dl.sim.f[9], w[7:])
		case strings.has_prefix(lw, "cycles="): set_str(&dl.sim.f[10], w[7:])
		case strings.contains_rune(w, '=') || lw == "uic" || lw == "startup": append(&rest, w)
		case: append(&nums, w)
		}
	}
	if len(nums) == 2 do inject_at(&nums, 0, "10")
	if len(nums) >= 3 {
		set_str(&dl.sim.f[4], nums[0]); set_str(&dl.sim.f[5], nums[1]); set_str(&dl.sim.f[6], nums[2])
	}
	set_str(&dl.sim.f[11], strings.join(rest[:], " ", context.temp_allocator))
}

sim_cmd_build :: proc() -> string {
	dl := &app.dlg
	T :: proc(s: string) -> string {return strings.trim_space(s)}
	switch dl.sim.tab {
	case 0:
		if len(T(dl.sim.f[0])) == 0 do return tcat(".tran ", T(dl.sim.f[1]))
		s := tcat(".tran ", T(dl.sim.f[0]), " ", T(dl.sim.f[1]))
		if len(T(dl.sim.f[2])) > 0 || len(T(dl.sim.f[7])) > 0 {
			s = tcat(s, " ", T(dl.sim.f[2]) if len(T(dl.sim.f[2])) > 0 else "0")
		}
		if len(T(dl.sim.f[7])) > 0 do s = tcat(s, " ", T(dl.sim.f[7]))
		return s
	case 1:
		return tcat(".ac ", T(dl.sim.f[3]), " ", T(dl.sim.f[4]), " ", T(dl.sim.f[5]), " ", T(dl.sim.f[6]))
	case 2:
		return tcat(".dc ", T(dl.sim.f[0]), " ", T(dl.sim.f[1]), " ", T(dl.sim.f[2]), " ", T(dl.sim.f[3]))
	case 4:
		s := tcat(".fra ", T(dl.sim.f[3]), " ", T(dl.sim.f[4]), " ", T(dl.sim.f[5]), " ", T(dl.sim.f[6]))
		if len(T(dl.sim.f[8])) > 0 do s = tcat(s, " amp=", T(dl.sim.f[8]))
		if len(T(dl.sim.f[9])) > 0 do s = tcat(s, " settle=", T(dl.sim.f[9]))
		if len(T(dl.sim.f[10])) > 0 do s = tcat(s, " cycles=", T(dl.sim.f[10]))
		if len(T(dl.sim.f[11])) > 0 do s = tcat(s, " ", T(dl.sim.f[11]))
		return s
	}
	return ".op"
}

sim_cmd_apply :: proc(d: ^Doc) {
	cmd := sim_cmd_build()
	s := &d.sch
	// the .fra is a line of its own: the .tran stays (its stop time is the settling time)
	ti, li := find_analysis(s)
	if app.dlg.sim.tab == 4 do ti, li = find_fra(s)
	if ti >= 0 {
		doc_push_undo(d)
		lines := split_lines(s.texts[ti].text)
		out := make([dynamic]string, context.temp_allocator)
		for l, k in lines do append(&out, cmd if k == li else l)
		set_str(&s.texts[ti].text, strings.join(out[:], "\n", context.temp_allocator))
		status(tcat("simulation command: ", cmd))
		return
	}
	// no analysis yet: place the directive with the mouse
	tool_set(d, .Place)
	d.place_kind = .Text
	d.place_directive = true
	set_str(&d.place_text, cmd)
	status("click to place the simulation command")
}

// ---------------------------------------------------------------------------
// Drawing

// Dialogs are laid out for 14 px text: what their sizes are multiplied by at the text size and UI
// scale in use.
@(private = "file")
dialog_scale :: proc() -> f32 {return max(ui_scale, fs() / 14)}

dialog_frame :: proc(w, h: f32) -> (body: Rect) {
	sw, sh := screen_w(), screen_h()
	ww := min(w * dialog_scale(), sw - 40)
	hh := min(h * dialog_scale(), sh - 40)
	r := Rect{math_round((sw - ww) / 2), math_round((sh - hh) / 2), ww, hh}
	fill({0, 0, sw, sh}, {0, 0, 0, 90})
	fill_round({r.x + 4, r.y + 6, r.w, r.h}, th.shadow, 8)
	fill_round(r, th.panel, 8)
	stroke_round(r, th.border, 8)
	return r_inset(r, 16)
}

@(private = "file")
math_round :: proc(x: f32) -> f32 {return f32(int(x + 0.5))}

@(private = "file")
row :: proc(b: ^Rect) -> Rect {
	r := cut_top(b, fs() + 14)
	cut_top(b, 6)
	return r
}

@(private = "file")
label_col :: proc(r: ^Rect, text: string, w: f32 = 130, tip := "") -> Rect {
	l := cut_left(r, w * dialog_scale())
	text_in(l, text, th.muted, 0, 0, 0)
	if len(tip) > 0 && hover(l) do tooltip(id_of(tcat("dlg.label.", text)), tip)
	return r^
}

title :: proc(b: ^Rect, t: string) {
	r := cut_top(b, fs(1.25) + 8)
	draw_text(fit_text(t, r.w, fs(1.25)), r.x, r.y, th.fg, fs(1.25))
	cut_top(b, 6)
}

// OK / Cancel row at the bottom. Returns 1 for OK, -1 for cancel. enter false: only a click is OK.
buttons :: proc(
	b: ^Rect, ok_label := "OK", cancel := true, ok_enabled := true, enter := true, cancel_label := "Cancel",
) -> int {
	r := cut_bottom(b, fs() + 16)
	bw := max(text_w(ok_label) + 40, 96 * ui_scale)
	res := 0
	if button("dlg.ok", cut_right(&r, bw), ok_label, ok_enabled, enter) do res = 1
	cut_right(&r, 8)
	if cancel {
		if button("dlg.cancel", cut_right(&r, max(text_w(cancel_label) + 24, 96 * ui_scale)), cancel_label) do res = -1
	}
	if enter &&
			(!typing() || ui.focus == id_of("dlg.name") || ui.focus == id_of("dlg.label") ||
			ui.focus == id_of("dlg.expr") || ui.focus == id_of("dlg.search") || ui.focus == id_of("dlg.value")) {
		if (key_pressed(.ENTER) || key_pressed(.KP_ENTER)) && ok_enabled && !app.dlg.first_frame do res = 1
	}
	if enter && ui.ctrl && key_pressed(.ENTER) && ok_enabled do res = 1
	if key_pressed(.ESCAPE) && ui.popup_id == 0 && !app.dlg.first_frame do res = -1
	return res
}

dialog_close :: proc() {
	app.dlg.kind = .None
	ui.focus = 0
}

draw_dialog :: proc() {
	dl := &app.dlg
	// a dialog opened in the waveform window is shown there
	here := cur_popout.doc_id if cur_popout != nil else 0
	if app.dlg_win != here {
		ui.modal = false
		return
	}
	ui.modal = dl.kind != .None
	if !ui.modal do return
	ui.in_modal = true
	defer ui.in_modal = false
	d := dialog_doc(dl.kind)
	switch dl.kind {
	case .None:
	case .Open, .Open_Results, .Save_As, .Export_Netlist, .Export_CSV, .Export_Pdf, .Import_Model, .Import_Veriloga,
		.Import_Lua, .Import_Models, .Import_Asc, .Import_Netlist, .Pick_Program, .Pick_Datasheet, .Datasheet_Picture,
		.Datasheet_Save_As:
		draw_file_dialog(d)
	case .Pdf_Options: draw_pdf_options(d)
	case .Import_Many: draw_import_many()
	case .Config_Update: draw_config_update()
	case .Parts_Pick: draw_parts_pick(d)
	case .Parts_Review: draw_parts_review()
	case .Part_Picker: draw_part_picker(d)
	case .Part_Edit: draw_part_edit(d)
	case .Label_Name: draw_label_dialog(d)
	case .Text_Edit: draw_text_dialog(d)
	case .Sim_Command: draw_sim_dialog(d)
	case .Axes: draw_axes_dialog(d)
	case .Simulator_Pick: draw_sim_pick(d)
	case .Text_View: draw_text_view()
	case .Shortcuts: draw_shortcuts()
	case .Confirm_Close: draw_confirm_close(d)
	case .Message: draw_message()
	case .Confirm: draw_confirm()
	case .About: draw_about()
	case .Diagnostics: draw_diagnostics()
	case .Trace_Edit: draw_trace_dialog(d)
	case .Appearance: draw_appearance()
	case .Import_Repair: draw_import_repair(d)
	case .Model_Table: draw_model_table(d)
	}
	dl.first_frame = false
	ui.modal = dl.kind != .None
}

// A typed or pasted path without the quotes and spaces around it (Windows' "Copy as path"
// puts it in quotes, and the clipboard may end it with a line break).
clean_path :: proc(s: string) -> string {
	p := strings.trim_space(s)
	for len(p) >= 2 && ((p[0] == '"' && p[len(p) - 1] == '"') || (p[0] == '\'' && p[len(p) - 1] == '\'')) {
		p = strings.trim_space(p[1:len(p) - 1])
	}
	return p
}

// What a file dialog is for: its title, the files it shows (none: any), and how it picks.
@(private = "file")
file_dialog_spec :: proc(kind: Dialog_Kind) -> (t: string, exts: []string, mode: File_Pick_Mode) {
	dl := &app.dlg
	#partial switch kind {
	case .Save_As, .Export_Netlist, .Export_CSV, .Export_Pdf, .Datasheet_Save_As: mode = .Save
	case .Import_Models: mode = .Open_Many
	}
	#partial switch kind {
	case .Open: t = "Open a schematic"; exts = {"edn", "asc", "cir", "net", "sp", "spice", "ckt", "spi"}
	case .Open_Results:
		t = "Open results in the waveform viewer: a raw file (.raw) or a table (.csv .tsv .txt)"; exts = RESULT_EXTS
	case .Save_As: t = "Save the schematic"; exts = {"edn"}
	case .Export_Netlist: t = "Export the netlist"; exts = {"cir", "net", "sp", "sim"}
	case .Export_CSV: t = "Export the waveforms as CSV"; exts = {"csv"}
	case .Export_Pdf: t = "Export a PDF"; exts = {"pdf"}
	case .Import_Model: t = "Import a SPICE model (.lib .mod .sub .cir .txt …)"; exts = MODEL_EXTS
	case .Import_Veriloga: t = "Import a Verilog-A device (.va): its modules run on VACASK"; exts = VA_EXTS
	case .Import_Lua: t = "Import a Lua block (.lua): it runs on ngspice and VACASK"; exts = LUA_EXTS
	case .Import_Models:
		t = "Import SPICE models: click files to pick them (Shift: a range, Ctrl+A: all)"; exts = MODEL_EXTS
	case .Import_Asc: t = "Import an LTspice schematic (.asc)"; exts = {"asc"}
	case .Import_Netlist:
		t = "Import a SPICE netlist as a schematic (.cir .net .sp …)"
		exts = {"cir", "net", "sp", "spice", "ckt", "spi"}
	case .Pick_Datasheet: t = "Datasheet (.pdf .html …)"; exts = DATASHEET_EXTS
	case .Datasheet_Picture:
		t = "Picture of the datasheet's graph (a screenshot: .png .jpg .bmp)"; exts = {"png", "jpg", "jpeg", "bmp"}
	case .Datasheet_Save_As: t = "Save the datasheet sheet (.datasheet.edn)"; exts = {"edn"}
	case .Pick_Program:
		t = "Program of the simulator"
		if dl.programs.idx >= 0 && dl.programs.idx < len(S.simulators) {
			t = tcat("Program of ", S.simulators[dl.programs.idx].name, " (the simulator's executable)")
		}
	}
	// (the lists above live in this call: copied out)
	exts = slice.clone(exts, context.temp_allocator)
	return
}

// The system's file dialog for a file dialog that is opening (file_picker.odin); false: the
// built-in browser picks.
@(private = "file")
file_dialog_system :: proc(kind: Dialog_Kind) -> bool {
	dl := &app.dlg
	t, exts, mode := file_dialog_spec(kind)
	// the built-in browser's title says how to pick many; the system's dialog has its own ways
	if kind == .Import_Models do t = "Import SPICE models"
	return file_pick_start({mode = mode, title = t, dir = dl.files.dir, name = dl.files.name, exts = exts})
}

// While the system's file dialog is open: nothing of Vspice's over it (Esc: no longer waiting),
// and what it picked taken as the built-in browser's pick is.
@(private = "file")
draw_file_pick_wait :: proc(d: ^Doc) {
	dl := &app.dlg
	state, paths := file_pick_poll()
	switch state {
	case .Waiting:
		// nothing drawn: the system's dialog is all that shows (Esc here still gives up on it)
		idle_redraw_at(rl.GetTime() + 0.05) // its answer: seen soon
		if key_pressed(.ESCAPE) {
			file_pick_cancel()
			file_dialog_cancel(dl.kind)
		}
	case .Picked:
		dl.files.native = false
		if dl.kind == .Import_Models do file_dialog_take_many(paths)
		else do file_dialog_picked(d, dl.kind, paths[0], true)
	case .Cancelled:
		dl.files.native = false
		file_dialog_cancel(dl.kind)
	case .Failed:
		// the built-in browser instead, from the next frame
		dl.files.native = false
		status("the system's file dialog failed: Vspice's own instead (settings.edn :ui :file-picker)", true)
	}
}

// The folder the built-in browser shows, read again when it changes (a file made, renamed or
// deleted in it changes its time) rather than every frame.
@(private = "file")
listing: struct {
	dir:         string,
	kind:        Dialog_Kind, // (it sets the files shown)
	mtime:       i64,
	early:       bool, // read right after a change: some file systems keep whole seconds, so once more
	dirs, files: [dynamic]string,
}

@(private = "file")
file_listing :: proc(dir: string, kind: Dialog_Kind, exts: []string, again: bool) -> (dirs, files: []string) {
	l := &listing
	mtime := file_mtime(dir)
	settled := time.now()._nsec - mtime > 2e9
	if again || l.dir != dir || l.kind != kind || l.mtime != mtime || (l.early && settled) {
		set_str(&l.dir, dir)
		l.kind, l.mtime, l.early = kind, mtime, !settled
		ds, fs := list_dir(dir, exts, follow_links = true)
		keep :: proc(to: ^[dynamic]string, from: []string) {
			for x in to do delete(x)
			clear(to)
			for x in from do append(to, strings.clone(x))
		}
		keep(&l.dirs, ds[:])
		keep(&l.files, fs[:])
	}
	return l.dirs[:], l.files[:]
}

@(private = "file")
draw_file_dialog :: proc(d: ^Doc) {
	dl := &app.dlg
	if dl.files.native {
		draw_file_pick_wait(d)
		return
	}
	b := dialog_frame(720, 560)
	t, exts, _ := file_dialog_spec(dl.kind)
	title(&b, t)
	pr := row(&b)
	// buttons as wide as their text at the current scale and font size
	if tool_button("dlg.up", cut_left(&pr, max(text_w("↑") + 18 * ui_scale, pr.h)), "↑", true, false, "Parent folder") {
		set_str(&dl.files.dir, dir_name(dl.files.dir))
	}
	cut_left(&pr, 4 * ui_scale)
	if tool_button("dlg.home", cut_left(&pr, text_w("Home") + 22 * ui_scale), "Home", true, false, "Home folder") {
		set_str(&dl.files.dir, home_dir())
	}
	cut_left(&pr, 6 * ui_scale)
	// (edit_field, not text_field on a copy of dl.files.dir: committing would free dl.files.dir's text)
	if commit, _, typed := edit_field("dlg.dir", pr, dl.files.dir); commit {
		// a folder, or a file (a pasted program path): go to its folder and pick it
		p := clean_path(typed)
		if dir_exists(p) {
			set_str(&dl.files.dir, p)
		} else if file_exists(p) && dir_exists(dir_name(p)) {
			name := strings.clone(base_name(p), context.temp_allocator)
			set_str(&dl.files.dir, dir_name(p))
			set_str(&dl.files.name, name)
		} else if len(p) > 0 {
			status(tcat("no such folder: ", p), true)
		}
	}
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	nr := cut_bottom(&b, fs() + 14)
	cut_bottom(&b, 8)
	multi := dl.kind == .Import_Models
	if multi && dl.files.multi_dir != dl.files.dir {
		// another folder: nothing picked there
		clear(&dl.files.multi)
		dl.files.multi_last = -1
		set_str(&dl.files.multi_dir, dl.files.dir)
	}
	pick_all, pick_none := false, false
	if multi {
		if button(
			"dlg.all", cut_left(&nr, text_w("Select all") + 30), "Select all",
			tip = "Every model file in this folder (Ctrl+A)",
		) {
			pick_all = true
		}
		cut_left(&nr, 6)
		if button("dlg.none", cut_left(&nr, text_w("Select none") + 30), "Select none") do pick_none = true
		cut_left(&nr, 12)
		text_in(nr, fmt.tprintf("%d file(s) picked", len(dl.files.multi)), th.muted, 0)
		if ui.ctrl && key_pressed(.A) && ui.focus == 0 do pick_all = true
	} else {
		label_col(&nr, "File name", 90)
		text_field("dlg.name", nr, &dl.files.name, "name.edn")
	}
	// listing
	stroke_round(b, th.border, 4)
	lr := r_inset(b, 2)
	dirs, files := file_listing(dl.files.dir, dl.kind, exts, dl.first_frame)
	ih := fs() + 8
	sc := scroll_begin("dlg.files", lr)
	y := lr.y - sc
	picked := ""
	opened := false
	for x in dirs {
		ir := Rect{lr.x, y, lr.w, ih}
		y += ih
		if ir.y + ih < lr.y || ir.y > lr.y + lr.h do continue
		if hover(ir) {
			fill(ir, th.hover)
			if ui.pressed[0] && ui.double {
				set_str(&dl.files.dir, path_join(dl.files.dir, x))
				ui.scroll[id_of("dlg.files")] = 0
			}
		}
		text_in(ir, tcat("› ", x, "/"), th.accent, 0)
	}
	if pick_all do for x in files do dl.files.multi[strings.clone(x)] = true
	if pick_none do clear(&dl.files.multi)
	for x, fi in files {
		ir := Rect{lr.x, y, lr.w, ih}
		y += ih
		if ir.y + ih < lr.y || ir.y > lr.y + lr.h do continue
		on := dl.files.multi[x] if multi else x == dl.files.name
		if on do fill(ir, th.sel)
		if hover(ir) {
			if !on do fill(ir, th.hover)
			if ui.pressed[0] && multi {
				// a click picks a file or puts it back; Shift: the files from the last one clicked
				if ui.shift && dl.files.multi_last >= 0 && dl.files.multi_last < len(files) {
					for k in min(dl.files.multi_last, fi) ..= max(dl.files.multi_last, fi) {
						if files[k] not_in dl.files.multi do dl.files.multi[strings.clone(files[k])] = true
					}
				} else if x in dl.files.multi {
					delete_key(&dl.files.multi, x)
				} else {
					dl.files.multi[strings.clone(x)] = true
				}
				dl.files.multi_last = fi
			} else if ui.pressed[0] {
				picked = x
				if ui.double do opened = true
			}
		}
		text_in(ir, x, th.fg, 0, 0, 20)
	}
	scroll_end("dlg.files", lr, f32(len(dirs) + len(files)) * ih)
	if len(picked) > 0 do set_str(&dl.files.name, picked)
	ok_label := "Open" if dl.kind == .Open || dl.kind == .Open_Results else
		"Import" if dl.kind == .Import_Model || dl.kind == .Import_Veriloga || dl.kind == .Import_Lua ||
		dl.kind == .Import_Asc || dl.kind == .Import_Netlist else
		"Use" if dl.kind == .Pick_Program || dl.kind == .Pick_Datasheet || dl.kind == .Datasheet_Picture else "Save"
	if multi do ok_label = fmt.tprintf("Import %d", len(dl.files.multi))
	res := buttons(&bot, ok_label, true, len(dl.files.multi) > 0 if multi else len(dl.files.name) > 0)
	if opened do res = 1
	if multi && res > 0 {
		// in the folder's order
		paths := make([dynamic]string, context.temp_allocator)
		for x in files do if dl.files.multi[x] do append(&paths, path_join(dl.files.dir, x))
		file_dialog_take_many(paths[:])
		return
	}
	if res < 0 {
		file_dialog_cancel(dl.kind)
		return
	}
	if res > 0 {
		nm := clean_path(dl.files.name)
		if len(nm) == 0 do return
		p := nm if is_abs(nm) else path_join(dl.files.dir, nm)
		if nm == "~" || strings.has_prefix(nm, "~/") do p = path_join(home_dir(), nm[1:])
		if dir_exists(p) {
			set_str(&dl.files.dir, p)
			set_str(&dl.files.name, "")
			return
		}
		file_dialog_picked(d, dl.kind, p, false)
	}
}

// What a question about replacing a file is about: the file dialog it goes back to.
@(private = "file")
replacing: struct {
	kind:        Dialog_Kind,
	path:        string,
	native:      bool,
	close_saved: int,
}

// The file of a file dialog: to save to, with its ending, and only when it is not there yet or
// the user says it may be replaced (asked: the system's dialog asked, for the file as typed).
@(private = "file")
file_dialog_picked :: proc(d: ^Doc, kind: Dialog_Kind, path: string, asked: bool) {
	p := path
	own := false // the file this is saved in already
	#partial switch kind {
	case .Save_As:
		if file_ext_lower(p) != "edn" do p = tcat(p, ".edn")
		own = p == d.path
	case .Datasheet_Save_As:
		if file_ext_lower(p) != "edn" do p = tcat(p, ".datasheet.edn")
		own = p == dsed.path
	case .Export_Pdf: p = pdf_path_of(d, p)
	}
	_, _, mode := file_dialog_spec(kind)
	if mode != .Save || own || !file_exists(p) || (asked && p == path) {
		file_dialog_take(d, kind, p)
		return
	}
	r := &replacing
	r.kind, r.native, r.close_saved = kind, asked, app.dlg.files.close_saved
	set_str(&r.path, p)
	confirm_replace(p, proc() {
		app.dlg.files.close_saved = replacing.close_saved
		file_dialog_take(dialog_doc(replacing.kind), replacing.kind, replacing.path)
	}, proc() {
		if replacing.native {
			dialog_open(replacing.kind)
		} else {
			// the built-in browser as it was: its folder and the name typed
			app.dlg.kind, app.dlg.first_frame = replacing.kind, true
			focus_field("dlg.name")
		}
		app.dlg.files.close_saved = replacing.close_saved
	})
}

// Files picked for an import of many (the built-in browser's or the system's dialog).
@(private = "file")
file_dialog_take_many :: proc(paths: []string) {
	if len(paths) > 0 do pref_put("last-dir", dir_name(paths[0]))
	dialog_close()
	import_many_start(paths)
}

// A file dialog closed without a file.
@(private = "file")
file_dialog_cancel :: proc(kind: Dialog_Kind) {
	if picker_back(kind, "") do return
	dialog_close()
	if app.quitting do quit_cancel()
}

// Says that a file was written, or in a dialog of its own that it could not be.
@(private = "file")
file_written :: proc(what, path: string, ok: bool, note: string) {
	if ok do status(tcat(note, path))
	else do message(what, tcat("Could not write ", path))
}

// The file picked in a file dialog (the built-in browser's or the system's): what it was for.
@(private = "file")
file_dialog_take :: proc(d: ^Doc, kind: Dialog_Kind, path: string) {
	dl := &app.dlg
	p := strings.clone(path, context.temp_allocator)
	{
		if picker_back(kind, p) do return
		dialog_close()
		#partial switch kind {
		case .Open, .Import_Asc, .Import_Netlist:
			open_file(p)
		case .Open_Results:
			if viewer.on do viewer_open_file(p)
			else do viewer_open_files({p})
		case .Datasheet_Picture:
			dsed_picture_loaded(p)
			return
		case .Datasheet_Save_As:
			dsed_save_as(p)
			return
		case .Save_As:
			closing := dl.files.close_saved
			if save_doc(d, p) {
				if app.quitting do request_quit()
				else if closing == d.id do doc_close(app.cur)
				else do sheet_symbol_check(d)
			}
		case .Export_Netlist:
			sim := doc_sim(d)
			if sim != nil {
				nl := netlist_build(&d.sch, sim, stem_name(p), editor_base(d.path))
				if len(nl.errors) > 0 {
					message("Netlist problems", strings.join(nl.errors[:], "\n", context.temp_allocator))
				} else do file_written("Export the netlist", p, write_text(p, nl.text), "netlist written to ")
			}
		case .Import_Model, .Import_Veriloga, .Import_Lua:
			import_model(d, p)
		case .Pick_Program:
			i := dl.programs.idx
			if i >= 0 && i < len(S.simulators) {
				name, id := strings.clone(
					S.simulators[i].name, context.temp_allocator,
				), strings.clone(S.simulators[i].id, context.temp_allocator)
				if e := settings_set_program(id, p); len(e) > 0 {
					message("Simulator program", e)
				} else {
					status(tcat(name, " runs ", p, " (saved in settings.edn)"))
					dialog_open(.Simulator_Pick)
				}
			}
			return
		case .Export_CSV:
			if wave_trace_count(&d.wave) == 0 {
				if d.run.state == .Done && len(d.run.plots) > 0 {
					file_written(
						"Export CSV", p, write_csv(d.run.plots[:], clamp(d.wave.plot_idx, 0, len(d.run.plots) - 1), p),
						"all vectors written to ",
					)
				} else do message("Export CSV", "There are no waveforms yet.")
			} else do file_written("Export CSV", p, wave_export_csv(&d.wave, p), "waveforms written to ")
		}
		pref_put("last-dir", dir_name(p))
	}
}

@(private = "file")
draw_part_picker :: proc(d: ^Doc) {
	// as loomer: a dialog in the main window, with a button that moves it into its own window
	b := dialog_frame(720, 640)
	tr := b
	tr.h = fs(1.25) + 8
	sep := "Separate window"
	if button(
		"dlg.sepwin", cut_right(&tr, text_w(sep) + 30), sep,
		tip = "Show the parts in a window of their own that you can move to another screen and resize. Vspice " +
		"remembers where you put it.",
	) {
		pref_put_bool("parts-own-window", true)
		if parts_window_open() {
			dialog_close()
			return
		}
		pref_put_bool("parts-own-window", false)
		status("could not open a separate window for the parts", true)
	}
	title(&b, "Place a part")
	bot := cut_bottom(&b, fs() + 16)
	if parts_panel(b, d) {
		dialog_close()
		return
	}
	if button("dlg.close", cut_right(&bot, 100 * ui_scale), "Close") || key_pressed(.ESCAPE) do dialog_close()
}

// What the part editor shows of the part as it is typed now: found anew each frame.
@(private = "file")
Part_Facts :: struct {
	c:         ^Comp,
	sym:       ^Symbol,
	is_src:    bool, // its value is made by the source editor
	local:     []Lib_Entry,
	models:    []string, // those it can use
	sub:       ^Lib_Entry, // the subcircuit its value names …
	ports:     string, // … and how its ports meet the symbol's pins
	ports_err: bool,
	from:      string, // where its model comes from
	differs:   bool, // the library has another version of it
	sp_entry:  ^Lib_Entry, // the entry whose parameters it can set
	named:     bool, // its value is a name and parameters: whether the schematic shows them
	params:    []Nonideal,
}

@(private = "file")
part_facts :: proc(d: ^Doc, p: ^Part_Edit) -> (x: Part_Facts) {
	x.c = &d.sch.comps[p.idx]
	sym := symbol_find(x.c.sym)
	x.sym = sym
	x.is_src = sym != nil && sym.editor == .Source
	x.local = sch_models(&d.sch, doc_sim(d), editor_base(d.path))
	_, x.named = value_named_params(p.value)
	x.named &&= !x.is_src
	if sym != nil && !x.is_src {
		tc := x.c^
		tc.value = p.value
		tc.lib = dlg_lib()
		tc.attrs = make([dynamic]Attr, context.temp_allocator)
		if len(strings.trim_space(p.pinmap)) > 0 do append(&tc.attrs, Attr{"pinmap", p.pinmap})
		x.sub = comp_subckt(&tc, sym, x.local)
		if x.sub != nil do x.ports, x.ports_err = part_ports_text(x.sub, sym, p.pinmap)
		if len(sym.models) > 0 || sym.editor == .Model do x.models = models_for_symbol(sym, x.local)
	}
	x.params = nonideal_params(sym, x.sub != nil)
	f := strings.fields(p.value, context.temp_allocator)
	if sym == nil || x.is_src || sym.kind != .Part || len(f) == 0 do return
	x.from, x.differs = model_source(f[0], x.local, lib = dlg_lib())
	if len(x.from) == 0 && len(dlg_lib()) > 0 {
		x.from = tcat("not found: ", dlg_lib(), " is not here, and the schematic has no copy")
	}
	if e := model_find(f[0], dlg_lib(), x.local); entry_has_ports(e) && len(entry_params(e)) > 0 do x.sp_entry = e
	return
}

// The dialog's height, and how many rows of parameters it shows at a time.
@(private = "file")
part_edit_height :: proc(p: ^Part_Edit, x: ^Part_Facts) -> (h: f32, shown: int) {
	// the height: the rows below (Name, Value and Datasheet always), the title and the buttons
	sp_rows := (len(p.sp_keys) + 1) / 2
	rows := 3 + len(p.attr_keys) + int(x.named) + int(len(x.from) > 0) + int(x.differs) + int(x.sub != nil)
	if x.sym != nil && len(x.sym.phase.label) > 0 do rows += 1
	h = 32 + fs(1.25) + 14 + fs() + 16 + 10
	if x.is_src {
		// as high for every waveform: the buttons stay where they are when another is picked
		most := 0
		for _, k in SRC_KINDS do most = max(most, len(src_fields(k)))
		rows += 3 + most
		h += 6
	}
	if len(x.ports) > 0 do h += fs() * 2.8
	// many parameters (a Verilog-A transistor's hundred): a few rows shown, fewer in a low
	// window, the rest scrolled to
	row_h := fs() + 20
	shown = SP_ROWS_SHOWN
	for {
		grids: f32 = 0
		for n in ([?]int{sp_rows, len(x.params)}) do if n > 0 do grids += f32(min(n, shown) + 1) * row_h + 6
		if shown > 1 && h + f32(rows) * row_h + grids > screen_h() - 40 {
			shown -= 1
			continue
		}
		h += f32(rows) * row_h + grids
		break
	}
	return
}

// The buttons after a part's value, cut from the right of vr: its Lua code, a model file for it, its
// symbol, the models it can use. True: the dialog gave way to another, or its models were read again.
@(private = "file")
part_value_buttons :: proc(d: ^Doc, dl: ^Dialog_State, x: ^Part_Facts, vr: ^Rect) -> bool {
	p := &dl.part
	if x.sym != nil && !x.is_src && x.sym.kind == .Part {
		// a Lua block: its code in the user's editor (saved, the part follows: lua_file_changed)
		if f := strings.fields(p.value, context.temp_allocator); len(f) > 0 {
			if le := model_find(f[0], dlg_lib(), x.local); entry_is_lua(le) {
				builtin := device_is_builtin(f[0])
				if button("dlg.lua", cut_right(vr, text_w("Edit Lua…") + 24), "Edit Lua…") {
					path, err, copied := "", "", ""
					// a built-in block (or the schematic's copy of one) is not edited: a copy of
					// it is, under its own name, and the part uses the copy
					if builtin do path, copied, err = device_builtin_copy(f[0])
					else do path, err = lua_block_file(le)
					if len(err) == 0 do err = open_text_file(path)
					if len(copied) > 0 {
						rest := strings.trim_space(strings.trim_left_space(p.value)[len(f[0]):])
						set_str(&p.value, tcat(copied, " ", rest) if len(rest) > 0 else copied)
						dlg_set_lib(p.value, "")
					}
					if len(err) > 0 do message("Edit Lua", err)
					else if len(copied) > 0 {
						status(tcat(
							f[0], " is built in: editing a copy, ", copied, " (", path, "); OK makes this part use it",
						))
					} else do status(tcat("editing ", path, ": save it and Vspice checks it and updates the part"))
					// the library was read again: this frame's entries are gone, the next draws anew
					if len(copied) > 0 do return true
				}
				tooltip(
					id_of("dlg.lua"),
					"Open a copy of this built-in block's Lua code in your editor; the part then uses " +
					"the copy" if builtin else
					"Open the block's Lua code in your editor (settings.edn :ui :editor, VSPICE_EDITOR …)",
				)
				cut_right(vr, 6)
			}
		}
		if button("dlg.import", cut_right(vr, text_w("Import…") + 24), "Import…") {
			// a model file for this part: after the import the part uses it
			app.import_for = p.idx
			dialog_open(.Import_Model)
			return true
		}
		tooltip(id_of("dlg.import"), "Import a SPICE model file (.lib, .mod, .sub, .txt …) and use it for this part")
		cut_right(vr, 6)
		if button("dlg.symbol", cut_right(vr, text_w("Symbol…") + 24), "Symbol…") {
			// apply what was typed first: the editor reads the part's value (its model)
			if v, lib := strings.trim_space(p.value), dlg_lib(); v != x.c.value || lib != x.c.lib {
				doc_push_undo(d)
				set_str(&x.c.value, v)
				set_str(&x.c.lib, lib)
			}
			idx := p.idx
			dialog_close()
			symed_open(x.sym, d, idx)
			return true
		}
		tooltip(id_of("dlg.symbol"), "Edit this part's symbol: its drawing, pins and their model ports")
		cut_right(vr, 6)
	}
	if len(x.models) > 0 {
		// the models it can use, in a table with their ratings
		t := "Choose model…"
		if button(
			"dlg.model", cut_right(vr, text_w(t) + 24), t,
			tip = fmt.tprintf("Pick one of the %d models this part can use, by kind and ratings", len(x.models)),
		) {
			model_table_open_part(x.sym, p.ref, p.value, dlg_lib())
			return true
		}
		cut_right(vr, 6)
	}
	return false
}

// Where the model comes from, and the library's version when it is another.
@(private = "file")
part_model_rows :: proc(d: ^Doc, p: ^Part_Edit, x: ^Part_Facts, b: ^Rect) {
	if len(x.from) == 0 do return
	r := row(b)
	label_col(&r, "Model from")
	text_in(r, fit_text(x.from, r.w - 8), th.muted, 0, fs(0.9), 4)
	if x.differs {
		r = row(b)
		label_col(&r, "")
		use_lib := "Use the library's version"
		if button("dlg.uselib", cut_right(&r, text_w(use_lib) + 24), use_lib) {
			// the copy is forgotten; saving copies the library's version in its place
			doc_push_undo(d)
			switched := embedded_use_library(
				&d.sch, strings.fields(p.value, context.temp_allocator)[0],
				dir_of(d.path) if len(d.path) > 0 else "", dlg_lib(),
			)
			status(tcat(
				x.c.ref, ": the library's version of ", strings.join(switched, ", ", context.temp_allocator),
				" (saved in the schematic when you save it)",
			))
		}
		tooltip(
			id_of("dlg.uselib"),
			"Simulate with your library's version of this model in place of the copy saved in the schematic " +
			"(Undo goes back)",
		)
		cut_right(&r, 6)
		text_in(r, fit_text("Your library has another version", r.w - 8), th.warn, 0, fs(0.9), 4)
	}
}

// The datasheet: the part's own, else its model's (shown greyed as the hint).
@(private = "file")
part_datasheet_row :: proc(d: ^Doc, p: ^Part_Edit, b: ^Rect) {
	r := row(b)
	label_col(&r, "Datasheet")
	model_ds := ""
	if f := strings.fields(p.value, context.temp_allocator); len(f) > 0 do model_ds = model_datasheet(f[0])
	open_l, browse_l := "Open", "Browse…"
	ob := cut_right(&r, text_w(open_l) + 30)
	cut_right(&r, 6)
	bb := cut_right(&r, text_w(browse_l) + 24)
	cut_right(&r, 6)
	hint := tcat("the model's: ", model_ds) if len(model_ds) > 0 else "PDF file or link"
	text_field("dlg.datasheet", r, &p.datasheet, hint)
	base := dir_of(d.path)
	if button(
		"dlg.ds.browse", bb, browse_l,
		tip = "Pick a datasheet file (in the schematic's folder it is kept relative to it)",
	) {
		cur, url := datasheet_target(p.datasheet, base)
		datasheet_browse(.Part_Edit, "" if url else cur, base)
	}
	ds := p.datasheet if len(strings.trim_space(p.datasheet)) > 0 else model_ds
	if button(
		"dlg.ds.open", ob, open_l, len(strings.trim_space(ds)) > 0,
		tip = "Open the datasheet: a file in your PDF viewer, a link in your browser",
	) {
		if e := datasheet_open(ds, base if len(strings.trim_space(p.datasheet)) > 0 else ""); len(e) > 0 {
			status(e, true)
		}
	}
}

@(private = "file")
source_rows :: proc(s: ^Source_Edit, b: ^Rect) {
	cut_top(b, 6)
	r := row(b)
	label_col(&r, "DC value")
	text_field("dlg.src.dc", r, &s.dc, "0")
	r = row(b)
	label_col(&r, "Waveform")
	segmented("dlg.src.kind", r, SRC_KINDS[:], &s.kind)
	args := src_fields(s.kind)
	for a, i in args {
		r = row(b)
		label_col(&r, a.name, 170)
		text_field(tcat("dlg.src.a", itoa(i)), r, &s.args[i], a.about)
	}
	r = row(b)
	label_col(&r, "AC (mag [phase])", 170)
	text_field("dlg.src.ac", r, &s.ac, "for .ac analysis, e.g. 1")
}

// The subcircuit's ports, pin map and parameters, the non-ideal values and the symbol's attributes.
@(private = "file")
part_param_rows :: proc(p: ^Part_Edit, x: ^Part_Facts, shown: int, b: ^Rect) {
	if x.sub != nil {
		if len(x.ports) > 0 {
			draw_wrapped(x.ports, cut_top(b, fs() * 2.8), th.err if x.ports_err else th.muted, fs(0.9), clip = true)
		}
		r := row(b)
		tip := tcat("The symbol's pins in the order of the model's ports, e.g. ", pin_names_of(x.sym))
		label_col(&r, "Pin map", tip = tip)
		text_field("dlg.pinmap", r, &p.pinmap, "automatic")
	}
	if len(p.sp_keys) > 0 {
		// two columns: name, value. A change goes into the value (as the parameters it names)
		cut_top(b, 6)
		text_in(row(b), "Parameters", th.muted, 0, fs(0.9), 0)
		changed := param_grid(b, "dlg.sp", 2, 110, shown, p.sp_keys[:], p.sp_vals[:], p.sp_defs[:], p.sp_tips[:])
		if changed do set_str(&p.value, part_params_value(p.value))
	}
	if len(x.params) > 0 {
		cut_top(b, 6)
		text_in(row(b), "Non-ideal values", th.muted, 0, fs(0.9), 0)
		labels := make([]string, len(x.params), context.temp_allocator)
		hints := make([]string, len(x.params), context.temp_allocator)
		for q, i in x.params do labels[i], hints[i] = q.label, q.hint
		param_grid(b, "dlg.ni", 1, 190, shown, labels, p.ni_vals[:len(x.params)], hints)
	}
	for k, i in p.attr_keys {
		r := row(b)
		label_col(&r, k)
		text_field(tcat("dlg.attr", itoa(i)), r, &p.attr_vals[i])
	}
}

// What was typed goes into the part (OK).
@(private = "file")
part_edit_apply :: proc(d: ^Doc, p: ^Part_Edit, x: ^Part_Facts) {
	c := x.c
	doc_push_undo(d)
	ref := strings.trim_space(p.ref)
	if len(ref) > 0 do set_str(&c.ref, ref)
	// a source's value is built from its editor's fields now: a field committed by this
	// Enter (or by the click on OK) was read after the value shown above was made
	if x.is_src do set_str(&p.value, source_build())
	set_str(&c.value, strings.trim_space(p.value))
	set_str(&c.lib, dlg_lib())
	c.show_params = p.show_params
	if p.phase_on do comp_set_attr(c, "phase", "on")
	else do comp_remove_attr(c, "phase")
	for k, i in p.attr_keys do comp_set_attr(c, k, p.attr_vals[i])
	for q, i in x.params {
		v := strings.trim_space(p.ni_vals[i])
		if len(v) > 0 do comp_set_attr(c, q.key, v)
		else do comp_remove_attr(c, q.key)
	}
	if ds := datasheet_store(p.datasheet, dir_of(d.path)); len(ds) > 0 do comp_set_attr(c, "datasheet", ds)
	else do comp_remove_attr(c, "datasheet")
	pm := strings.trim_space(p.pinmap)
	if len(pm) > 0 do comp_set_attr(c, "pinmap", pm)
	else do comp_remove_attr(c, "pinmap")
}

draw_part_edit :: proc(d: ^Doc) {
	dl := &app.dlg
	p := &dl.part
	if p.idx < 0 || p.idx >= len(d.sch.comps) {
		dialog_close()
		return
	}
	x := part_facts(d, p)
	// the parameters' fields are those of the subcircuit named: read again when it is another
	if x.sp_entry == nil && len(p.sp_model) > 0 do part_params_load(nil, "")
	if x.sp_entry != nil && p.sp_model != x.sp_entry.name do part_params_load(x.sp_entry, p.value)
	h, shown := part_edit_height(p, &x)
	b := dialog_frame(620, h / dialog_scale())
	title(&b, tcat(x.c.ref, " – ", part_short_name(x.sym) if x.sym != nil else x.c.sym))
	r := row(&b)
	label_col(&r, "Name")
	text_field("dlg.ref", r, &p.ref)
	r = row(&b)
	label_col(&r, "Value")
	if part_value_buttons(d, dl, &x, &r) do return
	if x.is_src {
		// the value follows the source editor
		v := source_build()
		draw_text(v, r.x + 6, r.y + (r.h - fs()) / 2, th.fg)
		set_str(&p.value, v)
	} else {
		// the value typed: the parameter fields below follow it
		if text_field("dlg.value", r, &p.value) && x.sp_entry != nil do part_params_load(x.sp_entry, p.value)
		syntax_hint("dlg.value")
	}
	if x.named {
		r = row(&b)
		label_col(&r, "")
		checkbox("dlg.showparams", r, "Show the parameters on the schematic", &p.show_params)
	}
	if x.sym != nil && len(x.sym.phase.label) > 0 {
		r = row(&b)
		label_col(&r, "")
		checkbox("dlg.phase", r, x.sym.phase.label, &p.phase_on)
	}
	part_model_rows(d, p, &x, &b)
	part_datasheet_row(d, p, &b)
	if x.is_src do source_rows(&p.src, &b)
	part_param_rows(p, &x, shown, &b)
	bot := cut_bottom(&b, fs() + 16)
	res := buttons(&bot)
	if res > 0 do part_edit_apply(d, p, &x)
	if res != 0 do dialog_close()
}

@(private = "file")
draw_label_dialog :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(500, 230)
	title(&b, "Net label" if dl.label.idx < 0 else "Edit the net label")
	r := row(&b)
	label_col(&r, "Name", 70)
	text_field("dlg.label", r, &dl.label.name, "out, vcc, in …")
	if ui.focus == id_of("dlg.label") {
		// the field keeps the text until commit; read it live for the OK button
		set_str(&dl.label.name, string(ui.edit_buf[:]))
	}
	r = row(&b)
	label_col(
		&r, "Port", 70,
		tip = "A port is a pin of this schematic's own symbol (Symbols › Create symbol from schematic…), for " +
		"the schematics that use it as a block",
	)
	segmented("dlg.port", r, {"No", "Input", "Output", "In/out"}, &dl.label.port)
	res := buttons(&b, "OK", true, len(strings.trim_space(dl.label.name)) > 0)
	if res < 0 do dialog_close()
	if res > 0 {
		name := net_label_name(strings.trim_space(dl.label.name))
		port := Port_Kind(dl.label.port)
		dialog_close()
		if dl.label.idx >= 0 && dl.label.idx < len(d.sch.flags) {
			doc_push_undo(d)
			set_str(&d.sch.flags[dl.label.idx].name, name)
			d.sch.flags[dl.label.idx].port = port
		} else if dl.label.place_now {
			doc_push_undo(d)
			append(&d.sch.flags, Flag{name = strings.clone(name), pos = dl.label.at, port = port})
		} else {
			tool_set(d, .Place)
			d.place_kind = .Label
			d.place_rot = 0
			d.place_port = port
			set_str(&d.place_text, name)
		}
	}
}

@(private = "file")
draw_text_dialog :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(680, 440)
	title(&b, "SPICE directive" if dl.note.directive else "Comment")
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 6)
	cr := cut_bottom(&b, fs() + 12)
	cut_bottom(&b, 4)
	checkbox("dlg.isdir", cr, "SPICE directive", &dl.note.directive)
	text_area("dlg.textarea", b, &dl.text, dl.note.directive)
	if dl.note.directive do syntax_hint("dlg.textarea")
	res := buttons(&bot, "OK", true, len(strings.trim_space(dl.text)) > 0)
	if res < 0 do dialog_close()
	if res > 0 {
		txt := strings.trim_right_space(dl.text)
		dialog_close()
		if dl.note.idx >= 0 && dl.note.idx < len(d.sch.texts) {
			doc_push_undo(d)
			t := &d.sch.texts[dl.note.idx]
			set_str(&t.text, txt)
			t.directive = dl.note.directive
		} else {
			tool_set(d, .Place)
			d.place_kind = .Text
			d.place_directive = dl.note.directive
			set_str(&d.place_text, txt)
		}
	}
}

@(private = "file")
draw_sim_dialog :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(600, 500 if dl.sim.tab == 4 else 420)
	title(&b, "Simulation command")
	segmented("dlg.simtab", row(&b), ANALYSES[:], &dl.sim.tab)
	cut_top(&b, 8)
	F :: proc(b: ^Rect, lab: string, i: int, ph := "") {
		r := row(b)
		label_col(&r, lab, 200)
		text_field(tcat("dlg.f", itoa(i)), r, &app.dlg.sim.f[i], ph)
	}
	switch dl.sim.tab {
	case 0:
		F(&b, "Stop time", 1, "e.g. 10m")
		F(&b, "Time step (optional)", 0, "automatic")
		F(&b, "Start saving at (optional)", 2, "0")
		F(&b, "Max step (optional)", 7, "")
	case 1, 4: // an .ac's sweep, and the .fra's
		r := row(&b)
		label_col(&r, "Sweep", 200)
		types := [?]string{"dec", "oct", "lin"}
		k := 0
		for t, i in types do if t == lower(dl.sim.f[3]) do k = i
		if segmented("dlg.actype", r, {"Decade", "Octave", "Linear"}, &k) do set_str(&dl.sim.f[3], types[k])
		F(&b, "Points (per decade / octave / total)", 4)
		F(&b, "Start frequency", 5)
		F(&b, "Stop frequency", 6)
		if dl.sim.tab == 1 do break
		F(&b, "Injection amplitude (optional)", 8, "10m")
		F(&b, "Start injecting at (optional)", 9, "the .tran's stop time, else 0")
		F(&b, "Cycles measured (optional)", 10, "5")
		cut_top(&b, 4)
		draw_wrapped(
			"Needs an FRA injection part (Sources) in the loop: OUT to the output, FB to the feedback divider.",
			cut_top(&b, fs() * 2.6), th.muted,
		)
	case 2:
		F(&b, "Source to sweep", 0, "V1")
		F(&b, "Start", 1)
		F(&b, "Stop", 2)
		F(&b, "Step", 3)
	case 3:
		draw_wrapped("Node voltages appear on the schematic after the run.", row(&b), th.muted)
	}
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 6)
	text_in(cut_bottom(&b, fs() + 8), sim_cmd_build(), th.accent, 0, 0, 0)
	res := buttons(&bot)
	if res < 0 do dialog_close()
	if res > 0 {
		dialog_close()
		sim_cmd_apply(d)
	}
}

@(private = "file")
draw_sim_pick :: proc(d: ^Doc) {
	dl := &app.dlg
	n := min(len(S.simulators), len(dl.programs.f))
	b := dialog_frame(820, 110 + f32(n) * 96)
	title(&b, "Simulators")
	cur := doc_sim(d)
	for i in 0 ..< n {
		s := &S.simulators[i]
		r := cut_top(&b, fs() * 3 + 46)
		cut_top(&b, 8)
		sel := cur != nil && cur.id == s.id
		if sel do stroke_round(r, th.accent, 5, 2)
		else do stroke_round(r, th.border, 5)
		in_ := r_inset(r, 8)
		// name and "Use"
		top := cut_top(&in_, fs() + 10)
		if button(
			tcat("dlg.use", fmt.tprint(i)), cut_right(&top, 110 * ui_scale), "In use" if sel else "Use", !sel, false,
			sel, "Run this schematic with it",
		) {
			set_str(&d.sim_override, s.id)
			status(tcat("simulator: ", s.name))
		}
		draw_text(s.name, top.x, top.y + 4, th.fg)
		cut_top(&in_, 4)
		// the program
		pr := cut_top(&in_, fs() + 10)
		label_col(&pr, "Program", 80)
		fid := tcat("dlg.prog", fmt.tprint(i))
		if button(tcat("dlg.browse", fmt.tprint(i)), cut_right(&pr, 100 * ui_scale), "Browse…") {
			dl.programs.idx = i
			dialog_open(.Pick_Program)
			return
		}
		cut_right(&pr, 6)
		changed := dl.programs.f[i] != (s.command[0] if len(s.command) > 0 else "")
		if button(
			tcat("dlg.setp", fmt.tprint(i)), cut_right(&pr, 70 * ui_scale), "Save", changed, changed, false,
			"Save the program in settings.edn",
		) || (text_field(fid, pr, &dl.programs.f[i], "vacask, /opt/vacask/bin/vacask, ~/bin/ngspice …") && changed) {
			name := strings.clone(s.name, context.temp_allocator) // S is reloaded by the save
			if e := settings_set_program(s.id, strings.trim_space(dl.programs.f[i])); len(e) > 0 {
				message("Simulator program", e)
			} else do status(tcat(name, " runs ", dl.programs.f[i], " (saved in settings.edn)"))
			return // settings were reloaded
		}
		// found?
		st := cut_top(&in_, fs(0.9) + 6)
		cut_left(&st, 80 * dialog_scale())
		if p, ok := find_program(dl.programs.f[i]); ok {
			draw_icon(.Check, st.x + fs(0.4), st.y + 2 + fs(0.85) / 2, fs(0.75), th.ok)
			draw_text(p, st.x + fs(1.1), st.y + 2, th.ok, fs(0.85))
		} else {
			hint := "not found – give the full path or use Browse…" if len(dl.programs.f[i]) > 0 else "no program set"
			draw_icon(.Cross, st.x + fs(0.4), st.y + 2 + fs(0.85) / 2, fs(0.75), th.err)
			draw_text(hint, st.x + fs(1.1), st.y + 2, th.err, fs(0.85))
		}
	}
	if buttons(&b, "Close", false) != 0 do dialog_close()
}

// A text in a box: scrolled, selected and copied; col: a line's colour (st: what it keeps from
// line to line). id: its scroll position's.
@(private = "file")
text_box :: proc(id: string, b: Rect, text: string, col: proc(l: string, st: ^int) -> Color) {
	lines := split_lines(text)
	lr, sz, sc := text_box_begin(id, b, text)
	st := 0
	for l, i in lines {
		c := col(l, &st)
		y := lr.y + f32(i) * (sz + 4) - sc
		if y >= lr.y - sz && y <= lr.y + lr.h do draw_mono(l, lr.x, y, c, sz)
	}
	text_box_end(id, lr, sz, len(lines))
}

// The box and what scrolls and selects in it: where its lines go, sz + 4 apart from lr.y - sc.
@(private = "file")
text_box_begin :: proc(id: string, b: Rect, text: string) -> (lr: Rect, sz, sc: f32) {
	fill_round(b, th.input, 4)
	lr = r_inset(b, 6)
	sc = scroll_begin(id, lr)
	selectable_begin(tcat(id, ".sel"), lr, sc, text)
	return lr, fs(0.95), sc
}

@(private = "file")
text_box_end :: proc(id: string, lr: Rect, sz: f32, lines: int) {
	selectable_end()
	scroll_end(id, lr, f32(lines) * (sz + 4) + 10)
}

// The text window's lines on the screen (text_view), highlighted.
@(private = "file")
draw_text_view_lines :: proc(b: Rect) {
	v := &text_view
	lr, sz, sc := text_box_begin("dlg.view", b, v.text)
	colors := code_colors()
	first := clamp(int(sc / (sz + 4)), 0, len(v.lines))
	last := clamp(int((sc + lr.h) / (sz + 4)) + 1, first, len(v.lines))
	for l, k in v.lines[first:last] {
		i := first + k
		y := lr.y + f32(i) * (sz + 4) - sc
		shown := text_shown(l, lr.w, sz)
		selectable_line(l, lr.x, y, sz, true)
		if v.lang == .None || i < v.warns + v.errs {
			ll := lower(shown)
			c := th.fg
			if i < v.warns do c = th.warn
			else if i < v.warns + v.errs || strings.contains(ll, "error") do c = th.err
			else if strings.contains(ll, "warning") do c = th.warn
			else if strings.has_prefix(l, "*") do c = th.muted
			draw_mono(shown, lr.x, y, c, sz)
		} else {
			x := lr.x
			h := highlighter(v.lang, shown, v.states[i] if v.states != nil else {})
			for s in hl_next(&h) {
				t := shown[s.start:s.end]
				draw_mono(t, x, y, colors[s.kind], sz)
				x += mono_w(t, sz)
				if x > lr.x + lr.w do break
			}
		}
		selectable_line_end()
	}
	text_box_end("dlg.view", lr, sz, len(v.lines))
}

// The button that copies such a text.
@(private = "file")
copy_button :: proc(bot: ^Rect, text: string, said := "copied") {
	if !button("dlg.copy", cut_left(bot, 100 * ui_scale), "Copy") do return
	rl.SetClipboardText(cstr(text))
	status(said)
}

@(private = "file")
draw_text_view :: proc() {
	dl := &app.dlg
	b := dialog_frame(900, 700)
	title(&b, dl.title)
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	draw_text_view_lines(b)
	copy_button(&bot, dl.text)
	if buttons(&bot, "Close", false) != 0 {
		ui.scroll[id_of("dlg.view")] = 0
		dialog_close()
	}
}

// A model file with faults (import_model): what Vspice would repair and what the user should
// check, then Repair and import / Import as is / Cancel. Only the copy is repaired.
@(private = "file")
draw_import_repair :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(900, 660)
	title(&b, dl.title)
	intro: string
	if app.import_fixes > 0 {
		intro = fmt.tprintf(
			"%d fault(s) to repair, in Vspice's copy of the file; Xyce and VACASK stop at them.", app.import_fixes,
		)
	} else {
		intro = "Nothing to repair. Check these in the datasheet."
	}
	if app.import_checks > 0 && app.import_fixes > 0 {
		intro = tcat(intro, fmt.tprintf(" %d more to check in the datasheet.", app.import_checks))
	}
	ir := cut_top(&b, fs() * 2.6)
	draw_wrapped(intro, ir, th.fg)
	cut_top(&b, 6)
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	text_box("dlg.repair", b, dl.text, proc(l: string, in_checks: ^int) -> Color {
		if strings.has_prefix(l, "To check") || strings.has_prefix(l, "Where (to check)") do in_checks^ = 1
		else if strings.has_prefix(l, "Repairs") || strings.has_prefix(l, "Where (repairs)") do in_checks^ = 0
		if len(l) > 0 && l[0] != ' ' do return th.accent // headings
		return th.warn if in_checks^ == 1 else th.fg
	})
	copy_button(&bot, dl.text)
	res := 0 // 1 repair and import, 2 as is, -1 cancel
	main_label := "Repair and import" if app.import_fixes > 0 else "Import"
	if button("dlg.ok", cut_right(&bot, max(text_w(main_label) + 40, 96 * ui_scale)), main_label, true, true) do res = 1
	cut_right(&bot, 8)
	if app.import_fixes > 0 {
		if button("dlg.asis", cut_right(&bot, text_w("Import as is") + 40), "Import as is") do res = 2
		cut_right(&bot, 8)
	}
	if button("dlg.cancel", cut_right(&bot, 96 * ui_scale), "Cancel") do res = -1
	if !dl.first_frame {
		if key_pressed(.ENTER) || key_pressed(.KP_ENTER) do res = 1
		if key_pressed(.ESCAPE) && ui.popup_id == 0 do res = -1
	}
	if res == 0 do return
	ui.scroll[id_of("dlg.repair")] = 0
	path := strings.clone(app.import_path, context.temp_allocator)
	dialog_close()
	switch res {
	case 1: import_model_apply(d, path, app.import_fixes > 0)
	case 2: import_model_apply(d, path, false)
	case -1:
		app.import_for = -1
		status("import cancelled")
	}
}

@(private = "file")
draw_shortcuts :: proc() {
	dl := &app.dlg
	b := dialog_frame(760, 680)
	title(&b, "Keyboard shortcuts")
	live_field("dlg.search", row(&b), &dl.keys_search, "search …")
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 6)
	draw_wrapped(tcat("Change them in ", shortcuts_file), cut_bottom(&b, fs() * 2.4), th.muted, fs(0.9), clip = true)
	lr := b
	ih := fs() + 8
	q := lower(dl.keys_search)
	sc := scroll_begin("dlg.keys", lr)
	selectable_begin("dlg.keys.sel", lr, sc)
	y := lr.y - sc
	n := 0
	for a in actions {
		if len(q) > 0 && !strings.contains(lower(a.desc), q) && !strings.contains(a.name, q) &&
				!strings.contains(lower(action_keys_text(a.name)), q) {
			continue
		}
		ir := Rect{lr.x, y, lr.w, ih}
		y += ih
		n += 1
		if n % 2 == 0 do fill(ir, alpha(th.fg, 8))
		text_in(ir, a.desc if len(a.desc) > 0 else a.name, th.fg, 0, 0, 6)
		text_in(ir, action_keys_text(a.name), th.accent, 2, 0, 12)
	}
	selectable_end()
	scroll_end("dlg.keys", lr, f32(n) * ih)
	if len(shortcut_errors) > 0 do text_in(bot, shortcut_errors[0], th.err, 0, fs(0.9), 0)
	if buttons(&bot, "Close", false) != 0 do dialog_close()
}

@(private = "file")
draw_confirm_close :: proc(d: ^Doc) {
	b := dialog_frame(520, 200)
	title(&b, "Unsaved changes")
	// an editor's tab (its sheet, its symbol) when one is shown, else the schematic
	t, is_editor := editor_shown()
	draw_wrapped(
		tcat("Save the changes to ", editor_def(t.kind).title(t) if is_editor else doc_title(d), " before closing?"),
		row(&b), th.fg,
	)
	bot := cut_bottom(&b, fs() + 16)
	res := 0
	if button("dlg.save", cut_right(&bot, 100 * ui_scale), "Save", true, true) do res = 1
	cut_right(&bot, 8)
	if button("dlg.discard", cut_right(&bot, 120 * ui_scale), "Don't save") do res = 2
	cut_right(&bot, 8)
	if button("dlg.cancel", cut_right(&bot, 100 * ui_scale), "Cancel") || key_pressed(.ESCAPE) do res = -1
	if key_pressed(.ENTER) && !app.dlg.first_frame do res = 1
	switch res {
	case -1:
		quit_cancel()
		dialog_close()
	case 1:
		dialog_close()
		if is_editor {
			if !editor_def(t.kind).save() {
				// not saved: it says why, or asks for the file's name first
				if app.dlg.kind == .None do quit_cancel()
				return
			}
		} else if len(d.path) == 0 {
			dialog_open(.Save_As)
			app.dlg.files.close_saved = d.id
			return
		} else if !save_doc(d, d.path) {
			quit_cancel()
			return
		}
		fallthrough
	case 2:
		dialog_close()
		if is_editor do editor_close(t)
		else if app.quitting do d.quit_unsaved = true
		if app.quitting do request_quit()
		else if is_editor do return
		else do doc_close(app.cur)
	}
}

@(private = "file")
draw_message :: proc() {
	dl := &app.dlg
	lines := split_lines(dl.text)
	h := min(180 + f32(len(lines)) * 20, 640)
	b := dialog_frame(640, h)
	title(&b, dl.title)
	bot := cut_bottom(&b, fs() + 16)
	sc := scroll_begin("dlg.msg", b)
	selectable_begin("dlg.msg.sel", b, sc)
	used := draw_wrapped(dl.text, {b.x, b.y - sc, b.w - 10, b.h}, th.fg)
	selectable_end()
	scroll_end("dlg.msg", b, used)
	if button("dlg.copy", cut_left(&bot, 100 * ui_scale), "Copy") do rl.SetClipboardText(cstr(dl.text))
	if buttons(&bot, "OK", false) != 0 {
		ui.scroll[id_of("dlg.msg")] = 0
		dialog_close()
	}
}

@(private = "file")
draw_about :: proc() {
	b := dialog_frame(620, 400)
	title(&b, tcat("vspice ", VSPICE_VERSION))
	bot := cut_bottom(&b, fs() + 16)
	selectable_begin("dlg.about.sel", b)
	draw_wrapped(about_text(), b, th.fg)
	selectable_end()
	if button("dlg.repo", cut_left(&bot, 150 * ui_scale), "Open repository") && !open_external(VSPICE_REPO) {
		status(tcat("cannot open ", VSPICE_REPO), true)
	}
	cut_left(&bot, 8)
	if button("dlg.issue", cut_left(&bot, 150 * ui_scale), "Report an issue") && !open_external(VSPICE_ISSUES) {
		status(tcat("cannot open ", VSPICE_ISSUES), true)
	}
	if buttons(&bot, "Close", false) != 0 do dialog_close()
}

// Help ▸ Diagnostics: the report, to copy into a bug report.
@(private = "file")
draw_diagnostics :: proc() {
	dl := &app.dlg
	b := dialog_frame(760, 620)
	title(&b, "Diagnostics")
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	text_box(
		"dlg.diag", b, dl.text,
		proc(l: string, st: ^int) -> Color {return th.fg if len(l) > 0 && l[0] == ' ' else th.accent},
	)
	copy_button(&bot, dl.text, "diagnostics copied to the clipboard")
	cut_left(&bot, 8)
	if button("dlg.logdir", cut_left(&bot, 150 * ui_scale), "Open log folder") {
		if e := open_folder(state_dir()); len(e) > 0 do status(e, true)
	}
	if buttons(&bot, "OK", false) != 0 {
		ui.scroll[id_of("dlg.diag")] = 0
		dialog_close()
	}
}

show_diagnostics :: proc() {
	set_str(&app.dlg.text, diagnostics_report())
	dialog_open(.Diagnostics)
}

@(private = "file")
draw_trace_dialog :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(640, 300)
	title(&b, "Add a trace" if dl.trace.trace < 0 else "Edit the trace")
	r := row(&b)
	text_field("dlg.expr", r, &dl.trace.expr, "V(out)   I(R1)   V(a,b)   V(out)/V(in)   db(V(out))")
	if ui.focus == id_of("dlg.expr") do set_str(&dl.trace.expr, string(ui.edit_buf[:]))
	// net names as hints; without a schematic (a results file in the viewer) the run's signals
	names := make([dynamic]string, context.temp_allocator)
	if len(d.sch.comps) > 0 {
		ni := nets_build(&d.sch, S.net_prefix)
		for n in ni.names do if n != "0" do append(&names, tcat("V(", n, ")"))
		for c in d.sch.comps do append(&names, tcat("I(", c.ref, ")"))
	} else if d.wave.plot_idx >= 0 && d.wave.plot_idx < len(d.run.plots) {
		for n in plot_signals(&d.run.plots[d.wave.plot_idx]) do append(&names, n)
	}
	hint := strings.join(names[:min(len(names), 40)], "  ", context.temp_allocator)
	draw_wrapped(
		tcat("Functions: db ph mag re im abs sqrt exp ln log10 d int min max if(cond, a, b)\nSignals: ", hint),
		cut_top(&b, b.h - fs() - 24), th.muted, fs(0.9), clip = true,
	)
	res := buttons(&b, "OK", true, len(strings.trim_space(dl.trace.expr)) > 0)
	if res < 0 do dialog_close()
	if res > 0 {
		e := strings.trim_space(dl.trace.expr)
		w := &d.wave
		if dl.trace.trace >= 0 && dl.trace.pane < len(w.panes) && dl.trace.trace < len(w.panes[dl.trace.pane].traces) {
			set_str(&w.panes[dl.trace.pane].traces[dl.trace.trace].expr, e)
			w.panes[dl.trace.pane].auto_y = true
			w.dirty = true
		} else {
			wave_add_trace(w, e, false)
		}
		dialog_close()
	}
}

// Right-click › Axes… on a waveform pane: its x and y range, tick spacing and log scale. An empty
// field is automatic.
@(private = "file")
draw_axes_dialog :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(560, 420)
	title(&b, "Axes")
	F :: proc(b: ^Rect, lab: string, i: int, ph: string) {
		r := row(b)
		label_col(&r, lab, 220)
		text_field(tcat("dlg.ax", itoa(i)), r, &app.dlg.axes.f[i], ph)
	}
	draw_text("Horizontal (x)", b.x, b.y, th.fg, fs())
	cut_top(&b, fs() + 6)
	F(&b, "From", 0, "automatic")
	F(&b, "To", 1, "automatic")
	F(&b, "Tick spacing", 2, "automatic (a log axis: decades)")
	checkbox("dlg.axlogx", row(&b), "Logarithmic", &dl.axes.logx)
	cut_top(&b, 8)
	draw_text("Vertical (y, the left axis)", b.x, b.y, th.fg, fs())
	cut_top(&b, fs() + 6)
	F(&b, "From", 3, "automatic")
	F(&b, "To", 4, "automatic")
	F(&b, "Tick spacing", 5, "automatic (a log axis: decades)")
	checkbox("dlg.axlogy", row(&b), "Logarithmic", &dl.axes.logy)
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 6)
	if len(dl.text) > 0 do draw_wrapped(dl.text, cut_bottom(&b, fs() * 2.4), th.err)
	res := buttons(&bot)
	if res < 0 {
		set_str(&dl.text, "")
		dialog_close()
	}
	if res > 0 {
		err := wave_axes_apply(d)
		set_str(&dl.text, err)
		if len(err) == 0 do dialog_close()
	}
}

// A file picker opened from another dialog (a datasheet's, Browse… of Export PDF) goes back to
// it with the file picked ("" for none); false: the picker is not one of those.
@(private = "file")
picker_back :: proc(kind: Dialog_Kind, path: string) -> bool {
	dl := &app.dlg
	#partial switch kind {
	case .Pick_Datasheet:
		if len(path) > 0 do pref_put("datasheet-dir", dir_name(path))
		datasheet_back(path)
		return true
	case .Export_Pdf:
		if len(path) > 0 {
			set_str(&dl.pdf.path, path)
			set_str(&dl.files.replace, path) // (asked for, when it is there)
		}
		pdf_options_back()
		return true
	}
	return false
}

@(private = "file")
pdf_options_back :: proc() {
	app.dlg.kind = .Pdf_Options
	app.dlg.first_frame = false
	ui.focus = 0
}

// File › Export PDF: what goes into it (a part that cannot, greyed with why), the colours, the
// paper and where (the results folder unless the user says otherwise).
@(private = "file")
draw_pdf_options :: proc(d: ^Doc) {
	dl := &app.dlg
	b := dialog_frame(700, 660)
	title(&b, "Export PDF")
	bot := cut_bottom(&b, fs() + 16)
	any := false
	for p in Pdf_Part {
		why := pdf_part_missing(d, p)
		on := p in dl.pdf.options.parts && len(why) == 0
		any ||= on
		if checkbox(tcat("dlg.pdf.", PDF_PART_KEY[p]), row(&b), PDF_PART_NAME[p], &on, len(why) == 0) {
			if on do dl.pdf.options.parts += {p}
			else do dl.pdf.options.parts -= {p}
		}
		if len(why) > 0 {
			// why, under the part's name
			r := cut_top(&b, fs(0.9) + 6)
			draw_text(why, r.x + fs(1.05) + 10, r.y - 4, th.muted, fs(0.9))
		}
	}
	cut_top(&b, 8)
	r := row(&b)
	label_col(&r, "Colours")
	ci := 1 if dl.pdf.options.theme else 0
	if segmented("dlg.pdf.colours", r, {"White page", tcat("Theme: ", th.name)}, &ci) do dl.pdf.options.theme = ci == 1
	r = row(&b)
	label_col(&r, "Paper")
	pi := 1 if dl.pdf.options.letter else 0
	if segmented("dlg.pdf.paper", r, {"A4", "Letter"}, &pi) do dl.pdf.options.letter = pi == 1
	cut_top(&b, 8)
	r = row(&b)
	label_col(&r, "Save to", tip = "A file or a folder; empty: the results folder")
	if button("dlg.pdf.browse", cut_right(&r, 100 * ui_scale), "Browse…") do dialog_open(.Export_Pdf)
	cut_right(&r, 6)
	text_field("dlg.pdf.path", r, &dl.pdf.path, base_name(pdf_default_path(d)))
	if dl.kind != .Pdf_Options do return // Browse… opened the picker
	res := buttons(&bot, "Export", true, any)
	if res < 0 do dialog_close()
	if res > 0 {
		pdf_options_save(dl.pdf.options)
		p := pdf_path_of(d, dl.pdf.path)
		// (this schematic's last export, and a file Browse… asked about, are written again)
		if file_exists(p) && p != d.pdf_path && p != dl.files.replace {
			confirm_replace(p, pdf_options_write, pdf_options_back)
		} else do pdf_options_write()
	}
}

@(private = "file")
pdf_options_write :: proc() {
	d, dl := doc(), &app.dlg
	p := pdf_path_of(d, dl.pdf.path)
	data, _ := pdf_export(d, dl.pdf.options)
	ok := write_text(p, string(data))
	if ok do set_str(&d.pdf_path, p)
	dialog_close()
	file_written("Export PDF", p, ok, "PDF written to ")
}

// How subcircuit sub's ports meet the symbol's pins, or what is wrong with the pin map or the Lua
// code; "" when each port's pin has its name.
@(private = "file")
part_ports_text :: proc(sub: ^Lib_Entry, sym: ^Symbol, pinmap: string) -> (text: string, is_err: bool) {
	tc: Comp
	tc.attrs = make([dynamic]Attr, context.temp_allocator)
	if len(strings.trim_space(pinmap)) > 0 do append(&tc.attrs, Attr{"pinmap", pinmap})
	order, err := subckt_pin_map(sub, sym, &tc)
	if len(err) > 0 do return err, true
	if entry_is_lua(sub) {
		entry_load(sub)
		if ch := lua_check(sub.text, tcat(sub.shown, ".lua")); len(ch.err) > 0 do return ch.err, true
	}
	parts := make([dynamic]string, context.temp_allocator)
	same := true
	for k, i in order {
		pn, pin := sub.ports[i], sym.pins[k].name
		if !strings.equal_fold(pn, pin) do same = false
		if sub.pins[i] != pn do pn = tcat(pn, " (", sub.pins[i], ")")
		append(&parts, tcat(pn, " = ", pin))
	}
	if same do return "", false
	return tcat("Ports: ", strings.join(parts[:], ",  ", context.temp_allocator)), false
}

@(private = "file")
pin_names_of :: proc(sym: ^Symbol) -> string {
	n := make([dynamic]string, context.temp_allocator)
	for p in sym.pins do append(&n, p.name)
	return strings.join(n[:], " ", context.temp_allocator)
}

// ---------------------------------------------------------------------------
// View › Appearance: UI scale and text sizes, shown at once, written to settings.edn on OK

@(private = "file")
Appearance :: struct {
	scale:                    f32, // 0: automatic
	font, text, wfont:        f32,
	orig_scale, orig_ui:      f32, // to go back to on Cancel
	orig_font, orig_text, orig_wfont: f32,
}

@(private = "file")
ap: Appearance

@(private = "file")
SCALES := [?]f32{0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3}

@(private = "file")
appearance_open :: proc() {
	ap = {scale = S.scale, font = S.font_size, text = S.text_size, wfont = S.w_font_size}
	ap.orig_scale, ap.orig_ui = S.scale, ui_scale
	ap.orig_font, ap.orig_text, ap.orig_wfont = S.font_size, S.text_size, S.w_font_size
}

// The choices shown now, everywhere (not saved yet).
@(private = "file")
appearance_preview :: proc() {
	ui_scale = ap.scale if ap.scale > 0 else default_ui_scale()
	S.font_size, S.text_size, S.w_font_size = ap.font, ap.text, ap.wfont
	for d in app.docs do wave_mark_dirty(&d.wave)
}

@(private = "file")
appearance_restore :: proc() {
	S.scale = ap.orig_scale
	ui_scale = ap.orig_ui
	S.font_size, S.text_size, S.w_font_size = ap.orig_font, ap.orig_text, ap.orig_wfont
	for d in app.docs do wave_mark_dirty(&d.wave)
}

// "−  14 px  +" with the value kept between lo and hi; true when it changed.
@(private = "file")
stepper :: proc(id: string, r: Rect, v: ^f32, lo, hi: f32) -> bool {
	r := r
	bw := fs() + 18
	changed := false
	if button(tcat(id, ".minus"), cut_left(&r, bw), "−", v^ > lo) {v^ = max(lo, v^ - 1); changed = true}
	t := fmt.tprintf("%g px", v^)
	vr := cut_left(&r, text_w("00 px") + 28)
	text_in(vr, t, th.fg, 1, 0, 0)
	if button(tcat(id, ".plus"), cut_left(&r, bw), "+", v^ < hi) {v^ = min(hi, v^ + 1); changed = true}
	return changed
}

@(private = "file")
draw_appearance :: proc() {
	b := dialog_frame(560, 260)
	title(&b, "Appearance")
	changed := false
	// UI scale
	auto := default_ui_scale()
	items := make([dynamic]string, context.temp_allocator)
	values := make([dynamic]f32, context.temp_allocator)
	append(&items, fmt.tprintf("Automatic (%d %%, from the monitor)", int(math.round(auto * 100))))
	append(&values, 0)
	for x in SCALES {
		append(&items, fmt.tprintf("%d %%", int(math.round(x * 100))))
		append(&values, x)
	}
	sel := -1
	for x, i in values do if abs(x - ap.scale) < 0.001 do sel = i
	if sel < 0 {
		// set by hand to another value
		append(&items, fmt.tprintf("%d %%", int(math.round(ap.scale * 100))))
		append(&values, ap.scale)
		sel = len(values) - 1
	}
	r := row(&b)
	label_col(&r, "UI scale", 170)
	if combo("dlg.ap.scale", cut_left(&r, 300 * ui_scale), items[:], &sel) {
		ap.scale = values[sel]
		changed = true
	}
	r = row(&b)
	label_col(&r, "Menus and dialogs", 170)
	if stepper("dlg.ap.font", r, &ap.font, 8, 40) do changed = true
	r = row(&b)
	label_col(&r, "Schematic text", 170)
	if stepper("dlg.ap.text", r, &ap.text, 6, 60) do changed = true
	r = row(&b)
	label_col(&r, "Waveform text", 170)
	if stepper("dlg.ap.wfont", r, &ap.wfont, 6, 40) do changed = true
	if changed do appearance_preview()
	bot := cut_bottom(&b, fs() + 16)
	if button("dlg.ap.reset", cut_left(&bot, text_w("Defaults") + 30), "Defaults") {
		ap.scale, ap.font, ap.text, ap.wfont = 0, 14, 14, 12
		appearance_preview()
	}
	res := buttons(&bot)
	if res < 0 {
		appearance_restore()
		dialog_close()
		return
	}
	if res > 0 {
		set := [?][3]string {
			{"ui", "scale", ":auto" if ap.scale <= 0 else fmt.tprintf("%g", ap.scale)},
			{"ui", "font-size", fmt.tprintf("%g", ap.font)},
			{"schematic", "text-size", fmt.tprintf("%g", ap.text)},
			{"waveform", "font-size", fmt.tprintf("%g", ap.wfont)},
		}
		for x in set {
			if err := settings_set(x[0], x[1], x[2]); len(err) > 0 {
				message("Appearance", err)
				return
			}
		}
		dialog_close()
		status(tcat("appearance saved in ", settings_path))
	}
}

// Rows of parameter fields the part dialog shows at once (two to a row); more scroll.
@(private = "file")
SP_ROWS_SHOWN :: 8

// Named values in cols columns, each a label (label_w wide) and a field with its hint; more
// than max_rows rows are scrolled to. tips: what each is, shown over its label. Whether one
// changed.
@(private = "file")
param_grid :: proc(
	b: ^Rect, id: string, cols: int, label_w: f32, max_rows: int, labels, vals, hints: []string, tips: []string = nil,
) -> (changed: bool) {
	rows := (len(labels) + cols - 1) / cols
	shown := min(rows, max_rows)
	row_h := fs() + 20
	scroll_id := tcat(id, ".scroll")
	area := cut_top(b, f32(shown) * row_h)
	sc := scroll_begin(scroll_id, area) if rows > shown else 0
	ab := Rect{area.x, area.y - sc, area.w - (12 * ui_scale if rows > shown else 0), f32(rows) * row_h}
	for k in 0 ..< rows {
		r := row(&ab)
		if r.y + r.h < area.y || r.y > area.y + area.h do continue // out of view
		w := (r.w - 12 * f32(cols - 1)) / f32(cols)
		for col in 0 ..< cols {
			i := k * cols + col
			if i >= len(labels) do break
			cell := cut_left(&r, w)
			cut_left(&r, 12)
			field := label_col(&cell, labels[i], label_w, tips[i] if i < len(tips) else "")
			if text_field(tcat(id, itoa(i)), field, &vals[i], hints[i]) do changed = true
		}
	}
	if rows > shown do scroll_end(scroll_id, area, f32(rows) * row_h)
	return
}

// The part dialog's parameter fields for subcircuit or Verilog-A module e: each parameter as value has it
// ("uopamp2 Avol=2Meg"), else the subcircuit's default. e nil: none.
part_params_load :: proc(e: ^Lib_Entry, value: string) {
	dl := &app.dlg
	for s in dl.part.sp_keys do delete(s)
	for s in dl.part.sp_defs do delete(s)
	for s in dl.part.sp_vals do delete(s)
	for s in dl.part.sp_tips do delete(s)
	clear(&dl.part.sp_tips)
	clear(&dl.part.sp_keys)
	clear(&dl.part.sp_defs)
	clear(&dl.part.sp_vals)
	set_str(&dl.part.sp_model, e.name if e != nil else "")
	if e == nil do return
	for p in entry_params(e) {
		v, has := value_field(value, p.name)
		append(&dl.part.sp_tips, strings.clone(p.tip))
		append(&dl.part.sp_keys, strings.clone(p.name))
		append(&dl.part.sp_defs, strings.clone(p.def))
		append(&dl.part.sp_vals, strings.clone(v if has else p.def))
	}
}

// The value with the parameter fields in it: its model name, then each parameter it already
// names or that differs from the default, in the subcircuit's order; other words as they were.
part_params_value :: proc(value: string) -> string {
	dl := &app.dlg
	f := strings.fields(value, context.temp_allocator)
	if len(f) == 0 do return value
	out := make([dynamic]string, context.temp_allocator)
	append(&out, f[0])
	for k, i in dl.part.sp_keys {
		v := strings.trim_space(dl.part.sp_vals[i])
		// emptied: out of the value, the model's default again (not written: the schematic shows
		// only what differs)
		if len(v) == 0 do continue
		_, named := value_field(value, k)
		if named || !same_number(v, dl.part.sp_defs[i]) do append(&out, tcat(k, "=", v))
	}
	// words that are no parameter of it ("pinmap", a typo): kept
	other: for w in f[1:] {
		eq := strings.index_byte(w, '=')
		if eq > 0 do for k in dl.part.sp_keys do if strings.equal_fold(w[:eq], k) do continue other
		append(&out, w)
	}
	return strings.join(out[:], " ", context.temp_allocator)
}

// Two values the same number ("25m" and "0.025"), or the same text.
@(private = "file")
same_number :: proc(a, b: string) -> bool {
	x, ok1 := parse_eng(a)
	y, ok2 := parse_eng(b)
	if ok1 && ok2 do return abs(x - y) <= 1e-12 * max(abs(x), abs(y))
	return strings.equal_fold(a, b)
}
