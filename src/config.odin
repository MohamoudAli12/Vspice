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
import os "core:os"
import "core:slice"
import "core:strings"

// Where things live (same layout as loomer and zapped):
//
//   config  $XDG_CONFIG_HOME/vspice   (~/.config/vspice)          prefs.edn settings.edn themes.edn shortcuts.edn
//           ~/Library/Application Support/Vspice   (macOS)
//           %APPDATA%\Vspice                       (Windows)
//   data    $XDG_DATA_HOME/vspice     (~/.local/share/vspice)     symbols/  models/
//           (macOS / Windows: the config folder)
//   state   $XDG_STATE_HOME/vspice    (~/.local/state/vspice)     vspice.log, runs of unsaved schematics
//           ~/Library/Logs/Vspice, %LOCALAPPDATA%\Vspice
//
// prefs.edn is written by Vspice (window, recent files, theme picked in the menu …).
// settings.edn, themes.edn and shortcuts.edn are for you: they are written with the
// defaults on the first start (delete one to get the defaults back), and Vspice reloads
// them as soon as they change on disk.

config_dir :: proc() -> string {
	if d := os.get_env("VSPICE_CONFIG_DIR", context.temp_allocator); len(d) > 0 do return d
	when ODIN_OS == .Windows {
		base := os.get_env("APPDATA", context.temp_allocator)
		if len(base) == 0 do base = home_dir()
		return path_join(base, "Vspice")
	} else when ODIN_OS == .Darwin {
		return path_join(home_dir(), "Library", "Application Support", "Vspice")
	} else {
		xdg := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
		if len(xdg) == 0 || !is_abs(xdg) do xdg = path_join(home_dir(), ".config")
		return path_join(xdg, "vspice")
	}
}

data_dir :: proc() -> string {
	when ODIN_OS == .Windows || ODIN_OS == .Darwin {
		return config_dir()
	} else {
		if d := os.get_env("VSPICE_CONFIG_DIR", context.temp_allocator); len(d) > 0 do return path_join(d, "data")
		xdg := os.get_env("XDG_DATA_HOME", context.temp_allocator)
		if len(xdg) == 0 || !is_abs(xdg) do xdg = path_join(home_dir(), ".local", "share")
		return path_join(xdg, "vspice")
	}
}

state_dir :: proc() -> string {
	// a test's own folder on every system (the model and symbol indexes are written here)
	if d := os.get_env("VSPICE_CONFIG_DIR", context.temp_allocator); len(d) > 0 do return path_join(d, "state")
	when ODIN_OS == .Windows {
		base := os.get_env("LOCALAPPDATA", context.temp_allocator)
		if len(base) == 0 do base = config_dir()
		return path_join(base, "Vspice")
	} else when ODIN_OS == .Darwin {
		return path_join(home_dir(), "Library", "Logs", "Vspice")
	} else {
		xdg := os.get_env("XDG_STATE_HOME", context.temp_allocator)
		if len(xdg) == 0 || !is_abs(xdg) do xdg = path_join(home_dir(), ".local", "state")
		return path_join(xdg, "vspice")
	}
}

// ---------------------------------------------------------------------------
// prefs.edn: state written by Vspice (EDN map, values kept as EDN text).

@(private = "file")
prefs: map[string]string
// the keys this process changed: saving writes them over the file as it is then, so that two
// Vspice processes (the schematic's, a waveform viewer's) do not undo each other's
@(private = "file")
prefs_changed: map[string]bool

prefs_path :: proc() -> string {return path_join(config_dir(), "prefs.edn")}

@(private = "file")
put_raw :: proc(key, text: string) {
	h := runtime.heap_allocator()
	if old, ok := prefs[key]; ok {
		if old == text do return
		delete(old, h)
		prefs[key] = strings.clone(text, h)
	} else {
		prefs[strings.clone(key, h)] = strings.clone(text, h)
	}
	if prefs_changed == nil do prefs_changed = make(map[string]bool, 16, h)
	if key not_in prefs_changed do prefs_changed[strings.clone(key, h)] = true
}

prefs_load :: proc() {
	prefs = make(map[string]string, 32, runtime.heap_allocator())
	text, ok := read_text(prefs_path(), context.temp_allocator)
	if !ok do return
	v, err := edn_parse(text, context.temp_allocator)
	if len(err) > 0 || v.kind != .Map {
		log.warnf("ignoring unreadable %s: %s", prefs_path(), err)
		return
	}
	for i := 0; i + 1 < len(v.items); i += 2 {
		k := v.items[i]
		if k.kind == .Keyword || k.kind == .String do put_raw(k.s, edn_to_string(v.items[i + 1]))
	}
	// read, not changed
	for k in prefs_changed do delete(k, runtime.heap_allocator())
	clear(&prefs_changed)
}

prefs_save :: proc() {
	// the file as it is now (another Vspice process may have written it), with this one's changes
	all := make(map[string]string, 64, context.temp_allocator)
	if text, ok := read_text(prefs_path(), context.temp_allocator); ok {
		if v, err := edn_parse(text, context.temp_allocator); len(err) == 0 && v.kind == .Map {
			for i := 0; i + 1 < len(v.items); i += 2 {
				k := v.items[i]
				if k.kind == .Keyword || k.kind == .String do all[k.s] = edn_to_string(v.items[i + 1])
			}
		}
	}
	for k, val in prefs do if k in prefs_changed || k not_in all do all[k] = val
	keys := make([dynamic]string, context.temp_allocator)
	for k in all do append(&keys, k)
	slice.sort(keys[:])
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, ";; Vspice state (EDN), written by Vspice. Your settings go in settings.edn.\n{")
	for k, i in keys {
		if i > 0 do strings.write_string(&b, "\n ")
		fmt.sbprintf(&b, ":%s %s", k, all[k])
	}
	strings.write_string(&b, "}\n")
	os.make_directory_all(config_dir())
	if !write_text_safe(prefs_path(), strings.to_string(b)) do log.errorf("cannot write %s", prefs_path())
}

