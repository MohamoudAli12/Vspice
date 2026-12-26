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

import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"

// The model catalog: the models and subcircuits of the libraries that a part can use, each
// with its kind (Rectifier, Zener, N-MOSFET …) and ratings, for the parts picker's tiles and
// the model table. Each comes from, in this order: what the user gave it in the model table
// (model-info.edn, beside the model files, which stay as they are), the vendor's "*SRC=" line
// ("*SRC=1N4001G;DI_1N4001G;Diodes;Si;  50.0V  1.00A  2.00us   Glass Passivated Rectifier"),
// the model's own values (BV=, LTspice's Vrev= Iave= Vceo= Icrating= Vds= Ron= type= mfg=).
// Nothing is guessed: what nothing states stays blank.

// The ratings, by quantity (the table names them by device: VR, Vz, VCEO, VDS …).
Rating :: enum u8 {V, I, P, R, T, F}

RATING_UNIT := [Rating]string {
	.V = "V",
	.I = "A",
	.P = "W",
	.R = "Ω",
	.T = "s",
	.F = "Hz",
}

// What of a row the user gave (model-info.edn).
Row_Field :: enum u8 {Kind, V, I, P, R, T, F, Desc, Sheet}

Catalog_Row :: struct {
	name:   string, // as the file writes it
	key:    string, // lower case: model_lib's name
	kind:   string, // a KINDS name
	symbol: string, // the symbol a part with this model is placed as ("": none fits)
	rating: [Rating]f64, // NaN: not stated
	desc:   string,
	sheet:  string, // the datasheet the user gave it (a link or a file), "" for none
	file:   string,
	lib:    string, // what a part with this model names as its library (Comp.lib, entry_lib)
	builtin: bool, // Vspice's own (models/standard.lib), not the user's libraries
	subckt: bool, // a subcircuit: the user may give it any kind (an op-amp of MOSFETs sorted as a MOSFET)
	mine:   bit_set[Row_Field],
	// what the file states (before what the user gave): the model table compares with it
	file_kind:   string,
	file_rating: [Rating]f64,
	file_desc:   string,
}

Kind_Def :: struct {
	name, family, symbol: string, // family: the parts picker's category; symbol: the generic one
	device:               string, // what the model is: D NPN PNP NMOS PMOS NJF PJF SW OPAMP COMPARATOR SUB
}

// In the order the picker shows them.
KINDS := [?]Kind_Def {
	{"Rectifier", "Diodes", "diode", "D"},
	{"Switching", "Diodes", "diode", "D"},
	{"Schottky", "Diodes", "schottky", "D"},
	{"Zener", "Diodes", "zener", "D"},
	{"TVS", "Diodes", "zener", "D"},
	{"LED", "Diodes", "led", "D"},
	{"Diode", "Diodes", "diode", "D"},
	{"NPN", "Transistors", "npn", "NPN"},
	{"PNP", "Transistors", "pnp", "PNP"},
	{"N-MOSFET", "Transistors", "nmos", "NMOS"},
	{"P-MOSFET", "Transistors", "pmos", "PMOS"},
	{"N-JFET", "Transistors", "njf", "NJF"},
	{"P-JFET", "Transistors", "pjf", "PJF"},
	{"Op-amp", "Amplifiers", "opamp", "OPAMP"},
	{"Comparator", "Amplifiers", "opamp", "COMPARATOR"},
	{"Switch", "Sources", "sw", "SW"},
	{"Subcircuit", "Subcircuits", "", "SUB"},
}

// The ratings a kind of device has (the others mean nothing for it).
device_ratings :: proc(kind: string) -> bit_set[Rating] {
	k := kind_def(kind)
	if k == nil do return ~bit_set[Rating]{}
	switch k.device {
	case "D": return {.V, .I, .P, .T}
	case "NPN", "PNP": return {.V, .I, .P, .F}
	case "NMOS", "PMOS", "NJF", "PJF": return {.V, .I, .P, .R}
	}
	return ~bit_set[Rating]{}
}

