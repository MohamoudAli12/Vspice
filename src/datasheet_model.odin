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

import "core:bytes"
import "core:encoding/base64"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import "core:time"

// A device's datasheet as Vspice keeps it, to make the device's model from: its values (Vth,
// Rds(on), capacitances …, each with its test conditions) and its curves (points, with the
// picture they were read from), saved as <name>.datasheet.edn (datasheet.odin: the datasheet
// documents linked to parts). The device (Device_Def, at the
// end: MOSFET, diode, transistor …) says which values and curves its datasheet gives, and
// makes, fits, writes and checks its model. A part of the second polarity (P-channel …) is
// given by magnitudes (Vth 2 V, not -2 V), its conditions too.
//
//   {:vspice-datasheet 1 :device :mosfet :name "XY100N04" :polarity :n :desc "40 V, 1.5 mΩ"
//    :datasheet "…pdf"
//    :values [{:kind :vth :value 2.8 :id 250e-6} {:kind :rdson :value 1.5e-3 :vgs 10 :id 50} …]
//    :curves [{:kind :transfer :vds 5 :tj 25 :points [[3 0.8] [4 20] …]
//              :image {:file "transfer.png" :x [px val px val] :y [px val px val] :xlog false :ylog true}} …]
//    :model {…}       ; the last fit (the device's)
//    :pictures [{:file "transfer.png" :data "<base64, in lines>"} …]}
//
// (A {:vspice-mosfet 1 :channel :p …} file, as the first ones were, reads as a MOSFET's.)

Sheet_Value_Kind :: enum u8 {
	Vth, Rdson, Gfs, Bvdss, Idss, Rg, Ciss, Coss, Crss, Qg, Qgs, Qgd, Vsd, Trr, Qrr, Rthjc, Rthja,
	Vf, Ir, Vbr, Cj, Trr_D, Qrr_D, // a diode's
	Hfe, Vcesat, Vbesat, Vbe, Bvceo, Bvcbo, Bvebo, Icbo, Ft, Cob, Cib, Ts, // a bipolar transistor's
	Vgsoff, Idss_J, Gfs_J, Gos, Igss, Bvgss, Vgsf, Ciss_J, Crss_J, // a JFET's
}

// (A name is a device's: two devices may each have a "trr", given at their own conditions.)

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
	.Rthja = "rthja",
	.Vf    = "vf",
	.Ir    = "ir",
	.Vbr   = "vbr",
	.Cj    = "cj",
	.Trr_D = "trr",
	.Qrr_D = "qrr",
	.Hfe    = "hfe",
	.Vcesat = "vcesat",
	.Vbesat = "vbesat",
	.Vbe    = "vbe",
	.Bvceo  = "bvceo",
	.Bvcbo  = "bvcbo",
	.Bvebo  = "bvebo",
	.Icbo   = "icbo",
	.Ft     = "ft",
	.Cob    = "cob",
	.Cib    = "cib",
	.Ts     = "ts",
	.Vgsoff = "vgsoff",
	.Idss_J = "idss",
	.Gfs_J  = "gfs",
	.Gos    = "gos",
	.Igss   = "igss",
	.Bvgss  = "bvgss",
	.Vgsf   = "vgsf",
	.Ciss_J = "ciss",
	.Crss_J = "crss",
}

// The symbol as datasheets print it, its unit, and the conditions it is given at.
Sheet_Value_Info :: struct {
	label, unit: string,
	conds:       bit_set[Sheet_Cond],
	desc:        string,
	optional:    bit_set[Sheet_Cond], // besides Tj: conditions the value is used without
	curves:      bit_set[Curve_Kind], // the curves that show it too (its min and max then only bound the model)
}

Sheet_Cond :: enum u8 {Vgs, Vds, Id, Tj, Vdd, Didt, Duty, If, Vr, Ir, Irr, Ic, Ib, Ib2, Ic_Ib, Vce, Vcb, Veb, Ie, Ig}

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
	.If   = "if",
	.Vr   = "vr",
	.Ir   = "ir",
	.Irr  = "irr",
	.Ic   = "ic",
	.Ib   = "ib",
	.Ib2  = "ib2",
	.Ic_Ib = "ic-ib",
	.Vce  = "vce",
	.Vcb  = "vcb",
	.Veb  = "veb",
	.Ie   = "ie",
	.Ig   = "ig",
}
SHEET_COND_LABELS := [Sheet_Cond]string {
	.Vgs  = "VGS",
	.Vds  = "VDS",
	.Id   = "ID",
	.Tj   = "Tj",
	.Vdd  = "VDD",
	.Didt = "di/dt",
	.Duty = "D",
	.If   = "IF",
	.Vr   = "VR",
	.Ir   = "IR",
	.Irr  = "Irr",
	.Ic   = "IC",
	.Ib   = "IB",
	.Ib2  = "IB2",
	.Ic_Ib = "IC/IB",
	.Vce  = "VCE",
	.Vcb  = "VCB",
	.Veb  = "VEB",
	.Ie   = "IE",
	.Ig   = "IG",
}
SHEET_COND_UNITS := [Sheet_Cond]string {
	.Vgs  = "V",
	.Vds  = "V",
	.Id   = "A",
	.Tj   = "°C",
	.Vdd  = "V",
	.Didt = "A/s",
	.Duty = "", // a duty cycle: 0.5, 0.02
	.If   = "A",
	.Vr   = "V",
	.Ir   = "A",
	.Irr  = "A",
	.Ic   = "A",
	.Ib   = "A",
	.Ib2  = "A",
	.Ic_Ib = "", // a ratio: 10
	.Vce  = "V",
	.Vcb  = "V",
	.Veb  = "V",
	.Ie   = "A",
	.Ig   = "A",
}

