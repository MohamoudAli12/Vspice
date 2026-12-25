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

package vspice_tests

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import C "../src"

// A datasheet made from a known model (curves computed by Vspice's own equations): the fit
// finds the model again, every curve within a fraction of a percent.
@(private = "file")
truth :: proc(pchan := false) -> C.Mos_Model {
	m := C.mos_model_default()
	m.pchan = pchan
	m.vto, m.kp, m.theta, m.dibl, m.vc, m.xn, m.knee = 3.1, 45, 0.12, 2e-3, 3, 1.8, 2.5
	m.rg, m.rd, m.rs = 1.3, 1.6e-3, 0.4e-3
	m.tcv, m.bex, m.rd_tc1, m.rd_tc2 = 5.5e-3, 1.4, 7e-3, 1.5e-5
	m.cgs, m.cgd0, m.vjgd, m.mgd = 4.2e-9, 0.7e-9, 0.8, 0.6
	m.cjo, m.vj, m.m = 3.5e-9, 1.1, 0.6
	m.is, m.n, m.rsd, m.xti, m.eg = 2e-11, 1.08, 3e-3, 4, 1.11
	m.bv, m.ibv, m.tt = 60, 250e-6, 40e-9
	m.nth = 3
	m.rth = {0.05, 0.2, 0.3, 0, 0, 0}
	m.tau = {2e-5, 1e-3, 2e-2, 0, 0, 0}
	return m
}

@(test)
mosfet_fit_finds_a_known_model :: proc(t: ^testing.T) {
	setup()
	m := truth()
	s: C.Datasheet
	s.name = "TEST"
	add_curve(&s, &m, .Transfer, range_of(3.4, 8, 16), cond({.Vds, 5}, {.Tj, 25}))
	add_curve(&s, &m, .Transfer, range_of(3.0, 8, 16), cond({.Vds, 5}, {.Tj, 150}))
	for vg in ([]f64{4.5, 6, 10}) do add_curve(&s, &m, .Output, range_of(0.2, 10, 16), cond({.Vgs, vg}, {.Tj, 25}))
	add_curve(&s, &m, .Rdson_Tj, range_of(-50, 175, 10), cond({.Vgs, 10}, {.Id, 50}), true)
	for k in ([]C.Curve_Kind{.Ciss, .Coss, .Crss}) {
		add_curve(&s, &m, k, []f64{0.5, 1, 2, 5, 10, 20, 40, 60}, C.no_conds())
	}
	add_curve(&s, &m, .Diode, range_of(0.5, 1.1, 12), cond({.Tj, 25}))
	add_curve(&s, &m, .Diode, range_of(0.35, 1.0, 12), cond({.Tj, 150}))
	add_curve(&s, &m, .Zth, []f64{1e-5, 3e-5, 1e-4, 3e-4, 1e-3, 3e-3, 1e-2, 3e-2, 0.1, 1}, C.no_conds())
	append(&s.values, C.Sheet_Value{
		kind = .Vth, value = column(.Typ, C.mos_vth(&m, 250e-6, 25)), cond = cond({.Id, 250e-6}),
	})
	append(&s.values, C.Sheet_Value{
		kind = .Rdson, value = column(.Typ, C.mos_rdson(&m, 10, 50, 25)), cond = cond({.Vgs, 10}, {.Id, 50}),
	})
	append(&s.values, C.Sheet_Value{kind = .Bvdss, value = column(.Typ, 60), cond = cond({.Id, 250e-6})})
	append(&s.values, C.Sheet_Value{kind = .Rg, value = column(.Typ, 1.3), cond = C.no_conds()})
	res := C.sheet_fit(&s)
	for l in res.lines do fmt.println(l)
	testing.expectf(t, res.worst < 2, "worst curve %.2f %% RMS", res.worst)
}

