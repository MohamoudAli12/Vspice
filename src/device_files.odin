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
import os "core:os"
import "core:strings"

// Files of devices that are no SPICE cards: Verilog-A modules (veriloga.odin) and Lua blocks
// (lua_block.odin). Each kind's entries have ports, as a subcircuit has: a part's value names
// one, its pins meet the ports by name, the part dialog edits its parameters, a schematic
// keeps a copy of its file. What differs per kind is in this table; the library, the import,
// the parts picker and the netlists ask it.

Device_File_Kind :: struct {
	type:       string, // the entries' model_type
	exts:       []string, // the file extensions
	noun:       string, // what one entry is called ("Verilog-A module")
	code:       string, // what its text is called ("Verilog-A code": Show … in a part's menu)
	lang:       Code_Lang, // what it is highlighted as
	comment:    string, // the language's line comment ("//")
	tab:        Parts_Tab, // where its parts are in the parts picker
	sims:       string, // the simulators that run it (for messages)
	is_text:    proc(text: string) -> bool,
	parse_into: proc(list: ^[dynamic]Lib_Entry, text: string, origin: Lib_Origin, file: string),
	// whether a simulator runs it
	runs_on:    proc(sim: ^Simulator_Def) -> bool,
	// the user's files of the kind (in the models folder) are watched: changed is called when
	// one is saved (nil: not watched)
	changed:    proc(path: string),
	// Vspice's own files of the kind (models/veriloga, models/lua), built in
	builtin:    proc() -> []runtime.Load_Directory_File,
}

DEVICE_FILE_KINDS := [?]Device_File_Kind {
	{
		type = VA_TYPE, exts = VA_EXTS, noun = "Verilog-A module", code = "Verilog-A code", lang = .Veriloga,
		comment = "//", tab = .Veriloga, sims = "VACASK", is_text = va_text, parse_into = va_parse_into,
		runs_on = proc(sim: ^Simulator_Def) -> bool {return ENGINES[sim.engine].veriloga},
		builtin = proc() -> []runtime.Load_Directory_File {return VA_BUILTIN},
	},
	{
		type = LUA_TYPE, exts = LUA_EXTS, noun = "Lua block", code = "Lua code", lang = .Lua, comment = "--",
		tab = .Lua, sims = "ngspice and VACASK", is_text = lua_text, parse_into = lua_parse_into,
		runs_on = lua_runs_on, changed = lua_file_changed,
		builtin = proc() -> []runtime.Load_Directory_File {return LUA_BUILTIN},
	},
}

// The kind of a file's text, nil for SPICE.
device_kind_of_text :: proc(text: string) -> ^Device_File_Kind {
	for &k in DEVICE_FILE_KINDS do if k.is_text(text) do return &k
	return nil
}

// The kind of a file by its extension, nil for others.
device_kind_of_file :: proc(path: string) -> ^Device_File_Kind {
	ext := file_ext_lower(path)
	for &k in DEVICE_FILE_KINDS do for x in k.exts do if ext == x do return &k
	return nil
}

// The kind of a library entry, nil for a SPICE card or subcircuit.
device_kind_of_entry :: proc(e: ^Lib_Entry) -> ^Device_File_Kind {
	if e == nil do return nil
	for &k in DEVICE_FILE_KINDS do if e.model_type == k.type do return &k
	return nil
}

entry_is_device :: proc(e: ^Lib_Entry) -> bool {return device_kind_of_entry(e) != nil}

// Whether a file's text is a device's (no SPICE in it).
device_text :: proc(text: string) -> bool {return device_kind_of_text(text) != nil}

// Whether a file is a device's (Verilog-A, a Lua block or module) by its name or its text:
// never a SPICE circuit or library, so no SPICE checks or repairs.
device_file :: proc(path, text: string) -> bool {return device_kind_of_file(path) != nil || device_text(text)}

// The kind of the device a part's symbol names (its value's first word), nil for others.
symbol_device_kind :: proc(s: ^Symbol) -> ^Device_File_Kind {
	if s.kind != .Part do return nil
	f := strings.fields(s.value, context.temp_allocator)
	if len(f) == 0 do return nil
	return device_kind_of_entry(lib_find_index(f[0]))
}

// A part of a device a simulator does not run.
device_sim_error :: proc(c: ^Comp, e: ^Lib_Entry, sim: ^Simulator_Def) -> string {
	k := device_kind_of_entry(e)
	choose, _ := strings.replace_all(k.sims, " and ", " or ", context.temp_allocator)
	return strings.concatenate(
		{
			c.ref, ": ", e.shown, " is a ", k.noun, ", which runs on ", k.sims, " (", sim.name,
			" cannot). Correct: choose ", choose, " as the simulator",
		},
		context.temp_allocator,
	)
}

// Whether a device of this name is one of Vspice's built-in files (models/lua …): not edited
// in place, an editable copy is made (device_builtin_copy).
device_is_builtin :: proc(name: string) -> bool {
	e := lib_find_index(name)
	return e != nil && e.origin == .Builtin && entry_is_device(e)
}

// An editable copy of a built-in device, in the models folder under a name of its own
// ("lua_pwm_copy", "lua_pwm_copy2" …: a name the built-in one does not shadow), the library
// read again: its path and name.
device_builtin_copy :: proc(name: string) -> (path, copy_name, err: string) {
	e := lib_find(name)
	if e == nil || e.origin != .Builtin do return "", "", tcat(name, " is not built in")
	k := device_kind_of_entry(e)
	if k == nil do return "", "", tcat(name, " is not a device file")
	dir := user_models_dir()
	for i := 1; ; i += 1 {
		copy_name = tcat(e.shown, "_copy") if i == 1 else fmt.tprintf("%s_copy%d", e.shown, i)
		path = path_join(dir, tcat(copy_name, ".", k.exts[0]))
		if !file_exists(path) && lib_find_index(copy_name) == nil do break
	}
	os.make_directory_all(dir)
	if !write_text(path, e.text) do return "", "", tcat("cannot write ", path)
	library_reload()
	return path, copy_name, ""
}
