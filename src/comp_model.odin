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
import "core:strings"

// Show SPICE model (a part's right-click menu, Edit › SPICE model): the card the netlist takes
// for the part's value, found as the netlist finds it (the schematic's directives and .include
// files, the copies saved in it, the libraries, Vspice's defaults), with the models and
// subcircuits it uses after it, in a text window. A device's part (a Lua block, a Verilog-A
// module: device_files.odin) shows its code: Show Lua code.

// The text shown for part ci of s (a schematic its paths from base, simulated with sim), or why
// there is none (msg).
comp_model_text :: proc(s: ^Schematic, ci: int, sim: ^Simulator_Def, base: Sch_Base) -> (title, text, msg: string) {
	c := &s.comps[ci]
	sym := symbol_find(c.sym)
	if sym == nil || sym.kind != .Part do return "", "", tcat(c.ref, " is not a part with a SPICE model")
	t := strings.trim_space(sym.spice)
	uses_model := sym.editor == .Model || (len(t) > 0 && (t[0] == 'X' || t[0] == 'x'))
	f := strings.fields(c.value, context.temp_allocator)
	if !uses_model || len(f) == 0 {
		return "", "", tcat(c.ref, " (", part_short_name(sym), ") has no model: its value is all it takes")
	}
	name := lower(f[0])
	title = tcat(c.ref, ": the SPICE model ", f[0])
	local := sch_models(s, sim, base)
	b := strings.builder_make(context.temp_allocator)
	e := comp_entry(c, local)
	if entry_is_sheet(e) {
		return "", "", tcat(
			c.ref, " is the schematic ", base_name(e.schematic), ": right-click it › Open its schematic",
		)
	}
	if k := device_kind_of_entry(e); k != nil {
		// its code alone: it uses no other card
		from, _ := model_source(name, local, lib = c.lib)
		if e.origin == .Library do from = e.file
		return tcat(c.ref, ": the ", k.code, " of ", e.shown), tcat(
			k.comment, " ", e.shown, ", from ", from, "\n", strings.trim_space(without_import_line(e.text)), "\n",
		), ""
	}
	if e != nil {
		from, _ := model_source(name, local, lib = c.lib)
		// a library's file by its name, its path on a line of its own
		if e.origin == .Library do from = base_name(e.file)
		strings.write_string(&b, tcat("* ", f[0], ", from ", from, "\n"))
		if e.origin == .Library do strings.write_string(&b, tcat("* ", e.file, "\n"))
		strings.write_string(&b, strings.trim_space(e.text))
		strings.write_byte(&b, '\n')
		// what it uses (an X line's subcircuit, a device's model), each once
		queue := make([dynamic]Card_Ref, context.temp_allocator)
		card_uses(&queue, e.text, e.file)
		seen := make(map[string]bool, 16, context.temp_allocator)
		seen[name] = true
		for k in card_names(split_lines(e.text)) do seen[k] = true // defined inside it
		for len(queue) > 0 {
			r := queue[0]
			n := r.name
			ordered_remove(&queue, 0)
			if seen[n] do continue
			seen[n] = true
			u := model_lookup(n, local, r.user)
			if u == nil do continue
			for k in card_names(split_lines(u.text)) do seen[k] = true
			ufrom, _ := model_source(n, local, r.user)
			if u.origin == .Library do ufrom = base_name(u.file)
			strings.write_string(&b, tcat("\n* used by it: ", entry_display_name(u), ", from ", ufrom, "\n"))
			strings.write_string(&b, strings.trim_space(u.text))
			strings.write_byte(&b, '\n')
			card_uses(&queue, u.text, u.file)
		}
		return title, strings.to_string(b), ""
	}
	// the symbol's own definition
	if len(c.lib) > 0 {
		return "", "", tcat(
			c.ref, ": model ", f[0], " of ", c.lib,
			" not found (the file is not here, and the schematic has no copy of it)",
		)
	}
	if card_names(split_lines(sym.defs))[name] {
		return title, tcat(
			"* ", f[0], ", defined by the symbol ", sym.name, "\n", strings.trim_space(sym.defs), "\n",
		), ""
	}
	if sym.editor == .Model do for dm in DEFAULT_MODEL_CARDS do if dm[0] == name {
		note := "" if S.default_models else " (off in the settings: the netlist does not have it)"
		return title, tcat("* ", f[0], ", Vspice's default card", note, "\n", dm[1], "\n"), ""
	}
	return "", "", tcat(
		c.ref, ": model ", f[0], " not found (File › Import › SPICE model…, or a .model / .include directive)",
	)
}

// The kind of device part ci is, nil for one of SPICE.
@(private = "file")
comp_device_kind :: proc(s: ^Schematic, ci: int, sim: ^Simulator_Def, base: Sch_Base) -> ^Device_File_Kind {
	return device_kind_of_entry(comp_entry(&s.comps[ci], sch_models(s, sim, base)))
}

// The right-click menu's item for part ci: Show SPICE model, or Show Lua code for a Lua block.
comp_model_item :: proc(s: ^Schematic, ci: int, sim: ^Simulator_Def, base: Sch_Base) -> string {
	k := comp_device_kind(s, ci, sim, base)
	return tcat("Show ", k.code) if k != nil else "Show SPICE model"
}

// Shows it in a text window; a status message says why not.
comp_show_model :: proc(d: ^Doc, ci: int) {
	title, text, msg := comp_model_text(&d.sch, ci, doc_sim(d), editor_base(d.path))
	if len(msg) > 0 {
		status(msg, true)
		return
	}
	log.infof("showing %s", title)
	k := comp_device_kind(&d.sch, ci, doc_sim(d), editor_base(d.path))
	show_text(title, text, k.lang if k != nil else .Spice)
}