// The rest of a datasheet is modelled too: the gate charge (its curve, Qg, Qgs, Qgd), the
// body diode's recovery (Qrr, trr) and the drain leakage (IDSS at 25 and 125 °C). Made from a
// known model, each comes back from the fit; the capacitances from the gate charge alone.
@(test)
mosfet_fit_models_gate_charge_recovery_and_leakage :: proc(t: ^testing.T) {
	setup()
	m := truth()
	m.rleak, m.eal = 40e6, 0.6
	s: C.Datasheet
	s.name = "TEST"
	add_curve(&s, &m, .Transfer, range_of(3.4, 8, 16), cond({.Vds, 5}, {.Tj, 25}))
	for vg in ([]f64{4.5, 6, 10}) do add_curve(&s, &m, .Output, range_of(0.2, 10, 16), cond({.Vgs, vg}, {.Tj, 25}))
	append(&s.values, C.Sheet_Value{kind = .Bvdss, value = column(.Typ, 60), cond = cond({.Id, 250e-6})})
	// no Ciss, Coss, Crss: the gate charge sets Cgs and Cgd
	gc := cond({.Vdd, 30}, {.Id, 50})
	g := C.mos_gate_charge(&m, 30, 50, 25, C.gate_charge_top(10))
	qs := make([dynamic]f64, context.temp_allocator)
	for q := 0.0; q <= C.gate_charge_q(&g, 10); q += C.gate_charge_q(&g, 10) / 20 do append(&qs, q)
	add_curve(&s, &m, .Gate_Charge, qs[:], gc)

	qg_cond := cond({.Vdd, 30}, {.Id, 50}, {.Vgs, 10})
	for k in ([]C.Sheet_Value_Kind{.Qg, .Qgs, .Qgd}) do add_value(&s, &m, k, qg_cond)
	rr := cond({.Id, 20}, {.Didt, 100e6})
	add_value(&s, &m, .Qrr, rr)
	add_value(&s, &m, .Trr, rr)
	add_value(&s, &m, .Idss, cond({.Vds, 48}, {.Tj, 25}))
	add_value(&s, &m, .Idss, cond({.Vds, 48}, {.Tj, 125}))
	// a datasheet with Qrr gives VSD (the body diode) and RthJC
	add_value(&s, &m, .Vsd, cond({.Id, 10}))
	m.nth, m.rth, m.tau = 1, {0.6, 0, 0, 0, 0, 0}, {}
	add_value(&s, &m, .Rthjc, C.no_conds())
	testing.expectf(
		t, g.qgs > 0 && g.qgd > 0 && C.gate_charge_q(&g, 10) > g.qgs + g.qgd, "Qgs %g, Qgd %g, Qg %g", g.qgs, g.qgd,
		C.gate_charge_q(&g, 10),
	)
	res := C.sheet_fit(&s)
	for l in res.lines do fmt.println(l)
	testing.expectf(t, res.worst < 2, "worst curve %.2f %% RMS", res.worst)
	fm := &s.model.(C.Mos_Model)
	for v in s.values {
		x, ok := C.mos_value_model(fm, v)
		testing.expectf(
			t, ok && abs(x / v.value[.Typ] - 1) < 0.03, "%v: datasheet %g, model %g", v.kind, v.value[.Typ], x,
		)
	}
	// the library has the leakage, at TJ and in the self-heating variant
	lib := C.mos_lib_text(fm, C.Lib_Info{name = "TEST"})
	testing.expect(t, strings.contains(lib, "Rleak D S {"), "Rleak in the library")
	testing.expect(t, strings.contains(lib, "Bleak dp S I=V(dp,S)/"), "Bleak in the _TH variant")
}



// A few clicks joined as the datasheet draws the line: straight lines (a power law on log
// axes), or a smooth curve that does not overshoot the points; :join :straight kept.
@(test)
mosfet_points_joined_into_a_line :: proc(t: ^testing.T) {
	c := C.Curve{kind = .Zth, straight = true}
	c.image.xlog, c.image.ylog = true, true
	append(&c.points, [2]f64{1e-5, 1e-3}, [2]f64{1e-1, 1})
	defer delete(c.points)
	pts := C.curve_line_points(&c, 24)
	testing.expectf(t, len(pts) >= 24, "%d points", len(pts))
	for p in pts {
		want := 1e-3 * math.pow(p[0] / 1e-5, 0.75)
		testing.expectf(t, abs(p[1] / want - 1) < 1e-9, "straight on log axes at %g: %g, wanted %g", p[0], p[1], want)
	}
	// smooth: a saturating output line, clicked at 4 points
	o := C.Curve{kind = .Output}
	append(&o.points, [2]f64{0, 0}, [2]f64{1, 8}, [2]f64{3, 10}, [2]f64{10, 10.5})
	defer delete(o.points)
	prev := -1.0
	for p in C.curve_line_points(&o, 40) {
		testing.expectf(t, p[1] >= prev && p[1] <= 10.5, "smooth at %g: %g (after %g)", p[0], p[1], prev)
		prev = p[1]
	}
	// kept in the file
	s, err := C.sheet_from_edn(
		`{:vspice-datasheet 1 :device :mosfet :name "J" ` +
		`:curves [{:kind :zth :join :straight :points [[1e-5 0.001] [0.1 1]]} ` +
		`{:kind :zth :points [[1e-5 0.001] [0.1 1]]}]}`,
	)
	testing.expect(t, err == "", err)
	testing.expect(t, s.curves[0].straight && !s.curves[1].straight)
	text := C.sheet_to_edn(&s)
	testing.expectf(t, strings.contains(text, ":join :straight"), "written: %s", text)
}

