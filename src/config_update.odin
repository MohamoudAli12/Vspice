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
import "core:slice"
import "core:strings"

// The user's config files and a new version of Vspice. settings.edn, shortcuts.edn and
// themes.edn are written from the built-in defaults once, at the first start; a later version
// may have settings, actions or themes they lack (Vspice then uses its own value, unseen in the
// file), and the files may keep some it no longer has. At the first start of a new version (and
// from Help › Check for new settings…) a dialog lists them: what to add, with its default value
// and comment as in the defaults, and what to remove. What to remove is asked at any other start
// too (a file from another computer, or an older one put back). The files are edited in place, the user's
// own lines and comments kept, the old file kept as .bak. What is left unticked is not asked
// again; Later asks again at the next start.
//
//   settings.edn, shortcuts.edn: maps; a key of the defaults the file lacks is added (in its
//     section: a new section whole), a key it has that the defaults lack is removed. Under
//     :simulators the user adds simulators of their own: new built-in ones are added, none is
//     removed.
//   themes.edn: a vector of themes by :name; new built-in themes are added. A theme is removed
//     only when it was built in (the names are kept in prefs.edn) and no longer is: themes of
//     the user's own are never touched.

Config_File :: enum u8 {Settings, Shortcuts, Themes}
CONFIG_FILE_NAMES := [Config_File]string{
	.Settings = "settings.edn", .Shortcuts = "shortcuts.edn", .Themes = "themes.edn",
}

Config_Change :: struct {
	file:    Config_File,
	add:     bool,
	key:     string, // ":ui :parts-sidebar", ":view/fit", "\"Nord\"": shown, and remembered when skipped
	note:    string, // what it is: an added key's value and comment, as in the defaults
	at, end: int, // in the user's text: replaced by text
	text:    string,
	on:      bool,
}

// The changes that bring the user's text of a file to the defaults' keys (all ticked).
// old_builtin: the theme names the previous version had built in (themes.edn only).
config_changes :: proc(
	file: Config_File, user_text, def_text: string, old_builtin: []string = nil, allocator := context.temp_allocator,
) -> (changes: [dynamic]Config_Change, err: string) {
	context.allocator = allocator
	changes = make([dynamic]Config_Change)
	u, uerr := edn_parse(user_text)
	if len(uerr) > 0 do return changes, tcat(CONFIG_FILE_NAMES[file], " cannot be read (", uerr, "): fix it first")
	d, derr := edn_parse(def_text)
	if len(derr) > 0 do return changes, tcat("built-in ", CONFIG_FILE_NAMES[file], ": ", derr)
	switch file {
	case .Settings, .Shortcuts:
		if u.kind != .Map || d.kind != .Map do return changes, tcat(CONFIG_FILE_NAMES[file], " is not a map {…}")
		map_changes(&changes, file, u, d, user_text, def_text, "", false)
	case .Themes:
		if !edn_is_coll(u) || !edn_is_coll(d) do return changes, "themes.edn is not a vector [{:name …} …]"
		theme_changes(&changes, u, d, user_text, def_text, old_builtin)
	}
	return changes, ""
}

// The user's text with the ticked changes made. Removals first, by their places; the
// additions are then found again in what is left (a removed key may have been the one an
// addition went after), and the result read again: every ticked change made, no other.
config_apply :: proc(
	file: Config_File, user_text, def_text: string, changes: []Config_Change, old_builtin: []string = nil,
) -> (text: string, err: string) {
	text = user_text
	rem := make([dynamic]Config_Change, context.temp_allocator)
	want_add := make(map[string]bool, 16, context.temp_allocator)
	for c in changes do if c.on {
		if c.add do want_add[c.key] = true
		else do append(&rem, c)
	}
	slice.sort_by(rem[:], proc(a, b: Config_Change) -> bool {return a.at > b.at})
	for c in rem do text = tcat(text[:c.at], c.text, text[c.end:])
	if len(want_add) > 0 {
		again, aerr := config_changes(file, text, def_text, old_builtin)
		if len(aerr) > 0 do return user_text, aerr
		adds := make([dynamic]Config_Change, context.temp_allocator)
		for c in again do if c.add && want_add[c.key] do append(&adds, c)
		slice.stable_sort_by(adds[:], proc(a, b: Config_Change) -> bool {return a.at > b.at})
		for c in adds do text = tcat(text[:c.at], c.text, text[c.end:])
	}
	// what is left to change: none of the ticked ones
	left, lerr := config_changes(file, text, def_text, old_builtin)
	if len(lerr) > 0 do return user_text, tcat("could not update ", CONFIG_FILE_NAMES[file], " (", lerr, ")")
	for l in left do for c in changes do if c.on && c.add == l.add && c.key == l.key {
		return user_text, tcat(
			"could not update ", CONFIG_FILE_NAMES[file], " (unexpected layout near ", c.key, "): edit it by hand",
		)
	}
	return text, ""
}

