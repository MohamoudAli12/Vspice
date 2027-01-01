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
import "core:log"
import os "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"

// Set by make with a leading "v" (-define:VSPICE_VERSION=v2027-01.v01): -define reads values made of
// digits and dashes as numbers, the "v" keeps it a string. It is stripped here.
@(private = "file")
VSPICE_VERSION_RAW :: #config(VSPICE_VERSION, "vdev")
#assert(
	len(VSPICE_VERSION_RAW) > 1 && VSPICE_VERSION_RAW[0] == 'v',
	"pass the version with a leading v: -define:VSPICE_VERSION=v<version>",
)
VSPICE_VERSION :: VSPICE_VERSION_RAW[1:]

HELP :: `Vspice – schematic editor and waveform viewer for ngspice, Xyce and VACASK

usage:
  vspice [file.edn | file.asc ...]          open schematics in the GUI (.asc = LTspice, imported)
  vspice --waves [file.raw | file.csv ...]  the waveform viewer by itself: simulation results (raw
                                           files of ngspice, Xyce, VACASK, LTspice ASCII) and tables
                                           (CSV, TSV, LTspice's text export), a tab each
  vspice --netlist <file> [--sim <id>]      print the netlist (id: ngspice, xyce, vacask, …)
  vspice --run <file> [--sim <id>] [--csv out.csv] [--trace EXPR]… [--from x] [--to x]
                                           simulate without the GUI and list (or save) the results;
                                           a trace's range, last value and frequency, between
                                           --from and --to when given
  vspice --import-asc <in.asc> <out.edn>    convert an LTspice schematic
  vspice --import-model <file> … [--repair | --as-is]
                                           add SPICE model files (symbols for their subcircuits); a
                                           file with faults is only imported with --repair (the copy
                                           repaired, the file unchanged) or --as-is; of several, a
                                           file that cannot be imported is named and left out
  vspice --check-model <file>               report a model file's faults and what --repair would do
  vspice --embed <file.edn> [--update]      save copies of the models and symbols it uses in it
                                           (--update: the library's versions of those that differ)
  vspice --model-info <model> [field=value …] [--forget]
                                           a model's kind and ratings (as --list models); give
                                           fields (kind V I P R T F desc datasheet) the model file
                                           does not state, or --forget them (kept in model-info.edn)
  vspice --model-parts [<file> [<part> … | --none | --forget]]
                                           which entries of a library file are parts, the rest
                                           hidden: name them (or --none), or --forget the choice;
                                           with a file alone what it has, without one the files
                                           to check, whose parts are not certain
  vspice --datasheet-model <name.datasheet.edn> [-o out.lib] [--import] [--check]
                                           a device's model (MOSFET, diode, BJT, JFET) fitted to its datasheet's
                                           values and curves: the report, the fit saved in the
                                           sheet, <name>.lib written (--import: to the library;
                                           --check: run on each simulator, compared with Vspice's)
  vspice --datasheet <file.edn> <REF> [--open]
                                           where a part's datasheet is (its own, else its model's);
                                           --open opens it (PDF viewer or browser). Give a part one
                                           with --set <file.edn> REF.datasheet=<file or link>
  vspice --spice-model <file.edn> <REF> [--sim <simulator>]
                                           the SPICE model a part uses (as the netlist takes it),
                                           with the models and subcircuits it uses
  vspice --set-program <simulator> <path>   the program a simulator runs (saved in settings.edn)
  vspice --paths                            where settings, symbols, models and logs live
  vspice --diagnostics                      versions, paths and environment (for bug reports)
  vspice --check-config                     report problems in the settings, theme, shortcut and symbol files
  vspice --lua-template <name> [--inputs "inp a:bool"] [--outputs "out"] [--params "gain=2"]
                                           print a new Lua block's code to fill in (pins double
                                           unless typed :int or :bool)
  vspice --mcp                              an MCP server on stdin/stdout: AI clients (Claude, Cursor,
                                           VS Code …) build, check and simulate schematics with it
  vspice --version | --help

options: --log-level <debug|info|warning|error|fatal> (default info, or VSPICE_LOG),
         -v / --verbose (debug), -q / --quiet (warning), --log-file <path|none> (or VSPICE_LOG_FILE)
environment: VSPICE_SCALE=1.5 (UI scale), VSPICE_CONFIG_DIR=<dir> (config folder)
`

