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
import "core:c"
import "core:dynlib"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "lua_plugin/lualex"

// Lua blocks: a part whose behaviour is a Lua file, run by the simulator at each time point
// (as QSPICE's C++ blocks are). The file declares the pins (inputs and outputs, typed double,
// int or bool) and the parameters in a table named block, and has a main function; see
// src/lua_plugin/block.odin for what the simulator calls.
//
// It runs in Vspice's plugin, an OSDI library with Lua inside (src/lua_plugin): ngspice and
// VACASK load it, Vspice too, to check a block (the same sandbox and opening the simulator
// uses). Vspice embeds it and writes it to the state folder. A block is a library entry of type
// LUA_TYPE with ports (its inputs, then its outputs), as a Verilog-A module is
// (device_files.odin): Vspice's own are in models/lua, imported files in the data folder's
// models/; a schematic keeps a copy of the ones it uses.

LUA_TYPE :: "LUA"
LUA_EXTS := []string{"lua"}

// Vspice's own Lua blocks (their symbols are in symbols/standard.edn)
LUA_BUILTIN := #load_directory("../models/lua")

// The plugin as built (make plugin); empty in a build without it.
LUA_PLUGIN :: #load("../build/vspice_lua.osdi", string) or_else ""

entry_is_lua :: proc(e: ^Lib_Entry) -> bool {return e != nil && e.model_type == LUA_TYPE}

// Whether a file's text is a Lua block's: a line "block = …" (a module has none). A block
// without its function main is still one: the check says what it lacks.
lua_text :: proc(text: string) -> bool {
	rest := text
	for l in strings.split_lines_iterator(&rest) {
		t := strings.trim_left_space(l)
		if !strings.has_prefix(t, "block") do continue
		t = strings.trim_left_space(t[5:])
		if strings.has_prefix(t, "=") do return true
	}
	return false
}

lua_runs_on :: proc(sim: ^Simulator_Def) -> bool {return sim.dialect == .Vacask || sim_is_ngspice(sim)}

// ---- the plugin

@(private = "file")
Plugin :: struct {
	tried: bool,
	path:  string, // where it was written
	err:   string, // why it cannot be used
	lib:   dynlib.Library,
	check: proc "c" (
		text: [^]u8, text_len: c.size_t, name: cstring, dir, lib, emb: cstring, full: c.int, out: [^]u8, cap: c.size_t,
	) -> c.size_t,
}

@(private = "file")
plugin: Plugin

// How long an unused plugin of another Vspice version is kept: that version may be open, and a
// netlist written with it names the file.
@(private = "file")
PLUGIN_KEPT :: 30 * 24 * time.Hour

// The plugin's file, there and whole; the ones not used for PLUGIN_KEPT removed when it has to be
// written. Its time is that of its last use (to a day).
lua_plugin_put :: proc(path: string) -> bool {
	now := time.now()
	unused :: proc(path: string, now: time.Time) -> time.Duration {
		t := file_mtime(path)
		return time.diff(time.Time{t}, now) if t > 0 else 0
	}
	if !file_exists(path) {
		dir := dir_of(path)
		_, old := list_dir(dir, {"osdi", FILE_PUT_TMP[1:]})
		for f in old {
			o := path_join(dir, f)
			if strings.has_prefix(f, "vspice_lua-") && unused(o, now) > PLUGIN_KEPT do os.remove(o)
		}
	}
	if !file_put(path, LUA_PLUGIN) do return false
	// (Windows refuses while another Vspice has it loaded, and does not let it be removed then)
	if unused(path, now) > 24 * time.Hour do _ = os.change_times(path, now, now)
	return true
}

// The plugin written to the state folder (under a name with its hash: a simulator still
// running keeps the one it loaded) and loaded; its path, or why there is none.
lua_plugin :: proc() -> (path, err: string) {
	p := &plugin
	if p.tried {
		// gone since (an older Vspice removes the others'): the simulator needs it
		if len(p.err) == 0 && !file_exists(p.path) && !lua_plugin_put(p.path) {
			return p.path, tcat("cannot write ", p.path)
		}
		return p.path, p.err
	}
	p.tried = true
	context.allocator = runtime.heap_allocator()
	if len(LUA_PLUGIN) == 0 {
		p.err = "this Vspice was built without the Lua plugin (make plugin, then make)"
		return p.path, p.err
	}
	h := hash.fnv64a(transmute([]u8)string(LUA_PLUGIN))
	p.path = strings.clone(path_join(state_dir(), "plugins", fmt.tprintf("vspice_lua-%016x.osdi", h)))
	if !lua_plugin_put(p.path) {
		p.err = strings.clone(tcat("cannot write ", p.path))
		return p.path, p.err
	}
	lib, ok := dynlib.load_library(p.path)
	if !ok {
		p.err = strings.clone(tcat("cannot load ", p.path, ": ", dynlib.last_error()))
		return p.path, p.err
	}
	p.lib = lib
	sym, found := dynlib.symbol_address(lib, "vspice_lua_check")
	if !found {
		p.err = strings.clone(tcat(p.path, " has no vspice_lua_check"))
		return p.path, p.err
	}
	p.check = auto_cast sym
	return p.path, ""
}

// ---- checking a block

Lua_Pin :: struct {
	name, type: string, // "double", "int", "bool"
}

Lua_Param :: struct {
	name, kind, def: string, // kind "number" or "bool"; def "2", "true"
}

// What the plugin found of a block's text: err, else its pins and parameters.
Lua_Check :: struct {
	err:             string,
	inputs, outputs: []Lua_Pin,
	params:          []Lua_Param, // by name
	fns:             []string, // the optional functions it has: setup, max_step
	note:            string, // a data file it reads is not here (beside the schematic): checked less
	prints:          []string,
}

// ---- trust: all of Lua for the user's own blocks

// The texts of the user's own blocks (the data folder's models/: imported, made or saved
// there), by hash. With :simulation :lua-full-access they have all of Lua; a schematic's copy
// of a block has it only when its text is one of them.
@(private = "file")
lua_trusted_texts: map[u64]bool

// Trusts a block's text: the user put it in their models folder.
lua_trust :: proc(text: string) {
	if lua_trusted_texts == nil do lua_trusted_texts = make(map[u64]bool, 16, runtime.heap_allocator())
	lua_trusted_texts[hash.fnv64a(transmute([]u8)text)] = true
}

// Whether a block's text has all of Lua now.
lua_is_trusted :: proc(text: string) -> bool {return S.lua_full && lua_trusted_texts[hash.fnv64a(transmute([]u8)text)]}

