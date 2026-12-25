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
import "core:time"

// Open schematics changed outside Vspice: by an AI client (vspice --mcp), the command line, a
// script, git. Each tab's file and run folder are watched (config.odin's watch_poll).
//
// The file changed: a tab without unsaved changes shows it again, the tab as it was kept in
// Undo; one with unsaved changes asks first. A change that comes while a dialog is open or the
// user is in the middle of something (a drag, a wire, an edit in place) waits for its end. A
// file that cannot be read (being written) is looked at once more.
//
// The run folder changed (a run of the schematic in another process): its results are shown,
// as Simulate › Load last results shows them, once the simulator has stopped writing.

// Watches a tab's file and run folder (opened, saved): as they are now.
doc_watch :: proc(d: ^Doc) {
	if len(d.path) == 0 || viewer.on do return
	watch_file_path(d.path, doc_file_changed)
	watch_file_path(doc_results_dir(d), doc_results_changed, results_stamp)
}

doc_unwatch :: proc(d: ^Doc) {
	if len(d.path) == 0 || viewer.on do return
	watch_forget(d.path)
	watch_forget(doc_results_dir(d))
}

// Its results are on the screen: a change of the run folder since then is another run's.
doc_results_shown :: proc(d: ^Doc) {
	if len(d.path) > 0 do d.results_seen = results_stamp(doc_results_dir(d))
}

// The folder of a schematic's runs (VACASK's: in it).
@(private = "file")
doc_results_dir :: proc(d: ^Doc) -> string {
	dir, _ := run_dir_for(d.path, d.id, .Spice)
	return dir
}

// The newest file of a run folder and of its folders: vacask/, and the step/, mc/ and fra/ of
// a run of several (sim.odin's run_setup), in it and in vacask/.
@(private = "file")
results_stamp :: proc(dir: string) -> (t: i64) {
	dirs, files := list_dir(dir, nil, true)
	for f in files do t = max(t, file_mtime(path_join(dir, f)))
	for sub in dirs do t = max(t, results_stamp(path_join(dir, sub)))
	return
}

@(private = "file")
doc_of_path :: proc(path: string) -> ^Doc {
	for d in app.docs do if d.path == path do return d
	return nil
}

// The user is in the middle of something in the tab (or a dialog is open).
@(private = "file")
doc_busy :: proc(d: ^Doc) -> bool {
	return app.dlg.kind != .None || d.drag.kind != .None || d.inline.field != 0 || d.wire_active || ui.popup_id != 0
}

@(private = "file")
doc_file_changed :: proc(path: string) {
	d := doc_of_path(path)
	if d == nil do return
	if doc_busy(d) {
		watch_again(path)
		return
	}
	sch, _, err := load_schematic_file(path)
	if len(err) > 0 {
		if !d.disk_retried {
			d.disk_retried = true
			watch_again(path)
			return
		}
		d.disk_retried = false
		status(tcat(base_name(path), " changed on disk and cannot be read: ", err), true)
		return
	}
	d.disk_retried = false
	if sch_to_edn(&sch) == sch_to_edn(&d.sch) {
		sch_free(&sch)
		return
	}
	if d.dirty {
		sch_free(&sch)
		set_str(&reload_path, path)
		confirm(
			tcat(base_name(path), " changed on disk"),
			"It was changed outside Vspice, and this tab has changes that are not saved. Reload it (your version " +
			"stays in Undo), or keep yours (saving then replaces the other changes).",
			"Reload", doc_reload_confirmed,
		)
		return
	}
	doc_reload(d, sch)
}

// The schematic asked about (doc_file_changed): reloaded.
@(private = "file")
reload_path: string

@(private = "file")
doc_reload_confirmed :: proc() {
	d := doc_of_path(reload_path)
	if d == nil do return
	sch, _, err := load_schematic_file(reload_path)
	if len(err) > 0 {
		message("Cannot reload", err)
		return
	}
	doc_reload(d, sch)
}

// The tab shows the file's schematic; the tab as it was is in Undo. Its waveform panes stay as
// they are, unless the file's changed (another program set them): then the file's.
@(private = "file")
doc_reload :: proc(d: ^Doc, sch: Schematic) {
	doc_push_undo(d)
	file_waves := strings.clone(sch.waves, context.temp_allocator)
	doc_set_sch(d, sch)
	if file_waves != d.file_waves {
		doc_waves_load(d, file_waves)
		set_str(&d.sch.waves, file_waves)
		set_str(&d.file_waves, file_waves)
	}
	d.dirty = false
	log.infof("reloaded %s: changed outside Vspice", d.path)
	status(tcat(base_name(d.path), " changed outside Vspice: reloaded (Undo goes back)"))
}

@(private = "file")
doc_results_changed :: proc(dir: string) {
	d: ^Doc
	for x in app.docs do if len(x.path) > 0 && doc_results_dir(x) == dir {
		if d != nil do return // two schematics of the same name, their runs in one folder
		d = x
	}
	if d == nil || d.run.state == .Running do return
	stamp := results_stamp(dir)
	if stamp == d.results_seen do return
	// the simulator still writing, or the user busy: looked at again
	if time.now()._nsec - stamp < i64(time.Second) || doc_busy(d) {
		watch_again(dir)
		return
	}
	// the results of the schematic as it is: not of one with changes not saved
	if d.dirty do return
	log.infof("results of %s changed outside Vspice: loading them", d.path)
	sim_run(d, .Load_If_Any)
	d.results_seen = stamp
}