// A model of this kind on a part with this symbol: a kind's models go on the symbols of their
// kind (a zener's on the zener, not on the LED). A symbol no kind names (a vendor's own), or a
// kind of no symbol (a model of the schematic Vspice has not sorted): no objection.
kind_fits_symbol :: proc(kind: string, sym: ^Symbol) -> bool {
	k := kind_def(kind)
	if k == nil || len(k.symbol) == 0 do return true
	named := false
	for x in KINDS do if x.symbol == sym.name do named = true
	if !named do return true
	return k.symbol == sym.name
}

kind_def :: proc(name: string) -> ^Kind_Def {
	for &k in KINDS do if k.name == name do return &k
	return nil
}

// The kinds a row of this kind may be given in the model table: those of the same device (a
// diode stays a diode); a subcircuit any kind but a switch, as what it holds does not say what
// it is (an op-amp made of MOSFETs, a MOSFET with a diode in it).
kinds_like :: proc(kind: string, subckt := false) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	if subckt {
		for x in KINDS do if x.device != "SW" do append(&out, x.name)
		return out[:]
	}
	k := kind_def(kind)
	if k == nil do return out[:]
	for x in KINDS do if x.device == k.device do append(&out, x.name)
	return out[:]
}

models_gen: int // bumped whenever the model libraries are read again (models_load)

@(private = "file")
catalog: struct {
	rows:              [dynamic]Catalog_Row,
	arena:             virtual.Arena,
	ready:             bool,
	mgen, sgen, igen:  int,
}

@(private = "file")
info_gen: int // bumped when model-info.edn is written

@(private = "file")
built_gen: int // bumped each time the catalog is built

// Changes whenever the catalog is built again (the model table copies its rows).
catalog_gen :: proc() -> int {
	_ = catalog_rows()
	return built_gen
}

// The catalog, built again when the libraries, the symbols or model-info.edn changed.
catalog_rows :: proc() -> []Catalog_Row {
	c := &catalog
	if c.ready && c.mgen == models_gen && c.sgen == symbols_gen && c.igen == info_gen do return c.rows[:]
	if !c.ready {
		_ = virtual.arena_init_growing(&c.arena)
		c.rows = make([dynamic]Catalog_Row, virtual.arena_allocator(&c.arena))
	} else {
		virtual.arena_free_all(&c.arena)
		c.rows = make([dynamic]Catalog_Row, virtual.arena_allocator(&c.arena))
	}
	c.ready, c.mgen, c.sgen, c.igen = true, models_gen, symbols_gen, info_gen
	built_gen += 1
	info, _ := model_info_load()
	context.allocator = virtual.arena_allocator(&c.arena)
	seen := make(map[string]bool, 1024, context.temp_allocator)
	// every library's model of a name, each a row: a part takes the one picked (Comp.lib).
	// What a file's subcircuits use is not here (lib_blocks)
	for &e in model_lib {
		k := tcat(e.name, "\x00", entry_lib(&e))
		if seen[k] do continue // (a file's second card of a name: SPICE takes the first)
		seen[k] = true
		row, ok := catalog_row(&e)
		if !ok do continue
		if mi, has := info[e.name]; has do model_info_apply(&row, mi)
		row.symbol = row_symbol(&e, row.kind)
		append(&c.rows, row)
	}
	return c.rows[:]
}

// What a catalog row takes from an entry's cards, for the model index: its device
// (entry_device) and the card's values for the ratings, "dev\x1fkey=value\x1f…".
CATALOG_KEYS :: [?]string{"vrev", "bv", "iave", "ipk", "vceo", "icrating", "vds", "ron", "mfg", "type"}

catalog_entry_info :: proc(e: ^Lib_Entry) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, entry_device(e))
	params := card_values(e)
	for k in CATALOG_KEYS do if v, has := params[k]; has {
		strings.write_byte(&b, 0x1f)
		strings.write_string(&b, tcat(k, "=", v))
	}
	return strings.to_string(b)
}

