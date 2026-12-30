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
import "core:slice"
import os "core:os"
import "core:strings"
import "core:time"

// Runs a simulator as a separate process (a crash cannot take Vspice down), then reads
// the raw file(s) it wrote. A run with a .step directive runs the simulator once per step
// value, a .fra once per frequency: several at a time, one per processor core (a simulator
// that writes a raw file per analysis into the run folder: one after the other); the plots of
// each step are labelled with its value, in the order of the values.

Run_State :: enum u8 {Idle, Running, Done, Failed}

// One simulator process of a run: its files and its command line.
Run_Step :: struct {
	label:    string, // "R=2k" for a .step run, "" for a single run
	netlist:  string,
	value:    Maybe(Step_Value), // a .step's: its netlist is written when it starts (run_step_netlist)
	raw:      string, // where the results are (a simulator writing a raw file per analysis: Run.dir)
	log_path: string,
	out_path: string, // the simulator's output (stdout and stderr)
	cmd:      [dynamic]string,
	// while it runs, and what it gave
	proc_:     os.Process,
	out_file:  ^os.File,
	running:   bool,
	done:      bool,
	exit_code: int,
	log_text:  string,
	plots:     [dynamic]Plot,
}

Run :: struct {
	state:      Run_State,
	sim_id:     string,
	sim_name:   string,
	dialect:    Dialect,
	raw_files:  Raw_Files,
	dir:        string,
	started:    time.Tick,
	elapsed:    f64,
	plots:      [dynamic]Plot,
	message:    string, // error or summary
	log_text:   string,
	net_text:   string,
	warnings:   [dynamic]string,
	op_values:  [dynamic]Op_Value, // the nets' voltages and the parts' currents at its operating point
	plot_traces: [dynamic]string, // .plot directives: shown in the waveform viewer when the run is done
	meas_lines: [dynamic]string, // .meas directives: measured on the results when the run is done
	measures:   [dynamic]string, // their results, one line each
	meas_rows:  [dynamic]Meas_Row, // the same results, for the measurement table
	random:     bool, // a Monte Carlo run (random functions in the values): statistics of the .meas
	noise_currents: []bool, // of each .noise, whether its input is a current source (the input noise is in A)
	stem:       string, // the run's files are named after (run_dir_for)
	sch:        ^Schematic, // a .step run: the circuit it was started with, and its file
	doc_path:   string,
	base:       Sch_Base, // the circuit's: its blocks are found for its results as for its netlist
	dc_outers:  []Dc_Outer, // of each .dc, its second source
	steps:      [dynamic]Run_Step, // one per simulator process
	jobs:       int, // how many steps run at a time
	errs:       [dynamic]string, // raw files that could not be read
	fra:        Fra_Run, // a .fra run: the loop gain from the steps' transients
	vnames:     [dynamic][2]string, // a net's vector in the simulator's results, and its own name (result_net_name)
	vunits:     [dynamic][2]string, // a net's vector (its own name), and what its voltage stands for (Net_Info.units)
	// the .meas and the ratings wait for their vectors, read in the background (raw_poll)
	results_waiting: bool,
	live_at:    time.Tick, // run_live's last look at the raw files
	live_shown: bool, // its plots were shown while it ran
	// the run of another process (the waveform window's schematic): its results followed as they are
	// written (run_watch)
	watched:    bool,
}

// A circuit to run: its file ("": not saved, and id tells it from the others), and how the schematics
// open in the editor are found (Sch_Base.open).
Run_Source :: struct {
	path: string,
	id:   int,
	open: proc(path: string) -> ^Schematic,
}

run_base :: proc(src: Run_Source) -> Sch_Base {
	return {dir_of(abs_path(src.path)) if len(src.path) > 0 else "", src.open}
}

doc_source :: proc(d: ^Doc) -> Run_Source {return {d.path, d.id, schematic_open_in_tab}}

run_free :: proc(r: ^Run) {
	raw_drop(r.plots[:])
	for &p in r.plots do plot_free(&p)
	delete(r.plots)
	delete(r.sim_id); delete(r.sim_name); delete(r.dir); delete(r.message)
	delete(r.log_text); delete(r.net_text)
	for w in r.warnings do delete(w)
	delete(r.warnings)
	op_values_free(r)
	for s in r.plot_traces do delete(s)
	delete(r.plot_traces)
	for s in r.meas_lines do delete(s)
	delete(r.meas_lines)
	for s in r.measures do delete(s)
	delete(r.measures)
	for v in r.vnames {delete(v[0]); delete(v[1])}
	delete(r.vnames)
	for v in r.vunits {delete(v[0]); delete(v[1])}
	delete(r.vunits)
	for row in r.meas_rows do delete_meas_row(row)
	delete(r.meas_rows)
	for &st in r.steps do run_step_free(&st)
	delete(r.steps)
	for e in r.errs do delete(e)
	delete(r.errs)
	delete(r.noise_currents)
	dc_outers_free(r.dc_outers)
	delete(r.stem); delete(r.doc_path); delete(r.base.dir)
	if r.sch != nil {
		sch_free(r.sch)
		free(r.sch)
	}
	fra_run_free(&r.fra)
	r^ = {}
}

