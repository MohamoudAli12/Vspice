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
import "core:strconv"
import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"

// LTspice .asc import. Parts of LTspice's standard library map to Vspice symbols with the
// same pin positions; other symbols are kept as placeholders (drawn as "? name"), which stop a
// run until they are replaced.

ASC_SYMBOLS := [?][2]string {
	{"res", "res"}, {"res2", "res"}, {"cap", "cap"}, {"polcap", "polcap"}, {"ind", "ind"}, {"ind2", "ind"},
	{"diode", "diode"}, {"zener", "zener"}, {"schottky", "schottky"}, {"led", "led"},
	{"voltage", "voltage"}, {"current", "current"}, {"bv", "bv"}, {"bi", "bi"}, {"bi2", "bi"},
	{"e", "e"}, {"e2", "e"}, {"g", "g"}, {"g2", "g"},
	{"npn", "npn"}, {"npn2", "npn"}, {"pnp", "pnp"}, {"pnp2", "pnp"},
	{"nmos", "nmos"}, {"pmos", "pmos"}, {"opamp", "opamp"}, {"sw", "sw"},
	// the level comes from the SpiceModel attribute (level.1, level.2 …): asc_uopamp
	{"universalopamp2", "uopamp2"}, {"universalopamp", "uopamp2"},
}

// LTspice draws pnp and pmos with the same pinout as npn and nmos (collector / drain at the
// top); Vspice's have the emitter / source at the top. Upside down they match pin for pin, so
// these are placed flipped vertically about the middle of the part (y = ASC_FLIP_H / 2).
ASC_FLIPPED := [?]string{"pnp", "pmos"}
ASC_FLIP_H :: 96

// LTspice writes UTF-16 LE (with or without BOM), plain 8-bit text, or (from version 24) UTF-8.
decode_text :: proc(data: []u8) -> string {
	if len(data) >= 2 && ((data[0] == 0xFF && data[1] == 0xFE) || (len(data) > 3 && data[1] == 0 && data[3] == 0)) {
		start := 2 if data[0] == 0xFF else 0
		n := (len(data) - start) / 2
		u := make([]u16, n, context.temp_allocator)
		for i in 0 ..< n do u[i] = u16(data[start + 2 * i]) | u16(data[start + 2 * i + 1]) << 8
		buf := make([]u8, n * 4, context.temp_allocator)
		k := utf16.decode_to_utf8(buf, u)
		return string(buf[:k])
	}
	return utf8_text(string(data))
}

// A file's text in UTF-8: the bytes that are not are taken for Latin-1 (µ, °, é), as older editors
// write it, also in a file that is UTF-8 otherwise.
utf8_text :: proc(text: string) -> string {
	if t := strings.trim_prefix(text, "\ufeff"); utf8.valid_string(t) do return t
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(text); {
		r, n := utf8.decode_rune_in_string(text[i:])
		if r == utf8.RUNE_ERROR && n == 1 do r = rune(text[i])
		strings.write_rune(&b, r)
		i += n
	}
	return strings.to_string(b)
}

