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

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

// File › Import › Multiple SPICE models…: many model files at once. The files picked in the
// file dialog (Import_Models) come here; the user says what to do with files that have faults
// Vspice can repair, then they are imported a few each frame (the window stays alive, Stop
// stops), the symbols written once at the end, as vspice --import-model a.lib b.lib … does.

Import_Many :: struct {
	files:          [dynamic]string,
	faults:         int, // Faults_Choice
	running, ended: bool,
	next:           int,
	done, symbols:  int,
	left_out:       [dynamic]string, // "file: why"
	unsure:         [dynamic]string, // the files imported whose parts are not certain, "file: why"
	batch:          Import_Batch,
	report:         string,
}

import_many: Import_Many

@(private = "file")
import_many_reset :: proc() {
	m := &import_many
	for f in m.files do delete(f)
	clear(&m.files)
	for f in m.left_out do delete(f)
	clear(&m.left_out)
	for f in m.unsure do delete(f)
	clear(&m.unsure)
	for x in m.batch.names do delete(x)
	for x in m.batch.texts do delete(x)
	clear(&m.batch.names)
	clear(&m.batch.texts)
	delete(m.report)
	m.report = ""
	m.running, m.ended = false, false
	m.next, m.done, m.symbols = 0, 0, 0
}

// The files picked: the dialog asks what to do with faults, then imports them.
import_many_start :: proc(paths: []string) {
	import_many_reset()
	for p in paths do append(&import_many.files, strings.clone(p))
	import_many.faults = int(Faults_Choice.Repair)
	dialog_open(.Import_Many)
}

// Imports files until the frame's time is used up; at the end the symbols are written and the
// library read again.
@(private = "file")
import_many_step :: proc() {
	m := &import_many
	start := time.tick_now()
	for m.next < len(m.files) && time.duration_milliseconds(time.tick_since(start)) < 25 {
		// what the file took of the temporary memory is given back; the frame's own stays
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		file := m.files[m.next]
		m.next += 1
		res, why := import_one_of_many(file, Faults_Choice(m.faults), &m.batch)
		if len(why) > 0 {
			append(&m.left_out, fmt.aprintf("%s: %s", base_name(file), why))
		} else {
			m.done += 1
			m.symbols += len(res.symbols)
			if res.state != .Clear {
				append(&m.unsure, fmt.aprintf("%s: %s", base_name(res.file), PARTS_STATE_NOTE[res.state]))
			}
		}
	}
	if m.next >= len(m.files) do import_many_finish()
}

// Quitting while files are imported: the ones copied keep their symbols (the rest are not).
import_many_quit :: proc() {
	m := &import_many
	if !m.running do return
	m.running = false
	if e := import_batch_write(&m.batch); len(e) > 0 do log.error(e)
}

@(private = "file")
import_many_finish :: proc() {
	m := &import_many
	m.running, m.ended = false, true
	if e := import_batch_write(&m.batch); len(e) > 0 {
		append(&m.left_out, strings.clone(tcat(e, " (the symbols of the files above are missing)")))
	}
	if m.done > 0 {
		library_reload()
	}
	b := strings.builder_make(context.temp_allocator)
	for list in ([?][dynamic]string{m.left_out, m.unsure}) do for l in list {
		strings.write_string(&b, l)
		strings.write_byte(&b, '\n')
	}
	m.report = strings.clone(strings.to_string(b))
	status(fmt.tprintf("imported %d file(s) (%d symbol(s)), %d not", m.done, m.symbols, len(m.files) - m.done))
}

// Lines of text scrolled by sc in r, those in view.
@(private = "file")
draw_lines :: proc(lines: []string, r: Rect, sc: f32, col: Color) -> (height: f32) {
	ih := fs() + 4
	for l, i in lines {
		y := r.y + f32(i) * ih - sc
		if y < r.y - ih || y > r.y + r.h do continue
		text_in(Rect{r.x, y, r.w, ih}, l, col, 0, 0, 20)
	}
	return f32(len(lines)) * ih + 6
}