// What an entry is (entry_device), from the model index when its cards are not read.
@(private = "file")
catalog_device :: proc(e: ^Lib_Entry) -> string {
	if e.stub && len(e.cat) > 0 {
		dev, _, _ := strings.partition(e.cat, "\x1f")
		return dev
	}
	entry_load(e)
	return entry_device(e)
}

// Whether a model is one to offer for a part with this symbol: it fits, and it is such a device
// itself, not a chip with one in it (a regulator with a diode is no diode), but as the user sorted
// it (user_kind).
entry_offered :: proc(e: ^Lib_Entry, sym: ^Symbol, user_kind := false) -> bool {
	if e.private || !entry_fits_symbol(e, sym) do return false
	return user_kind || !e.subckt || len(e.dev) == 0 || len(sym.models) == 0 || catalog_device(e) == e.dev
}

// A library entry as a row (strings in the context allocator); false: no kind Vspice knows.
catalog_row :: proc(e: ^Lib_Entry) -> (row: Catalog_Row, ok: bool) {
	// from the model index without its cards, or from the cards
	dev := catalog_device(e)
	params: map[string]string
	if e.stub && len(e.cat) > 0 {
		params = make(map[string]string, 8, context.temp_allocator)
		parts := strings.split(e.cat, "\x1f", context.temp_allocator)
		for x in parts[1:] do if eq := strings.index_byte(x, '='); eq > 0 do params[x[:eq]] = x[eq + 1:]
	} else {
		entry_load(e)
		params = card_values(e)
	}
	if len(dev) == 0 do return
	row.name = strings.clone(entry_display_name(e))
	row.key = strings.clone(e.name)
	row.file = strings.clone(base_name(e.file) if e.origin != .Builtin else "built-in")
	row.lib = strings.clone(entry_lib(e))
	row.subckt = e.subckt
	row.builtin = e.origin == .Builtin
	for &r in row.rating do r = math.nan_f64()
	desc := ""
	cat := ""
	if len(e.src) > 0 do cat, desc = src_ratings(e.src, &row.rating)
	// the model's own values, for what the vendor's line does not state
	if !e.subckt {
		set :: proc(row: ^Catalog_Row, r: Rating, params: map[string]string, keys: ..string) {
			if !math.is_nan(row.rating[r]) do return
			for k in keys do if v, has := params[k]; has {
				if x, ok := parse_eng(v); ok {
					row.rating[r] = x
					return
				}
			}
		}
		switch dev {
		case "D": set(&row, .V, params, "vrev", "bv"); set(&row, .I, params, "iave", "ipk")
		case "NPN", "PNP": set(&row, .V, params, "vceo"); set(&row, .I, params, "icrating")
		case "NMOS", "PMOS": set(&row, .V, params, "vds"); set(&row, .R, params, "ron")
		}
	}
	if len(desc) == 0 do if m, has := params["mfg"]; has do desc = strings.trim(m, "\"'")
	row.desc = strings.clone(desc)
	row.kind = entry_kind(e, dev, cat, desc, params["type"])
	row.file_kind, row.file_rating, row.file_desc = row.kind, row.rating, row.desc
	return row, true
}

