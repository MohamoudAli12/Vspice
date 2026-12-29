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

import "core:bytes"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:slice"
import os "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// SPICE raw files (ngspice, Xyce, VACASK): binary or ASCII, real or complex, several
// plots one after the other.
//
// A run's raw files are read in two steps. When the run finishes, only their headers: the plots,
// their vectors' names and units (Vec.pending). A vector's values when they are first needed (a
// trace shown, a .meas, the command line's list): plot_load reads all the vectors needed then in
// one pass over the file, after checking that the computer has the memory for them. A run that
// saved every node of a big circuit can write tens of GB, more than the memory; only what is
// used is read.
//
// The GUI reads a plot's values in the background when they span more than raw_quick bytes of
// the file (raw_background): plot_load puts them in a queue and returns false (the plot's
// load_err is RAW_LOADING); raw_poll, once a frame, starts the reading of the queue in a thread
// and says when it is done; raw_progress says how far it is. The command line reads them
// straight away.

Vec :: struct {
	name:    string,
	unit:    string, // "V", "A", "s", "Hz", ""
	re:      []f64,
	im:      []f64, // nil for real plots
	pending: bool, // its values are still in the raw file (Plot.src): plot_load reads them
	refused: bool, // plot_load did not read them (not enough memory, the file gone): not tried again
	loading: bool, // being read in the background (raw_poll gives them their values)
}

Plot :: struct {
	title:    string,
	name:     string, // "Transient Analysis"
	file:     string,
	complex:  bool,
	vecs:     [dynamic]Vec,
	npoints:  int,
	src:      Raw_Src,
	load_err: string, // why plot_load last left vectors out
	// being read in the background: its vectors that are read show the first `avail` points
	// (raw_poll moves it on as the reading goes)
	partial:  bool,
	avail:    int,
	// of a file the simulator is still writing (a run that is going): read as it grows
	live:     ^Plot_Live,
	part:     int, // 1, 2 …: which curve of a .dc of two sources (plots_split_sweeps); 0: a whole analysis
}

// A plot being written (plot_grow): the vectors asked for (plot_load notes them), and their
// values so far; Vec.re of each is a slice of them.
Plot_Live :: struct {
	cols:   [dynamic]int, // their index in p.vecs
	re, im: [dynamic][dynamic]f64, // as cols (im: a complex plot's)
	rows:   int, // the points read
	last:   int, // the points the file has for it when a later plot follows it (-1: to its end)
}

// Where a plot's values lie in its raw file.
Raw_Src :: struct {
	offset: i64, // their first byte
	binary: bool,
	// the file when its headers were read: one written again since (by another run) is not read
	size:   i64,
	mtime:  time.Time,
	span:   i64, // the bytes of the values
}

// What plot_load refused, or warned of (more than half of the free memory), since the last
// raw_notes_take: the GUI shows them, the command line adds them to its warnings.
raw_notes: [dynamic]string

raw_notes_take :: proc() -> []string {
	out := make([]string, len(raw_notes), context.temp_allocator)
	for n, i in raw_notes {
		out[i] = strings.clone(n, context.temp_allocator)
		delete(n)
	}
	clear(&raw_notes)
	return out
}

plot_free :: proc(p: ^Plot) {
	if lv := p.live; lv != nil {
		// the vectors' values are its arrays
		for k in lv.cols do p.vecs[k].re, p.vecs[k].im = nil, nil
		for a in lv.re do delete(a)
		for a in lv.im do delete(a)
		delete(lv.cols); delete(lv.re); delete(lv.im)
		free(lv)
	}
	delete(p.title); delete(p.name); delete(p.file); delete(p.load_err)
	for v in p.vecs {
		delete(v.name); delete(v.unit); delete(v.re)
		if v.im != nil do delete(v.im)
	}
	delete(p.vecs)
	p^ = {}
}

// A plot the viewer lists: curves over a sweep. A single value (an operating point, the
// integrated noise) has no curve to draw, so it is not listed.
plot_listed :: proc(p: ^Plot) -> bool {
	return p.npoints > 1 && len(p.vecs) > 1
}

// The value a .step run labels its plot with: "R=2k" of "Transient Analysis [R=2k]" ("" for none).
plot_step_label :: proc(p: ^Plot) -> string {
	i := strings.index(p.name, " [")
	if i < 0 || !strings.has_suffix(p.name, "]") do return ""
	return p.name[i + 2:len(p.name) - 1]
}

// A plot's name without the value a .step run labels it with: "Transient Analysis".
plot_base_name :: proc(name: string) -> string {
	i := strings.index(name, " [")
	return name[:i] if i >= 0 else name
}

// Labels a plot with a value; one that has a label gets it in front: "[R=2k VG=1]".
plot_label :: proc(p: ^Plot, label: string) {
	had := plot_step_label(p)
	base := plot_base_name(p.name) if len(had) > 0 else p.name
	set_str(&p.name, tcat(base, " [", label, " " if len(had) > 0 else "", had, "]"))
}

