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
import "core:strings"

// Which entries of a model file are its parts (model_parts.odin), said in the window: a list to
// tick, for one file (at its import, or from the model table), and the list of the files to check.

@(private = "file")
Parts_Row :: struct {
	name, label: string, // the entry's name; what is shown
	on:          bool,
}

@(private = "file")
pd: struct {
	file:   string, // the library file's path
	note:   string,
	rows:   [dynamic]Parts_Row,
	back:   Dialog_Kind, // what opened the list, shown again after it
	// an import waiting for the answer
	import_path: string, // "": the file is in the library
	repair: bool,
	// the files to check
	files:  [dynamic]Parts_Row,
	opener: Dialog_Kind, // what opened their list
}

@(private = "file")
rows_clear :: proc(rows: ^[dynamic]Parts_Row) {
	for r in rows {
		delete(r.name)
		delete(r.label)
	}
	clear(rows)
}

// Shows a dialog in place of the one shown now, in the same window.
@(private = "file")
dialog_swap :: proc(k: Dialog_Kind) {
	app.dlg.kind, app.dlg.first_frame = k, true
	ui.focus, ui.active, ui.pressed[0] = 0, 0, false
}

@(private = "file")
parts_pick_show :: proc(f: ^Parts_File) {
	rows_clear(&pd.rows)
	set_str(&pd.file, f.path)
	// what the rules list first, then the blocks
	for blocks in ([?]bool{false, true}) do for e in f.entries do if e.rule_private == blocks {
		name := entry_own_name(e)
		append(&pd.rows, Parts_Row{
			name = strings.clone(e.name), label = fmt.aprintf("%s    %s", name, entry_what(e)),
			on = !e.private if f.state == .Clear else entry_likely_part(e),
		})
	}
	note := "Unticked entries stay hidden, but still work inside the file."
	if f.state == .No_Part {
		note = tcat("It has only blocks that parts are built of, so it may be incomplete. ", note)
	}
	set_str(&pd.note, note)
	ui.scroll[id_of("parts.rows")] = 0
}

// An import of a file whose parts are not certain: the user ticks them, then it is imported.
parts_pick_import :: proc(f: ^Parts_File, path: string, repair: bool) {
	parts_pick_show(f)
	set_str(&pd.import_path, path)
	pd.repair, pd.back = repair, .None
	dialog_open(.Parts_Pick)
}

// The parts of a file in the library; back: the dialog shown again after it.
parts_pick_open :: proc(file: string, back: Dialog_Kind) {
	f := parts_file_find(file)
	if f == nil {
		status(tcat("no file ", file, " in the libraries"), true)
		return
	}
	parts_pick_show(f)
	set_str(&pd.import_path, "")
	pd.back = back
	dialog_swap(.Parts_Pick)
}

// The files whose parts are not certain, and those the user chose for; back: as parts_pick_open.
parts_review_open :: proc(back := Dialog_Kind.None) {
	pd.opener = back
	review_load()
	if back == .None do dialog_open(.Parts_Review)
	else do dialog_swap(.Parts_Review)
}

@(private = "file")
review_load :: proc() {
	rows_clear(&pd.files)
	for chosen in ([?]bool{false, true}) do for &f in parts_files(check = true) {
		if (f.state == .Clear) != chosen do continue
		what := strings.builder_make(context.temp_allocator)
		if chosen {
			hidden := 0
			for e in f.entries do if entry_hidden(e) do hidden += 1
			fmt.sbprintf(&what, "chosen by you, %d hidden", hidden)
		} else {
			strings.write_string(&what, PARTS_STATE_TEXT[f.state])
			listed := 0
			for e in f.entries do if !e.private {
				if listed == 4 {
					strings.write_string(&what, ", …")
					break
				}
				strings.write_string(&what, ": " if listed == 0 else ", ")
				strings.write_string(&what, entry_own_name(e))
				listed += 1
			}
		}
		append(&pd.files, Parts_Row{name = strings.clone(f.path), label = strings.clone(strings.to_string(what))})
	}
}

// Leaves the tick list for the dialog that opened it. A message shown meanwhile stays.
@(private = "file")
pick_back :: proc() {
	if app.dlg.kind != .None && app.dlg.kind != .Parts_Pick do return
	if pd.back == .Parts_Review do review_load()
	if pd.back == .None do dialog_close()
	else do dialog_swap(pd.back)
}