// What an entry is: D NPN PNP NMOS PMOS NJF PJF SW (a .model card's type), OPAMP (a
// subcircuit with an op-amp's pins), SUB (another subcircuit); "" for what no kind covers.
@(private = "file")
entry_device :: proc(e: ^Lib_Entry) -> string {
	if e.subckt {
		// an op-amp's pins: an op-amp, also with clamping diodes in it
		if _, ok := opamp_symbol(e, e.name, ""); ok do return "COMPARATOR" if e.comparator else "OPAMP"
		switch e.dev {
		case "D":
			if !diode_like(e) do return "SUB"
			return e.dev
		case "NPN", "PNP", "NMOS", "PMOS", "NJF", "PJF":
			// a transistor: three or four terminals, or a few more (a MOSFET's thermal nodes,
			// a dual transistor) with one or two transistors in it; many transistors behind
			// more terminals are something else (an op-amp, a driver). Nor is an input pair
			// (TL071's two JFETs, the rest behavioural) or a chip of subcircuits (a load
			// switch round its MOSFET; two transistors and blocks: INA103), or with a supply (a
			// gate driver's VDD) or a buffer's many transistors (BUF600)
			sh := subckt_shape(e)
			if len(sh.pairs) > 0 || sh.calls > len(e.ports) do return "SUB"
			if len(e.ports) <= 4 do return e.dev if sh.transistors <= 6 else "SUB"
			if sh.transistors > 2 || (sh.transistors == 2 && sh.calls > 0) do return "SUB"
			for p in e.pins do switch opamp_port(p) {
			case "vp", "vn": return "SUB"
			}
			return e.dev
		}
		return "SUB"
	}
	switch e.model_type {
	case "D", "NPN", "PNP", "NMOS", "PMOS", "NJF", "PJF", "SW": return e.model_type
	case "VDMOS": return "PMOS" if strings.contains(lower(e.text), "pchan") else "NMOS"
	}
	return ""
}

// A subcircuit with diodes in it that is a diode: two ports, or more (a dual diode, BAV99) of
// diodes and passives only. A TL431 (three ports, behavioural and controlled sources) is not, nor
// a gate driver (eight, with subcircuits).
@(private = "file")
diode_like :: proc(e: ^Lib_Entry) -> bool {
	if len(e.ports) <= 2 do return true
	for l, n in spice_lines(e.text) {
		if n == 0 || len(l) == 0 do continue
		switch l[0] {
		case '.', '+', '*', 'D', 'd', 'R', 'r', 'C', 'c', 'L', 'l', 'K', 'k':
		case: return false
		}
	}
	return true
}

// A diode's kind from the words that name it: the vendor's category and description, then
// LTspice's type= parameter, then the file's name ("Diodes_Zeners.lib"). Other devices have
// one kind each.
@(private = "file")
entry_kind :: proc(e: ^Lib_Entry, dev, cat, desc, lt_type: string) -> string {
	switch dev {
	case "NPN": return "NPN"
	case "PNP": return "PNP"
	case "NMOS": return "N-MOSFET"
	case "PMOS": return "P-MOSFET"
	case "NJF": return "N-JFET"
	case "PJF": return "P-JFET"
	case "SW": return "Switch"
	case "OPAMP": return "Op-amp"
	case "COMPARATOR": return "Comparator"
	case "SUB": return "Subcircuit"
	}
	file := base_name(e.file) if e.origin != .Builtin else ""
	for words in ([?]string{tcat(cat, " ", desc), lt_type, file}) {
		if k := diode_kind_in(words); len(k) > 0 do return k
	}
	return "Diode"
}

@(private = "file")
diode_kind_in :: proc(text: string) -> string {
	// words of letters and digits ("Diodes_TVS.lib" gives "diodes tvs lib")
	b := make([]u8, len(text), context.temp_allocator)
	for i in 0 ..< len(text) {
		ch := text[i] | 0x20 if text[i] >= 'A' && text[i] <= 'Z' else text[i]
		b[i] = ch if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') else ' '
	}
	words := strings.fields(string(b), context.temp_allocator)
	has :: proc(words: []string, prefix: string) -> bool {
		for w in words do if strings.has_prefix(w, prefix) do return true
		return false
	}
	switch {
	case has(words, "zener"): return "Zener"
	case has(words, "tvs"): return "TVS"
	case has(words, "schottky"): return "Schottky"
	case has(words, "led"): return "LED"
	case has(words, "switching"): return "Switching"
	case has(words, "rectifier"): return "Rectifier"
	}
	return ""
}