plot_kind :: proc(p: ^Plot) -> string {
	n := lower(plot_base_name(p.name))
	switch {
	case strings.contains(n, "transient"): return "tran"
	case strings.contains(n, "frequency response"): return "fra"
	// "dc" first: ngspice's "DC transfer characteristic" has an "ac" in it
	case strings.contains(n, "dc"): return "dc"
	case strings.contains(n, "ac"): return "ac"
	case strings.contains(n, "operating"): return "op"
	case strings.contains(n, "noise"): return "noise"
	}
	return "other"
}

// The vector of that name (case ignored), with its values (read now if they were not yet; being
// read in the background: those read so far): nil when the plot has none, or its values could
// not be read (p.load_err says why).
vec_find :: proc(p: ^Plot, name: string) -> ^Vec {
	k := vec_index(p, name)
	if k < 0 do return nil
	if p.vecs[k].pending && !plot_load(p, {k}) && p.vecs[k].re == nil do return nil
	return &p.vecs[k]
}

// The names of a plot's signals: its vectors but the sweep (the first).
plot_signals :: proc(p: ^Plot) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for v, k in p.vecs do if k > 0 do append(&out, v.name)
	return out[:]
}

// The points whose values are read: all, or those read so far of a plot read in the background.
plot_points :: proc(p: ^Plot) -> int {return p.avail if p.partial else p.npoints}

// The index of the vector of that name (case ignored), its values read or not; -1 for none.
vec_index :: proc(p: ^Plot, name: string) -> int {
	for v, k in p.vecs do if strings.equal_fold(v.name, name) do return k
	return -1
}

// The plot's sweep (time, frequency …): its first vector's values, read if they were not yet (its
// plot_points).
plot_scale :: proc(p: ^Plot) -> []f64 {
	if len(p.vecs) == 0 do return nil
	if p.vecs[0].pending do plot_load(p, {0})
	x := p.vecs[0].re
	return x[:min(len(x), plot_points(p))]
}

plot_load_all :: proc(p: ^Plot) -> bool {
	idx := make([]int, len(p.vecs), context.temp_allocator)
	for &k, i in idx do k = i
	return plot_load(p, idx)
}

// Reads the values of these vectors of a plot (their index in p.vecs) from its raw file, all in
// one pass. Refused when they need more memory than the computer has free; read with a warning
// when they need more than half of it (both in raw_notes, the refusal in p.load_err too). True
// when every one of them has its values. In the GUI (raw_background) a big plot's are read in
// the background: false until then.
plot_load :: proc(p: ^Plot, idx: []int) -> bool {
	want := make([]bool, len(p.vecs), context.temp_allocator)
	n, short := 0, false
	for k in idx {
		if k < 0 || k >= len(p.vecs) || !p.vecs[k].pending || want[k] do continue
		if p.vecs[k].refused || p.vecs[k].loading {short = true; continue}
		want[k] = true
		n += 1
	}
	if n == 0 do return !short
	if p.live != nil {
		plot_live_want(p, want)
		return false
	}
	if raw_background && p.src.span > raw_quick {
		raw_queue(p, want)
		return false
	}
	ld := load_setup(p, want)
	if !load_begin(&ld, 0) do return false
	load_values(&ld, nil, 0, nil)
	load_end(&ld, true)
	return !short
}

// The GUI's: a plot whose values span more than raw_quick bytes is read in the background.
raw_background: bool
raw_quick := i64(32 << 20)

RAW_LOADING :: "loading …"

// Reads straight away, in the GUI too, to the end of the caller's scope: what a run needs as it
// finishes (its operating point, an FRA), a CSV of all vectors.
@(deferred_out = raw_now_end)
raw_now :: proc() -> bool {
	was := raw_background
	raw_background = false
	return was
}

@(private = "file")
raw_now_end :: proc(was: bool) {raw_background = was}

// The reading of some vectors of a plot, with what it needs of the plot (the background thread
// reads nothing else).
@(private = "file")
Raw_Load :: struct {
	p:               ^Plot,
	cols:            [dynamic]int, // the vectors' indexes in p.vecs
	re, im:          [dynamic][]f64, // their values (as cols)
	nvars, npoints:  int,
	complex, binary: bool,
	offset, span:    i64,
	rows:            int, // the points read so far (atomic: the thread counts)
	f:               ^os.File,
	r:               Raw_Reader,
}

@(private = "file")
load_setup :: proc(p: ^Plot, want: []bool) -> Raw_Load {
	ld := Raw_Load{
		p = p, nvars = len(p.vecs), npoints = p.npoints, complex = p.complex, binary = p.src.binary,
		offset = p.src.offset, span = p.src.span,
	}
	for w, k in want do if w do append(&ld.cols, k)
	return ld
}

