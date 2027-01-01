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

import "base:intrinsics"
import "core:c/libc"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import rl "vendor:raylib"

_ :: libc // Windows calls none of it (src/crt.odin)

// The waveform viewer in a process of its own (vspice --waves): a crash there, or a raw file it
// cannot cope with, leaves the schematic running. It opens results files by itself (Vspice
// --waves out.raw data.csv), or shows a schematic's waveforms, started by it (--link): the
// schematic sends it what it needs on its stdin, the viewer answers on its stdout.
//
// A message is a line "name length" and then that many bytes:
//   schematic → viewer
//     open     {:id :path :sim :sch :waves :results}: the schematic (EDN), its traces, and
//              whether its last run's results are there to load (run_load, as Simulate › Load
//              last results reads them)
//     results  the same map, after a run: the results to load
//     running  the same map: a run has started (the viewer follows its raw file, run_watch)
//     failed   why a run failed
//     trace, pane, fft   an expression probed in the schematic
//     action   a test hook's action, run inside the viewer
//     theme    the theme picked in the schematic's window or another viewer's
//     dock     docked from the schematic's window: the viewer answers with its own dock
//     close    the window is no longer wanted (the tab closed, Vspice quits); a viewer
//              whose stdin ends without it (the schematic's process died) stays open
//   viewer → schematic
//     setup    the viewer's waveforms (doc_waves_save): their traces and panes are kept in the
//              schematic's file, and all of it is shown when they are docked
//     theme    the theme picked in the viewer's window
//     dock     the window was closed: the waveforms go back into the schematic's window, with the
//              results files opened here ({:files …}, wave_files_state)
//     acted    a test hook's action has been run (the schematic's screenshot waits for it)

// Messages read from a pipe, as they come.
Link_Reader :: struct {
	buf: [dynamic]u8,
	eof: bool,
}

// Reads what the pipe has (never waits). False when it has closed (the other process ended).
link_read :: proc(lr: ^Link_Reader, f: ^os.File) -> bool {
	if lr.eof do return false
	for {
		has, err := os.pipe_has_data(f)
		if err != nil {
			lr.eof = true
			return false
		}
		if !has do return true
		if !link_read_wait(lr, f) do return false
	}
}

// Waits for what the pipe sends next, then reads it. False when it has closed.
link_read_wait :: proc(lr: ^Link_Reader, f: ^os.File) -> bool {
	if lr.eof do return false
	tmp: [64 * 1024]u8
	n, err := os.read(f, tmp[:])
	if n <= 0 || err != nil {
		lr.eof = true
		return false
	}
	append(&lr.buf, ..tmp[:n])
	return true
}

// The next whole message read (strings in the temp allocator).
link_next :: proc(lr: ^Link_Reader) -> (name, payload: string, ok: bool) {
	nl := -1
	for b, i in lr.buf do if b == '\n' {nl = i; break}
	if nl < 0 do return
	head := string(lr.buf[:nl])
	sp := strings.last_index_byte(head, ' ')
	if sp < 0 {
		remove_range(&lr.buf, 0, nl + 1) // not a message: dropped
		return
	}
	n, nok := strconv.parse_int(head[sp + 1:])
	if !nok || n < 0 {
		remove_range(&lr.buf, 0, nl + 1)
		return
	}
	if len(lr.buf) < nl + 1 + n do return
	name = strings.clone(head[:sp], context.temp_allocator)
	payload = strings.clone(string(lr.buf[nl + 1:nl + 1 + n]), context.temp_allocator)
	remove_range(&lr.buf, 0, nl + 1 + n)
	return name, payload, true
}

// The next whole line read, without its end (in the temp allocator): a pipe of lines (the MCP
// server's stdin, mcp.odin).
link_next_line :: proc(lr: ^Link_Reader) -> (line: string, ok: bool) {
	nl := -1
	for b, i in lr.buf do if b == '\n' {nl = i; break}
	if nl < 0 do return
	line = strings.clone(strings.trim_right(string(lr.buf[:nl]), "\r"), context.temp_allocator)
	remove_range(&lr.buf, 0, nl + 1)
	return line, true
}