asc_import :: proc(data: []u8) -> (s: Schematic, warnings: [dynamic]string, err: string) {
	text := decode_text(data)
	warnings = make([dynamic]string, context.temp_allocator)
	if !strings.has_prefix(strings.trim_space(text), "Version") {
		return {}, warnings, "not an LTspice schematic (no \"Version\" line)"
	}
	s.comps = make([dynamic]Comp)
	s.wires = make([dynamic]Wire)
	s.flags = make([dynamic]Flag)
	s.texts = make([dynamic]Text)
	cur := -1 // index of the part that SYMATTR lines belong to
	skipped := make(map[string]int, 8, context.temp_allocator)
	num :: proc(s: string) -> i32 {
		v, _ := strconv.parse_int(s)
		return i32(v)
	}
	for raw_line in split_lines(text) {
		line := strings.trim_right_space(raw_line)
		f := strings.fields(line, context.temp_allocator)
		if len(f) == 0 do continue
		switch f[0] {
		case "WIRE":
			if len(f) >= 5 do append(&s.wires, Wire{a = {num(f[1]), num(f[2])}, b = {num(f[3]), num(f[4])}})
			cur = -1
		case "FLAG":
			if len(f) >= 4 {
				append(&s.flags, Flag{name = strings.clone(net_label_name(f[3])), pos = {num(f[1]), num(f[2])}})
			}
			cur = -1
		case "IOPIN":
			// the label before it, on the same point, is a port
			if len(f) >= 4 && len(s.flags) > 0 {
				p := &s.flags[len(s.flags) - 1]
				if p.pos == {num(f[1]), num(f[2])} {
					p.port = .In if f[3] == "In" else .Out if f[3] == "Out" else .Inout
				}
			}
			cur = -1
		case "SYMBOL":
			cur = -1
			if len(f) < 5 do continue
			lt := lower(f[1])
			if i := strings.last_index_any(lt, "\\/"); i >= 0 do lt = lt[i + 1:]
			mapped := ""
			for m in ASC_SYMBOLS do if m[0] == lt do mapped = m[1]
			if len(mapped) == 0 || symbol_find(mapped) == nil {
				// kept under LTspice's symbol name: the circuit does not run without it (the
				// netlist's "unknown symbol" error), also once saved, until it is replaced
				// LTspice writes the folder's "\" twice: "PowerProducts\\LT8648S"
				name, _ := strings.replace_all(f[1], "\\\\", "\\", context.temp_allocator)
				skipped[name] += 1
				append(&s.comps, Comp{
					sym = strings.clone(name), pos = {num(f[2]), num(f[3])}, attrs = make([dynamic]Attr),
				})
				cur = len(s.comps) - 1
				continue
			}
			o := f[4]
			mirror := len(o) > 0 && o[0] == 'M'
			deg, _ := strconv.parse_int(o[1:])
			// LTspice's Mn rotates by n and then mirrors; Vspice mirrors and then rotates, so a
			// mirrored part turns the other way (M90 = mirror + 270, M270 = mirror + 90).
			q := u8(((deg / 90) % 4 + 4) % 4)
			if mirror do q = (4 - q) % 4
			pos := P{num(f[2]), num(f[3])}
			for fl in ASC_FLIPPED do if fl == lt {
				// flipping y is mirror + half turn; then LTspice's own orientation on top
				pos = xform_p(pos, q, mirror, {0, ASC_FLIP_H})
				q, mirror = (q + 2) % 4, !mirror
			}
			append(&s.comps, Comp{
				sym = strings.clone(mapped), pos = pos, rot = q, mirror = mirror, attrs = make([dynamic]Attr),
			})
			cur = len(s.comps) - 1
		case "SYMATTR":
			if cur < 0 || len(f) < 2 do continue
			c := &s.comps[cur]
			// the value is the rest of the line after the attribute name
			rest := strings.trim_space(line[strings.index(line, f[1]) + len(f[1]):])
			switch f[1] {
			case "InstName": set_str(&c.ref, rest)
			case "Value":
				// LTspice's "" is an empty value (an AC-only source: Value "" + Value2 AC 1); it
				// can come after Value2/SpiceLine, whose text then stays behind it
				if rest == `""` do rest = ""
				if len(c.value) > 0 && len(rest) > 0 do rest = tcat(rest, " ", c.value)
				if len(rest) > 0 do set_str(&c.value, rest)
			case "SpiceModel":
				// a universal op-amp's level (the model's name goes before the parameters below)
				if strings.has_prefix(c.sym, "uopamp") do asc_uopamp_level(c, rest, &warnings)
			case "Value2", "SpiceLine", "SpiceLine2":
				if len(rest) > 0 do set_str(&c.value, tcat(c.value, " ", rest) if len(c.value) > 0 else rest)
			}
		case "TEXT":
			cur = -1
			// TEXT x y align size !directive / ;comment
			if len(f) < 6 do continue
			body := line
			for _ in 0 ..< 5 {
				body = strings.trim_left_space(body)
				body = body[max(strings.index_any(body, " \t"), 0):]
			}
			body = strings.trim_left_space(body)
			if len(body) == 0 do continue
			directive := body[0] == '!'
			if body[0] == '!' || body[0] == ';' do body = body[1:]
			body, _ = strings.replace_all(body, "\\n", "\n", context.temp_allocator)
			if is_blank(body) do continue
			append(&s.texts, Text{pos = {num(f[1]), num(f[2])}, text = strings.clone(body), directive = directive})
		case "WINDOW", "SHEET", "Version", "DATAFLAG", "LINE", "RECTANGLE", "CIRCLE", "ARC", "BUSTAP":
		}
	}
	for &c in s.comps {
		sym := symbol_find(c.sym)
		if sym == nil {
			if len(c.ref) == 0 do c.ref = strings.clone(next_ref(&s, "X"))
			continue
		}
		if len(c.ref) == 0 do c.ref = strings.clone(next_ref(&s, sym.prefix))
		// a universal op-amp: its level, then the parameters LTspice's file gives
		if strings.has_prefix(c.sym, "uopamp") && !strings.has_prefix(lower(c.value), "uopamp") {
			set_str(&c.value, strings.trim_space(tcat(c.sym, " ", c.value)) if len(c.value) > 0 else sym.value)
		}
		// LTspice's Rser= Lser= … of the SpiceLine: the part's ESR, ESL …
		lt_instance_params(&c, &warnings)
		if len(c.value) == 0 do c.value = strings.clone(sym.value)
	}
	// in name order: the same file always gives the same warnings
	names := make([dynamic]string, context.temp_allocator)
	for k in skipped do append(&names, k)
	sort_strings(names[:])
	for k in names {
		append(&warnings, fmt.tprintf(
			"%d × LTspice symbol \"%s\" is not in Vspice's library: kept as a placeholder, and the circuit does not " +
			"run until it is replaced",
			skipped[k], k,
		))
	}
	wires_cleanup(&s)
	return s, warnings, ""
}

// LTspice's universal op-amp levels: level.1, level.2 and level.3a are Vspice's uopamp1, uopamp2
// and uopamp3; level.3b and level.4 are uopamp3 without the delay (3b) or the input
// capacitance and output resistance (4) they add (a warning).
@(private = "file")
asc_uopamp_level :: proc(c: ^Comp, model: string, warnings: ^[dynamic]string) {
	m := lower(strings.trim_space(model))
	who := c.ref if len(c.ref) > 0 else "an op-amp"
	switch {
	case m == "level.1": set_str(&c.sym, "uopamp1")
	case m == "level.2" || len(m) == 0: set_str(&c.sym, "uopamp2")
	case m == "level.3a" || m == "level.3": set_str(&c.sym, "uopamp3")
	case m == "level.3b":
		set_str(&c.sym, "uopamp3")
		append(warnings, fmt.tprintf(
			"%s: LTspice's universal op-amp %s imported as level 3 (uopamp3), without its delay", who, model,
		))
	case:
		set_str(&c.sym, "uopamp3")
		append(warnings, fmt.tprintf(
			"%s: LTspice's universal op-amp %s imported as level 3 (uopamp3), without input capacitance or output " +
			"resistance",
			who, model,
		))
	}
}