// A few clicks per curve (4 or 5, where the datasheet's line bends) are enough: the model,
// fitted to them, follows the whole curves. (Fitted to a spline through the clicks instead,
// it was 11 % off the diode curve: the model's equations fill in between better.)
@(test)
mosfet_fit_from_a_few_clicks :: proc(t: ^testing.T) {
	setup()
	m := truth()
	full, few: C.Datasheet
	full.name, few.name = "FULL", "FEW"
	both :: proc(
		full, few: ^C.Datasheet, m: ^C.Mos_Model, kind: C.Curve_Kind, all, clicks: []f64, conds: [C.Sheet_Cond]f64,
	) {
		add_curve(full, m, kind, all, conds)
		add_curve(few, m, kind, clicks, conds)
	}
	both(&full, &few, &m, .Transfer, range_of(3.4, 8, 24), []f64{3.4, 4, 5.5, 8}, cond({.Vds, 5}, {.Tj, 25}))
	for vg in ([]f64{4.5, 6, 10}) {
		both(&full, &few, &m, .Output, range_of(0.2, 10, 24), []f64{0.2, 1, 2.5, 5, 10}, cond({.Vgs, vg}, {.Tj, 25}))
	}
	both(&full, &few, &m, .Diode, range_of(0.5, 1.1, 24), []f64{0.5, 0.7, 0.9, 1.1}, cond({.Tj, 25}))
	for k in ([]C.Curve_Kind{.Ciss, .Coss, .Crss}) {
		both(&full, &few, &m, k, []f64{0.5, 1, 2, 3, 5, 7, 10, 15, 20, 30, 40, 60}, []f64{0.5, 2, 10, 60}, C.no_conds())
	}
	vth := C.Sheet_Value{kind = .Vth, value = column(.Typ, C.mos_vth(&m, 250e-6, 25)), cond = cond({.Id, 250e-6})}
	append(&few.values, vth)
	res := C.sheet_fit(&few)
	worst := 0.0
	full.model = few.model
	for &c in full.curves do worst = max(worst, C.curve_error(&full, &c))
	testing.expectf(t, worst < 1.5, "worst whole curve %.2f %% RMS (fitted to %.2f %% on the clicks)", worst, res.worst)
	delete_sheet_points(&full)
	delete_sheet_points(&few)
}

@(private = "file")
delete_sheet_points :: proc(s: ^C.Datasheet) {
	for c in s.curves do delete(c.points)
	delete(s.curves)
	delete(s.values)
}



// A P-channel sheet as its datasheet writes it: VGS -10 V, VDS -5 V, points negative. The
// conditions are taken by magnitude, as the points are (they were not: VGS -10 V turned
// the channel off and the fit was 700000 % off).
@(test)
mosfet_p_channel_conditions_by_magnitude :: proc(t: ^testing.T) {
	setup()
	m := truth(true)
	s: C.Datasheet
	s.name, s.p_type = "PTEST", true
	add_curve(&s, &m, .Transfer, range_of(3.4, 8, 16), cond({.Vds, -5}, {.Tj, 25}))
	for vg in ([]f64{-4.5, -6, -10}) do add_curve(&s, &m, .Output, range_of(0.2, 10, 16), cond({.Vgs, vg}, {.Tj, 25}))
	for &c in s.curves do for &p in c.points do p = -p
	res := C.sheet_fit(&s)
	testing.expectf(t, res.worst < 2, "worst curve %.2f %% RMS", res.worst)
	for c in s.curves do delete(c.points)
	delete(s.curves)
}

// A curve's floor: 1 % of its top when read from a picture on a linear axis (a trace along
// the axis reads a pixel's worth, not a current), a ten-thousandth on a log axis or typed.
@(test)
curve_floor_follows_how_it_was_read :: proc(t: ^testing.T) {
	c := C.Curve{kind = .Transfer}
	defer delete(c.points)
	append(&c.points, [2]f64{3, 20}, [2]f64{1, 0.03})
	sc := C.curve_scale(&c)
	testing.expectf(t, sc.ymax == 20 && abs(sc.floor - 2e-3) < 1e-12, "typed: %g %g", sc.ymax, sc.floor)
	c.image.file = "graph.png"
	sc = C.curve_scale(&c)
	testing.expectf(t, abs(sc.floor - 0.2) < 1e-12, "picture, linear: %g", sc.floor)
	c.image.ylog = true
	sc = C.curve_scale(&c)
	testing.expectf(t, abs(sc.floor - 2e-3) < 1e-12, "picture, log: %g", sc.floor)
}