// Text helpers: where a line starts; after a value, the end of its line when only spaces and
// a comment follow it (ok), else not.
@(private = "file")
line_start :: proc(t: string, i: int) -> int {
	j := i
	for j > 0 && t[j - 1] != '\n' do j -= 1
	return j
}
@(private = "file")
rest_of_line :: proc(t: string, i: int) -> (eol: int, ok: bool) {
	j := i
	for j < len(t) && (t[j] == ' ' || t[j] == '\t' || t[j] == '\r') do j += 1
	if j < len(t) && t[j] == ';' do for j < len(t) && t[j] != '\n' do j += 1
	if j >= len(t) || t[j] == '\n' do return j, true
	return i, false
}
@(private = "file")
blank_before :: proc(t: string, i: int) -> bool {return len(strings.trim_space(t[line_start(t, i):i])) == 0}

// rest_of_line of a key's value, with the lines its comment goes on in: the ones with only a
// comment, further in than the key.
@(private = "file")
rest_of_entry :: proc(t: string, k, v: Edn) -> (eol: int, ok: bool) {
	eol, ok = rest_of_line(t, v.end)
	if !ok || !strings.contains(t[v.end:eol], ";") do return
	column := k.start - line_start(t, k.start)
	for eol < len(t) {
		next := t[eol + 1:]
		if nl := strings.index_byte(next, '\n'); nl >= 0 do next = next[:nl]
		if c := len(next) - len(strings.trim_left_space(next)); c <= column || c >= len(next) || next[c] != ';' do break
		eol += 1 + len(next)
	}
	return
}

// A key and its value as the defaults write them, with the comment after it.
@(private = "file")
snippet_of :: proc(dtext: string, k, v: Edn) -> string {
	e, _ := rest_of_entry(dtext, k, v)
	return strings.trim_right_space(dtext[k.start:e])
}

@(private = "file")
map_changes :: proc(
	out: ^[dynamic]Config_Change, file: Config_File, u, d: Edn, utext, dtext, path: string, free: bool,
) {
	label :: proc(path, k: string) -> string {return tcat(path, " " if len(path) > 0 else "", ":", k)}
	for i := 0; i + 1 < len(d.items); i += 2 {
		k, dv := d.items[i], d.items[i + 1]
		uv, has := edn_get(u, k.s)
		if !has {
			snip := snippet_of(dtext, k, dv)
			// after the key before it in the defaults, when the user's file has that one
			prev := Edn{kind = .Nil}
			for j := i - 2; j >= 0 && prev.kind == .Nil; j -= 2 {
				if _, ok := edn_get(u, d.items[j].s); ok do prev = d.items[j]
			}
			at, text := map_insert(u, utext, snip, dtext, k, prev.s if prev.kind != .Nil else "")
			note := strings.trim_space(snip[k.end - k.start:])
			if nl := strings.index_byte(note, '\n'); nl >= 0 do note = tcat(strings.trim_space(note[:nl]), " …")
			append(out, Config_Change{
				file = file, add = true, key = label(path, k.s), note = note, at = at, end = at, text = text, on = true,
			})
			continue
		}
		// a section in both: its keys (under :simulators: the simulators, not their keys)
		if uv.kind == .Map && dv.kind == .Map && !free {
			map_changes(
				out, file, uv, dv, utext, dtext, label(path, k.s),
				file == .Settings && len(path) == 0 && k.s == "simulators",
			)
		}
	}
	if free do return
	for i := 0; i + 1 < len(u.items); i += 2 {
		k, uv := u.items[i], u.items[i + 1]
		if _, in_def := edn_get(d, k.s); in_def do continue // (a key set to nil is there: not edn_has)
		// the key and its value; its whole lines (and comment) when nothing else is on them
		s, e := k.start, uv.end
		if eol, ok := rest_of_entry(utext, k, uv); ok && blank_before(utext, s) {
			s, e = line_start(utext, s), min(eol + 1, len(utext))
		} else {
			for s > 0 && (utext[s - 1] == ' ' || utext[s - 1] == '\t') do s -= 1
		}
		append(out, Config_Change{
			file = file, add = false, key = label(path, k.s), note = "not used by this version", at = s, end = e,
			on = true,
		})
	}
}