// Folder for the files of a run: one per schematic, named after it (test.edn: test/), beside
// the schematic, in the state folder or in Settings.output_dir. VACASK runs in a vacask folder
// inside it: it writes a raw file per analysis into its working folder, and Vspice deletes those
// before each run, which would take the other simulators' raw files too.
run_dir_for :: proc(doc_path: string, doc_id: int, dialect: Dialect) -> (dir, stem: string) {
	stem = stem_name(doc_path) if len(doc_path) > 0 else fmt.tprintf("untitled-%d", doc_id)
	switch S.output_place {
	case .Beside_Schematic:
		dir = path_join(dir_name(abs_path(doc_path)), stem) if len(doc_path) > 0 else
			path_join(state_dir(), "runs", stem)
	case .State_Folder:
		dir = path_join(state_dir(), "runs", stem)
	case .Folder:
		dir = path_join(S.output_dir, stem)
	}
	if dialect == .Vacask do dir = path_join(dir, "vacask")
	return
}

// The netlist of the schematic as its run builds it (stem: run_dir_for's); label: a .fra
// point's, after the title.
run_netlist :: proc(
	sch: ^Schematic, src: Run_Source, stem: string, sim: ^Simulator_Def, label := "", fra_point := 0,
	draw := Random_Run{}, temp := "",
) -> Netlist {
	title := tcat("Vspice: ", base_name(src.path if len(src.path) > 0 else stem))
	if len(label) > 0 do title = tcat(title, " ", label)
	return netlist_build(
		sch, sim, title, run_base(src), fra_point, draw, temp,
	)
}

// Waits for a run to end (without the GUI: the command line, the model bench).
run_wait :: proc(r: ^Run) {
	for r.state == .Running {
		time.sleep(2 * time.Millisecond)
		run_poll(r)
	}
}

// Whether a finished run's results are of the schematic as it is now: false when the circuit
// was changed after it. A Monte Carlo's netlist differs at each build: taken as current.
run_current :: proc(r: ^Run, sch: ^Schematic, src: Run_Source) -> bool {
	if r.state != .Done || r.random do return true
	sim := simulator_def(r.sim_id)
	if sim == nil do return true
	_, stem := run_dir_for(src.path, src.id, sim.dialect)
	return same_generated(run_netlist(sch, src, stem, sim).text, r.net_text)
}

// The simulator's version as it says it ("ngspice-47", "XyceNF Release 7.10.0", "vacask
// 0.3.4"), asked once per program with -v (all three know it); "" when it cannot be found.
sim_version :: proc(sim: ^Simulator_Def) -> string {
	@(static) known: map[string]string
	if len(sim.command) == 0 do return ""
	prog, ok := find_program(sim.command[0])
	if !ok do return ""
	if v, seen := known[prog]; seen do return v
	version := ""
	out := path_join(state_dir(), fmt.tprintf("sim-version-%d.txt", os.get_pid())) // (another Vspice may be asking too)
	os.make_directory_all(state_dir())
	if f, err := create_for_child(out); err == nil {
		p, perr := os.process_start({command = {prog, "-v"}, stdout = f, stderr = f})
		if perr == nil {
			// a program that does not know -v and waits instead is stopped
			if _, werr := os.process_wait(p, 3 * time.Second); werr != nil {
				_ = os.process_kill(p)
				_, _ = os.process_wait(p)
			}
		}
		os.close(f)
		if text, rok := read_text(out, context.temp_allocator); rok {
			for l in strings.split_lines(text, context.temp_allocator) {
				t := strings.trim(l, "* \t\r.")
				if !strings.contains_any(t, "0123456789") do continue
				if i := strings.index(t, " : "); i >= 0 do t = t[:i]
				version = strings.trim_prefix(t, "This is ")
				break
			}
		}
		_ = os.remove(out)
	}
	known[strings.clone(prog)] = strings.clone(version)
	return known[prog]
}

// The environment a run's simulators are started in: Vspice's own (nil), and when several run at a
// time, OpenMP's threads sleeping while they wait unless the user says otherwise. ngspice starts one
// per core, and by default they wait spinning: the runs of a .step then starve each other. (One run
// alone is faster with them spinning.)
@(private = "file")
sim_env :: proc(r: ^Run) -> []string {
	if r.jobs < 2 || len(r.steps) < 2 do return nil
	env, err := os.environ(context.temp_allocator)
	if err != nil do return nil // Vspice's own
	for e in env do if strings.has_prefix(e, "OMP_WAIT_POLICY=") do return env
	out := make([]string, len(env) + 1, context.temp_allocator)
	copy(out, env)
	out[len(env)] = "OMP_WAIT_POLICY=passive"
	return out
}

// Writes the netlist(s) and starts the simulator. The result is filled into r.
run_start :: proc(r: ^Run, sch: ^Schematic, src: Run_Source, sim: ^Simulator_Def) {
	if _, ok := run_setup(r, sch, src, sim, true); !ok do return
	// several at a time, unless the simulator writes its raw files by analysis name into the
	// run folder (VACASK: tran1.raw …), where two runs would overwrite each other's
	r.jobs = 1 if r.raw_files == .Per_Analysis else clamp(os.get_processor_core_count(), 1, 16)
	r.state = .Running
	r.started = time.tick_now()
	run_launch_next(r)
}