// The trusted hashes for the plugin, in the state folder's lua/trusted (none without
// :lua-full-access): only Vspice writes it, so a netlist cannot give a block all of Lua.
@(private = "file")
lua_trust_write :: proc() {
	b := strings.builder_make(context.temp_allocator)
	if S.lua_full {
		keys := make([dynamic]u64, context.temp_allocator)
		for k in lua_trusted_texts do append(&keys, k)
		slice.sort(keys[:])
		for k in keys do fmt.sbprintf(&b, "%016x\n", k)
	}
	text := strings.to_string(b)
	path := path_join(state_dir(), "lua", "trusted")
	if !file_put(path, text) do log.errorf("cannot write %s", path)
}

// Whether a file is in the user's models folder.
@(private = "file")
in_user_models :: proc(file: string) -> bool {
	return len(file) > 0 && dir_of(abs_path(file)) == abs_path(user_models_dir())
}

// ---- the files a block reads and the modules it requires

// What a Lua text names by a string: modules (require "a.b": "a/b.lua") and files
// (io.lines / io.open "curve.csv"), each once, in order. A name built at run time is not seen.
lua_refs :: proc(text: string) -> (modules, files: []string) {
	mods := make([dynamic]string, context.temp_allocator)
	fs := make([dynamic]string, context.temp_allocator)
	for call in ([?]string{"require", "io.lines", "io.open"}) {
		rest := text
		for {
			k := strings.index(rest, call)
			if k < 0 do break
			before := rest[k - 1] if k > 0 else ' '
			rest = rest[k + len(call):]
			if before == '_' || before == '.' || is_ident_char(before) do continue // other_require, x.io.open
			r := strings.trim_left(rest, " \t(")
			if len(r) == 0 || (r[0] != '"' && r[0] != '\'') do continue
			e := strings.index_byte(r[1:], r[0])
			if e < 0 do continue
			name := r[1:1 + e]
			// io.open(name, "w" / "a" / "r+" …): a file the block writes, not one it reads
			if call == "io.open" {
				m := strings.trim_left(r[2 + e:], " \t")
				if strings.has_prefix(m, ",") {
					m = strings.trim_left(m[1:], " \t")
					if len(m) > 1 && (m[0] == '"' || m[0] == '\'') {
						if me := strings.index_byte(m[1:], m[0]); me >= 0 && strings.contains_any(m[1:1 + me], "wa+") {
							continue
						}
					}
				}
			}
			if call == "require" {
				p, _ := strings.replace_all(name, ".", "/", context.temp_allocator)
				name = tcat(p, ".lua")
				if !slice.contains(mods[:], name) do append(&mods, name)
			} else if !slice.contains(fs[:], name) do append(&fs, name)
		}
	}
	return mods[:], fs[:]
}

// Whether a path a block gives can be copied and written back: relative, without "..".
@(private = "file")
lua_rel_ok :: proc(p: string) -> bool {
	if len(p) == 0 || p[0] == '/' || strings.contains_any(p, "\\:") do return false
	for part in strings.split(p, "/", context.temp_allocator) {
		if part == "" || part == "." || part == ".." do return false
	}
	return true
}

// A file a block names, in the folders the simulator looks in, in its order (the schematic's
// copies written out, the schematic's folder, the models folder): its path, or "".
@(private = "file")
lua_find_file :: proc(rel, base_dir, emb: string) -> string {
	if !lua_rel_ok(rel) do return ""
	for d in ([?]string{emb, base_dir, user_models_dir()}) do if len(d) > 0 {
		p := path_join(d, rel)
		if file_exists(p) do return p
	}
	return ""
}

// A file a block names, as a walk finds it: its text and where it is from.
Lua_Ref :: struct {
	rel, from, text: string,
}

// What Lua texts name (modules; with files, data files too), followed through the modules,
// each once: find gives a name's text and where it is from (ok false: left out).
@(private = "file")
lua_ref_walk :: proc(
	texts: []string, files: bool, find: proc(rel: string, data: rawptr) -> (text, from: string, ok: bool), data: rawptr,
) -> []Lua_Ref {
	out := make([dynamic]Lua_Ref, context.temp_allocator)
	queue := make([dynamic]string, context.temp_allocator)
	add :: proc(queue: ^[dynamic]string, text: string, files: bool) {
		m, f := lua_refs(text)
		append(queue, ..m)
		if files do append(queue, ..f)
	}
	for t in texts do add(&queue, t, files)
	seen := make(map[string]bool, 16, context.temp_allocator)
	for len(queue) > 0 {
		rel := pop_front(&queue)
		if seen[rel] || !lua_rel_ok(rel) do continue
		seen[rel] = true
		text, from, ok := find(rel, data)
		if !ok do continue
		append(&out, Lua_Ref{rel, from, text})
		if strings.has_suffix(rel, ".lua") do add(&queue, text, files)
	}
	return out[:]
}

// A file a block names as the folders have it (not the schematic's copies): its text and
// which folder; ok false when they have none (or it cannot be copied: over 4 MiB, not text).
lua_folder_file :: proc(rel, base_dir: string) -> (text, from: string, ok: bool) {
	MAX_FILE :: 4 << 20
	p := lua_find_file(rel, base_dir, "")
	if len(p) == 0 do return "", "", false
	t, read := read_text(p, context.temp_allocator)
	if !read || len(t) > MAX_FILE || strings.index_byte(t, 0) >= 0 {
		log.warnf("%s: not copied into the schematic (more than 4 MiB, or not text)", p)
		return "", "", false
	}
	return t, "the schematic's folder" if len(base_dir) > 0 && p == path_join(base_dir, rel) else
		"your models folder", true
}

// The schematic's copies of the files its Lua blocks name (with sch_embed): the copy it had
// (old: what it was simulated with, as for models), else what the folders have. Modules are
// followed (what they name, too); copies no longer named are dropped.
lua_embed_files :: proc(s: ^Schematic, base_dir: string, old: []Embedded_Model) {
	Ctx :: struct {
		base_dir: string,
		old:      []Embedded_Model,
	}
	ctx := Ctx{base_dir, old}
	texts := make([dynamic]string, context.temp_allocator)
	for e in s.embedded do if lua_text(e.text) do append(&texts, e.text)
	find :: proc(rel: string, data: rawptr) -> (text, from: string, ok: bool) {
		ctx := (^Ctx)(data)
		for o in ctx.old do if o.name == rel do return o.text, o.from, true
		return lua_folder_file(rel, ctx.base_dir)
	}
	for r in lua_ref_walk(texts[:], true, find, &ctx) {
		append(&s.embedded_files, Embedded_Model{
			name = strings.clone(r.rel), from = strings.clone(r.from), text = strings.clone(r.text),
		})
	}
}

// Whether the folders here have another version of a file the schematic keeps a copy of.
lua_file_differs :: proc(e: Embedded_Model, base_dir: string) -> bool {
	t, _, ok := lua_folder_file(e.name, base_dir)
	return ok && t != e.text
}

