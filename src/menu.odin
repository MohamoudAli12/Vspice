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

import "core:mem"
import "core:mem/virtual"
import "core:strings"

// Menus: each item with what picking it does beside its text. The menu open keeps its items (ui.menu),
// so a pick does what the item clicked says, whatever its place in the menu. The menu bar's menus, their
// submenus and the right-click menus are all made of these.

Menu_Entry :: struct {
	item:   string, // as the menu draws it: "-" a line, "~" disabled, "✓ " checked, then "\t" and the keys
	action: string, // the action it runs (run_action), or else
	pick:   proc(arg: string), // what it does, with arg, or else
	arg:    string,
	sub:    []Menu_Entry, // the items of the submenu it opens
}

// The items of the menu opened last, in memory of their own.
Open_Menu :: struct {
	id:      u64,
	entries: []Menu_Entry,
	arena:   virtual.Arena,
	ready:   bool,
}

// An action, with its keys; checked: a tick before it; enabled false: greyed out.
menu_act :: proc(items: ^[dynamic]Menu_Entry, label, action: string, checked := false, enabled := true) {
	append(items, Menu_Entry{item = menu_text_for(label, action, checked, enabled), action = action})
}

// An item that is no action, but does pick with arg. keys: the action that does the same from the
// keyboard, whose keys the item shows ("": none).
menu_other :: proc(
	items: ^[dynamic]Menu_Entry, label: string, pick: proc(arg: string), arg := "", keys := "", checked := false,
	enabled := true,
) {
	append(items, Menu_Entry{item = menu_text_for(label, keys, checked, enabled), pick = pick, arg = arg})
}

menu_sub :: proc(items: ^[dynamic]Menu_Entry, label: string, sub: []Menu_Entry) {
	append(items, Menu_Entry{item = tcat(label, "\t▸"), sub = sub})
}

menu_line :: proc(items: ^[dynamic]Menu_Entry) {append(items, Menu_Entry{item = "-"})}

@(private = "file")
menu_text_for :: proc(label, action: string, checked, enabled: bool) -> string {
	t := tcat("✓ ", label) if checked else label
	if len(action) > 0 do t = action_item(t, action)
	return t if enabled else tcat("~", t)
}

// The items' texts, as the popup draws them.
menu_texts :: proc(entries: []Menu_Entry) -> []string {
	items := make([]string, len(entries), context.temp_allocator)
	for e, i in entries do items[i] = e.item
	return items
}

// Opens a menu at x, y. What is picked is done by menu_run with the same id.
menu_open :: proc(id_s: string, x, y: f32, entries: []Menu_Entry) {
	m := &ui.menu
	if !m.ready {
		_ = virtual.arena_init_growing(&m.arena)
		m.ready = true
	}
	texts := menu_texts(entries)
	virtual.arena_free_all(&m.arena)
	m.id = id_of(id_s)
	m.entries = entries_clone(entries, virtual.arena_allocator(&m.arena))
	open_menu(id_s, x, y, texts)
}

@(private = "file")
entries_clone :: proc(entries: []Menu_Entry, a: mem.Allocator) -> []Menu_Entry {
	out := make([]Menu_Entry, len(entries), a)
	for e, i in entries {
		out[i] = {strings.clone(e.item, a), strings.clone(e.action, a), e.pick, strings.clone(e.arg, a), nil}
		if e.sub != nil do out[i].sub = entries_clone(e.sub, a)
	}
	return out
}

// The submenu of item i of the popup open (nil: it has none, or the popup is no menu of entries).
menu_sub_of :: proc(i: int) -> []Menu_Entry {
	m := &ui.menu
	if ui.popup_id != m.id || i < 0 || i >= len(m.entries) do return nil
	return m.entries[i].sub
}

// Does what was picked in the menu since the last frame; true when something was. valid false: what
// the menu was about is gone, and the pick is dropped.
menu_run :: proc(id_s: string, valid := true) -> bool {
	i := menu_result(id_s)
	m := &ui.menu
	if i < 0 || !valid || m.id != id_of(id_s) || i >= len(m.entries) do return false
	e := m.entries[i]
	if e.sub != nil {
		if ui.sub_result < 0 || ui.sub_result >= len(e.sub) do return false
		e = e.sub[ui.sub_result]
	}
	menu_do(e)
	return true
}

// Does what an item does.
menu_do :: proc(e: Menu_Entry) {
	// (copies: it may open another menu, which frees this one's items)
	if e.pick != nil do e.pick(strings.clone(e.arg, context.temp_allocator))
	else if len(e.action) > 0 do run_action(strings.clone(e.action, context.temp_allocator))
}

// The item of a label (without its marks and keys).
menu_find :: proc(entries: []Menu_Entry, label: string) -> (Menu_Entry, bool) {
	for e in entries {
		l, _ := menu_split(e.item)
		if strings.trim_left(l, "✓ ~") == label do return e, true
	}
	return {}, false
}