// The results that the schematic's last run left in its run folder, read again instead of running
// it (a long simulation): r as that run would be when it finished. Its steps are the netlist's
// now (a .step's values, a .fra's frequencies). stale: the warning (also in r.warnings) when that
// run's netlist was not the one the schematic gives now (the circuit or the simulator changed since).
run_load :: proc(r: ^Run, sch: ^Schematic, src: Run_Source, sim: ^Simulator_Def) -> (stale: string) {
	changed, ok := run_setup(r, sch, src, sim, false)
	if !ok do return
	// the run's time: its first raw file's (a simulator writing a raw file per analysis: the folder's)
	files := make([dynamic]string, context.temp_allocator)
	for &st in r.steps do append(&files, ..run_raw_files(r, &st))
	if len(files) == 0 {
		r.state = .Failed
		set_str(&r.message, fmt.tprintf(
			"%s has no results of an earlier %s run of this schematic. Run it once (Simulate › Run): its results can " +
			"then be loaded without running again.",
			r.dir, r.sim_name,
		))
		return
	}
	when_ := ""
	if fi, err := os.stat(files[0], context.temp_allocator); err == nil do when_ = fmt_local_time(fi.modification_time)
	for &st, k in r.steps {
		st.done = true
		run_collect(r, k)
	}
	if changed {
		stale = fmt.tprintf(
			"These results are of the run of %s, and the netlist was different then: the circuit (or the simulator) " +
			"has been changed since. Run it again for results of the circuit as it is.",
			when_,
		)
		append(&r.warnings, strings.clone(stale))
	}
	r.state = .Running
	run_finish(r)
	if r.state == .Done {
		set_str(&r.message, fmt.tprintf(
			"%s: %d plot%s of the run of %s (loaded, not run again)", r.sim_name, len(r.plots),
			"" if len(r.plots) == 1 else "s", when_,
		))
	}
	return
}

// A run going in another process (the schematic of a waveform window): r follows its files as
// they are written (run_live), as the schematic's own window does; its end comes from that
// process (run_load then). False when its netlist has errors.
run_watch :: proc(r: ^Run, sch: ^Schematic, src: Run_Source, sim: ^Simulator_Def) -> bool {
	if _, ok := run_setup(r, sch, src, sim, false); !ok do return false
	r.state = .Running
	r.watched = true
	r.started = time.tick_now()
	return true
}

// What a run and a load (run_load) share: r afresh, the netlist built, and a step per simulator
// process with its files (written for a run, write; else compared with the files the last run
// wrote). ok false when the netlist has errors (r.state .Failed); stale: a file differs.
@(private = "file")
run_setup :: proc(
	r: ^Run, sch: ^Schematic, src: Run_Source, sim: ^Simulator_Def, write: bool,
) -> (stale, ok: bool) {
	run_free(r)
	r.sim_id = strings.clone(sim.id)
	r.sim_name = strings.clone(sim.name)
	r.dialect, r.raw_files = sim.dialect, sim.raw
	dir, stem := run_dir_for(src.path, src.id, sim.dialect)
	r.dir, r.stem = strings.clone(dir), strings.clone(stem)
	r.base = run_base(src)
	r.base.dir = strings.clone(r.base.dir)
	if write do os.make_directory_all(dir)
	ext := "sim" if sim.dialect == .Vacask else "net"

	nl := run_netlist(sch, src, stem, sim)
	r.net_text = strings.clone(nl.text)
	r.random = nl.random
	r.noise_currents = slice.clone(noise_inputs_current(sch, sim))
	r.dc_outers = dc_outers(sch, sim)
	for n, i in nl.nets.names {
		pair := [2]string{result_net_name(n, sim), lower(n)}
		if r.dialect != .Vacask do for &x in pair do x = tcat("v(", x, ")")
		if pair[0] != pair[1] do append(&r.vnames, [2]string{strings.clone(pair[0]), strings.clone(pair[1])})
		if u := nl.nets.units[i]; len(u) > 0 do append(&r.vunits, [2]string{strings.clone(pair[1]), strings.clone(u)})
	}
	for w in nl.warnings do append(&r.warnings, strings.clone(w))
	for e in nl.plot_traces do append(&r.plot_traces, strings.clone(e))
	for e in nl.meas_lines do append(&r.meas_lines, strings.clone(e))
	if nl.has_lua && sim.engine == .Ngspice {
		if old := lua_ngspice_too_old(sim_version(sim)); len(old) > 0 do append(&nl.errors, old)
	}
	if len(nl.errors) > 0 {
		r.state = .Failed
		r.message = strings.clone(strings.join(nl.errors[:], "\n", context.temp_allocator))
		return false, false
	}
	if nl.fra.on {
		r.fra = {
			on = true, x = strings.clone(nl.fra.x), y = strings.clone(nl.fra.y), freqs = slice.clone(nl.fra.freqs),
			settle = nl.fra.settle, amp = nl.fra.amp, cycles = nl.fra.cycles,
		}
		// the loop gain is what an FRA shows: the .plot and .meas of the transient have no run
		for e in r.plot_traces do delete(e)
		clear(&r.plot_traces)
		append(&r.plot_traces, strings.clone("loop_gain"))
	}
	// one step: the schematic's own files; a .step run: a netlist, raw and log per value; a
	// .fra run: per frequency
	n := max(1, len(nl.steps), len(nl.fra.freqs))
	// the runs of a .fra (four files per frequency), a Monte Carlo and a .step (four per run) in
	// a folder of their own in the run folder (fra/, mc/, step/), named <name>.<set><k>
	set := "fra" if nl.fra.on else "mc" if nl.random && len(nl.steps) > 0 else "step"
	step_dir := dir
	if len(nl.steps) > 0 || nl.fra.on {
		step_dir = path_join(dir, set)
		if write do os.make_directory_all(step_dir)
	}
	cmd := run_command(sim, &nl)
	if write && len(nl.steps) > 0 {
		// the circuit as it is now: it may be edited while the steps run
		r.sch = new_clone(sch_copy_full(sch))
		r.doc_path = strings.clone(src.path)
	}
	for k in 0 ..< n {
		text := nl.text
		label := ""
		value: Maybe(Step_Value)
		step_stem := stem
		if len(nl.steps) > 0 {
			label = nl.steps[k].label
			// written when the step starts (run_launch): a run of many steps does not hold up the window
			if write do value = step_value_clone(nl.steps[k])
			else do text = run_step_netlist(r, nl.steps[k], k, sch, src, sim)
			step_stem = tcat(stem, ".", set, itoa(k + 1))
		} else if nl.fra.on {
			label = fra_label(nl.fra.freqs[k])
			if k > 0 {
				nk := run_netlist(sch, src, stem, sim, label, fra_point = k)
				text = nk.text
			}
			step_stem = tcat(stem, ".", set, itoa(k + 1))
		}
		netlist := path_join(step_dir, tcat(step_stem, ".", ext))
		st := Run_Step{
			label    = strings.clone(label),
			netlist  = strings.clone(netlist),
			value    = value,
			raw     = strings.clone(
				tcat(netlist, ".raw") if nl.xyce_print_raw else path_join(step_dir, tcat(step_stem, ".raw")),
			),
			log_path = strings.clone(path_join(step_dir, tcat(step_stem, ".log"))),
			out_path = strings.clone(path_join(step_dir, tcat(step_stem, ".out"))),
		}
		if !write {
			// the netlist the last run wrote: the results are of it (the first step's is the run's)
			old, rok := read_text(st.netlist, context.temp_allocator)
			if !rok || !same_generated(old, text) {
				stale = true
				if k == 0 && rok do set_str(&r.net_text, old)
			}
		} else if value == nil && !write_text(st.netlist, text) {
			r.state = .Failed
			r.message = fmt.aprintf("cannot write %s", st.netlist)
			run_step_free(&st)
			return false, false
		}
		for c in cmd do append(&st.cmd, strings.clone(run_command_arg(c, &st, dir)))
		append(&r.steps, st)
	}
	return stale, true
}

