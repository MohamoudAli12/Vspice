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

// The parts picker: every symbol drawn in a grid, grouped by category, with its name and
// shortcut under it; on tabs of their own, the Verilog-A devices (they run on VACASK only) and
// the Lua blocks (ngspice and VACASK). It lives in a window of its own (Place › Part…), or in a dialog when
// no window can be made. The models of the libraries are tiles by kind in their device's
// group ("Zener, 751 models" under Diodes): a click opens the model table, to pick one by its
// ratings. The symbols imports made for them are not tiles of their own.

// Categories in this order; any other category comes after them, alphabetically.
@(private = "file")
CATEGORY_ORDER := [?]string{
	"Passive", "Sources", "Diodes", "Transistors", "Amplifiers", "Digital", "Control", "Measurement", "Nets",
	"Subcircuits", "Imported",
}

@(private = "file")
category_rank :: proc(c: string) -> int {
	for x, i in CATEGORY_ORDER do if x == c do return i
	return len(CATEGORY_ORDER)
}

@(private = "file")
parts_search: string

// The picker's tabs: Vspice's own parts, the user's (imported models, their symbols), the
// Verilog-A devices (VACASK only), built-in or imported, and the Lua blocks.
Parts_Tab :: enum u8 {Builtin, Imported, Veriloga, Lua}
@(private = "file")
PARTS_TABS := [Parts_Tab]string{
	.Builtin = "Built-in", .Imported = "Imported", .Veriloga = "Verilog-A (VACASK)", .Lua = "Lua blocks",
}
@(private = "file")
parts_tab: int

// A tab's name.
parts_tab_name :: proc(t: Parts_Tab) -> string {return PARTS_TABS[t]}

// The tab a symbol is shown on.
symbol_parts_tab :: proc(s: ^Symbol) -> Parts_Tab {
	if k := symbol_device_kind(s); k != nil do return k.tab
	return .Builtin if symbol_is_builtin(s) else .Imported
}

// The short name shown under a symbol: its description up to " (" ("Voltage source").
part_short_name :: proc(s: ^Symbol) -> string {
	n := s.desc
	if i := strings.index(n, " ("); i > 0 do n = n[:i]
	if i := strings.index(n, "  "); i > 0 do n = n[:i]
	return n
}