// Where a key goes in the user's map m, and the text that puts it there: on a line of its own
// after the key it follows in the defaults (after: its name), else after the map's last key;
// indented as that key is (or as the defaults have it).
@(private = "file")
map_insert :: proc(m: Edn, utext, snip, dtext: string, dk: Edn, after: string) -> (at: int, text: string) {
	indent := dtext[line_start(dtext, dk.start):dk.start] if blank_before(dtext, dk.start) else " "
	if len(m.items) == 0 do return m.start + 1, tcat("\n", indent, snip, "\n")
	line_indent :: proc(t: string, k: Edn, indent: string) -> string {
		return t[line_start(t, k.start):k.start] if blank_before(t, k.start) else indent
	}
	if len(after) > 0 {
		for i := 0; i + 1 < len(m.items); i += 2 do if m.items[i].s == after {
			if eol, ok := rest_of_entry(utext, m.items[i], m.items[i + 1]); ok {
				return eol, tcat("\n", line_indent(utext, m.items[i], indent), snip)
			}
		}
	}
	lk, last := m.items[len(m.items) - 2], m.items[len(m.items) - 1]
	indent = line_indent(utext, lk, indent)
	if eol, ok := rest_of_entry(utext, lk, last); ok do return eol, tcat("\n", indent, snip)
	// the map closes on the last key's line ("… :terminal nil}  ; a comment"): before that
	// line, which keeps its comment; or, when other keys share it, after the last value
	if blank_before(utext, lk.start) do return line_start(utext, lk.start), tcat(indent, snip, "\n")
	return last.end, tcat("\n", indent, snip, "\n", indent)
}

@(private = "file")
theme_changes :: proc(out: ^[dynamic]Config_Change, u, d: Edn, utext, dtext: string, old_builtin: []string) {
	builtin := make(map[string]bool, 32, context.temp_allocator)
	for t in d.items do builtin[edn_str(t, "name")] = true
	mine := make(map[string]bool, 32, context.temp_allocator)
	for t in u.items do mine[edn_str(t, "name")] = true
	for t in d.items {
		name := edn_str(t, "name")
		if len(name) == 0 || mine[name] do continue
		at := u.items[len(u.items) - 1].end if len(u.items) > 0 else u.start + 1
		append(out, Config_Change{
			file = .Themes, add = true, key = edn_quoted(name), note = "a theme built into this version", at = at,
			end = at, text = tcat("\n\n ", dtext[t.start:t.end]), on = true,
		})
	}
	for t in u.items {
		name := edn_str(t, "name")
		if builtin[name] || !slice.contains(old_builtin, name) do continue
		// the theme and the blank lines before it
		s := t.start
		for s > 0 && strings.is_space(rune(utext[s - 1])) do s -= 1
		append(out, Config_Change{
			file = .Themes, add = false, key = edn_quoted(name), note = "no longer built in", at = s, end = t.end,
			on = true,
		})
	}
}

// ---------------------------------------------------------------------------
// The files, the dialog and when it shows

@(private = "file")
config_update: struct {
	changes: [dynamic]Config_Change, // (strings on the heap)
	report:  string,
}