SHEET_VALUE_INFO := [Sheet_Value_Kind]Sheet_Value_Info {
	.Vth   = {
		"VGS(th)", "V", {.Id, .Vds, .Tj}, "Gate threshold voltage (VDS = VGS when VDS is not given)", {.Vds},
		{.Transfer, .Output, .Rdson_Vgs},
	},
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
	.Rthjc = {
		"RthJC", "°C/W", {},
		"Thermal resistance, junction to case (or to the lead or tab, RthJL): the self-heating model ends at the " +
		"case, TC",
		{}, {.Zth},
	},
	.Rthja = {
		"RthJA", "°C/W", {},
		"Thermal resistance, junction to ambient, on the datasheet's board: without RthJC the self-heating model " +
		"ends at the ambient, TA",
		{}, {.Zth},
	},
	.Vf    = {"VF", "V", {.If, .Tj}, "Forward voltage", {}, {.Forward}},
	.Ir    = {"IR", "A", {.Vr, .Tj}, "Reverse (leakage) current", {}, {.Reverse}},
	.Vbr   = {"V(BR)", "V", {.Ir, .Tj}, "Reverse breakdown voltage", {}, {}},
	.Cj    = {"CT", "F", {.Vr}, "Capacitance (total or junction's, 1 MHz)", {}, {.Cj}},
	.Trr_D = {
		"trr", "s", {.If, .Didt, .Ir, .Irr},
		"Reverse recovery time: at IF and di/dt (a ramp), or switched from IF to IR, measured to Irr (often a tenth " +
		"of IR)",
		{.Didt, .Ir, .Irr}, {},
	},
	.Qrr_D = {
		"Qrr", "C", {.If, .Didt, .Ir},
		"Reverse recovery charge or stored charge QS: at IF and di/dt (a ramp), or switched from IF to IR",
		{.Didt, .Ir}, {},
	},
	.Hfe    = {"hFE", "", {.Ic, .Vce, .Tj}, "DC current gain", {}, {.Hfe_Ic}},
	.Vcesat = {"VCE(sat)", "V", {.Ic, .Ib, .Tj}, "Collector-emitter saturation voltage", {}, {.Vcesat_Ic, .Vcesat_Ib}},
	.Vbesat = {
		"VBE(sat)", "V", {.Ic, .Ib, .Tj}, "Base-emitter saturation voltage", {}, {.Vbesat_Ic, .Vbe_Ic, .Transfer_B},
	},
	.Vbe    = {
		"VBE(on)", "V", {.Ic, .Vce, .Tj}, "Base-emitter voltage in the active region", {},
		{.Vbe_Ic, .Transfer_B, .Vbesat_Ic},
	},
	.Bvceo  = {"V(BR)CEO", "V", {.Ic, .Tj}, "Collector-emitter breakdown voltage, the base open", {}, {}},
	.Bvcbo  = {
		"V(BR)CBO", "V", {.Ic, .Tj}, "Collector-base breakdown voltage, the emitter open (V(BR)CES is nearly the same)",
		{}, {},
	},
	.Bvebo  = {"V(BR)EBO", "V", {.Ie, .Tj}, "Emitter-base breakdown voltage, the collector open", {}, {}},
	.Icbo   = {
		"ICBO", "A", {.Vcb, .Tj}, "Collector cut-off current (ICES or ICEX, given at VCE, too: its VCE as VCB)", {},
		{.Hfe_Ic},
	},
	.Ft     = {"fT", "Hz", {.Ic, .Vce, .Tj}, "Transition frequency (gain-bandwidth product)", {}, {.Ft_Ic}},
	.Cob    = {"Cob", "F", {.Vcb}, "Output capacitance: collector-base, the emitter open (Ccb, Cc, Cobo)", {}, {.Cob}},
	.Cib    = {"Cib", "F", {.Veb}, "Input capacitance: emitter-base, the collector open (Ceb, Ce, Cibo)", {}, {.Cib}},
	.Ts     = {
		"ts", "s", {.Ic, .Ib, .Ib2, .Tj},
		"Storage time: switched off from saturation, the base current from IB (IB1) to -IB2", {}, {},
	},
	.Vgsoff = {
		"VGS(off)", "V", {.Id, .Vds, .Tj}, "Gate-source cut-off voltage (VP, pinch-off), by its magnitude", {},
		{.Transfer, .Rdson_Vgs},
	},
	.Idss_J = {"IDSS", "A", {.Vds, .Tj}, "Zero gate voltage drain current (VGS = 0)", {}, {.Transfer, .Output}},
	.Gfs_J  = {
		"gfs", "S", {.Vds, .Vgs, .Tj}, "Forward transconductance (yfs), mostly at VGS 0", {},
		{.Transfer, .Output, .Gfs_Id, .Gfs_Vgs},
	},
	.Gos    = {"gos", "S", {.Vds, .Vgs, .Tj}, "Output conductance (yos), mostly at VGS 0", {}, {.Output}},
	.Igss   = {"IGSS", "A", {.Vgs, .Tj}, "Gate reverse current (VDS = 0)", {}, {}},
	.Bvgss  = {"V(BR)GSS", "V", {.Ig, .Tj}, "Gate-source breakdown voltage (VDS = 0)", {}, {}},
	.Vgsf   = {"VGS(f)", "V", {.Ig, .Tj}, "Gate-source forward voltage (VDS = 0)", {}, {}},
	.Ciss_J = {"Ciss", "F", {.Vds, .Vgs}, "Input capacitance", {}, {.Ciss_Vgs, .Cgs_Vr}},
	.Crss_J = {"Crss", "F", {.Vds, .Vgs}, "Reverse transfer capacitance", {}, {.Crss_Vgs, .Cgd_Vr}},
}

// The conditions of the two ways a value is tested in, of which a row gives one's (a diode's
// recovery: ramped down at di/dt, or switched to IR); none: one way, the needed conditions.
value_tests :: proc(k: Sheet_Value_Kind) -> [2]bit_set[Sheet_Cond] {
	#partial switch k {
	case .Trr_D: return {{.Didt}, {.Ir, .Irr}}
	case .Qrr_D: return {{.Didt}, {.Ir}}
	}
	return {}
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