// Writes messages to a pipe from a thread of its own: a message is queued and the caller goes on.
// A pipe holds a few KB (4 KB on Windows by default): a write of more blocks till the other
// process reads, and a busy viewer (a big raw file being read) would freeze the schematic's
// window. Closing writes what is queued, then closes the pipe.
Link_Writer :: struct {
	f:       ^os.File,
	mutex:   sync.Mutex,
	cond:    sync.Cond,
	queue:   [dynamic]u8, // waiting to be written
	closing: bool,
	broken:  bool, // a write failed: the other process has gone
	thread:  ^thread.Thread,
}

link_writer_start :: proc(f: ^os.File) -> ^Link_Writer {
	w := new(Link_Writer, runtime.heap_allocator())
	w.f = f
	w.queue = make([dynamic]u8, runtime.heap_allocator())
	w.thread = thread.create_and_start_with_data(w, link_writer_run)
	return w
}

@(private = "file")
link_writer_run :: proc(data: rawptr) {
	w := (^Link_Writer)(data)
	out := make([dynamic]u8, runtime.heap_allocator())
	defer delete(out)
	for {
		sync.mutex_lock(&w.mutex)
		for len(w.queue) == 0 && !w.closing do sync.cond_wait(&w.cond, &w.mutex)
		out, w.queue = w.queue, out
		last := w.closing
		sync.mutex_unlock(&w.mutex)
		if len(out) > 0 {
			_, err := os.write(w.f, out[:])
			clear(&out)
			if err != nil {
				sync.mutex_lock(&w.mutex)
				w.broken = true
				sync.mutex_unlock(&w.mutex)
				break
			}
		}
		if last {
			sync.mutex_lock(&w.mutex)
			done := len(w.queue) == 0
			sync.mutex_unlock(&w.mutex)
			if done do break
		}
	}
	os.close(w.f)
}

// Queues a message. False when the other process has gone.
link_send :: proc(w: ^Link_Writer, name, payload: string) -> bool {
	if w == nil do return false
	head := fmt.tprintf("%s %d\n", name, len(payload))
	sync.mutex_lock(&w.mutex)
	defer sync.mutex_unlock(&w.mutex)
	if w.broken || w.closing do return false
	append(&w.queue, head)
	append(&w.queue, payload)
	sync.cond_signal(&w.cond)
	return true
}

// What is queued written, the pipe closed (wait: till then; else in the background, ended by
// link_writer_free).
link_writer_close :: proc(w: ^Link_Writer, wait := false) {
	if w == nil do return
	sync.mutex_lock(&w.mutex)
	w.closing = true
	sync.cond_signal(&w.cond)
	sync.mutex_unlock(&w.mutex)
	if wait do thread.join(w.thread)
}

// Closed and freed: once the other process has ended (a write to it fails, so this never waits
// long).
link_writer_free :: proc(w: ^Link_Writer) {
	if w == nil do return
	link_writer_close(w, true)
	thread.destroy(w.thread)
	delete(w.queue)
	free(w, runtime.heap_allocator())
}

// ---------------------------------------------------------------------------
// The schematic's side

// A schematic's waveforms in a viewer process.
Wave_Link :: struct {
	doc_id:  int,
	proc_:   os.Process,
	to:      ^Link_Writer, // the viewer's stdin
	from:    ^os.File, // its stdout
	rd:      Link_Reader,
	closing: bool, // ended on purpose (docked, the tab closed): its end is no crash
	acting:  int, // test hook actions sent and not yet run
	shown:   bool, // its window is on the screen: the schematic's window drops its waveforms then
	asked:   f64, // when the waveforms were popped out (the log says how long it took)
}

wave_links: [dynamic]^Wave_Link

// Viewers of results files (File › Open results): not linked, only waited for when they end.
@(private = "file")
viewers_free: [dynamic]os.Process

wave_link_of :: proc(doc_id: int) -> ^Wave_Link {
	for l in wave_links do if l.doc_id == doc_id do return l
	return nil
}

