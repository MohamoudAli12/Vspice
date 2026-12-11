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
import "core:strings"

// A device's datasheet as Vspice keeps it, to make the device's model from: its values (Vth,
// Rds(on), capacitances …, each with its test conditions) and its curves (points, with the
// picture they were read from), saved as <name>.datasheet.edn (datasheet.odin: the datasheet
// documents linked to parts). The device (Device_Def, at the
// end: MOSFET; the next ones add theirs) says which values and curves its datasheet gives, and
// makes, fits, writes and checks its model. A part of the second polarity (P-channel …) is
// given by magnitudes (Vth 2 V, not -2 V), its conditions too.
//
//   {:vspice-datasheet 1 :device :mosfet :name "XY100N04" :polarity :n :desc "40 V, 1.5 mΩ"
//    :datasheet "…pdf"
//    :values [{:kind :vth :value 2.8 :id 250e-6} {:kind :rdson :value 1.5e-3 :vgs 10 :id 50} …]
//    :curves [{:kind :transfer :vds 5 :tj 25 :points [[3 0.8] [4 20] …]
//              :image {:file "transfer.png" :x [px val px val] :y [px val px val] :xlog false :ylog true}} …]
//    :model {…}}   ; the last fit (the device's)
//
// (A {:vspice-mosfet 1 :channel :p …} file, as the first ones were, reads as a MOSFET's.)

Sheet_Value_Kind :: enum u8 {Vth, Rdson, Gfs, Bvdss, Idss, Rg, Ciss, Coss, Crss, Qg, Qgs, Qgd, Vsd, Trr, Qrr, Rthjc}

SHEET_VALUE_NAMES := [Sheet_Value_Kind]string {
	.Vth   = "vth",
	.Rdson = "rdson",
	.Gfs   = "gfs",
	.Bvdss = "bvdss",
	.Idss  = "idss",
	.Rg    = "rg",
	.Ciss  = "ciss",
	.Coss  = "coss",
	.Crss  = "crss",
	.Qg    = "qg",
	.Qgs   = "qgs",
	.Qgd   = "qgd",
	.Vsd   = "vsd",
	.Trr   = "trr",
	.Qrr   = "qrr",
	.Rthjc = "rthjc",
}

// The symbol as datasheets print it, its unit, and the conditions it is given at.
Sheet_Value_Info :: struct {
	label, unit: string,
	conds:       bit_set[Sheet_Cond],
	desc:        string,
	optional:    bit_set[Sheet_Cond], // besides Tj: conditions the value is used without
	curves:      bit_set[Curve_Kind], // the curves that show it too (its min and max then only bound the model)
}

Sheet_Cond :: enum u8 {Vgs, Vds, Id, Tj, Vdd, Didt, Duty}

// The conditions that have a default when not given: Tj 25 °C, D a single pulse.
COND_DEFAULTED :: bit_set[Sheet_Cond]{.Tj, .Duty}

SHEET_COND_NAMES := [Sheet_Cond]string {
	.Vgs  = "vgs",
	.Vds  = "vds",
	.Id   = "id",
	.Tj   = "tj",
	.Vdd  = "vdd",
	.Didt = "didt",
	.Duty = "duty",
}
SHEET_COND_LABELS := [Sheet_Cond]string {
	.Vgs  = "VGS",
	.Vds  = "VDS",
	.Id   = "ID",
	.Tj   = "Tj",
	.Vdd  = "VDD",
	.Didt = "di/dt",
	.Duty = "D",
}
SHEET_COND_UNITS := [Sheet_Cond]string {
	.Vgs  = "V",
	.Vds  = "V",
	.Id   = "A",
	.Tj   = "°C",
	.Vdd  = "V",
	.Didt = "A/s",
	.Duty = "", // a duty cycle: 0.5, 0.02
}

SHEET_VALUE_INFO := [Sheet_Value_Kind]Sheet_Value_Info {
	.Vth   = {"VGS(th)", "V", {.Id, .Vds, .Tj}, "Gate threshold voltage (VDS = VGS when VDS is not given)", {.Vds}, {.Transfer, .Output, .Rdson_Vgs}},
	.Rdson = {"RDS(on)", "Ω", {.Vgs, .Id, .Tj}, "Drain-source on-resistance", {}, {.Output, .Rdson_Id, .Rdson_Vgs}},
	.Gfs   = {"gfs", "S", {.Vds, .Id}, "Forward transconductance", {}, {.Transfer, .Output}},
	.Bvdss = {"V(BR)DSS", "V", {.Id, .Tj}, "Drain-source breakdown voltage (VGS = 0)", {}, {}},
	.Idss  = {"IDSS", "A", {.Vds, .Tj}, "Zero gate voltage drain current", {}, {}},
	.Rg    = {"RG", "Ω", {}, "Gate resistance", {}, {}},
	.Ciss  = {"Ciss", "F", {.Vds}, "Input capacitance (VGS = 0, 1 MHz)", {}, {.Ciss}},
	.Coss  = {"Coss", "F", {.Vds}, "Output capacitance (VGS = 0, 1 MHz)", {}, {.Coss}},
	.Crss  = {"Crss", "F", {.Vds}, "Reverse transfer capacitance (VGS = 0, 1 MHz)", {}, {.Crss}},
	.Qg    = {"Qg", "C", {.Vdd, .Id, .Vgs}, "Total gate charge", {}, {.Gate_Charge}},
	.Qgs   = {"Qgs", "C", {.Vdd, .Id}, "Gate-source charge (to the plateau)", {}, {.Gate_Charge}},
	.Qgd   = {"Qgd", "C", {.Vdd, .Id}, "Gate-drain charge (the plateau)", {}, {.Gate_Charge}},
	.Vsd   = {"VSD", "V", {.Id, .Tj}, "Diode forward voltage (VGS = 0)", {}, {.Diode}},
	.Trr   = {"trr", "s", {.Id, .Didt}, "Reverse recovery time", {}, {}},
	.Qrr   = {"Qrr", "C", {.Id, .Didt}, "Reverse recovery charge", {}, {}},
	.Rthjc = {"RthJC", "°C/W", {}, "Thermal resistance, junction to case (or RthJA, junction to ambient, for a part the datasheet gives only that: TC is then the ambient)", {}, {.Zth}},
}