// The ratings of a "*SRC=" line (after the "="), the first of each quantity; gives the
// category words before them and the description after them.
src_ratings :: proc(src: string, rating: ^[Rating]f64) -> (cat, desc: string) {
	f := strings.split(src, ";", context.temp_allocator)
	if len(f) < 3 do return
	rest := strings.join(f[2:], " ", context.temp_allocator)
	cats := make([dynamic]string, context.temp_allocator)
	descs := make([dynamic]string, context.temp_allocator)
	seen_rating := false
	for w in strings.fields(rest, context.temp_allocator) {
		if r, x, ok := rating_token(w); ok {
			if math.is_nan(rating[r]) do rating[r] = x
			seen_rating = true
			continue
		}
		if seen_rating do append(&descs, w)
		else do append(&cats, w)
	}
	cat = strings.join(cats[:], " ", context.temp_allocator)
	desc = strings.join(descs[:], " ", context.temp_allocator)
	if desc == "-" do desc = ""
	// "BJTs NPN; Darlington": the description says so
	if strings.contains(lower(cat), "darlington") && !strings.contains(lower(desc), "darlington") {
		desc = strings.trim_space(tcat("Darlington ", desc))
	}
	return
}

// "50.0V" "0.115A" "0.300W" "3.20ohms" "2.00us" "250MHz": a number, an SI prefix and a unit.
rating_token :: proc(w: string) -> (r: Rating, x: f64, ok: bool) {
	if len(w) == 0 || !((w[0] >= '0' && w[0] <= '9') || w[0] == '.') do return
	low := lower(w)
	unit_len := 0
	switch {
	case strings.has_suffix(low, "ohms"): r, unit_len = .R, 4
	case strings.has_suffix(low, "ohm"): r, unit_len = .R, 3
	case strings.has_suffix(low, "hz"): r, unit_len = .F, 2
	case strings.has_suffix(low, "v"): r, unit_len = .V, 1
	case strings.has_suffix(low, "a"): r, unit_len = .I, 1
	case strings.has_suffix(low, "w"): r, unit_len = .P, 1
	case strings.has_suffix(low, "s"): r, unit_len = .T, 1
	case: return
	}
	v, vok := number_si(w[:len(w) - unit_len])
	if !vok do return
	return r, v, true
}

// "2.5", "250M", "4.7u", "100µ": a number with an SI prefix (M is mega here, as datasheets
// write it; in SPICE it is milli).
number_si :: proc(s: string) -> (f64, bool) {
	num := strings.trim_space(s)
	if len(num) == 0 do return 0, false
	scale := 1.0
	if strings.has_suffix(num, "µ") {
		scale, num = 1e-6, num[:len(num) - len("µ")]
	} else {
		switch num[len(num) - 1] {
		case 'p': scale = 1e-12
		case 'n': scale = 1e-9
		case 'u': scale = 1e-6
		case 'm': scale = 1e-3
		case 'k', 'K': scale = 1e3
		case 'M': scale = 1e6
		case 'G': scale = 1e9
		}
		if scale != 1 do num = num[:len(num) - 1]
	}
	v, ok := parse_number_plain(strings.trim_space(num)) // "200 m" (as rating_text writes it)
	return v * scale, ok
}

// A rating as the user types it: "50", "50V", "1.5 A", "250MHz", "77m", "77mΩ" (the unit,
// when written, must be the rating's own).
rating_parse :: proc(text: string, r: Rating) -> (f64, bool) {
	t := strings.trim_space(text)
	units: []string
	switch r {
	case .V: units = {"V", "v"}
	case .I: units = {"A", "a"}
	case .P: units = {"W", "w"}
	case .R: units = {"Ω", "ohms", "ohm", "Ohms", "Ohm"}
	case .T: units = {"s"}
	case .F: units = {"Hz", "hz", "HZ"}
	}
	for u in units do if strings.has_suffix(t, u) {
		t = t[:len(t) - len(u)]
		break
	}
	return number_si(t)
}