// Whether d's waveforms are in a viewer process.
waves_popped_out :: proc(d: ^Doc) -> bool {return d != nil && wave_link_of(d.id) != nil}

// Whether d's waveforms are in their own window, and it is on the screen (till then they stay
// in the schematic's window: no empty space while it starts).
waves_window_up :: proc(d: ^Doc) -> bool {
	if d == nil do return false
	l := wave_link_of(d.id)
	return l != nil && l.shown
}

// Starts vspice --waves with these arguments. linked: its stdin and stdout are pipes to this
// process (to, from). The test hooks go with it: its screenshot beside this one's (-waves.png).
@(private = "file")
viewer_start :: proc(args: []string, linked: bool) -> (p: os.Process, to, from: ^os.File, err: string) {
	exe, eerr := os.get_executable_path(context.temp_allocator)
	if eerr != nil do return {}, nil, nil, "cannot find Vspice's own program to start the waveform window"
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, exe, "--waves")
	if linked do append(&cmd, "--link")
	append(&cmd, ..args)
	env := make([dynamic]string, context.temp_allocator)
	all, _ := os.environ(context.temp_allocator)
	for e in all {
		if strings.has_prefix(e, "VSPICE_ACTIONS=") do continue
		if strings.has_prefix(e, "VSPICE_SCREENSHOT=") {
			shot := e[len("VSPICE_SCREENSHOT="):]
			append(&env, tcat("VSPICE_SCREENSHOT=", strings.trim_suffix(shot, ".png"), "-waves.png"))
			continue
		}
		append(&env, e)
	}
	child_in, child_out: ^os.File
	if linked {
		r1, w1, e1 := os.pipe()
		if e1 != nil do return {}, nil, nil, "cannot make a pipe to the waveform window"
		r2, w2, e2 := os.pipe()
		if e2 != nil {
			os.close(r1); os.close(w1)
			return {}, nil, nil, "cannot make a pipe to the waveform window"
		}
		child_in, to, from, child_out = r1, w1, r2, w2
	}
	// a viewer that has gone must not end this process when it writes to it (SIGPIPE)
	when ODIN_OS != .Windows do libc.signal(13, transmute(proc "c" (i32))(libc.SIG_IGN))
	perr: os.Error
	p, perr = os.process_start(
		{command = cmd[:], env = env[:], stdin = child_in, stdout = child_out, stderr = os.stderr},
	)
	// the child's ends are its own now
	if child_in != nil do os.close(child_in)
	if child_out != nil do os.close(child_out)
	if perr != nil {
		if to != nil do os.close(to)
		if from != nil do os.close(from)
		return {}, nil, nil, fmt.tprintf("cannot start the waveform window (%v)", perr)
	}
	log.infof("waveform viewer started (pid %d): %s", p.pid, strings.join(cmd[1:], " ", context.temp_allocator))
	return
}

// Opens results files in a viewer of their own (not linked to a schematic).
viewer_open_files :: proc(paths: []string) -> bool {
	p, _, _, err := viewer_start(paths, false)
	if len(err) > 0 {
		message("Open results", err)
		return false
	}
	append(&viewers_free, p)
	status(tcat("opening ", strings.join(paths, ", ", context.temp_allocator), " in the waveform viewer"))
	return true
}

// What the viewer needs of a schematic: the schematic, its traces, and whether there are results.
@(private = "file")
link_doc_map :: proc(d: ^Doc, results: bool) -> string {
	sim := doc_sim(d)
	return fmt.tprintf(
		"{{:id %d :path %s :sim %s :sch %s :waves %s :results %v :live %v}}", d.id, edn_quoted(d.path),
		edn_quoted(sim.id if sim != nil else ""), edn_quoted(sch_to_edn(&d.sch)),
		edn_quoted(doc_waves_save(d, handover = true)), results, d.run.live_shown,
	)
}

