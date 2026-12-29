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
import os "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import si "core:sys/info"
import "core:time"
import "core:time/timezone"

// Helpers shared by the whole app (taken from loomer / zapped).

// ---------------------------------------------------------------------------
// Engineering notation

// Parses "4.7u", "100k", "1meg", "2.2nF", "1e-6", "3.3V" ...
// SPICE style: suffixes are case-insensitive, "m" = milli, "meg" = mega.
parse_eng :: proc(s: string) -> (f64, bool) {
	t := strings.trim_space(s)
	i, is_num := scan_number(t)
	if !is_num do return 0, false
	v, ok := strconv.parse_f64(t[:i])
	if !ok do return 0, false
	rest := strings.trim_space(t[i:])
	if len(rest) == 0 do return v, true
	if rest[0] == '%' do return v * 0.01, true
	mult, _ := si_prefix(rest, true)
	return v * mult, true
}

// The scale prefix at the start of s and its length in bytes (1, 0 when there is none).
// SPICE's (spice): any case, m and M milli, meg mega, mil a thousandth of an inch. Else the
// SI symbols, M mega and m milli, k and K, and the others in either case as datasheets
// write them (U, N, P); µ and μ, and meg, either way.
si_prefix :: proc(s: string, spice: bool) -> (mult: f64, n: int) {
	if len(s) == 0 do return 1, 0
	low := strings.to_lower(s[:min(len(s), 3)], context.temp_allocator)
	switch {
	case low == "meg": return 1e6, 3
	case spice && low == "mil": return 25.4e-6, 3
	case strings.has_prefix(s, "µ") || strings.has_prefix(s, "μ"): return 1e-6, len("µ")
	}
	if !spice && s[0] == 'M' do return 1e6, 1
	if !spice && s[0] == 'f' do return 1e-15, 1 // (F is farad)
	switch low[0] {
	case 't': return 1e12, 1
	case 'g': return 1e9, 1
	case 'k': return 1e3, 1
	case 'm': return 1e-3, 1
	case 'u': return 1e-6, 1
	case 'n': return 1e-9, 1
	case 'p': return 1e-12, 1
	case 'f': if spice do return 1e-15, 1
	}
	return 1, 0
}

// Solves A·x = b (n×n, row-major) by Gaussian elimination with partial pivoting: x in b.
// A and b are overwritten. false when A is singular.
solve_linear :: proc(A, b: []f64, n: int) -> bool {
	for k in 0 ..< n {
		piv := k
		for i in k + 1 ..< n do if abs(A[i * n + k]) > abs(A[piv * n + k]) do piv = i
		if abs(A[piv * n + k]) < 1e-300 do return false
		if piv != k {
			for j in 0 ..< n do A[k * n + j], A[piv * n + j] = A[piv * n + j], A[k * n + j]
			b[k], b[piv] = b[piv], b[k]
		}
		for i in k + 1 ..< n {
			f := A[i * n + k] / A[k * n + k]
			for j in k ..< n do A[i * n + j] -= f * A[k * n + j]
			b[i] -= f * b[k]
		}
	}
	for k := n - 1; k >= 0; k -= 1 {
		s := b[k]
		for j in k + 1 ..< n do s -= A[k * n + j] * b[j]
		b[k] = s / A[k * n + k]
	}
	return true
}

// The number at the start of t: an optional sign, digits with an optional ".", an optional
// exponent ("e-6"). end: where it stops; ok false when there are no digits.
scan_number :: proc(t: string) -> (end: int, ok: bool) {
	i := 0
	if i < len(t) && (t[i] == '+' || t[i] == '-') do i += 1
	digits := false
	for i < len(t) && t[i] >= '0' && t[i] <= '9' {i += 1; digits = true}
	if i < len(t) && t[i] == '.' {
		i += 1
		for i < len(t) && t[i] >= '0' && t[i] <= '9' {i += 1; digits = true}
	}
	if !digits do return 0, false
	if i < len(t) && (t[i] == 'e' || t[i] == 'E') {
		j := i + 1
		if j < len(t) && (t[j] == '+' || t[j] == '-') do j += 1
		if j < len(t) && t[j] >= '0' && t[j] <= '9' {
			for j < len(t) && t[j] >= '0' && t[j] <= '9' do j += 1
			i = j
		}
	}
	return i, true
}