// A sheet keeps the pictures its curves were read from: found by their paths, each once, byte
// for byte in the file, and there when the picture files are not.
@(test)
sheet_keeps_its_pictures :: proc(t: ^testing.T) {
	dir := C.path_join(C.state_dir(), "sheet-pictures-test")
	a, b := "\x89PNG\r\n\x1a\n first", "\x89PNG\r\n\x1a\n\x00\xff\xfe another"
	C.write_text(C.path_join(dir, "g.png"), a)
	C.write_text(C.path_join(dir, "two", "g.png"), b)
	C.write_text(C.path_join(dir, "notes.png"), "not a picture")
	g := C.edn_quoted(C.path_join(dir, "g.png")) // Windows' paths have backslashes
	s, err := C.sheet_from_edn(C.tcat(`{:vspice-datasheet 1 :device :mosfet :name "P" :curves [
		{:kind :ciss :graph 1 :points [] :image {:file `, g, `}}
		{:kind :coss :graph 1 :points [] :image {:file `, g, `}}
		{:kind :output :points [] :image {:file "two/g.png" :x [1 2 3 4]}}
		{:kind :zth :points [] :image {:file "gone.png"}}
		{:kind :bv-tj :points [] :image {:file "notes.png"}}]}`))
	defer C.sheet_free(&s)
	testing.expect(t, len(err) == 0, err)
	C.sheet_keep_pictures(&s, dir)
	for f in ([]string{"g.png", "two/g.png", "notes.png"}) do os.remove(C.path_join(dir, f))
	s2, err2 := C.sheet_from_edn(C.sheet_to_edn(&s))
	defer C.sheet_free(&s2)
	testing.expect(t, len(err2) == 0, err2)
	testing.expectf(t, len(s2.pictures) == 2, "%d pictures", len(s2.pictures))
	for want, i in ([]string{a, a, b}) {
		p := C.sheet_picture(&s2, s2.curves[i].image.file)
		testing.expectf(t, p != nil && string(p.data) == want, "curve %d: %s", i, s2.curves[i].image.file)
	}
	testing.expect(
		t, s2.curves[2].image.file == "g (2).png" && s2.curves[2].image.x == {1, 2, 3, 4}, s2.curves[2].image.file,
	)
	testing.expect(t, s2.curves[3].image.file == "gone.png" && C.sheet_picture(&s2, "gone.png") == nil)
	testing.expect(t, C.sheet_picture(&s2, "notes.png") == nil)
	// one no curve uses any more is not saved; a damaged one is told
	C.set_str(&s2.curves[2].image.file, "")
	s3, _ := C.sheet_from_edn(C.sheet_to_edn(&s2))
	defer C.sheet_free(&s3)
	testing.expectf(t, len(s3.pictures) == 1, "%d pictures", len(s3.pictures))
	s4, err4 := C.sheet_from_edn(
		`{:vspice-datasheet 1 :device :mosfet :name "P" ` +
		`:pictures [{:file "x.png" :data "="} {:file "y.png" :data "iVBO*w0K"}]}`,
	)
	defer C.sheet_free(&s4)
	testing.expect(
		t, len(s4.pictures) == 0 && strings.contains(err4, "item 1") && strings.contains(err4, "item 2"), err4,
	)
}

// A point's error with both axes uncertain: on a steep stretch of the data (RDS(on) against
// VGS near the threshold) a model a reading step off in x is about a step off, not the many
// times its y error; where the data is flat the y error stands, however steep the model.
@(test)
curve_point_error_along_x_where_steep :: proc(t: ^testing.T) {
	c := C.Curve{kind = .Rdson_Vgs, cond = C.no_conds()}
	defer delete(c.points)
	append(&c.points, [2]f64{1.76, 0.5}, [2]f64{1.77, 0.3}, [2]f64{1.78, 0.2}, [2]f64{4, 0.06}, [2]f64{10, 0.045})
	sc := C.curve_scale(&c)
	q := C.curve_point(&c, c.points[1])
	slope := (0.2 - 0.5) / 0.02
	// the model the same steep curve, 1 x step to the right: y 0.36 where the point is 0.3
	h := C.curve_x_step(sc, q[0])
	e_steep := C.curve_point_err(&c, sc, q, 0.3 - slope * h, 0.3 - slope * 2 * h, slope)
	e_y := math.ln((0.3 - slope * h + sc.floor) / (0.3 + sc.floor))
	testing.expectf(t, abs(e_steep) < 0.2 * abs(e_y), "steep: %g, its y error %g", e_steep, e_y)
	// a flat model there is as far off as its y error
	e_flat := C.curve_point_err(&c, sc, q, 0.6, 0.6, slope)
	testing.expectf(t, abs(e_flat - math.ln((0.6 + sc.floor) / (0.3 + sc.floor))) < 1e-12, "flat model: %g", e_flat)
	// flat data, a steep model: the y error stands
	qf := C.curve_point(&c, c.points[4])
	e := C.curve_point_err(&c, sc, qf, 0.05, 0.5, -0.0025)
	testing.expectf(t, abs(e - math.ln((0.05 + sc.floor) / (0.045 + sc.floor))) < 1e-3, "flat data: %g", e)
	// a straight line from 0 (an output characteristic's on state) however steep on the graph:
	// 30 % too much current is 30 %
	o := C.Curve{kind = .Output, cond = C.no_conds()}
	defer delete(o.points)
	append(&o.points, [2]f64{0, 0}, [2]f64{0.5, 10}, [2]f64{1, 20}, [2]f64{5, 21})
	so := C.curve_scale(&o)
	e = C.curve_point_err(&o, so, {0.5, 10}, 13, 13 + 26 * C.curve_x_step(so, 0.5), 20)
	testing.expectf(t, e > 0.9 * math.ln(f64(1.3)), "on state 30 %% off: %g", e)
}