// A row of the datasheet's table: a value in its min, typ and max columns, at its conditions.
Sheet_Value :: struct {
	kind:  Sheet_Value_Kind,
	value: [Value_Limit]f64, // NaN or 0: not given
	cond:  [Sheet_Cond]f64, // NaN: not given
}

// A datasheet's columns: the min and max it guarantees (by magnitude: a P-channel part's
// VGS(th) max -1.3 V is |VGS(th)| ≤ 1.3 V), and the typical.
Value_Limit :: enum u8 {Min, Typ, Max}
VALUE_LIMIT_NAMES := [Value_Limit]string{.Min = "min", .Typ = "typ", .Max = "max"}
VALUE_BOUNDS :: [2]Value_Limit{.Min, .Max}

// A row with none of its columns given.
no_value :: proc() -> [Value_Limit]f64 {return {.Min = nan(), .Typ = nan(), .Max = nan()}}

// Whether v's column l is given.
value_has :: proc(v: Sheet_Value, l: Value_Limit) -> bool {return given(v.value[l]) && v.value[l] != 0}

// Whether any of v's columns is.
value_given :: proc(v: Sheet_Value) -> bool {return value_has(v, .Min) || value_has(v, .Typ) || value_has(v, .Max)}

// The one number v stands for where one is needed (a first guess, a parameter set from it):
// its typical, else the middle of its min and max, else the one of them it has.
value_nominal :: proc(v: Sheet_Value) -> f64 {
	if value_has(v, .Typ) do return v.value[.Typ]
	if value_has(v, .Min) && value_has(v, .Max) do return (v.value[.Min] + v.value[.Max]) / 2
	if value_has(v, .Min) do return v.value[.Min]
	if value_has(v, .Max) do return v.value[.Max]
	return nan()
}

Curve_Kind :: enum u8 {Transfer, Output, Rdson_Id, Rdson_Vgs, Rdson_Tj, Vth_Tj, Ciss, Coss, Crss, Diode, Bv_Tj, Gate_Charge, Zth}

CURVE_NAMES := [Curve_Kind]string {
	.Transfer    = "transfer",
	.Output      = "output",
	.Rdson_Id    = "rdson-id",
	.Rdson_Vgs   = "rdson-vgs",
	.Rdson_Tj    = "rdson-tj",
	.Vth_Tj      = "vth-tj",
	.Ciss        = "ciss",
	.Coss        = "coss",
	.Crss        = "crss",
	.Diode       = "diode",
	.Bv_Tj       = "bv-tj",
	.Gate_Charge = "gate-charge",
	.Zth         = "zth",
}

// The curves against Tj: x a temperature (its sign its own), y a ratio or a magnitude.
TJ_CURVES :: bit_set[Curve_Kind]{.Rdson_Tj, .Vth_Tj, .Bv_Tj}
// The capacitances, against VDS on one graph.
CAP_CURVES :: bit_set[Curve_Kind]{.Ciss, .Coss, .Crss}

Curve_Info :: struct {
	title:          string,
	x, y:           string, // axis names
	xu, yu:         string, // units
	conds:          bit_set[Sheet_Cond],
	xlog, ylog:     bool, // as datasheets mostly draw them
	norm:           Curve_Norm, // what y may be normalized to
}

// What a normalized curve's y is relative to: its value at 25 °C (RDS(on), VGS(th), V(BR)DSS
// against Tj), or the thermal resistance (Zth as r(t) = Zth/Rth, 1 in steady state: the Rth
// a sheet value, RthJC).
Curve_Norm :: enum u8 {None, To_25C, To_Rth}
CURVE_NORM_TEXT := [Curve_Norm]string{.None = "", .To_25C = "Normalized (1 at 25 °C)", .To_Rth = "Normalized (Zth/RthJC)"}