Curve_Kind :: enum u8 {
	Transfer, Output, Rdson_Id, Rdson_Vgs, Rdson_Tj, Vth_Tj, Ciss, Coss, Crss, Diode, Bv_Tj, Gate_Charge, Zth, Forward,
	Reverse, Cj,
	Hfe_Ic, Vcesat_Ic, Vbesat_Ic, Vbe_Ic, Transfer_B, Output_B, Vcesat_Ib, Cob, Cib, Ft_Ic, // a bipolar transistor's
	Gfs_Id, Gfs_Vgs, Ciss_Vgs, Crss_Vgs, Cgs_Vr, Cgd_Vr, // a JFET's
}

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
	.Forward     = "forward",
	.Reverse     = "reverse",
	.Cj          = "cj",
	.Hfe_Ic      = "hfe-ic",
	.Vcesat_Ic   = "vcesat-ic",
	.Vbesat_Ic   = "vbesat-ic",
	.Vbe_Ic      = "vbe-ic",
	.Transfer_B  = "transfer",
	.Output_B    = "output",
	.Vcesat_Ib   = "vcesat-ib",
	.Cob         = "cob",
	.Cib         = "cib",
	.Ft_Ic       = "ft-ic",
	.Gfs_Id      = "gfs-id",
	.Gfs_Vgs     = "gfs-vgs",
	.Ciss_Vgs    = "ciss",
	.Crss_Vgs    = "crss",
	.Cgs_Vr      = "cgs",
	.Cgd_Vr      = "cgd",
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
// a sheet value, RthJC or RthJA: curve_ambient), or the table's hFE (sheet_hfe_ref).
Curve_Norm :: enum u8 {None, To_25C, To_Rth, To_Hfe}
CURVE_NORM_TEXT := [Curve_Norm]string{
	.None = "", .To_25C = "Normalized (1 at 25 °C)", .To_Rth = "Normalized (Zth/Rth)",
	.To_Hfe = "Normalized (1 at the table's hFE)",
}
// The value such a curve is relative to, which the sheet must give.
CURVE_NORM_NEEDS := #partial [Curve_Norm]string{.To_Rth = "RthJC or RthJA", .To_Hfe = "hFE"}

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
	.Zth         = {"Transient thermal impedance", "tp", "Zth", "s", "°C/W", {.Duty}, true, true, .To_Rth},
	.Forward     = {"Forward characteristic", "VF", "IF", "V", "A", {.Tj}, false, true, .None},
	.Reverse     = {"Reverse current", "VR", "IR", "V", "A", {.Tj}, false, true, .None},
	.Cj          = {"Capacitance", "VR", "CT", "V", "F", {}, false, false, .None},
	.Hfe_Ic      = {"Current gain vs collector current", "IC", "hFE", "A", "", {.Vce, .Tj}, true, false, .To_Hfe},
	.Vcesat_Ic   = {
		"Saturation voltage VCE(sat) vs collector current", "IC", "VCE(sat)", "A", "V", {.Ic_Ib, .Tj}, true, false,
		.None,
	},
	.Vbesat_Ic   = {
		"Saturation voltage VBE(sat) vs collector current", "IC", "VBE(sat)", "A", "V", {.Ic_Ib, .Tj}, true, false,
		.None,
	},
	.Vbe_Ic      = {
		"Base-emitter voltage vs collector current", "IC", "VBE(on)", "A", "V", {.Vce, .Tj}, true, false, .None,
	},
	.Transfer_B  = {
		"Collector current vs base-emitter voltage", "VBE", "IC", "V", "A", {.Vce, .Tj}, false, true, .None,
	},
	.Output_B    = {"Output characteristic", "VCE", "IC", "V", "A", {.Ib, .Tj}, false, false, .None},
	.Vcesat_Ib   = {"Collector-emitter voltage vs base current", "IB", "VCE", "A", "V", {.Ic, .Tj}, true, false, .None},
	.Cob         = {"Output capacitance Cob", "VR", "Cob", "V", "F", {}, true, true, .None},
	.Cib         = {"Input capacitance Cib", "VR", "Cib", "V", "F", {}, true, true, .None},
	.Ft_Ic       = {"Transition frequency vs collector current", "IC", "fT", "A", "Hz", {.Vce, .Tj}, true, true, .None},
	.Gfs_Id      = {"Transconductance vs drain current", "ID", "gfs", "A", "S", {.Vds, .Tj}, true, true, .None},
	.Gfs_Vgs     = {"Transconductance vs gate voltage", "VGS", "gfs", "V", "S", {.Vds, .Tj}, false, false, .None},
	.Ciss_Vgs    = {"Capacitance Ciss", "VGS", "Ciss", "V", "F", {.Vds}, false, true, .None},
	.Crss_Vgs    = {"Capacitance Crss", "VGS", "Crss", "V", "F", {.Vds}, false, true, .None},
	.Cgs_Vr      = {"Capacitance Cgs", "VR", "Cgs", "V", "F", {}, true, true, .None},
	.Cgd_Vr      = {"Capacitance Cgd", "VR", "Cgd", "V", "F", {}, true, true, .None},
}

Curve :: struct {
	kind:       Curve_Kind,
	cond:       [Sheet_Cond]f64,
	normalized: bool, // y relative to what CURVE_INFO's norm says
	points:     [dynamic][2]f64,
	image:      Graph_Picture,
	graph:      int, // curves read from one picture (the lines of a graph) share it; 0: alone
	ambient:    bool, // a Zth to the ambient, where RthJC and RthJA do not say (curve_ambient)
	straight:   bool, // drawn with straight lines between the points, not a smooth curve (:join :straight)
}

// A picture kept in the sheet, so the sheet opens with it on any computer: its file's bytes as
// they are, under the name the curves read from it give (image.file).
Sheet_Picture :: struct {
	file: string,
	data: []u8,
}