// Moves d's waveforms into a viewer process, its window hidden till it has them. False (said)
// when it cannot be started.
wave_link_open :: proc(d: ^Doc) -> bool {
	if wave_link_of(d.id) != nil do return true
	asked := rl.GetTime()
	p, to, from, err := viewer_start({}, true)
	if len(err) > 0 {
		message("Waveform window", err)
		return false
	}
	l := new(Wave_Link)
	l.doc_id, l.proc_, l.to, l.from = d.id, p, link_writer_start(to), from
	l.asked = asked
	append(&wave_links, l)
	// where its window goes: beside this one (the viewer places it before it shows)
	g := window_geometry(main_window())
	// (a run stopped or failed part-way: what it had written is there to load too)
	m := link_doc_map(d, d.run.state == .Done || (d.run.state == .Failed && len(d.run.plots) > 0))
	link_send(l.to, "open", fmt.tprintf(
		"%s%s :beside [%d %d %d %d]}}", m[:len(m) - 1], wave_files_state(d.files[:], doc_waves(d)), g[0], g[1], g[2],
		g[3],
	))
	if d.run.state != .Done do wave_link_run(d) // it goes, was stopped or failed: said there too
	return true
}

// Ends d's viewer (the tab closed, Vspice quits).
wave_link_close :: proc(l: ^Wave_Link) {
	l.closing = true
	link_send(l.to, "close", "")
	link_writer_close(l.to) // (freed once the viewer has ended: wave_link_free)
}

// A viewer that has ended: its pipes and its memory.
@(private = "file")
wave_link_free :: proc(l: ^Wave_Link) {
	link_writer_free(l.to)
	if l.from != nil do os.close(l.from)
	delete(l.rd.buf)
	free(l)
}

// The test hooks: actions sent to a viewer that it has not run yet (the screenshot waits).
wave_links_acting :: proc() -> bool {
	for l in wave_links do if l.acting > 0 do return true
	return false
}

// Every viewer told to end, waited for (a moment; the test hooks: until it has taken its screenshot).
wave_links_shutdown :: proc() {
	// the test hooks: a viewer ends by itself once it has taken its screenshot
	if len(os.get_env("VSPICE_SCREENSHOT", context.temp_allocator)) > 0 {
		for l in wave_links do _, _ = os.process_wait(l.proc_, 60 * 1e9)
	}
	for l in wave_links do wave_link_close(l)
	for l in wave_links {
		_, err := os.process_wait(l.proc_, 2 * 1e9)
		if err != nil do _ = os.process_kill(l.proc_)
		wave_link_free(l)
	}
	clear(&wave_links)
}

// A run of d has started, ended or failed: its viewer is told.
wave_link_run :: proc(d: ^Doc) {
	l := wave_link_of(d.id)
	if l == nil do return
	switch d.run.state {
	case .Running: link_send(l.to, "running", link_doc_map(d, false))
	case .Done: link_send(l.to, "results", link_doc_map(d, true))
	case .Failed: link_send(l.to, "failed", d.run.message)
	case .Idle:
	}
}

// The theme picked: every viewer is told (not `from`, where it was picked).
wave_links_theme :: proc(name: string, from: ^Wave_Link = nil) {
	for l in wave_links do if l != from do link_send(l.to, "theme", name)
}

// The theme picked in a viewer's window: its schematic is told, which tells the other viewers.
viewer_theme_picked :: proc(name: string) {
	if viewer.linked do link_send(viewer_out(), "theme", name)
}

// A trace probed in the schematic (new_pane: in a pane of its own): into the waveform viewer,
// and into its window too when it has one. Of a block: into its circuit's.
doc_add_trace :: proc(d: ^Doc, expr: string, new_pane: bool) {
	circuit := doc_circuit(d)
	circuit.file = 0 // (a results file was shown)
	wave_add_trace(&circuit.wave, expr, new_pane)
	if l := wave_link_of(circuit.id); l != nil do link_send(l.to, "pane" if new_pane else "trace", expr)
}

// Whether a viewer has written (idle_poller, while asleep): its message is seen within
// IDLE_POLL, not at the next frame (docked: the waveforms back at once).
@(private = "file")
wave_links_written :: proc() -> bool {
	for l in wave_links do if l.from != nil {
		has, err := os.pipe_has_data(l.from)
		if has || err != nil do return true
	}
	return false
}