// Draws the picker in r. True when a part was picked (placing it has started in d).
parts_panel :: proc(r: Rect, d: ^Doc) -> (picked: bool) {
	fill(r, th.panel)
	b := r_inset(r, 10 * ui_scale)
	// search
	sr := cut_top(&b, fs() + 12)
	live_field("parts.search", sr, &parts_search, "search: name, description, category, key …")
	cut_top(&b, 8 * ui_scale)
	tr := cut_top(&b, fs() + 12)
	segmented(
		"parts.tab", Rect{tr.x, tr.y, min(tr.w, 520 * ui_scale), tr.h}, slice.enumerated_array(&PARTS_TABS), &parts_tab,
	)
	cut_top(&b, 8 * ui_scale)
	tab := Parts_Tab(parts_tab)
	// buttons at the bottom
	bot := cut_bottom(&b, fs() + 14)
	cut_bottom(&b, 8 * ui_scale)
	imp, imp_tip := "Import SPICE model…", ""
	imp_dlg := Dialog_Kind.Import_Model
	#partial switch tab {
	case .Veriloga:
		imp, imp_tip, imp_dlg = "Import Verilog-A…", "Import a Verilog-A file (.va): a part for each module, run on " +
			"VACASK", .Import_Veriloga
	case .Lua:
		imp, imp_tip, imp_dlg = "Import Lua…", "Import a Lua block (.lua): a part that runs it on ngspice or VACASK",
			.Import_Lua
	}
	if button("parts.import", cut_left(&bot, text_w(imp) + 30), imp, tip = imp_tip) {
		app.import_for = -1
		dialog_open(imp_dlg)
	}
	cut_left(&bot, 6)
	if tab == .Lua {
		if button(
			"parts.newlua", cut_left(&bot, text_w("New Lua block…") + 30), "New Lua block…",
			tip = "A part whose behaviour is Lua code: its symbol (inputs left, outputs right), then the code in " +
			"your editor",
		) {
			symed_lua_new()
		}
	} else if button("parts.newsym", cut_left(&bot, text_w("New symbol…") + 30), "New symbol…") do symed_open(nil)
	if p := cur_popout; p != nil && p.kind == .Parts {
		// in its own window: a way back into the main window (as loomer)
		t := "Back into main window"
		if button(
			"parts.dock", cut_right(&bot, text_w(t) + 30), t,
			tip = "Show the parts as a dialog in the main window again",
		) {
			pref_put_bool("parts-own-window", false)
			p.close = true
			dialog_open(.Part_Picker)
		}
	}

	// the symbols that match, by category: built again only when something changed
	parts_list_update(lower(strings.trim_space(parts_search)), tab)
	list := parts_cache.list[:]

	// grid: cells as wide as fit, at least ~110 px (scaled)
	cw_min := 112 * ui_scale
	cols := max(1, int(b.w / cw_min))
	cw := math.floor(b.w / f32(cols))
	sym_h := 64 * ui_scale
	ch := sym_h + fs() * 2 + 18 * ui_scale
	head_h := fs() + 14 * ui_scale
	gap := 6 * ui_scale
	sc := scroll_begin("parts.grid", b)
	y := b.y - sc
	// only what is in view is drawn: thousands of imported parts stay cheap
	for g, gi in parts_cache.groups {
		if gi > 0 do y += gap
		// the symbols, then the kinds' tiles from a row of their own
		ns := 0
		for e in list[g.start:g.start + g.count] do if len(e.kind) == 0 do ns += 1
		sym_rows := (ns + cols - 1) / cols
		rows := sym_rows + (g.count - ns + cols - 1) / cols
		gh := head_h + 4 * ui_scale + f32(rows) * ch
		if y + gh < b.y || y > b.y + b.h {
			y += gh
			continue
		}
		hr := Rect{b.x, y, b.w - 12 * ui_scale, head_h}
		if hr.y + hr.h >= b.y {
			text_in(hr, g.cat if len(g.cat) > 0 else "Other", th.muted, 0, fs(0.95), 2)
			line(hr.x, hr.y + hr.h - 2, hr.x + hr.w, hr.y + hr.h - 2, th.border)
		}
		y0 := y + head_h + 4 * ui_scale
		for k in 0 ..< g.count {
			row, c := k / cols, k % cols
			if k >= ns do row, c = sym_rows + (k - ns) / cols, (k - ns) % cols
			cell := Rect{b.x + f32(c) * cw, y0 + f32(row) * ch, cw - gap, ch - gap}
			if cell.y + cell.h < b.y || cell.y > b.y + b.h do continue // only what is in view
			if part_cell(&list[g.start + k], cell, d) do picked = true
		}
		y += gh
	}
	if len(list) == 0 {
		t := "No part matches the search."
		if len(parts_search) == 0 && tab == .Veriloga {
			t = "No Verilog-A devices: import a .va file (Import Verilog-A…)."
		}
		if len(parts_search) == 0 && tab == .Lua {
			t = "No Lua blocks: make one (New Lua block…) or import a .lua file (Import Lua…)."
		}
		if len(parts_search) == 0 && tab == .Imported {
			t = "Nothing imported yet: import a model file (Import SPICE model…) or make a symbol (New symbol…)."
		}
		text_in({b.x, y, b.w, fs() * 2}, t, th.muted, 1)
	}
	scroll_end("parts.grid", b, y + sc - b.y + 8)
	return
}

@(private = "file")
Part_Entry :: struct {
	s:     ^Symbol, // a kind's tile: its generic symbol (nil: a box)
	key:   string, // the shortcut that places it ("" for none)
	cat:   string, // the group it is in
	kind:  string, // a tile of the models of a kind ("" for a symbol)
	count: int, // a kind's tile: its models (that match the search)
	builtin: bool, // a kind's tile: of Vspice's own models (else the user's)
}

@(private = "file")
Part_Group :: struct {
	cat:          string,
	start, count: int,
}

// The picker's list, kept between frames (sorting thousands of symbols every frame is slow).
@(private = "file")
parts_cache: struct {
	gen, agen: int,
	cgen:      int, // the model catalog's
	mgen:      int, // the model library's (which values are Verilog-A modules)
	q:         string,
	tab:       Parts_Tab,
	built:     bool,
	list:      [dynamic]Part_Entry,
	groups:    [dynamic]Part_Group,
	keys:      [dynamic]string, // owned key texts
}