// Uses the folders' versions of the files the texts name, followed through the modules (as the
// folders have them), whose copies in the schematic differ: those copies are dropped, and the
// next save (sch_embed) copies the folders' versions. Gives the names switched.
lua_files_use_folders :: proc(s: ^Schematic, base_dir: string, texts: []string) -> []string {
	switched := make([dynamic]string, context.temp_allocator)
	find :: proc(rel: string, data: rawptr) -> (text, from: string, ok: bool) {
		return lua_folder_file(rel, (^string)(data)^)
	}
	dir := base_dir
	for r in lua_ref_walk(texts, true, find, &dir) {
		for e in s.embedded_files do if e.name == r.rel {
			if e.text != r.text do append(&switched, strings.clone(r.rel, context.temp_allocator))
			break
		}
	}
	for n in switched do copies_drop(&s.embedded_files, n)
	return switched[:]
}

// The schematic's copies written out for the simulator, in the state folder's lua/files/<hash>/
// (the same copies, the same folder): its path, "" when it has none.
lua_files_dir :: proc(s: ^Schematic) -> string {
	if len(s.embedded_files) == 0 do return ""
	h := u64(14695981039346656037)
	for e in s.embedded_files {
		h ~= hash.fnv64a(transmute([]u8)e.name)
		h = h * 1099511628211 ~ hash.fnv64a(transmute([]u8)e.text)
	}
	dir := path_join(state_dir(), "lua", "files", fmt.tprintf("%016x", h))
	for e in s.embedded_files {
		if !lua_rel_ok(e.name) do continue // never a path out of the folder
		p := path_join(dir, e.name)
		if !file_put(p, e.text) do log.errorf("cannot write %s", p)
	}
	return dir
}

// A hash of the modules a text requires (and theirs), as the folders have them: a changed
// module checks the blocks that use it again.
@(private = "file")
lua_modules_hash :: proc(text, base_dir, emb: string) -> u64 {
	dirs := [2]string{base_dir, emb}
	find :: proc(rel: string, data: rawptr) -> (text, from: string, ok: bool) {
		d := (^[2]string)(data)
		p := lua_find_file(rel, d[0], d[1])
		if len(p) == 0 do return "", "", false
		t, read := read_text(p, context.temp_allocator)
		return t, p, read
	}
	h := u64(0)
	for r in lua_ref_walk({text}, false, find, &dirs) do h = h * 31 ~ hash.fnv64a(transmute([]u8)r.text)
	return h
}

// ---- checking

// A block's text checked (name: its file's, for messages), with all of Lua when it is trusted,
// its files and modules looked for in base_dir (the schematic's folder: a netlist's check), the
// models folder and emb (the schematic's copies written out): kept per text, folders and
// modules (a module changed checks it again), as the part dialog and the netlists ask again
// and again.
lua_check :: proc(text, name: string, base_dir := "", emb := "") -> ^Lua_Check {
	@(static) cache: map[u64]^Lua_Check
	full := lua_is_trusted(text)
	key := hash.fnv64a(transmute([]u8)text) ~ hash.fnv64a(transmute([]u8)name) ~ (1 if full else 0)
	key = key * 31 ~ hash.fnv64a(transmute([]u8)tcat(base_dir, "\n", emb)) ~ lua_modules_hash(text, base_dir, emb)
	if ch, ok := cache[key]; ok do return ch
	context.allocator = runtime.heap_allocator()
	if cache == nil do cache = make(map[u64]^Lua_Check)
	ch := new(Lua_Check)
	cache[key] = ch
	_, perr := lua_plugin()
	if len(perr) > 0 {
		ch.err = strings.clone(perr)
		return ch
	}
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	lib := strings.clone_to_cstring(user_models_dir(), context.temp_allocator)
	cdir := strings.clone_to_cstring(abs_path(base_dir) if len(base_dir) > 0 else "", context.temp_allocator)
	cemb := strings.clone_to_cstring(emb, context.temp_allocator)
	buf := make([]u8, 4096, context.temp_allocator)
	n := int(plugin.check(
		raw_data(text), c.size_t(len(text)), cname, cdir, lib, cemb, c.int(full), raw_data(buf), c.size_t(len(buf)),
	))
	if n > len(buf) {
		buf = make([]u8, n, context.temp_allocator)
		n = int(plugin.check(
			raw_data(text), c.size_t(len(text)), cname, cdir, lib, cemb, c.int(full), raw_data(buf), c.size_t(len(buf)),
		))
	}
	ins := make([dynamic]Lua_Pin)
	outs := make([dynamic]Lua_Pin)
	params := make([dynamic]Lua_Param)
	fns := make([dynamic]string)
	prints := make([dynamic]string)
	answer := string(buf[:min(n, len(buf))])
	for l in strings.split_lines_iterator(&answer) {
		f := strings.split(l, "\t", context.temp_allocator)
		switch {
		case f[0] == "error" && len(f) >= 2: ch.err = strings.clone(f[1])
		case f[0] == "in" && len(f) >= 3: append(&ins, Lua_Pin{strings.clone(f[1]), strings.clone(f[2])})
		case f[0] == "out" && len(f) >= 3: append(&outs, Lua_Pin{strings.clone(f[1]), strings.clone(f[2])})
		case f[0] == "param" && len(f) >= 4:
			append(&params, Lua_Param{strings.clone(f[1]), strings.clone(f[2]), strings.clone(f[3])})
		case f[0] == "fn" && len(f) >= 2: append(&fns, strings.clone(f[1]))
		case f[0] == "note" && len(f) >= 2: ch.note = strings.clone(f[1])
		case f[0] == "print" && len(f) >= 2: append(&prints, strings.clone(f[1]))
		}
	}
	ch.inputs, ch.outputs, ch.params, ch.fns, ch.prints = ins[:], outs[:], params[:], fns[:], prints[:]
	return ch
}

// A Lua file's block as a library entry, named after the file: its ports are its inputs, then
// its outputs (none when it has an error: lua_check says which).
lua_parse_into :: proc(list: ^[dynamic]Lib_Entry, text: string, origin: Lib_Origin, file := "") {
	stem := stem_name(file) if len(file) > 0 else "lua_block"
	if origin == .Library && in_user_models(file) do lua_trust(text)
	ch := lua_check(text, tcat(stem, ".lua"))
	ports := make([]string, len(ch.inputs) + len(ch.outputs))
	for p, i in ch.inputs do ports[i] = strings.clone(p.name)
	for p, i in ch.outputs do ports[len(ch.inputs) + i] = strings.clone(p.name)
	append(list, Lib_Entry{
		name = strings.clone(lower(stem)), shown = strings.clone(stem), model_type = strings.clone(LUA_TYPE),
		text = strings.clone(text), origin = origin, file = strings.clone(file), ports = ports, pins = ports,
	})
}