// The netlist of the k-th step of a .step: the run's (r.net_text) with its value; random
// functions: each run its own numbers, from its value; a temperature step: at its temperature.
@(private = "file")
run_step_netlist :: proc(
	r: ^Run, st: Step_Value, k: int, sch: ^Schematic, src: Run_Source, sim: ^Simulator_Def,
) -> string {
	text := r.net_text
	if r.random || len(st.temp) > 0 {
		draw := step_draw(st, k) if r.random else Random_Run{}
		text = run_netlist(sch, src, r.stem, sim, draw = draw, temp = st.temp).text
	}
	if len(st.temp) > 0 do return text
	return step_netlist(text, st.assign, r.dialect == .Vacask)
}

@(private = "file")
step_value_clone :: proc(v: Step_Value) -> Step_Value {
	return {label = strings.clone(v.label), assign = strings.clone(v.assign), temp = strings.clone(v.temp)}
}

// Starts the steps that wait, up to r.jobs running.
@(private = "file")
run_launch_next :: proc(r: ^Run) {
	running := 0
	for &st in r.steps do if st.running do running += 1
	for &st, k in r.steps {
		if running >= r.jobs || r.state == .Failed do return
		if st.running || st.done do continue
		run_launch(r, k)
		if r.state == .Failed do return
		running += 1
	}
}

// An argument of a run's command line (run_command) with the step's files.
@(private = "file")
run_command_arg :: proc(a: string, st: ^Run_Step, dir: string) -> string {
	x := a
	x, _ = strings.replace_all(x, "{netlist}", st.netlist, context.temp_allocator)
	x, _ = strings.replace_all(x, "{raw}", st.raw, context.temp_allocator)
	x, _ = strings.replace_all(x, "{log}", st.log_path, context.temp_allocator)
	x, _ = strings.replace_all(x, "{dir}", dir, context.temp_allocator)
	return x
}