@(private = "file")
parts_list_update :: proc(q: string, tab: Parts_Tab) {
	pc := &parts_cache
	cgen := catalog_gen()
	if pc.built && pc.gen == symbols_gen && pc.agen == actions_gen && pc.cgen == cgen && pc.q == q && pc.tab == tab &&
			pc.mgen == models_gen {
		return
	}
	pc.built, pc.gen, pc.agen, pc.cgen, pc.tab, pc.mgen = true, symbols_gen, actions_gen, cgen, tab, models_gen
	delete(pc.q)
	pc.q = strings.clone(q)
	for k in pc.keys do delete(k)
	clear(&pc.keys)
	clear(&pc.list)
	clear(&pc.groups)
	// shortcut of each symbol, in one pass over the actions
	keys := make(map[string]string, context.temp_allocator)
	for &a in actions do if strings.has_prefix(a.name, "place/") && len(a.keys) > 0 {
		keys[a.name[len("place/"):]] = chord_name(a.keys[0])
	}
	// the symbols imports made for models of the kind tiles: in the tiles, not of their own
	in_tiles := make(map[string]bool, 256, context.temp_allocator)
	rows := catalog_rows()
	for &r in rows do if len(r.symbol) > 0 do in_tiles[r.symbol] = true
	for s in symbols_by_category() {
		if s.category == "Imported" && in_tiles[s.name] do continue
		if symbol_parts_tab(s) != tab do continue // another tab's
		k := keys[s.name]
		// the Imported tab is all imported: its imported subcircuits' group is "Subcircuits"
		cat := "Subcircuits" if tab == .Imported && s.category == "Imported" else s.category
		if len(q) == 0 || strings.contains(lower(s.name), q) || strings.contains(lower(s.desc), q) ||
				strings.contains(lower(cat), q) || lower(s.key) == q || lower(k) == q {
			kc := strings.clone(k)
			append(&pc.keys, kc)
			append(&pc.list, Part_Entry{s = s, key = kc, cat = cat})
		}
	}
	// a tile per kind of model, after the group's symbols: with a search, the kinds with
	// models it matches (by name or description), or all of a kind the search names; Vspice's
	// own models on the built-in tab, the user's on the imported one
	counts: [len(KINDS)]int
	for &r in rows {
		if len(r.symbol) == 0 || tab == .Veriloga || tab == .Lua || r.builtin != (tab == .Builtin) do continue
		ki := -1
		for k, i in KINDS do if k.name == r.kind do ki = i
		if ki < 0 do continue
		kd := &KINDS[ki]
		if len(q) == 0 || strings.contains(lower(r.name), q) || strings.contains(lower(r.desc), q) ||
				strings.contains(lower(kd.name), q) || strings.contains(lower(kd.family), q) {
			counts[ki] += 1
		}
	}
	// (the built-in subcircuits have symbols of their own: no Subcircuit tile on the built-in tab)
	for &k, i in KINDS do if counts[i] > 0 && !(tab == .Builtin && k.device == "SUB") {
		append(&pc.list, Part_Entry{
			s = symbol_find(k.symbol) if len(k.symbol) > 0 else nil, cat = k.family, kind = k.name, count = counts[i],
			builtin = tab == .Builtin,
		})
	}
	// the categories in CATEGORY_ORDER, the rest after them (still alphabetical); in a
	// category the symbols, then the kinds
	slice.stable_sort_by(pc.list[:], proc(a, b: Part_Entry) -> bool {
		ra, rb := category_rank(a.cat), category_rank(b.cat)
		if ra != rb do return ra < rb
		if a.cat != b.cat do return a.cat < b.cat
		return len(a.kind) == 0 && len(b.kind) > 0
	})
	for e, i in pc.list {
		if i == 0 || e.cat != pc.list[i - 1].cat do append(&pc.groups, Part_Group{cat = e.cat, start = i})
		pc.groups[len(pc.groups) - 1].count += 1
	}
}