Datasheet :: struct {
	device:                Device_Kind,
	name, desc, datasheet: string,
	p_type:                bool, // the second polarity: P-channel (PNP …)
	values:                [dynamic]Sheet_Value,
	curves:                [dynamic]Curve,
	pictures:              [dynamic]Sheet_Picture,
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
	for p in s.pictures {
		delete(p.file)
		delete(p.data)
	}
	delete(s.pictures)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Pictures

// A picture file's type by its first bytes, as a file extension ("": not a picture read here).
picture_type :: proc(data: []u8) -> string {
	switch {
	case bytes.has_prefix(data, {0x89, 'P', 'N', 'G'}): return ".png"
	case bytes.has_prefix(data, {0xff, 0xd8, 0xff}): return ".jpg"
	case bytes.has_prefix(data, {'B', 'M'}): return ".bmp"
	}
	return ""
}

// The sheet's picture of a name (nil: it has none, the file was not found).
sheet_picture :: proc(s: ^Datasheet, file: string) -> ^Sheet_Picture {
	for &p in s.pictures do if p.file == file do return &p
	return nil
}

// Keeps a picture in the sheet; the name it has there: its file's, numbered when another
// picture has that one.
sheet_keep_picture :: proc(s: ^Datasheet, path: string, data: []u8) -> string {
	name := base_name(path)
	for n := 2; ; n += 1 {
		p := sheet_picture(s, name)
		if p == nil do break
		if bytes.equal(p.data, data) do return p.file
		name = fmt.tprintf("%s (%d)%s", stem_name(path), n, filepath.ext(path))
	}
	append(&s.pictures, Sheet_Picture{strings.clone(name), bytes.clone(data)})
	return s.pictures[len(s.pictures) - 1].file
}

// Keeps in the sheet the pictures its curves only give the path of (from dir, the sheet's
// folder, or absolute), where the file is there.
sheet_keep_pictures :: proc(s: ^Datasheet, dir: string) {
	for c in s.curves {
		if len(c.image.file) == 0 || sheet_picture(s, c.image.file) != nil do continue
		file := tcat(c.image.file)
		data, ok := read_bytes(file if is_abs(file) else path_join(dir, file), context.temp_allocator)
		if !ok || len(picture_type(data)) == 0 do continue
		name := sheet_keep_picture(s, file, data)
		for &d in s.curves do if d.image.file == file do set_str(&d.image.file, name)
	}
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
	if edn_is_coll(v) {
		for i in 0 ..< min(4, len(v.items)) do if edn_is_num(v.items[i]) do out[i] = edn_num(v.items[i])
	}
	return
}

// The sheet in an EDN text; errors as lines.
sheet_from_edn :: proc(text: string) -> (s: Datasheet, err: string) {
	m, perr := edn_parse(utf8_text(text), context.temp_allocator)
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
	dev := device_def(s.device)
	errs := make([dynamic]string, context.temp_allocator)
	if vs, ok := edn_get(m, "values"); ok && edn_is_coll(vs) {
		for v, i in vs.items {
			k: Sheet_Value_Kind
			kok := false
			for x in dev.values do if SHEET_VALUE_NAMES[x] == edn_str(v, "kind") do k, kok = x, true
			sv := Sheet_Value{kind = k, value = no_value(), cond = conds_from(v)}
			has := false
			for l in Value_Limit {
				// (:value: the typical, as the first sheets had it)
				x, xok := edn_get(v, VALUE_LIMIT_NAMES[l])
				if !xok && l == .Typ do x, xok = edn_get(v, "value")
				if xok && edn_is_num(x) do sv.value[l], has = edn_num(x), true
			}
			if !kok || !has {
				names := make([dynamic]string, context.temp_allocator)
				for x in dev.values do append(&names, SHEET_VALUE_NAMES[x])
				append(&errs, fmt.tprintf(
					":values item %d: needs a :kind (%s) and a numeric :min, :typ or :max", i + 1,
					strings.join(names[:], " ", context.temp_allocator),
				))
				continue
			}
			append(&s.values, sv)
		}
	}
	if cs, ok := edn_get(m, "curves"); ok && edn_is_coll(cs) {
		for cv, i in cs.items {
			// (a name is a device's)
			k: Curve_Kind
			kok := false
			for j in device_def(s.device).curves do if CURVE_NAMES[j] == edn_str(cv, "kind") do k, kok = j, true
			if !kok || k not_in dev.curves {
				append(&errs, fmt.tprintf(":curves item %d: unknown :kind %q", i + 1, edn_str(cv, "kind")))
				continue
			}
			c := Curve{kind = k, cond = conds_from(cv), normalized = edn_bool(cv, "normalized")}
			if g, gok := edn_get(cv, "graph"); gok && edn_is_num(g) do c.graph = max(0, int(edn_num(g)))
			c.ambient = edn_str(cv, "to") == "ambient"
			c.straight = edn_str(cv, "join") == "straight"
			if ps, pok := edn_get(cv, "points"); pok && edn_is_coll(ps) {
				for p in ps.items {
					if edn_is_coll(p) && len(p.items) >= 2 && edn_is_num(p.items[0]) && edn_is_num(p.items[1]) {
						append(&c.points, [2]f64{edn_num(p.items[0]), edn_num(p.items[1])})
					}
				}
			}
			if im, iok := edn_get(cv, "image"); iok && im.kind == .Map {
				c.image.file = strings.clone(edn_str(im, "file"))
				if x, ok2 := edn_get(im, "x"); ok2 do c.image.x = num4(x)
				if y, ok2 := edn_get(im, "y"); ok2 do c.image.y = num4(y)
				c.image.xlog = edn_bool(im, "xlog", CURVE_INFO[k].xlog)
				c.image.ylog = edn_bool(im, "ylog", CURVE_INFO[k].ylog)
				if st, ok2 := edn_get(im, "set"); ok2 && edn_is_coll(st) {
					for x in st.items {
						if edn_is_num(x) && int(edn_num(x)) >= 0 && int(edn_num(x)) < 4 {
							c.image.set += {int(edn_num(x))}
						}
					}
				}
			} else {
				c.image.xlog, c.image.ylog = CURVE_INFO[k].xlog, CURVE_INFO[k].ylog
			}
			append(&s.curves, c)
		}
	}
	if ps, ok := edn_get(m, "pictures"); ok && edn_is_coll(ps) {
		for p, i in ps.items {
			file := edn_str(p, "file")
			// (in lines)
			b64 := strings.join(strings.fields(edn_str(p, "data"), context.temp_allocator), "", context.temp_allocator)
			data: []u8
			if len(b64) % 4 == 0 do data, _ = base64.decode(b64)
			if len(file) == 0 || len(picture_type(data)) == 0 {
				delete(data)
				append(&errs, fmt.tprintf(
					":pictures item %d: needs a :file name and the picture's :data in base64", i + 1,
				))
				continue
			}
			append(&s.pictures, Sheet_Picture{strings.clone(file), data})
		}
	}
	dev.model_default(&s)
	// (a model an earlier version fitted with other parameters is not this one's: fitted again)
	if md, ok := edn_get(m, "model"); ok && md.kind == .Map do s.fitted = dev.model_from_edn(&s, md)
	if !s.fitted do dev.model_default(&s)
	return s, strings.join(errs[:], "\n", context.temp_allocator)
}

sheet_to_edn :: proc(s: ^Datasheet) -> string {
	m := emap()
	emap_put(&m, "vspice-datasheet", ei(1))
	emap_put(&m, "device", ek(device_def(s.device).name))
	emap_put(&m, "name", es(s.name))
	if len(device_def(s.device).polarity[0]) > 0 do emap_put(&m, "polarity", ek("p" if s.p_type else "n"))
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
		if c.ambient do emap_put(&x, "to", ek("ambient"))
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
	pics := evec()
	for p in s.pictures {
		used := false
		for c in s.curves do if c.image.file == p.file do used = true
		if !used do continue
		x := emap()
		emap_put(&x, "file", es(p.file))
		emap_put(&x, "data", es(text_lines_of(base64.encode(p.data, allocator = context.temp_allocator), 100)))
		append(&pics.items, x)
	}
	if len(pics.items) > 0 do emap_put(&m, "pictures", pics)
	return sheet_edn_text(m, in_sentence(device_def(s.device).title))
}

// The file as people read it: one value, curve or picture per line.
@(private = "file")
sheet_edn_text :: proc(m: Edn, device: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, tcat(
		";; a ", device, "'s datasheet values and curves (Vspice: File › Model from datasheet)\n", generated_line(";;"),
		"{",
	))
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
	notes: [dynamic]string, // the device's fit: what it found about the datasheet itself
	left:  [dynamic]string, // the device's fit: the parts of the model the datasheet does not give
	err:   string, // no model: what the datasheet must give first
}

