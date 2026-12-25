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
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// The layout of the EDN files Vspice writes: printed again from their structure, so that a person
// finds their way in them. What fits on a line is on one. A map that does not has a key on each
// line, its values in one column; a vector of numbers, or of short vectors of them (wires, a
// curve's points), is a table of aligned columns; any other collection has an item on each line,
// under its first. A string's line breaks are written as they are, and comments are kept, with
// the blank lines between items.

// The width of the lines of the EDN files Vspice writes.
EDN_WIDTH :: 120

// Writes an EDN file in the layout of edn_pretty; false when it cannot.
write_edn :: proc(path, text: string) -> bool {return write_text_safe(path, edn_pretty(text))}

// The EDN text laid out to lines of at most width columns, where its items allow (a line of a
// string, a long word or comment stays as it is). It reads back the same; a text it cannot read,
// or one it would change, is given back as it is.
edn_pretty :: proc(text: string, width := EDN_WIDTH) -> string {
	out, ok := edn_pretty_print(text, width)
	if !ok do return text
	// (a safeguard: the same values, or the text as it was)
	a, e1 := edn_parse_all(text, context.temp_allocator)
	b, e2 := edn_parse_all(out, context.temp_allocator)
	if len(e1) > 0 do return text
	same := len(e2) == 0 && len(a) == len(b)
	for x, i in a do if same && edn_to_string(x) != edn_to_string(b[i]) do same = false
	if !same {
		log.warnf("edn_pretty: the layout would change the values (%s); the text is kept as it is", e2)
		return text
	}
	return out
}

// The layout of edn_pretty, without its safeguard; false: the text is not EDN it can read.
edn_pretty_print :: proc(text: string, width := EDN_WIDTH) -> (out: string, ok: bool) {
	r := Pp_Reader{text = text, ok = true}
	nodes := pp_items(&r, 0)
	if !r.ok do return text, false
	for n in nodes do pp_flat(n)
	p := Pp{b = strings.builder_make(0, len(text) + len(text) / 8, context.temp_allocator), width = width}
	pp_lines(&p, nodes[:], 0, 0)
	if p.col > 0 || len(nodes) == 0 do strings.write_byte(&p.b, '\n')
	return strings.to_string(p.b), true
}

@(private = "file")
NO_FLAT :: max(int) / 4 // the width of what cannot be on one line

@(private = "file")
Pp_Kind :: enum u8 {
	Atom, // a number, keyword, symbol, character
	Text, // a string
	Comment,
	Coll,
	Tagged, // #_ or #tag, and the item it is on (its last kid; comments between them before it)
}

@(private = "file")
Pp_Node :: struct {
	kind:     Pp_Kind,
	text:     string, // as written: the atom, the string with its quotes, the comment, the opening bracket, the tag
	kids:     [dynamic]^Pp_Node,
	flat:     int, // its width on one line (NO_FLAT: it cannot be on one)
	blank:    bool, // a blank line before it
	trailing: bool, // a comment on the line of the item before it (or of its opening bracket)
}

@(private = "file")
Pp_Reader :: struct {
	text:     string,
	pos:      int,
	newlines: int, // since the item before
	ok:       bool,
}

// The items up to the closing bracket close (0: the end of the text).
@(private = "file")
pp_items :: proc(r: ^Pp_Reader, close: u8) -> [dynamic]^Pp_Node {
	list := make([dynamic]^Pp_Node, context.temp_allocator)
	for r.ok {
		pp_space(r)
		if r.pos >= len(r.text) {
			if close != 0 do r.ok = false
			return list
		}
		c := r.text[r.pos]
		if c == ']' || c == ')' || c == '}' {
			if c != close do r.ok = false
			r.pos += 1
			r.newlines = 0 // (the line breaks before a bracket are not the next item's)
			return list
		}
		blank, newlines := r.newlines >= 2, r.newlines
		n := pp_item(r)
		if n == nil do break
		n.blank = blank && len(list) > 0
		n.trailing = n.kind == .Comment && newlines == 0 // (the first: on its bracket's line)
		append(&list, n)
	}
	return list
}

