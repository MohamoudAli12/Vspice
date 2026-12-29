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

import "core:encoding/json"
import "core:fmt"
@(require) import "core:log" // not used on Windows
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

// vspice --mcp: a Model Context Protocol server on stdin/stdout, for AI clients (Claude,
// Cursor, VS Code …). Messages are JSON-RPC 2.0, a line each. Its tools are the command-line
// commands (cli.odin, cli_text.odin), described in MCP_TOOLS: a call becomes the command's
// arguments and runs as a job (cli_job.odin) in a fork of this process, which has the settings
// and libraries loaded once; what the command prints is the tool's result.
//
// One job runs at a time. While it runs the server goes on reading: it answers ping, stops the
// job when the client cancels its call, and keeps the next calls till the job ends. The
// libraries are loaded again when a tool changed them (an import) or when their files changed
// on disk (the GUI imported, the user edited a file).
//
// When its program file is built or installed anew, the server starts the new one in its place
// (Unix: exec, the same process and pipes) between calls, and tells the client its tools changed:
// a client keeps its server through a rebuild. On Windows the jobs start the program file anew.
//
// stdout carries only the protocol: the log goes to its file, the commands' output to files.

MCP_PROTOCOLS :: [?]string{"2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"}

MCP_INSTRUCTIONS ::
	"Vspice edits and simulates circuit schematics (.edn files) with ngspice, Xyce or VACASK. Every tool reads " +
	"the file, changes it and saves it.\n" +
	"Building a circuit: new_schematic, then list (what: symbols, filter: resistor, mosfet …) for the parts there " +
	"are, add_part for each part, connect_pins to wire pins together, add_ground on the ground pins, " +
	"add_directive for the analysis (.tran 10u 3m, .ac dec 20 10 1meg, .dc V1 0 5 0.1, .op) and .meas lines, then " +
	"check_schematic and run. get_schematic shows the parts, their pins and the nets they are on.\n" +
	"Coordinates are schematic units on a grid of 16; leave about 128 between parts. A pin is REF.NAME or REF.N " +
	"(N from 1): R1.1, Q1.B, U1.out.\n" +
	"run gives each vector's final, min and max value and the .meas results; traces gives the min, max and final " +
	"value of expressions such as V(out), I(R1), V(out)/V(in), db(V(out)).\n" +
	"Lua blocks are parts whose behaviour is Lua code, run by ngspice and VACASK: lua_template gives a new " +
	"block's code, lua_block checks and adds the finished code, then add_part places it by its name.\n" +
	"Relative paths are from the folder the server runs in."

Mcp_Type :: enum u8 {String, Integer, Boolean, Strings}

// An argument of a tool, as its command takes it.
Mcp_Param :: struct {
	name:   string,
	type:   Mcp_Type,
	flag:   string, // its command-line flag ("--value", a Boolean's flag alone); "": the value itself, in its place
	desc:   string,
	need:   bool, // required
	fixed:  string, // no argument: a word always given here ("ground" in --add <file> ground)
	one_of: []string,
}

Mcp_Tool :: struct {
	name, desc: string,
	cmd:        string, // the command ("--add"); the params follow it in their order
	params:     []Mcp_Param,
	read_only:  bool, // changes no file
	reload:     bool, // changes the libraries: loaded again after it
	lua:        bool, // may import Lua code: refused while the user's blocks have all of Lua
	// arguments made otherwise than from params (lua_block: the code written to a file first)
	prepare:    proc(a: json.Object) -> (args: []string, err: string),
}

@(private = "file")
P_FILE :: Mcp_Param{name = "file", desc = "the schematic (.edn)", need = true}
@(private = "file")
P_SIM :: Mcp_Param{
	name = "simulator", flag = "--sim", desc = "the simulator's id (list what=simulators); default: the schematic's",
}
@(private = "file")
P_AT :: Mcp_Param{
	name = "at", flag = "--at", desc = "where, as x,y (grid 16); default: a free spot right of the circuit",
}
@(private = "file")
P_TO :: Mcp_Param{name = "to", flag = "--to", desc = "on this pin, REF.PIN (instead of at)"}
@(private = "file")
P_TRACES :: Mcp_Param{
	name = "traces", type = .Strings, flag = "--trace",
	desc = "expressions to report the min, max and final value of (and a transient's frequency): V(out), I(R1), " +
	"V(out)/V(in), db(V(out)) …",
}
@(private = "file")
P_FROM :: Mcp_Param{
	name = "from", flag = "--from",
	desc = "the traces from this time, frequency or sweep value (2m, 1k …); default: the run's start",
}
@(private = "file")
P_UNTIL :: Mcp_Param{
	name = "to", flag = "--to", desc = "the traces up to this time, frequency or sweep value; default: the run's end",
}