@(private = "file")
pick_done :: proc(d: ^Doc) {
	parts := make([dynamic]string, context.temp_allocator)
	for r in pd.rows do if r.on do append(&parts, r.name)
	if len(pd.import_path) > 0 {
		path := strings.clone(pd.import_path, context.temp_allocator)
		f, ok := import_preview(path, pd.repair)
		e := tcat("cannot read ", path)
		if ok do _, e = parts_choice_save(&f, parts[:])
		if len(e) > 0 {
			message("Import SPICE model", e)
			return
		}
		parts_choices_load() // the import makes the symbols by them
		dialog_close()
		import_model_finish(d, path, pd.repair)
		return
	}
	f := parts_file_find(pd.file)
	e := parts_choice_set(f, parts[:]) if f != nil else tcat("no file ", pd.file, " in the libraries")
	if len(e) > 0 {
		message("Parts of a model file", e)
		return
	}
	library_reload()
	status(fmt.tprintf("%s: %d part(s)", base_name(pd.file), len(parts)))
	pick_back()
}

draw_parts_pick :: proc(d: ^Doc) {
	importing := len(pd.import_path) > 0
	b := dialog_frame(720, 480)
	title(&b, tcat(base_name(pd.import_path if importing else pd.file), ": which of these are parts?"))
	draw_wrapped(pd.note, cut_top(&b, fs() * 2.6), th.muted)
	cut_top(&b, 6)
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	fill_round(b, th.input, 4)
	lr := r_inset(b, 6)
	ih := fs() + 12
	sc := scroll_begin("parts.rows", lr)
	for &r, i in pd.rows {
		rr := Rect{lr.x, lr.y + f32(i) * ih - sc, lr.w - 12, ih}
		if rr.y + ih < lr.y || rr.y > lr.y + lr.h do continue
		checkbox(tcat("parts.row.", itoa(i)), rr, fit_text(r.label, rr.w - fs() * 2), &r.on)
	}
	scroll_end("parts.rows", lr, f32(len(pd.rows)) * ih)
	if !importing && button("parts.forget", cut_left(&bot, text_w("Let Vspice decide") + 40), "Let Vspice decide",
			tip = "Forget your choice for this file") {
		if f := parts_file_find(pd.file); f != nil {
			if e := parts_choice_forget(f); len(e) > 0 {
				message("Parts of a model file", e)
				return
			}
			library_reload()
		}
		pick_back()
		return
	}
	switch buttons(&bot, "Import" if importing else "Save") {
	case 1: pick_done(d)
	case -1:
		if importing {
			app.import_for = -1
			status("import cancelled")
		}
		pick_back()
	}
}

draw_parts_review :: proc() {
	b := dialog_frame(860, 560)
	title(&b, "Parts of model files")
	draw_wrapped(
		"Files of your library whose parts are not certain, and those you chose for. Hidden entries are not " +
		"offered in the lists.",
		cut_top(&b, fs() * 2.6), th.muted,
	)
	cut_top(&b, 6)
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	fill_round(b, th.input, 4)
	lr := r_inset(b, 6)
	if len(pd.files) == 0 do text_in({lr.x, lr.y + 8, lr.w, fs() * 2}, "Nothing to check.", th.muted, 1)
	ih := fs() + 16
	bw := text_w("Review") + 32
	open := -1
	sc := scroll_begin("parts.files", lr)
	for r, i in pd.files {
		rr := Rect{lr.x, lr.y + f32(i) * ih - sc, lr.w - 14, ih}
		if rr.y + ih < lr.y || rr.y > lr.y + lr.h do continue
		br := cut_right(&rr, bw)
		if button(tcat("parts.file.", itoa(i)), {br.x, br.y + 2, br.w, br.h - 4}, "Review") do open = i
		nr := cut_left(&rr, rr.w * 0.42)
		text_in(nr, fit_text(base_name(r.name), nr.w - 12), th.fg, 0, 0, 6)
		text_in(rr, fit_text(r.label, rr.w - 12), th.muted, 0, 0, 6)
	}
	scroll_end("parts.files", lr, f32(len(pd.files)) * ih)
	if open >= 0 {
		parts_pick_open(pd.files[open].name, .Parts_Review)
		return
	}
	if buttons(&bot, "Close", false) != 0 {
		if pd.opener == .None do dialog_close()
		else do dialog_swap(pd.opener)
	}
}