@(private = "file")
load_names :: proc(ld: ^Raw_Load) -> string {
	b := strings.builder_make(context.temp_allocator)
	for k, i in ld.cols[:min(4, len(ld.cols))] {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, ld.p.vecs[k].name)
	}
	if len(ld.cols) > 4 do fmt.sbprintf(&b, " and %d more", len(ld.cols) - 4)
	return strings.to_string(b)
}

// The checks before reading (the memory, with `before` bytes asked for already; the file), and
// the arrays for the values and the open file. False, with the reason noted, when refused.
@(private = "file")
load_begin :: proc(ld: ^Raw_Load, before: i64) -> bool {
	p := ld.p
	what := fmt.tprintf("%s of %s", load_names(ld), base_name(p.file))
	need := i64(len(ld.cols)) * i64(p.npoints) * 8 * (2 if p.complex else 1)
	verdict, free := memory_verdict(before + need)
	err := ""
	if verdict == .Too_Much {
		err = fmt.tprintf(
			"Not loaded: %s need %s of memory, and %s is free. Save fewer vectors (.save) or fewer points.", what,
			fmt_bytes(need), fmt_bytes(max(free - before, 0)),
		)
	} else if f, oerr := os.open(p.file); oerr != nil {
		err = fmt.tprintf("Not loaded: %s – cannot read %s", what, p.file)
	} else {
		fi, _ := os.fstat(f, context.temp_allocator)
		if fi.size != p.src.size || fi.modification_time != p.src.mtime {
			os.close(f)
			err = fmt.tprintf("Not loaded: %s – the file was written again since this run (run it again)", what)
		} else {
			ld.f = f
			ld.r = rr_file(f, fi.size)
		}
	}
	if len(err) > 0 {
		load_refuse(ld, err)
		return false
	}
	if verdict == .Over_Half {
		raw_note(fmt.tprintf(
			"Loaded %s: %s of memory, more than half of the %s that was free.", what, fmt_bytes(need),
			fmt_bytes(free - before),
		))
	}
	load_arrays(ld)
	return true
}

@(private = "file")
load_arrays :: proc(ld: ^Raw_Load) {
	for _ in ld.cols {
		append(&ld.re, make([]f64, ld.npoints))
		append(&ld.im, make([]f64, ld.npoints) if ld.complex else nil)
	}
}

@(private = "file")
load_refuse :: proc(ld: ^Raw_Load, err: string, note := true) {
	for k in ld.cols {
		ld.p.vecs[k].refused = true
		ld.p.vecs[k].loading = false
	}
	set_str(&ld.p.load_err, err)
	if note do raw_note(err)
	load_end(ld, false)
}

// After the reading: the values go to the plot's vectors (read), or are dropped.
@(private = "file")
load_end :: proc(ld: ^Raw_Load, read: bool) {
	if ld.f != nil {
		rr_free(&ld.r)
		os.close(ld.f)
		ld.f = nil
	}
	for k, i in ld.cols {
		v := &ld.p.vecs[k]
		v.loading = false
		if i >= len(ld.re) do continue // refused before its arrays were made
		if read {
			v.re, v.im = ld.re[i], ld.im[i]
			v.pending = false
		} else {
			if v.pending do v.re, v.im = nil, nil // what load_show gave it
			delete(ld.re[i])
			delete(ld.im[i])
		}
	}
	ld.p.partial = false
	// others of the plot, asked for since, may still wait for their reading: they are "loading …" yet
	waiting := false
	for v in ld.p.vecs do if v.loading do waiting = true
	if read && !waiting && ld.p.load_err == RAW_LOADING do set_str(&ld.p.load_err, "")
	delete(ld.cols); delete(ld.re); delete(ld.im)
	ld^ = {}
}

// The background reading: one at a time; what is asked for meanwhile waits in the queue.
@(private = "file")
Raw_Job :: struct {
	queue:            [dynamic]Raw_Load, // asked for (cols only)
	reading:          [dynamic]Raw_Load, // the thread's
	thread:           ^thread.Thread,
	done, total:      i64, // bytes (the thread counts done)
	shown:            time.Tick, // when load_show last gave the plots what was read
	cancel, finished: bool, // atomic
	dropped:          bool, // raw_drop stopped a reading: raw_poll says so
	what:             string,
}

@(private = "file")
raw_job: Raw_Job

@(private = "file")
raw_queue :: proc(p: ^Plot, want: []bool) {
	if p.load_err != RAW_LOADING do set_str(&p.load_err, RAW_LOADING)
	ld: ^Raw_Load
	for &q in raw_job.queue do if q.p == p do ld = &q
	if ld == nil {
		append(&raw_job.queue, Raw_Load{p = p})
		ld = &raw_job.queue[len(raw_job.queue) - 1]
	}
	for w, k in want do if w {
		append(&ld.cols, k)
		p.vecs[k].loading = true
	}
}

// Whether vectors are being read, or wait for it.
raw_busy :: proc() -> bool {return raw_job.thread != nil || len(raw_job.queue) > 0}

