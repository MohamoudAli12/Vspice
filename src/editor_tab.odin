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

import "core:log"

// The editors that open in a tab of their own beside the schematics (the symbol editor, the
// datasheet model editor): what each has (Editor_Tab, embedded in its state with `using`) and
// what is the same for all — the tab, its title and tooltip, closing with unsaved changes (a
// second click discards them), Save and Close from the menus and keys, the message line.

Editor_Tab :: struct {
	active:  bool, // open (its tab is there)
	shown:   bool, // its tab is the current one (the schematic tabs stay beside it)
	dirty:   bool,
	confirm: string, // an action waiting for a second click: "close", "replace" … (a literal)
	msg:     string, // the editor's message (heap)
	msg_err: bool,
}

Editor_Kind :: enum {Symbol, Datasheet}

// What an editor does that the tab needs.
Editor_Def :: struct {
	tab:   ^Editor_Tab,
	name:  string, // "the symbol editor", in the log
	title: proc() -> string, // the tab's
	tip:   proc() -> string, // its tooltip
	draw:  proc(r: Rect),
	save:  proc() -> bool,
	close: proc(), // closes it (frees it); the changes are gone
}

editor_def :: proc(k: Editor_Kind) -> Editor_Def {
	switch k {
	case .Symbol: return {&symed.tab, "the symbol editor", symed_title, symed_tip, symed_draw, symed_save, symed_close}
	case .Datasheet: return {&dsed.tab, "the datasheet model editor", dsed_title, dsed_tip, dsed_draw, dsed_save, dsed_close}
	}
	return {}
}

editor_tabs_hide :: proc() {
	for k in Editor_Kind do editor_def(k).tab.shown = false
}

// An editor's tab brought to the front (the schematics' and the other editors' behind).
editor_tab_show :: proc(k: Editor_Kind) {
	editor_tabs_hide()
	editor_def(k).tab.shown = true
}

// The editor whose tab is the current one.
editor_shown :: proc() -> (Editor_Kind, bool) {
	for k in Editor_Kind do if t := editor_def(k).tab; t.active && t.shown do return k, true
	return {}, false
}

editor_tab_shown :: proc() -> bool {
	_, ok := editor_shown()
	return ok
}

editor_msg :: proc(t: ^Editor_Tab, m: string, err := false) {
	set_str(&t.msg, m)
	t.msg_err = err
	if err do status(m, true)
}

// Close (its button, its tab's ×, File › Close, Ctrl+W): with unsaved changes it is shown and
// asks first (its Close button becomes "Discard changes"). true when it closed.
editor_request_close :: proc(k: Editor_Kind) -> bool {
	e := editor_def(k)
	if e.tab.dirty && e.tab.confirm != "close" {
		editor_tab_show(k)
		e.tab.confirm = "close"
		editor_msg(e.tab, "Unsaved changes: Save, or click Discard changes to close without saving.", true)
		return false
	}
	discarded := e.tab.dirty
	e.close()
	if discarded do status(tcat("closed ", e.name, " without saving"))
	return true
}

// What an editor's close leaves of its tab: nothing (its message freed).
editor_tab_free :: proc(t: ^Editor_Tab) {
	delete(t.msg)
	t^ = {}
}

// A button in an editor's bar, from its left or its right end.
bar_button :: proc(r: ^Rect, id, label: string, right := false, enabled := true, tip := "", col: Color = {}, selected := false) -> bool {
	w := text_w(label) + 24
	b := cut_right(r, w) if right else cut_left(r, w)
	return tool_button(id, r_inset(b, 3), label, enabled, selected, tip, col)
}

// The bar's right end, the same in every editor: Close (Discard changes when it asks), Save.
// true when the editor closed (draw nothing more of it).
editor_bar_end :: proc(k: Editor_Kind, r: ^Rect, save_tip := "Ctrl+S") -> bool {
	e := editor_def(k)
	closing := e.tab.confirm == "close"
	if bar_button(r, tcat("editor.close.", itoa(int(k))), "Discard changes" if closing else "Close", true, true, "Ctrl+W", th.err if closing else {}) {
		if editor_request_close(k) do return true
	}
	if bar_button(r, tcat("editor.save.", itoa(int(k))), "Save", true, true, save_tip, th.accent) do e.save()
	return false
}

// The editor's message in r (wrapped); its height.
draw_editor_msg :: proc(t: ^Editor_Tab, r: Rect, ok_col: Color) -> f32 {
	if len(t.msg) == 0 do return 0
	return draw_wrapped(t.msg, r, th.err if t.msg_err else ok_col, fs(0.9))
}

// The keys every editor has: Ctrl+S saves, Ctrl+W closes.
editor_keys :: proc(k: Editor_Kind) {
	if !ui.ctrl do return
	if key_pressed(.S) do editor_def(k).save()
	if key_pressed(.W) do editor_request_close(k)
}

// The editors' tabs, after the schematics': x moves past them.
draw_editor_tabs :: proc(r: Rect, x: ^f32) {
	for k in Editor_Kind {
		e := editor_def(k)
		if !e.tab.active do continue
		title := tcat(e.title(), " •" if e.tab.dirty else "")
		xs := max(fs() + 4, 18)
		w := min(text_w(title) + xs + 26 * ui_scale, 260 * ui_scale)
		tr := Rect{x^, r.y + 3, w, r.h - 3}
		sel := e.tab.shown
		h := hover(tr)
		if sel do fill_round(tr, th.bg, 5)
		else if h do fill_round(tr, th.hover, 5)
		text_in({tr.x, tr.y, tr.w - xs - 4, tr.h}, fit_text(title, tr.w - xs - 16 * ui_scale), th.fg if sel else th.muted, 0, 0, 10 * ui_scale)
		xr := Rect{tr.x + tr.w - xs - 4, tr.y + (tr.h - xs) / 2, xs, xs}
		if tool_button(tcat("tab.x.editor.", itoa(int(k))), xr, "×") || (h && ui.pressed[2]) {
			editor_request_close(k)
			return
		}
		if h && ui.pressed[0] && !r_contains(xr, ui.mouse) do editor_tab_show(k)
		if h do tooltip(id_of(tcat("tab.editor.", itoa(int(k)))), e.tip())
		x^ += w + 2
	}
}

// Leaving the editors for a schematic tab: they stay open in theirs (the log says so).
editor_tabs_leave :: proc(to: string) {
	if k, ok := editor_shown(); ok do log.infof("tab: %s (%s stays open in its tab)", to, editor_def(k).name)
	editor_tabs_hide()
}