MCP_TOOLS := [?]Mcp_Tool {
	{name = "new_schematic", cmd = "--new", desc = "Makes an empty schematic file.", params = {
		P_FILE,
		{
			name = "simulator", flag = "--sim",
			desc = "the simulator it runs on: ngspice, xyce, vacask … (list what=simulators)",
		},
		{name = "force", type = .Boolean, flag = "--force", desc = "replace the file if it exists"},
	}},
	{name = "get_schematic", cmd = "--get", read_only = true, desc = "The schematic: its parts with their pins " +
			"(name, position, net), the nets, wires, labels, directives and comments, with the ids " +
			"remove takes. With ref: that part only.", params = {
		P_FILE,
		{name = "ref", desc = "a part's reference (R1)"},
	}},
	{
		name = "check_schematic", cmd = "--check", read_only = true,
		desc = "The errors that stop a run (unconnected pins, unknown models …) and the warnings.",
		params = {P_FILE, P_SIM},
	},
	{name = "set_fields", cmd = "--set", desc = "Changes parts: REF.FIELD=VALUE, FIELD being value, ref, at (x,y), " +
			"rot (0..3 quarter turns), mirror (true|false), lib (the model's library file), show-params, " +
			"or any attribute (datasheet=…). simulator=<id> sets the schematic's simulator.", params = {
		P_FILE,
		{name = "changes", type = .Strings, need = true, desc = "R1.value=2k, Q1.at=320,96 …"},
	}},
	{name = "add_part", cmd = "--add", desc = "Places a part: a symbol of list what=symbols, or a model's name (list " +
			"what=models), or a Lua block's name.", params = {
		P_FILE,
		{
			name = "symbol", need = true,
			desc = "the symbol or model (res, cap, ind, voltage, current, diode, npn, nmos, opamp, 2N3904 …)",
		},
		{name = "ref", desc = "its reference; default: the next free one (R1, R2 …)"},
		{
			name = "value", flag = "--value",
			desc = "its value: 10k, 100n, SINE(0 1 1k), PULSE(0 5 0 1n 1n 5u 10u), a model name …",
		},
		{name = "lib", flag = "--lib", desc = "the library file its model is from"},
		P_AT,
		{name = "rot", type = .Integer, flag = "--rot", desc = "quarter turns clockwise, 0..3"},
		{name = "mirror", type = .Boolean, flag = "--mirror", desc = "mirrored"},
	}},
	{
		name = "add_ground", cmd = "--add", desc = "Places a ground (node 0), on a pin (to) or at a point.",
		params = {P_FILE, {fixed = "ground"}, P_AT, P_TO},
	},
	{name = "add_label", cmd = "--add", desc = "Places a net label: pins and wires with labels of the same name are " +
			"one net.", params = {
		P_FILE, {fixed = "label"},
		{name = "name", need = true, desc = "the net's name (out, vin …)"},
		P_AT, P_TO,
		{
			name = "port", flag = "--port", one_of = {"in", "out", "inout"},
			desc = "the label is a port: a pin of the schematic's own symbol (make_symbol)",
		},
	}},
	{name = "make_symbol", cmd = "--make-symbol", reload = true, desc = "Makes the schematic a block for other " +
			"schematics: a symbol with a pin for each of its ports (add_label with port), to place with add_part. " +
			"Its .param numbers are the part's parameters (value: \"filter R=2k\").", params = {
		P_FILE, {
			name = "force", type = .Boolean, flag = "--force",
			desc = "a new box in place of the symbol it has",
		},
	}},
	{name = "add_directive", cmd = "--add", desc = "Adds a SPICE directive: an analysis (.tran 10u 3m, .ac dec 20 10 " +
			"1meg, .dc V1 0 5 0.1, .op, .noise), .meas, .four 1k V(out) (harmonics and THD), .param, " +
			".step, .include, .plot V(out) … Vspice handles .meas, .four, .plot, .step and .fra itself, " +
			"in its own syntax: call check_schematic after adding one, it reports mistakes with the " +
			"correct form.", params = {
		P_FILE, {fixed = "directive"},
		{name = "text", need = true, desc = "the directive's text (several lines allowed)"},
		P_AT,
	}},
	{name = "add_comment", cmd = "--add", desc = "Adds a text comment to the schematic.", params = {
		P_FILE, {fixed = "comment"},
		{name = "text", need = true, desc = "the comment"},
		P_AT,
	}},
	{name = "add_wire", cmd = "--add",
			desc = "Draws a wire between two points (x,y). connect_pins is easier for pins.", params = {
		P_FILE, {fixed = "wire"},
		{name = "from", need = true, desc = "x,y"},
		{name = "to", need = true, desc = "x,y"},
	}},
	{name = "connect_pins", cmd = "--connect", desc = "Connects pins into one net: with wires when the pins line up " +
			"with nothing between, else with a net label on each pin.", params = {
		P_FILE,
		{name = "pins", type = .Strings, need = true, desc = "two or more pins, REF.PIN: R1.2, C1.1 …"},
		{name = "net", flag = "--net", desc = "the net's name (labels then, always)"},
	}},
	{name = "remove", cmd = "--remove", desc = "Removes parts (by reference) and wires, labels, directives or " +
			"comments (by the ids get_schematic gives: wire:2, label:1, directive:3, comment:1).", params = {
		P_FILE,
		{name = "items", type = .Strings, need = true, desc = "R1, wire:2 …"},
	}},
	{name = "edit_parts", cmd = "--do",
			desc = "Rotates, mirrors or deletes parts, as the editor's menu does.", params = {
		P_FILE,
		{name = "action", need = true, one_of = {"edit/rotate", "edit/mirror", "edit/delete"}, desc = "what to do"},
		{name = "refs", type = .Strings, need = true, desc = "the parts"},
	}},
	{
		name = "netlist", cmd = "--netlist", read_only = true,
		desc = "The netlist the simulator gets (and its errors).", params = {P_FILE, P_SIM},
	},
	{name = "run", cmd = "--run", desc = "Simulates the schematic: each vector's final, min and max value, the .meas " +
			"results, the warnings, and the traces asked for (between from and to when given; a " +
			"transient trace's frequency too).", params = {
		P_FILE, P_SIM, P_TRACES, P_FROM, P_UNTIL,
		{name = "csv", flag = "--csv", desc = "also write the last analysis's vectors to this CSV file"},
		{
			name = "points", type = .Boolean, flag = "--points",
			desc = "every value of every vector, not only the last (large)",
		},
	}},
	{name = "load_results", cmd = "--do", desc = "The last run's results again (as run gives them), without " +
			"simulating.", params = {
		P_FILE, {fixed = "sim/load-results"}, P_SIM, P_TRACES, P_FROM, P_UNTIL,
	}},
	{name = "set_panes", cmd = "--set-panes", desc = "Sets the waveform panes saved with the schematic: what the " +
			"GUI's waveform viewer shows after a run (.plot puts all its traces in one pane).", params = {
		P_FILE,
		{
			name = "panes", type = .Strings, need = true,
			desc = "a pane each, its traces separated by commas: \"V(in), V(out)\", \"I(R1)\"",
		},
		{
			name = "analysis", flag = "--plot", one_of = PANE_ANALYSES,
			desc = "the analysis they show; default: the first the run has",
		},
	}},
	{name = "export_pdf", cmd = "--do",
			desc = "Writes a PDF of the schematic and its waveforms (simulated first).", params = {
		P_FILE, {fixed = "file/export-pdf"},
		{name = "out", desc = "the PDF file; default: in the schematic's results folder"},
		{
			name = "parts", flag = "--parts",
			desc = "what it has, comma separated: " +
			"schematic,waveforms,simulation,simulators,measurements,values,parts,netlist,log",
		},
		P_TRACES,
		{name = "no_run", type = .Boolean, flag = "--no-run", desc = "without simulating"},
		{name = "last_results", type = .Boolean, flag = "--last-results", desc = "with the last run's results"},
		P_SIM,
	}},
	{name = "list", cmd = "--list", read_only = true, desc = "What there is: symbols (the parts to place, with their " +
			"pins), models (the model library), simulators (and whether each is installed), actions. A " +
			"library can be large: narrow symbols and models with filter.", params = {
		{name = "what", need = true, one_of = {"symbols", "models", "simulators", "actions"}, desc = "what to list"},
		{
			name = "filter",
			desc = "symbols: those whose name, description or category has this text (resistor, mosfet, opamp, " +
			"2N3904 …); models: a kind (Zener, Switching, NPN, NMOS …)",
		},
	}},
	{name = "spice_model", cmd = "--spice-model", read_only = true, desc = "The SPICE model text a part uses, with " +
			"the models and subcircuits it uses.", params = {
		P_FILE, {name = "ref", need = true, desc = "the part"}, P_SIM,
	}},
	{name = "datasheet", cmd = "--datasheet", read_only = true,
			desc = "Where a part's datasheet is (a file or a link).", params = {
		P_FILE, {name = "ref", need = true, desc = "the part"},
	}},
	{name = "model_info", cmd = "--model-info", reload = true, desc = "A library model's kind and ratings; fields " +
			"given (kind V I P R T F desc datasheet) are saved as the user's.", params = {
		{name = "model", need = true, desc = "the model's name"},
		{name = "fields", type = .Strings, desc = "V=5.1, P=0.5 …"},
	}},
	{name = "check_model", cmd = "--check-model", read_only = true, desc = "A model file's faults (SPICE library, " +
			"Verilog-A or Lua) and what repair would do.", params = {
		{name = "file", need = true, desc = "the model file"},
	}},
	{name = "import_model", cmd = "--import-model", reload = true, lua = true, desc = "Adds model files (SPICE " +
			".lib/.mod, Verilog-A .va, Lua .lua) to the library, with a symbol for each subcircuit, " +
			"module or block. Says when it is not certain which entries are parts (model_parts).", params = {
		{name = "files", type = .Strings, need = true, desc = "the files"},
		{name = "repair", type = .Boolean, flag = "--repair", desc = "import a copy with its faults repaired"},
		{name = "as_is", type = .Boolean, flag = "--as-is", desc = "import a file with faults as it is"},
	}},
	{name = "model_parts", cmd = "--model-parts", reload = true, desc = "Which entries of a library file are its " +
			"parts. No file: the files to check, whose parts are not certain. A file alone: what it has. With " +
			"parts (or none): saves the user's choice, which hides the rest; ask the user which are parts " +
			"unless they named them.", params = {
		{name = "file", desc = "the library file's name"},
		{name = "parts", type = .Strings, desc = "the names that are parts"},
		{name = "none", type = .Boolean, flag = "--none", desc = "nothing in it is a part"},
		{name = "forget", type = .Boolean, flag = "--forget", desc = "forget the choice: Vspice's rules tell again"},
	}},
	{name = "import_asc", cmd = "--import-asc",
			desc = "Converts an LTspice schematic (.asc) to a Vspice one.", params = {
		{name = "asc", need = true, desc = "the .asc file"},
		{name = "out", need = true, desc = "the .edn to write"},
	}},
	{name = "embed_models", cmd = "--embed", desc = "Saves copies of the models and symbols the schematic uses in " +
			"it, so it simulates on any computer.", params = {
		P_FILE, {
			name = "update", type = .Boolean, flag = "--update",
			desc = "take the library's versions of copies that differ",
		},
	}},
	{name = "datasheet_model", cmd = "--datasheet-model", reload = true, desc = "Fits a device's model to its " +
			"datasheet values and curves (a .datasheet.edn sheet) and writes <name>.lib.", params = {
		{name = "sheet", need = true, desc = "the .datasheet.edn file"},
		{name = "out", flag = "-o", desc = "the .lib to write"},
		{name = "import", type = .Boolean, flag = "--import", desc = "add the model to the library"},
		{name = "check", type = .Boolean, flag = "--check", desc = "run it on each simulator and compare"},
	}},
	{
		name = "check_config", cmd = "--check-config", read_only = true,
		desc = "Problems in the user's settings, theme, shortcut and symbol files.",
	},
	{name = "lua_template", cmd = "--lua-template", read_only = true, desc = "A new Lua block's code to fill in: its " +
			"pins and parameters declared, setup and main to write, and what the code may use. Finish it " +
			"and give it to lua_block.", params = {
		{name = "name", need = true, desc = "the block's name (letters, digits and _)"},
		{
			name = "inputs", flag = "--inputs",
			desc = "input pins, space separated; double unless typed: \"inp en:bool n:int\"",
		},
		{name = "outputs", flag = "--outputs", desc = "output pins: \"out\""},
		{name = "params", flag = "--params", desc = "parameters with defaults: \"gain=2 on=true\""},
	}},
	{name = "lua_block", reload = true, lua = true, prepare = mcp_lua_block, desc = "Checks a Lua block's code and " +
			"adds it to the library (replacing a block of that name): it is then a part to place with " +
			"add_part. On an error, fix the code and call again. Lua blocks run on ngspice and VACASK.", params = {
		{name = "name", need = true, desc = "the block's name: its part's name"},
		{name = "code", need = true, desc = "the whole Lua file"},
	}},
}