// The background reading: of what ("v(out), time"), its share done (0 … 1); ok false when none.
raw_progress :: proc() -> (what: string, done: f64, ok: bool) {
	j := &raw_job
	if j.thread == nil do return "", 0, false
	return j.what, f64(sync.atomic_load(&j.done)) / f64(max(j.total, 1)), true
}

// Stops the background reading, and what waits for it: their vectors are not read (Vec.refused).
raw_stop :: proc() {
	if raw_job.thread != nil do sync.atomic_store(&raw_job.cancel, true)
	for &q in raw_job.queue do load_refuse(&q, load_stopped(&q), false)
	if len(raw_job.queue) > 0 do raw_job.dropped = true // (raw_poll: they show it)
	clear(&raw_job.queue)
}

@(private = "file")
load_stopped :: proc(ld: ^Raw_Load) -> string {
	return fmt.tprintf(
		"Not loaded: %s of %s – the loading was stopped (Simulate › Load last results loads them again)",
		load_names(ld), base_name(ld.p.file),
	)
}

// Once a frame (GUI): takes the values of a reading that is done, and starts reading the queue.
// True when vectors got their values, or were refused (what shows them is to look again).
raw_poll :: proc() -> bool {
	j := &raw_job
	changed := j.dropped
	j.dropped = false
	if j.thread != nil {
		if !sync.atomic_load(&j.finished) {
			// what is read so far, drawn a few times a second
			if time.tick_since(j.shown) > RAW_SHOW_EVERY {
				j.shown = time.tick_now()
				for &ld in j.reading do if load_show(&ld) do changed = true
			}
			return changed
		}
		thread.join(j.thread)
		thread.destroy(j.thread)
		j.thread = nil
		stopped := sync.atomic_load(&j.cancel)
		for &ld in j.reading {
			if stopped do load_refuse(&ld, load_stopped(&ld), false)
			else do load_end(&ld, true)
		}
		clear(&j.reading)
		delete(j.what)
		j.what = ""
		changed = true
	}
	if len(j.queue) == 0 do return changed
	before := i64(0)
	j.total = 0
	names := make([dynamic]string, context.temp_allocator)
	for q in j.queue {
		want := make([]bool, len(q.p.vecs), context.temp_allocator)
		for k in q.cols do want[k] = true
		ld := load_setup(q.p, want)
		delete(q.cols)
		if !load_begin(&ld, before) {
			changed = true
			continue
		}
		before += i64(len(ld.cols)) * i64(ld.npoints) * 8 * (2 if ld.complex else 1)
		j.total += ld.span
		append(&names, load_names(&ld))
		append(&j.reading, ld)
	}
	clear(&j.queue)
	if len(j.reading) == 0 do return changed
	j.what = strings.clone(names[0] if len(names) == 1 else fmt.tprintf("%s (%d plots)", names[0], len(names)))
	j.done = 0
	j.cancel, j.finished = false, false
	j.thread = thread.create_and_start_with_data(j, raw_job_read)
	return changed
}

@(private = "file")
RAW_SHOW_EVERY :: 400 * time.Millisecond

// The points read so far, to the plot's vectors (still pending: being read). True when there are
// more than it had.
@(private = "file")
load_show :: proc(ld: ^Raw_Load) -> bool {
	rows := sync.atomic_load(&ld.rows)
	p := ld.p
	if rows == 0 || (p.partial && rows <= p.avail) do return false
	for k, i in ld.cols {
		p.vecs[k].re = ld.re[i][:rows]
		p.vecs[k].im = ld.im[i][:rows] if ld.im[i] != nil else nil
	}
	p.partial, p.avail = true, rows
	return true
}

@(private = "file")
raw_job_read :: proc(data: rawptr) {
	j := (^Raw_Job)(data)
	base := i64(0)
	for &ld in j.reading {
		if sync.atomic_load(&j.cancel) do break
		load_values(&ld, &j.done, base, &j.cancel)
		base += ld.span
	}
	sync.atomic_store(&j.finished, true)
}

// Plots going away (their run freed): their vectors are no longer read or waited for. A reading
// of others is stopped too (their vectors are asked for again: raw_poll says so).
raw_drop :: proc(plots: []Plot) {
	if len(plots) == 0 do return
	j := &raw_job
	lo, hi := uintptr(&plots[0]), uintptr(&plots[len(plots) - 1])
	theirs :: proc(p: ^Plot, lo, hi: uintptr) -> bool {return uintptr(p) >= lo && uintptr(p) <= hi}
	for i := len(j.queue) - 1; i >= 0; i -= 1 do if theirs(j.queue[i].p, lo, hi) {
		delete(j.queue[i].cols)
		ordered_remove(&j.queue, i)
	}
	if j.thread == nil do return
	hit := false
	for ld in j.reading do if theirs(ld.p, lo, hi) do hit = true
	if !hit do return
	sync.atomic_store(&j.cancel, true)
	thread.join(j.thread)
	thread.destroy(j.thread)
	j.thread = nil
	for &ld in j.reading {
		if ld.p.load_err == RAW_LOADING do set_str(&ld.p.load_err, "")
		load_end(&ld, false)
	}
	clear(&j.reading)
	delete(j.what)
	j.what = ""
	j.dropped = true
}