CURVE_INFO := [Curve_Kind]Curve_Info {
	.Transfer    = {"Transfer characteristic", "VGS", "ID", "V", "A", {.Vds, .Tj}, false, false, .None},
	.Output      = {"Output characteristic", "VDS", "ID", "V", "A", {.Vgs, .Tj}, false, false, .None},
	.Rdson_Id    = {"On-resistance vs drain current", "ID", "RDS(on)", "A", "Ω", {.Vgs, .Tj}, false, false, .None},
	.Rdson_Vgs   = {"On-resistance vs gate voltage", "VGS", "RDS(on)", "V", "Ω", {.Id, .Tj}, false, false, .None},
	.Rdson_Tj    = {"On-resistance vs temperature", "Tj", "RDS(on)", "°C", "Ω", {.Vgs, .Id}, false, false, .To_25C},
	.Vth_Tj      = {"Threshold vs temperature", "Tj", "VGS(th)", "°C", "V", {.Id}, false, false, .To_25C},
	.Ciss        = {"Capacitance Ciss", "VDS", "Ciss", "V", "F", {}, false, true, .None},
	.Coss        = {"Capacitance Coss", "VDS", "Coss", "V", "F", {}, false, true, .None},
	.Crss        = {"Capacitance Crss", "VDS", "Crss", "V", "F", {}, false, true, .None},
	.Diode       = {"Body diode forward", "VSD", "IS", "V", "A", {.Tj}, false, true, .None},
	.Bv_Tj       = {"Breakdown vs temperature", "Tj", "V(BR)DSS", "°C", "V", {.Id}, false, false, .To_25C},
	.Gate_Charge = {"Gate charge", "QG", "VGS", "C", "V", {.Vdd, .Id}, false, false, .None},
	// single pulse, or a train at duty cycle D (one line each: D 0.5, 0.2 … and single pulse)
	.Zth         = {"Transient thermal impedance", "tp", "ZthJC", "s", "°C/W", {.Duty}, true, true, .To_Rth},
}

Curve :: struct {
	kind:       Curve_Kind,
	cond:       [Sheet_Cond]f64,
	normalized: bool, // y relative to what CURVE_INFO's norm says
	points:     [dynamic][2]f64,
	image:      Graph_Picture,
	graph:      int, // curves read from one picture (the lines of a graph) share it; 0: alone
	straight:   bool, // drawn with straight lines between the points, not a smooth curve (:join :straight)
}

Datasheet :: struct {
	device:                Device_Kind,
	name, desc, datasheet: string,
	p_type:                bool, // the second polarity: P-channel (PNP …)
	values:                [dynamic]Sheet_Value,
	curves:                [dynamic]Curve,
	model:                 Device_Model, // the last fit (or the device's typical one)
	fitted:                bool,
}


no_conds :: proc() -> [Sheet_Cond]f64 {
	c: [Sheet_Cond]f64
	for &x in c do x = nan()
	return c
}

// A test condition, or def when not given: a voltage, current or di/dt by its magnitude, as
// the model takes a P-channel part's (VGS -10 V on its datasheet is 10 V); Tj as it is.
cond_or :: proc(c: [Sheet_Cond]f64, k: Sheet_Cond, def: f64) -> f64 {
	if !given(c[k]) do return def
	return c[k] if k == .Tj else abs(c[k])
}

sheet_free :: proc(s: ^Datasheet) {
	delete(s.name)
	delete(s.desc)
	delete(s.datasheet)
	delete(s.values)
	for &c in s.curves {
		delete(c.points)
		delete(c.image.file)
	}
	delete(s.curves)
	s^ = {}
}

// ---------------------------------------------------------------------------
// EDN

@(private = "file")
conds_from :: proc(m: Edn) -> [Sheet_Cond]f64 {
	c := no_conds()
	for k in Sheet_Cond {
		if v, ok := edn_get(m, SHEET_COND_NAMES[k]); ok && edn_is_num(v) do c[k] = edn_num(v)
	}
	return c
}

@(private = "file")
conds_put :: proc(m: ^Edn, c: [Sheet_Cond]f64) {
	for k in Sheet_Cond do if given(c[k]) do emap_put(m, SHEET_COND_NAMES[k], ef(c[k]))
}

@(private = "file")
num4 :: proc(v: Edn) -> (out: [4]f64) {
	if edn_is_coll(v) do for i in 0 ..< min(4, len(v.items)) do if edn_is_num(v.items[i]) do out[i] = edn_num(v.items[i])
	return
}