// The parameters of a Lua block's entry (temporary), for the part dialog.
lua_entry_params :: proc(e: ^Lib_Entry) -> []Entry_Param {
	out := make([dynamic]Entry_Param, context.temp_allocator)
	entry_load(e)
	ch := lua_check(e.text, lua_file_name(e))
	for p in ch.params do append(&out, Entry_Param{p.name, p.def, "true or false" if p.kind == "bool" else ""})
	return out[:]
}

@(private = "file")
lua_file_name :: proc(e: ^Lib_Entry) -> string {return tcat(e.shown, ".lua")}

// A Lua block's ports' sides on its symbol: 'l' for an input, 'r' for an output (nil for
// another entry).
lua_port_sides :: proc(e: ^Lib_Entry) -> []u8 {
	if !entry_is_lua(e) do return nil
	entry_load(e)
	ch := lua_check(e.text, lua_file_name(e))
	if len(ch.err) > 0 do return nil
	out := make([]u8, len(ch.inputs) + len(ch.outputs), context.temp_allocator)
	for i in 0 ..< len(out) do out[i] = 'l' if i < len(ch.inputs) else 'r'
	return out
}

// ---- in a netlist

// The block's text in the state folder's lua/, under its name and hash (the simulator reads
// it from there, as it is when the netlist was made). The netlist names it without the folder,
// in lower case (ngspice writes a string parameter so): the plugin looks in lua/ beside its own
// folder (plugins/). Its name, or "" and why when it cannot be written.
@(private = "file")
lua_script_file :: proc(e: ^Lib_Entry) -> (name, err: string) {
	entry_load(e)
	dir := path_join(state_dir(), "lua")
	// letters, digits and _ only: ngspice reads no space or quote in a string parameter
	stem := transmute([]u8)strings.clone(lower(e.shown), context.temp_allocator)
	for &ch in stem do if !((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) do ch = '_'
	name = fmt.tprintf("%s-%016x.lua", string(stem), hash.fnv64a(transmute([]u8)e.text))
	path := path_join(dir, name)
	if !file_put(path, e.text) do return "", tcat("cannot write ", path)
	return name, ""
}

// A text in hex (ngspice writes a text parameter in lower case: a path would change).
@(private = "file")
hex_text :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ch in transmute([]u8)s do fmt.sbprintf(&b, "%02x", ch)
	return strings.to_string(b)
}

// What a part of Lua block e needs in a netlist: its model's name and line (the plugin's
// descriptor for its pin counts), and the instance's parameters after the nodes: the file,
// the input count, the parameters its value sets (p1 … by the block's parameter order) and the
// folders its files are in (dir: the schematic's; lib: the models folder; emb: the
// schematic's copies). value: the part's ("amp gain=3"); vacask: numbers as VACASK reads them.
lua_use :: proc(e: ^Lib_Entry, value: string, vacask: bool, nl: ^Netlist) -> (model, model_line, tail, err: string) {
	plugin_path, perr := lua_plugin()
	if len(perr) > 0 do return "", "", "", perr
	if !vacask && strings.contains_any(plugin_path, "\"'") {
		return "", "", "", tcat(
			"the state folder's path has a quote, which ngspice cannot read in a netlist (VACASK can): ", plugin_path,
		)
	}
	entry_load(e)
	ch := lua_check(e.text, lua_file_name(e), nl.base_dir, nl.lua_files)
	if len(ch.err) > 0 do return "", "", "", ch.err
	file, ferr := lua_script_file(e)
	if len(ferr) > 0 do return "", "", "", ferr
	lua_trust_write()
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b, "file=\"%s\" inputs=%s", file,
		vacask_num(f64(len(ch.inputs)), real = true) if vacask else itoa(len(ch.inputs)),
	)
	if len(nl.base_dir) > 0 do fmt.sbprintf(&b, " dir=\"%s\"", hex_text(abs_path(nl.base_dir)))
	fmt.sbprintf(&b, " lib=\"%s\"", hex_text(abs_path(user_models_dir())))
	if len(nl.lua_files) > 0 do fmt.sbprintf(&b, " emb=\"%s\"", hex_text(nl.lua_files))
	f := strings.fields(value, context.temp_allocator)
	for w in f[1:] {
		eq := strings.index_byte(w, '=')
		if eq <= 0 {
			return "", "", "", fmt.tprintf("\"%s\": a Lua block's value is its name and name=value parameters", w)
		}
		k, v := w[:eq], w[eq + 1:]
		pi := -1
		for p, i in ch.params do if strings.equal_fold(p.name, k) do pi = i
		if pi < 0 {
			names := make([dynamic]string, context.temp_allocator)
			for p in ch.params do append(&names, p.name)
			return "", "", "", fmt.tprintf(
				"Lua block %s has no parameter %s (it has: %s)", e.shown, k,
				strings.join(names[:], " ", context.temp_allocator) if len(names) > 0 else "none",
			)
		}
		x := v
		if ch.params[pi].kind == "bool" {
			switch lower(v) {
			case "true", "1": x = "1"
			case "false", "0": x = "0"
			case: return "", "", "", fmt.tprintf("parameter %s of %s is true or false, not %s", k, e.shown, v)
			}
			if vacask do x = tcat(x, ".0")
		} else if vacask {
			x = vacask_value(v)
			if n, ok := parse_eng(v); ok && is_number_token(v) do x = vacask_num(n, real = true)
		}
		fmt.sbprintf(&b, " p%d=%s", pi + 1, x)
	}
	model = tcat("lua_", lower(e.shown))
	desc := fmt.tprintf("vspice_lua_%d_%d", len(ch.inputs), len(ch.outputs))
	model_line = fmt.tprintf("model %s %s", model, desc) if vacask else fmt.tprintf(".model %s %s", model, desc)
	return model, model_line, strings.to_string(b), ""
}

// A Lua block's part in a SPICE netlist (ngspice): an N element of the plugin's model, its
// nodes in the block's port order, then ground (the block's reference). The model lines go
// into models (once each), and the netlist loads the plugin (lua_spice_lines).
lua_spice_instance :: proc(
	nl: ^Netlist, b: ^strings.Builder, c: ^Comp, sym: ^Symbol, e: ^Lib_Entry, nodes: []string, models: ^[dynamic]string,
) {
	order, perr := subckt_pin_map(e, sym, c)
	if len(perr) > 0 {
		append(&nl.errors, fmt.tprintf("%s: %s", c.ref, perr))
		return
	}
	_, model_line, tail, err := lua_use(e, c.value, false, nl)
	if len(err) > 0 {
		append(&nl.errors, fmt.tprintf("%s: %s", c.ref, err))
		return
	}
	add_unique(models, model_line)
	inst := c.ref if len(c.ref) > 0 && (c.ref[0] == 'N' || c.ref[0] == 'n') else tcat("N", c.ref)
	strings.write_string(b, inst)
	for k in order do fmt.sbprintf(b, " %s", nodes[k])
	fmt.sbprintf(b, " 0 %s %s\n", lower(tcat("lua_", e.shown)), tail)
}