fit_result :: proc() -> Fit_Result {
	a := context.temp_allocator
	return {lines = make([dynamic]string, a), notes = make([dynamic]string, a), left = make([dynamic]string, a)}
}

// The conditions a value or curve must have to be used: all of its own but Tj, which is
// 25 °C when not given (the datasheet's "unless otherwise noted"). Nothing else is filled in.
value_missing :: proc(v: Sheet_Value) -> bit_set[Sheet_Cond] {
	miss: bit_set[Sheet_Cond]
	info := SHEET_VALUE_INFO[v.kind]
	have: bit_set[Sheet_Cond]
	for k in info.conds {
		if cond_usable(v.cond, k) do have += {k}
		else if cond_wrong(v.cond, k) || k not_in COND_DEFAULTED && k not_in info.optional do miss += {k}
	}
	// two ways to test it: the one given, or begun
	tests := value_tests(v.kind)
	if a, b := tests[0], tests[1]; a != {} && a - have != {} && b - have != {} {
		miss += (b - have) if b & have != {} else a
	}
	return miss
}

curve_missing :: proc(c: ^Curve) -> bit_set[Sheet_Cond] {
	miss: bit_set[Sheet_Cond]
	for k in CURVE_INFO[c.kind].conds {
		if !cond_usable(c.cond, k) && (cond_wrong(c.cond, k) || k not_in COND_DEFAULTED) do miss += {k}
	}
	return miss
}

// The sizes a datasheet's numbers have, whatever their unit (fF and pC to THz): one outside them
// is a slip of the prefix or the exponent, and the fit's equations have no value for it.
SHEET_MIN :: 1e-20
SHEET_MAX :: 1e15
in_sheet_range :: proc(x: f64) -> bool {return x == 0 || abs(x) >= SHEET_MIN && abs(x) <= SHEET_MAX}

// Whether a condition is given and is one a test can have: a current, its ratio or di/dt that is
// not 0 (0 counts as not given), a junction temperature above 0 K.
cond_usable :: proc(c: [Sheet_Cond]f64, k: Sheet_Cond) -> bool {
	x := c[k]
	if !given(x) || cond_wrong(c, k) do return false
	#partial switch k {
	case .Id, .Didt, .If, .Ir, .Irr, .Ic, .Ib, .Ib2, .Ic_Ib, .Ie, .Ig: return x != 0
	}
	return true
}

// Whether a condition is given and is none a test can have.
cond_wrong :: proc(c: [Sheet_Cond]f64, k: Sheet_Cond) -> bool {
	x := c[k]
	if !given(x) do return false
	#partial switch k {
	case .Tj: return x <= -273.15 || x > 1000
	case .Duty: return x < 0 || x > 1
	case .Vgs, .Vds, .Vdd, .Vr, .Vce, .Vcb, .Veb: return abs(x) > 1e6
	}
	return !in_sheet_range(x)
}

value_usable :: proc(v: Sheet_Value) -> bool {return value_given(v) && value_missing(v) == {} && value_in_range(v)}

value_in_range :: proc(v: Sheet_Value) -> bool {
	for x in v.value do if given(x) && !in_sheet_range(x) do return false
	return true
}

// (a curve that is 0 all along gives the fit nothing to compare with)
curve_in_range :: proc(c: ^Curve) -> bool {
	top := 0.0
	for p in c.points do top = max(top, abs(p[1]))
	if top == 0 do return false
	for p in c.points {
		if !given(p[0]) || !given(p[1]) || !in_sheet_range(p[0]) || !in_sheet_range(p[1]) do return false
	}
	return true
}

// A curve the fit can use: points, its conditions, and what a normalized one is relative to
// (curve_norm_missing).
curve_usable :: proc(s: ^Datasheet, c: ^Curve) -> bool {
	return len(c.points) > 0 && curve_missing(c) == {} && curve_in_range(c) && !curve_norm_missing(s, c) &&
		!curve_other_rth(s, c)
}

// Whether the sheet gives the thermal resistances RthJC and RthJA.
sheet_rths :: proc(s: ^Datasheet) -> (jc, ja: bool) {
	for v in s.values do if value_usable(v) {
		if v.kind == .Rthjc do jc = true
		if v.kind == .Rthja do ja = true
	}
	return
}

// Whether a Zth curve is to the ambient, not the case: as the one resistance the sheet gives
// is; with both or none of them, as the curve says.
curve_ambient :: proc(s: ^Datasheet, c: ^Curve) -> bool {
	jc, ja := sheet_rths(s)
	return ja if jc != ja else c.ambient
}

// Whether the self-heating model is to the ambient: no RthJC, or every Zth curve to the ambient.
sheet_ambient :: proc(s: ^Datasheet) -> bool {
	some := false
	for &c in s.curves do if c.kind == .Zth && len(c.points) > 0 && curve_missing(&c) == {} &&
			!curve_norm_missing(s, &c) {
		if !curve_ambient(s, &c) do return false
		some = true
	}
	jc, ja := sheet_rths(s)
	return some || (ja && !jc)
}

// Whether c is a Zth to the ambient where the model is to the case.
curve_other_rth :: proc(s: ^Datasheet, c: ^Curve) -> bool {
	return c.kind == .Zth && curve_ambient(s, c) && !sheet_ambient(s)
}

// Whether c is normalized to a sheet value the sheet does not give (CURVE_NORM_NEEDS: its
// shape alone, no scale).
curve_norm_missing :: proc(s: ^Datasheet, c: ^Curve) -> bool {
	if !c.normalized do return false
	#partial switch CURVE_INFO[c.kind].norm {
	case .To_Rth:
		jc, ja := sheet_rths(s)
		return !jc && !ja
	case .To_Hfe:
		_, ok := sheet_hfe_ref(s, c)
		return !ok
	}
	return false
}