ENG_PREFIX := [?]string{"a", "f", "p", "n", "µ", "m", "", "k", "M", "G", "T"}

// A part's value without the unit its symbol writes after it: "25 °C", "25°C" or "25 C" is 25.
value_without_unit :: proc(value, unit: string) -> string {
	t := strings.trim_space(value)
	if len(unit) == 0 do return value
	for u in ([]string{unit, strings.trim_prefix(unit, "°")}) {
		if !strings.has_suffix(t, u) do continue
		n := strings.trim_space(t[:len(t) - len(u)])
		if _, ok := parse_eng(n); ok || strings.has_suffix(n, "}") do return n
	}
	return t
}

// The same with it, as the schematic shows it: a number or a parameter "25 °C", "{tamb} °C"; a
// waveform as it is.
value_with_unit :: proc(value, unit: string) -> string {
	t := value_without_unit(value, unit)
	if _, ok := parse_eng(t); len(unit) > 0 && (ok || strings.has_prefix(t, "{") && strings.has_suffix(t, "}")) {
		return tcat(t, " ", unit)
	}
	return value
}

// Formats with an SI prefix: 4.7 µH
fmt_eng :: proc(v: f64, unit := "", digits := 4, allocator := context.temp_allocator) -> string {
	if math.is_nan(v) do return "NaN"
	if math.is_inf(v) do return "inf" if v > 0 else "-inf" // (∞ is not in every font)
	if v == 0 {
		return fmt.aprintf("0 %s", unit, allocator = allocator) if len(unit) > 0 else strings.clone("0", allocator)
	}
	a := abs(v)
	e := int(math.floor(math.log10(a) / 3))
	e = clamp(e, -6, 4)
	// dB, dBV, dBA, °, °C, %: no prefix. A slope of them (dB/Hz, °/Hz) is an ordinary unit and has one.
	log_unit := (strings.has_prefix(unit, "dB") || unit == "°" || unit == DEG_C || unit == "%") &&
		!strings.contains(unit, "/") && !strings.contains(unit, "·")
	if log_unit do e = 0
	m := v / math.pow(10, f64(e * 3))
	am := abs(m)
	dec := digits - 1
	if am >= 100 do dec = digits - 3
	else if am >= 10 do dec = digits - 2
	dec = max(dec, 0)
	if e < 4 && !log_unit && math.round(am * math.pow(10, f64(dec))) >= 1000 * math.pow(10, f64(dec)) {
		e += 1
		m = v / math.pow(10, f64(e * 3))
		dec = max(digits - 1, 0)
	}
	num: string
	// (past the largest and smallest prefix: with an exponent)
	// (below 1 of a percent or of the smallest prefix: its significant digits, 0.0123 %, 0.1602 aC)
	am = abs(m)
	if am >= 1e6 || am < 1e-3 || ((unit == "%" || e == -6) && am < 1) do num = fmt.tprintf("%.*g", digits, m)
	else do num = fmt.tprintf("%.*f", dec, m)
	if strings.contains(num, ".") && !strings.contains(num, "e") {
		num = strings.trim_right(num, "0")
		num = strings.trim_right(num, ".")
	}
	p := ENG_PREFIX[e + 6]
	if len(unit) == 0 && len(p) == 0 do return strings.clone(num, allocator)
	return fmt.aprintf("%s %s%s", num, p, unit, allocator = allocator)
}

// Compact SPICE form ("4.7u", "1Meg") that parse_eng reads back.
fmt_spice :: proc(v: f64, allocator := context.temp_allocator) -> string {
	if v == 0 do return strings.clone("0", allocator)
	a := abs(v)
	e := int(math.floor(math.log10(a) / 3))
	e = clamp(e, -5, 4)
	m := v / math.pow(10, f64(e * 3))
	num := fmt.tprintf("%.6g", m)
	PFX := [?]string{"f", "p", "n", "u", "m", "", "k", "Meg", "G", "T"}
	return fmt.aprintf("%s%s", num, PFX[e + 5], allocator = allocator)
}