// The vectors a plot being written is asked for: read from the next plot_grow on (all of them
// from the start again, so that they have the same points).
@(private = "file")
plot_live_want :: proc(p: ^Plot, want: []bool) {
	lv := p.live
	for w, k in want do if w && !slice.contains(lv.cols[:], k) {
		append(&lv.cols, k)
		append(&lv.re, make([dynamic]f64))
		append(&lv.im, make([dynamic]f64))
		lv.rows = 0
	}
	if lv.rows == 0 {
		for k in lv.cols do p.vecs[k].re, p.vecs[k].im = nil, nil
		p.partial, p.avail = true, 0
		if p.load_err != RAW_LOADING do set_str(&p.load_err, RAW_LOADING)
	}
}

// A plot of a file being written (binary): marked so (Plot.live); its values are read by plot_grow.
plot_live_start :: proc(p: ^Plot) {
	p.live = new(Plot_Live)
	p.live.last = -1
	p.partial, p.avail = true, 0
}

// Reads the points a plot being written has gained since: of the vectors asked for, at most
// `budget` bytes of the file (the GUI's frame is not held up; the rest comes the next time). True
// when there are more points.
plot_grow :: proc(p: ^Plot, budget: i64) -> bool {
	lv := p.live
	if lv == nil do return false
	f, err := os.open(p.file)
	if err != nil do return false
	defer os.close(f)
	fi, _ := os.fstat(f, context.temp_allocator)
	row := i64(len(p.vecs) * (16 if p.complex else 8))
	total := int(max(fi.size - p.src.offset, 0) / row)
	if lv.last >= 0 do total = min(total, lv.last)
	changed := total != p.npoints
	p.npoints = total
	to := min(total, lv.rows + int(max(budget / row, 1)))
	if len(lv.cols) == 0 || to <= lv.rows do return changed
	ld := Raw_Load{
		p = p, nvars = len(p.vecs), npoints = to - lv.rows, complex = p.complex, binary = true,
		offset = p.src.offset + i64(lv.rows) * row,
	}
	defer {delete(ld.cols); delete(ld.re); delete(ld.im)}
	for k, i in lv.cols {
		resize(&lv.re[i], to)
		if p.complex do resize(&lv.im[i], to)
		append(&ld.cols, k)
		append(&ld.re, lv.re[i][lv.rows:to])
		append(&ld.im, lv.im[i][lv.rows:to] if p.complex else nil)
	}
	ld.r = rr_file(f, fi.size)
	defer rr_free(&ld.r)
	load_values(&ld, nil, 0, nil)
	lv.rows = to
	for k, i in lv.cols {
		p.vecs[k].re = lv.re[i][:to]
		p.vecs[k].im = lv.im[i][:to] if p.complex else nil
	}
	p.avail = to
	if p.load_err == RAW_LOADING do set_str(&p.load_err, "")
	return true
}

// The values a plot being written has read, to the same plot read when the file was complete
// (fin, its vectors still pending): the vectors with all of fin's points have them, without
// reading them again. False when they are not the same plot.
plot_live_give :: proc(live, fin: ^Plot) -> bool {
	lv := live.live
	if lv == nil || live.file != fin.file || live.src.offset != fin.src.offset || len(live.vecs) != len(fin.vecs) ||
			live.complex != fin.complex {
		return false
	}
	plot_grow(live, max(i64)) // the rest
	if lv.rows < fin.npoints do return true
	for k, i in lv.cols {
		v := &fin.vecs[k]
		if !v.pending || v.loading do continue
		resize(&lv.re[i], fin.npoints)
		v.re = lv.re[i][:]
		lv.re[i] = {}
		if fin.complex {
			resize(&lv.im[i], fin.npoints)
			v.im = lv.im[i][:]
			lv.im[i] = {}
		}
		v.pending = false
		live.vecs[k].re, live.vecs[k].im = nil, nil
	}
	return true
}

// A plot being written whose simulator stopped (stopped by hand, its timeout): what it has is
// all it gets; the vectors read keep their values, the others are read from the file as it is.
plot_live_end :: proc(p: ^Plot) {
	lv := p.live
	if lv == nil do return
	plot_grow(p, max(i64))
	for k, i in lv.cols {
		v := &p.vecs[k]
		v.re = lv.re[i][:lv.rows] if lv.rows > 0 else nil
		v.im = lv.im[i][:lv.rows] if p.complex && lv.rows > 0 else nil
		v.pending = lv.rows == 0
		if lv.rows == 0 {
			delete(lv.re[i]); delete(lv.im[i])
		} else if !p.complex do delete(lv.im[i])
	}
	p.npoints = lv.rows if len(lv.cols) > 0 else p.npoints
	delete(lv.cols); delete(lv.re); delete(lv.im)
	free(lv)
	p.live = nil
	p.partial, p.avail = false, 0
	if p.load_err == RAW_LOADING do set_str(&p.load_err, "")
	// the file as it is now: the other vectors can be read
	if fi, err := os.stat(p.file, context.temp_allocator); err == nil {
		p.src.size, p.src.mtime = fi.size, fi.modification_time
		p.src.span = i64(p.npoints) * i64(len(p.vecs) * (16 if p.complex else 8))
	}
}

