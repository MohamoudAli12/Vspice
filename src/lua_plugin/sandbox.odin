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

package lua_plugin

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "lua"
import "lualex"

// The sandbox a Lua block runs in, in Vspice (to check it) and in the simulator (to run it):
// - Lua's base, math, string, table and utf8 libraries; of os only the clock (os.clock,
//   os.time, os.date, os.difftime); of io only reading (io.open for "r", io.lines) files in
//   its folders (the schematic's copies of its files, emb, first: what it was simulated with;
//   then the schematic's folder, dir, and the user's models folder, lib: symbolic links
//   followed, nothing outside them);
//   require of a module (a .lua file) in those folders;
// - no programs, no debug, no package, no code loading (load, loadfile, dofile, string.dump),
//   no collectgarbage, no coroutines (the instruction count is per coroutine);
// - text only: a precompiled chunk is refused;
// - memory and the instructions of each call are limited (a runaway loop stops with an error).
// A trusted block (full: the user's own, with settings.edn :simulation :lua-full-access) has
// all of Lua, and the same limits of memory and instructions; its relative paths in io.open
// and io.lines are looked for in the folders too (a new file: in dir). print writes to the
// simulator's log; the global vspice = {dir =, lib =} names the folders.

MEM_LIMIT :: 64 * 1024 * 1024
STEP_BUDGET :: 10_000_000 // instructions per call of step / max_step
SETUP_BUDGET :: 100_000_000 // per run of the file and of setup
HOOK_EVERY :: 1000
CHECK_TIME :: 5 * time.Second // of a call in Vspice's check, whose window waits for it

// Names a block may not use: the static check names them with their line before anything runs.
FORBIDDEN := [?]string{
	"debug", "package", "load", "loadfile", "dofile", "loadstring", "collectgarbage", "dump", "getfenv", "setfenv",
	"newproxy", "coroutine",
}

// What a block has of os and io (os.execute, io.popen …: named by the static check).
OS_ALLOWED := [?]string{"clock", "time", "date", "difftime"}
IO_ALLOWED := [?]string{"open", "lines"}

// Why, in the static check's messages.
WHY :: "a block reads files only in the schematic's folder and your models folder, and runs no programs or other " +
	"code; settings.edn :simulation :lua-full-access lets your own blocks use all of Lua"

// What check mode raises for a file that is not there (the check is not where the run is: a
// data file beside the schematic is not found by Vspice's check, and that is no error).
MISSING :: "Vspice: missing file "

// Globals taken out of the base library.
@(private = "file")
REMOVED := [?]cstring{"load", "loadfile", "dofile", "collectgarbage"}

Sandbox :: struct {
	L:      ^lua.State,
	used:   int, // bytes allocated
	budget: int, // instructions left in this call
	began:  time.Tick, // when it started
	inside: bool, // in a protected call (sandbox_pcall): only there Lua's errors are caught
	print:  proc(sb: ^Sandbox, msg: string), // nil: print does nothing
	user:   rawptr, // the owner's (a device instance)
	// set before sandbox_init:
	full:   bool, // all of Lua (a trusted block)
	check:  bool, // Vspice's check: a missing file raises MISSING
	dir:    string, // the schematic's folder ("": none)
	lib:    string, // the user's models folder
	emb:    string, // the schematic's copies of its blocks' files ("": none)
	roots:  [3]string, // their real paths (sandbox_init), in the order files are looked for
}

@(private = "file")
sb_alloc :: proc "c" (ud: rawptr, ptr: rawptr, osize, nsize: c.size_t) -> rawptr {
	sb := (^Sandbox)(ud)
	old := int(osize) if ptr != nil else 0
	if nsize == 0 {
		libc.free(ptr)
		sb.used -= old
		return nil
	}
	// Lua raises "not enough memory"; outside a protected call that would end the program, so
	// the little the plugin itself allocates there is not refused (nor a block made smaller)
	if sb.inside && int(nsize) > old && sb.used - old + int(nsize) > MEM_LIMIT do return nil
	p := libc.realloc(ptr, nsize)
	if p != nil do sb.used += int(nsize) - old
	return p
}

@(private = "file")
sb_of :: proc "c" (L: ^lua.State) -> ^Sandbox {return (^^Sandbox)(lua.getextraspace(L))^}