// Once a frame: what the viewers said, and which have ended.
wave_links_poll :: proc() {
	defer idle_poller = wave_links_written if len(wave_links) > 0 else nil
	for i := 0; i < len(viewers_free); {
		if _, err := os.process_wait(viewers_free[i], 0); err == .Timeout {
			i += 1
		} else do unordered_remove(&viewers_free, i)
	}
	for i := 0; i < len(wave_links); {
		l := wave_links[i]
		di := doc_index(l.doc_id)
		link_read(&l.rd, l.from)
		for {
			name, payload, ok := link_next(&l.rd)
			if !ok do break
			switch name {
			case "setup":
				if di >= 0 {
					d := app.docs[di]
					doc_waves_load(d, payload)
					wave_mark_dirty(&d.wave)
				}
			case "theme":
				theme_set(payload)
				wave_links_theme(payload, l)
			case "dock":
				if di >= 0 {
					app.docs[di].waves_docked = true
					wave_files_dock(app.docs[di], payload)
				}
				// the waveforms back in this window now, not once its process has ended
				l.closing = true
				l.shown = false
				app.show_waves = true
				idle_redraw_at(0)
				log.info("waveforms back in the schematic's window")
			case "shown":
				l.shown = true // the schematic's window drops its waveforms now
				log.infof("waveform window shown, %.0f ms after it was asked for", (rl.GetTime() - l.asked) * 1000)
			case "acted":
				l.acting = max(0, l.acting - 1)
			}
		}
		st, err := os.process_wait(l.proc_, 0)
		if err == .Timeout && di >= 0 {
			// whether it has ended: twice a second (its messages wake this loop: idle_poller)
			idle_redraw_at(rl.GetTime() + 0.5)
			i += 1
			continue
		}
		if err == .Timeout {
			// its schematic has gone (the tab closed)
			wave_link_close(l)
			i += 1
			continue
		}
		// it has ended
		if !l.closing && di >= 0 {
			why := fmt.tprintf("exit code %d", st.exit_code) if st.success else
				fmt.tprintf("it crashed: signal or exception %d", st.exit_code)
			log.errorf("the waveform viewer of %s stopped (%s)", doc_title(app.docs[di]), why)
			// not drawn in this process straight away: what crashed the viewer could crash it too
			app.show_waves = false
			app.docs[di].waves_docked = true
			message("Waveform window", fmt.tprintf(
				"The waveform window of %s stopped (%s). The schematic is not affected, and the traces are kept: " +
				"View › Waveforms shows them in this window; Pop out above the plots opens the window again.",
				doc_title(app.docs[di]), why,
			))
		} else {
			log.infof("waveform viewer (pid %d) ended", l.proc_.pid)
		}
		wave_link_free(l)
		ordered_remove(&wave_links, i)
	}
}

// A run of d has something to show: its waveforms are shown (:show-waves), in their own window
// with :waves-window :own-window, unless they were docked by hand.
waves_show_run :: proc(d: ^Doc) {
	d.file = 0 // (not a results file's)
	if viewer.on || S.show_waves == .Never do return
	app.show_waves = true
	if S.waves_window != .Own_Window || d.waves_docked || len(d.run.plots) == 0 || waves_popped_out(d) do return
	if wave_link_open(d) {
		wave_link_of(d.id).shown = true // not in the schematic's window for the moment it takes to start
	} else do d.waves_docked = true // (said once, not after every run)
}

// The waveforms of d: into a window of their own (a viewer process), or back into the main window.
toggle_popout :: proc(d: ^Doc) {
	if l := wave_link_of(d.id); l != nil {
		link_send(l.to, "dock", "") // (its answer puts them back: wave_links_poll)
		app.show_waves = true
		d.waves_docked = true
		return
	}
	if wave_link_open(d) {
		status(
			"waveforms in their own window (a process of its own: a crash there leaves the schematic alone); close " +
			"it to put them back",
		)
	}
}