// The command line of a run: the simulator's :command, its {netlist}, {raw} … still to be
// replaced by each step's (run_command_arg).
@(private = "file")
run_command :: proc(sim: ^Simulator_Def, nl: ^Netlist) -> []string {
	cmd := make([dynamic]string, context.temp_allocator)
	for a in sim.command do append(&cmd, path_join(home_dir(), a[2:]) if strings.has_prefix(a, "~/") else a)
	// the program as find_program finds it (shown in Diagnostics and PDFs): on Windows a name
	// would be found by the system, which takes ngspice.exe, the GUI build, not ngspice_con
	if len(cmd) > 0 do if p, ok := find_program(cmd[0]); ok do cmd[0] = p
	// Xyce with a .print … format=raw line, or a noise-only netlist (its noise is in the
	// _noise.dat file, and -r would only add the transfer function): no -r
	if nl.xyce_print_raw || nl.xyce_noise_only {
		for i := 1; i + 1 < len(cmd); i += 1 do if cmd[i] == "-r" && cmd[i + 1] == "{raw}" {
			remove_range(&cmd, i, i + 2)
			break
		}
	}
	// PSpice models: ngspice's compatibility mode (unless the command sets one itself)
	if len(nl.ngbehavior) > 0 && sim.engine == .Ngspice && len(cmd) > 0 &&
			!strings.contains(strings.join(sim.command, " ", context.temp_allocator), "ngbehavior") {
		inject_at(&cmd, 1, "-D", tcat("ngbehavior=", nl.ngbehavior))
	}
	return cmd[:]
}

@(private = "file")
run_step_free :: proc(st: ^Run_Step) {
	delete(st.label); delete(st.netlist); delete(st.raw); delete(st.log_path); delete(st.out_path)
	if v, is := st.value.?; is {delete(v.label); delete(v.assign); delete(v.temp)}
	for c in st.cmd do delete(c)
	delete(st.cmd)
	delete(st.log_text)
	for &p in st.plots do plot_free(&p)
	delete(st.plots)
}

// Starts the simulator for step k.
@(private = "file")
run_launch :: proc(r: ^Run, k: int) {
	st := &r.steps[k]
	// results of an earlier run or step must not be read as this one's (a simulator that
	// fails writes none): a per-analysis simulator writes the same names every step
	if r.raw_files == .Per_Analysis {
		_, files := list_dir(r.dir, {"raw"})
		for f in files do os.remove(path_join(r.dir, f))
		if dir := step_raw_dir(r, st); len(dir) > 0 {
			_, kept := list_dir(dir, {"raw"})
			for f in kept do os.remove(path_join(dir, f))
		}
	}
	os.remove(st.raw)
	os.remove(tcat(st.netlist, "_noise.dat"))
	os.remove(st.log_path)
	if v, is := st.value.?; is {
		sim := simulator_def(r.sim_id)
		src := Run_Source{path = r.doc_path, open = r.base.open}
		if sim == nil || !write_text(st.netlist, run_step_netlist(r, v, k, r.sch, src, sim)) {
			run_kill_all(r)
			r.state = .Failed
			set_str(
				&r.message,
				fmt.tprintf("cannot write %s", st.netlist) if sim != nil else
				tcat(r.sim_name, " is no longer in settings.edn"),
			)
			return
		}
	}
	out, oerr := create_for_child(st.out_path)
	if oerr == nil do st.out_file = out
	log.infof("run: %s", strings.join(st.cmd[:], " ", context.temp_allocator))
	p, err := os.process_start(
		{command = st.cmd[:], working_dir = r.dir, env = sim_env(r), stdout = st.out_file, stderr = st.out_file},
	)
	if err != nil {
		run_kill_all(r)
		r.state = .Failed
		set_str(&r.message, fmt.tprintf(
			"Could not start %s (\"%s\"): %v.\nIs it installed? Set its path under :simulators :%s :command in " +
			"settings.edn.",
			r.sim_name, st.cmd[0], err, r.sim_id,
		))
		if st.out_file != nil {os.close(st.out_file); st.out_file = nil}
		return
	}
	st.proc_ = p
	st.running = true
}

@(private = "file")
run_kill_all :: proc(r: ^Run) {
	for &st in r.steps do if st.running {
		_ = os.process_kill(st.proc_)
		_, _ = os.process_wait(st.proc_)
		if st.out_file != nil {os.close(st.out_file); st.out_file = nil}
		st.running = false
	}
}

run_stop :: proc(r: ^Run) {
	if r.state != .Running do return
	run_kill_all(r)
	// what it had written: kept, as it is
	for &p in r.plots do plot_live_end(&p)
	r.state = .Failed
	set_str(&r.message, "stopped")
}

// Called every frame; returns true when the run has just finished.
run_poll :: proc(r: ^Run) -> bool {
	if r.state != .Running do return false
	r.elapsed = time.duration_seconds(time.tick_since(r.started))
	if r.watched do return false // it ends when its process says so
	for &st, k in r.steps {
		if !st.running do continue
		ps, err := os.process_wait(st.proc_, 0)
		if err != nil || !ps.exited do continue
		st.running = false
		st.done = true
		st.exit_code = ps.exit_code
		if st.out_file != nil {os.close(st.out_file); st.out_file = nil}
		step_raw_keep(r, &st)
		run_collect(r, k)
	}
	pending := false
	for &st in r.steps do if !st.done do pending = true
	if pending {
		if S.timeout > 0 && r.elapsed > S.timeout {
			run_stop(r)
			set_str(&r.message, fmt.tprintf(
				"stopped after the %.0f s timeout (:simulation :timeout in settings.edn)", S.timeout,
			))
			return true
		}
		run_launch_next(r)
		return r.state == .Failed
	}
	run_finish(r)
	return true
}