@(private = "file")
config_path :: proc(f: Config_File) -> string {
	switch f {
	case .Settings: return settings_path
	case .Shortcuts: return shortcuts_file
	case .Themes: return themes_file
	}
	return ""
}
@(private = "file")
config_default :: proc(f: Config_File) -> string {
	switch f {
	case .Settings: return DEFAULT_SETTINGS
	case .Shortcuts: return DEFAULT_SHORTCUTS
	case .Themes: return DEFAULT_THEMES
	}
	return ""
}

// The theme names of the defaults, and those the version that last checked had built in
// (none recorded: the same, so that no theme is taken for a removed one).
@(private = "file")
builtin_themes :: proc() -> []string {
	names := make([dynamic]string, context.temp_allocator)
	if d, err := edn_parse(DEFAULT_THEMES, context.temp_allocator); len(err) == 0 && edn_is_coll(d) {
		for t in d.items do if n := edn_str(t, "name"); len(n) > 0 do append(&names, n)
	}
	return names[:]
}
@(private = "file")
old_builtin_themes :: proc() -> []string {
	if _, ok := pref_value("builtin-themes"); ok do return pref_list("builtin-themes")
	return builtin_themes()
}

@(private = "file")
skip_id :: proc(c: Config_Change) -> string {
	return tcat(CONFIG_FILE_NAMES[c.file], " ", "add " if c.add else "remove ", c.key)
}

// The changes of the three files (skipped ones left out unless all; without adds, only what to
// remove); errors: why a file was not looked at.
@(private = "file")
config_collect :: proc(all: bool, adds := true) -> (errors: []string) {
	cu := &config_update
	for &c in cu.changes {
		delete(c.key); delete(c.note); delete(c.text)
	}
	clear(&cu.changes)
	errs := make([dynamic]string, context.temp_allocator)
	skipped := pref_list("config-skipped")
	old := old_builtin_themes()
	for f in Config_File {
		text, ok := read_text(config_path(f), context.temp_allocator)
		if !ok do continue
		cs, err := config_changes(f, text, config_default(f), old)
		if len(err) > 0 {
			append(&errs, err)
			continue
		}
		for c in cs {
			if c.add && !adds do continue
			if !all && slice.contains(skipped, skip_id(c)) do continue
			x := c
			x.key, x.note, x.text = strings.clone(c.key), strings.clone(c.note), strings.clone(c.text)
			append(&cu.changes, x)
		}
	}
	return errs[:]
}

// This version's check done: not asked again until the next version.
@(private = "file")
config_checked :: proc() {
	pref_put("config-version", VSPICE_VERSION)
	pref_put_list("builtin-themes", builtin_themes())
}

// At start: shows the dialog when the files have settings Vspice does not, and at the first
// start of a new version also when they lack some of it (later, one the user took out of a file
// is left out on purpose).
config_update_check :: proc() {
	new_version := pref_get("config-version") != VSPICE_VERSION
	config_collect(false, new_version)
	if len(config_update.changes) == 0 {
		if new_version do config_checked()
		return
	}
	dialog_open(.Config_Update)
}

// Help › Check for new settings…: all of them, the skipped ones too.
config_update_open :: proc() {
	errs := config_collect(true)
	if len(config_update.changes) == 0 {
		msg := "Your settings.edn, shortcuts.edn and themes.edn have every setting, action and theme of this " +
			"version, and none it no longer has."
		if len(errs) > 0 do msg = strings.join(errs, "\n", context.temp_allocator)
		message("Check for new settings", msg)
		config_checked()
		return
	}
	dialog_open(.Config_Update)
}