@(private = "file")
sb_hook :: proc "c" (L: ^lua.State, ar: ^lua.Debug) {
	sb := sb_of(L)
	sb.budget -= HOOK_EVERY
	context = runtime.default_context()
	slow := sb.check && time.tick_since(sb.began) > CHECK_TIME
	if sb.budget > 0 && !slow do return
	// from here on at every instruction: a pcall of the block's that catches the error gets it
	// again right after
	lua.sethook(L, sb_hook, lua.MASKCOUNT, 1)
	if slow do lua.L_error(L, "one call runs for more than 5 s (an endless loop?)")
	lua.L_error(L, "too many instructions in one call (an endless loop?)")
}

@(private = "file")
sb_print :: proc "c" (L: ^lua.State) -> c.int {
	sb := sb_of(L)
	context = runtime.default_context()
	if sb.print == nil do return 0
	b := strings.builder_make(context.temp_allocator)
	n := lua.gettop(L)
	for i in 1 ..= n {
		if i > 1 do strings.write_byte(&b, '\t')
		strings.write_string(&b, string(lua.L_tostring(L, i)))
		lua.pop(L, 1)
	}
	sb.print(sb, strings.to_string(b)) // (the temporary memory is the caller's to free: it uses it)
	return 0
}

// A file a trusted block opens (all of Lua): a relative path in the first folder that has it,
// else (a new file) in the schematic's folder; an absolute one as it is.
@(private = "file")
resolve_full :: proc(sb: ^Sandbox, path: string) -> string {
	if path_is_abs(path) do return strings.clone(path)
	for r in sb.roots do if len(r) > 0 {
		cnd := strings.concatenate({r, "/", path})
		if os.exists(cnd) do return cnd
		delete(cnd)
	}
	base := sb.dir if len(sb.dir) > 0 else sb.lib
	return strings.concatenate({base, "/", path}) if len(base) > 0 else strings.clone(path)
}

// A file a block opens (path: as the block names it) in its folders: its real path; else why
// not (missing: it is in none of them).
sandbox_resolve :: proc(sb: ^Sandbox, path: string) -> (real: string, err: string, missing: bool) {
	if sb.full do return resolve_full(sb, path), "", false
	cands := make([dynamic]string, context.temp_allocator)
	if path_is_abs(path) do append(&cands, path)
	else {
		for r in sb.roots {
			if len(r) > 0 do append(&cands, strings.concatenate({r, "/", path}, context.temp_allocator))
		}
	}
	outside := false
	for cnd in cands {
		rp := real_path(cnd)
		if len(rp) == 0 do continue
		// (a drive's root ends in "/" itself: "D:/")
		for r in sb.roots {
			if len(r) > 0 &&
					(rp == r ||
					strings.has_prefix(
						rp, strings.concatenate({strings.trim_suffix(r, "/"), "/"}, context.temp_allocator),
					)) {
				return rp, "", false
			}
		}
		delete(rp)
		outside = true
	}
	if outside {
		return "", fmt.tprintf("%s is outside the schematic's folder and your models folder (%s)", path, WHY), false
	}
	folders := make([dynamic]string, context.temp_allocator)
	if len(sb.dir) > 0 do append(&folders, sb.dir)
	if len(sb.lib) > 0 do append(&folders, sb.lib)
	if len(sb.emb) > 0 do append(&folders, "the schematic's copies")
	return "", fmt.tprintf("%s is not in %s", path, strings.join(folders[:], " or ", context.temp_allocator)), true
}

// Raises err (a missing file in check mode as MISSING, which the check lets pass).
@(private = "file")
raise :: proc(L: ^lua.State, sb: ^Sandbox, err: string, missing: bool) -> c.int {
	msg := strings.concatenate({MISSING, err}, context.temp_allocator) if missing && sb.check else err
	lua.L_error(L, "%s", strings.clone_to_cstring(msg, context.temp_allocator))
	return 0
}

// t[name] pushed, without its metatable's __index (its type); idx: t's place on the stack.
raw_field :: proc(L: ^lua.State, idx: c.int, name: cstring) -> lua.Type {
	lua.pushstring(L, name)
	return lua.Type(lua.rawget(L, idx - 1 if idx < 0 && idx > lua.REGISTRYINDEX else idx))
}

// t[name] = the value on top (popped), without its metatable's __newindex.
raw_setfield :: proc(L: ^lua.State, idx: c.int, name: cstring) {
	lua.pushstring(L, name)
	lua.insert(L, -2)
	lua.rawset(L, idx - 1 if idx < 0 && idx > lua.REGISTRYINDEX else idx)
}

// A global pushed, without a metatable the block gave _G (its type).
raw_global :: proc(L: ^lua.State, name: cstring) -> lua.Type {
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.RIDX_GLOBALS)
	t := raw_field(L, -1, name)
	lua.remove(L, -2)
	return t
}

