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

import "core:os"
import "core:strconv"
import "core:strings"

// The model index: what Vspice knows of each model library without its cards – the names,
// kinds, ports and pins of its models and subcircuits, the file's size and time. Starting,
// Vspice reads it instead of every library (thousands of imported parts: 25 MB of cards), and
// a part's cards when they are first needed (entry_load). A file whose size or time differs
// is read in full again, and the index written anew.
//
// state/model-index.txt, tab-separated lines:
//   F  path  size  mtime
//   E  name  shown  subckt  inner  model_type  dev  src  ports  pins ("=": the ports)  cat

// (the number goes up when what it keeps is worked out differently: 4-5, op-amps of transistors no
// longer sorted as transistors, PSpice's op-amps with numbered ports named In+ In- V+ V- Out; 6,
// the blocks a vendor's file has and its part does not use are inner: subckts_not_parts)
MODEL_INDEX_HEAD :: "Vspice model index 6"

Index_Entry :: struct {
	name, shown, model_type, dev, src, cat: string,
	subckt, inner:                     bool,
	ports, pins:                       []string,
	pins_ports:                        bool,
}

Index_File :: struct {
	path:        string,
	size, mtime: i64,
	entries:     [dynamic]Index_Entry,
	from_index:  bool, // its entries came from the index (else the file was read)
}

model_index_path :: proc() -> string {return path_join(state_dir(), "model-index.txt")}

// The index as it is on disk (temporary strings); empty when missing or of another version.
model_index_read :: proc() -> map[string]Index_File {
	out := make(map[string]Index_File, 256, context.temp_allocator)
	text, ok := read_text(model_index_path(), context.temp_allocator)
	if !ok || !strings.has_prefix(text, MODEL_INDEX_HEAD) do return out
	cur: ^Index_File
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		switch {
		case len(f) == 4 && f[0] == "F":
			size, _ := strconv.parse_i64(f[2])
			mt, _ := strconv.parse_i64(f[3])
			out[f[1]] = Index_File{path = f[1], size = size, mtime = mt, entries = make([dynamic]Index_Entry, context.temp_allocator)}
			cur = &out[f[1]]
		case len(f) == 11 && f[0] == "E" && cur != nil:
			e := Index_Entry{name = f[1], shown = f[2], subckt = f[3] == "1", inner = f[4] == "1", model_type = f[5], dev = f[6], src = f[7], cat = f[10]}
			e.ports = strings.fields(f[8], context.temp_allocator)
			if f[9] == "=" do e.pins_ports = true
			else do e.pins = strings.fields(f[9], context.temp_allocator)
			append(&cur.entries, e)
		}
	}
	return out
}

@(private = "file")
file_size_time :: proc(path: string) -> (size, mtime: i64) {
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil do return -1, -1
	return fi.size, fi.modification_time._nsec
}

// A library file into model_lib: from the index when it is unchanged there, else read.
model_lib_add :: proc(path: string, idx: map[string]Index_File) -> Index_File {
	size, mtime := file_size_time(path)
	f := Index_File{path = path, size = size, mtime = mtime}
	n := len(model_lib)
	defer lib_names_add(n)
	if ix, ok := idx[path]; ok && ix.size == size && ix.mtime == mtime && size >= 0 {
		for x in ix.entries {
			e := Lib_Entry {
				name       = strings.clone(x.name),
				shown      = strings.clone(x.shown),
				model_type = strings.clone(x.model_type),
				dev        = strings.clone(x.dev),
				src        = strings.clone(x.src),
				cat        = strings.clone(x.cat),
				subckt     = x.subckt,
				inner      = x.inner,
				stub       = true,
				origin     = .Library,
				file       = strings.clone(path),
			}
			e.ports = make([]string, len(x.ports))
			for p, i in x.ports do e.ports[i] = strings.clone(p)
			if x.pins_ports {
				e.pins = e.ports
			} else {
				e.pins = make([]string, len(x.pins))
				for p, i in x.pins do e.pins[i] = strings.clone(p)
			}
			append(&model_lib, e)
		}
		f.from_index = true
		return f
	}
	if text, ok := read_text(path, context.temp_allocator); ok do parse_lib(text, .Library, path)
	return f
}

@(private = "file")
index_field :: proc(s: string) -> string {
	if strings.index_any(s, "\t\n\r") < 0 do return s
	r, _ := strings.replace_all(s, "\t", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, "\r", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, "\n", " ", context.temp_allocator)
	return r
}

// The index of the library files read (model_lib's entries of each).
model_index_write :: proc(files: []Index_File) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, MODEL_INDEX_HEAD)
	strings.write_byte(&b, '\n')
	at := make(map[string]int, len(files), context.temp_allocator)
	for f, i in files do at[f.path] = i
	written := make(map[string]bool, len(files), context.temp_allocator)
	for f in files {
		if f.size < 0 || written[f.path] do continue
		written[f.path] = true
		strings.write_string(&b, tcat("F\t", index_field(f.path), "\t", itoa(int(f.size)), "\t"))
		strings.write_i64(&b, f.mtime)
		strings.write_byte(&b, '\n')
		for &e in model_lib {
			if e.origin != .Library || e.file != f.path do continue
			pins := "=" if pins_are_ports(&e) else strings.join(e.pins, " ", context.temp_allocator)
			cat := e.cat if e.stub else catalog_entry_info(&e)
			strings.write_string(&b, tcat("E\t", index_field(e.name), "\t", index_field(entry_display_name(&e)), "\t", "1" if e.subckt else "0", "\t", "1" if e.inner else "0", "\t", index_field(e.model_type), "\t", index_field(e.dev), "\t", index_field(e.src), "\t", index_field(strings.join(e.ports, " ", context.temp_allocator)), "\t", index_field(pins), "\t", index_field(cat), "\n"))
		}
	}
	os.make_directory_all(state_dir())
	write_text(model_index_path(), strings.to_string(b))
}

// A library entry's cards, read from its file when it came from the index (with the other
// entries of that file: what one part uses is mostly beside it).
entry_load :: proc(e: ^Lib_Entry) {
	if e == nil || !e.stub do return
	file := strings.clone(e.file, context.temp_allocator)
	// the file's entries no stubs before it is read: reading it looks up names (subckt_device)
	loading := make([dynamic]int, context.temp_allocator)
	for &x, i in model_lib do if x.stub && x.file == file {
		x.stub = false
		append(&loading, i)
	}
	parsed := make([dynamic]Lib_Entry, context.temp_allocator)
	if text, ok := read_text(file, context.temp_allocator); ok {
		context.allocator = context.temp_allocator
		parse_lib_into(&parsed, text, .Library, file)
	}
	by := make(map[string]int, len(parsed), context.temp_allocator)
	for &p, i in parsed {
		k := tcat("s:" if p.subckt else "m:", p.name)
		if k not_in by do by[k] = i
	}
	// model_lib's strings with its own allocator (lib_entry_free), whatever the caller's (the
	// model catalog builds its rows in an arena)
	for i in loading {
		x := &model_lib[i]
		if k, ok := by[tcat("s:" if x.subckt else "m:", x.name)]; ok do x.text = strings.clone(parsed[k].text, model_lib.allocator)
	}
}