@(private = "file")
pp_space :: proc(r: ^Pp_Reader) {
	for r.pos < len(r.text) {
		switch r.text[r.pos] {
		case '\n': r.newlines += 1
		case ' ', ',', '\t', '\r', '\f':
		case: return
		}
		r.pos += 1
	}
}

// The item at r.pos (not a closing bracket); nil, and r.ok false, when the text is not EDN.
@(private = "file")
pp_item :: proc(r: ^Pp_Reader) -> ^Pp_Node {
	t := r.text
	i := r.pos
	r.newlines = 0
	n := new(Pp_Node, context.temp_allocator)
	word_end :: proc(t: string, k: int) -> int {
		k := k
		for k < len(t) && !is_delim(t[k]) do k += 1
		return k
	}
	switch c := t[i]; {
	case c == ';':
		end := strings.index_byte(t[i:], '\n')
		end = len(t) if end < 0 else i + end
		n.kind, n.text = .Comment, strings.trim_right(t[i:end], " \t\r")
		r.pos = end
	case c == '"':
		k := i + 1
		for k < len(t) && t[k] != '"' do k += 2 if t[k] == '\\' else 1
		if k >= len(t) {r.ok = false; return nil}
		n.kind, n.text = .Text, t[i:k + 1]
		r.pos = k + 1
	case c == '[' || c == '(' || c == '{' || c == '#' && i + 1 < len(t) && t[i + 1] == '{':
		open := t[i:i + 2] if c == '#' else t[i:i + 1]
		r.pos = i + len(open)
		n.kind, n.text = .Coll, open
		n.kids = pp_items(r, ']' if c == '[' else ')' if c == '(' else '}')
	case c == '#' && i + 1 < len(t) && t[i + 1] != '#':
		// #_ and #tag: on the item after them
		end := i + 2 if t[i + 1] == '_' else word_end(t, i + 1)
		r.pos = end
		n.kind, n.text = .Tagged, t[i:end]
		n.kids = make([dynamic]^Pp_Node, context.temp_allocator)
		for {
			pp_space(r)
			if r.pos >= len(t) || strings.index_byte("])}", t[r.pos]) >= 0 {r.ok = false; return nil}
			kid := pp_item(r)
			if kid == nil do return nil
			append(&n.kids, kid)
			if kid.kind != .Comment do break
		}
	case c == '\\':
		// a character, which may be a delimiter: \(
		size := 0
		if i + 1 < len(t) do _, size = utf8.decode_rune_in_string(t[i + 1:])
		if size == 0 {r.ok = false; return nil}
		n.kind, n.text = .Atom, t[i:word_end(t, i + 1 + size)]
		r.pos = i + len(n.text)
	case:
		n.kind, n.text = .Atom, t[i:word_end(t, i)]
		if len(n.text) == 0 {r.ok = false; return nil}
		r.pos = i + len(n.text)
	}
	return n
}

// Its width on one line, kept in it with its items'.
@(private = "file")
pp_flat :: proc(n: ^Pp_Node) -> int {
	switch n.kind {
	case .Atom: n.flat = utf8.rune_count_in_string(n.text)
	case .Text: n.flat = NO_FLAT if pp_lined(n.text) else utf8.rune_count_in_string(n.text)
	case .Comment: n.flat = NO_FLAT
	case .Tagged:
		w := len(n.text) + 1
		for k in n.kids do w = min(w + pp_flat(k), NO_FLAT)
		n.flat = w
	case .Coll:
		if n.text == "{" {
			// a blank line goes before a key, not between it and its value
			for e in pp_entries(n.kids[:]) {
				if e.value != nil do e.value.blank = false
				for x in e.between do x.blank = false
			}
		}
		w := len(n.text) + 1 + max(len(n.kids) - 1, 0)
		for k in n.kids do w = min(w + pp_flat(k), NO_FLAT)
		for k in n.kids do if k.blank do w = NO_FLAT // (its blank lines kept)
		n.flat = w
	}
	return n.flat
}