// A plain decimal number ("50.0", "1e-3"), nothing after it.
@(private = "file")
parse_number_plain :: proc(s: string) -> (f64, bool) {
	if len(s) == 0 do return 0, false
	for i in 0 ..< len(s) {
		c := s[i]
		if !((c >= '0' && c <= '9') || c == '.' || c == 'e' || c == 'E' || c == '-' || c == '+') do return 0, false
	}
	x, ok := strconv.parse_f64(s) // all of it ("1-5" is no number)
	return x, ok && abs(x) < math.inf_f64(1)
}

// A .model card's "k=v" values (keys in lower case); empty for a subcircuit (the values in
// it are those of its inner parts).
@(private = "file")
card_values :: proc(e: ^Lib_Entry) -> map[string]string {
	out := make(map[string]string, 16, context.temp_allocator)
	if entry_has_ports(e) do return out
	spaced, _ := strings.replace_all(replace_parens(e.text), "=", " = ", context.temp_allocator)
	f := strings.fields(spaced, context.temp_allocator)
	for i := 0; i + 2 < len(f); i += 1 {
		if f[i + 1] == "=" && f[i] != "=" && f[i + 2] != "=" do out[lower(f[i])] = f[i + 2]
	}
	return out
}

// The symbol to place a row's model as: the symbol its import made (a subcircuit), else the
// kind's generic one when the model fits it.
@(private = "file")
row_symbol :: proc(e: ^Lib_Entry, kind: string) -> string {
	if s := symbol_find_index(entry_display_name(e)); s != nil && entry_fits_symbol(e, s) do return s.name
	if s := symbol_find_index(e.name); s != nil && entry_fits_symbol(e, s) do return s.name
	k := kind_def(kind)
	if k == nil || len(k.symbol) == 0 do return ""
	if s := symbol_find_index(k.symbol); s != nil && entry_fits_symbol(e, s) do return s.name
	return ""
}

// ---------------------------------------------------------------------------
// model-info.edn: what the user gave models in the model table
//   {"1n4001g" {:kind "Rectifier" :V 50 :I 1 :desc "Glass passivated"}}
// A value of a key that is not there comes from the model file.

Model_Info :: struct {
	kind:   string,
	rating: [Rating]f64, // NaN: not given
	desc:   string,
	sheet:  string,
	has:    bit_set[Row_Field],
	file:   bool, // of a model file, not a model: which of its entries are parts (model_parts.odin)
	choice: Parts_Choice,
}

RATING_KEY := [Rating]string {
	.V = "V",
	.I = "I",
	.P = "P",
	.R = "R",
	.T = "T",
	.F = "F",
}

// The names of the fields in model-info.edn and in --list models' :yours.
ROW_FIELD_KEY := [Row_Field]string {
	.Kind = "kind",
	.V    = "V",
	.I    = "I",
	.P    = "P",
	.R    = "R",
	.T    = "T",
	.F    = "F",
	.Desc  = "desc",
	.Sheet = "datasheet",
}

model_info_path :: proc() -> string {return path_join(data_dir(), "model-info.edn")}

