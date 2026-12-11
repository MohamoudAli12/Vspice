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

// The symbol index: of each symbol file, what the parts picker lists of its symbols (name,
// description, category, prefix, shortcut key, value, kind) and where each one's map is in
// the file. Starting, Vspice takes the symbols of an unchanged file from the index and reads a
// symbol's map when it is first drawn or used (symbol_ready): thousands of imported symbols
// start as fast as a few. A file with errors in it is read in full every time (its errors
// are shown then).
//
// state/symbol-index.txt, tab-separated lines:
//   F  path  size  mtime
//   S  name  desc  category  prefix  key  value  kind  offset  length  pins  models

SYMBOL_INDEX_HEAD :: "Vspice symbol index 2"

@(private = "file")
Sym_Index_Entry :: struct {
	name, desc, category, prefix, key, value: string,
	kind:                                     Sym_Kind,
	at:                                       [2]int,
	pins:                                     int,
	models:                                   string, // space-separated
}

@(private = "file")
Sym_Index_File :: struct {
	path:        string,
	size, mtime: i64,
	entries:     [dynamic]Sym_Index_Entry,
	from_index:  bool,
	indexed:     bool, // false: not written to the index (errors in it, or not a vector of maps)
}

Symbol_Index :: struct {
	old:   map[string]Sym_Index_File,
	files: [dynamic]Sym_Index_File,
}

// The text of each symbol file stubs were read from (symbol_ready), kept: symbols slice it.
@(private = "file")
sym_src_text: map[string]string

symbol_index_path :: proc() -> string {return path_join(state_dir(), "symbol-index.txt")}

symbol_index_begin :: proc() -> Symbol_Index {
	sx := Symbol_Index {
		old   = make(map[string]Sym_Index_File, 16, context.temp_allocator),
		files = make([dynamic]Sym_Index_File, context.temp_allocator),
	}
	clear(&sym_src_text)
	text, ok := read_text(symbol_index_path(), context.temp_allocator)
	if !ok || !strings.has_prefix(text, SYMBOL_INDEX_HEAD) do return sx
	cur: ^Sym_Index_File
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		switch {
		case len(f) == 4 && f[0] == "F":
			size, _ := strconv.parse_i64(f[2])
			mt, _ := strconv.parse_i64(f[3])
			sx.old[f[1]] = Sym_Index_File{path = f[1], size = size, mtime = mt, entries = make([dynamic]Sym_Index_Entry, context.temp_allocator)}
			cur = &sx.old[f[1]]
		case len(f) == 12 && f[0] == "S" && cur != nil:
			k, _ := strconv.parse_int(f[7])
			off, _ := strconv.parse_int(f[8])
			n, _ := strconv.parse_int(f[9])
			np, _ := strconv.parse_int(f[10])
			append(&cur.entries, Sym_Index_Entry{name = f[1], desc = f[2], category = f[3], prefix = f[4], key = f[5], value = f[6], kind = Sym_Kind(k), at = {off, n}, pins = np, models = f[11]})
		}
	}
	return sx
}

@(private = "file")
sym_field :: proc(s: string) -> string {
	if strings.index_any(s, "\t\n\r") < 0 do return s
	r, _ := strings.replace_all(s, "\t", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, "\r", " ", context.temp_allocator)
	r, _ = strings.replace_all(r, "\n", " ", context.temp_allocator)
	return r
}

// The index written again when a file was read in full, or one is gone.
symbol_index_end :: proc(sx: ^Symbol_Index) {
	changed := len(sx.files) != len(sx.old)
	for f in sx.files do if !f.from_index do changed = true
	if !changed do return
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, SYMBOL_INDEX_HEAD)
	strings.write_byte(&b, '\n')
	for f in sx.files {
		if !f.indexed do continue
		strings.write_string(&b, tcat("F\t", sym_field(f.path), "\t"))
		strings.write_i64(&b, f.size)
		strings.write_byte(&b, '\t')
		strings.write_i64(&b, f.mtime)
		strings.write_byte(&b, '\n')
		for e in f.entries {
			strings.write_string(&b, tcat("S\t", sym_field(e.name), "\t", sym_field(e.desc), "\t", sym_field(e.category), "\t", sym_field(e.prefix), "\t", sym_field(e.key), "\t", sym_field(e.value), "\t", itoa(int(e.kind)), "\t", itoa(e.at[0]), "\t", itoa(e.at[1]), "\t", itoa(e.pins), "\t", sym_field(e.models), "\n"))
		}
	}
	os.make_directory_all(state_dir())
	write_text(symbol_index_path(), strings.to_string(b))
}