// Set by the GUI; the command line has nothing to refresh.
app_settings_changed_hook: proc()

app_settings_changed :: proc() {
	if app_settings_changed_hook != nil do app_settings_changed_hook()
}

config_loaded: bool

startup_tick: time.Tick // the last step's end

// How long each step of the start took, in the debug log.
startup_step :: proc(what: string) {
	now := time.tick_now()
	if startup_tick != {} {
		log.debugf("start: %s %.1f ms", what, time.duration_milliseconds(time.tick_diff(startup_tick, now)))
	}
	startup_tick = now
}

load_config :: proc() {
	load_settings()
	load_libraries()
	config_loaded = true
}

// What the window needs before it opens.
load_settings :: proc() {
	startup_step("")
	prefs_load()
	settings_load()
	themes_load()
	theme_apply()
	startup_step("settings, themes")
}

@(private = "file")
load_libraries :: proc() {
	symbols_load()
	models_load()
	shortcuts_load()
}

// The rest of the config read by a thread while the window opens (gui_main: opening it takes the
// graphics driver longer than reading them). Between the two nothing else of Vspice may run.
load_libraries_start :: proc() -> ^thread.Thread {
	return thread.create_and_start(proc() {
		context.logger = app_logger
		context.assertion_failure_proc = log_assertion_failure
		load_libraries()
	})
}

load_libraries_wait :: proc(t: ^thread.Thread) {
	thread.join(t)
	thread.destroy(t)
	config_loaded = true
	startup_step("symbols and models, after the window")
}

// The config loaded unless it is already (a command run by the MCP server, mcp.odin, in a fork
// of its process: loaded there once).
load_config_once :: proc() {
	if !config_loaded do load_config()
}

main :: proc() {
	win_console_attach() // Windows: print to the terminal Vspice was started from
	rest0, level, log_file, log_err := log_parse_args(os.args[1:])
	rest := out_fmt_parse(rest0)
	// answered before the log file is opened: these never touch the disk
	if len(rest) > 0 {
		switch rest[0] {
		case "--help", "-h", "--version", "--paths":
			if len(log_err) > 0 do fmt.eprintln("Vspice WARN ", log_err)
		}
		switch rest[0] {
		case "--help", "-h":
			fmt.print(HELP)
			fmt.print("\n", CLI_HELP)
			return
		case "--version":
			fmt.println("vspice", VSPICE_VERSION)
			return
		case "--paths":
			fmt.printfln("config   %s", config_dir())
			fmt.printfln("data     %s  (symbols/, models/)", data_dir())
			fmt.printfln("state    %s  (vspice.log, runs/)", state_dir())
			return
		}
	}
	log_init(level, log_file)
	context.logger = app_logger
	context.assertion_failure_proc = log_assertion_failure
	log_install_crash_handlers()
	defer log_shutdown()
	if len(log_err) > 0 do log.warn(log_err)
	log.debugf(
		"vspice %s (%s/%s), log level %s, log file %s", VSPICE_VERSION, ODIN_OS, ODIN_ARCH, level_name(log_level()),
		log_file_path(),
	)
	log.debugf("arguments: %v", rest)
	if len(rest) > 0 && rest[0] == "--waves" {
		// the waveform viewer, a process of its own (wave_link.odin)
		load_settings()
		viewer.on = true
		files := make([dynamic]string)
		for a in rest[1:] {
			switch {
			case a == "--link": viewer.linked = true
			case strings.has_prefix(a, "--beside="):
				for f, i in strings.split(a[len("--beside="):], ",", context.temp_allocator) do if i < 4 {
					n, _ := strconv.parse_int(f)
					viewer.beside[i] = i32(n)
				}
			case: append(&files, a)
			}
		}
		gui_main(files[:])
		return
	}
	if len(rest) > 0 && cli_main(rest) do return
	// a mistyped command: an error, not a window (which a script would wait for)
	if len(rest) > 0 && strings.has_prefix(rest[0], "--") && !file_exists(rest[0]) {
		cli_usage(tcat("unknown command ", rest[0], " (vspice --help lists them)"))
	}
	load_settings()
	gui_main(rest[:])
}
