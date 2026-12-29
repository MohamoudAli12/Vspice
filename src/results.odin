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
import "core:math"
import "core:strconv"
import "core:strings"

// Results files the waveform viewer opens by themselves, without a schematic: a simulator's raw
// file (ngspice, Xyce, VACASK, LTspice's ASCII export; binary or ASCII), or a table of numbers
// (CSV, TSV, LTspice's "Export data as text"), as a run that has finished.

RESULT_EXTS := []string{"raw", "csv", "tsv", "txt"}

results_file :: proc(path: string) -> bool {
	e := file_ext_lower(path)
	for x in RESULT_EXTS do if e == x do return true
	return false
}

// Reads a results file into r (freed first) as a finished run; err: why it could not be read
// (r.state .Failed, r.message the same).
results_read :: proc(r: ^Run, path: string) -> (err: string) {
	run_free(r)
	r.dir = strings.clone(dir_name(path))
	r.sim_name = strings.clone(base_name(path))
	r.plots = make([dynamic]Plot)
	if file_ext_lower(path) == "raw" {
		plots, rerr := raw_read(path)
		if len(rerr) > 0 && len(plots) == 0 do err = rerr
		else {
			if len(rerr) > 0 do append(&r.warnings, strings.clone(rerr))
			plots_split_sweeps(&plots)
			plots_tidy(&plots, .Spice)
			append(&r.plots, ..plots[:])
		}
		delete(plots)
	} else {
		text, ok := read_text(path, context.temp_allocator)
		if !ok do err = fmt.tprintf("cannot read %s", path)
		else {
			p, terr := results_table_parse(text, path)
			if len(terr) > 0 do err = tcat(base_name(path), ": ", terr)
			else do append(&r.plots, p)
		}
	}
	if len(err) == 0 && len(r.plots) == 0 do err = tcat(base_name(path), " has no results in it")
	if len(err) > 0 {
		r.state = .Failed
		set_str(&r.message, err)
		return
	}
	r.state = .Done
	set_str(&r.message, fmt.tprintf("%s: %d plot%s", base_name(path), len(r.plots), "" if len(r.plots) == 1 else "s"))
	return
}