// The first ngspice that loads the plugin: it is OSDI 0.5, and ngspice 43 and older take
// OSDI 0.3 only (src/osdi/osdiregistry.c), saying no more than that it "couldn't be loaded".
LUA_NGSPICE_MIN :: 44

// Why the ngspice that says version (as sim_version has it: "ngspice-42") cannot run Lua
// blocks; "" when it can, or when its version is not known (it then says so itself).
lua_ngspice_too_old :: proc(version: string) -> string {
	v := strings.trim_prefix(lower(version), "ngspice-")
	if len(v) == len(version) do return ""
	n := 0
	for i := 0; i < len(v) && v[i] >= '0' && v[i] <= '9'; i += 1 do n = n * 10 + int(v[i] - '0')
	if n == 0 || n >= LUA_NGSPICE_MIN do return ""
	return fmt.tprintf(
		"Lua blocks need ngspice %d or later; this one is %s (it cannot load their plugin). Install a newer ngspice, " +
		"or run on VACASK.",
		LUA_NGSPICE_MIN, version,
	)
}

// The lines a SPICE netlist with Lua blocks needs: their models, and the plugin loaded
// before the circuit is read.
lua_spice_lines :: proc(b: ^strings.Builder, models: []string) {
	if len(models) == 0 do return
	path, _ := lua_plugin()
	// (in single quotes ngspice keeps a space in a path; double ones it takes as part of the name)
	fmt.sbprintf(
		b, strings.contains_any(path, " \t") ? ".control\npre_osdi '%s'\n.endc\n" : ".control\npre_osdi %s\n.endc\n",
		path,
	)
	for m in models do fmt.sbprintf(b, "%s\n", m)
}

// ---- a block's pins in its text

// A pin a block is to have: its name, and the name it has in the code now ("": a new pin).
Lua_Pin_Want :: struct {
	name, old: string,
}

// A list of the block table (inputs or outputs) in a text: its braces (open -1: the table
// has no such list) and its items.
@(private = "file")
Lua_List :: struct {
	open, close: int,
	items:       []Lua_Item,
}

// An item of a list, without its comma (text[from:to]), and its pin's name: its first string
// (text[name_from:name_to]).
@(private = "file")
Lua_Item :: struct {
	from, to:           int,
	name:               string,
	name_from, name_to: int,
}

@(private = "file")
lua_skip_space :: proc(code: string, i: int) -> int {
	i := i
	for i < len(code) && strings.is_space(rune(code[i])) do i += 1
	return i
}

// The "{" of "<word> = {" between from and to, at the depth of from: -1 when none.
@(private = "file")
lua_table_of :: proc(code, word: string, from, to: int) -> int {
	depth := 0
	for i := from; i < to; i += 1 {
		switch code[i] {
		case '{': depth += 1
		case '}': depth -= 1
		}
		if depth != 0 || !strings.has_prefix(code[i:], word) do continue
		if i > 0 && is_ident_char(code[i - 1]) do continue
		r := i + len(word)
		if r < len(code) && is_ident_char(code[r]) do continue
		r = lua_skip_space(code, r)
		if r >= len(code) || code[r] != '=' || (r + 1 < len(code) && code[r + 1] == '=') do continue
		r = lua_skip_space(code, r + 1)
		if r < len(code) && code[r] == '{' do return r
	}
	return -1
}

// The "}" that closes the "{" at open: -1 when none does.
@(private = "file")
lua_closing :: proc(code: string, open: int) -> int {
	depth := 0
	for i in open ..< len(code) {
		switch code[i] {
		case '{': depth += 1
		case '}':
			depth -= 1
			if depth == 0 do return i
		}
	}
	return -1
}

// The block table's inputs and outputs lists of a text; code: the text's code (lualex);
// block: the block table's "{".
@(private = "file")
lua_lists :: proc(text: string) -> (code: string, block: int, lists: [2]Lua_List, err: string) {
	code = lualex.code(text, context.temp_allocator) // positions in it are the text's
	block = lua_table_of(code, "block", 0, len(code))
	close := lua_closing(code, block) if block >= 0 else -1
	if close < 0 do return code, -1, {}, "no block = { … } table in the code"
	for field, k in ([2]string{"inputs", "outputs"}) {
		l := Lua_List{open = lua_table_of(code, field, block + 1, close), close = -1}
		if l.open >= 0 {
			l.close = lua_closing(code, l.open)
			items := make([dynamic]Lua_Item, context.temp_allocator)
			depth := 0
			start := l.open + 1
			for i in l.open + 1 ..= l.close {
				switch code[i] {
				case '{', '(', '[': depth += 1
				case ')', ']': depth -= 1
				case '}': if i < l.close do depth -= 1
				}
				if (code[i] != ',' || depth != 0) && i != l.close do continue
				from, to := lua_skip_space(code, start), i
				for to > from && strings.is_space(rune(code[to - 1])) do to -= 1
				start = i + 1
				if from >= to do continue
				it := Lua_Item{from = from, to = to}
				if q := strings.index_any(code[from:to], "\"'"); q >= 0 {
					it.name_from = from + q + 1
					if e := strings.index_byte(code[it.name_from:to], code[from + q]); e >= 0 {
						it.name_to = it.name_from + e
						it.name = text[it.name_from:it.name_to]
					}
				}
				append(&items, it)
			}
			l.items = items[:]
		}
		lists[k] = l
	}
	return
}

// The names main gives its inputs and outputs (function main(t, input, output, …); older
// blocks have inp and out).
@(private = "file")
lua_step_params :: proc(code: string) -> (inp, out: string) {
	inp, out = "input", "output"
	k := strings.index(code, "function main")
	if k < 0 do return
	r := lua_skip_space(code, k + len("function main"))
	if r >= len(code) || code[r] != '(' do return
	e := strings.index_byte(code[r:], ')')
	if e < 0 do return
	params := strings.split(code[r + 1:r + e], ",", context.temp_allocator)
	if len(params) > 1 do inp = strings.trim_space(params[1])
	if len(params) > 2 do out = strings.trim_space(params[2])
	return
}

// Where the code (of text) reads a pin as <param>.<name> or <param>["<name>"]: the ranges of name.
@(private = "file")
lua_pin_uses :: proc(text, code, param, name: string) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	if len(param) == 0 || len(name) == 0 do return out[:]
	for i := 0; i < len(code); {
		k := strings.index(code[i:], param)
		if k < 0 do break
		k += i
		i = k + len(param)
		if k > 0 && (is_ident_char(code[k - 1]) || code[k - 1] == '.') do continue
		r := lua_skip_space(code, i)
		if r < len(code) && code[r] == '[' {
			// (the strings' text is blank in code: read in the text)
			r = lua_skip_space(code, r + 1)
			e := r + 1 + len(name)
			if e < len(code) && (code[r] == '"' || code[r] == '\'') && code[e] == code[r] && text[r + 1:e] == name {
				append(&out, [2]int{r + 1, e})
			}
			continue
		}
		if r >= len(code) || code[r] != '.' || (r + 1 < len(code) && code[r + 1] == '.') do continue
		r = lua_skip_space(code, r + 1)
		e := r + len(name)
		if !strings.has_prefix(code[r:], name) || (e < len(code) && is_ident_char(code[e])) do continue
		append(&out, [2]int{r, e})
	}
	return out[:]
}