// The sheet in an EDN text; errors as lines.
sheet_from_edn :: proc(text: string) -> (s: Datasheet, err: string) {
	m, perr := edn_parse(text, context.temp_allocator)
	if len(perr) > 0 do return {}, perr
	if m.kind != .Map do return {}, "not a Vspice datasheet file (no :vspice-datasheet)"
	switch {
	case edn_has(m, "vspice-datasheet"):
		d, ok := device_by_name(edn_str(m, "device"))
		if !ok do return {}, tcat("unknown :device ", edn_str(m, "device"), " (", device_names(), ")")
		s.device = d
		s.p_type = edn_str(m, "polarity") == "p"
	case edn_has(m, "vspice-mosfet"):
		s.device = .Mosfet
		s.p_type = edn_str(m, "channel") == "p"
	case: return {}, "not a Vspice datasheet file (no :vspice-datasheet)"
	}
	s.name = strings.clone(edn_str(m, "name"))
	s.desc = strings.clone(edn_str(m, "desc"))
	s.datasheet = strings.clone(edn_str(m, "datasheet"))
	errs := make([dynamic]string, context.temp_allocator)
	if vs, ok := edn_get(m, "values"); ok && edn_is_coll(vs) {
		for v, i in vs.items {
			k, kok := enum_from_name(SHEET_VALUE_NAMES, edn_str(v, "kind"))
			sv := Sheet_Value{kind = k, value = no_value(), cond = conds_from(v)}
			has := false
			for l in Value_Limit {
				// (:value: the typical, as the first sheets had it)
				x, xok := edn_get(v, VALUE_LIMIT_NAMES[l])
				if !xok && l == .Typ do x, xok = edn_get(v, "value")
				if xok && edn_is_num(x) do sv.value[l], has = edn_num(x), true
			}
			if !kok || !has {
				append(&errs, fmt.tprintf(":values item %d: needs a :kind (vth rdson …) and a numeric :min, :typ or :max", i + 1))
				continue
			}
			append(&s.values, sv)
		}
	}
	if cs, ok := edn_get(m, "curves"); ok && edn_is_coll(cs) {
		for cv, i in cs.items {
			k, kok := enum_from_name(CURVE_NAMES, edn_str(cv, "kind"))
			if !kok {
				append(&errs, fmt.tprintf(":curves item %d: unknown :kind %q", i + 1, edn_str(cv, "kind")))
				continue
			}
			c := Curve{kind = k, cond = conds_from(cv), normalized = edn_bool(cv, "normalized")}
			if g, gok := edn_get(cv, "graph"); gok && edn_is_num(g) do c.graph = max(0, int(edn_num(g)))
			c.straight = edn_str(cv, "join") == "straight"
			if ps, pok := edn_get(cv, "points"); pok && edn_is_coll(ps) {
				for p in ps.items {
					if edn_is_coll(p) && len(p.items) >= 2 && edn_is_num(p.items[0]) && edn_is_num(p.items[1]) do append(&c.points, [2]f64{edn_num(p.items[0]), edn_num(p.items[1])})
				}
			}
			if im, iok := edn_get(cv, "image"); iok && im.kind == .Map {
				c.image.file = strings.clone(edn_str(im, "file"))
				if x, ok2 := edn_get(im, "x"); ok2 do c.image.x = num4(x)
				if y, ok2 := edn_get(im, "y"); ok2 do c.image.y = num4(y)
				c.image.xlog = edn_bool(im, "xlog", CURVE_INFO[k].xlog)
				c.image.ylog = edn_bool(im, "ylog", CURVE_INFO[k].ylog)
				if st, ok2 := edn_get(im, "set"); ok2 && edn_is_coll(st) {
					for x in st.items do if edn_is_num(x) && int(edn_num(x)) >= 0 && int(edn_num(x)) < 4 do c.image.set += {int(edn_num(x))}
				}
			} else {
				c.image.xlog, c.image.ylog = CURVE_INFO[k].xlog, CURVE_INFO[k].ylog
			}
			append(&s.curves, c)
		}
	}
	dev := device_def(s.device)
	dev.model_default(&s)
	if md, ok := edn_get(m, "model"); ok && md.kind == .Map {
		dev.model_from_edn(&s, md)
		s.fitted = true
	}
	return s, strings.join(errs[:], "\n", context.temp_allocator)
}

sheet_to_edn :: proc(s: ^Datasheet) -> string {
	m := emap()
	emap_put(&m, "vspice-datasheet", ei(1))
	emap_put(&m, "device", ek(device_def(s.device).name))
	emap_put(&m, "name", es(s.name))
	emap_put(&m, "polarity", ek("p" if s.p_type else "n"))
	if len(s.desc) > 0 do emap_put(&m, "desc", es(s.desc))
	if len(s.datasheet) > 0 do emap_put(&m, "datasheet", es(s.datasheet))
	vs := evec()
	for v in s.values {
		x := emap()
		emap_put(&x, "kind", ek(SHEET_VALUE_NAMES[v.kind]))
		for l in Value_Limit do if value_has(v, l) do emap_put(&x, VALUE_LIMIT_NAMES[l], ef(v.value[l]))
		conds_put(&x, v.cond)
		append(&vs.items, x)
	}
	emap_put(&m, "values", vs)
	cs := evec()
	for &c in s.curves {
		x := emap()
		emap_put(&x, "kind", ek(CURVE_NAMES[c.kind]))
		conds_put(&x, c.cond)
		if c.normalized do emap_put(&x, "normalized", eb(true))
		if c.graph > 0 do emap_put(&x, "graph", ei(i64(c.graph)))
		if c.straight do emap_put(&x, "join", ek("straight"))
		ps := evec()
		for p in c.points do append(&ps.items, evec(ef(p[0]), ef(p[1])))
		emap_put(&x, "points", ps)
		if len(c.image.file) > 0 {
			im := emap()
			emap_put(&im, "file", es(c.image.file))
			emap_put(&im, "x", evec(ef(c.image.x[0]), ef(c.image.x[1]), ef(c.image.x[2]), ef(c.image.x[3])))
			emap_put(&im, "y", evec(ef(c.image.y[0]), ef(c.image.y[1]), ef(c.image.y[2]), ef(c.image.y[3])))
			emap_put(&im, "xlog", eb(c.image.xlog))
			emap_put(&im, "ylog", eb(c.image.ylog))
			st := evec()
			for i in 0 ..< 4 do if i in c.image.set do append(&st.items, ei(i64(i)))
			emap_put(&im, "set", st)
			emap_put(&x, "image", im)
		}
		append(&cs.items, x)
	}
	emap_put(&m, "curves", cs)
	if s.fitted do emap_put(&m, "model", device_def(s.device).model_to_edn(s))
	return sheet_edn_text(m, device_def(s.device).title)
}