@(private = "file")
Mcp_Call :: struct {
	id, line: string,
}

@(private = "file")
Mcp :: struct {
	rd:        Link_Reader,
	job:       Cli_Job,
	job_id:    string, // the call the job answers ("" once cancelled)
	job_tool:  ^Mcp_Tool,
	waiting:   [dynamic]Mcp_Call, // calls that came while the job ran
	out, err:  string, // the files the jobs write to
	lib_stamp: i64, // the libraries' files, when loaded
	program:   string, // its program file
	prog_time: i64, // its program file's time, when started (or last tried)
}

// The environment variable a restarted server finds what the old one read and did not handle in:
// a file.
@(private = "file")
MCP_CARRY_ENV :: "VSPICE_MCP_CARRY"

@(private = "file")
mcp: Mcp

// Output cut past this: a tool's text goes into the model's context.
@(private = "file")
MCP_MAX_TEXT :: 1 << 20

mcp_main :: proc() {
	out_fmt, out_fmt_given = .Json, true
	dir := path_join(state_dir(), "mcp")
	os.make_directory_all(dir)
	pid := os.get_pid()
	mcp.out = strings.clone(path_join(dir, fmt.tprintf("%d.out", pid)))
	mcp.err = strings.clone(path_join(dir, fmt.tprintf("%d.err", pid)))
	mcp.lib_stamp = mcp_library_stamp()
	if exe, err := os.get_executable_path(context.allocator); err == nil {
		mcp.program = exe
		mcp.prog_time = file_mtime(exe)
	}
	mcp_carried()
	defer {
		cli_job_stop(&mcp.job)
		os.remove(mcp.out)
		os.remove(mcp.err)
	}
	for {
		free_all(context.temp_allocator)
		if mcp.job.running {
			if done, code, crashed := cli_job_wait(&mcp.job, 20 * time.Millisecond); done do mcp_job_done(code, crashed)
			link_read(&mcp.rd, os.stdin)
		} else if len(mcp.waiting) > 0 {
			c := pop_front(&mcp.waiting)
			mcp_handle(c.line, in_turn = true)
			delete(c.id)
			delete(c.line)
			continue
		} else {
			if !link_read_wait(&mcp.rd, os.stdin) && len(mcp.rd.buf) == 0 do break // the client has gone
			mcp_restart_if_rebuilt()
		}
		for line in link_next_line(&mcp.rd) do if len(strings.trim_space(line)) > 0 do mcp_handle(line)
		if mcp.rd.eof && !mcp.job.running && len(mcp.waiting) == 0 do break
	}
}