// setmetatable(t, mt): Lua's own (upvalue 1), without __gc: a finalizer runs outside every limit.
@(private = "file")
sb_setmetatable :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	if lua.type(L, 2) == .TABLE {
		if raw_field(L, 2, "__gc") != .NIL {
			return raise(L, sb_of(L), "setmetatable: __gc is not available in a Lua block", false)
		}
		lua.pop(L, 1)
	}
	lua.pushvalue(L, upvalue(1))
	lua.insert(L, 1)
	lua.call(L, lua.gettop(L) - 1, 1)
	return 1
}

@(private = "file")
upvalue :: proc "contextless" (i: c.int) -> c.int {return lua.REGISTRYINDEX - i}

// io.open(path [, "r"]): Lua's io.open (upvalue 1) on the file found in the folders.
@(private = "file")
sb_io_open :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	sb := sb_of(L)
	path := string(lua.L_checkstring(L, 1))
	mode := string(lua.L_optstring(L, 2, "r"))
	if !sb.full && mode != "r" && mode != "rb" {
		return raise(
			L, sb, fmt.tprintf("io.open: a Lua block opens files for reading only (\"r\"), not \"%s\"", mode), false,
		)
	}
	real, err, missing := sandbox_resolve(sb, path)
	if len(err) > 0 do return raise(L, sb, err, missing)
	lua.settop(L, 0)
	lua.pushvalue(L, upvalue(1))
	lua.pushstring(L, strings.clone_to_cstring(real, context.temp_allocator))
	lua.pushstring(L, strings.clone_to_cstring(mode, context.temp_allocator))
	delete(real)
	lua.call(L, 2, lua.MULTRET)
	return lua.gettop(L)
}

// io.lines(path, …): Lua's io.lines (upvalue 1) on the file found in the folders.
@(private = "file")
sb_io_lines :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	sb := sb_of(L)
	path := string(lua.L_checkstring(L, 1))
	real, err, missing := sandbox_resolve(sb, path)
	if len(err) > 0 do return raise(L, sb, err, missing)
	lua.pushstring(L, strings.clone_to_cstring(real, context.temp_allocator))
	delete(real)
	lua.replace(L, 1)
	lua.pushvalue(L, upvalue(1))
	lua.insert(L, 1)
	lua.call(L, lua.gettop(L) - 1, lua.MULTRET)
	return lua.gettop(L)
}

// require(name): the module name.lua (a.b: a/b.lua) in the folders, run once; what it returns
// (true when nothing). In the sandbox it is checked as a block is.
@(private = "file")
sb_require :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	sb := sb_of(L)
	name := strings.clone(string(lua.L_checkstring(L, 1)), context.temp_allocator)
	for ch in name do if !(ch == '_' || ch == '.' || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
			(ch >= '0' && ch <= '9')) {
		return raise(L, sb, fmt.tprintf("require: \"%s\" is no module name (letters, digits, _ and .)", name), false)
	}
	lua.settop(L, 1)
	lua.getfield(L, lua.REGISTRYINDEX, "vspice.loaded")
	lua.getfield(L, 2, strings.clone_to_cstring(name, context.temp_allocator))
	if !lua.isnil(L, -1) do return 1
	lua.pop(L, 1)
	rel, _ := strings.replace_all(name, ".", "/", context.temp_allocator)
	file := strings.concatenate({rel, ".lua"}, context.temp_allocator)
	real, err, missing := sandbox_resolve(sb, file)
	if len(err) > 0 && missing && sb.check {
		// Vspice's check without the module (it is beside the schematic): a stand-in, whose
		// functions raise MISSING when called, so the block's declaration is still read
		stand_in := `local msg = ...
return setmetatable({}, {__index = function() return function() error(msg, 2) end end})`
		if lua.L_loadbuffer(L, raw_data(stand_in), c.size_t(len(stand_in)), "=require", "t") != .OK do lua.error(L)
		lua.pushstring(
			L, strings.clone_to_cstring(tcat(MISSING, "require \"", name, "\": ", err), context.temp_allocator),
		)
		lua.call(L, 1, 1)
		return 1
	}
	if len(err) > 0 do return raise(L, sb, tcat("require \"", name, "\": ", err), missing)
	data, rerr := os.read_entire_file(real, context.temp_allocator)
	delete(real)
	if rerr != nil do return raise(L, sb, tcat("require \"", name, "\": cannot read ", file), false)
	text := string(data)
	if !sb.full do if f := forbidden_use(text); len(f) > 0 do return raise(L, sb, tcat(file, ": ", f), false)
	if lua.L_loadbuffer(L, raw_data(text), c.size_t(len(text)), fmt.ctprintf("=%s", file), "t") != .OK do lua.error(L)
	lua.call(L, 0, 1)
	if lua.isnil(L, -1) {
		lua.pop(L, 1)
		lua.pushboolean(L, true)
	}
	lua.pushvalue(L, -1)
	lua.setfield(L, 2, strings.clone_to_cstring(name, context.temp_allocator))
	return 1
}