// Apply: the ticked changes made in each file (the old one kept as .bak), the files read again;
// the unticked ones remembered, not asked again.
@(private = "file")
config_update_apply :: proc() -> (err: string) {
	cu := &config_update
	done: [Config_File]int
	old := old_builtin_themes()
	for f in Config_File {
		mine := make([dynamic]Config_Change, context.temp_allocator)
		n := 0
		for c in cu.changes do if c.file == f {
			append(&mine, c)
			if c.on do n += 1
		}
		if n == 0 do continue
		path := config_path(f)
		text, ok := read_text(path, context.temp_allocator)
		if !ok do return tcat("cannot read ", path)
		new_text, aerr := config_apply(f, text, config_default(f), mine[:], old)
		if len(aerr) > 0 do return aerr
		if !write_text(tcat(path, ".bak"), text) do return tcat("cannot write ", path, ".bak")
		if !write_text_safe(path, new_text) do return tcat("cannot write ", path)
		done[f] = n
	}
	skipped := make([dynamic]string, context.temp_allocator)
	append(&skipped, ..pref_list("config-skipped"))
	for c in cu.changes do if !c.on && !slice.contains(skipped[:], skip_id(c)) do append(&skipped, skip_id(c))
	pref_put_list("config-skipped", skipped[:])
	config_checked()
	settings_reload() // (settings.edn and themes.edn)
	shortcuts_reload()
	parts := make([dynamic]string, context.temp_allocator)
	for f in Config_File {
		if done[f] > 0 {
			append(&parts, fmt.tprintf("%s: %d change%s", CONFIG_FILE_NAMES[f], done[f], "" if done[f] == 1 else "s"))
		}
	}
	if len(parts) > 0 {
		status(tcat(strings.join(parts[:], ", ", context.temp_allocator), " (the old files kept as .bak)"))
	}
	return ""
}

draw_config_update :: proc() {
	cu := &config_update
	b := dialog_frame(860, 600)
	title(&b, tcat("Your config files and Vspice ", VSPICE_VERSION))
	draw_wrapped("Tick the settings to add or remove. The old files are kept as .bak.", cut_top(&b, fs() + 6), th.muted)
	cut_top(&b, 6)
	bot := cut_bottom(&b, fs() + 16)
	cut_bottom(&b, 8)
	fill_round(b, th.input, 4)
	lr := r_inset(b, 6)
	rh := fs() + 10
	sc := scroll_begin("dlg.cfgupd", lr)
	y := lr.y - sc
	in_view := r_contains(lr, ui.mouse)
	last := Config_File(255)
	for &c, i in cu.changes {
		if c.file != last {
			last = c.file
			if i > 0 do y += 6
			hr := Rect{lr.x, y, lr.w, rh}
			y += rh
			text_in(hr, CONFIG_FILE_NAMES[c.file], th.muted, 0, fs(0.95), 2)
			line(hr.x, hr.y + hr.h - 2, hr.x + hr.w - 12, hr.y + hr.h - 2, th.border)
		}
		r := Rect{lr.x, y, lr.w - 12, rh}
		y += rh
		if r.y + r.h < lr.y || r.y > lr.y + lr.h do continue
		lab := tcat("Add " if c.add else "Remove ", c.key)
		lw := min(text_w(lab) + fs() * 2 + 12, r.w * 0.5)
		cr := Rect{r.x, r.y, lw, r.h}
		if in_view do checkbox(tcat("dlg.cfgupd.", itoa(i)), cr, fit_text(lab, lw - fs() * 2), &c.on)
		else {
			v := c.on
			checkbox(tcat("dlg.cfgupd.", itoa(i)), cr, fit_text(lab, lw - fs() * 2), &v, false)
		}
		nr := Rect{r.x + lw + 8, r.y, r.w - lw - 8, r.h}
		draw_mono(fit_text(c.note, nr.w, fs(0.9)), nr.x, nr.y + (nr.h - fs(0.9)) / 2, th.muted, fs(0.9))
	}
	scroll_end("dlg.cfgupd", lr, y + sc - lr.y + 6)
	n := 0
	for c in cu.changes do if c.on do n += 1
	ok := fmt.tprintf("Apply %d change%s", n, "" if n == 1 else "s") if n > 0 else "Apply (ask no more)"
	if button("dlg.ok", cut_right(&bot, text_w(ok) + 40), ok, true, true) {
		dialog_close()
		if e := config_update_apply(); len(e) > 0 do message("Config files", e)
		return
	}
	cut_right(&bot, 8)
	if button(
		"dlg.later", cut_right(&bot, text_w("Later") + 40), "Later", tip = "Close: asked again at the next start",
	) || (key_pressed(.ESCAPE) && !app.dlg.first_frame) {
		dialog_close()
	}
}
