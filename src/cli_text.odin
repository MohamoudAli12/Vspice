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
import os "core:os"
import "core:strings"

// The command-line commands that print text for a person rather than EDN for a script:
// model files, embedding, LTspice import, the simulator programs and the configuration.
// Their errors go through cli_fail like every command's (as text unless --edn or --json is
// given), with the same exit codes.

// --import-model <file> … [--repair | --as-is], --check-model <file>
cli_import_model :: proc(args: []string) {
	check := args[0] == "--check-model"
	USAGE :: "usage: vspice --import-model <file.lib> … [--repair | --as-is]  /  vspice --check-model <file.lib>"
	repair, as_is := false, false
	files := make([dynamic]string) // not temporary: cli_import_many frees that after each file
	for a in args[1:] {
		switch a {
		case "--repair": repair = true
		case "--as-is": as_is = true
		case:
			if strings.has_prefix(a, "--") do cli_usage(USAGE)
			append(&files, a)
		}
	}
	if len(files) == 0 || (repair && as_is) || (check && (repair || as_is || len(files) > 1)) do cli_usage(USAGE)
	if len(files) > 1 {
		cli_import_many(files[:], repair, as_is)
		return
	}
	file := files[0]
	text, ok := read_text(file, context.temp_allocator)
	if !ok do cli_fail(EXIT_FILE, "file", tcat("cannot read ", file))
	if why := unreadable_library(text); len(why) > 0 do cli_fail(EXIT_PROBLEMS, "unreadable", tcat(file, why))
	text = cr_only_lines(text)
	// a Verilog-A file, a Lua block or module: no circuit, no SPICE repairs; checked as its
	// import checks it
	device := device_file(file, text)
	if device && check {
		if lua_module_file(file, text) {
			fmt.printfln(
				"no problems found: %s is a Lua module (blocks require it as \"%s\"), checked with the blocks that " +
				"require it",
				base_name(file), stem_name(file),
			)
			return
		}
		k := device_kind_of_text(text)
		if k == nil {
			fmt.printfln("%s has no %s", base_name(file), device_kind_of_file(file).noun)
			os.exit(EXIT_PROBLEMS)
		}
		if _, _, why := device_file_check(file, text, k); len(why) > 0 {
			fmt.println(why)
			os.exit(EXIT_PROBLEMS)
		}
		fmt.println("no problems found")
		return
	}
	if !device && is_circuit_netlist(text) {
		cli_fail(EXIT_PROBLEMS, "not-a-library", fmt.tprintf(
			"%s is a circuit, not a model library: open it (vspice %s) or run it (vspice --run %s)", file, file, file,
		))
	}
	rep: Repair_Report
	if !device do _, rep = model_repair(text, import_dest(file))
	if check {
		if len(rep.fixes) + len(rep.checks) == 0 {
			fmt.println("no problems found")
			return
		}
		fmt.println(repair_report_text(&rep))
		os.exit(EXIT_PROBLEMS)
	}
	if len(rep.fixes) > 0 && !repair && !as_is {
		fmt.println(repair_report_text(&rep))
		cli_fail(EXIT_PROBLEMS, "faults", fmt.tprintf(
			"%s has %d fault(s) Vspice can repair: import it again with --repair (only the copy is changed) or --as-is",
			file, len(rep.fixes),
		))
	}
	res, imported := import_model_file(file, repair)
	if !imported do cli_fail(EXIT_PROBLEMS, "import", res.message)
	fmt.println("copied to", res.file)
	if len(res.module) > 0 {
		library_reload()
		users, bad := lua_module_users(base_name(res.file))
		fmt.printfln("module   %s (a Lua module: blocks require it as \"%s\")", res.module, res.module)
		if len(users) > 0 do fmt.printfln("checked again: %s", strings.join(users, ", ", context.temp_allocator))
		if len(bad) > 0 do cli_fail(EXIT_PROBLEMS, "lua", bad)
		return
	}
	if res.repaired > 0 {
		fmt.printfln("repaired %d fault(s) in the copy (vspice --check-model %s lists them)", res.repaired, file)
	}
	if c := import_clashes_text(&res); len(c) > 0 do fmt.println(c)
	if res.renamed > 0 {
		fmt.printfln(
			"named %d subcircuit(s) and model(s) used inside its parts after the file (\"%s<name>\"): other " +
			"libraries use the same names",
			res.renamed, res.prefix,
		)
	}
	if len(rep.checks) > 0 {
		fmt.printfln(
			"%d thing(s) to check yourself, not changed (vspice --check-model %s lists them)", len(rep.checks), file,
		)
	}
	for n in res.symbols do fmt.println("symbol  ", n)
	for n in res.models do fmt.println("model   ", n)
	if t := parts_state_text(res.state, base_name(res.file)); len(t) > 0 do fmt.println(t)
}