// Graphs measured through their leads (an output characteristic with 2 mΩ more than the
// sheet's RDS(on)): the model keeps the RDS(on), the curve is drawn with the leads, the report
// says so.
@(test)
mosfet_fit_finds_the_graphs_leads :: proc(t: ^testing.T) {
	setup()
	m := truth()
	s := C.Datasheet{name = "TEST"}
	add_curve(&s, &m, .Transfer, range_of(3.0, 6, 16), cond({.Vds, 5}, {.Tj, 25}))
	m.test.r_out = 2e-3
	for vg in ([]f64{4, 5, 10}) do add_curve(&s, &m, .Output, range_of(0.1, 5, 24), cond({.Vgs, vg}, {.Tj, 25}))
	m.test.r_out = 0
	add_value(&s, &m, .Vth, cond({.Id, 250e-6}))
	for vg in ([]f64{4.5, 10}) do add_value(&s, &m, .Rdson, cond({.Vgs, vg}, {.Id, 20}))
	res := C.sheet_fit(&s)
	fm := C.mos_of(&s)
	testing.expectf(
		t, res.worst < 2 && abs(fm.test.r_out / 2e-3 - 1) < 0.1, "worst %.2f %%, leads %g", res.worst, fm.test.r_out,
	)
	x, _ := C.mos_value_model(fm, s.values[2])
	testing.expectf(t, abs(x / s.values[2].value[.Typ] - 1) < 0.02, "RDS(on) %g, model %g", s.values[2].value[.Typ], x)
	testing.expect(
		t,
		strings.contains(strings.join(res.lines[:], "\n", context.temp_allocator), "the output characteristics have"),
		"the leads in the report",
	)
}

// Transfer lines swapped where they cross (the trace followed the other temperature's) differ
// from the output characteristics: the report says so.
@(test)
mosfet_fit_reports_swapped_lines :: proc(t: ^testing.T) {
	setup()
	m := truth()
	s := C.Datasheet{name = "TEST"}
	// (each with the other's values at the top)
	for tj in ([]f64{25, 150}) {
		add_curve(&s, &m, .Transfer, range_of(3.0, 9, 25), cond({.Vds, 5}, {.Tj, tj}))
		c := &s.curves[len(s.curves) - 1]
		for &p in c.points do if p[0] > 6 do p[1] = C.mos_dc(&m, p[0], 5, 175 - tj)
	}
	for vg in ([]f64{5, 8.5}) do add_curve(&s, &m, .Output, range_of(0.2, 10, 16), cond({.Vgs, vg}, {.Tj, 25}))
	res := C.sheet_fit(&s)
	testing.expect(
		t,
		strings.contains(
			strings.join(res.lines[:], "\n", context.temp_allocator), "check that the lines are not swapped",
		),
		"swapped lines reported",
	)
}

// A root between two ends, and at the end it is past.
@(test)
rising_root_finds_it :: proc(t: ^testing.T) {
	want := 2.0
	f :: proc(w: ^f64, x: f64) -> f64 {return x * x * x - w^}
	testing.expectf(
		t, abs(C.rising_root(&want, 0, 100, f) - math.pow(f64(2), 1.0 / 3.0)) < 1e-12, "%g",
		C.rising_root(&want, 0, 100, f),
	)
	testing.expect(t, C.rising_root(&want, 5, 9, f) == 5 && C.rising_root(&want, 0, 1, f) == 1, "the ends")
}