// A symbol fitted into r (nil, or one without graphics: a box with pins, as a subcircuit).
draw_symbol_fit :: proc(s: ^Symbol, r: Rect, col: Color) {
	symbol_ready(s) // its graphics (a symbol from the index has its name and kind only)
	t := max(1, 1.4 * ui_scale)
	if s != nil && (s.hi.x > s.lo.x || s.hi.y > s.lo.y) {
		ext := s.hi - s.lo
		// small symbols (ground) do not fill the whole cell
		z := min(r.w / max(ext.x, 0.01), r.h / max(ext.y, 0.01), 12 * ui_scale)
		v := View{r = r, c = {r.x + r.w / 2, r.y + r.h / 2}, cam = (s.lo + s.hi) / 2, z = z}
		push_clip(r)
		draw_symbol_gfx(v, s, {0, 0}, 0, false, col, t)
		pop_clip()
		return
	}
	bw, bh := r.w * 0.5, r.h * 0.7
	if s == nil do bw = min(bw, 40 * ui_scale)
	box := Rect{r.x + (r.w - bw) / 2, r.y + (r.h - bh) / 2, bw, bh}
	pin := min(8 * ui_scale, (r.w - bw) / 2)
	stroke(box, col, t)
	for k in 0 ..< 2 {
		py := box.y + bh * (0.3 + 0.4 * f32(k))
		line(box.x - pin, py, box.x, py, col, t)
		line(box.x + bw, py, box.x + bw + pin, py, col, t)
	}
}

// An entry's name: a symbol's short name, a kind's (the catch-all kind beside the Diode
// symbol: not a second "Diode"); and what goes under or beside it: the shortcut, the models.
@(private = "file")
entry_name :: proc(e: ^Part_Entry) -> string {
	if len(e.kind) == 0 do return part_short_name(e.s)
	return "Other diodes" if e.kind == "Diode" else e.kind
}
@(private = "file")
entry_note :: proc(e: ^Part_Entry) -> (text: string, col: Color) {
	if len(e.kind) > 0 do return tcat(fmt.tprint(e.count), " model" if e.count == 1 else " models"), th.accent
	if len(e.key) > 0 do return e.key, th.accent
	return "–", th.muted
}

// The entry's symbol is being placed in d.
@(private = "file")
entry_placing :: proc(e: ^Part_Entry, d: ^Doc) -> bool {
	s := e.s
	return len(e.kind) == 0 && d != nil && d.tool == .Place &&
		((s.kind == .Part && d.place_kind == .Part && d.place_sym == s.name) ||
		(s.kind == .Ground && d.place_kind == .Ground))
}

// The mouse on an entry shown in r (the grid's cell, the sidebar's row): its tooltip; a click
// places a symbol (picked) or opens the model table on a kind, a right-click edits a symbol.
@(private = "file")
entry_input :: proc(e: ^Part_Entry, r: Rect, d: ^Doc) -> (hovered, picked: bool) {
	if !hover(r) do return
	id := id_of(tcat("parts.kind.", e.kind) if len(e.kind) > 0 else tcat("parts.", e.s.name))
	ui.hot = id
	ui.cursor = .POINTING_HAND
	if len(e.kind) > 0 {
		tooltip(id, tcat(
			e.kind, " models built into Vspice" if e.builtin else " models of your libraries",
			": click to pick one by its ratings",
		))
		if ui.pressed[0] {
			// a search for models goes with it; one that names the kind or group does not
			q := strings.trim_space(parts_search)
			if strings.contains(lower(e.kind), lower(q)) || strings.contains(lower(e.cat), lower(q)) do q = ""
			model_table_open_place(e.cat, e.kind, q, e.builtin)
		}
		return true, false
	}
	tooltip(id, tcat(e.s.desc, "\nclick: place it · right-click: edit the symbol"))
	if ui.pressed[0] {
		place_symbol(d, e.s)
		return true, true
	}
	if ui.pressed[1] && e.s.kind == .Part do symed_open(e.s)
	return true, false
}

// One cell of the grid: the symbol (a kind's: its generic one, a box for subcircuits), its
// name and its shortcut (a kind's: how many models). True when a symbol was picked.
@(private = "file")
part_cell :: proc(e: ^Part_Entry, r: Rect, d: ^Doc) -> bool {
	h := hover(r)
	placing := entry_placing(e, d)
	if placing do fill_round(r, mix(th.panel, th.accent, 0.25), 6)
	else if h do fill_round(r, th.hover, 6)
	if placing || h do stroke_round(r, th.accent if placing else th.border, 6)
	// the symbol, fitted into the top of the cell
	pad := 10 * ui_scale
	draw_symbol_fit(
		e.s, {r.x + pad, r.y + pad, r.w - 2 * pad, 64 * ui_scale - pad},
		th.fg if h || placing else mix(th.panel, th.fg, 0.85),
	)
	// the name, and the shortcut under it
	ny := r.y + 64 * ui_scale + 2
	text_in({r.x, ny, r.w, fs() + 2}, fit_text(entry_name(e), r.w - 8), th.fg, 1, 0, 0)
	note, ncol := entry_note(e)
	text_in({r.x, ny + fs() + 2, r.w, fs(0.9) + 2}, note, ncol, 1, fs(0.85), 0)
	_, picked := entry_input(e, r, d)
	return picked
}