// Between calls (no job, none waiting): the program file built or installed anew since the server
// started is started in its place, given what was read and not handled yet. A program that
// does not start (a build being written, a broken one) is not: the server goes on as it is.
@(private = "file")
mcp_restart_if_rebuilt :: proc() {
	when ODIN_OS == .Windows {
		return // the program file cannot change while it runs; the jobs start it anew
	} else {
		if len(mcp.program) == 0 || mcp.rd.eof || mcp.job.running || len(mcp.waiting) > 0 do return
		t := file_mtime(mcp.program)
		// unchanged, or written less than 2 s ago (a build may still be writing it)
		if t == 0 || t == mcp.prog_time || time.now()._nsec - t < 2 * i64(time.Second) do return
		mcp.prog_time = t // tried once
		if why := mcp_program_starts(mcp.program); len(why) > 0 {
			log.warnf("mcp: %s was changed but %s: this server goes on", mcp.program, why)
			return
		}
		carry := path_join(dir_of(mcp.out), fmt.tprintf("%d.carry", os.get_pid()))
		if !write_text(carry, string(mcp.rd.buf[:])) || os.set_env(MCP_CARRY_ENV, carry) != nil {
			log.warnf("mcp: cannot hand over to the new %s", mcp.program)
			return
		}
		log.infof("mcp: %s was changed: the server starts it in its place", mcp.program)
		why := program_exec(mcp.program, os.args)
		log.warnf("mcp: cannot start %s (%s): this server goes on", mcp.program, why)
		os.unset_env(MCP_CARRY_ENV)
		os.remove(carry)
	}
}