@(private = "file")
raw_note :: proc(msg: string) {
	log.info(msg) // (the GUI shows it, the command line prints it as a warning)
	append(&raw_notes, strings.clone(msg))
}

// A vector's unit from its type ("voltage") or, without one, its name (v(out), i(r1), time).
guess_unit :: proc(name, typ: string) -> string {
	switch lower(typ) {
	case "voltage": return "V"
	case "current": return "A"
	case "time": return "s"
	case "frequency": return "Hz"
	}
	n := lower(name)
	switch {
	case n == "time": return "s"
	case n == "frequency": return "Hz"
	case strings.has_prefix(n, "i(") || strings.contains(n, ":flow(") || strings.has_suffix(n, ".i") ||
		strings.has_prefix(n, "i") && strings.contains(n, "#branch"):
		return "A"
	case strings.has_prefix(n, "v(") || lower(typ) == "notype": return "V"
	}
	return ""
}

// The plots of a raw file, without their values (Vec.pending: plot_load reads them).
// Strings and arrays use context.allocator.
// A file the simulator is still writing, or stopped writing (its last plot's "No. Points" is 0,
// as ngspice writes it until it ends, or blank, as Xyce does): the points it has.
raw_read :: proc(path: string) -> (plots: [dynamic]Plot, err: string) {
	f, oerr := os.open(path)
	if oerr != nil do return nil, fmt.tprintf("cannot read %s", path)
	defer os.close(f)
	fi, _ := os.fstat(f, context.temp_allocator)
	r := rr_file(f, fi.size)
	defer rr_free(&r)
	return raw_scan(&r, path, {size = fi.size, mtime = fi.modification_time})
}

// Every plot of a raw file's bytes, with all their values.
raw_parse :: proc(data: []u8, path: string) -> (plots: [dynamic]Plot, err: string) {
	r := Raw_Reader{buf = data, hi = len(data), size = i64(len(data))}
	plots, err = raw_scan(&r, path, {})
	for &p in plots {
		want := make([]bool, len(p.vecs), context.temp_allocator)
		for &w in want do w = true
		ld := load_setup(&p, want)
		ld.r = r
		load_arrays(&ld)
		load_values(&ld, nil, 0, nil)
		load_end(&ld, true)
	}
	return
}

// The headers of the plots, from the reader's start; their values skipped.
@(private = "file")
raw_scan :: proc(r: ^Raw_Reader, path: string, src: Raw_Src) -> (plots: [dynamic]Plot, err: string) {
	plots = make([dynamic]Plot)
	for {
		// blank lines between plots
		line, ok := rr_line(r)
		for ok && len(strings.trim_space(line)) == 0 do line, ok = rr_line(r)
		if !ok do break
		p := Plot{file = strings.clone(path), vecs = make([dynamic]Vec)}
		// npoints -1: not said (Xyce leaves "No. Points:" blank until it ends: a run it aborted)
		nvars, npoints := 0, -1
		binary := false
		header_ok := false
		names := make([dynamic][2]string, context.temp_allocator)
		// header lines (the first is read)
		for first := true; ; first = false {
			if !first {
				line, ok = rr_line(r)
				if !ok do break
			}
			colon := strings.index_byte(line, ':')
			key := lower(strings.trim_space(line[:colon])) if colon >= 0 else ""
			val := strings.trim_space(line[colon + 1:]) if colon >= 0 else ""
			switch key {
			case "title": p.title = strings.clone(val)
			case "plotname": p.name = strings.clone(val)
			case "flags":
				fl := lower(val)
				p.complex = strings.contains(fl, "complex")
			case "no. variables": nvars, _ = strconv.parse_int(val)
			// 0: ngspice's count until it ends, so also a run stopped before (its points are
			// after the header) or one that ended with none (the next plot's header there)
			case "no. points": if n, nok := strconv.parse_int(val); nok && n != 0 do npoints = n
			case "variables":
				for k := 0; k < nvars; k += 1 {
					vl, vok := rr_line(r)
					if !vok do break
					f := strings.fields(vl, context.temp_allocator)
					if len(f) >= 2 {
						typ := f[2] if len(f) >= 3 else ""
						append(&names, [2]string{
							strings.clone(f[1], context.temp_allocator), strings.clone(typ, context.temp_allocator),
						})
					}
				}
			case "binary":
				binary = true
				header_ok = true
			case "values":
				header_ok = true
			}
			if header_ok do break
		}
		if !header_ok || nvars == 0 {
			plot_free(&p)
			if len(plots) == 0 do return plots, fmt.tprintf("%s: not a raw file", path)
			break
		}
		if len(names) != nvars {
			plot_free(&p)
			return plots, fmt.tprintf("%s: %d variables listed, %d expected", path, len(names), nvars)
		}
		p.src = src
		p.src.offset = rr_pos(r)
		p.src.binary = binary
		stride := nvars * (2 if p.complex else 1)
		if binary {
			// the points the file has (fewer than said when the run was stopped); not said: up to
			// its end, or none when the next plot's header follows (a plot that ended with none)
			avail := int((r.size - p.src.offset) / i64(8 * stride))
			if npoints < 0 && rr_at_header(r) do avail = 0
			npoints = avail if npoints < 0 else min(npoints, avail)
			rr_seek(r, p.src.offset + i64(npoints) * i64(stride) * 8)
		} else {
			// ASCII: one line a value (blank lines between them), up to the next plot's header
			// when the count was not said
			read := 0
			for npoints < 0 || read < npoints * nvars {
				at := rr_pos(r)
				l, lok := rr_line(r)
				if !lok do break
				if npoints < 0 && len(l) > 0 && is_ident_start(l[0]) && strings.contains(l, ":") {
					rr_seek(r, at)
					break
				}
				if len(l) > 0 do read += 1
			}
			npoints = read / nvars if npoints < 0 else min(npoints, read / nvars)
		}
		p.src.span = rr_pos(r) - p.src.offset
		for n in names {
			append(
				&p.vecs, Vec{name = strings.clone(n[0]), unit = strings.clone(guess_unit(n[0], n[1])), pending = true},
			)
		}
		p.npoints = npoints
		append(&plots, p)
	}
	return plots, ""
}