// Every step has finished (or its results were loaded): the run's logs and plots, its state and message.
@(private = "file")
run_finish :: proc(r: ^Run) {
	raw_now()
	// every step has finished: the logs and plots in the order of the steps
	delete(r.log_text)
	if len(r.steps) == 1 do r.log_text = strings.clone(r.steps[0].log_text)
	else {
		b := strings.builder_make()
		for &st in r.steps do fmt.sbprintf(&b, "== %s ==\n%s\n\n", st.label, st.log_text)
		r.log_text = strings.to_string(b)
	}
	// the plots shown while it ran: their values read so far to the finished plots
	live := r.plots
	r.plots = make([dynamic]Plot)
	defer {
		for &p in live do plot_free(&p)
		delete(live)
	}
	for &st in r.steps do for &p in st.plots do for &q in live do if plot_live_give(&q, &p) do break
	if r.fra.on {
		fra_finish(r)
	} else {
		for &st in r.steps {
			if len(r.steps) > 1 && len(st.plots) == 0 {
				append(&r.warnings, strings.clone(fmt.tprintf("[%s]: no results", st.label)))
			}
			append(&r.plots, ..st.plots[:])
			clear(&st.plots)
		}
	}
	last := &r.steps[len(r.steps) - 1]
	if len(r.plots) == 0 {
		r.state = .Failed
		msg := fmt.tprintf("%s finished (exit code %d) without results.", r.sim_name, last.exit_code)
		if r.fra.on do msg = fmt.tprintf("%s: the FRA has no results at any frequency.", r.sim_name)
		if len(r.errs) > 0 do msg = tcat(msg, "\n", strings.join(r.errs[:], "\n", context.temp_allocator))
		if hint := op_failed_hint(r.log_text, r.net_text); len(hint) > 0 do msg = tcat(msg, "\n", hint)
		tail := log_errors(r.log_text)
		if len(tail) > 0 do msg = tcat(msg, "\n\n", tail)
		set_str(&r.message, msg)
		return
	}
	r.state = .Done
	steps_note := ""
	if r.fra.on do steps_note = fmt.tprintf(" (FRA: %d frequencies)", len(r.steps))
	else if len(r.steps) > 1 do steps_note = fmt.tprintf(" (%d steps)", len(r.steps))
	set_str(&r.message, fmt.tprintf(
		"%s: %d plot%s%s, %.2f s", r.sim_name, len(r.plots), "" if len(r.plots) == 1 else "s", steps_note, r.elapsed,
	))
	failed := 0
	for &st in r.steps do if st.exit_code != 0 do failed += 1
	if failed > 0 && len(r.steps) == 1 {
		set_str(&r.message, fmt.tprintf("%s (exit code %d – see the log)", r.message, last.exit_code))
	} else if failed > 0 {
		set_str(&r.message, fmt.tprintf("%s (%d of the runs failed – see the log)", r.message, failed))
	}
}

// Reads what step k wrote: its log, and its plots into st.plots (labelled with its value).
@(private = "file")
run_collect :: proc(r: ^Run, k: int) {
	raw_now()
	step := &r.steps[k]
	label := step.label
	lt, _ := read_text(step.log_path, context.temp_allocator)
	ot, _ := read_text(step.out_path, context.temp_allocator)
	step.log_text = strings.clone(strings.trim_space(tcat(ot, "\n", lt)))
	out := &step.plots
	for f in run_raw_files(r, step) {
		plots, perr := raw_read(f)
		// a simulator that failed leaves an empty raw file: its own errors say why
		if len(perr) > 0 && !(step.exit_code != 0 && len(plots) == 0) do append(&r.errs, strings.clone(perr))
		for &p in plots {
			run_plot_names(r, &p)
			append(out, p)
		}
		delete(plots)
	}
	// the values the run itself uses: the one-point plots' (the operating point on the schematic,
	// the table of values) and the noise spectra (their units, densities and totals). A curve's
	// are read when it is shown (raw.odin; a step's own files: step_raw_keep).
	for &p in out do if !plot_listed(&p) || plot_kind(&p) == "noise" do plot_load_all(&p)
	// Xyce writes its noise analysis to a text file beside the netlist; VACASK's noise is a raw file
	noise_file := tcat(step.netlist, "_noise.dat")
	if file_exists(noise_file) {
		np, nerr := xyce_noise_read(noise_file)
		if len(nerr) > 0 do append(&r.errs, strings.clone(nerr))
		else do append(out, np)
	}
	plots_split_sweeps(out, r.dc_outers)
	plots_tidy(out, r.dialect, r.noise_currents)
	// the plots of a .step run say which value they are for
	if len(label) > 0 do for &p in out do plot_label(&p, label)
}

