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

// The editors that open in tabs beside the schematics (the symbol editor, the datasheet model
// editor), any number of each: what each has (Editor_Tab, the first field of its state, with
// `using`) and what is the same for all — the open ones, the tab, its title and tooltip, closing
// with unsaved changes (the schematics' dialog asks), Save and Close from the menus and keys,
// the message line.

Editor_Tab :: struct {
	kind:    Editor_Kind,
	id:      int, // of this tab alone: its fields' ids (id_of) are its own
	active:  bool, // open (its tab is there)
	shown:   bool, // its tab is the current one (the schematic tabs stay beside it)
	dirty:   bool,
	msg:     string, // the editor's message (heap)
	msg_err: bool,
}

Editor_Kind :: enum {Symbol, Datasheet}

// The open editors, in their tabs' order.
editors: [dynamic]^Editor_Tab

// What an editor does that the tab needs. Its code works on the current one of its kind (symed,
// dsed): use makes a tab that one.
Editor_Def :: struct {
	name:  string, // "the symbol editor", in the log
	use:   proc(t: ^Editor_Tab),
	title: proc(t: ^Editor_Tab) -> string, // the tab's
	tip:   proc(t: ^Editor_Tab) -> string, // its tooltip
	draw:  proc(r: Rect),
	save:  proc() -> bool,
	close: proc(), // frees the current one, then none is; the changes are gone
}

editor_def :: proc(k: Editor_Kind) -> Editor_Def {
	switch k {
	case .Symbol: return {"the symbol editor", symed_use, symed_title, symed_tip, symed_draw, symed_save, symed_close}
	case .Datasheet:
		return {"the datasheet model editor", dsed_use, dsed_title, dsed_tip, dsed_draw, dsed_save, dsed_close}
	}
	return {}
}

// A new editor's tab, after the others and in front.
editor_tab_add :: proc(t: ^Editor_Tab, k: Editor_Kind) {
	@(static) last_id: int
	last_id += 1
	t.kind, t.id, t.active = k, last_id, true
	append(&editors, t)
	editor_tab_show(t)
}

editor_tabs_hide :: proc() {
	for t in editors do t.shown = false
}

// An editor's tab brought to the front (the schematics' and the other editors' behind).
editor_tab_show :: proc(t: ^Editor_Tab) {
	editor_tabs_hide()
	t.shown = true
	editor_def(t.kind).use(t)
}

// The editor whose tab is the current one.
editor_shown :: proc() -> (^Editor_Tab, bool) {
	for t in editors do if t.shown do return t, true
	return nil, false
}

editor_tab_shown :: proc() -> bool {
	_, ok := editor_shown()
	return ok
}

// The editor shown drawn in r. Its fields' ids are its own: what is typed in one tab's field
// never ends in the same field of another.
editor_draw :: proc(t: ^Editor_Tab, r: Rect) {
	ui.id_scope = t.id
	editor_def(t.kind).draw(r)
	ui.id_scope = 0
}

editor_msg :: proc(t: ^Editor_Tab, m: string, err := false) {
	set_str(&t.msg, m)
	t.msg_err = err
	if err do status(m, true)
}

// Close (its button, its tab's ×, File › Close, Ctrl+W): with unsaved changes it is shown and
// the dialog asks first (draw_confirm_close). true when it closed.
editor_request_close :: proc(t: ^Editor_Tab) -> bool {
	if t.dirty {
		editor_tab_show(t)
		dialog_open(.Confirm_Close)
		return false
	}
	editor_close(t)
	return true
}

// Closes an editor, its unsaved changes gone.
editor_close :: proc(t: ^Editor_Tab) {
	e := editor_def(t.kind)
	if t.dirty do status(tcat("closed ", e.name, " without saving"))
	for x, i in editors do if x == t {
		ordered_remove(&editors, i)
		break
	}
	e.use(t)
	e.close()
	// one behind the shown tab closed: that one is the current one again
	if s, ok := editor_shown(); ok do editor_def(s.kind).use(s)
}

// What an editor's close leaves of its tab: nothing (its message freed).
editor_tab_free :: proc(t: ^Editor_Tab) {
	delete(t.msg)
	t^ = {}
}

// A button in an editor's bar, from its left or its right end.
bar_button :: proc(
	r: ^Rect, id, label: string, right := false, enabled := true, tip := "", col: Color = {}, selected := false,
) -> bool {
	w := text_w(label) + 24
	b := cut_right(r, w) if right else cut_left(r, w)
	return tool_button(id, r_inset(b, 3), label, enabled, selected, tip, col)
}

// The bar's background, and its left margin.
editor_bar_begin :: proc(r: ^Rect) {
	fill(r^, th.bar)
	line(r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h - 1, th.border)
	cut_left(r, 6)
}

// The bar's right end, the same in every editor: Close, Save.
// true when the editor closed (draw nothing more of it).
editor_bar_end :: proc(t: ^Editor_Tab, r: ^Rect, save_tip := "Ctrl+S") -> bool {
	if bar_button(r, "editor.close", "Close", true, true, "Ctrl+W") && editor_request_close(t) do return true
	if bar_button(r, "editor.save", "Save", true, true, save_tip, th.accent) do editor_def(t.kind).save()
	return false
}

// The editor's message in r (wrapped); its height.
draw_editor_msg :: proc(t: ^Editor_Tab, r: Rect, ok_col: Color) -> f32 {
	if len(t.msg) == 0 do return 0
	return draw_wrapped(t.msg, r, th.err if t.msg_err else ok_col, fs(0.9))
}

// The keys every editor has: Ctrl+S saves, Ctrl+W closes.
editor_keys :: proc(t: ^Editor_Tab) {
	if !ui.ctrl do return
	if key_pressed(.S) do editor_def(t.kind).save()
	if key_pressed(.W) do editor_request_close(t)
}

// The editors' tabs, after the schematics': x moves past them.
draw_editor_tabs :: proc(r: Rect, x: ^f32) {
	for t in editors {
		e := editor_def(t.kind)
		title := tcat(e.title(t), " •" if t.dirty else "")
		switch tab_item(tcat("tab.editor.", itoa(t.id)), r, x, title, t.shown, e.tip(t)) {
		case .Close:
			editor_request_close(t)
			return
		case .Open:
			editor_tab_show(t)
		case .None:
		}
	}
}

// Leaving the editors for a schematic tab: they stay open in theirs (the log says so).
editor_tabs_leave :: proc(to: string) {
	if t, ok := editor_shown(); ok do log.infof("tab: %s (%s stays open in its tab)", to, editor_def(t.kind).name)
	editor_tabs_hide()
}