// The file's entries (temp allocator); what is wrong with it goes to the config errors and to err.
model_info_load :: proc() -> (out: map[string]Model_Info, err: string) {
	out = make(map[string]Model_Info, 16, context.temp_allocator)
	text, ok := read_text(model_info_path(), context.temp_allocator)
	if !ok do return
	v, perr := edn_parse(text, context.temp_allocator)
	if len(perr) > 0 || v.kind != .Map {
		err = tcat("model-info.edn: ", perr if len(perr) > 0 else "not a map")
		config_error(err)
		return
	}
	for i := 0; i + 1 < len(v.items); i += 2 {
		k, m := v.items[i], v.items[i + 1]
		if k.kind != .String || m.kind != .Map do continue
		mi: Model_Info
		for &r in mi.rating do r = math.nan_f64()
		if edn_has(m, "kind") {mi.kind = edn_str(m, "kind"); mi.has += {.Kind}}
		if edn_has(m, "desc") {mi.desc = edn_str(m, "desc"); mi.has += {.Desc}}
		if edn_has(m, "datasheet") {mi.sheet = edn_str(m, "datasheet"); mi.has += {.Sheet}}
		for r in Rating {
			x, has := edn_get(m, RATING_KEY[r])
			if has && edn_is_num(x) {
				mi.rating[r] = edn_num(x)
				mi.has += {Row_Field(int(r) + 1)}
			}
		}
		if mi.file = edn_has(m, "parts") || edn_has(m, "hidden"); mi.file {
			names :: proc(m: Edn, key: string) -> []string {
				l, _ := edn_get(m, key)
				n := make([dynamic]string, context.temp_allocator)
				for x in l.items do if x.kind == .String do append(&n, lower(x.s))
				return n[:]
			}
			mi.choice = {names(m, "parts"), names(m, "hidden")}
		}
		out[lower(k.s)] = mi
	}
	return
}

@(private = "file")
model_info_apply :: proc(row: ^Catalog_Row, mi: Model_Info) {
	// a kind of another device is not taken (a diode stays a diode)
	if .Kind in mi.has {
		for k in kinds_like(row.kind, row.subckt) do if k == mi.kind {
			row.kind = strings.clone(mi.kind)
			row.mine += {.Kind}
		}
	}
	if .Desc in mi.has {row.desc = strings.clone(mi.desc); row.mine += {.Desc}}
	if .Sheet in mi.has {row.sheet = strings.clone(mi.sheet); row.mine += {.Sheet}}
	for r in Rating do if Row_Field(int(r) + 1) in mi.has {
		row.rating[r] = mi.rating[r]
		row.mine += {Row_Field(int(r) + 1)}
	}
}

// Sets (or, with has false, forgets) what the user gave a model; writes model-info.edn.
// "" when written, else why not (a file that cannot be read is left as it is: what it holds would
// be lost).
model_info_put :: proc(key: string, mi: Model_Info) -> string {
	all, lerr := model_info_load()
	if len(lerr) > 0 do return tcat(lerr, ": correct ", model_info_path(), " first")
	k := lower(key)
	if card(mi.has) == 0 && !mi.file do delete_key(&all, k)
	else do all[k] = mi
	keys := make([dynamic]string, context.temp_allocator)
	for x in all do append(&keys, x)
	sort_strings(keys[:])
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(
		&b,
		";; What you gave models in Vspice's model table: kinds, ratings and datasheets the model\n" +
		";; files do not state (the files stay as they are). A key that is not there comes from the file.\n" +
		";; Under a file's name: which of its models and subcircuits are parts, and which are hidden.\n{",
	)
	for x, i in keys {
		m := all[x]
		if i > 0 do strings.write_string(&b, "\n ")
		edn_quote(&b, x)
		strings.write_string(&b, " {")
		first := true
		sep :: proc(b: ^strings.Builder, first: ^bool) {
			if !first^ do strings.write_byte(b, ' ')
			first^ = false
		}
		if .Kind in m.has {sep(&b, &first); strings.write_string(&b, ":kind "); edn_quote(&b, m.kind)}
		for r in Rating do if Row_Field(int(r) + 1) in m.has {
			sep(&b, &first)
			strings.write_string(&b, tcat(":", RATING_KEY[r], " ", edn_float_str(m.rating[r])))
		}
		if .Desc in m.has {sep(&b, &first); strings.write_string(&b, ":desc "); edn_quote(&b, m.desc)}
		if .Sheet in m.has {sep(&b, &first); strings.write_string(&b, ":datasheet "); edn_quote(&b, m.sheet)}
		if m.file do for l in ([?]struct {key: string, names: []string}{
			{":parts [", m.choice.parts}, {":hidden [", m.choice.hidden},
		}) {
			sep(&b, &first)
			strings.write_string(&b, l.key)
			for n, k in l.names {
				if k > 0 do strings.write_byte(&b, ' ')
				edn_quote(&b, n)
			}
			strings.write_byte(&b, ']')
		}
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "}\n")
	if !write_edn(model_info_path(), strings.to_string(b)) do return tcat("cannot write ", model_info_path())
	info_gen += 1
	return ""
}