// "" when the program at path starts and answers (--version), else why not.
@(private = "file")
mcp_program_starts :: proc(path: string) -> string {
	p, err := os.process_start({command = {path, "--version"}})
	if err != nil do return fmt.tprintf("it does not start (%v)", err)
	st, werr := os.process_wait(p, 5 * time.Second)
	if werr != nil {
		_ = os.process_kill(p)
		_, _ = os.process_wait(p)
		return "it does not answer"
	}
	if st.exit_code != 0 do return fmt.tprintf("it ends with code %d", st.exit_code)
	return ""
}

// A server started in place of the one before it (mcp_restart_if_rebuilt): what that one had read
// and not handled is read first, and the client is told the tools may have changed.
@(private = "file")
mcp_carried :: proc() {
	carry := os.get_env(MCP_CARRY_ENV, context.temp_allocator)
	if len(carry) == 0 do return
	os.unset_env(MCP_CARRY_ENV)
	if text, ok := read_text(carry, context.temp_allocator); ok do append(&mcp.rd.buf, ..transmute([]u8)text)
	os.remove(carry)
	em_begin()
	em_map()
	em_key("jsonrpc"); em_str("2.0")
	em_key("method"); em_str("notifications/tools/list_changed")
	em_map_end()
	mcp_send()
}