// ---------------------------------------------------------------------------
// The viewer's side (vspice --waves)

Viewer :: struct {
	on:         bool, // this process is a waveform viewer
	linked:     bool, // started by a schematic (--link): its messages on stdin
	rd:         Link_Reader,
	id:         int, // the schematic's id (its run folder, when it is untitled)
	sent_setup: string, // the setup last sent
	setup_at:   f64,
	waiting:    bool, // a run of the schematic is going: its results will come
	opened:     bool, // the schematic's open message came
	beside:     [4]i32, // the schematic's window (x y w h, --beside=): the viewer opens beside it
	shown:      bool, // its window is on the screen (it starts hidden: viewer_show_when_ready)
	out:        ^Link_Writer, // its stdout, to the schematic (viewer_out)
}

// The viewer's messages to its schematic: queued, written by a thread (link_writer_start).
viewer_out :: proc() -> ^Link_Writer {
	if viewer.out == nil do viewer.out = link_writer_start(os.stdout)
	return viewer.out
}

// When the viewer quits: what it has queued (its traces, dock) written before it goes.
viewer_out_flush :: proc() {
	link_writer_free(viewer.out)
	viewer.out = nil
}

// After a frame: the viewer's window shown once it has something to show (a linked one: the
// schematic's waveforms, placed beside it), and the schematic told (it drops its waveforms then).
viewer_show_when_ready :: proc() {
	if viewer.shown || (viewer.linked && !viewer.opened) do return
	viewer.shown = true
	rl.ClearWindowState({.WINDOW_HIDDEN})
	if viewer.linked do link_send(viewer_out(), "shown", "")
}

viewer: Viewer

// The schematic's messages, and the traces sent back when they change.
viewer_poll :: proc() {
	if !viewer.linked do return
	if !link_read(&viewer.rd, os.stdin) {
		// the schematic's end of the pipe has closed: after its close message the window closes;
		// without one its process has ended (crashed): the waveforms stay, as a viewer of their own
		for {
			name, payload, ok := link_next(&viewer.rd)
			if !ok do break
			viewer_message(name, payload)
		}
		viewer.linked = false
		viewer.waiting = false
		idle_poller = nil
		// it ended before it sent its waveforms: nothing to keep open
		if !viewer.opened {
			app.quit = true
			return
		}
		if !app.quit {
			log.warn("waveform viewer: the schematic's process has ended; the waveforms stay open")
			status("the schematic's window has gone: these waveforms stay open (File › Open results… for others)", true)
		}
		return
	}
	// the schematic's messages wake this loop (idle_poller); a frame now and then besides, for
	// the traces to send it
	idle_poller = viewer_stdin_written
	idle_redraw_at(rl.GetTime() + 0.5)
	for {
		name, payload, ok := link_next(&viewer.rd)
		if !ok do break
		viewer_message(name, payload)
	}
	// the traces: to the schematic, which saves them in its file
	now := rl.GetTime()
	if viewer.opened && now - viewer.setup_at > 0.25 {
		viewer.setup_at = now
		if d := viewer_doc(); d != nil {
			s := doc_waves_save(d, handover = true)
			if s != viewer.sent_setup {
				set_str(&viewer.sent_setup, s)
				link_send(viewer_out(), "setup", s)
			}
		}
	}
}

// Whether the schematic has written (idle_poller, while asleep).
@(private = "file")
viewer_stdin_written :: proc() -> bool {
	has, err := os.pipe_has_data(os.stdin)
	return has || err != nil
}

// The tab of the linked schematic's waveforms: the first (others are results files opened there).
@(private = "file")
viewer_doc :: proc() -> ^Doc {return app.docs[0] if len(app.docs) > 0 else nil}

// A results file, no schematic to probe (a tab of the viewer, or docked with a schematic's
// waveforms): its signals are picked from a list.
viewer_results_doc :: proc(d: ^Doc) -> bool {
	return d.results_of != 0 || viewer.on && !(viewer.linked && d == viewer_doc())
}