// The parts sidebar: on the left of the main window, a card with the picker's list (its
// search and tabs) as rows, a section per category that folds, and the hovered part drawn
// at the bottom; folded, a rail with a badge per category. F2 still opens the picker.
@(private = "file")
sidebar: struct {
	folded:  map[string]bool, // the categories folded shut
	jump:    string, // a category to scroll to (its badge on the rail was clicked)
	preview: string, // the part last hovered: its symbol's name, or its kind
}

// A category's colour, from the theme's trace colours.
@(private = "file")
group_color :: proc(gi: int) -> Color {
	return th.traces[gi % len(th.traces)] if len(th.traces) > 0 else th.accent
}

// A category's badge: its first part drawn on a tint of its colour.
@(private = "file")
group_badge :: proc(r: Rect, gi: int, hot: bool) {
	col := group_color(gi)
	g := parts_cache.groups[gi]
	fill_round(r, mix(th.panel, col, 0.35 if hot else 0.22), r.w / 4 / ui_scale)
	draw_symbol_fit(parts_cache.list[g.start].s, r_inset(r, r.w * 0.18), col)
}

@(private = "file")
group_name :: proc(g: Part_Group) -> string {return g.cat if len(g.cat) > 0 else "Other"}

// The sidebar, cut from the left of r; false when settings.edn turns it off (:ui :parts-sidebar).
parts_sidebar :: proc(r: ^Rect, d: ^Doc) -> (shown: bool) {
	if !S.parts_sidebar do return false
	tab := Parts_Tab(parts_tab)
	parts_list_update(lower(strings.trim_space(parts_search)), tab)
	if !pref_bool("parts-sidebar", true) {
		parts_rail(cut_left(r, fs() * 1.6 + 10 * ui_scale))
		return true
	}
	cr := cut_left(r, clamp(r.w * 0.2, 210 * ui_scale, 300 * ui_scale))
	card_panel(cr)
	list := parts_cache.list[:]
	b := cr
	n := len(list)
	head := card_header(
		&b, .Chip, th.ok, "Parts", fmt.tprintf("%d part%s · %s", n, "" if n == 1 else "s", PARTS_TABS[tab]),
	)
	if tool_button(
		"dock.fold", cut_right(&head, head.h), "", true, false, with_keys("Fold the parts away", "view/parts-sidebar"),
		{}, .Left,
	) {
		pref_put_bool("parts-sidebar", false)
	}
	b = r_inset(b, 5 * ui_scale)
	live_field("dock.search", cut_top(&b, fs() + 9), &parts_search, "search parts")
	cut_top(&b, 4 * ui_scale)
	combo("dock.tab", cut_top(&b, fs() + 9), slice.enumerated_array(&PARTS_TABS), &parts_tab)
	cut_top(&b, 4 * ui_scale)
	// the hovered part, at the bottom
	pv: Rect
	if b.h > 380 * ui_scale {
		pv = cut_bottom(&b, 110 * ui_scale)
		cut_bottom(&b, 4 * ui_scale)
	}
	rh := fs() + 8 * ui_scale
	hh := fs() + 10 * ui_scale
	sc := scroll_begin("dock.list", b)
	y := b.y - sc
	in_view := r_contains(b, ui.mouse) // rows scrolled out are not clicked
	for g, gi in parts_cache.groups {
		cat := group_name(g)
		if sidebar.jump == cat {
			ui.scroll[id_of("dock.list")] = y + sc - b.y
			delete(sidebar.jump)
			sidebar.jump = ""
		}
		// the category's head: badge, name, count, chevron; a click folds it
		hr := Rect{b.x, y, b.w - 10 * ui_scale, hh}
		y += hh
		folded := sidebar.folded[cat]
		if hr.y + hr.h >= b.y && hr.y <= b.y + b.h {
			hot := in_view && hover(hr)
			bs := hh - 6 * ui_scale
			group_badge({hr.x, hr.y + 3 * ui_scale, bs, bs}, gi, hot)
			draw_text(fit_text(cat, hr.w - bs - 60 * ui_scale), hr.x + bs + 8 * ui_scale, hr.y + (hh - fs()) / 2, th.fg)
			text_in({hr.x, hr.y, hr.w - fs(), hh}, itoa(g.count), th.muted, 2, fs(0.85))
			draw_icon(.Right if folded else .Down, hr.x + hr.w - fs(0.5), hr.y + hh / 2, fs(0.6), th.muted)
			if hot {
				ui.cursor = .POINTING_HAND
				if ui.pressed[0] {
					ui.pressed[0] = false
					if cat not_in sidebar.folded do sidebar.folded[strings.clone(cat)] = !folded
					else do sidebar.folded[cat] = !folded
				}
			}
		}
		if folded do continue
		for k in 0 ..< g.count {
			row := Rect{b.x, y, b.w - 10 * ui_scale, rh}
			y += rh
			if row.y + row.h < b.y || row.y > b.y + b.h do continue // only what is in view
			e := &list[g.start + k]
			placing := entry_placing(e, d)
			h := in_view && hover(row)
			if placing do fill_round(row, mix(th.panel, th.accent, 0.25), 6)
			else if h do fill_round(row, th.hover, 6)
			note, ncol := entry_note(e)
			nw := text_w(note, fs(0.85))
			text_in(
				{row.x, row.y, row.w - nw - 10 * ui_scale, rh}, fit_text(entry_name(e), row.w - nw - 28 * ui_scale),
				th.fg, 0, 0, 8 * ui_scale,
			)
			text_in(row, note, ncol, 2, fs(0.85), 8 * ui_scale)
			if in_view {
				if hovered, _ := entry_input(e, row, d); hovered {
					key := e.kind if len(e.kind) > 0 else e.s.name
					if key != sidebar.preview {
						delete(sidebar.preview)
						sidebar.preview = strings.clone(key)
					}
				}
			}
		}
		y += 4 * ui_scale
	}
	if len(list) == 0 do text_in({b.x, y, b.w, fs() * 2}, "No part matches.", th.muted, 1)
	scroll_end("dock.list", b, y + sc - b.y + 8)
	if pv.h > 0 do parts_preview(pv)
	return true
}