// Whether a string has line breaks.
@(private = "file")
pp_lined :: proc(s: string) -> bool {return strings.contains(s, "\\n") || strings.contains_rune(s, '\n')}

@(private = "file")
Pp :: struct {
	b:       strings.Builder,
	col:     int,
	width:   int,
	comment: bool, // the line ends in a comment: nothing more on it
	tail:    int, // the brackets that will close on the line after the item printed
}

@(private = "file")
pp_write :: proc(p: ^Pp, s: string) {
	strings.write_string(&p.b, s)
	p.col += utf8.rune_count_in_string(s)
}

@(private = "file")
pp_pad :: proc(p: ^Pp, n: int) {
	for _ in 0 ..< n do strings.write_byte(&p.b, ' ')
	p.col += max(n, 0)
}

@(private = "file")
pp_newline :: proc(p: ^Pp, indent: int, blank := false) {
	strings.write_string(&p.b, "\n\n" if blank else "\n")
	p.col, p.comment = 0, false
	pp_pad(p, indent)
}

@(private = "file")
pp_close :: proc(open: string) -> string {return "]" if open == "[" else ")" if open == "(" else "}"}

@(private = "file")
pp_print :: proc(p: ^Pp, n: ^Pp_Node) {
	switch n.kind {
	case .Atom: pp_write(p, n.text)
	case .Comment:
		pp_write(p, n.text)
		p.comment = true
	case .Text:
		// its line breaks as they are
		k := 0
		for k < len(n.text) {
			c := n.text[k]
			if c == '\\' && k + 1 < len(n.text) && n.text[k + 1] == 'n' {
				strings.write_byte(&p.b, '\n')
				p.col = 0
				k += 2
			} else if c == '\n' {
				strings.write_byte(&p.b, '\n')
				p.col = 0
				k += 1
			} else {
				m := 2 if c == '\\' && k + 1 < len(n.text) else 1
				strings.write_string(&p.b, n.text[k:k + m])
				if c & 0xc0 != 0x80 do p.col += 1
				k += m
			}
		}
	case .Tagged:
		start := p.col
		pp_write(p, n.text)
		for k in n.kids {
			if p.comment do pp_newline(p, start)
			else do pp_write(p, " ")
			pp_print(p, k)
		}
	case .Coll:
		if n.flat + p.tail <= p.width - p.col {
			pp_write_flat(p, n)
			return
		}
		pp_write(p, n.text)
		inner, ends := p.col, p.tail + 1
		switch {
		case len(n.kids) == 0:
		case n.text == "{": pp_map(p, n.kids[:], inner, ends)
		case !pp_table(p, n.kids[:], inner, ends): pp_lines(p, n.kids[:], inner, ends)
		}
		// (after a comment: the bracket under its opening one)
		if p.comment do pp_newline(p, inner - len(n.text))
		pp_write(p, pp_close(n.text))
	}
}

@(private = "file")
pp_write_flat :: proc(p: ^Pp, n: ^Pp_Node) {
	switch n.kind {
	case .Coll:
		pp_write(p, n.text)
		for k, i in n.kids {
			if i > 0 do pp_write(p, " ")
			pp_write_flat(p, k)
		}
		pp_write(p, pp_close(n.text))
	case .Tagged:
		pp_write(p, n.text)
		pp_write(p, " ")
		pp_write_flat(p, n.kids[len(n.kids) - 1]) // (on one line: no comments)
	case .Atom, .Text, .Comment: pp_print(p, n)
	}
}