@(private = "file")
viewer_message :: proc(name, payload: string) {
	d := viewer_doc()
	if d == nil do return
	switch name {
	case "open", "results", "running":
		v, err := edn_parse(payload, context.temp_allocator)
		if len(err) > 0 || v.kind != .Map {
			log.warnf("waveform viewer: a message it cannot read (%s)", err)
			return
		}
		sch, serr := sch_from_edn(edn_str(v, "sch"))
		if len(serr) > 0 {
			status(tcat("the schematic could not be read: ", serr), true)
			return
		}
		sch_free(&d.sch)
		d.sch = sch
		set_str(&d.path, edn_str(v, "path"))
		// its parts of symbols it carries (an imported model's): known here too, as when it is opened
		register_embedded_symbols(&d.sch, d.path)
		set_str(&d.sim_override, edn_str(v, "sim"))
		viewer.id = int(edn_num(edn_get(v, "id") or_else Edn{}))
		if name == "open" {
			// beside the schematic's window (still hidden: it shows once drawn)
			if b, has := edn_get(v, "beside"); has && edn_is_coll(b) && len(b.items) == 4 && !viewer.shown {
				for i in 0 ..< 4 do viewer.beside[i] = i32(edn_num(b.items[i]))
				window_place(
					main_window(), "wave-window", i32(1100 * default_ui_scale()), i32(700 * default_ui_scale()),
					viewer.beside,
				)
			}
			// the results first: showing new ones fits the axes, and can clear the traces
			if edn_bool(v, "results") do viewer_load_run(d)
			doc_waves_load(d, edn_str(v, "waves"))
			set_str(&viewer.sent_setup, doc_waves_save(d, handover = true))
			shown := wave_files_load(d, v, proc(_: ^Doc, path: string) -> ^Doc {
				return doc() if viewer_open_file(path) else nil
			})
			app.cur = 0
			for x, i in app.docs do if x == shown do app.cur = i
			viewer.opened = true
			return
		}
		viewer.waiting = name == "running"
		if name == "running" {
			// its results drawn as the simulator writes them, as in the schematic's window
			sim := doc_sim(d)
			if sim != nil && run_watch(&d.run, &d.sch, {d.path, viewer.id, schematic_open_in_tab}, sim) {
				status(tcat("running ", sim.name, " …"))
				// (popped out while it runs: its results so far are shown already)
				d.run.live_shown = edn_bool(v, "live")
			}
			if d.run.state == .Failed do log.warnf("waveform window: the run cannot be followed: %s", d.run.message)
		} else if edn_bool(v, "results") do viewer_load_run(d)
	case "failed":
		viewer.waiting = false
		run_stop(&d.run) // (what was written so far stays shown)
		if payload == "stopped" do status("simulation stopped") // (run_stop's message: stopped by hand)
		else do status(tcat("the run failed: ", one_line(payload)), true)
	case "trace": wave_add_trace(&d.wave, payload, false)
	case "pane": wave_add_trace(&d.wave, payload, true)
	case "fft": wave_add_fft(&d.wave, payload)
	case "theme": theme_set(payload)
	case "action":
		// the test hook of a crash (in-waves:crash): the schematic's process must outlive it
		if payload == "crash" {
			log.warn("test hook: crashing the waveform viewer")
			// no core:c/libc call on Windows (src/crt.odin): an illegal instruction there
			when ODIN_OS == .Windows do intrinsics.trap()
			else do libc.raise(libc.SIGSEGV)
		}
		test_action(payload)
		link_send(viewer_out(), "acted", "")
	case "dock": viewer_dock()
	case "close": app.quit = true
	}
}

// The results of the linked schematic's last run, from its run folder.
@(private = "file")
viewer_load_run :: proc(d: ^Doc) {
	sim := doc_sim(d)
	if sim == nil do return
	live := d.run.live_shown // drawn while it ran: the traces and zoom stay
	stale := run_load(&d.run, &d.sch, {d.path, viewer.id, schematic_open_in_tab}, sim)
	d.run.live_shown = live
	if d.run.state != .Done {
		status(one_line(d.run.message), true)
		return
	}
	// (run_load says the results were loaded, not run: here they are the run's that just ended)
	set_str(&d.run.message, fmt.tprintf(
		"%s: %d plot%s", d.run.sim_name, len(d.run.plots), "" if len(d.run.plots) == 1 else "s",
	))
	run_results(d)
	log.debugf("waveform window: %s", d.run.message)
	if len(stale) > 0 do status("these results are of a circuit that has been changed since", true)
}