// ---------------------------------------------------------------------------
// Strings

tcat :: proc(parts: ..string) -> string {return strings.concatenate(parts, context.temp_allocator)}
// ASCII case only, byte for byte: the result's indices are the text's (strings.to_lower makes
// a byte that is no UTF-8 three, TI's AMC3311 crashed on that), and SPICE's names are ASCII.
lower :: proc(s: string) -> string {
	b := make([]u8, len(s), context.temp_allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		b[i] = c + 32 if c >= 'A' && c <= 'Z' else c
	}
	return string(b)
}
upper :: proc(s: string) -> string {
	b := make([]u8, len(s), context.temp_allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		b[i] = c - 32 if c >= 'a' && c <= 'z' else c
	}
	return string(b)
}
is_blank :: proc(s: string) -> bool {return len(strings.trim_space(s)) == 0}

// Whether s is a whole number: digits, after a minus sign or not ("-12", not "1.0" nor "1e3").
is_integer_text :: proc(s: string) -> bool {
	x := strings.trim_prefix(s, "-")
	if len(x) == 0 do return false
	for c in transmute([]u8)x do if c < '0' || c > '9' do return false
	return true
}
itoa :: proc(i: int) -> string {return fmt.tprintf("%d", i)}

split_lines :: proc(s: string) -> []string {
	return strings.split(unix_lines(s), "\n", context.temp_allocator)
}

// A text without line breaks cut into lines of n characters, each on a line of its own (a line
// break first): an EDN file's long base64 data.
text_lines_of :: proc(s: string, n: int) -> string {
	b := strings.builder_make(0, len(s) + len(s) / n + 2, context.temp_allocator)
	for k := 0; k < len(s); k += n {
		strings.write_byte(&b, '\n')
		strings.write_string(&b, s[k:min(k + n, len(s))])
	}
	return strings.to_string(b)
}

// The text at most n bytes long, not cut inside a character.
text_start :: proc(s: string, n: int) -> string {
	if len(s) <= n do return s
	n := n
	for n > 0 && (s[n] & 0xC0) == 0x80 do n -= 1
	return s[:n]
}

// The text with lines ending in \n alone (Windows' clipboard and files have \r\n).
unix_lines :: proc(s: string) -> string {
	t, _ := strings.replace_all(s, "\r\n", "\n", context.temp_allocator)
	return t
}

one_line :: proc(s: string) -> string {
	// Windows ends lines with \r\n: neither belongs in a one-line field
	t, _ := strings.replace_all(s, "\r\n", " ", context.temp_allocator)
	t, _ = strings.replace_all(t, "\n", " ", context.temp_allocator)
	t, _ = strings.replace_all(t, "\r", " ", context.temp_allocator)
	return strings.trim_right_space(t)
}