// Each item on a line of its own, at column indent; a comment that was on the line of the item
// before it stays there. ends: the brackets that close after the last.
@(private = "file")
pp_lines :: proc(p: ^Pp, kids: []^Pp_Node, indent, ends: int) {
	if pp_map_table(p, kids, indent, ends) do return
	for k, i in kids {
		pp_next(p, k, i, indent)
		p.tail = ends if i == len(kids) - 1 else 0
		pp_print(p, k)
	}
}

// The start of a collection's item i: a line of its own, but for the first (after the opening
// bracket) and for a comment that was on the line of what is before it.
@(private = "file")
pp_next :: proc(p: ^Pp, k: ^Pp_Node, i, indent: int) {
	switch {
	case k.trailing && !p.comment: if i > 0 do pp_write(p, " ")
	case i > 0 || k.kind == .Comment: if p.col > 0 do pp_newline(p, indent, k.blank)
	}
}

// A map's keys, each on a line of its own, and their values in one column (past a key much
// longer than the others: after it).
@(private = "file")
pp_map :: proc(p: ^Pp, kids: []^Pp_Node, indent, ends: int) {
	MAX_KEY :: 24
	entries := pp_entries(kids)
	key_w := 0
	for e in entries do if e.value != nil && e.key.flat <= MAX_KEY do key_w = max(key_w, e.key.flat)
	for e, i in entries {
		pp_next(p, e.key, i, indent)
		last := i == len(entries) - 1
		p.tail = ends if last && e.value == nil else 0
		pp_print(p, e.key)
		// what is between it and its value after it, the value in the values' column (under it,
		// after a comment)
		at := indent + key_w + 1 if e.key.flat <= key_w else p.col + 1
		for x, j in e.between {
			if p.comment || p.col + 1 + x.flat > p.width do pp_newline(p, at)
			else do pp_write(p, " ")
			p.tail = ends if last && e.value == nil && j == len(e.between) - 1 else 0
			pp_print(p, x)
		}
		if e.value == nil do continue
		p.tail = ends if last else 0
		switch {
		case p.comment: pp_newline(p, at)
		case len(e.between) > 0:
			if p.col + 1 + e.value.flat + p.tail > p.width do pp_newline(p, at)
			else do pp_write(p, " ")
		case: pp_pad(p, at - p.col)
		}
		pp_print(p, e.value)
	}
}

@(private = "file")
Pp_Entry :: struct {
	key, value: ^Pp_Node, // (a comment or left-out item alone: in key, with no value)
	between:    []^Pp_Node, // comments and left-out items between them
}

// A map's items as keys and values: comments and left-out items (#_) are neither.
@(private = "file")
pp_entries :: proc(kids: []^Pp_Node) -> []Pp_Entry {
	out := make([dynamic]Pp_Entry, context.temp_allocator)
	i := 0
	for i < len(kids) {
		if pp_single(kids[i]) {
			append(&out, Pp_Entry{key = kids[i]})
			i += 1
			continue
		}
		e := Pp_Entry{key = kids[i]}
		i += 1
		from := i
		for i < len(kids) && pp_single(kids[i]) do i += 1
		e.between = kids[from:i]
		if i < len(kids) {
			e.value = kids[i]
			i += 1
		}
		append(&out, e)
	}
	return out[:]
}