// Whether the text nests deeper than the JSON parser, which recurses, has the stack for.
@(private = "file")
json_too_deep :: proc(text: string) -> bool {
	depth, in_str, esc := 0, false, false
	for i in 0 ..< len(text) {
		c := text[i]
		switch {
		case esc: esc = false
		case in_str:
			if c == '\\' do esc = true
			else if c == '"' do in_str = false
		case c == '"': in_str = true
		case c == '[' || c == '{':
			depth += 1
			if depth > EDN_MAX_DEPTH do return true
		case c == ']' || c == '}': depth -= 1
		}
	}
	return false
}

// One message from the client. in_turn: a call that waited, now its turn (another that comes
// while some still wait goes after them: calls are done in the order they were made).
@(private = "file")
mcp_handle :: proc(line: string, in_turn := false) {
	if json_too_deep(line) {
		mcp_error("null", -32700, "not JSON Vspice reads (nested too deeply)")
		return
	}
	v, perr := json.parse_string(line, parse_integers = true, allocator = context.temp_allocator)
	if perr != nil {
		mcp_error("null", -32700, fmt.tprintf("not JSON (%v)", perr))
		return
	}
	msg, is_obj := v.(json.Object)
	if !is_obj {
		mcp_error("null", -32600, "a message is a JSON object")
		return
	}
	method, _ := msg["method"].(json.String)
	idv, has_id := msg["id"]
	id := mcp_id_text(idv) if has_id else ""
	params, _ := msg["params"].(json.Object)
	// without an id it is a notification: no answer, and no tool run for nobody to hear of
	if !has_id && !strings.has_prefix(method, "notifications/") do return
	switch method {
	case "initialize":
		version := MCP_PROTOCOLS[0]
		if asked, ok := params["protocolVersion"].(json.String); ok {
			for p in MCP_PROTOCOLS do if p == asked do version = p
		}
		mcp_result_begin(id)
		em_map()
		em_key("protocolVersion"); em_str(version)
		em_key("capabilities"); em_map(); em_key("tools"); em_map(); em_key("listChanged"); em_bool(true); em_map_end()
		em_map_end()
		em_key("serverInfo"); em_map(); em_key("name"); em_str("vspice"); em_key("title"); em_str("Vspice")
		em_key("version"); em_str(VSPICE_VERSION); em_map_end()
		em_key("instructions"); em_str(MCP_INSTRUCTIONS)
		em_map_end()
		mcp_result_end()
	case "ping":
		mcp_result_begin(id); em_map(); em_map_end(); mcp_result_end()
	case "tools/list":
		mcp_result_begin(id)
		em_map(); em_key("tools"); em_vec()
		for &t in MCP_TOOLS do mcp_tool_schema(&t)
		em_vec_end(); em_map_end()
		mcp_result_end()
	case "tools/call":
		if mcp.job.running || (len(mcp.waiting) > 0 && !in_turn) {
			append(&mcp.waiting, Mcp_Call{strings.clone(id), strings.clone(line)})
			return
		}
		mcp_call(id, params)
	case "notifications/cancelled":
		rid := mcp_id_text(params["requestId"])
		if mcp.job.running && rid == mcp.job_id {
			cli_job_stop(&mcp.job)
			delete(mcp.job_id)
			mcp.job_id = ""
		}
		for i := len(mcp.waiting) - 1; i >= 0; i -= 1 do if mcp.waiting[i].id == rid {
			delete(mcp.waiting[i].id)
			delete(mcp.waiting[i].line)
			ordered_remove(&mcp.waiting, i)
		}
	case:
		// notifications (initialized …) need no answer; requests the server does not know do
		if has_id do mcp_error(id, -32601, tcat("no method ", method))
	}
}