// Reads the values (ld.re, ld.im) from ld.r. done: the bytes read so far are base + these
// (atomic), cancel: stops when set; both nil for none. Reads nothing of the plot itself.
@(private = "file")
load_values :: proc(ld: ^Raw_Load, done: ^i64, base: i64, cancel: ^bool) {
	r := &ld.r
	rr_seek(r, ld.offset)
	nvars, npoints := ld.nvars, ld.npoints
	count :: proc(ld: ^Raw_Load, rows: int, done: ^i64, base: i64, cancel: ^bool) -> bool {
		if done != nil {
			sync.atomic_store(&ld.rows, rows) // (after their values: load_show reads up to it)
			sync.atomic_store(done, base + rr_pos(&ld.r) - ld.offset)
		}
		return cancel == nil || !sync.atomic_load(cancel)
	}
	if ld.binary {
		row := nvars * (16 if ld.complex else 8)
		per := max(1, RAW_CHUNK / row)
		for i := 0; i < npoints; {
			if !count(ld, i, done, base, cancel) do return
			if !rr_need(r, min(per, npoints - i) * row) do break
			have := min((r.hi - r.lo) / row, npoints - i)
			if have == 0 do break
			for j in 0 ..< have {
				at := r.lo + j * row
				for k, c in ld.cols {
					if ld.complex {
						ld.re[c][i + j] = read_f64(r.buf, at + 16 * k)
						ld.im[c][i + j] = read_f64(r.buf, at + 16 * k + 8)
					} else {
						ld.re[c][i + j] = read_f64(r.buf, at + 8 * k)
					}
				}
			}
			r.lo += have * row
			i += have
		}
		count(ld, npoints, done, base, cancel)
		return
	}
	// ASCII: "idx <tab> value" then one value per line; complex "re,im"
	col := make([]int, nvars) // the column of each vector, -1 for not read
	defer delete(col)
	for &c in col do c = -1
	for k, c in ld.cols do col[k] = c
	for i in 0 ..< npoints {
		if i % 1024 == 0 && !count(ld, i, done, base, cancel) do return
		for k in 0 ..< nvars {
			line, ok := rr_line(r)
			for ok && len(line) == 0 do line, ok = rr_line(r)
			if !ok do return
			c := col[k]
			if c < 0 do continue
			tok := strings.trim_space(line)
			if j := strings.last_index_any(tok, " \t"); j >= 0 do tok = tok[j + 1:]
			if len(tok) == 0 do continue
			if ld.complex {
				comma := strings.index_byte(tok, ',')
				re_s, im_s := tok, "0"
				if comma >= 0 do re_s, im_s = tok[:comma], tok[comma + 1:]
				ld.re[c][i], _ = strconv.parse_f64(re_s)
				ld.im[c][i], _ = strconv.parse_f64(im_s)
			} else {
				ld.re[c][i], _ = strconv.parse_f64(tok)
			}
		}
	}
	count(ld, npoints, done, base, cancel)
}