// A row's min and max: only bounds when the quantity is shown otherwise too (a typical value, a
// curve that shows it), else fitted to (their middle, or the one given); kept through the file.
@(test)
sheet_numbers_out_of_range :: proc(t: ^testing.T) {
	rds := C.Sheet_Value{kind = .Rdson, value = C.no_value(), cond = C.no_conds()}
	rds.cond[.Vgs], rds.cond[.Id], rds.value[.Typ] = 10, 4.2, 0.04
	testing.expect(t, C.value_usable(rds))
	for x in ([]f64{1e-300, 1e200}) {
		v := rds
		v.value[.Typ] = x
		testing.expectf(t, !C.value_usable(v), "%g Ω used", x)
	}
	v := rds
	v.cond[.Id] = 0
	testing.expect(t, !C.value_usable(v), "a test at 0 A")
	v = rds
	v.cond[.Tj] = -300
	testing.expect(t, !C.value_usable(v), "a junction below 0 K")
	testing.expect(t, strings.contains(C.value_unused_text(v), "is not one"), C.value_unused_text(v))
}

@(test)
value_limits_bound_the_model :: proc(t: ^testing.T) {
	s: C.Datasheet
	defer delete(s.values)
	rds := C.Sheet_Value{kind = .Rdson, value = C.no_value(), cond = C.no_conds()}
	rds.cond[.Vgs], rds.cond[.Id] = 10, 4.2
	rds.value[.Max] = 0.06
	append(&s.values, rds)
	x, has := C.value_target(&s, rds)
	testing.expectf(t, has && x == 0.06, "a max alone is fitted to: %g", x)
	rds.value[.Min] = 0.04
	x, has = C.value_target(&s, rds)
	testing.expectf(t, has && abs(x - 0.05) < 1e-12, "min and max alone: their middle, %g", x)
	rds.value[.Min] = C.nan()
	rds.value[.Typ] = 0.041
	s.values[0] = rds
	x, has = C.value_target(&s, rds)
	testing.expectf(t, has && x == 0.041, "the typical: %g", x)
	testing.expect(
		t, C.within_limit(rds, .Max, 0.043) && !C.within_limit(rds, .Max, 0.065) && C.within_limit(rds, .Min, 0),
		"max by magnitude, no min",
	)
	bv := C.Sheet_Value{kind = .Bvdss, value = column(.Min, -30)}
	testing.expect(t, C.within_limit(bv, .Min, 32) && !C.within_limit(bv, .Min, -29), "min by magnitude")
	text, off := C.value_fit_text(&s, rds, 0.0435)
	testing.expectf(t, off == false && strings.contains(text, "+6.1 %"), "%q", text)
	text, off = C.value_fit_text(&s, rds, 0.0636)
	testing.expectf(t, off && strings.contains(text, "6.0 % past the max"), "%q", text)
	testing.expectf(t, C.value_text(rds) == "typ 41 mΩ, max 60 mΩ", "%q", C.value_text(rds))
	// another row of the quantity with a typical: a max alone only bounds
	lone := C.Sheet_Value{kind = .Rdson, value = column(.Max, 0.085), cond = C.no_conds()}
	lone.cond[.Vgs], lone.cond[.Id] = 2.5, 2
	_, has = C.value_target(&s, lone)
	testing.expect(t, !has, "a max with the quantity shown otherwise: a bound only")
	text, _ = C.value_fit_text(&s, lone, 0.07)
	testing.expectf(t, strings.contains(text, "within"), "%q", text)
	// through the file, and a sheet of the first format (:value, the typical)
	s.name, s.device = "X", .Mosfet
	s2, err := C.sheet_from_edn(C.sheet_to_edn(&s))
	defer delete(s2.values)
	testing.expectf(
		t,
		err == "" && len(s2.values) == 1 && s2.values[0].value[.Typ] == 0.041 && s2.values[0].value[.Max] == 0.06 &&
		!C.value_has(s2.values[0], .Min),
		"%q %v", err, s2.values[:],
	)
	s3, err3 := C.sheet_from_edn(
		`{:vspice-datasheet 1 :device :mosfet :name "Y" :values [{:kind :vsd :value -1.0 :id -1.0}]}`,
	)
	defer delete(s3.values)
	testing.expectf(t, err3 == "" && len(s3.values) == 1 && s3.values[0].value[.Typ] == -1, "%q %v", err3, s3.values[:])
}