// The file as people read it: one value or curve per line.
@(private = "file")
sheet_edn_text :: proc(m: Edn, device: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, tcat(";; a ", device, "'s datasheet values and curves (Vspice: Place › Model from datasheet)\n", generated_line(";;"), "{"))
	for i := 0; i + 1 < len(m.items); i += 2 {
		if i > 0 do strings.write_string(&b, "\n ")
		edn_write(&b, m.items[i])
		strings.write_byte(&b, ' ')
		v := m.items[i + 1]
		if v.kind == .Vector && len(v.items) > 0 {
			strings.write_byte(&b, '[')
			for x, j in v.items {
				if j > 0 do strings.write_string(&b, "\n  ")
				edn_write(&b, x)
			}
			strings.write_byte(&b, ']')
		} else do edn_write(&b, v)
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

// The line through a curve's points, as the editor draws it to compare with the picture
// (join_points), on the curve's axes: the picture's, or with none the ones the datasheet draws
// it on. (The fit is to the points: the model's equations fill in between them better.)
curve_line_points :: proc(c: ^Curve, n := 24) -> [][2]f64 {
	pic := len(c.image.file) > 0
	xlog := c.image.xlog if pic else c.image.xlog || CURVE_INFO[c.kind].xlog
	ylog := c.image.ylog if pic else c.image.ylog || CURVE_INFO[c.kind].ylog
	return join_points(c.points[:], xlog, ylog, c.straight, n)
}

// ---------------------------------------------------------------------------
// The fit's report, the same for every device: each curve's RMS error and each value's, as
// the model gives them (the device's curve_y and value_y).

Fit_Result :: struct {
	lines: [dynamic]string, // the report: the error of each curve and value, what is not in the model
	worst: f64, // the largest RMS error of a curve, %
	left:  [dynamic]string, // the device's fit: the parts of the model the datasheet does not give
	err:   string, // no model: what the datasheet must give first
}

// The conditions a value or curve must have to be used: all of its own but Tj, which is
// 25 °C when not given (the datasheet's "unless otherwise noted"). Nothing else is filled in.
value_missing :: proc(v: Sheet_Value) -> bit_set[Sheet_Cond] {
	miss: bit_set[Sheet_Cond]
	info := SHEET_VALUE_INFO[v.kind]
	for k in info.conds do if k not_in COND_DEFAULTED && k not_in info.optional && !given(v.cond[k]) do miss += {k}
	return miss
}

curve_missing :: proc(c: ^Curve) -> bit_set[Sheet_Cond] {
	miss: bit_set[Sheet_Cond]
	for k in CURVE_INFO[c.kind].conds do if k not_in COND_DEFAULTED && !given(c.cond[k]) do miss += {k}
	return miss
}

value_usable :: proc(v: Sheet_Value) -> bool {return value_given(v) && value_missing(v) == {}}
// A curve the fit can use: points, its conditions, and what a normalized one is relative to
// (curve_norm_missing).
curve_usable :: proc(s: ^Datasheet, c: ^Curve) -> bool {
	return len(c.points) > 0 && curve_missing(c) == {} && !curve_norm_missing(s, c)
}

// Whether c is normalized to a sheet value the sheet does not give (Zth/RthJC without RthJC:
// its shape alone, no scale).
curve_norm_missing :: proc(s: ^Datasheet, c: ^Curve) -> bool {
	if !c.normalized || CURVE_INFO[c.kind].norm != .To_Rth do return false
	for v in s.values do if v.kind == .Rthjc && value_usable(v) do return false
	return true
}

// Why a curve with points is not used: "give its VDS", "normalized: give RthJC …".
curve_unused_text :: proc(s: ^Datasheet, c: ^Curve) -> string {
	if miss := curve_missing(c); miss != {} do return tcat("give its ", conds_text(miss))
	if curve_norm_missing(s, c) do return tcat("normalized: give ", SHEET_VALUE_INFO[.Rthjc].label, ", the Rth it is relative to")
	return ""
}

// "VDS, ID"
conds_text :: proc(miss: bit_set[Sheet_Cond]) -> string {
	ns := make([dynamic]string, context.temp_allocator)
	for k in miss do append(&ns, SHEET_COND_LABELS[k])
	return strings.join(ns[:], ", ", context.temp_allocator)
}

// Fits the sheet's device model to what the sheet gives: its values and curves with their
// conditions (the others are not used, and the report says why); s.model is the fit. The
// report: each curve's and value's error, what was not used, what is not in the model.
sheet_fit :: proc(s: ^Datasheet) -> Fit_Result {
	u := s^
	u.values = make([dynamic]Sheet_Value, context.temp_allocator)
	u.curves = make([dynamic]Curve, context.temp_allocator)
	unused := make([dynamic]string, context.temp_allocator)
	for v in s.values {
		if value_usable(v) do append(&u.values, v)
		else if value_given(v) do append(&unused, tcat(SHEET_VALUE_INFO[v.kind].label, " (give its ", conds_text(value_missing(v)), ")"))
	}
	for &c in s.curves {
		if curve_usable(s, &c) do append(&u.curves, c)
		else if len(c.points) > 0 do append(&unused, tcat(CURVE_INFO[c.kind].title, curve_cond_text(&c), " (", curve_unused_text(s, &c), ")"))
	}
	res := device_def(s.device).fit(&u)
	s.model, s.fitted = u.model, len(res.err) == 0
	if len(res.err) > 0 do return res
	sheet_fit_report(s, &res)
	if len(unused) > 0 do append(&res.lines, tcat("not used: ", strings.join(unused[:], "; ", context.temp_allocator)))
	if len(res.left) > 0 do append(&res.lines, tcat("not in the model (not in the datasheet): ", strings.join(res.left[:], "; ", context.temp_allocator)))
	return res
}

// A point as the model's own sense takes it (a P-channel part's by magnitudes; the curves
// against Tj, time or gate charge keep their x).
curve_point :: proc(c: ^Curve, p: [2]f64) -> [2]f64 {
	x, y := p[0], p[1]
	#partial switch c.kind {
	case .Zth: return {x, abs(y)}
	}
	if c.kind in TJ_CURVES do return {x, abs(y)}
	return {abs(x), abs(y)}
}

