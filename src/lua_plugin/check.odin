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
import "core:fmt"
import "core:strconv"
import "core:strings"

// What Vspice asks of a block's text (it loads this library to ask; Lua is only here):
// the same opening the simulator does, then two steps with the inputs at 0 V. The answer, a
// line each, fields separated by tabs:
//   error <message>                 (the first error; nothing else follows it but prints)
//   in <name> <type> / out <name> <type>
//   param <name> <kind> <default>
//   fn setup / fn max_step          (the optional functions it has)
//   note <text>                     (a file it reads is not in lib: setup and main not run)
// A trusted block (full) is only loaded: its setup and main are the simulation's to run.
//   print <text>                    (what it printed)
// dir, lib, emb: the folders of its files and modules (the schematic's, "" when there is none;
// the user's models folder; the schematic's copies); full: a trusted block (all of Lua).
// Returns the answer's length; it is cut at cap (call again with more room).

@(export, link_name = "vspice_lua_check")
vspice_lua_check :: proc "c" (
	text: [^]u8, text_len: c.size_t, name: cstring, dir, lib, emb: cstring, full: c.int, out: [^]u8, cap: c.size_t,
) -> c.size_t {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	prints := make([dynamic]string, context.temp_allocator)
	blk: Block
	blk.sb.user = &prints
	blk.sb.print = proc(sb: ^Sandbox, msg: string) {
		p := (^[dynamic]string)(sb.user)
		if len(p) < 50 do append(p, strings.clone(msg, context.temp_allocator))
	}
	src := string(text[:text_len]) if text != nil else ""
	blk.sb.check, blk.sb.full = true, full != 0
	blk.sb.dir = string(dir) if dir != nil else ""
	blk.sb.lib = string(lib) if lib != nil else ""
	blk.sb.emb = string(emb) if emb != nil else ""
	err := block_open(&blk, src, string(name))
	if len(err) == 0 && !blk.sb.full {
		vin: [MAX_IN]f64
		err = block_step(&blk, 0, vin[:len(blk.spec.inputs)])
		if len(err) == 0 do err = block_step(&blk, 1e-9, vin[:len(blk.spec.inputs)])
	}
	// a data file the check does not have (beside the schematic): no error, if its pins are read
	note := ""
	if k := strings.index(err, MISSING); k >= 0 {
		what := strings.concatenate({err[:k], err[k + len(MISSING):]}, context.temp_allocator)
		if blk.spec_read {
			note = strings.concatenate(
				{what, ": not checked further (the run reads it from the schematic's folder)"}, context.temp_allocator,
			)
			err = ""
		} else {
			err = strings.concatenate(
				{what, " (read data files in setup: Vspice checks a block without the schematic's folder)"},
				context.temp_allocator,
			)
		}
	}
	if len(note) > 0 do fmt.sbprintf(&b, "note\t%s\n", one_line(note))
	if len(err) > 0 {
		fmt.sbprintf(&b, "error\t%s\n", one_line(err))
	} else {
		for p in blk.spec.inputs do fmt.sbprintf(&b, "in\t%s\t%s\n", p.name, PIN_TYPE_NAMES[p.type])
		for p in blk.spec.outputs do fmt.sbprintf(&b, "out\t%s\t%s\n", p.name, PIN_TYPE_NAMES[p.type])
		for p in blk.spec.params {
			fmt.sbprintf(
				&b, "param\t%s\t%s\t%s\n", p.name, PARAM_KIND_NAMES[p.kind],
				("true" if p.def != 0 else "false") if p.kind == .Bool else number_text(p.def),
			)
		}
		if blk.spec.has_setup do strings.write_string(&b, "fn\tsetup\n")
		if blk.spec.has_max_step do strings.write_string(&b, "fn\tmax_step\n")
	}
	for p in prints do fmt.sbprintf(&b, "print\t%s\n", one_line(p))
	if blk.sb.L != nil do block_close(&blk)
	s := strings.to_string(b)
	n := min(len(s), int(cap))
	if out != nil && n > 0 do copy(out[:n], s[:n])
	return c.size_t(len(s))
}

// A number in the fewest digits that read back as it.
@(private = "file")
number_text :: proc(x: f64) -> string {
	return strings.trim_prefix(strconv.write_float(make([]u8, 64, context.temp_allocator), x, 'g', -1, 64), "+")
}

@(private = "file")
one_line :: proc(s: string) -> string {
	r, _ := strings.replace_all(s, "\n", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, "\t", " ", context.temp_allocator)
	return r
}