// RthJC or RthJA: which of them, and which Zth graph, the self-heating model is from, and the
// pin it ends at; the file keeps it.
@(test)
thermal_to_case_or_ambient :: proc(t: ^testing.T) {
	Case :: struct {
		jc, ja:           bool,
		zth, zth_ambient: bool, // a Zth graph (normalized), marked as to the ambient
		ambient:          bool, // what the model must be
		rth:              f64,
		line:             string, // in the report
	}
	cases := []Case {
		{jc = true, rth = 1.5, line = "RthJC: 1.5"},
		{ja = true, ambient = true, rth = 60, line = "RthJA: 60"},
		{jc = true, ja = true, rth = 1.5, line = "connect TC through 58.5"},
		{ja = true, zth = true, ambient = true, rth = 60, line = "RthJA: 60"},
		{jc = true, ja = true, zth = true, rth = 1.5, line = "connect TC through 58.5"},
		{jc = true, ja = true, zth = true, zth_ambient = true, ambient = true, rth = 60, line = "RthJC is not used"},
	}
	for c, i in cases {
		s := C.Datasheet{device = .Diode, name = "T"}
		defer {delete(s.values); for &cv in s.curves do delete(cv.points); delete(s.curves)}
		append(&s.values, C.Sheet_Value{kind = .Vf, value = column(.Typ, 0.8), cond = cond({.If, 1})})
		if c.jc do append(&s.values, C.Sheet_Value{kind = .Rthjc, value = column(.Typ, 1.5), cond = C.no_conds()})
		if c.ja do append(&s.values, C.Sheet_Value{kind = .Rthja, value = column(.Typ, 60), cond = C.no_conds()})
		if c.zth {
			z := C.Curve{kind = .Zth, normalized = true, ambient = c.zth_ambient, cond = C.no_conds()}
			for x in ([]f64{1e-4, 1e-3, 1e-2, 0.1, 1, 10}) do append(&z.points, [2]f64{x, 1 - math.exp(-x / 0.01)})
			append(&s.curves, z)
		}
		res := C.sheet_fit(&s)
		report := strings.join(res.lines[:], "\n", context.temp_allocator)
		m := s.model.(C.Diode_Model)
		testing.expectf(
			t, m.foster.ambient == c.ambient && abs(C.foster_rth(&m.foster) / c.rth - 1) < 0.02,
			"case %d: ambient %v, Rth %g", i, m.foster.ambient, C.foster_rth(&m.foster),
		)
		testing.expectf(t, strings.contains(report, c.line), "case %d: %s", i, report)
		lib := C.sheet_lib_text(&s, "", nil)
		testing.expectf(
			t, strings.contains(lib, ".subckt T_TH A K TJ TA" if c.ambient else ".subckt T_TH A K TJ TC"),
			"case %d: %s", i, lib,
		)
		back, err := C.sheet_from_edn(C.sheet_to_edn(&s))
		defer C.sheet_free(&back)
		testing.expectf(
			t, len(err) == 0 && back.model.(C.Diode_Model).foster.ambient == c.ambient, "case %d: read back (%s)", i,
			err,
		)
		if c.zth do testing.expect(t, back.curves[0].ambient == c.zth_ambient)
	}
}

// Zth at duty cycles and normalized: the Foster network's peak in a pulse train (against the
// train itself, stage by stage until steady), and a fit to normalized single-pulse and
// duty-cycle lines with RthJC giving the scale; without RthJC such a curve is not used.
@(test)
zth_duty_cycles_and_normalized :: proc(t: ^testing.T) {
	setup()
	rth := []f64{0.2, 0.5, 0.8}
	tau := []f64{1e-4, 3e-3, 0.1}
	tp, d := 2e-3, 0.2
	z := 0.0
	for r, i in rth {
		x, peak := 0.0, 0.0 // the stage's rise per watt
		for _ in 0 ..< 5000 {
			x = r + (x - r) * math.exp(-tp / tau[i]) // on
			peak = x
			x *= math.exp(-(tp / d - tp) / tau[i]) // off
		}
		z += peak
	}
	f := C.Foster{nth = 3, rth = {0.2, 0.5, 0.8, 0, 0, 0}, tau = {1e-4, 3e-3, 0.1, 0, 0, 0}}
	zf := C.foster_zth(&f, tp, d)
	testing.expectf(t, abs(zf / z - 1) < 1e-9, "D 0.2: %g, the train %g", zf, z)
	testing.expect(t, C.foster_zth(&f, tp, 0) < zf, "a train heats more than one pulse")
	testing.expect(t, abs(C.foster_zth(&f, tp, 1) - 1.5) < 1e-12, "D 1: the steady state")

	m := truth()
	m.foster = f
	s: C.Datasheet
	s.name = "Z"
	add_curve(&s, &m, .Transfer, range_of(3.4, 8, 16), cond({.Vds, 5}, {.Tj, 25}))
	ts := []f64{1e-5, 3e-5, 1e-4, 3e-4, 1e-3, 3e-3, 1e-2, 3e-2, 0.1, 0.3, 1, 3}
	add_curve(&s, &m, .Zth, ts, C.no_conds(), true) // single pulse
	for dd in ([]f64{0.5, 0.1}) do add_curve(&s, &m, .Zth, ts, cond({.Duty, dd}), true)
	append(&s.values, C.Sheet_Value{kind = .Rthjc, value = column(.Typ, 1.5), cond = C.no_conds()})
	res := C.sheet_fit(&s)
	testing.expectf(t, len(res.err) == 0, "%s", res.err)
	fm := &s.model.(C.Mos_Model)
	testing.expectf(t, abs(C.foster_rth(&fm.foster) / 1.5 - 1) < 0.01, "Rth %g", C.foster_rth(&fm.foster))
	for &c in s.curves do if c.kind == .Zth {
		e := C.curve_error(&s, &c)
		testing.expectf(t, e < 2, "Zth (D %g): %.2f %% RMS", c.cond[.Duty], e)
	}
	// through the file
	s2, err := C.sheet_from_edn(C.sheet_to_edn(&s))
	defer delete(s2.values)
	testing.expectf(
		t,
		err == "" && len(s2.curves) == 4 && s2.curves[2].normalized && s2.curves[2].cond[.Duty] == 0.5 &&
		!C.given(s2.curves[1].cond[.Duty]),
		"%q", err,
	)
	// without RthJC: the normalized curves are not used, and the report says why
	clear(&s.values)
	res = C.sheet_fit(&s)
	why := false
	for l in res.lines {
		if strings.contains(l, "normalized: give RthJC") && strings.contains(l, "(D 0.5)") do why = true
	}
	testing.expectf(t, why, "%v", res.lines[:])
}

