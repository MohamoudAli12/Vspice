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

import "core:hash"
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
// the blocks a vendor's file has and its part does not use are private: subckts_not_parts; 8, so
// are a chip's leftover models, and each file's blocks are named after it: lib_file_text)
MODEL_INDEX_HEAD :: "Vspice model index 8"

Index_Entry :: struct {
	name, shown, model_type, dev, src, cat: string,
	subckt, private:                   bool,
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
			size, mt := index_file_fields(f)
			out[f[1]] = Index_File{
				path = f[1], size = size, mtime = mt, entries = make([dynamic]Index_Entry, context.temp_allocator),
			}
			cur = &out[f[1]]
		case len(f) == 11 && f[0] == "E" && cur != nil:
			e := Index_Entry{
				name = f[1], shown = f[2], subckt = f[3] == "1", private = f[4] == "1", model_type = f[5], dev = f[6],
				src = f[7], cat = f[10],
			}
			e.ports = strings.fields(f[8], context.temp_allocator)
			if f[9] == "=" do e.pins_ports = true
			else do e.pins = strings.fields(f[9], context.temp_allocator)
			append(&cur.entries, e)
		}
	}
	return out
}

// The name in the index of a file in the program itself (PARTS_BUILTIN) starts so.
PARTS_BUILTIN_DIR :: "built-in/"

// The text of a file in the program itself, by its name in the index.
@(private = "file")
builtin_parts_text :: proc(path: string) -> (text: string, ok: bool) {
	for f in PARTS_BUILTIN do if path == tcat(PARTS_BUILTIN_DIR, f.name) do return string(f.data), true
	return "", false
}

// A library file's text, or that of a file in the program itself (origin .Builtin).
@(private = "file")
lib_file_text :: proc(path: string, origin: Lib_Origin) -> (text: string, ok: bool) {
	if origin == .Builtin do return builtin_parts_text(path)
	text = read_text(path, context.temp_allocator) or_return
	if device_kind_of_file(path) == nil do text = blocks_scoped(text, stem_name(path))
	return text, true
}

// What tells whether a library file is still the one in the index: its size and time; a file
// in the program itself has a hash of its text for the time.
@(private = "file")
lib_file_stamp :: proc(path: string, origin: Lib_Origin) -> (size, mtime: i64) {
	if origin != .Builtin do return file_size_time(path)
	text, _ := builtin_parts_text(path)
	return i64(len(text)), i64(hash.fnv64a(transmute([]u8)text) >> 1)
}

// A library file into the libraries: from the index when it is unchanged there, else read.
model_lib_add :: proc(path: string, idx: map[string]Index_File, origin := Lib_Origin.Library) -> Index_File {
	size, mtime := lib_file_stamp(path, origin)
	f := Index_File{path = path, size = size, mtime = mtime}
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
				private    = x.private,
				stub       = true,
				origin     = origin,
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
			lib_add(e)
		}
		f.from_index = true
		return f
	}
	if text, ok := lib_file_text(path, origin); ok do parse_lib(text, origin, path)
	return f
}

// The line of a file in an index (the models', the symbols'): "F  path  size  mtime".
index_file_line :: proc(b: ^strings.Builder, path: string, size, mtime: i64) {
	strings.write_string(b, tcat("F\t", tsv_field(path), "\t"))
	strings.write_i64(b, size)
	strings.write_byte(b, '\t')
	strings.write_i64(b, mtime)
	strings.write_byte(b, '\n')
}

// The size and time of such a line, split at its tabs.
index_file_fields :: proc(f: []string) -> (size, mtime: i64) {
	size, _ = strconv.parse_i64(f[2])
	mtime, _ = strconv.parse_i64(f[3])
	return
}

// The index of the library files read (the libraries' entries of each).
model_index_write :: proc(files: []Index_File) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, MODEL_INDEX_HEAD)
	strings.write_byte(&b, '\n')
	// each file's entries, in their order
	of := make(map[string][dynamic]^Lib_Entry, len(files), context.temp_allocator)
	for list in lib_lists() do for &e in list {
		if e.origin != .Library && (e.origin != .Builtin || len(e.file) == 0) do continue
		if e.file not_in of do of[e.file] = make([dynamic]^Lib_Entry, context.temp_allocator)
		append(&of[e.file], &e)
	}
	written := make(map[string]bool, len(files), context.temp_allocator)
	for f in files {
		if f.size < 0 || written[f.path] do continue
		written[f.path] = true
		index_file_line(&b, f.path, f.size, f.mtime)
		entries := of[f.path] // (a copy: "for e in of[key]" crashes for a file without entries)
		for e in entries {
			pins := "=" if pins_are_ports(e) else strings.join(e.pins, " ", context.temp_allocator)
			cat := e.cat if e.stub else catalog_entry_info(e)
			strings.write_string(&b, tcat(
				"E\t", tsv_field(e.name), "\t", tsv_field(entry_display_name(e)), "\t", "1" if e.subckt else "0", "\t",
				"1" if e.rule_private else "0", "\t", tsv_field(e.model_type), "\t",
				tsv_field(e.dev), "\t", tsv_field(e.src), "\t",
				tsv_field(strings.join(e.ports, " ", context.temp_allocator)), "\t", tsv_field(pins), "\t",
				tsv_field(cat), "\n",
			))
		}
	}
	os.make_directory_all(state_dir())
	write_text(model_index_path(), strings.to_string(b))
}

// A library entry's cards, read from its file when it came from the index (with the other
// entries of that file: what one part uses is mostly beside it).
entry_load :: proc(e: ^Lib_Entry) {
	if e == nil || !e.stub do return
	file, origin := strings.clone(e.file, context.temp_allocator), e.origin
	// the file's entries no stubs before it is read: reading it looks up names (subckt_device)
	loading := make([dynamic]^Lib_Entry, context.temp_allocator)
	for list in lib_lists() do for &x in list do if x.stub && x.file == file {
		x.stub = false
		append(&loading, &x)
	}
	parsed := make([dynamic]Lib_Entry, context.temp_allocator)
	if text, ok := lib_file_text(file, origin); ok {
		context.allocator = context.temp_allocator
		parse_lib_into(&parsed, text, origin, file)
	}
	by := make(map[string]int, len(parsed), context.temp_allocator)
	for &p, i in parsed {
		k := tcat("s:" if p.subckt else "m:", p.name)
		if k not_in by do by[k] = i
	}
	// model_lib's strings with its own allocator (lib_entry_free), whatever the caller's (the
	// model catalog builds its rows in an arena)
	for x in loading {
		if k, ok := by[tcat("s:" if x.subckt else "m:", x.name)]; ok {
			x.text = strings.clone(parsed[k].text, model_lib.allocator)
		}
	}
}