// A vector of words, or of short vectors of them of one length (wires, a curve's points), as a
// table: cells of one width, as many on a line as fit, their columns aligned (numbers to the
// right when all of a column's are whole). false: the items are not such.
@(private = "file")
pp_table :: proc(p: ^Pp, kids: []^Pp_Node, indent, ends: int) -> bool {
	MAX_WORD :: 32
	MAX_TUPLE :: 8
	if len(kids) < 2 do return false
	word :: proc(n: ^Pp_Node) -> bool {
		return (n.kind == .Atom || n.kind == .Text) && n.flat <= MAX_WORD && !n.blank && !n.trailing
	}
	// where a number's point is (its end: none)
	point :: proc(s: string) -> int {
		dot := strings.index_byte(s, '.')
		return len(s) if dot < 0 else dot
	}
	tuple := kids[0].kind == .Coll
	n := len(kids[0].kids) if tuple else 1
	if tuple && (n == 0 || n > MAX_TUPLE) do return false
	for k in kids {
		if k.blank do return false
		if tuple {
			if k.kind != .Coll || k.text != kids[0].text || len(k.kids) != n do return false
			for x in k.kids do if !word(x) do return false
		} else if !word(k) do return false
	}
	// the columns: their widths; whole numbers to the right, decimals by their points
	Column :: struct {
		width, ints, fracs: int,
		whole, decimal:     bool,
	}
	cols := make([]Column, n, context.temp_allocator)
	for &c in cols do c.whole, c.decimal = true, true
	for k in kids do for j in 0 ..< n {
		x := k.kids[j] if tuple else k
		c := &cols[j]
		c.width = max(c.width, x.flat)
		if !is_integer_text(x.text) do c.whole = false
		if _, ok := strconv.parse_f64(x.text); !ok || x.kind != .Atom || strings.contains_any(x.text, "eE") {
			c.decimal = false
		}
		dot := point(x.text)
		c.ints, c.fracs = max(c.ints, dot), max(c.fracs, len(x.text) - dot)
	}
	for &c in cols do if c.decimal && !c.whole do c.width = c.ints + c.fracs
	cell := n - 1
	for c in cols do cell += c.width
	if tuple do cell += len(kids[0].text) + 1
	per := (p.width - indent + 1) / (cell + 1)
	if per < 1 || cell + ends > p.width - indent do return false
	// the last line with room for the brackets after it: one cell less there, on a line of its own
	rest := len(kids) % per
	if rest == 0 do rest = per
	alone := rest * (cell + 1) - 1 + ends > p.width - indent
	for k, i in kids {
		if i > 0 {
			if i % per == 0 || alone && i == len(kids) - 1 do pp_newline(p, indent)
			else do pp_write(p, " ")
		}
		last := i == len(kids) - 1 || (i + 1) % per == 0 || alone && i == len(kids) - 2
		if tuple do pp_write(p, k.text)
		after := 0 // the padding of a left-aligned last column: after the bracket
		for j in 0 ..< n {
			x := k.kids[j] if tuple else k
			if j > 0 do pp_write(p, " ")
			c := cols[j]
			before, gap := 0, c.width - x.flat // the spaces before it, and after
			switch {
			case c.whole: before, gap = gap, 0
			case c.decimal:
				before = c.ints - point(x.text)
				gap -= before
			}
			pp_pad(p, before)
			pp_write(p, x.text)
			if j < n - 1 do pp_pad(p, gap)
			else do after = gap
		}
		if tuple do pp_write(p, pp_close(k.text))
		if !last do pp_pad(p, after) // (no spaces at the end of a line)
	}
	return true
}