// What the review of the MOSFET's model found, each from a datasheet it was wrong for.

// IDSS given at VDS = V(BR)DSS's min (as many datasheets do): the leakage is the IDSS, not the
// avalanche's current there (it was 250 µA for a max of 1 µA).
@(test)
mosfet_idss_at_the_breakdown_voltage :: proc(t: ^testing.T) {
	setup()
	m := truth()
	s: C.Datasheet
	s.name = "TEST"
	add_curve(&s, &m, .Transfer, range_of(3.4, 8, 16), cond({.Vds, 5}, {.Tj, 25}))
	append(&s.values, C.Sheet_Value{kind = .Bvdss, value = column(.Min, 30), cond = cond({.Id, 250e-6})})
	idss := C.Sheet_Value{kind = .Idss, value = column(.Max, 1e-6), cond = cond({.Vds, 30})}
	append(&s.values, idss)
	C.sheet_fit(&s)
	x, ok := C.mos_value_model(&s.model.(C.Mos_Model), idss)
	testing.expectf(t, ok && abs(x / 1e-6 - 1) < 0.02, "IDSS %g", x)
}

// The gate-drain capacitance is one charge function of VDG: the Crss curve is its derivative,
// and the gate charge between two voltages its integral (they were of two different states).
@(test)
mosfet_cgd_charge_and_capacitance_agree :: proc(t: ^testing.T) {
	m := truth()
	h := 1e-4
	for v in ([]f64{-12, -5, -1, -0.2, 0.3, 1, 5, 20, 50}) {
		slope := (C.cgd_q(&m, v + h) - C.cgd_q(&m, v - h)) / (2 * h)
		c := C.cgd_c(&m, v)
		testing.expectf(t, c > 0 && abs(slope / c - 1) < 1e-4, "VDG %g: dQ/dV %g, C %g", v, slope, c)
	}
}

// VSD at a low current includes the channel's reverse conduction, as the body diode's curve
// does: the value and the curve of one part agree.
@(test)
mosfet_vsd_as_the_diode_curve :: proc(t: ^testing.T) {
	m := truth()
	m.vto = 0.4
	for i in ([]f64{1e-3, 0.1, 10}) {
		v := C.mos_vsd(&m, i, 25)
		testing.expectf(
			t, abs(C.mos_diode(&m, v, 25) / i - 1) < 1e-6, "%g A: VSD %g V, where the curve has %g A", i, v,
			C.mos_diode(&m, v, 25),
		)
	}
}

// Fitted parameters stay within their bounds, and one held at a bound leaves the others their
// least squares (it stopped the whole fit short).
@(test)
fit_with_a_parameter_at_its_bound :: proc(t: ^testing.T) {
	s := C.Datasheet{device = .Diode, name = "B"}
	m := C.Diode_Model{}
	m.is, m.n, m.rsd, m.eg, m.xti = 1e-9, 1.8, 0.1, 1.1, 3
	m.trs = 0.03 // past what the fit allows
	for tj in ([]f64{25, 125}) do add_curve(&s, &m, .Forward, range_of(0.4, 1.0, 13), cond({.Tj, tj}))
	res := C.sheet_fit(&s)
	fm := C.diode_of(&s)
	testing.expectf(t, fm.trs == C.TC1_HI, "TRS %g at its bound", fm.trs)
	testing.expectf(
		t, abs(C.pn_vf(&fm.pn, 0.01, 25) / C.pn_vf(&m.pn, 0.01, 25) - 1) < 0.02 && res.worst < 25, "VF %g, worst %g",
		C.pn_vf(&fm.pn, 0.01, 25), res.worst,
	)
}