// A curve's y unit: none when normalized (a ratio).
curve_y_unit :: proc(c: ^Curve) -> string {return "" if c.normalized else CURVE_INFO[c.kind].yu}

// The transient thermal impedance of a Foster network (rth, tau: its RC stages; tau 0, no
// capacity: at once) for a pulse of length t: a single pulse (duty 0), or one of a train at
// duty cycle D (period t/D) in steady state, each stage then peaking at
// R·(1 - e^(-t/τ))/(1 - e^(-t/(D·τ))). D 1: the steady state, Rth.
foster_zth :: proc(rth, tau: []f64, t: f64, duty := 0.0) -> f64 {
	z := 0.0
	for r, i in rth {
		if tau[i] <= 0 || duty >= 1 {
			z += r
			continue
		}
		rise := 1 - math.exp(-t / tau[i])
		if duty > 0 do rise /= 1 - math.exp(-t / (duty * tau[i]))
		z += r * rise
	}
	return z
}

// Is a curve's error a ratio (currents, capacitances, resistances: over decades)?
curve_log_err :: proc(k: Curve_Kind) -> bool {
	#partial switch k {
	case .Vth_Tj, .Bv_Tj, .Gate_Charge, .Rdson_Tj: return false
	}
	return true
}

// How a curve's points are compared with the model: its size (largest |y|), its floor (the y
// below which points are not told apart from 0), its axes, and how precisely its points are
// read on each (sx, sy: in the axis' units, on a log axis in the log of a ratio). From a
// picture a hundredth of its calibrated span (a pixel or the line's width: a line traced along
// the axis of a 20 A graph reads 30 mA where the current is nothing); typed, a thousandth of
// the points' span. The floor: on a picture's linear axis that hundredth of the top, else a
// ten-thousandth.
Curve_Scale :: struct {
	ymax, floor: f64,
	xlog, ylog:  bool,
	sx, sy:      f64,
}

curve_scale :: proc(c: ^Curve) -> Curve_Scale {
	sc: Curve_Scale
	pic := len(c.image.file) > 0
	sc.xlog = c.image.xlog if pic else c.image.xlog || CURVE_INFO[c.kind].xlog
	sc.ylog = c.image.ylog if pic else c.image.ylog || CURVE_INFO[c.kind].ylog
	lo, hi := [2]f64{max(f64), max(f64)}, [2]f64{-max(f64), -max(f64)}
	for p in c.points {
		q := curve_point(c, p)
		sc.ymax = max(sc.ymax, abs(q[1]))
		for k in 0 ..< 2 {
			if (sc.ylog if k == 1 else sc.xlog) && q[k] <= 0 do continue
			lo[k] = min(lo[k], q[k])
			hi[k] = max(hi[k], q[k])
		}
	}
	sc.floor = (1e-2 if pic && !sc.ylog else 1e-4) * sc.ymax
	span :: proc(a, b: f64, lg: bool) -> f64 {
		if !lg do return abs(b - a)
		if a <= 0 || b <= 0 do return 0
		return abs(math.ln(b / a))
	}
	if pic && calibrated(&c.image) {
		// the picture's span: a curve's points may fill a little of it
		sc.sx = 1e-2 * span(abs(c.image.x[1]), abs(c.image.x[3]), sc.xlog) if sc.xlog else 1e-2 * abs(c.image.x[3] - c.image.x[1])
		sc.sy = 1e-2 * span(abs(c.image.y[1]), abs(c.image.y[3]), sc.ylog) if sc.ylog else 1e-2 * abs(c.image.y[3] - c.image.y[1])
	} else if lo[0] <= hi[0] && lo[1] <= hi[1] {
		sc.sx = 1e-3 * span(lo[0], hi[0], sc.xlog)
		sc.sy = 1e-3 * span(lo[1], hi[1], sc.ylog)
	}
	return sc
}

// One reading step in x at x (curve_scale's sx).
curve_x_step :: proc(sc: Curve_Scale, x: f64) -> f64 {
	if sc.xlog do return abs(x) * (math.exp(sc.sx) - 1)
	return sc.sx
}