// A text with its pieces text[from:to] replaced (pieces that do not overlap).
@(private = "file")
Lua_Edit :: struct {
	from, to: int,
	text:     string,
}

@(private = "file")
lua_apply :: proc(text: string, edits: []Lua_Edit) -> string {
	slice.sort_by(edits, proc(a, b: Lua_Edit) -> bool {return a.from > b.from})
	res := text
	for e in edits do res = tcat(res[:e.from], e.text, res[e.to:])
	return res
}

// A block's text with the pins of its block table's inputs and outputs as given: renamed
// (with the code's uses, input.old → input.new), taken out, moved to the other list (with their
// types) and added (as doubles) at the lists' ends; the rest of the text as it is. Refused
// (err) while the code still uses a pin taken out or moved (input.x for an x that is no longer
// an input).
lua_set_pins :: proc(text: string, inputs, outputs: []Lua_Pin_Want) -> (res: string, err: string) {
	want := [2][]Lua_Pin_Want{inputs, outputs}
	ROLE := [2]string{"input", "output"}
	text := text
	code, _, lists, lerr := lua_lists(text)
	if len(lerr) > 0 do return "", lerr
	inp, out := lua_step_params(code)
	params := [2]string{inp, out}
	// where each pin goes: its list and its want; uses of one taken out or moved refused
	find :: proc(want: [2][]Lua_Pin_Want, old: string) -> (list: int, w: Lua_Pin_Want) {
		if len(old) > 0 do for l in 0 ..< 2 do for x in want[l] do if x.old == old do return l, x
		return -1, {}
	}
	refused := make([dynamic]string, context.temp_allocator)
	for l in 0 ..< 2 do for it in lists[l].items {
		to, _ := find(want, it.name)
		uses := lua_pin_uses(text, code, params[l], it.name)
		if to != l {
			if len(uses) == 0 do continue
			lines := make([dynamic]string, context.temp_allocator)
			for u in uses do append(&lines, fmt.tprintf("%d", strings.count(text[:u[0]], "\n") + 1))
			fate := "deleted" if to < 0 else tcat("now an ", ROLE[to])
			append(&refused, fmt.tprintf(
				"%s (%s) is used as %s.%s on line %s", it.name, fate, params[l], it.name,
				strings.join(lines[:], ", ", context.temp_allocator),
			))
		}
	}
	if len(refused) > 0 {
		return "", tcat(strings.join(refused[:], "; ", context.temp_allocator), ": change the code first (Edit Lua…)")
	}
	// a text without item i of a list, and its comma
	without :: proc(text: string, items: []Lua_Item, i: int) -> string {
		from, to := items[i].from, items[i].to
		if i + 1 < len(items) do to = items[i + 1].from
		else if i > 0 do from = items[i - 1].to
		return tcat(text[:from], text[to:])
	}
	// taken out first: a pin renamed may take the name of one taken out
	removing: for {
		for l in 0 ..< 2 do for it, i in lists[l].items do if to, _ := find(want, it.name); to < 0 {
			text = without(text, lists[l].items, i)
			code, _, lists, _ = lua_lists(text)
			continue removing
		}
		break
	}
	edits := make([dynamic]Lua_Edit, context.temp_allocator)
	for l in 0 ..< 2 do for it in lists[l].items {
		to, w := find(want, it.name)
		if to != l || w.name == it.name do continue
		uses := lua_pin_uses(text, code, params[l], it.name)
		append(&edits, Lua_Edit{it.name_from, it.name_to, w.name})
		for u in uses do append(&edits, Lua_Edit{u[0], u[1], w.name})
	}
	// moved pins: renamed in place first, moved below
	for l in 0 ..< 2 do for it in lists[l].items {
		to, w := find(want, it.name)
		if to >= 0 && to != l && w.name != it.name do append(&edits, Lua_Edit{it.name_from, it.name_to, w.name})
	}
	res = lua_apply(text, edits[:])
	// moved: taken out one at a time, the lists read again after each (name, item)
	moved := [2][dynamic][2]string{
		make([dynamic][2]string, context.temp_allocator), make([dynamic][2]string, context.temp_allocator),
	}
	has :: proc(ws: []Lua_Pin_Want, name: string) -> bool {
		for w in ws do if w.name == name do return true
		return false
	}
	outer: for {
		_, _, ls, _ := lua_lists(res)
		for l in 0 ..< 2 do for it, i in ls[l].items {
			if has(want[l], it.name) do continue
			if has(want[1 - l], it.name) {
				append(&moved[1 - l], [2]string{it.name, strings.clone(res[it.from:it.to], context.temp_allocator)})
			}
			res = without(res, ls[l].items, i)
			continue outer
		}
		break
	}
	// added (and moved) at the lists' ends
	code2, block, ls, _ := lua_lists(res)
	adds := make([dynamic]Lua_Edit, context.temp_allocator)
	for l in 0 ..< 2 {
		texts := make([dynamic]string, context.temp_allocator)
		for w in want[l] {
			there := false
			for it in ls[l].items do if it.name == w.name do there = true
			if there do continue
			item := tcat("{\"", w.name, "\", \"double\"}")
			for m in moved[l] do if m[0] == w.name do item = m[1]
			append(&texts, item)
		}
		if len(texts) == 0 do continue
		pins := strings.join(texts[:], ", ", context.temp_allocator)
		field := "inputs" if l == 0 else "outputs"
		if ls[l].open < 0 {
			append(&adds, Lua_Edit{block + 1, block + 1, tcat("\n  ", field, " = { ", pins, " },")})
			continue
		}
		fo, fc := ls[l].open, ls[l].close
		last := fc - 1 // the list's last item (or its "{")
		for last > fo && strings.is_space(rune(code2[last])) do last -= 1
		switch {
		case last == fo: append(&adds, Lua_Edit{fo + 1, fo + 1, tcat(" ", pins, " ")})
		case code2[last] == ',': append(&adds, Lua_Edit{last + 1, last + 1, tcat(" ", pins)})
		case: append(&adds, Lua_Edit{last + 1, last + 1, tcat(", ", pins)})
		}
	}
	return lua_apply(res, adds[:]), ""
}