// What Vspice makes of the plots a simulator wrote (a run's, a raw file opened in the waveform
// viewer): the noise spectra's units and densities, and the integrated noise where the
// simulator gives none (ngspice has its own, which is used). noise_currents: of each noise
// analysis, whether its input is a current source (noise_inputs_current); of a raw file by itself,
// ngspice's name for the total that follows the spectra says it.
plots_tidy :: proc(out: ^[dynamic]Plot, dialect: Dialect, noise_currents: []bool = nil) {
	if dialect == .Vacask {
		for &p in out do vacask_noise_density(&p)
	}
	k := 0
	for &p, i in out {
		if plot_kind(&p) != "noise" || vec_index(&p, "onoise_spectrum") < 0 do continue
		current := i + 1 < len(out) && vec_index(&out[i + 1], NOISE_TOTAL_CURRENT) >= 0
		if k < len(noise_currents) do current = noise_currents[k]
		noise_units(&p, current)
		k += 1
	}
	has_totals := false
	for &p, i in out do if strings.has_prefix(p.name, "Integrated Noise") {
		has_totals = true
		// ngspice's input total is not the integral of its own input spectrum (12 % off for an
		// RC low-pass): taken from the spectrum before it
		if i == 0 do continue
		if t, ok := noise_totals(&out[i - 1]); ok {
			if v := vec_find(&p, t.vecs[1].name); v != nil && len(v.re) == 1 do v.re[0] = t.vecs[1].re[0]
			plot_free(&t)
		}
	}
	if !has_totals {
		n := len(out)
		for i in 0 ..< n {
			if plot_kind(&out[i]) != "noise" do continue
			if t, ok := noise_totals(&out[i]); ok do append(out, t)
		}
	}
}

// Where a step of several keeps the raw files of a simulator that writes one per analysis
// into the run folder (VACASK: tran1.raw …): a folder of its own beside its netlist
// (step/test.step1/tran1.raw), so the next step does not overwrite them and the run can be
// loaded again (Load last results, a waveform window opening). "" for a run of one step.
@(private = "file")
step_raw_dir :: proc(r: ^Run, step: ^Run_Step) -> string {
	if r.raw_files != .Per_Analysis || len(r.steps) < 2 do return ""
	return strings.trim_suffix(step.raw, ".raw")
}

// A finished step's raw files moved from the run folder to its own (step_raw_dir).
@(private = "file")
step_raw_keep :: proc(r: ^Run, step: ^Run_Step) {
	dir := step_raw_dir(r, step)
	if len(dir) == 0 do return
	os.make_directory_all(dir)
	_, fs := list_dir(r.dir, {"raw"})
	for f in fs do _ = os.rename(path_join(r.dir, f), path_join(dir, f))
}

// The raw files of a step: only this run's (a single-raw simulator runs in the schematic's
// folder, where the raw files of other schematics may lie).
@(private = "file")
run_raw_files :: proc(r: ^Run, step: ^Run_Step) -> []string {
	files := make([dynamic]string, context.temp_allocator)
	if r.raw_files == .Per_Analysis {
		dir := step_raw_dir(r, step)
		if len(dir) == 0 do dir = r.dir
		_, fs := list_dir(dir, {"raw"})
		for f in fs do append(&files, path_join(dir, f))
	} else if file_exists(step.raw) {
		append(&files, step.raw)
	}
	return files[:]
}

// A plot's names as Vspice gives them, from the simulator's.
@(private = "file")
run_plot_names :: proc(r: ^Run, p: ^Plot) {
	// VACASK's DC sweep (Vspice's "analysis dcN op" in a sweep) is named "Operating Point"
	if r.dialect == .Vacask && strings.has_prefix(base_name(p.file), "dc") && p.npoints > 1 &&
			strings.contains(lower(p.name), "operating") {
		delete(p.name)
		p.name = strings.clone("DC transfer characteristic")
	}
	// Xyce writes its operating point as a DC sweep of one point
	if p.npoints == 1 && plot_kind(p) == "dc" {
		delete(p.name)
		p.name = strings.clone("Operating Point")
	}
	// the nets the simulator has under another name (result_net_name) by their own
	for &v in p.vecs do for vn in r.vnames do if v.name == vn[0] {
		delete(v.name)
		v.name = strings.clone(vn[1])
		break
	}
	// a temperature is a voltage to the simulator
	for &v in p.vecs do for vu in r.vunits do if strings.equal_fold(v.name, vu[0]) {
		set_str(&v.unit, vu[1])
		break
	}
}

// While a run of one simulator process goes (the GUI's: raw_background): every RUN_LIVE_EVERY,
// the plots it has written so far go into r.plots, read as they grow (raw.odin plot_grow: the
// vectors the waveform viewer asks for). appeared: plots are new; changed: they have more points.
// A .step or .fra run, one with a .dc of two sources (its curves are not told apart before), and
// a raw file in ASCII, show nothing until they are done.
run_live :: proc(r: ^Run) -> (appeared, changed: bool) {
	if r.state != .Running || len(r.steps) != 1 || r.fra.on || !raw_background do return
	for o in r.dc_outers do if len(o.name) > 0 do return
	if time.tick_since(r.live_at) < RUN_LIVE_EVERY do return
	r.live_at = time.tick_now()
	st := &r.steps[0]
	if !st.running && !r.watched do return
	for f in run_raw_files(r, st) {
		known := make([dynamic]^Plot, context.temp_allocator)
		for &p in r.plots do if p.file == f do append(&known, &p)
		plots, err := raw_read(f)
		for &p, i in plots {
			if i < len(known) {
				// a plot followed by another: its points end where the next begins
				if lv := known[i].live; lv != nil && i + 1 < len(plots) do lv.last = p.npoints
				plot_free(&p)
				continue
			}
			if len(err) > 0 || !p.src.binary || len(p.vecs) == 0 {
				plot_free(&p)
				continue
			}
			plot_live_start(&p)
			if i + 1 < len(plots) do p.live.last = p.npoints
			run_plot_names(r, &p)
			append(&r.plots, p)
			appeared = true
		}
		delete(plots)
	}
	for &p in r.plots do if plot_grow(&p, RUN_LIVE_BUDGET) do changed = true
	return
}