// Maps each on a line of their own, as a table: the keys at least half of them have each in a
// column of its own, as many as fit, a map without one a gap there; their other keys after them.
// A map with another key before one of the table's, or too long with them aligned, is as it would
// be alone. false: the items are not maps that can be on one line, with their keys in one order,
// two columns and two thirds of them in the table.
@(private = "file")
pp_map_table :: proc(p: ^Pp, kids: []^Pp_Node, indent, ends: int) -> bool {
	if len(kids) < 2 do return false
	avail := p.width - indent
	for k in kids {
		if k.kind != .Coll || k.text != "{" || k.blank || len(k.kids) % 2 != 0 do return false
		for x, i in k.kids do if i % 2 == 0 && x.kind != .Atom || pp_single(x) do return false
	}
	// the keys: each where it first comes, after the key before it in that map
	Column :: struct {
		key:               string,
		key_w, val, count: int,
	}
	all := make([dynamic]Column, context.temp_allocator)
	find :: proc(cols: []Column, key: string) -> int {
		for c, i in cols do if c.key == key do return i
		return -1
	}
	for k in kids {
		at := -1
		for i := 0; i < len(k.kids); i += 2 {
			key := k.kids[i]
			j := find(all[:], key.text)
			if j < 0 {
				j = at + 1
				inject_at(&all, j, Column{key = key.text, key_w = key.flat})
			}
			at = j
			if k.flat < avail do all[j].val = max(all[j].val, k.kids[i + 1].flat) // (one alone: any width)
			all[j].count += 1
		}
	}
	// the table's: those of half the maps, and those a map has before one of them; as many as fit
	use := make([]bool, len(all), context.temp_allocator)
	for c, j in all do use[j] = c.count * 2 >= len(kids)
	cols := make([dynamic]Column, context.temp_allocator)
	for {
		clear(&cols)
		w := 1
		for c, j in all do if use[j] {
			if w + c.key_w + 1 + c.val + 1 > avail do break
			w += c.key_w + 1 + c.val + 1
			append(&cols, c)
		}
		more := false
		for k in kids {
			// its keys before its last of the table
			last := -1
			for i := 0; i < len(k.kids); i += 2 do if find(cols[:], k.kids[i].text) >= 0 do last = i
			for i := 0; i < last; i += 2 {
				j := find(all[:], k.kids[i].text)
				if !use[j] {use[j] = true; more = true}
			}
		}
		if !more do break
	}
	if len(cols) < 2 do return false
	// in one order in every map
	for k in kids {
		at := -1
		for i := 0; i < len(k.kids); i += 2 {
			j := find(cols[:], k.kids[i].text)
			if j < 0 do continue
			if j <= at do return false
			at = j
		}
	}
	// the table apart, then in p when most of the maps are in it
	q := Pp{b = strings.builder_make(context.temp_allocator), col = p.col, width = p.width, comment = p.comment}
	alone := 0
	for k, row in kids {
		pp_next(&q, k, row, indent)
		row_start, col0 := len(q.b.buf), q.col
		pp_write(&q, "{")
		at, pad, ok := 0, 0, true
		for i := 0; i < len(k.kids); i += 2 {
			key, val := k.kids[i], k.kids[i + 1]
			j := find(cols[:], key.text)
			if j < 0 && at < len(cols) && pp_has_key(k, cols[at:]) {ok = false; break}
			if j >= 0 do for g in at ..< j do pad += cols[g].key_w + 1 + cols[g].val + 1
			pp_pad(&q, pad + (0 if i == 0 else 1))
			pp_write(&q, key.text)
			pp_write(&q, " ")
			pp_write_flat(&q, val)
			pad = 0
			if j >= 0 {
				pad = cols[j].val - val.flat
				at = j + 1
			}
		}
		pp_write(&q, "}")
		tail := ends if row == len(kids) - 1 else 0
		if !ok || k.flat + tail > avail || q.col - col0 + tail > avail {
			resize(&q.b.buf, row_start)
			q.col = col0
			q.tail = tail
			pp_print(&q, k)
			alone += 1
		}
	}
	if alone * 3 > len(kids) do return false
	strings.write_string(&p.b, strings.to_string(q.b))
	p.col, p.comment = q.col, q.comment
	return true
}

// Whether a map has one of the keys of these columns (pp_map_table).
@(private = "file")
pp_has_key :: proc(k: ^Pp_Node, cols: []$T) -> bool {
	for i := 0; i < len(k.kids); i += 2 do for c in cols do if c.key == k.kids[i].text do return true
	return false
}

// Whether an item of a map stands alone: a comment or an item left out (#_), no key nor value.
@(private = "file")
pp_single :: proc(n: ^Pp_Node) -> bool {return n.kind == .Comment || n.kind == .Tagged && n.text == "#_"}