// The hFE a normalized gain curve is relative to: the table's at 25 °C, of several the one at
// whose IC the curve is nearest to 1.
sheet_hfe_ref :: proc(s: ^Datasheet, c: ^Curve) -> (hfe: f64, ok: bool) {
	best := max(f64)
	for v in s.values do if v.kind == .Hfe && value_usable(v) && abs(cond_or(v.cond, .Tj, T_REF) - T_REF) < 5 {
		y, on := curve_at(c, abs(v.cond[.Ic]))
		off := abs(math.ln(y)) if on && y > 0 else max(f64) / 2
		if off < best do best, hfe, ok = off, value_nominal(v), true
	}
	return
}

@(private = "file")
OUT_OF_RANGE_TEXT :: "its numbers are 0 or far outside what a datasheet has: check their prefix or exponent"

// Why a value is not used.
value_unused_text :: proc(v: Sheet_Value) -> string {
	if miss := value_missing(v); miss != {} do return tcat("give its ", conds_text(miss, v.cond))
	return OUT_OF_RANGE_TEXT
}

// Why a curve with points is not used: "give its VDS", "normalized: give RthJC or RthJA …".
curve_unused_text :: proc(s: ^Datasheet, c: ^Curve) -> string {
	if miss := curve_missing(c); miss != {} do return tcat("give its ", conds_text(miss, c.cond))
	if !curve_in_range(c) do return OUT_OF_RANGE_TEXT
	if curve_norm_missing(s, c) {
		return tcat("normalized: give ", CURVE_NORM_NEEDS[CURVE_INFO[c.kind].norm], ", which it is relative to")
	}
	if curve_other_rth(s, c) do return "to the ambient: the model is to the case, as the other lines"
	return ""
}

// "VDS, ID", "Tj (-300 °C is not one)"
conds_text :: proc(miss: bit_set[Sheet_Cond], conds: [Sheet_Cond]f64) -> string {
	ns := make([dynamic]string, context.temp_allocator)
	for k in miss {
		append(&ns, tcat(
			SHEET_COND_LABELS[k],
			tcat(" (", show_quantity(conds[k], SHEET_COND_UNITS[k]), " is not one)") if cond_wrong(conds, k) else "",
		))
	}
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
		else if value_given(v) do append(&unused, tcat(SHEET_VALUE_INFO[v.kind].label, " (", value_unused_text(v), ")"))
	}
	for &c in s.curves {
		if curve_usable(s, &c) do append(&u.curves, c)
		else if len(c.points) > 0 {
			append(&unused, tcat(CURVE_INFO[c.kind].title, curve_cond_text(&c), " (", curve_unused_text(s, &c), ")"))
		}
	}
	res := device_def(s.device).fit(&u)
	s.model, s.fitted = u.model, len(res.err) == 0
	if len(res.err) > 0 do return res
	if !model_finite(device_def(s.device).model_to_edn(s)) {
		s.fitted = false
		res.err = "No model has these values and curves: check them (a prefix, an exponent, a graph's axis)."
		return res
	}
	sheet_fit_report(s, &res)
	append(&res.lines, ..res.notes[:])
	if len(unused) > 0 do append(&res.lines, tcat("not used: ", strings.join(unused[:], "; ", context.temp_allocator)))
	if len(res.left) > 0 {
		append(&res.lines, tcat(
			"not in the model (not in the datasheet): ", strings.join(res.left[:], "; ", context.temp_allocator),
		))
	}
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

// The curve's y at x, between its points (false: beyond them); inverse: its x at y.
curve_at :: proc(c: ^Curve, x: f64, inverse := false) -> (f64, bool) {
	lo, hi := [2]f64{-max(f64), 0}, [2]f64{max(f64), 0}
	for p in c.points {
		q := curve_point(c, p)
		if inverse do q = q.yx
		if q[0] <= x && q[0] > lo[0] do lo = q
		if q[0] >= x && q[0] < hi[0] do hi = q
	}
	if lo[0] == -max(f64) || hi[0] == max(f64) do return 0, false
	if hi[0] == lo[0] do return lo[1], true
	return lo[1] + (hi[1] - lo[1]) * (x - lo[0]) / (hi[0] - lo[0]), true
}

// A curve's y unit: none when normalized (a ratio).
curve_y_unit :: proc(c: ^Curve) -> string {return "" if c.normalized else CURVE_INFO[c.kind].yu}



// Is a curve's error a ratio (currents, capacitances, resistances: over decades)?
curve_log_err :: proc(k: Curve_Kind) -> bool {
	#partial switch k {
	case .Vth_Tj, .Bv_Tj, .Gate_Charge, .Rdson_Tj, .Vbesat_Ic, .Vbe_Ic: return false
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
		sc.sx = 1e-2 * span(abs(c.image.x[1]), abs(c.image.x[3]), sc.xlog) if sc.xlog else
			1e-2 * abs(c.image.x[3] - c.image.x[1])
		sc.sy = 1e-2 * span(abs(c.image.y[1]), abs(c.image.y[3]), sc.ylog) if sc.ylog else
			1e-2 * abs(c.image.y[3] - c.image.y[1])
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
// as in y, and on a steep stretch (a threshold, a knee) a few mV of VGS are a large y. The y
// error over k, where k is above 1: the change over one x step in y steps. k is the smaller of
// the model's and the data's: where the data is flat the y error stands whatever the model does
// (a model made steep gains nothing), and where the model is flat on a steep stretch of the
// data it is that far off. Nor is k more than the percents of y to one of x there: a line
// through the origin is as far off along x as along y (an output characteristic's on state,
// 25 % too steep, is 25 % off). The fit's residual and the report's.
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
	step := curve_x_step(sc, q[0])
	k_data := abs(dydx) * step / dy
	percents := abs(dydx) * max(abs(q[0]), 2 * step) / max(abs(q[1]), 2 * dy)
	k := min(k_model, k_data, percents)
	if math.is_nan(k) || math.is_inf(k) do return e
	return e / max(1, k)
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
		for k := j; k > 0 && qs[order[k]][0] < qs[order[k - 1]][0]; k -= 1 {
			order[k], order[k - 1] = order[k - 1], order[k]
		}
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
		e := curve_point_err(c, sc, q, y, y_h, slope[i])
		// upright and flat: how far the point is from the line, the ratios of both axes alike
		if dev.curve_x != nil do if x := dev.curve_x(s, c, q[1]); x > 0 && q[0] > 0 && e != 0 {
			ex := math.ln(x / q[0])
			e *= abs(ex) / math.hypot(ex, e)
		}
		append(out, e)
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
	for k in CURVE_INFO[c.kind].conds {
		if given(c.cond[k]) {
			append(&parts, tcat(SHEET_COND_LABELS[k], " ", show_quantity(c.cond[k], SHEET_COND_UNITS[k])))
		}
	}
	if len(parts) == 0 do return ""
	return tcat(" (", strings.join(parts[:], ", ", context.temp_allocator), ")")
}