// How far the model is from a point q (curve_point): y the model's y at q's x, y_h one reading
// step further (curve_x_step), dydx the data's slope there (from the points beside it). The
// error in y – for a ratio curve (curve_log_err) the log of the ratio, each side raised by the
// floor; else the difference over the point's value (near 0: over a twentieth of the top) –
// and where the curve is steep, the error along x instead: a point is read as uncertain in x
// as in y, and on a steep stretch (a threshold, a knee) a few mV of VGS are a large y. The
// effective-variance method: the y error over √(1 + k²), k the change over one x step in y
// steps. k is the smaller of the model's and the data's: where the data is flat the y error
// stands whatever the model does (a model made steep gains nothing), and where the model is
// flat on a steep stretch of the data it is that far off. The fit's residual and the report's.
curve_point_err :: proc(c: ^Curve, sc: Curve_Scale, q: [2]f64, y, y_h, dydx: f64) -> f64 {
	err :: proc(c: ^Curve, sc: Curve_Scale, q: [2]f64, y: f64) -> f64 {
		if curve_log_err(c.kind) do return math.ln(abs(y) + sc.floor) - math.ln(q[1] + sc.floor)
		return (y - q[1]) / max(abs(q[1]), 0.05 * sc.ymax, 1e-12)
	}
	e := err(c, sc, q, y)
	// one y step at the point, in y and in the error's terms
	dy := abs(q[1]) * sc.sy if sc.ylog else sc.sy
	scale := 1 / (q[1] + sc.floor) if curve_log_err(c.kind) else 1 / max(abs(q[1]), 0.05 * sc.ymax, 1e-12)
	ey := dy * scale
	if !(ey > 0) || math.is_nan(y_h) || math.is_inf(y_h) do return e
	k_model := abs(err(c, sc, q, y_h) - e) / ey
	k_data := abs(dydx) * curve_x_step(sc, q[0]) / dy
	k := min(k_model, k_data)
	if math.is_nan(k) || math.is_inf(k) do return e
	return e / math.sqrt(1 + k * k)
}

// Each point's error (curve_point_err) for the device's model as it is now, appended to out.
curve_point_errs :: proc(s: ^Datasheet, c: ^Curve, out: ^[dynamic]f64) {
	dev := device_def(s.device)
	sc := curve_scale(c)
	n := len(c.points)
	qs := make([][2]f64, n, context.temp_allocator)
	for p, i in c.points do qs[i] = curve_point(c, p)
	// the data's slope at each point: between the points beside it in x
	order := make([]int, n, context.temp_allocator)
	for i in 0 ..< n do order[i] = i
	for j in 1 ..< n {
		for k := j; k > 0 && qs[order[k]][0] < qs[order[k - 1]][0]; k -= 1 do order[k], order[k - 1] = order[k - 1], order[k]
	}
	slope := make([]f64, n, context.temp_allocator)
	for j in 0 ..< n {
		a, b := order[max(j - 1, 0)], order[min(j + 1, n - 1)]
		dx := qs[b][0] - qs[a][0]
		slope[order[j]] = (qs[b][1] - qs[a][1]) / dx if dx != 0 else math.inf_f64(1)
	}
	for q, i in qs {
		y := dev.curve_y(s, c, q[0])
		y_h := dev.curve_y(s, c, q[0] + curve_x_step(sc, q[0]))
		append(out, curve_point_err(c, sc, q, y, y_h, slope[i]))
	}
}

// RMS error of a curve, % (of the ratio for currents, capacitances and resistances).
curve_error :: proc(s: ^Datasheet, c: ^Curve) -> f64 {
	if len(c.points) == 0 do return 0
	if !curve_usable(s, c) do return nan()
	errs := make([dynamic]f64, context.temp_allocator)
	curve_point_errs(s, c, &errs)
	sum := 0.0
	for e in errs {
		x := math.exp(abs(e)) - 1 if curve_log_err(c.kind) else e // (2× or ½×: 100 %)
		sum += x * x
	}
	return 100 * math.sqrt(sum / f64(len(errs)))
}

// " (VDS 5 V, Tj 25 °C)"
curve_cond_text :: proc(c: ^Curve) -> string {
	parts := make([dynamic]string, context.temp_allocator)
	for k in CURVE_INFO[c.kind].conds do if given(c.cond[k]) do append(&parts, tcat(SHEET_COND_LABELS[k], " ", show_quantity(c.cond[k], SHEET_COND_UNITS[k])))
	if len(parts) == 0 do return ""
	return tcat(" (", strings.join(parts[:], ", ", context.temp_allocator), ")")
}

sheet_fit_report :: proc(s: ^Datasheet, res: ^Fit_Result) {
	dev := device_def(s.device)
	for &c in s.curves {
		if !curve_usable(s, &c) do continue
		e := curve_error(s, &c)
		res.worst = max(res.worst, e)
		append(&res.lines, fmt.tprintf("%s%s: %.1f %% RMS over %d points", CURVE_INFO[c.kind].title, curve_cond_text(&c), e, len(c.points)))
	}
	for v in s.values {
		if !value_usable(v) do continue
		x, ok := dev.value_y(s, v)
		if !ok || !given(x) do continue
		text, _ := value_fit_text(s, v, x)
		append(&res.lines, fmt.tprintf("%s: %s, model %s", SHEET_VALUE_INFO[v.kind].label, value_text(v), text))
	}
}