// A new sandbox (nil when Lua cannot start). sb must stay where it is while the state lives;
// its full, check, dir and lib are set before.
sandbox_init :: proc(sb: ^Sandbox) -> bool {
	// its own (the caller's may go)
	sb.dir, sb.lib, sb.emb = strings.clone(sb.dir), strings.clone(sb.lib), strings.clone(sb.emb)
	sb.L = lua.newstate(sb_alloc, sb)
	if sb.L == nil do return false
	(^^Sandbox)(lua.getextraspace(sb.L))^ = sb
	L := sb.L
	// the schematic's copies first (what it was simulated with)
	sb.roots = {real_path(sb.emb), real_path(sb.dir), real_path(sb.lib)}
	// vspice = {dir =, lib =}
	lua.createtable(L, 0, 2)
	lua.pushstring(L, strings.clone_to_cstring(sb.dir, context.temp_allocator))
	lua.setfield(L, -2, "dir")
	lua.pushstring(L, strings.clone_to_cstring(sb.lib, context.temp_allocator))
	lua.setfield(L, -2, "lib")
	lua.setglobal(L, "vspice")
	if sb.full {
		lua.L_openlibs(L)
		// modules from the folders first
		lua.getglobal(L, "package")
		lua.getfield(L, -1, "path")
		pb := strings.builder_make(context.temp_allocator)
		for r in ([?]string{sb.emb, sb.dir, sb.lib}) do if len(r) > 0 do fmt.sbprintf(&pb, "%s/?.lua;", r)
		strings.write_string(&pb, string(lua.tostring(L, -1)))
		lua.pop(L, 1)
		lua.pushstring(L, strings.clone_to_cstring(strings.to_string(pb), context.temp_allocator))
		lua.setfield(L, -2, "path")
		lua.pop(L, 1)
		// io.open and io.lines: relative paths in the folders
		lua.getglobal(L, "io")
		lua.getfield(L, -1, "open")
		lua.pushcclosure(L, sb_io_open, 1)
		lua.setfield(L, -2, "open")
		lua.getfield(L, -1, "lines")
		lua.pushcclosure(L, sb_io_lines, 1)
		lua.setfield(L, -2, "lines")
		lua.pop(L, 1)
		lua.pushcfunction(L, sb_print)
		lua.setglobal(L, "print")
		return true
	}
	libs := [?]struct {
		name: cstring,
		open: lua.CFunction,
	}{
		{"_G", lua.open_base}, {"math", lua.open_math}, {"string", lua.open_string}, {"table", lua.open_table},
		{"utf8", lua.open_utf8},
	}
	for l in libs {
		lua.L_requiref(L, l.name, l.open, 1)
		lua.pop(L, 1)
	}
	for n in REMOVED {
		lua.pushnil(L)
		lua.setglobal(L, n)
	}
	lua.getglobal(L, "setmetatable")
	lua.pushcclosure(L, sb_setmetatable, 1)
	lua.setglobal(L, "setmetatable")
	lua.getglobal(L, "string")
	lua.pushnil(L)
	lua.setfield(L, -2, "dump")
	lua.pop(L, 1)
	// os: the clock only
	lua.L_requiref(L, "os", lua.open_os, 0)
	lua.createtable(L, 0, len(OS_ALLOWED))
	for n in OS_ALLOWED {
		cn := strings.clone_to_cstring(n, context.temp_allocator)
		lua.getfield(L, -2, cn)
		lua.setfield(L, -2, cn)
	}
	lua.setglobal(L, "os")
	lua.pop(L, 1)
	// io: reading files in the folders
	lua.L_requiref(L, "io", lua.open_io, 0)
	lua.createtable(L, 0, 2)
	lua.getfield(L, -2, "open")
	lua.pushcclosure(L, sb_io_open, 1)
	lua.setfield(L, -2, "open")
	lua.getfield(L, -2, "lines")
	lua.pushcclosure(L, sb_io_lines, 1)
	lua.setfield(L, -2, "lines")
	lua.setglobal(L, "io")
	lua.pop(L, 1)
	// require: modules in the folders
	lua.newtable(L)
	lua.setfield(L, lua.REGISTRYINDEX, "vspice.loaded")
	lua.pushcfunction(L, sb_require)
	lua.setglobal(L, "require")
	lua.pushcfunction(L, sb_print)
	lua.setglobal(L, "print")
	return true
}