// The pins of a block of the library set (lua_set_pins): checked, written and imported again
// (a symbol drawn for it is kept while its pins fit). What changed ("added x (input), …"),
// else err.
lua_block_set_pins :: proc(e: ^Lib_Entry, inputs, outputs: []Lua_Pin_Want) -> (note: string, err: string) {
	file, perr := lua_block_file(e)
	if len(perr) > 0 do return "", perr
	path := strings.clone(file, context.temp_allocator) // the entry goes with the library's reload
	ROLE := [2]string{"input", "output"}
	want := [2][]Lua_Pin_Want{inputs, outputs}
	for l in 0 ..< 2 do for w in want[l] {
		if !is_identifier(w.name) {
			return "", tcat(
				"the pin ", w.name, ": letters, digits and _ (the code reads it as input.", w.name, " or output.",
				w.name, ")",
			)
		}
	}
	text, read := read_text(path, context.temp_allocator)
	if !read do return "", tcat("cannot read ", path)
	changed, serr := lua_set_pins(text, inputs, outputs)
	if len(serr) > 0 do return "", tcat(base_name(path), ": ", serr)
	if changed == text do return "", ""
	// what changed, for the message
	said := make([dynamic]string, context.temp_allocator)
	sides := lua_port_sides(e)
	for l in 0 ..< 2 do for w in want[l] {
		switch {
		case len(w.old) == 0: append(&said, tcat("added ", w.name, " (", ROLE[l], ")"))
		case w.old != w.name: append(&said, tcat("renamed ", w.old, " to ", w.name))
		}
		for p, i in e.pins {
			if len(w.old) > 0 && p == w.old && i < len(sides) && (sides[i] == 'r') != (l == 1) {
				append(&said, tcat(w.name, " now an ", ROLE[l]))
			}
		}
	}
	for p in e.pins {
		kept := false
		for l in 0 ..< 2 do for w in want[l] do if w.old == p do kept = true
		if !kept do append(&said, tcat("deleted ", p))
	}
	if in_user_models(path) do lua_trust(changed) // the user's own
	if ch := lua_check(changed, base_name(path)); len(ch.err) > 0 {
		return "", tcat(base_name(path), " with these pins: ", ch.err)
	}
	if !write_text_safe(path, changed) do return "", tcat("cannot write ", path)
	if res, ok := import_model_file(path); !ok do return "", res.message
	library_reload()
	return tcat(strings.join(said[:], ", ", context.temp_allocator), " in ", path), ""
}

// ---- a new block

Lua_New_Pin :: struct {
	name, type: string,
}

// Reads "inp a:bool n:int" into pins (double when no type is given); what: "inputs" or
// "outputs", for the error. A pin's name must be one (it is written into the code: input.<name>);
// the rest (its type, names given twice …) is the plugin's to check, with the block made of
// them (lua_new_block).
lua_parse_pins :: proc(s, what: string) -> (pins: []Lua_New_Pin, err: string) {
	out := make([dynamic]Lua_New_Pin, context.temp_allocator)
	for w in strings.fields(s, context.temp_allocator) {
		name, _, typ := strings.partition(w, ":")
		if !is_identifier(name) || (name[0] >= '0' && name[0] <= '9') {
			return nil, fmt.tprintf("%s: %s is no name (letters, digits and _, starting with a letter)", what, name)
		}
		append(&out, Lua_New_Pin{name, typ if len(typ) > 0 else "double"})
	}
	return out[:], ""
}

// Reads "gain=2 enable=true f=1k" into name, default pairs, a default as Lua writes it ("1000").
lua_parse_params :: proc(s: string) -> (params: [][2]string, err: string) {
	out := make([dynamic][2]string, context.temp_allocator)
	for w in strings.fields(s, context.temp_allocator) {
		k, _, v := strings.partition(w, "=")
		if v != "true" && v != "false" {
			x, ok := parse_eng(v)
			if !ok || len(v) == 0 {
				return nil, fmt.tprintf("parameters: %s's default is a number or true/false, not \"%s\"", k, v)
			}
			v = fmt.tprintf("%.12g", x)
		}
		append(&out, [2]string{k, v})
	}
	return out[:], ""
}

// The text of a new block: its declaration, setup and main to fill in, and what may be used.
lua_boilerplate :: proc(name: string, inputs, outputs: []Lua_New_Pin, params: [][2]string) -> string {
	b := strings.builder_make(context.temp_allocator)
	pin_list :: proc(b: ^strings.Builder, pins: []Lua_New_Pin) {
		strings.write_string(b, "{")
		// (fmt reads a "{" as an argument's index: written as text)
		for p, i in pins {
			strings.write_string(b, ", {\"" if i > 0 else " {\"")
			fmt.sbprintf(b, "%s\", \"%s\"", p.name, p.type)
			strings.write_string(b, "}")
		}
		strings.write_string(b, " }" if len(pins) > 0 else "}")
	}
	fmt.sbprintf(&b, "-- %s: a Lua block of Vspice. Save the file: Vspice checks it and updates the part.\n", name)
	strings.write_string(&b, `--
-- The simulator (ngspice or VACASK) calls main at every time point it tries. Pins are
-- voltages to ground, typed:
--   "double"  the voltage
--   "int"     the voltage rounded (an output: the number as volts)
--   "bool"    an input is true above 0.5 V; an output is 1 V (true) or 0 V
-- An output keeps its value until main sets it again.
-- Parameters are numbers or true/false; a part sets its own in its value
-- (its name, then name=value: "<block> gain=3").
--
-- Available: math, string, table, utf8, print (to the simulator's log), the clock (os.clock,
-- os.time, os.date), reading files (io.open, io.lines) and modules (require "name": name.lua)
-- in the schematic's folder and your models folder (vspice.dir, vspice.lib). Read data files
-- in setup. Not available: other files, programs, load … (settings.edn :simulation
-- :lua-full-access gives your own blocks all of Lua). A call may run up to 10 million
-- instructions.

block = {
  inputs  = `)
	pin_list(&b, inputs)
	strings.write_string(&b, ",\n  outputs = ")
	pin_list(&b, outputs)
	strings.write_string(&b, ",\n  params  = {")
	for p, i in params do fmt.sbprintf(&b, "%s%s = %s", ", " if i > 0 else " ", p[0], p[1])
	strings.write_string(&b, " },\n}\n" if len(params) > 0 else "},\n}\n")
	strings.write_string(&b, `
-- Once, before the simulation: what state starts with.
function setup(state, params)
end

-- At each time point t (seconds). Read input.<pin>, set output.<pin>. state keeps values
-- between time points; when the simulator rejects a time point, state is again what it
-- was at the last accepted one.
function main(t, input, output, state, params)
`)
	for o in outputs {
		src := "0"
		for i in inputs do if i.type == o.type || (o.type == "double" && i.type != "bool") {
			src = tcat("input.", i.name)
			break
		}
		if src == "0" && o.type == "bool" do src = "false"
		fmt.sbprintf(&b, "  output.%s = %s\n", o.name, src)
	}
	strings.write_string(&b, `end

-- Optional: the longest next time step (seconds), e.g. to land on an edge:
-- function max_step(t, state, params)
--   return 1e-6
-- end
`)
	return strings.to_string(b)
}