// A row's columns as the report shows them: "1.3 V" (a typical alone), else
// "min 700 mV, typ 900 mV, max 1.3 V" (the ones given).
value_text :: proc(v: Sheet_Value) -> string {
	unit := SHEET_VALUE_INFO[v.kind].unit
	if !value_has(v, .Min) && !value_has(v, .Max) do return show_quantity(abs(v.value[.Typ]), unit)
	parts := make([dynamic]string, context.temp_allocator)
	for l in Value_Limit do if value_has(v, l) do append(&parts, tcat(VALUE_LIMIT_NAMES[l], " ", show_quantity(abs(v.value[l]), unit)))
	return strings.join(parts[:], ", ", context.temp_allocator)
}

// Whether the quantity k is shown otherwise than by min and max: a typical value of it, or a
// curve that shows it (SHEET_VALUE_INFO's curves).
value_shown :: proc(s: ^Datasheet, k: Sheet_Value_Kind) -> bool {
	for w in s.values do if w.kind == k && value_has(w, .Typ) && value_usable(w) do return true
	// (a normalized curve shows its shape, not the quantity)
	for &c in s.curves do if c.kind in SHEET_VALUE_INFO[k].curves && !c.normalized && curve_usable(s, &c) do return true
	return false
}

// What the fit brings the model's v to: its typical. Without one, and with the quantity not
// shown otherwise (value_shown), the middle of its min and max, or the one of them it has;
// shown otherwise, nothing (the curves and typical values are fitted). Its min and max bound
// the model besides (within_limit).
value_target :: proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {
	if value_has(v, .Typ) do return v.value[.Typ], true
	if value_shown(s, v.kind) do return 0, false
	x := value_nominal(v)
	return x, given(x)
}

// Whether the model's x keeps v's min or max l (by magnitude); one not given is kept.
within_limit :: proc(v: Sheet_Value, l: Value_Limit, x: f64) -> bool {
	if !value_has(v, l) do return true
	#partial switch l {
	case .Max: return abs(x) <= abs(v.value[l]) * (1 + 1e-9)
	case .Min: return abs(x) >= abs(v.value[l]) * (1 - 1e-9)
	}
	return true
}

// The model's x for row v as the report and the editor show it, and whether it is off: a
// min or max passed by how much ("1.42 V (9.2 % past the max)"); else the typical's (or the
// one limit's, fitted to) error ("60.3 mΩ (+0.4 %)"), off over 10 %; else "43 mΩ (within)".
value_fit_text :: proc(s: ^Datasheet, v: Sheet_Value, x: f64) -> (text: string, off: bool) {
	q := show_quantity(x, SHEET_VALUE_INFO[v.kind].unit)
	for l in VALUE_BOUNDS do if !within_limit(v, l, x) {
		return fmt.tprintf("%s (%.1f %% past the %s)", q, abs(abs(x) / abs(v.value[l]) - 1) * 100, VALUE_LIMIT_NAMES[l]), true
	}
	t, has := value_target(s, v)
	if !has || (!value_has(v, .Typ) && value_has(v, .Min) && value_has(v, .Max)) do return tcat(q, " (within)"), false
	e := (abs(x) / abs(t) - 1) * 100
	if abs(e) < 0.05 do e = 0 // (not "-0.0 %")
	return fmt.tprintf("%s (%+.1f %%)", q, e), abs(e) > 10
}

// ---------------------------------------------------------------------------
// The devices

Device_Kind :: enum u8 {Mosfet}

// A device's model, as its kind keeps it.
Device_Model :: union {
	Mos_Model,
}

// What a device is to the datasheet editor and to --datasheet-model: its datasheet (the values
// and curves it gives) and its model (made, fitted, written as a library, checked).
Device_Def :: struct {
	name:           string, // in the file (:device :mosfet)
	title:          string, // "MOSFET"
	part:           string, // a new sheet's part name
	polarity:       [2]string, // "N-channel", "P-channel"
	values:         []Sheet_Value_Kind, // the ones its datasheet gives, in its order
	common:         bit_set[Sheet_Value_Kind], // offered (empty) in a new sheet
	curves:         bit_set[Curve_Kind],
	model_default:  proc(s: ^Datasheet), // the typical model, before a fit
	model_to_edn:   proc(s: ^Datasheet) -> Edn,
	model_from_edn: proc(s: ^Datasheet, e: Edn),
	fit:            proc(s: ^Datasheet) -> Fit_Result, // from the usable values and curves (sheet_fit)
	curve_y:        proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64, // the model's y at x (by magnitude)
	value_y:        proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool), // a value as the model gives it
	lib_text:       proc(s: ^Datasheet, made_from: string, report: []string) -> string, // the library
	check:          proc(s: ^Datasheet, lib, work: string) -> [dynamic]Check_Row, // on the simulators
}

device_def :: proc(k: Device_Kind) -> Device_Def {
	switch k {
	case .Mosfet: return mosfet_device()
	}
	return {}
}

device_by_name :: proc(name: string) -> (Device_Kind, bool) {
	for k in Device_Kind do if device_def(k).name == name do return k, true
	return {}, false
}

// ":mosfet …", for an error
device_names :: proc() -> string {
	ns := make([dynamic]string, context.temp_allocator)
	for k in Device_Kind do append(&ns, tcat(":", device_def(k).name))
	return strings.join(ns[:], " ", context.temp_allocator)
}