// Several model files imported at once: each as one alone, their symbols written once at
// the end (thousands of files take seconds, not one write of symbols/imported.edn each). A
// file that cannot be imported is named and left out; the exit code says some were.
@(private = "file")
cli_import_many :: proc(files: []string, repair, as_is: bool) {
	batch: Import_Batch
	failed, done, symbols_made := 0, 0, 0
	for file in files {
		defer free_all(context.temp_allocator)
		res, why := import_one_of_many(file, .Repair if repair else .As_Is if as_is else .Leave_Out, &batch)
		if strings.has_suffix(why, "Vspice can repair") do why = tcat(why, " (--repair)")
		if len(why) > 0 {
			fmt.printfln("not imported  %s: %s", file, why)
			failed += 1
			continue
		}
		done += 1
		symbols_made += len(res.symbols)
		if len(res.module) > 0 {
			fmt.printfln("imported      %s: a Lua module (blocks require it as \"%s\")", file, res.module)
		} else do fmt.printfln("imported      %s: %d symbol(s), %d model(s)", file, len(res.symbols), len(res.models))
		if t := parts_state_text(res.state, base_name(res.file)); len(t) > 0 do fmt.println(t)
	}
	if e := import_batch_write(&batch); len(e) > 0 do cli_fail(EXIT_FILE, "write", e)
	fmt.printfln("%d file(s) imported (%d symbol(s)), %d not", done, symbols_made, failed)
	if failed > 0 do os.exit(EXIT_PROBLEMS)
}

// --embed <file.edn> [--update]: refreshes the copies of models and symbols saved in a
// schematic, as saving it does. A copy whose library here has another version is kept and
// named; with --update the library's version replaces it.
cli_embed :: proc(args: []string) {
	if len(args) < 2 do cli_usage("usage: vspice --embed <file.edn> [--update]")
	update := false
	for a in args[2:] {
		if a == "--update" do update = true
		else do cli_usage(tcat("usage: vspice --embed <file.edn> [--update]   (unknown option ", a, ")"))
	}
	p := abs_path(args[1])
	sch := cli_load(p)
	differing := embedded_differing(&sch, sch_models(&sch, cli_sim(&sch, args), {dir = dir_of(p)}), dir_of(p))
	if update {
		for n in differing {
			for u in embedded_use_library(&sch, n.name, dir_of(p), n.lib) {
				fmt.printfln("updated  %s (the library's version)", u)
			}
		}
	} else {
		for n in differing {
			fmt.printfln("differs  %s: the library here has another version (--update uses it)", copy_ref_text(n))
		}
	}
	sch_embed(&sch, dir_of(p))
	if !write_edn(p, sch_to_edn(&sch)) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", p))
	for e in sch.embedded do fmt.printfln("model    %s (from %s)", e.name, e.from)
	for e in sch.embedded_files do fmt.printfln("file     %s (from %s)", e.name, e.from)
	for e in sch.embedded_sheets do fmt.printfln("block    %s (the schematic)", e.from)
	for t in sch.embedded_sym {
		v, _ := edn_parse(t, context.temp_allocator)
		fmt.printfln("symbol   %s", edn_str(v, "name"))
	}
}