draw_import_many :: proc() {
	m := &import_many
	dl := &app.dlg
	b := dialog_frame(760, 520)
	title(&b, fmt.tprintf("Import %d SPICE model files", len(m.files)))
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	switch {
	case !m.running && !m.ended:
		// what to do with faults, then Import
		draw_wrapped("Files with faults Vspice can repair:", cut_top(&b, fs() + 6), th.fg)
		cut_top(&b, 6)
		CHOICES :: [?]string{"Leave them out", "Repair the copies", "Import as they are"}
		names := CHOICES
		segmented("dlg.many.faults", cut_top(&b, fs() + 14), names[:], &m.faults)
		cut_top(&b, 8)
		// the files
		fill_round(b, th.input, 4)
		lr := r_inset(b, 6)
		sc := scroll_begin("dlg.many.files", lr)
		scroll_end("dlg.many.files", lr, draw_lines(m.files[:], lr, sc, th.fg))
		res := buttons(&bot, "Import", true, len(m.files) > 0)
		if !dl.first_frame && key_pressed(.ESCAPE) && ui.popup_id == 0 do res = -1
		if res < 0 {
			dialog_close()
			import_many_reset()
			status("import cancelled")
		} else if res > 0 {
			m.running = true
			idle_redraw_at(rl.GetTime())
		}
	case m.running:
		import_many_step()
		idle_redraw_at(rl.GetTime()) // the next files in the next frame
		cut_top(&b, 10)
		pr := cut_top(&b, fs() + 10)
		fill_round(pr, th.input, 4)
		f := f32(m.next) / f32(max(1, len(m.files)))
		fill_round(Rect{pr.x, pr.y, pr.w * f, pr.h}, th.accent, 4)
		cut_top(&b, 8)
		cur := base_name(m.files[min(m.next, len(m.files) - 1)]) if len(m.files) > 0 else ""
		text_in(cut_top(&b, fs() + 6), fmt.tprintf("%d of %d: %s", m.next, len(m.files), cur), th.fg, 0)
		text_in(
			cut_top(&b, fs() + 6),
			fmt.tprintf("imported %d (%d symbol(s)), left out %d", m.done, m.symbols, len(m.left_out)), th.muted, 0,
		)
		if button("dlg.many.stop", cut_right(&bot, 110 * ui_scale), "Stop") {
			// the files imported so far stay; their symbols are written
			resize(&m.files, m.next)
			import_many_finish()
		}
	case m.ended:
		summary := fmt.tprintf(
			"Imported %d of %d file(s): %d symbol(s), in the part picker under Imported.", m.done, len(m.files),
			m.symbols,
		)
		if len(m.left_out) > 0 do summary = tcat(summary, fmt.tprintf(" Left out %d:", len(m.left_out)))
		if len(m.unsure) > 0 {
			summary = tcat(summary, fmt.tprintf(" Of %d it is not certain which entries are parts:", len(m.unsure)))
		}
		draw_wrapped(summary, cut_top(&b, fs() * 3.6), th.fg)
		cut_top(&b, 6)
		review := false
		lines := make([dynamic]string, context.temp_allocator)
		append(&lines, ..m.left_out[:])
		append(&lines, ..m.unsure[:])
		if len(lines) > 0 {
			fill_round(b, th.input, 4)
			lr := r_inset(b, 6)
			sc := scroll_begin("dlg.many.out", lr)
			selectable_begin("dlg.many.sel", lr, sc, m.report)
			h := draw_lines(lines[:], lr, sc, th.warn)
			selectable_end()
			scroll_end("dlg.many.out", lr, h)
			if button("dlg.copy", cut_left(&bot, 100 * ui_scale), "Copy") {
				rl.SetClipboardText(cstr(m.report))
				status("copied")
			}
		}
		close := button("dlg.ok", cut_right(&bot, 110 * ui_scale), "Close", true, true)
		if len(m.unsure) > 0 {
			cut_right(&bot, 8)
			review = button("dlg.many.review", cut_right(&bot, text_w("Review parts…") + 40), "Review parts…")
		}
		if !dl.first_frame &&
				(key_pressed(.ENTER) || key_pressed(.KP_ENTER) || (key_pressed(.ESCAPE) && ui.popup_id == 0)) {
			close = true
		}
		if close || review {
			dialog_close()
			import_many_reset()
			if review do parts_review_open()
		}
	}
}