// A tool called: its job started (answered when it ends), or the answer why not.
@(private = "file")
mcp_call :: proc(id: string, params: json.Object) {
	name, _ := params["name"].(json.String)
	tool: ^Mcp_Tool
	for &t in MCP_TOOLS do if t.name == name do tool = &t
	if tool == nil {
		mcp_error(id, -32602, tcat("no tool ", name))
		return
	}
	a, _ := params["arguments"].(json.Object)
	args: []string
	err: string
	if tool.prepare != nil do args, err = tool.prepare(a)
	else do args, err = mcp_args(tool, a)
	if len(err) > 0 {
		mcp_tool_result(id, err, true)
		return
	}
	if tool.lua && S.lua_full do for x in args do if strings.has_suffix(lower(x), ".lua") {
		mcp_tool_result(
			id,
			"Lua code is not imported from an AI client while settings.edn :simulation :lua-full-access is true " +
			"(your own blocks have all of Lua then, files and programs included): set it to false to let blocks be " +
			"made here, in the sandbox",
			true,
		)
		return
	}
	// the libraries as they are on disk (the GUI, or the user, may have changed them)
	if stamp := mcp_library_stamp(); stamp != mcp.lib_stamp {
		load_config()
		mcp.lib_stamp = mcp_library_stamp()
	}
	if e := cli_job_start(&mcp.job, args, mcp.out, mcp.err); len(e) > 0 {
		mcp_tool_result(id, e, true)
		return
	}
	mcp.job_id = strings.clone(id)
	mcp.job_tool = tool
}

// The job ended: its output is the call's result (none when the call was cancelled).
@(private = "file")
mcp_job_done :: proc(code: int, crashed: bool) {
	out, err := cli_job_output(&mcp.job)
	if mcp.job_tool.reload && code == 0 {
		load_config()
		mcp.lib_stamp = mcp_library_stamp()
	}
	if len(mcp.job_id) == 0 do return
	defer {
		delete(mcp.job_id)
		mcp.job_id = ""
	}
	out = strings.trim_right_space(out)
	err = strings.trim_right_space(err)
	text := out
	if len(err) > 0 do text = tcat(out, "\n", err) if len(out) > 0 else err
	if crashed {
		text = tcat(text, "\n" if len(text) > 0 else "", "Vspice crashed doing this (its log: vspice --paths)")
	}
	// a command that found problems still answers (--check's errors, --netlist's text): an
	// error is one that answered nothing
	mcp_tool_result(mcp.job_id, text, crashed || (code != 0 && len(out) == 0))
}

// The command-line arguments of a call. A text that starts with "-" (a comment, a net's name) goes
// after "--", with the other values that have no flag, so that it is not taken for one.
@(private = "file")
mcp_args :: proc(t: ^Mcp_Tool, a: json.Object) -> (args: []string, err: string) {
	out := make([dynamic]string, context.temp_allocator)
	words := make([dynamic]int, context.temp_allocator) // where the values without a flag are
	word :: proc(out: ^[dynamic]string, words: ^[dynamic]int, flag, s: string) {
		if len(flag) > 0 do append(out, flag)
		else do append(words, len(out))
		append(out, s)
	}
	append(&out, t.cmd)
	for k in a {
		known := false
		for p in t.params do if len(p.name) > 0 && p.name == k do known = true
		if !known do return nil, tcat(t.name, " has no argument ", k)
	}
	for p in t.params {
		if len(p.fixed) > 0 {
			word(&out, &words, "", p.fixed)
			continue
		}
		v, has := a[p.name]
		if !has || v == nil {
			if p.need do return nil, tcat(t.name, " needs ", p.name)
			continue
		}
		switch p.type {
		case .String:
			s, ok := v.(json.String)
			if !ok do return nil, tcat(p.name, " is a string")
			if len(p.one_of) > 0 {
				found := false
				for x in p.one_of do if x == s do found = true
				if !found {
					return nil, tcat(p.name, " is one of ", strings.join(p.one_of, ", ", context.temp_allocator))
				}
			}
			word(&out, &words, p.flag, s)
		case .Integer:
			n: i64
			#partial switch x in v {
			case json.Integer: n = x
			case json.Float:
				if x != f64(i64(x)) do return nil, tcat(p.name, " is a whole number")
				n = i64(x)
			case: return nil, tcat(p.name, " is a whole number")
			}
			word(&out, &words, p.flag, fmt.tprintf("%d", n))
		case .Boolean:
			b, ok := v.(json.Boolean)
			if !ok do return nil, tcat(p.name, " is true or false")
			if b do append(&out, p.flag)
		case .Strings:
			xs, ok := v.(json.Array)
			if !ok do return nil, tcat(p.name, " is a list of strings")
			if p.need && len(xs) == 0 do return nil, tcat(t.name, " needs ", p.name)
			for x in xs {
				s, sok := x.(json.String)
				if !sok do return nil, tcat(p.name, " is a list of strings")
				word(&out, &words, p.flag, s)
			}
		}
	}
	append(&out, "--json")
	// the first is the file, which stays first
	dashed := false
	for w, k in words do if k > 0 && strings.has_prefix(out[w], "-") do dashed = true
	if !dashed do return out[:], ""
	ordered := make([dynamic]string, context.temp_allocator)
	for a, i in out do if i == words[0] || !slice.contains(words[:], i) do append(&ordered, a)
	append(&ordered, "--")
	for w in words[1:] do append(&ordered, out[w])
	return ordered[:], ""
}