// The part last hovered in the sidebar: its symbol, name and description.
@(private = "file")
parts_preview :: proc(r: Rect) {
	fill_round(r, mix(th.panel, th.bg, 0.5), CARD_RAD)
	stroke_round(r, th.border, CARD_RAD)
	e: ^Part_Entry
	for &x in parts_cache.list do if (x.kind if len(x.kind) > 0 else x.s.name) == sidebar.preview {
		e = &x
		break
	}
	b := r_inset(r, 6 * ui_scale)
	if e == nil {
		draw_wrapped("Point at a part to see it here. Click it to place it.", b, th.muted)
		return
	}
	tr := cut_bottom(&b, fs(0.85) + fs() + 6)
	draw_symbol_fit(e.s, b, th.fg)
	draw_text(fit_text(entry_name(e), tr.w), tr.x, tr.y, th.fg)
	note, _ := entry_note(e)
	desc := e.s.desc if len(e.kind) == 0 else tcat(e.cat, " · ", note)
	draw_text(fit_text(desc, tr.w, fs(0.85)), tr.x, tr.y + fs() + 4, th.muted, fs(0.85))
}

// The folded sidebar: the button that opens it, and a badge per category (a click opens the
// sidebar at that category).
@(private = "file")
parts_rail :: proc(r: Rect) {
	card_panel(r)
	b := r_inset(r, 4 * ui_scale)
	bs := b.w
	if tool_button(
		"dock.open", cut_top(&b, bs), "", true, false, with_keys("Open the parts", "view/parts-sidebar"), {}, .Right,
	) {
		pref_put_bool("parts-sidebar", true)
	}
	cut_top(&b, 4 * ui_scale)
	for g, gi in parts_cache.groups {
		if b.h < bs do break
		br := cut_top(&b, bs)
		cut_top(&b, 4 * ui_scale)
		hot := hover(br)
		group_badge(br, gi, hot)
		if hot {
			cat := group_name(g)
			id := id_of(tcat("dock.rail.", cat))
			ui.hot = id
			ui.cursor = .POINTING_HAND
			tooltip(id, tcat(cat, ": open the parts here"))
			if ui.pressed[0] {
				pref_put_bool("parts-sidebar", true)
				delete(sidebar.jump)
				sidebar.jump = strings.clone(cat)
				if cat in sidebar.folded do sidebar.folded[cat] = false
			}
		}
	}
}