// A raw file's bytes, read a chunk at a time (a file) or all in memory (raw_parse).
@(private = "file")
Raw_Reader :: struct {
	f:      ^os.File, // nil: the bytes are all in buf
	buf:    []u8,
	base:   i64, // the offset of buf[0] in the file
	lo, hi: int, // buf[lo:hi]: read, not yet used
	size:   i64,
}

@(private = "file")
RAW_CHUNK :: 4 << 20

@(private = "file")
rr_file :: proc(f: ^os.File, size: i64) -> Raw_Reader {return {f = f, buf = make([]u8, RAW_CHUNK), size = size}}

@(private = "file")
rr_free :: proc(r: ^Raw_Reader) {if r.f != nil do delete(r.buf)}

@(private = "file")
rr_pos :: proc(r: ^Raw_Reader) -> i64 {return r.base + i64(r.lo)}

@(private = "file")
rr_seek :: proc(r: ^Raw_Reader, off: i64) {
	if off >= r.base && off <= r.base + i64(r.hi) {
		r.lo = int(off - r.base)
		return
	}
	if r.f == nil {
		r.lo = r.hi
		return
	}
	r.base, r.lo, r.hi = off, 0, 0
}

// At least n bytes at buf[lo:] (fewer at the end of the file); false when there are none.
@(private = "file")
rr_need :: proc(r: ^Raw_Reader, n: int) -> bool {
	if r.hi - r.lo >= n || r.f == nil do return r.hi > r.lo
	rest := r.hi - r.lo
	if n > len(r.buf) {
		// a row or a line longer than the buffer
		nb := make([]u8, max(n, 2 * len(r.buf)))
		copy(nb, r.buf[r.lo:r.hi])
		delete(r.buf)
		r.buf = nb
	} else {
		copy(r.buf, r.buf[r.lo:r.hi])
	}
	r.base += i64(r.lo)
	r.lo, r.hi = 0, rest
	for r.hi < len(r.buf) {
		k, _ := os.read_at(r.f, r.buf[r.hi:], r.base + i64(r.hi))
		if k <= 0 do break
		r.hi += k
	}
	return r.hi > r.lo
}

// A plot's header next ("Title:", after line breaks), the position kept.
@(private = "file")
rr_at_header :: proc(r: ^Raw_Reader) -> bool {
	HEAD :: "title:"
	at := rr_pos(r)
	defer rr_seek(r, at)
	for rr_need(r, 1) && (r.buf[r.lo] == '\n' || r.buf[r.lo] == '\r') do r.lo += 1
	return rr_need(r, len(HEAD)) && r.hi - r.lo >= len(HEAD) && lower(string(r.buf[r.lo:r.lo + len(HEAD)])) == HEAD
}

// The next line, without its line break: valid until the reader's next call.
@(private = "file")
rr_line :: proc(r: ^Raw_Reader) -> (string, bool) {
	from := r.lo
	for {
		if i := bytes.index_byte(r.buf[from:r.hi], '\n'); i >= 0 {
			line := string(r.buf[r.lo:from + i])
			r.lo = from + i + 1
			return strings.trim_right(line, "\r"), true
		}
		have := r.hi - r.lo
		if !rr_need(r, have + 1) || r.hi - r.lo == have {
			// the last line, without a line break
			if have == 0 do return "", false
			line := string(r.buf[r.lo:r.hi])
			r.lo = r.hi
			return strings.trim_right(line, "\r"), true
		}
		from = r.lo + have
	}
}

@(private = "file")
read_f64 :: proc(d: []u8, off: int) -> f64 {
	if off + 8 > len(d) do return 0
	v: f64
	mem.copy(&v, &d[off], 8)
	return v
}

// Writes plot idx as CSV (complex values as magnitude and phase); of a .dc of two sources all its
// curves, one after the other.
write_csv :: proc(plots: []Plot, idx: int, path: string) -> bool {
	raw_now()
	parts := plot_parts(plots, idx)
	for &q in parts do if !plot_load_all(&q) do return false
	p := &parts[0]
	b := strings.builder_make(context.temp_allocator)
	for v, k in p.vecs {
		if k > 0 do strings.write_byte(&b, ',')
		if p.complex && k > 0 do fmt.sbprintf(&b, "\"mag(%s)\",\"ph(%s)\"", v.name, v.name)
		else do fmt.sbprintf(&b, "\"%s\"", v.name)
	}
	strings.write_byte(&b, '\n')
	for q in parts do for i in 0 ..< q.npoints {
		for v, k in q.vecs {
			if k > 0 do strings.write_byte(&b, ',')
			if p.complex && k > 0 {
				fmt.sbprintf(&b, "%.12g,%.6g", abs_c(v.re[i], v.im[i]), phase_deg(v.re[i], v.im[i]))
			} else do fmt.sbprintf(&b, "%.12g", v.re[i])
		}
		strings.write_byte(&b, '\n')
	}
	if !write_text(path, strings.to_string(b)) do return false
	log.infof("wrote %s", path)
	return true
}