// The symbols of a file into the library: from the index when the file is unchanged, else
// read. False when it cannot be read.
symbols_add_file :: proc(path: string, sx: ^Symbol_Index) -> bool {
	size, mtime: i64 = -1, -1
	if fi, err := os.stat(path, context.temp_allocator); err == nil do size, mtime = fi.size, fi.modification_time._nsec
	f := Sym_Index_File{path = path, size = size, mtime = mtime, entries = make([dynamic]Sym_Index_Entry, context.temp_allocator)}
	if ix, ok := sx.old[path]; ok && ix.size == size && ix.mtime == mtime && size >= 0 {
		for e in ix.entries {
			ms := strings.fields(e.models, context.temp_allocator)
			models := make([]string, len(ms))
			for m, i in ms do models[i] = strings.clone(m)
			symbol_add(Symbol{name = strings.clone(e.name), desc = strings.clone(e.desc), category = strings.clone(e.category), prefix = strings.clone(e.prefix), key = strings.clone(e.key), value = strings.clone(e.value), kind = e.kind, source = strings.clone(path), stub = true, src_at = e.at, pin_count = e.pins, models = models})
		}
		f.entries = ix.entries
		f.from_index, f.indexed = true, true
		append(&sx.files, f)
		return true
	}
	raw, ok := read_text(path, context.temp_allocator)
	if !ok do return false
	text := strings.clone(raw) // the symbols' strings may be slices of it
	errors := len(config_errors)
	spans, sok := edn_item_spans(text)
	// each map on its own, to know where it is; a file the scan cannot split, whole
	if sok {
		parsed := make([dynamic]Symbol, context.temp_allocator)
		for sp, idx in spans {
			m, err := edn_parse(text[sp[0]:sp[0] + sp[1]])
			if len(err) > 0 {
				sok = false
				break
			}
			s, sym_ok := symbol_from_edn(m, path, tcat(path, ", symbol ", itoa(idx + 1)))
			if !sym_ok do continue
			s.edn = strings.clone(edn_to_string(m, context.allocator))
			s.src_at = sp
			append(&parsed, s)
		}
		if sok {
			for s in parsed {
				symbol_add(s)
				append(&f.entries, Sym_Index_Entry{name = s.name, desc = s.desc, category = s.category, prefix = s.prefix, key = s.key, value = s.value, kind = s.kind, at = s.src_at, pins = len(s.pins), models = strings.join(s.models, " ", context.temp_allocator)})
			}
		} else {
			resize(&config_errors, errors)
		}
	}
	if !sok do parse_symbols(text, path)
	f.indexed = sok && len(config_errors) == errors
	append(&sx.files, f)
	return true
}

// A symbol from the index with the rest of its map read (its pins, graphics, netlist line …).
symbol_ready :: proc(s: ^Symbol) {
	if s == nil || !s.stub do return
	s.stub = false
	text, ok := sym_src_text[s.source]
	if !ok {
		raw, rok := read_text(s.source, context.temp_allocator)
		if !rok do return
		text = strings.clone(raw)
		sym_src_text[strings.clone(s.source)] = text
	}
	a, n := s.src_at[0], s.src_at[1]
	if a < 0 || a + n > len(text) do return
	m, err := edn_parse(text[a:a + n])
	if len(err) > 0 do return
	x, xok := symbol_from_edn(m, s.source, s.source)
	if !xok || x.name != s.name do return
	x.edn = strings.clone(edn_to_string(m, context.allocator))
	x.src_at = s.src_at
	s^ = x
}

// The maps of an EDN file's top-level vector: where each starts and how long it is. False
// when the text is not one vector the scan understands.
edn_item_spans :: proc(text: string) -> ([][2]int, bool) {
	out := make([dynamic][2]int, context.temp_allocator)
	i := 0
	skip :: proc(text: string, i: ^int) {
		for i^ < len(text) {
			c := text[i^]
			if c == ';' {
				for i^ < len(text) && text[i^] != '\n' do i^ += 1
			} else if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',' {
				i^ += 1
			} else do break
		}
	}
	skip(text, &i)
	if i >= len(text) || text[i] != '[' do return nil, false
	i += 1
	for {
		skip(text, &i)
		if i >= len(text) do return nil, false
		if text[i] == ']' do break
		if text[i] != '{' do return nil, false
		start, depth := i, 0
		for i < len(text) {
			c := text[i]
			switch c {
			case '"':
				i += 1
				for i < len(text) && text[i] != '"' {
					if text[i] == '\\' do i += 1
					i += 1
				}
			case ';':
				for i < len(text) && text[i] != '\n' do i += 1
				continue
			case '\\':
				i += 1 // a character literal
			case '{', '[', '(':
				depth += 1
			case '}', ']', ')':
				depth -= 1
			}
			i += 1
			if depth == 0 do break
		}
		if depth != 0 do return nil, false
		append(&out, [2]int{start, i - start})
	}
	return out[:], true
}