@(private = "file")
RUN_LIVE_EVERY :: 400 * time.Millisecond
// the bytes of a raw file read at most each time (a few ms): a big file is caught up over a few
RUN_LIVE_BUDGET :: i64(24 << 20)

// What to do when a transient's operating point failed (Xyce: "DC Operating Point Failed";
// ngspice: "Finding the operating point for transient simulation failed"; VACASK: "Homotopy
// failed", in a netlist with a transient analysis): UIC starts it from the
// initial conditions without one (TI's LMR50410 runs then, on each). "" when the .tran has UIC
// already, or the log says nothing of the kind.
op_failed_hint :: proc(log, net: string) -> string {
	spice := strings.contains(log, "DC Operating Point Failed") ||
		strings.contains(log, "operating point for transient simulation failed")
	// VACASK (coreop.h): its netlist's analysis lines, "analysis tran1 tran … icmode=\"uic\""
	vacask := (strings.contains(log, "Homotopy failed, ") || strings.contains(log, "Initial OP analysis failed")) &&
		strings.contains(net, " tran step=")
	if !spice && !vacask do return ""
	if tran_uic(net) || strings.contains(net, "icmode=\"uic\"") do return ""
	return "The operating point could not be found: add uic to the .tran (\".tran 500u uic\") to start from the " +
		"initial conditions without one."
}

// Lines of a simulator log that look like errors (or its last lines).
log_errors :: proc(text: string) -> string {
	lines := split_lines(text)
	out := make([dynamic]string, context.temp_allocator)
	for l, i in lines {
		// Xyce: "Netlist error in file", the path, "at or near line 37", the message (each on a
		// line of its own, indented): "Netlist error, line 37: Invalid DC value …" (warnings left out)
		if strings.has_prefix(l, "Netlist error in file") || strings.has_prefix(l, "Netlist warning in file") {
			at, msg := "", ""
			if x := strings.index(l, "at or near line"); x >= 0 do at = strings.trim_space(l[x + len("at or near "):])
			for k := i + 1; k < len(lines) && k <= i + 5 && strings.has_prefix(lines[k], " "); k += 1 {
				t := strings.trim_space(lines[k])
				if strings.has_prefix(t, "at or near line") do at = t[len("at or near "):]
				else if !(strings.contains(t, "/") && !strings.contains(t, " ")) {
					// not the file's path
					msg = tcat(msg, " " if len(msg) > 0 else "", t)
				}
			}
			if strings.has_prefix(l, "Netlist warning") do continue
			append(&out, fmt.tprintf("Netlist error, %s: %s", at, msg) if len(at) > 0 else tcat("Netlist error: ", msg))
			if len(out) >= 12 do break
			continue
		}
		// ngspice: "Error in netlist line no. 66, new internal line no. 46:" and the reason on
		// the next line; "Error on line 4 or its substitute:", the line and the reason
		if strings.has_prefix(l, "Error in netlist line no.") || strings.has_prefix(l, "Error on line ") {
			what := make([dynamic]string, context.temp_allocator)
			for k := i + 1; k < len(lines) && k <= i + 4 && len(what) < 2; k += 1 {
				t := strings.trim_space(lines[k])
				if len(t) == 0 do continue
				if strings.has_prefix(t, "Error in netlist") || strings.has_prefix(t, "Error on line") ||
						strings.has_prefix(t, "Simulation interrupted") {
					break
				}
				append(&what, t)
			}
			head := strings.trim_space(l)
			if c := strings.index(head, ", new internal"); c > 0 do head = head[:c] // "Error in netlist line no. 77"
			head = strings.trim_suffix(head, ":")
			dup := false
			// its second message: "Cannot compute substitute"
			for x in out do if strings.has_prefix(x, head) do dup = true
			if !dup do append(&out, tcat(head, ": ", strings.join(what[:], " | ", context.temp_allocator)))
			if len(out) >= 12 do break
			continue
		}
		// Vspice's Lua plugin failing (ngspice labels all its messages "OSDI(debug)"), once
		if strings.contains(l, ": Lua block: ") {
			t := strings.trim_space(l)
			dup := false
			for x in out do if x == t do dup = true
			if !dup do append(&out, t)
			continue
		}
		low := lower(l)
		if strings.contains(low, "error") || strings.contains(low, "fatal") || strings.contains(low, "not found") ||
				strings.contains(low, "failed") || strings.contains(low, "unknown") ||
				strings.contains(low, "singular") || strings.contains(low, "too small") ||
				strings.contains(low, "division by zero") {
			append(&out, strings.trim_space(l))
		}
		if len(out) >= 12 do break
	}
	if len(out) == 0 {
		start := max(0, len(lines) - 10)
		for l in lines[start:] do if !is_blank(l) do append(&out, l)
	}
	return strings.join(out[:], "\n", context.temp_allocator)
}