// --datasheet <file.edn> <REF> [--open]: where a part's datasheet is (its own, else its
// model's) and, with --open, opens it as the GUI does.
cli_datasheet :: proc(args: []string) {
	USE :: "usage: vspice --datasheet <file.edn> <REF> [--open]"
	if len(args) < 3 do cli_usage(USE)
	open := false
	for a in args[3:] {
		if a == "--open" do open = true
		else do cli_usage(tcat(USE, "   (unknown option ", a, ")"))
	}
	p := abs_path(args[1])
	sch := cli_load(p)
	ci := find_comp(&sch, args[2])
	if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", args[2]))
	c := &sch.comps[ci]
	ds, from_model := comp_datasheet(c)
	if len(ds) == 0 {
		cli_fail(EXIT_PROBLEMS, "no-datasheet", tcat(
			c.ref, " has no datasheet (give one: --set ", args[1], " ", c.ref, ".datasheet=<file or link>)",
		))
	}
	target, url := datasheet_target(ds, "" if from_model else dir_of(p))
	em_begin()
	em_map()
	em_key("ref"); em_str(c.ref)
	em_key("datasheet"); em_str(ds)
	em_key("from"); em_str("model" if from_model else "part")
	em_key("link" if url else "path"); em_str(target)
	if !url {em_key("exists"); em_bool(file_exists(target))}
	em_map_end()
	em_print()
	if open {
		if e := datasheet_open(ds, "" if from_model else dir_of(p)); len(e) > 0 do cli_fail(EXIT_PROBLEMS, "open", e)
	}
}

// --spice-model <file.edn> <REF> [--sim name]: the SPICE model a part uses, as the netlist
// takes it, and the models and subcircuits it uses (the text of Show SPICE model).
cli_spice_model :: proc(args: []string) {
	USE :: "usage: vspice --spice-model <file.edn> <REF> [--sim <simulator>]"
	if len(args) < 3 do cli_usage(USE)
	for i := 3; i < len(args); i += 1 {
		if args[i] == "--sim" && i + 1 < len(args) do i += 1
		else do cli_usage(tcat(USE, "   (unknown option ", args[i], ")"))
	}
	p := abs_path(args[1])
	sch := cli_load(p)
	ci := find_comp(&sch, args[2])
	if ci < 0 do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no part ", args[2]))
	_, text, msg := comp_model_text(&sch, ci, cli_sim(&sch, args), {dir = dir_of(p)})
	if len(msg) > 0 do cli_fail(EXIT_PROBLEMS, "no-model", msg)
	fmt.print(text)
}

// --model-info <model> [field=value …] [--forget]: a model of the catalog; the fields given
// are kept as the user's (model-info.edn), --forget drops them all.
cli_model_info :: proc(args: []string) {
	USE :: "usage: vspice --model-info <model> [kind=Zener] [V=5.1] [I=1] [P=1W] [R=…] [T=…] [F=…] [desc=…] [--forget]"
	if len(args) < 2 do cli_usage(USE)
	fields := make(map[string]string, 8, context.temp_allocator)
	forget := false
	for a in args[2:] {
		if a == "--forget" {
			forget = true
			continue
		}
		eq := strings.index_byte(a, '=')
		if eq <= 0 do cli_usage(tcat(USE, "   (not field=value: ", a, ")"))
		fields[a[:eq]] = a[eq + 1:]
	}
	if forget && len(fields) > 0 do cli_usage(tcat(USE, "   (--forget or fields, not both)"))
	if catalog_find(args[1]) == nil {
		cli_fail(EXIT_PROBLEMS, "not-found", tcat("no model ", args[1], " in the libraries (vspice --list models)"))
	}
	if forget {
		if e := model_info_put(args[1], {}); len(e) > 0 do cli_fail(EXIT_FILE, "write", e)
	} else if len(fields) > 0 {
		if e := model_info_set(args[1], fields); len(e) > 0 do cli_fail(EXIT_PROBLEMS, "model-info", e)
	}
	em_begin()
	em_catalog_row(catalog_find(args[1]))
	em_print()
}