sandbox_close :: proc(sb: ^Sandbox) {
	if sb.L != nil do lua.close(sb.L)
	sb.L = nil
	for r in sb.roots do delete(r)
	delete(sb.dir)
	delete(sb.lib)
	delete(sb.emb)
	sb.roots, sb.dir, sb.lib, sb.emb = {}, "", "", ""
}

// Loads a chunk (text only) and runs it; name: the file's name in messages ("amp.lua:3: …").
sandbox_run_text :: proc(sb: ^Sandbox, text, name: string) -> (err: string) {
	L := sb.L
	cname := fmt.ctprintf("=%s", name)
	if st := lua.L_loadbuffer(L, raw_data(text), c.size_t(len(text)), cname, "t"); st != .OK {
		return pop_error(L)
	}
	return sandbox_pcall(sb, 0, 0, SETUP_BUDGET)
}

// Calls the function under its nargs arguments on the stack, with an instruction budget.
sandbox_pcall :: proc(sb: ^Sandbox, nargs, nresults: c.int, budget: int) -> (err: string) {
	sb.budget = budget
	lua.sethook(sb.L, sb_hook, lua.MASKCOUNT, HOOK_EVERY)
	sb.inside, sb.began = true, time.tick_now()
	st := lua.pcall(sb.L, nargs, nresults, 0)
	sb.inside = false
	return pop_error(sb.L) if st != 0 else ""
}

@(private = "file")
pop_error :: proc(L: ^lua.State) -> string {
	msg := lua.tostring(L, -1)
	s := strings.clone(string(msg) if msg != nil else "error (not a string)", context.temp_allocator)
	lua.pop(L, 1)
	return s
}

// The first use of a forbidden name in a block's text, outside its strings and comments:
// "line 12: os is not available in a Lua block …"; "" when there is none.
forbidden_use :: proc(source: string) -> string {
	text := lualex.code(source, context.temp_allocator) // no comments, the strings blanked
	line := 1
	i := 0
	n := len(text)
	prev_dot := false // the word follows "." or ":" (a field: t.load is no call of load … but x:dump is)
	for i < n {
		ch := text[i]
		switch {
		case ch == '\n':
			line += 1
			i += 1
		case ch == '_' || (ch | 0x20 >= 'a' && ch | 0x20 <= 'z'):
			j := i
			for j < n &&
					(text[j] == '_' || (text[j] | 0x20 >= 'a' && text[j] | 0x20 <= 'z') ||
					(text[j] >= '0' && text[j] <= '9')) {
				j += 1
			}
			w := text[i:j]
			for f in FORBIDDEN {
				// a field named so is fine (state.load), except string.dump / s:dump
				if w == f && (!prev_dot || f == "dump") {
					return fmt.tprintf("line %d: %s is not available in a Lua block (%s)", line, w, WHY)
				}
			}
			// os and io: only their members a block has (os.clock, io.lines …)
			if !prev_dot && (w == "os" || w == "io") {
				k := j
				for k < n && (text[k] == ' ' || text[k] == '\t') do k += 1
				if k < n && text[k] == '.' && !(k + 1 < n && text[k + 1] == '.') {
					k += 1
					for k < n && (text[k] == ' ' || text[k] == '\t') do k += 1
					m := k
					for k < n &&
							(text[k] == '_' || (text[k] | 0x20 >= 'a' && text[k] | 0x20 <= 'z') ||
							(text[k] >= '0' && text[k] <= '9')) {
						k += 1
					}
					member := text[m:k]
					ok := false
					for a in (OS_ALLOWED[:] if w == "os" else IO_ALLOWED[:]) do if a == member do ok = true
					if !ok {
						return fmt.tprintf("line %d: %s.%s is not available in a Lua block (%s)", line, w, member, WHY)
					}
				}
			}
			prev_dot = false
			i = j
		case ch >= '0' && ch <= '9':
			for i < n &&
					(text[i] == '.' || text[i] == '_' || (text[i] | 0x20 >= 'a' && text[i] | 0x20 <= 'z') ||
					(text[i] >= '0' && text[i] <= '9')) {
				i += 1
			}
			prev_dot = false
		case ch == '.' || ch == ':':
			// ".." concatenates: the word after it is no field
			prev_dot = !(i + 1 < n && text[i + 1] == ch) && !(i > 0 && text[i - 1] == ch)
			i += 1
		case ch == ' ' || ch == '\t' || ch == '\r':
			i += 1
		case:
			prev_dot = false
			i += 1
		}
	}
	return ""
}