is_ident_start :: proc(c: u8) -> bool {return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'}
is_ident_char :: proc(c: u8) -> bool {return is_ident_start(c) || is_digit(c)}
is_digit :: proc(c: u8) -> bool {return c >= '0' && c <= '9'}

// Letters, digits and "_" only (a digit first is allowed: "1n4148").
is_identifier :: proc(t: string) -> bool {
	if len(t) == 0 do return false
	for i in 0 ..< len(t) do if !is_ident_char(t[i]) do return false
	return true
}

// A label inside a sentence: "voltage rating", but "ESR" and "VDS rating".
in_sentence :: proc(l: string) -> string {
	if len(l) == 0 || len(l) > 1 && l[1] >= 'A' && l[1] <= 'Z' do return l
	return tcat(lower(l[:1]), l[1:])
}

// A number as SPICE reads it.
num :: proc(v: f64, digits := 6) -> string {return fmt.tprintf("%.*g", digits, v)}

// The value of an enum whose name (in names) is s.
enum_from_name :: proc(names: [$E]string, s: string) -> (E, bool) {
	for n, e in names do if n == s do return e, true
	return {}, false
}

// Appends x unless the list has it already.
add_unique :: proc(list: ^[dynamic]string, x: string) {
	for y in list do if y == x do return
	append(list, x)
}

// Replaces s (a heap string) with a heap copy of v.
set_str :: proc(s: ^string, v: string) {
	if s^ == v do return
	old := s^
	s^ = strings.clone(v)
	delete(old)
}

clampf :: proc(v, lo, hi: f64) -> f64 {return max(lo, min(hi, v))}
clampf32 :: proc(v, lo, hi: f32) -> f32 {return max(lo, min(hi, v))}

// ---------------------------------------------------------------------------
// Memory

Memory_Verdict :: enum {
	Ok,
	Over_Half, // more than half of the free memory: allowed, with a warning
	Too_Much,  // more than is free: refused
}

// Whether `need` more bytes can be taken, against the memory the computer has free (Linux's
// MemAvailable, Windows' available physical memory). Ok, with free = -1, where that is not
// known (macOS gives only its total). VSPICE_FREE_MEMORY=<bytes> stands for it (tests).
memory_verdict :: proc(need: i64) -> (v: Memory_Verdict, free: i64) {
	free = -1
	if s := os.get_env("VSPICE_FREE_MEMORY", context.temp_allocator); len(s) > 0 {
		if x, ok := parse_eng(s); ok do free = i64(x)
	} else if _, f, _, _, ok := si.ram_stats(); ok && f > 0 {
		free = f
	}
	if free < 0 do return .Ok, free
	if need > free do return .Too_Much, free
	if need > free / 2 do return .Over_Half, free
	return .Ok, free
}

// A moment in the computer's time zone: "2026-12-05 19:07" (in UTC, said so, where the zone
// cannot be read).
fmt_local_time :: proc(t: time.Time) -> string {
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	zone := " UTC"
	if tz, tok := timezone.region_load("local", context.temp_allocator); tok {
		if local, lok := timezone.datetime_to_tz(dt, tz); lok {
			dt, zone = local, ""
		}
	}
	return fmt.tprintf("%04d-%02d-%02d %02d:%02d%s", dt.year, dt.month, dt.day, dt.hour, dt.minute, zone)
}

// A size in bytes: "44.4 MB", "47.6 GB".
fmt_bytes :: proc(n: i64) -> string {return fmt_eng(f64(n), "B", 3)}

// ---------------------------------------------------------------------------
// Files & paths

// A file created for a program Vspice starts to write its output to (os.create, but the child
// can use it: on Windows a file handle passes to a child only when it is inheritable, else
// what the program writes is lost).
create_for_child :: proc(path: string) -> (^os.File, os.Error) {
	return os.open(path, {.Read, .Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
}

read_text :: proc(path: string, allocator := context.allocator) -> (string, bool) {
	data, err := os.read_entire_file_from_path(path, allocator)
	return string(data), err == nil
}

read_bytes :: proc(path: string, allocator := context.allocator) -> ([]u8, bool) {
	data, err := os.read_entire_file_from_path(path, allocator)
	return data, err == nil
}

write_text :: proc(path: string, text: string) -> bool {
	dir := filepath.dir(path)
	if len(dir) > 0 && !os.exists(dir) do os.make_directory_all(dir)
	return os.write_entire_file_from_bytes(path, transmute([]u8)text) == nil
}

// write_text for a file whose old text must not be lost when the new one cannot be written (a full
// disk, a crash): written beside it, then renamed over it. The file a link points at is written,
// its permissions kept. In a folder where no file can be made: written in place.
write_text_safe :: proc(path: string, text: string) -> bool {
	p := path
	for _ in 0 ..< 16 {
		to, err := os.read_link(p, context.temp_allocator)
		if err != nil do break
		p = to if is_abs(to) else path_join(dir_name(p), to)
	}
	fi, serr := os.stat(p, context.temp_allocator)
	if serr != nil do return write_text(p, text) // a new file
	// one the user may not write stays as it is (a rename would replace it all the same)
	f, oerr := os.open(p, {.Write})
	if oerr != nil do return false
	os.close(f)
	tmp := put_tmp_name(p)
	if os.write_entire_file_from_bytes(tmp, nil) != nil do return write_text(p, text)
	defer os.remove(tmp) // when it was not renamed
	if !write_text(tmp, text) do return false
	_ = os.chmod(tmp, fi.mode)
	return rename_over(tmp, p)
}

@(private = "file")
put_tmp_name :: proc(path: string) -> string {
	// the process and the time: containers with one home folder can have the same process id
	return fmt.tprintf("%s.%d-%x%s", path, os.get_pid(), time.now()._nsec, FILE_PUT_TMP)
}

// Tried for a while: Windows keeps a file that another program has open for a moment.
@(private = "file")
rename_over :: proc(tmp, path: string) -> bool {
	for try in 0 ..< 10 {
		if os.rename(tmp, path) == nil do return true
		if try < 9 do time.sleep(20 * time.Millisecond)
	}
	return false
}

// The file with exactly this content, for the files several Vspices and simulators share: left
// alone when it has it already, else written (missing, or cut short by a full disk) under a name
// of its own and renamed, so that no one reads half of it and a program that has the old one
// open or loaded keeps that. false: it cannot be written.
file_put :: proc(path: string, text: string) -> bool {
	has :: proc(path, text: string) -> bool {
		fi, err := os.stat(path, context.temp_allocator)
		if err != nil || fi.size != i64(len(text)) do return false
		old, ok := read_text(path, context.temp_allocator)
		return ok && old == text
	}
	if has(path, text) do return true
	tmp := put_tmp_name(path)
	defer os.remove(tmp) // when it was not renamed
	if !write_text(tmp, text) do return false
	// (a file that is loaded stays: another Vspice's will do)
	return rename_over(tmp, path) || has(path, text)
}
FILE_PUT_TMP :: ".part"

file_exists :: proc(path: string) -> bool {return len(path) > 0 && os.is_file(path)}
dir_exists :: proc(path: string) -> bool {return len(path) > 0 && os.is_dir(path)}
base_name :: proc(path: string) -> string {return filepath.base(path)}
dir_name :: proc(path: string) -> string {return filepath.dir(path)}
// The folder of a file ("" for no file), temporary.
dir_of :: proc(path: string) -> string {return filepath.dir(path) if len(path) > 0 else ""}
stem_name :: proc(path: string) -> string {return filepath.stem(path)}
path_join :: proc(parts: ..string) -> string {
	r, _ := filepath.join(parts, context.temp_allocator)
	return r
}
file_ext_lower :: proc(path: string) -> string {return lower(strings.trim_prefix(filepath.ext(path), "."))}
with_ext :: proc(path, ext: string) -> string {
	e := filepath.ext(path)
	return tcat(path[:len(path) - len(e)], ".", ext)
}
is_abs :: proc(path: string) -> bool {return filepath.is_abs(path)}
home_dir :: proc() -> string {
	h, err := os.user_home_dir(context.temp_allocator)
	if err != nil do return "."
	return h
}
cwd :: proc() -> string {
	d, err := os.get_working_directory(context.temp_allocator)
	if err != nil do return "."
	return d
}
abs_path :: proc(path: string) -> string {
	if len(path) == 0 do return path
	r, err := filepath.abs(path, context.temp_allocator)
	if err != nil do return path
	return r
}

// Modification time (ns) of a file, 0 when missing.
file_mtime :: proc(path: string) -> i64 {
	_, mtime := file_size_time(path)
	return max(mtime, 0)
}

// A file's size and modification time (ns), -1 and -1 when missing.
file_size_time :: proc(path: string) -> (size, mtime: i64) {
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil do return -1, -1
	return fi.size, fi.modification_time._nsec
}

// A field of a tab-separated line: its tabs and line breaks as spaces.
tsv_field :: proc(s: string) -> string {
	if strings.index_any(s, "\t\n\r") < 0 do return s
	b := make([]u8, len(s), context.temp_allocator)
	for i in 0 ..< len(s) do b[i] = ' ' if s[i] == '\t' || s[i] == '\n' || s[i] == '\r' else s[i]
	return string(b)
}

// A word for sh, as it is.
sh_quote :: proc(s: string) -> string {
	q, _ := strings.replace_all(s, "'", `'\''`, context.temp_allocator)
	return tcat("'", q, "'")
}

// Directory listing: (dirs, files) sorted, names only; exts empty = all files.
list_dir :: proc(
	dir: string, exts: []string, show_hidden := false, follow_links := false,
) -> (dirs: [dynamic]string, files: [dynamic]string) {
	dirs = make([dynamic]string, context.temp_allocator)
	files = make([dynamic]string, context.temp_allocator)
	infos, err := os.read_directory_by_path(dir, -1, context.temp_allocator)
	if err != nil do return
	for fi in infos {
		if !show_hidden && len(fi.name) > 0 && fi.name[0] == '.' do continue
		// (a link to a folder: only where the user looks around, a walk of the folders could go round)
		if fi.type == .Directory || (follow_links && fi.type == .Symlink && dir_exists(path_join(dir, fi.name))) {
			append(&dirs, strings.clone(fi.name, context.temp_allocator))
		} else {
			e := file_ext_lower(fi.name)
			keep := len(exts) == 0
			for x in exts do if x == e do keep = true
			if keep do append(&files, strings.clone(fi.name, context.temp_allocator))
		}
	}
	sort_strings(dirs[:])
	sort_strings(files[:])
	return
}

sort_strings :: proc(a: []string) {
	Key :: struct {low, s: string}
	keys := make([]Key, len(a), context.temp_allocator)
	for s, i in a do keys[i] = {lower(s), s}
	slice.stable_sort_by(keys, proc(x, y: Key) -> bool {return x.low < y.low})
	for k, i in keys do a[i] = k.s
}

// Opens a folder or file with the system's default application.
open_external :: proc(target: string) -> bool {
	cmd: []string
	when ODIN_OS == .Windows {
		cmd = {"explorer.exe", target}
	} else when ODIN_OS == .Darwin {
		cmd = {"open", target}
	} else {
		cmd = {"xdg-open", target}
	}
	_, err := os.process_start({command = cmd})
	return err == nil
}

// Magnitude and phase (degrees) of a complex value.
abs_c :: proc(re, im: f64) -> f64 {return math.sqrt(re * re + im * im)}
phase_deg :: proc(re, im: f64) -> f64 {return math.to_degrees(math.atan2(im, re))}

sanitize :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ch in lower(s) {
		switch {
		case ch == '+': strings.write_byte(&b, 'p')
		case ch == '-': strings.write_byte(&b, 'n')
		case (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_': strings.write_rune(&b, ch)
		case: strings.write_byte(&b, '_')
		}
	}
	return strings.to_string(b)
}

// Count, mean, sample standard deviation and range of a list of numbers (a measurement over the
// runs of a Monte Carlo analysis).
Stats :: struct {
	n:                    int,
	mean, sigma, lo, hi: f64,
}

stats_of :: proc(xs: []f64) -> (s: Stats) {
	s.n = len(xs)
	if s.n == 0 do return
	s.lo, s.hi = xs[0], xs[0]
	for x in xs {
		s.mean += x
		s.lo, s.hi = min(s.lo, x), max(s.hi, x)
	}
	s.mean /= f64(s.n)
	if s.n > 1 {
		for x in xs do s.sigma += (x - s.mean) * (x - s.mean)
		s.sigma = math.sqrt(s.sigma / f64(s.n - 1))
	}
	return
}

// Where f, rising in x, passes 0 between lo and hi (the end it is past, if it does not): regula
// falsi that keeps both ends moving (Illinois).
rising_root :: proc(ctx: ^$T, lo, hi: f64, f: proc(ctx: ^T, x: f64) -> f64) -> f64 {
	lo, hi := lo, hi
	flo, fhi := f(ctx, lo), f(ctx, hi)
	if flo >= 0 do return lo
	if fhi <= 0 do return hi
	side := 0
	x := lo
	for _ in 0 ..< 100 {
		was := x
		x = (lo * fhi - hi * flo) / (fhi - flo)
		if !(x > lo && x < hi) do x = 0.5 * (lo + hi) // (rounding, or an end at infinity)
		fx := f(ctx, x)
		if fx == 0 || abs(x - was) <= 1e-13 * abs(x) || hi - lo <= 1e-13 * max(abs(lo), abs(hi)) do break
		if fx > 0 {
			hi, fhi = x, fx
			if side == 1 do flo *= 0.5
			side = 1
		} else {
			lo, flo = x, fx
			if side == -1 do fhi *= 0.5
			side = -1
		}
	}
	return x
}