// --model-parts [<file> [<part> … | --none | --forget]]: which entries of a library file are its
// parts. No file: the files to check, and those the user chose for.
cli_model_parts :: proc(args: []string) {
	USE :: "usage: vspice --model-parts [<file> [<part> … | --none | --forget]]"
	none, forget := false, false
	names := make([dynamic]string, context.temp_allocator)
	for a in args[1:] {
		switch a {
		case "--none": none = true
		case "--forget": forget = true
		case:
			if strings.has_prefix(a, "--") do cli_usage(tcat(USE, "   (unknown option ", a, ")"))
			append(&names, a)
		}
	}
	ways := int(none) + int(forget) + int(len(names) > 1)
	if ways > 1 || (ways > 0 && len(names) == 0) do cli_usage(USE)
	state :: proc(f: ^Parts_File) {
		em_key("file"); em_str(base_name(f.path))
		em_key("parts")
		em_str("chosen" if f.state == .Clear && f.chosen else PARTS_STATE_TEXT[f.state])
	}
	em_begin()
	if len(names) == 0 {
		em_vec()
		for &f in parts_files(check = true) {
			em_map()
			state(&f)
			em_key("listed"); em_vec()
			for e in f.entries do if !e.private do em_str(entry_display_name(e))
			em_vec_end()
			em_map_end()
		}
		em_vec_end()
		em_print()
		return
	}
	f := parts_file_find(names[0])
	if f == nil do cli_fail(EXIT_PROBLEMS, "not-found", tcat("no file ", names[0], " in the libraries"))
	if ways > 0 {
		e := parts_choice_forget(f) if forget else parts_choice_set(f, names[1:])
		if len(e) > 0 do cli_fail(EXIT_PROBLEMS, "model-parts", e)
		models_load()
		f = parts_file_find(names[0])
	}
	em_map()
	state(f)
	em_key("entries"); em_vec()
	for e in f.entries {
		em_map()
		em_key("name"); em_str(entry_own_name(e))
		em_key("what"); em_str(entry_what(e))
		em_key("part"); em_bool(!e.private)
		em_map_end()
	}
	em_vec_end()
	em_map_end()
	em_print()
}

// --import-asc <in.asc> <out.edn>
cli_import_asc :: proc(args: []string) {
	if len(args) < 3 do cli_usage("usage: vspice --import-asc in.asc out.edn")
	sch, warnings, err := load_schematic_file(args[1])
	if len(err) > 0 do cli_fail(EXIT_FILE, "parse", err)
	for w in warnings do fmt.eprintln("warning:", w)
	if !write_edn(args[2], sch_to_edn(&sch)) do cli_fail(EXIT_FILE, "write", tcat("cannot write ", args[2]))
}

// --set-program <simulator> <path>: the program a simulator runs, as Simulate › Simulators… sets it.
cli_set_program :: proc(args: []string) {
	if len(args) < 3 {
		cli_usage(
			"usage: vspice --set-program <simulator> <path>   e.g. vspice --set-program vacask /opt/vacask/bin/vacask",
		)
	}
	if e := settings_set_program(args[1], args[2]); len(e) > 0 do cli_fail(EXIT_PROBLEMS, "settings", e)
	p, found := find_program(args[2])
	fmt.printfln("%s runs %s (%s), saved in %s", args[1], args[2], p if found else "not found", settings_path)
}

// --check-config: the problems in the settings, theme, shortcut and symbol files.
cli_check_config :: proc() {
	for e in config_errors do fmt.println(e)
	for e in shortcut_errors do fmt.println(e)
	if len(config_errors) + len(shortcut_errors) > 0 do os.exit(EXIT_PROBLEMS)
	fmt.println("no problems found")
}