sheet_fit_report :: proc(s: ^Datasheet, res: ^Fit_Result) {
	dev := device_def(s.device)
	for &c in s.curves {
		if !curve_usable(s, &c) do continue
		e := curve_error(s, &c)
		res.worst = max(res.worst, e)
		append(&res.lines, fmt.tprintf(
			"%s%s: %.1f %% RMS over %d points", CURVE_INFO[c.kind].title, curve_cond_text(&c), e, len(c.points),
		))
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
	for l in Value_Limit {
		if value_has(v, l) do append(&parts, tcat(VALUE_LIMIT_NAMES[l], " ", show_quantity(abs(v.value[l]), unit)))
	}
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
//
// A transistor's quantities go together: where others show the typical part, one given by its
// min or its max alone is not it. A gain's min at other currents is taken as far below the part's
// as the one that has a typical (or a min and a max) says; a JFET's gfs and RDS(on) follow from
// VGS(off) and IDSS.
value_target :: proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool) {
	if value_has(v, .Typ) do return v.value[.Typ], true
	if value_shown(s, v.kind) do return 0, false
	if one := value_has(v, .Min) != value_has(v, .Max); one {
		two_sided :: proc(s: ^Datasheet, k: Sheet_Value_Kind) -> (Sheet_Value, bool) {
			for w in s.values {
				if w.kind == k && value_usable(w) && (value_has(w, .Typ) || value_has(w, .Min) && value_has(w, .Max)) {
					return w, true
				}
			}
			return {}, false
		}
		if v.kind == .Hfe && value_has(v, .Min) {
			if w, ok := two_sided(s, .Hfe); ok && value_has(w, .Min) {
				return v.value[.Min] * value_nominal(w) / w.value[.Min], true
			}
		}
		if s.device == .Jfet && (v.kind == .Gfs_J || v.kind == .Rdson) {
			_, off := two_sided(s, .Vgsoff)
			_, idss := two_sided(s, .Idss_J)
			if off && idss do return 0, false
		}
	}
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

// Whether the datasheet's own curve is past v's min or max l: a typical part drawn outside the
// limits it gives. (The quantities a curve shows at any condition of theirs: VF and IR, a
// transistor's at their IC.)
limit_broken :: proc(s: ^Datasheet, v: Sheet_Value, l: Value_Limit) -> bool {
	for &c in s.curves do if c.kind in SHEET_VALUE_INFO[v.kind].curves && curve_usable(s, &c) && !c.normalized &&
			same_conds(v, &c) {
		// where v is on the curve: at its x, or its y
		at: Sheet_Cond
		inverse := false
		#partial switch c.kind {
		case .Forward: at, inverse = .If, true
		case .Diode: at, inverse = .Id, true
		case .Transfer_B: at, inverse = .Ic, true
		case .Reverse: at = .Vr
		case .Hfe_Ic, .Vcesat_Ic, .Vbesat_Ic, .Vbe_Ic, .Ft_Ic: at = .Ic
		case .Vcesat_Ib: at = .Ib
		case .Cob: at = .Vcb
		case .Cib: at = .Veb
		case: continue
		}
		if x, ok := curve_at(&c, abs(v.cond[at]), inverse); ok && !within_limit(v, l, x) do return true
	}
	return false
}

// Whether v is at c's conditions (Tj within 5 °C; a forced
// gain IC/IB from v's two currents).
@(private = "file")
same_conds :: proc(v: Sheet_Value, c: ^Curve) -> bool {
	v := v
	if v.kind == .Vcesat || v.kind == .Vbesat do v.cond[.Ic_Ib] = v.cond[.Ic] / v.cond[.Ib]
	for k in CURVE_INFO[c.kind].conds {
		if k == .Tj {
			if abs(cond_or(c.cond, k, T_REF) - cond_or(v.cond, k, T_REF)) >= 5 do return false
		} else if !(abs(abs(v.cond[k]) - abs(c.cond[k])) <= 0.02 * abs(c.cond[k])) do return false
	}
	return true
}

// The model's x for row v as the report and the editor show it, and whether it is off: a
// min or max passed by how much ("1.42 V (9.2 % past the max)"); else the typical's (or the
// one limit's, fitted to) error ("60.3 mΩ (+0.4 %)"), off over 10 %; else "43 mΩ (within)".
value_fit_text :: proc(s: ^Datasheet, v: Sheet_Value, x: f64) -> (text: string, off: bool) {
	q := show_quantity(x, SHEET_VALUE_INFO[v.kind].unit)
	for l in VALUE_BOUNDS do if !within_limit(v, l, x) {
		return fmt.tprintf(
			"%s (%.1f %% past the %s%s)", q, abs(abs(x) / abs(v.value[l]) - 1) * 100, VALUE_LIMIT_NAMES[l],
			", as the datasheet's curve" if limit_broken(s, v, l) else "",
		), true
	}
	t, has := value_target(s, v)
	if !has || (!value_has(v, .Typ) && (value_has(v, .Min) && value_has(v, .Max) || t != value_nominal(v))) {
		return tcat(q, " (within)"), false
	}
	e := (abs(x) / abs(t) - 1) * 100
	if abs(e) < 0.05 do e = 0 // (not "-0.0 %")
	return fmt.tprintf("%s (%+.1f %%)", q, e), abs(e) > 10
}

// ---------------------------------------------------------------------------
// The devices

Device_Kind :: enum u8 {Mosfet, Diode, Bjt, Jfet}

// A device's model, as its kind keeps it.
Device_Model :: union {
	Mos_Model,
	Diode_Model,
	Bjt_Model,
	Jfet_Model,
}

// What a device is to the datasheet editor and to --datasheet-model: its datasheet (the values
// and curves it gives) and its model (made, fitted, written as a library, checked).
Device_Def :: struct {
	name:           string, // in the file (:device :mosfet)
	title:          string, // "MOSFET"
	part:           string, // a new sheet's part name
	polarity:       [2]string, // "N-channel", "P-channel" ("": a device of one kind)
	values:         []Sheet_Value_Kind, // the ones its datasheet gives, in its order (offered, empty, in a new sheet)
	curves:         bit_set[Curve_Kind],
	model_default:  proc(s: ^Datasheet), // the typical model, before a fit
	model_to_edn:   proc(s: ^Datasheet) -> Edn,
	model_from_edn: proc(s: ^Datasheet, e: Edn) -> bool, // false: not this version's parameters
	fit:            proc(s: ^Datasheet) -> Fit_Result, // from the usable values and curves (sheet_fit)
	curve_y:        proc(s: ^Datasheet, c: ^Curve, x: f64) -> f64, // the model's y at x (by magnitude)
	// nil, or its x at y on a curve that goes from upright to flat (NaN: not one)
	curve_x:        proc(s: ^Datasheet, c: ^Curve, y: f64) -> f64,
	value_y:        proc(s: ^Datasheet, v: Sheet_Value) -> (f64, bool), // a value as the model gives it
	lib_text:       proc(s: ^Datasheet, info: Lib_Info) -> string, // the library (sheet_lib_text)
	check:          proc(s: ^Datasheet, lib, work: string) -> [dynamic]Check_Row, // on the simulators
}

device_def :: proc(k: Device_Kind) -> Device_Def {
	switch k {
	case .Mosfet: return mosfet_device()
	case .Diode: return diode_device()
	case .Bjt: return bjt_device()
	case .Jfet: return jfet_device()
	}
	return {}
}

// What heads a device's library.
Lib_Info :: struct {
	name, desc, made_from: string,
	fit_report:            []string, // lines of the fit's errors, as comments
}

// The sheet's model as a library. made_from: the sheet's file; report: the fit's.
sheet_lib_text :: proc(s: ^Datasheet, made_from: string, report: []string) -> string {
	return device_def(s.device).lib_text(s, Lib_Info{s.name, s.desc, made_from, report})
}

// A library's first lines: what it is ("N-channel power MOSFET"), its subcircuit's pins, its
// junction temperature, and how well it fits the datasheet. f: with stages, there is a
// <name>_TH subcircuit.
write_lib_header :: proc(b: ^strings.Builder, info: Lib_Info, what, pins: string, f: ^Foster) {
	y, mo, d := time.date(time.now())
	put_line(b, "* ", info.name, ": ", what, tcat(" – ", one_line(info.desc)) if len(info.desc) > 0 else "")
	strings.write_string(b, generated_line("*"))
	put_line(
		b, "* From its datasheet values (", fmt.tprintf("%04d-%02d-%02d", y, int(mo), d), ")",
		tcat(", ", info.made_from) if len(info.made_from) > 0 else "", ".",
	)
	put_line(b, "* Runs on ngspice, Xyce and VACASK. Pins ", pins, "; TJ = junction temperature in °C")
	put_line(
		b, "* (default 25): X1 ", lower(pins), " ", info.name, " TJ=100. Leave the simulator's temperature at 27 °C.",
	)
	if f.nth > 0 {
		put_line(
			b, "* ", info.name, "_TH: self-heating, pins ", pins, " TJ ", foster_pin(f),
			": the voltage of TJ is the junction",
		)
		if f.ambient {
			put_line(b, "* temperature in °C; connect TA to a source of the ambient temperature (1 V = 1 °C). The")
			put_line(b, "* way to the ambient is the datasheet's own board and mounting (RthJA).")
		} else {
			put_line(b, "* temperature in °C; connect TC to the case (a source of the case temperature, or a heat")
			put_line(b, "* sink's thermal network: 1 V = 1 °C, 1 A = 1 W).")
		}
	}
	if len(info.fit_report) > 0 {
		put_line(b, "*")
		for l in info.fit_report do put_line(b, "* ", l)
	}
	put_line(b)
}

// A device's library: the subcircuit <name> (pins, parameter TJ) and, with the datasheet's RthJC,
// RthJA or Zth, <name>_TH, which heats itself (pins, TJ a node, TC or TA). write: the lines inside
// either, the second's with its currents sensed (vsense) and its power into the thermal network.
device_lib_text :: proc(
	info: Lib_Info, what, pins: string, f: ^Foster, m: ^$T,
	write: proc(b: ^strings.Builder, m: ^T, name: string, tj: Tj_From),
) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_lib_header(&b, info, what, pins, f)
	put_line(&b, ".subckt ", info.name, " ", pins, " params: TJ=25")
	write(&b, m, info.name, .Param)
	put_line(&b, ".ends ", info.name)
	if f.nth == 0 do return strings.to_string(b)
	name := tcat(info.name, "_TH")
	put_line(&b)
	put_line(&b, ".subckt ", name, " ", pins, " TJ ", foster_pin(f))
	write(&b, m, name, .Node)
	put_line(&b, ".ends ", name)
	return strings.to_string(b)
}