pref_value :: proc(key: string) -> (Edn, bool) {
	raw, ok := prefs[key]
	if !ok do return {}, false
	v, err := edn_parse(raw, context.temp_allocator)
	return v, len(err) == 0
}

pref_get :: proc(key: string, default := "") -> string {
	v, ok := pref_value(key)
	if !ok do return default
	#partial switch v.kind {
	case .String, .Keyword, .Symbol: return v.s
	}
	return default
}

pref_f64 :: proc(key: string, default: f64) -> f64 {
	v, ok := pref_value(key)
	if !ok || !edn_is_num(v) do return default
	return edn_num(v)
}

pref_bool :: proc(key: string, default := false) -> bool {
	v, ok := pref_value(key)
	if !ok || v.kind != .Bool do return default
	return v.b
}

pref_list :: proc(key: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	v, ok := pref_value(key)
	if ok && edn_is_coll(v) {
		for x in v.items do if x.kind == .String && !is_blank(x.s) do append(&out, x.s)
	}
	return out[:]
}

// Changes are kept in memory; prefs_save writes them (at exit and after file operations).
pref_put :: proc(key, value: string) {put_raw(key, edn_quoted(value))}
pref_put_edn :: proc(key, edn_text: string) {put_raw(key, edn_text)}
pref_put_f64 :: proc(key: string, v: f64) {put_raw(key, edn_float_str(v))}
pref_put_bool :: proc(key: string, v: bool) {put_raw(key, "true" if v else "false")}
pref_put_list :: proc(key: string, xs: []string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for x, i in xs {
		if i > 0 do strings.write_byte(&b, ' ')
		edn_quote(&b, x)
	}
	strings.write_byte(&b, ']')
	put_raw(key, strings.to_string(b))
}

// ---------------------------------------------------------------------------
// User-editable config files with built-in defaults (settings, themes, shortcuts).

// Problems found in the user's config files, shown in the app (heap strings).
config_errors: [dynamic]string

config_error :: proc(msg: string) {
	for e in config_errors do if e == msg do return // (a setting is read many times, some on every frame)
	append(&config_errors, strings.clone(msg))
	log.warn(one_line(msg))
}

// Reads a config file from the config folder; writes the default text there when missing.
read_config_file :: proc(name, default_text: string) -> (text: string, path: string) {
	path = path_join(config_dir(), name)
	t, ok := read_text(path, context.temp_allocator)
	if ok do return t, path
	os.make_directory_all(config_dir())
	if write_text(path, default_text) do log.infof("wrote default %s", path)
	return default_text, path
}

// Watches config files and reloads them when they change on disk (reload; changed: with the
// file's path, for files of a kind: the Lua blocks, open schematics, their run folders).
Watched :: struct {
	path:    string,
	mtime:   i64,
	reload:  proc(),
	changed: proc(path: string),
	stamp:   proc(path: string) -> i64, // what changes with it (nil: the file's modification time)
}

@(private = "file")
watch_stamp :: proc(w: ^Watched) -> i64 {return w.stamp(w.path) if w.stamp != nil else file_mtime(w.path)}

watched: [dynamic]Watched
watch_next: f64

watch_file :: proc(path: string, reload: proc()) {
	for &w in watched do if w.path == path {
		w.mtime = file_mtime(path)
		return
	}
	append(&watched, Watched{path = strings.clone(path), mtime = file_mtime(path), reload = reload})
}

// Watches a file (or what stamp says of a path: a folder's files) whose change is handled with
// its path. Watched already: as it is now (Vspice wrote it itself).
watch_file_path :: proc(path: string, changed: proc(path: string), stamp: proc(path: string) -> i64 = nil) {
	for &w in watched do if w.path == path {
		w.changed, w.stamp = changed, stamp
		w.mtime = watch_stamp(&w)
		return
	}
	append(&watched, Watched{path = strings.clone(path), changed = changed, stamp = stamp})
	w := &watched[len(watched) - 1]
	w.mtime = watch_stamp(w)
}

// No longer watched (a schematic's tab closed).
watch_forget :: proc(path: string) {
	for i := len(watched) - 1; i >= 0; i -= 1 do if watched[i].path == path {
		delete(watched[i].path)
		ordered_remove(&watched, i)
	}
}

// Looked at again at the next check, changed or not (a file half written, a change that must
// wait for a dialog to close).
watch_again :: proc(path: string) {
	for &w in watched do if w.path == path do w.mtime = -1
}

// Called every main-loop pass (also while idle); checks the files about twice a second.
// True when one was reloaded.
watch_poll :: proc(now: f64) -> (reloaded: bool) {
	if now < watch_next do return
	watch_next = now + 0.5
	// by index: a handler may watch more files
	for i := 0; i < len(watched); i += 1 {
		w := &watched[i]
		m := watch_stamp(w)
		if m != 0 && m != w.mtime {
			w.mtime = m
			path, reload, changed := w.path, w.reload, w.changed
			if reload != nil {
				log.infof("%s changed, reloading", path)
				reload()
			} else {
				log.debugf("%s changed", path)
				changed(path)
			}
			reloaded = true
		}
	}
	return
}