// ---- the user's blocks

// ---- modules: Lua files without a block table, which blocks require

// Whether a file is a Lua module: a .lua file without a table named block.
lua_module_file :: proc(path, text: string) -> bool {
	k := device_kind_of_file(path)
	return k != nil && k.type == LUA_TYPE && !lua_text(text)
}

// A Lua module imported: copied into the models folder, where blocks require it ("interp.lua":
// require "interp"). Not a part: no symbol. The blocks that require it: lua_module_users.
import_lua_module :: proc(src, text: string) -> (res: Import_Result, ok: bool) {
	res.symbols = make([dynamic]string, context.temp_allocator)
	res.models = make([dynamic]string, context.temp_allocator)
	dst := import_dest(src)
	if _, why := models_copy(src, dst, text, "--"); len(why) > 0 {
		res.message = why
		return res, false
	}
	res.file, res.module = dst, stem_name(src)
	return res, true
}

// The library's blocks that require a module (rel: its file's name, "interp.lua"), each
// checked again: their names (temporary), and the first one's error.
lua_module_users :: proc(rel: string) -> (users: []string, bad: string) {
	list := make([dynamic]string, context.temp_allocator)
	for &e in model_lib do if entry_is_lua(&e) {
		entry_load(&e)
		mods, _ := lua_refs(e.text)
		if !slice.contains(mods, rel) do continue
		append(&list, e.shown)
		if ch := lua_check(e.text, lua_file_name(&e)); len(ch.err) > 0 && len(bad) == 0 {
			bad = tcat(e.shown, ": ", ch.err)
		}
	}
	return list[:], bad
}

// A block's file in the models folder was saved: imported again (its part's symbol follows
// its pins), and what the check found in the status line.
lua_file_changed :: proc(path: string) {
	text, _ := read_text(path, context.temp_allocator)
	if in_user_models(path) do lua_trust(text)
	if !lua_text(text) {
		// a module (no block table): the blocks of the library that require it, checked again
		library_reload()
		rel := base_name(path)
		users, bad := lua_module_users(rel)
		// the open schematic keeps its copy (what it was simulated with)
		kept := ""
		if d := doc(); d != nil do for e in d.sch.embedded_files do if e.name == rel &&
				lua_file_differs(e, dir_of(d.path) if len(d.path) > 0 else "") {
			kept = "; the schematic simulates with its saved copy until File › Update models from the library"
		}
		if len(bad) > 0 do status(tcat(rel, " saved; ", bad), true)
		else if len(users) > 0 {
			status(tcat(
				rel, " saved: ", strings.join(users[:], ", ", context.temp_allocator), " checked again, good", kept,
			))
		} else do status(tcat(rel, " saved: a Lua module (no block table), for require \"", stem_name(path), "\""))
		return
	}
	res, ok := import_model_file(path)
	library_reload()
	if !ok {
		status(res.message, true)
		return
	}
	ch := lua_check(text, base_name(path))
	names :: proc(pins: []Lua_Pin) -> string {
		b := strings.builder_make(context.temp_allocator)
		for p, i in pins do fmt.sbprintf(&b, "%s%s (%s)", ", " if i > 0 else "", p.name, p.type)
		return strings.to_string(b) if len(pins) > 0 else "none"
	}
	msg := fmt.tprintf("%s checked: inputs %s; outputs %s", base_name(path), names(ch.inputs), names(ch.outputs))
	if len(ch.note) > 0 do msg = tcat(msg, "; ", ch.note)
	if len(ch.prints) > 0 do msg = tcat(msg, "; it printed: ", ch.prints[0])
	status(msg)
}

// A new block's code, from the boilerplate (lua_new_block, vspice --lua-template): inputs,
// outputs: "inp a:bool n:int"; params: "gain=2 on=true". The code, or what is wrong.
lua_new_text :: proc(name, inputs, outputs, params: string) -> (text, err: string) {
	if !is_identifier(name) do return "", "the name: letters, digits and _"
	ins, ierr := lua_parse_pins(inputs, "inputs")
	if len(ierr) > 0 do return "", ierr
	outs, oerr := lua_parse_pins(outputs, "outputs")
	if len(oerr) > 0 do return "", oerr
	pars, perr := lua_parse_params(params)
	if len(perr) > 0 do return "", perr
	// the rest: checked as the plugin checks any block
	text = tcat(generated_line("--"), lua_boilerplate(name, ins, outs, pars))
	if ch := lua_check(text, tcat(name, ".lua")); len(ch.err) > 0 do return "", ch.err
	return text, ""
}

// Makes a new block (a new Lua block's symbol saved, symed_lua_new): its file in the models
// folder, from the boilerplate, and its part; the file opens in the user's editor. inputs,
// outputs: "inp a:bool n:int"; params: "gain=2 on=true". "" or what is wrong.
lua_new_block :: proc(name, inputs, outputs, params: string) -> string {
	text, err := lua_new_text(name, inputs, outputs, params)
	if len(err) > 0 do return err
	lua_trust(text) // the user's own, in their models folder
	dst := path_join(user_models_dir(), tcat(name, ".lua"))
	if file_exists(dst) do return tcat(dst, " exists: choose another name (or edit that block: its part's Edit Lua…)")
	if symbol_find(name) != nil do return tcat("a part named ", name, " exists: choose another name")
	os.make_directory_all(user_models_dir())
	if !write_text(dst, text) do return tcat("cannot write ", dst)
	res, ok := import_model_file(dst)
	if !ok do return res.message
	library_reload()
	if e := open_text_file(dst); len(e) > 0 do status(tcat("the block is ", dst, ", but ", e), true)
	else {
		status(tcat(
			"made the Lua block ", name, ": its code is open in your editor (", dst,
			"); save the code and the part follows",
		))
	}
	return ""
}

// The file of a part's Lua block, to open in the user's editor: the library's file, or (a
// schematic's copy) "" and why.
lua_block_file :: proc(e: ^Lib_Entry) -> (path, err: string) {
	if !entry_is_lua(e) do return "", "not a Lua block"
	if e.origin == .Library && file_exists(e.file) do return e.file, ""
	// the schematic's saved copy: the library's file of the block, when it is here
	if l := lib_find_index(e.name); l != nil && l.origin == .Library && entry_is_lua(l) && file_exists(l.file) {
		return l.file, ""
	}
	return "", tcat(
		e.shown, " is the copy saved in the schematic (its file ", e.file,
		" is not in the library): import it (Import Lua…) to edit it",
	)
}