// The viewer of a schematic closed: its traces sent, the waveforms back into its window, and the
// results files opened here with them.
viewer_dock :: proc() {
	if d := viewer_doc(); d != nil && viewer.opened {
		link_send(viewer_out(), "setup", doc_waves_save(d, handover = true))
	}
	link_send(viewer_out(), "dock", tcat("{", wave_files_state(app.docs[min(1, len(app.docs)):], doc()), "}"))
	log.info("waveform window docked")
	request_quit()
	// gone from the screen now, as the schematic's window takes the waveforms back (not once
	// this process has wound down); not when quitting asks first (a tab with changes)
	if app.dlg.kind != .Confirm_Close do rl.SetWindowState({.WINDOW_HIDDEN})
}

// A results file opened in the viewer: a tab of its own (one already open is read again).
viewer_open_file :: proc(path: string) -> bool {
	p := abs_path(path)
	d: ^Doc
	for x, i in app.docs do if x.path == p {
		d = x
		app.cur = i
	}
	if d == nil {
		// the empty tab the viewer starts with
		if cd := doc(); cd != nil && len(cd.path) == 0 && len(cd.run.plots) == 0 &&
				!(viewer.linked && cd == viewer_doc()) {
			d = cd
		} else do d = doc_new()
	}
	err := results_doc_read(d, p)
	if len(err) > 0 {
		message("Cannot open", err)
		return false
	}
	pref_put("last-dir", dir_name(p))
	log.infof("opened %s: %s", p, d.run.message)
	status(tcat(d.run.message, " (", p, ")"))
	return true
}

// File › Reload: the tab's file read again (written again by a simulator, a table edited).
viewer_reload :: proc() {
	d := doc()
	if d == nil do return
	if viewer.linked && d == viewer_doc() {
		viewer_load_run(d)
		return
	}
	if len(d.path) > 0 do viewer_open_file(d.path)
}

// The window's title: the schematic's, or the results file's.
viewer_title :: proc() -> string {
	d := doc()
	if d == nil || len(d.path) == 0 do return "Vspice waves"
	return tcat("Vspice waves – ", base_name(d.path))
}

// The viewer's window: the waveforms, all of it. Results files dropped on it are opened.
draw_viewer :: proc(r: Rect) {
	@(static) title: string
	if t := viewer_title(); t != title {
		delete(title)
		title = strings.clone(t)
		rl.SetWindowTitle(cstr(title))
	}
	if rl.IsFileDropped() {
		files := rl.LoadDroppedFiles()
		for i in 0 ..< int(files.count) do viewer_open_file(string(files.paths[i]))
		rl.UnloadDroppedFiles(files)
	}
	// Esc leaves full screen (as F11)
	if rl.IsWindowState({.BORDERLESS_WINDOWED_MODE}) && key_pressed(.ESCAPE) && !ui.modal && ui.popup_id == 0 &&
			!typing() {
		rl.ToggleBorderlessWindowed()
	}
	if !ui.modal do app.hover_ctx = .Waves
	app.wave_rect = r
	draw_waves(doc(), r)
}

// The actions of the viewer (its keys and menus): the waveforms', and a few of the window's.
viewer_action :: proc(name: string) -> bool {
	if strings.has_prefix(name, "wave/") || strings.has_prefix(name, "help/") do return true
	switch name {
	case "file/open", "file/open-results", "file/reload", "file/close", "file/quit", "file/next-tab", "file/prev-tab",
		"sim/run",
	     "view/fit", "view/zoom-in", "view/zoom-out", "view/full-screen", "view/appearance":
		return true
	}
	return false
}