// A table of numbers as a plot: a column per vector, the first the sweep (time, frequency …).
// Its rows as table_rows reads them; a first row that is not all numbers names the columns. A complex column
// is written as LTspice writes one, "(-3.01dB,-45°)" or "(0.5,-0.5)", or as two columns: "mag(X)" and "ph(X)"
// (Vspice's Export CSV of all vectors: magnitude, phase in degrees) or "X" and "ph(X)" (the
// viewer's Export CSV of an AC trace: dB, phase). Strings and arrays in context.allocator.
results_table_parse :: proc(text, path: string) -> (p: Plot, err: string) {
	rows := table_rows(text)
	if len(rows) == 0 do return {}, "empty"
	head := rows[0].cells
	names := make([dynamic]string, context.temp_allocator)
	start := 0
	named := false
	for c in head do if _, _, ok := table_number(c); !ok do named = true
	if named {
		for c in head do append(&names, strings.trim(c, "\"' "))
		start = 1
	} else {
		for _, k in head do append(&names, "x" if k == 0 else fmt.tprintf("col%d", k + 1))
	}
	n := len(names)
	if n < 2 do return {}, "a table needs two columns at least: the sweep, then a value"
	re := make([][dynamic]f64, n, context.temp_allocator)
	im := make([][dynamic]f64, n, context.temp_allocator)
	cplx := make([]bool, n, context.temp_allocator)
	for &a in re do a = make([dynamic]f64, context.temp_allocator)
	for &a in im do a = make([dynamic]f64, context.temp_allocator)
	for ri in start ..< len(rows) {
		cells := rows[ri].cells
		if len(cells) > n do return {}, fmt.tprintf("line %d has %d cells, the header %d", rows[ri].line, len(cells), n)
		for k in 0 ..< n {
			a, b, isc := math.nan_f64(), 0.0, false
			if k < len(cells) && len(strings.trim_space(cells[k])) > 0 {
				ok: bool
				a, b, ok = table_number(cells[k])
				if !ok {
					return {}, fmt.tprintf(
						"line %d: \"%s\" is not a number", rows[ri].line, strings.trim_space(cells[k]),
					)
				}
				isc = strings.has_prefix(strings.trim_space(cells[k]), "(")
			}
			if k == 0 && math.is_nan(a) do return {}, fmt.tprintf("line %d has no sweep value", rows[ri].line)
			if isc do cplx[k] = true
			append(&re[k], a)
			append(&im[k], b)
		}
	}
	npts := len(re[0])
	if npts == 0 do return {}, "no rows of numbers"
	// columns written as magnitude and phase: one complex vector
	pair_of := make([]int, n, context.temp_allocator) // the phase column that goes with column k (0: none)
	used := make([]bool, n, context.temp_allocator)
	for k in 1 ..< n - 1 {
		base, db := table_mag_name(names[k])
		if !strings.equal_fold(names[k + 1], tcat("ph(", base, ")")) do continue
		pair_of[k] = k + 1
		used[k + 1] = true
		for i in 0 ..< npts {
			m := re[k][i]
			if db do m = math.pow(10, m / 20)
			ph := math.to_radians(re[k + 1][i])
			re[k][i], im[k][i] = m * math.cos(ph), m * math.sin(ph)
		}
		cplx[k] = true
		names[k] = base
	}
	complex := false
	for k in 1 ..< n do if cplx[k] && !used[k] do complex = true
	p.file = strings.clone(path)
	p.title = strings.clone(base_name(path))
	p.complex = complex
	p.npoints = npts
	p.vecs = make([dynamic]Vec)
	x := lower(names[0])
	switch {
	case x == "time" || x == "t" || strings.has_prefix(x, "time"):
		p.name = strings.clone("Transient Analysis")
	case strings.has_prefix(x, "freq") || x == "f" || complex:
		p.name = strings.clone("AC Analysis")
	case:
		p.name = strings.clone("DC transfer characteristic")
	}
	for k in 0 ..< n {
		if used[k] do continue
		name, u, mult := column_unit(names[k])
		v := Vec{name = strings.clone(name)}
		if len(u) == 0 do u = guess_unit(names[k], "")
		if len(u) == 0 && k == 0 && strings.has_prefix(x, "freq") do u = "Hz"
		v.unit = strings.clone(u)
		v.re = make([]f64, npts)
		for val, i in re[k] do v.re[i] = val * mult
		if complex {
			v.im = make([]f64, npts)
			if cplx[k] do for val, i in im[k] do v.im[i] = val * mult
		}
		append(&p.vecs, v)
	}
	return
}

// A column's unit written in its header after its name, "Frequency (GHz)", "Vout (mV)": the
// name without it, the base unit and the factor to it (Hz, 1e9). A unit that is not an SI one
// with an optional prefix stays in the name ("|S11| (dB)"; "V(out)" has no space): unit "", 1.
column_unit :: proc(header: string) -> (name, unit: string, mult: f64) {
	name, mult = header, 1
	h := strings.trim_space(header)
	if !strings.has_suffix(h, ")") do return
	open := strings.last_index(h, " (")
	if open < 0 do return
	inner := strings.trim_space(h[open + 2:len(h) - 1])
	for base in ([]string{"Hz", "s", "V", "A", "W", "F", "H", "Ω"}) {
		if !strings.has_suffix(inner, base) do continue
		pre := inner[:len(inner) - len(base)]
		m, n := si_prefix(pre, false)
		if n != len(pre) do continue
		return strings.trim_space(h[:open]), base, m
	}
	return
}

// A row of a table of numbers: its cells, and its line in the text (from 1).
Table_Row :: struct {
	cells: []string,
	line:  int,
}

