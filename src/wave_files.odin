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
import "core:strings"

// Results files (.raw, .csv) among a schematic's waveforms. In the waveforms' own window each is a
// tab of the window, a Doc of its own (viewer_open_file); docked, they come along (Doc.files) as
// tabs beside the schematic's waveform tabs, and go out again with the next pop-out. They are not
// in app.docs and not saved with the schematic.

// The one whose waveforms are shown with d: its circuit, or the results file picked there.
doc_waves :: proc(d: ^Doc) -> ^Doc {
	c := doc_circuit(d)
	if c != nil && c.file > 0 && c.file <= len(c.files) do return c.files[c.file - 1]
	return c
}

// The schematic a results file is shown with (d itself: no such file).
wave_files_owner :: proc(d: ^Doc) -> ^Doc {
	if d.results_of != 0 do for x in app.docs do if x.id == d.results_of do return x
	return d
}

// A Doc by its id, a schematic's results files too.
waves_doc_by_id :: proc(id: int) -> ^Doc {
	for d in app.docs {
		if d.id == id do return d
		for f in d.files do if f.id == id do return f
	}
	return nil
}

// Every waveform worked out again (a new theme, text size …).
waves_mark_all_dirty :: proc() {
	for d in app.docs {
		wave_mark_dirty(&d.wave)
		for f in d.files do wave_mark_dirty(&f.wave)
	}
}

// The results file at path read into d, its path.
results_doc_read :: proc(d: ^Doc, path: string) -> (err: string) {
	set_str(&d.path, path)
	err = results_read(&d.run, d.path)
	if len(err) == 0 do run_results(d) // nothing plotted: the signals are picked from the header's list
	return
}

wave_file_close :: proc(f: ^Doc) {
	d := wave_files_owner(f)
	for x, i in d.files do if x == f {
		ordered_remove(&d.files, i)
		if d.file > i + 1 || d.file > len(d.files) do d.file -= 1
		doc_free(f)
		return
	}
}

wave_files_free :: proc(d: ^Doc) {
	for f in d.files do doc_free(f)
	delete(d.files)
	d.files = nil
	d.file = 0
}

// The results files as the two windows send them to each other:
// " :files [{:path "out.raw" :waves "{…}"} …] :file 1" (the one shown, from 1; 0: none of them).
wave_files_state :: proc(files: []^Doc, shown: ^Doc) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, " :files [")
	n, at := 0, 0
	for f in files do if len(f.path) > 0 && f.run.state == .Done {
		n += 1
		if f == shown do at = n
		fmt.sbprintf(
			&b, "{{:path %s :waves %s}}", edn_quoted(f.path), edn_quoted(doc_waves_save(f, handover = true)),
		)
	}
	fmt.sbprintf(&b, "] :file %d", at)
	return strings.to_string(b)
}

// What wave_files_state wrote: each file opened by add (nil: it could not be), then its waveforms.
// Returns the one shown (nil: none of them).
wave_files_load :: proc(d: ^Doc, v: Edn, add: proc(d: ^Doc, path: string) -> ^Doc) -> (shown: ^Doc) {
	l, ok := edn_get(v, "files")
	if !ok || !edn_is_coll(l) do return
	at := int(edn_num(edn_get(v, "file") or_else Edn{}))
	for item, i in l.items {
		f := add(d, edn_str(item, "path"))
		if f == nil do continue
		doc_waves_load(f, edn_str(item, "waves"))
		wave_mark_dirty(&f.wave)
		if i + 1 == at do shown = f
	}
	return
}

// The results files of d's waveform window, docked: in place of those d had.
wave_files_dock :: proc(d: ^Doc, text: string) {
	v, err := edn_parse(text, context.temp_allocator)
	if len(err) > 0 || v.kind != .Map do return
	wave_files_free(d)
	shown := wave_files_load(d, v, proc(d: ^Doc, path: string) -> ^Doc {
		f := doc_make()
		f.results_of = d.id
		if e := results_doc_read(f, path); len(e) > 0 {
			log.warnf("results file not docked: %s", e)
			status(e, true)
			doc_free(f)
			return nil
		}
		append(&d.files, f)
		return f
	})
	for f, i in d.files do if f == shown do d.file = i + 1
	log.infof("%d results file(s) docked", len(d.files))
}