// lua_block: the code written to <name>.lua in the server's folder, and imported from there
// (checked as any import is, then copied to the models folder).
@(private = "file")
mcp_lua_block :: proc(a: json.Object) -> (args: []string, err: string) {
	name, _ := a["name"].(json.String)
	code, _ := a["code"].(json.String)
	if !is_identifier(name) || (name[0] >= '0' && name[0] <= '9') {
		return nil, "name: a block's name is letters, digits and _, starting with a letter"
	}
	if len(strings.trim_space(code)) == 0 do return nil, "lua_block needs code"
	dir := path_join(state_dir(), "mcp", "lua")
	os.make_directory_all(dir)
	path := path_join(dir, tcat(name, ".lua"))
	if !write_text_safe(path, code) do return nil, tcat("cannot write ", path)
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "--import-model", path, "--json")
	return out[:], ""
}

// A tool in tools/list: its name, description, arguments' schema and hints.
@(private = "file")
mcp_tool_schema :: proc(t: ^Mcp_Tool) {
	em_map()
	em_key("name"); em_str(t.name)
	em_key("description"); em_str(t.desc)
	em_key("inputSchema"); em_map()
	em_key("type"); em_str("object")
	em_key("properties"); em_map()
	for p in t.params do if len(p.name) > 0 {
		em_key(p.name); em_map()
		switch p.type {
		case .String: em_key("type"); em_str("string")
		case .Integer: em_key("type"); em_str("integer")
		case .Boolean: em_key("type"); em_str("boolean")
		case .Strings:
			em_key("type"); em_str("array")
			em_key("items"); em_map(); em_key("type"); em_str("string"); em_map_end()
		}
		if len(p.one_of) > 0 {em_key("enum"); em_strs(p.one_of)}
		em_key("description"); em_str(p.desc)
		em_map_end()
	}
	em_map_end()
	em_key("required"); em_vec()
	for p in t.params do if p.need do em_str(p.name)
	em_vec_end()
	em_key("additionalProperties"); em_bool(false)
	em_map_end()
	em_key("annotations"); em_map()
	em_key("readOnlyHint"); em_bool(t.read_only)
	em_key("openWorldHint"); em_bool(false)
	em_map_end()
	em_map_end()
}

// The files the libraries are read from, as they are now: a change means loading them again.
@(private = "file")
mcp_library_stamp :: proc() -> i64 {
	s := file_mtime(user_models_dir()) * 31 + file_mtime(user_symbols_dir())
	s = s * 31 + file_mtime(model_info_path())
	for w in watched do s = s * 31 + file_mtime(w.path)
	return s
}

// A request's id as JSON, to answer with.
@(private = "file")
mcp_id_text :: proc(v: json.Value) -> string {
	#partial switch x in v {
	case json.Integer: return fmt.tprintf("%d", x)
	case json.Float: return fmt.tprintf("%.17g", x)
	case json.String:
		em_begin()
		em_str(x)
		return strings.clone(em_string(), context.temp_allocator)
	}
	return "null"
}

@(private = "file")
mcp_result_begin :: proc(id: string) {
	em_begin()
	em_map()
	em_key("jsonrpc"); em_str("2.0")
	em_key("id"); em_raw(id)
	em_key("result")
}

@(private = "file")
mcp_result_end :: proc() {
	em_map_end()
	mcp_send()
}

@(private = "file")
mcp_tool_result :: proc(id, text: string, is_error: bool) {
	text := text
	if len(text) > MCP_MAX_TEXT {
		text = fmt.tprintf("%s\n… (cut: %d bytes in all)", text_start(text, MCP_MAX_TEXT), len(text))
	}
	mcp_result_begin(id)
	em_map()
	em_key("content"); em_vec()
	em_map(); em_key("type"); em_str("text"); em_key("text"); em_str(text); em_map_end()
	em_vec_end()
	em_key("isError"); em_bool(is_error)
	em_map_end()
	mcp_result_end()
}

@(private = "file")
mcp_error :: proc(id: string, code: int, msg: string) {
	em_begin()
	em_map()
	em_key("jsonrpc"); em_str("2.0")
	em_key("id"); em_raw(id)
	em_key("error"); em_map(); em_key("code"); em_int(code); em_key("message"); em_str(msg); em_map_end()
	em_map_end()
	mcp_send()
}

@(private = "file")
mcp_send :: proc() {
	os.write_string(os.stdout, em_string())
	os.write_string(os.stdout, "\n")
}