// The rows of a table of numbers (a CSV file, points pasted from WebPlotDigitizer …): cells
// separated by tabs, semicolons, commas or spaces, the first of these its first row has; with tabs
// or semicolons a comma is a decimal point (1,5;2,3). Quotes and LTspice's "(re,im)" stay whole.
// Blank lines and comments (# or ;) are left out. In the temp allocator.
table_rows :: proc(text: string) -> []Table_Row {
	rows := make([dynamic]Table_Row, context.temp_allocator)
	sep: u8 = 0
	for l, i in strings.split_lines(text, context.temp_allocator) {
		t := strings.trim_space(l)
		if len(t) == 0 || t[0] == '#' || t[0] == ';' do continue
		if sep == 0 do sep = table_separator(t)
		cells := table_cells(t, sep)
		if sep == ';' || sep == '\t' do for &c in cells do c = decimal_comma_read(c)
		append(&rows, Table_Row{cells = cells, line = i + 1})
	}
	return rows[:]
}

// A cell with its decimal comma as a point: "1,5" as "1.5". Others as they are: a name ("V(a,b)"),
// LTspice's "(re,im)", a number with a point already.
@(private = "file")
decimal_comma_read :: proc(cell: string) -> string {
	if strings.count(cell, ",") != 1 || strings.contains_any(cell, "(.") do return cell
	s, _ := strings.replace_all(cell, ",", ".", context.temp_allocator)
	return s
}

// The cell separator of a table, from its first row.
@(private = "file")
table_separator :: proc(row: string) -> u8 {
	if strings.index_byte(row, '\t') >= 0 do return '\t'
	// semicolons first: with them a comma is a decimal point
	if strings.index_byte(row, ';') >= 0 do return ';'
	depth := 0
	for i in 0 ..< len(row) {
		switch row[i] {
		case '(': depth += 1
		case ')': depth -= 1
		case ',': if depth == 0 do return ','
		}
	}
	return ' '
}

// The cells of a row: quotes and LTspice's "(re,im)" kept whole; ' ' splits at any run of spaces.
@(private = "file")
table_cells :: proc(row: string, sep: u8) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	depth, start := 0, 0
	quoted := false
	for i in 0 ..< len(row) {
		ch := row[i]
		switch {
		case ch == '"': quoted = !quoted
		case quoted:
		case ch == '(': depth += 1
		case ch == ')': depth -= 1
		case depth == 0 && (ch == sep || (sep == ' ' && ch == '\t')):
			if sep != ' ' || i > start do append(&out, row[start:i])
			start = i + 1
		}
	}
	if start < len(row) || sep != ' ' do append(&out, row[start:])
	return out[:]
}

// A cell's value: a number ("1.5e-3", "2.2k"), or a complex one as LTspice writes it,
// "(-3.01dB,-45°)" (magnitude in dB, phase in degrees) or "(0.5,-0.5)" (real, imaginary).
@(private = "file")
table_number :: proc(cell: string) -> (re, im: f64, ok: bool) {
	t := strings.trim(strings.trim_space(cell), "\"")
	if strings.has_prefix(t, "(") && strings.has_suffix(t, ")") {
		parts := strings.split(t[1:len(t) - 1], ",", context.temp_allocator)
		if len(parts) != 2 do return
		a := strings.trim_space(parts[0])
		b := strings.trim_space(parts[1])
		polar := strings.has_suffix(lower(a), "db")
		if polar do a = a[:len(a) - 2]
		b = strings.trim_suffix(strings.trim_suffix(b, "°"), "deg")
		x, xok := table_real(a)
		y, yok := table_real(b)
		if !xok || !yok do return
		if !polar do return x, y, true
		m := math.pow(10, x / 20)
		ph := math.to_radians(y)
		return m * math.cos(ph), m * math.sin(ph), true
	}
	re, ok = table_real(t)
	return
}

@(private = "file")
table_real :: proc(s: string) -> (f64, bool) {
	if v, ok := strconv.parse_f64(s); ok do return v, true
	return parse_eng(s)
}

// The vector a magnitude column is of: "mag(X)" X (linear), else the name itself (in dB, as the
// viewer exports an AC trace).
@(private = "file")
table_mag_name :: proc(name: string) -> (base: string, db: bool) {
	if strings.has_prefix(lower(name), "mag(") && strings.has_suffix(name, ")") do return name[4:len(name) - 1], false
	return name, true
}