// A pin of a device as its lines use it: itself, or in <name>_TH the node behind a 0 V source
// that measures its current.
vsense :: proc(b: ^strings.Builder, tj: Tj_From, name, pin, behind: string) -> string {
	if tj != .Node do return pin
	put_line(b, name, " ", pin, " ", behind, " 0")
	return behind
}

// A model's numbers in the sheet's file, by name.
Model_Field :: struct {
	name: string,
	p:    ^f64,
}

model_to_edn :: proc(fields: []Model_Field, f: ^Foster) -> Edn {
	x := emap()
	for m in fields do emap_put(&x, m.name, ef(m.p^))
	emap_put(&x, "foster", foster_to_edn(f))
	if f.ambient do emap_put(&x, "foster-to", ek("ambient"))
	return x
}

// Whether each number of a model as EDN (model_to_edn) is one.
@(private = "file")
model_finite :: proc(e: Edn) -> bool {
	if edn_is_num(e) {
		x := edn_num(e)
		return !math.is_nan(x) && !math.is_inf(x)
	}
	for x in e.items do if !model_finite(x) do return false
	return true
}

// false: some are not there (a model of an earlier version's parameters), or are no numbers.
model_from_edn :: proc(e: Edn, fields: []Model_Field, f: ^Foster) -> bool {
	all := true
	for m in fields {
		if v, ok := edn_get(e, m.name); ok && edn_is_num(v) do m.p^ = edn_num(v)
		else do all = false
	}
	if !model_finite(e) do all = false
	if th, ok := edn_get(e, "foster"); ok do f^ = foster_from_edn(th)
	f.ambient = edn_str(e, "foster-to") == "ambient"
	return all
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