// The catalog's row of a model (its name in any case): of library lib (Catalog_Row.lib), or the first.
catalog_find :: proc(name: string, lib := "", any_lib := true) -> ^Catalog_Row {
	for &r in catalog_rows() do if r.key == lower(name) && (any_lib || r.lib == lib) do return &r
	return nil
}

// Gives a model the kind, ratings or description in fields ("kind", "V" … "F", "desc"; the
// rating keys as RATING_KEY): an empty value, or one the file states already, is not kept (the
// file's is used). Fields not named stay as they were. "" when saved, else why not. of: the row
// whose file's values the fields are compared with (nil: the model's first).
model_info_set :: proc(key: string, fields: map[string]string, of: ^Catalog_Row = nil) -> string {
	row := of if of != nil else catalog_find(key)
	if row == nil do return tcat("no model ", key, " in the libraries (vspice --list models)")
	mi: Model_Info
	all, _ := model_info_load()
	if old, ok := all[row.key]; ok do mi = old
	else do for &x in mi.rating do x = math.nan_f64()
	for k, v in fields {
		t := strings.trim_space(v)
		switch {
		case k == "kind":
			mi.has -= {.Kind}
			if len(t) == 0 || t == row.file_kind do continue
			ok := false
			for x in kinds_like(row.file_kind, row.subckt) do if x == t do ok = true
			if !ok {
				return tcat(
					"kind ", t, ": ", row.name, " can be ",
					strings.join(kinds_like(row.file_kind, row.subckt), ", ", context.temp_allocator),
				)
			}
			mi.kind = t
			mi.has += {.Kind}
		case k == "datasheet":
			// a link, or a file (a relative path from the current folder)
			mi.has -= {.Sheet}
			if len(t) == 0 do continue
			p := clean_path(t)
			if !datasheet_is_url(p) && !is_abs(p) && p[0] != '~' do p = path_join(cwd(), p)
			mi.sheet = p
			mi.has += {.Sheet}
		case k == "desc":
			mi.has -= {.Desc}
			if t == row.file_desc do continue
			mi.desc = t
			mi.has += {.Desc}
		case:
			q, found := Rating(0), false
			for r in Rating do if RATING_KEY[r] == k do q, found = r, true
			if !found do return tcat("unknown field ", k, " (kind, V, I, P, R, T, F, desc, datasheet)")
			field := Row_Field(int(q) + 1)
			// as shown (3 digits): left as it was, not the rounded value
			if field in mi.has && t == rating_text(mi.rating[q], q) do continue
			mi.has -= {field}
			f := row.file_rating[q]
			if len(t) == 0 || (!math.is_nan(f) && t == rating_text(f, q)) do continue
			if q not_in device_ratings(row.file_kind) {
				return tcat(row.name, " (", row.file_kind, ") has no ", k, " rating")
			}
			x, ok := rating_parse(t, q)
			if !ok do return tcat(k, ": \"", t, "\" is not a number (e.g. 50, 1.5", RATING_UNIT[q], ", 250M)")
			if !math.is_nan(f) && abs(x - f) <= 1e-9 * max(abs(x), abs(f)) do continue
			mi.rating[q] = x
			mi.has += {field}
		}
	}
	return model_info_put(row.key, mi)
}

// A rating as the table shows it ("" for none): 3 digits, an SI prefix, the unit.
rating_text :: proc(x: f64, r: Rating) -> string {
	if math.is_nan(x) do return ""
	return fmt_eng(x, RATING_UNIT[r], 3)
}
