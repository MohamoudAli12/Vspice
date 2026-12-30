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
import "core:slice"
import "core:strings"
import "core:time"

// File › Export PDF: the schematic, its waveforms and what they came from (the simulator, its
// version, the analyses, the results), the parts the user picks. The schematic and the
// waveforms are drawn by the code that draws them on the screen (paint_schematic, paint_waves)
// onto PDF pages (pdf.odin).

Pdf_Part :: enum u8 {Schematic, Waveforms, Simulation, Simulators, Measurements, Values, Parts, Netlist, Log}

// The parts' names in the dialog, and their keys (in the preferences and on the command line).
PDF_PART_NAME := [Pdf_Part]string {
	.Schematic    = "Schematic",
	.Waveforms    = "Waveforms (as the waveform viewer shows them)",
	.Simulation   = "Simulation: simulator, version, analyses, run time, warnings",
	.Simulators   = "Every simulator: program and version",
	.Measurements = "Measurements (.meas results)",
	.Values       = "Values: operating point and other one-point results",
	.Parts        = "Part list",
	.Netlist      = "Netlist",
	.Log          = "Simulator output (log)",
}
PDF_PART_KEY := [Pdf_Part]string {
	.Schematic    = "schematic",
	.Waveforms    = "waveforms",
	.Simulation   = "simulation",
	.Simulators   = "simulators",
	.Measurements = "measurements",
	.Values       = "values",
	.Parts        = "parts",
	.Netlist      = "netlist",
	.Log          = "log",
}
PDF_PARTS_DEFAULT :: bit_set[Pdf_Part]{.Schematic, .Waveforms, .Simulation, .Measurements, .Values}

Pdf_Options :: struct {
	parts:  bit_set[Pdf_Part],
	theme:  bool, // the theme's colours (else a white page with the colours of a light theme)
	letter: bool, // US Letter (else A4)
}

// The options chosen last time (the preferences), the usual ones the first time.
pdf_options_load :: proc() -> Pdf_Options {
	o := Pdf_Options{theme = pref_bool("pdf-theme"), letter = pref_bool("pdf-letter")}
	keys := pref_list("pdf-parts")
	if len(keys) == 0 && !pref_bool("pdf-saved") do return {PDF_PARTS_DEFAULT, o.theme, o.letter}
	for k in keys do if p, ok := pdf_part_of(k); ok do o.parts += {p}
	return o
}

pdf_options_save :: proc(o: Pdf_Options) {
	keys := make([dynamic]string, context.temp_allocator)
	for p in Pdf_Part do if p in o.parts do append(&keys, PDF_PART_KEY[p])
	pref_put_list("pdf-parts", keys[:])
	pref_put_bool("pdf-saved", true)
	pref_put_bool("pdf-theme", o.theme)
	pref_put_bool("pdf-letter", o.letter)
}

// Where the PDF goes unless the user says otherwise: the schematic's results folder (where its
// runs write their netlist, raw and log files: run_dir_for's, not VACASK's own folder in it),
// named after the schematic.
pdf_default_path :: proc(d: ^Doc) -> string {
	dir, stem := run_dir_for(d.path, d.id, .Spice)
	return path_join(dir, tcat(stem, ".pdf"))
}

// The file a typed path names: ~ for the home folder, a relative one from the schematic's
// folder, a folder gets the default name, and .pdf at the end.
pdf_path_of :: proc(d: ^Doc, typed: string) -> string {
	p := clean_path(typed)
	if len(p) == 0 do return pdf_default_path(d)
	if p[0] == '~' do p = path_join(home_dir(), p[1:])
	if !is_abs(p) do p = path_join(dir_name(abs_path(d.path)) if len(d.path) > 0 else cwd(), p)
	if dir_exists(p) do p = path_join(p, base_name(pdf_default_path(d)))
	if file_ext_lower(p) != "pdf" do p = tcat(p, ".pdf")
	return p
}

pdf_part_of :: proc(key: string) -> (Pdf_Part, bool) {
	for p in Pdf_Part do if PDF_PART_KEY[p] == key do return p, true
	return {}, false
}

// Why a part cannot go into the PDF now ("": it can).
pdf_part_missing :: proc(d: ^Doc, p: Pdf_Part) -> string {
	r := &d.run
	#partial switch p {
	case .Waveforms:
		switch r.state {
		case .Running: return "the simulation is still running"
		case .Idle: return "no results yet: run the simulation (F5)"
		case .Failed: return tcat("the simulation failed: ", one_line(r.message))
		case .Done:
		}
		if len(wave_listed_plots(r)) == 0 do return "the run has no waveforms, only one-point results (see Values)"
		if wave_trace_count(&d.wave) == 0 {
			return "no traces in the waveform viewer: click wires and parts to add them (on the command line: --trace)"
		}
	case .Measurements:
		if r.state == .Running do return "the simulation is still running"
		if len(r.meas_rows) == 0 do return "no .meas results"
	case .Values:
		if r.state == .Running do return "the simulation is still running"
		if len(wave_value_rows(r)) == 0 do return "no one-point results (an operating point, the integrated noise)"
	case .Parts:
		if len(d.sch.comps) == 0 do return "the schematic has no parts"
	case .Log:
		if r.state == .Running do return "the simulation is still running"
		if len(r.log_text) == 0 do return "no simulator output yet: run the simulation"
	}
	return ""
}

// ---------------------------------------------------------------------------
// Pages

@(private = "file")
MARGIN :: 36
@(private = "file")
HEAD :: 22 // the header line and the space under it
@(private = "file")
TEXT :: 9 // text size of the text pages

@(private = "file")
Export :: struct {
	d:       ^Doc,
	o:       Pdf_Options,
	pages:   [dynamic]^Pdf_Page,
	paper:   [2]f32, // portrait: width, height
	title:   string,
	stamp:   string, // "vspice 0.9 · 2026-12-04 14:05 UTC"
	skipped: [dynamic]string, // parts asked for and not included, with why
	// the text page being written, and where on it
	text_pg: ^Pdf_Page,
	y:       f32,
}

// A page: every page is the same, the paper on its side (the drawings fit it, and a text page
// takes wide netlist lines).
@(private = "file")
page_new :: proc(e: ^Export, bg: Color) -> ^Pdf_Page {
	w, h := e.paper.y, e.paper.x
	pg := pdf_page_new(w, h)
	append(&e.pages, pg)
	pdf_out = pg
	if bg != {255, 255, 255, 255} do fill({0, 0, w, h}, bg)
	return pg
}

// The header of a page: the schematic's name and, on the right, Vspice and the date.
@(private = "file")
page_header :: proc(e: ^Export, pg: ^Pdf_Page, fg, muted: Color) {
	pdf_text(e.title, MARGIN, MARGIN - 4, 11, fg, .Bold)
	sw := pdf_text_w(e.stamp, 8, .Sans)
	pdf_text(e.stamp, pg.w - MARGIN - sw, MARGIN - 2, 8, muted, .Sans)
	line(MARGIN, MARGIN + 11, pg.w - MARGIN, MARGIN + 11, alpha(muted, 120), 0.5)
}

// The area of a page under its header.
@(private = "file")
page_body :: proc(pg: ^Pdf_Page) -> Rect {
	return {MARGIN, MARGIN + HEAD, pg.w - 2 * MARGIN, pg.h - 2 * MARGIN - HEAD}
}

// The theme the pages take: the current one, or a white page with a light theme's colours.
@(private = "file")
export_theme :: proc(o: Pdf_Options) -> Theme {
	if o.theme do return th
	t := th
	if t.dark {
		for x in themes do if !x.dark && x.name == "Light" {t = x; break}
		if t.dark do for x in themes do if !x.dark {t = x; break}
	}
	white := Color{255, 255, 255, 255}
	t.bg, t.s_bg, t.w_bg, t.w_plot = white, white, white, white
	return t
}

// ---------------------------------------------------------------------------
// The schematic and the waveforms

@(private = "file")
page_schematic :: proc(e: ^Export) {
	d := e.d
	pg := page_new(e, th.s_bg)
	page_header(e, pg, th.s_text, th.s_ref)
	r := page_body(pg)
	ni := nets_laid_out(&d.sch)
	lo, hi, ok := sch_bounds(&d.sch)
	if !ok {
		draw_text("The schematic is empty.", r.x, r.y, th.s_ref, 11)
		return
	}
	// fitted to the page, not larger than twice the screen's usual size (a small circuit)
	w := max(hi.x - lo.x, 64) + 48
	h := max(hi.y - lo.y, 64) + 48
	v := View{r = r, c = {r.x + r.w / 2, r.y + r.h / 2}, cam = (lo + hi) / 2, z = min(r.w / w, r.h / h, 2)}
	push_clip(r)
	paint_schematic(d, v, &ni, {}, -1, false)
	pop_clip()
}

@(private = "file")
page_waveforms :: proc(e: ^Export) {
	d := e.d
	w := &d.wave
	if w.dirty do wave_eval(w, d)
	pg := page_new(e, th.w_bg)
	page_header(e, pg, th.w_text, alpha(th.w_text, 160))
	r := page_body(pg)
	// what is shown: the analysis, the simulator that ran it, and whether the circuit changed since
	fsz: f32 = 8
	caption := ""
	if w.plot_idx >= 0 && w.plot_idx < len(d.run.plots) do caption = d.run.plots[w.plot_idx].name
	if sim := simulator_def(d.run.sim_id); sim != nil {
		// the version alone when it names the simulator ("ngspice-47")
		v := sim_version(sim)
		who := sim.name
		if len(v) > 0 do who = v if strings.contains(lower(v), lower(sim.name)) else tcat(sim.name, " ", v)
		caption = tcat(caption, "  ·  ", who)
	}
	draw_text(caption, r.x, r.y, th.w_text, 9)
	cut_top(&r, 14)
	if !run_current(&d.run, &d.sch, doc_source(d)) {
		draw_text(
			"The schematic was changed after this simulation: the waveforms are of the circuit as it was then.", r.x,
			r.y, th.err, 9,
		)
		cut_top(&r, 14)
	}
	paint_waves(d, r, fsz, false)
	if w.cursors[0].on || w.cursors[1].on do draw_cursor_box(w, r, fsz, false)
}

// ---------------------------------------------------------------------------
// Text pages: headings, lines, tables, flowing onto new pages, in the theme's colours (its
// text, muted text and error colours on its background)

// Room for h more points on the text page, else a new page (after a drawing, text goes on a
// page of its own).
@(private = "file")
need :: proc(e: ^Export, h: f32) {
	if e.text_pg != nil && pdf_out == e.text_pg && e.y + h <= pdf_out.h - MARGIN do return
	pg := page_new(e, th.bg)
	page_header(e, pg, th.fg, th.muted)
	e.text_pg = pg
	e.y = page_body(pg).y
}

@(private = "file")
heading :: proc(e: ^Export, s: string) {
	need(e, 40) // not alone at the foot of a page
	if e.y > page_body(pdf_out).y do e.y += 10
	pdf_text(s, MARGIN, e.y, 13, th.fg, .Bold)
	e.y += 19
}

// The width of the text on a text page.
@(private = "file")
text_width :: proc(e: ^Export) -> f32 {return e.paper.y - 2 * MARGIN}

// Lines of text, wrapped; col {} is the theme's text colour.
@(private = "file")
para :: proc(e: ^Export, s: string, col: Color = {}, mono := false, size: f32 = TEXT) {
	col := col if col != {} else th.fg
	for l in wrap_text(s, text_width(e), size, mono) {
		need(e, size + 3)
		pdf_text(l, MARGIN, e.y, size, col, .Mono if mono else .Sans)
		e.y += size + 3
	}
}

// Cells side by side at xs, their lines under each other: kept together when a page has the
// room, else going on over the page's end.
@(private = "file")
columns :: proc(e: ^Export, cells: [][]string, xs: []f32, cols: []Color, font: Pdf_Font) {
	n := 1
	for c in cells do n = max(n, len(c))
	if h := f32(n) * (TEXT + 3); h <= e.paper.x - 2 * MARGIN - HEAD do need(e, h)
	for k in 0 ..< n {
		need(e, TEXT + 3)
		for c, i in cells do if k < len(c) do pdf_text(c[k], xs[i], e.y, TEXT, cols[i % len(cols)], font)
		e.y += TEXT + 3
	}
}

// Rows of cells under bold heads; a cell too wide for its column wraps, the last column takes
// what the others leave.
@(private = "file")
table :: proc(e: ^Export, heads: []string, rows: [][]string) {
	need(e, 3 * (TEXT + 4))
	avail := text_width(e)
	cw := column_widths(heads, rows, TEXT, 14)
	total: f32 = 0
	for c in cw do total += c
	if total > avail {
		// the widest columns give way, down to a quarter of the page each at least
		over := total - avail
		for over > 0.5 {
			wi := 0
			for c, i in cw do if c > cw[wi] do wi = i
			give := min(over, cw[wi] - avail / 4)
			if give <= 0.5 do break
			cw[wi] -= give
			over -= give
		}
	}
	row :: proc(e: ^Export, cells: []string, cw: []f32, font: Pdf_Font, col: Color) {
		cl := make([][]string, len(cells), context.temp_allocator)
		xs := make([]f32, len(cells), context.temp_allocator)
		x: f32 = MARGIN
		for s, c in cells {
			cl[c], xs[c] = wrap_text(s, cw[c] - 10, TEXT), x
			x += cw[c]
		}
		columns(e, cl, xs, {col}, font)
		e.y += 3
	}
	row(e, heads, cw, .Bold, th.muted)
	for r in rows do row(e, r, cw, .Sans, th.fg)
}

// A table row (its own copy: a literal in a loop is the same memory each time round).
@(private = "file")
cells :: proc(s: ..string) -> []string {return slice.clone(s, context.temp_allocator)}

// Key and value lines.
@(private = "file")
pairs :: proc(e: ^Export, kv: [][2]string) {
	rows := make([dynamic][]string, context.temp_allocator)
	for p in kv do append(&rows, cells(p[0], p[1]))
	cw := column_widths({}, rows[:], TEXT, 14)
	for p in kv {
		columns(
			e, {{p[0]}, wrap_text(p[1], text_width(e) - cw[0], TEXT)}, {MARGIN, MARGIN + cw[0]}, {th.muted, th.fg},
			.Sans,
		)
	}
}

@(private = "file")
section_simulation :: proc(e: ^Export) {
	d := e.d
	r := &d.run
	heading(e, "Simulation")
	kv := make([dynamic][2]string, context.temp_allocator)
	sim := simulator_def(r.sim_id) if r.state != .Idle else doc_sim(d)
	if sim != nil {
		append(&kv, [2]string{"Simulator", sim.name})
		v := sim_version(sim)
		append(&kv, [2]string{"Version", v if len(v) > 0 else "unknown (the program was not found or did not say)"})
		prog := "(no program set)"
		if len(sim.command) > 0 {
			p, found := find_program(sim.command[0])
			prog = p if found else tcat(sim.command[0], " (not found)")
		}
		append(&kv, [2]string{"Program", prog})
		if now := doc_sim(d); r.state != .Idle && now != nil && now.id != sim.id {
			append(&kv, [2]string{"Chosen now", tcat(now.name, " (the results are of ", sim.name, ")")})
		}
	}
	switch r.state {
	case .Idle: append(&kv, [2]string{"Run", "not run yet"})
	case .Running: append(&kv, [2]string{"Run", "still running"})
	case .Failed: append(&kv, [2]string{"Run", tcat("failed: ", r.message)})
	case .Done:
		append(&kv, [2]string{"Run", r.message if len(r.message) > 0 else "done"})
		append(&kv, [2]string{"Time", fmt.tprintf("%.2f s", r.elapsed)})
		if len(r.steps) > 1 {
			append(&kv, [2]string{
				"Runs",
				fmt.tprintf(
					"%d (%s)", len(r.steps), "a .fra" if r.fra.on else "a Monte Carlo" if r.random else "a .step",
				),
			})
		}
		if !run_current(r, &d.sch, doc_source(d)) {
			append(&kv, [2]string{
				"Results", "of the circuit before its last changes (run it again for the circuit as it is)",
			})
		}
	}
	// the analyses and other directives of the schematic
	dirs := make([dynamic]string, context.temp_allocator)
	for t in d.sch.texts {
		if t.directive {
			for l in split_lines(t.text) do if len(strings.trim_space(l)) > 0 do append(&dirs, strings.trim_space(l))
		}
	}
	append(&kv, [2]string{
		"Directives", strings.join(dirs[:], "\n", context.temp_allocator) if len(dirs) > 0 else "(none)",
	})
	if r.state == .Done && len(r.plots) > 0 {
		names := make([dynamic]string, context.temp_allocator)
		for &p in r.plots {
			append(&names, fmt.tprintf("%s (%d point%s)", p.name, p.npoints, "" if p.npoints == 1 else "s"))
		}
		append(&kv, [2]string{"Results", strings.join(names[:], "\n", context.temp_allocator)})
	}
	pairs(e, kv[:])
	if len(r.warnings) > 0 {
		e.y += 6
		para(e, fmt.tprintf("Warnings (%d)", len(r.warnings)), th.muted)
		for w in r.warnings do para(e, tcat("•  ", w), th.err)
	}
}

@(private = "file")
section_simulators :: proc(e: ^Export) {
	heading(e, "Simulators")
	rows := make([dynamic][]string, context.temp_allocator)
	for &s in S.simulators {
		prog, ver := "(no program set)", ""
		if len(s.command) > 0 {
			p, found := find_program(s.command[0])
			prog = p if found else tcat(s.command[0], " (not found)")
			if found do ver = sim_version(&s)
		}
		used := ""
		if s.id == e.d.run.sim_id && e.d.run.state == .Done do used = "ran these results"
		else if sim := doc_sim(e.d); sim != nil && sim.id == s.id do used = "chosen"
		append(&rows, cells(s.name, ver, prog, used))
	}
	table(e, {"Simulator", "Version", "Program", ""}, rows[:])
}

@(private = "file")
meas_table :: proc(e: ^Export, rows: []Meas_Row) {
	cells := make([dynamic][]string, context.temp_allocator)
	for r in rows do append(&cells, meas_cells(r))
	table(e, MEAS_HEADS[:], cells[:])
}

@(private = "file")
section_parts :: proc(e: ^Export) {
	heading(e, "Parts")
	rows := make([dynamic][]string, context.temp_allocator)
	for c in e.d.sch.comps {
		kind := c.sym
		if sym := symbol_find(c.sym); sym != nil && len(sym.desc) > 0 do kind = sym.desc
		append(&rows, cells(c.ref, c.value, kind))
	}
	table(e, {"Name", "Value", "Part"}, rows[:])
}

@(private = "file")
section_netlist :: proc(e: ^Export) {
	d := e.d
	heading(e, "Netlist")
	sim := doc_sim(d)
	if sim == nil {
		para(e, "No simulator is set up.", th.err)
		return
	}
	_, stem := run_dir_for(d.path, d.id, sim.dialect)
	nl := run_netlist(&d.sch, doc_source(d), stem, sim)
	para(e, tcat("For ", sim.name, ":"), th.muted)
	for x in nl.errors do para(e, tcat("error: ", x), th.err)
	para(e, nl.text, {}, true, 7.5)
}

// ---------------------------------------------------------------------------

// The PDF of the schematic d with the parts in o, and the parts asked for that could not be
// included, with why. list_skipped: those also at the end of the PDF (asked for by name on the
// command line; the dialog shows them greyed, with why, before the export).
pdf_export :: proc(d: ^Doc, o: Pdf_Options, list_skipped := false) -> (data: []u8, skipped: []string) {
	e := Export{d = d, o = o, paper = {612, 792} if o.letter else {595.28, 841.89}}
	e.pages = make([dynamic]^Pdf_Page, context.temp_allocator)
	e.skipped = make([dynamic]string, context.temp_allocator)
	e.title = base_name(d.path) if len(d.path) > 0 else fmt.tprintf("untitled-%d", d.id)
	now := time.now()
	y, mo, dd := time.date(now)
	h, mi, _ := time.clock(now)
	e.stamp = fmt.tprintf("vspice %s  ·  %04d-%02d-%02d %02d:%02d UTC", VSPICE_VERSION, y, int(mo), dd, h, mi)
	// drawn as on a screen at 100 %, in the export's colours
	saved_theme, saved_scale := th, ui_scale
	th, ui_scale = export_theme(o), 1
	defer {th, ui_scale, pdf_out = saved_theme, saved_scale, nil}

	parts := o.parts
	for p in Pdf_Part do if p in parts {
		if why := pdf_part_missing(d, p); len(why) > 0 {
			parts -= {p}
			append(&e.skipped, tcat(PDF_PART_KEY[p], ": ", why))
		}
	}
	if .Schematic in parts do page_schematic(&e)
	if .Waveforms in parts do page_waveforms(&e)
	if .Simulation in parts do section_simulation(&e)
	if .Simulators in parts do section_simulators(&e)
	if .Measurements in parts {
		heading(&e, "Measurements")
		meas_table(&e, d.run.meas_rows[:])
	}
	if .Values in parts {
		heading(&e, "Values")
		meas_table(&e, wave_value_rows(&d.run))
	}
	if .Parts in parts do section_parts(&e)
	if .Netlist in parts do section_netlist(&e)
	if .Log in parts {
		heading(&e, tcat("Simulator output (", d.run.sim_name, ")"))
		para(&e, d.run.log_text, {}, true, 7.5)
	}
	// parts asked for that are not there, and why
	if list_skipped && len(e.skipped) > 0 {
		heading(&e, "Not included")
		for s in e.skipped do para(&e, tcat("•  ", s), th.muted)
	}
	if len(e.pages) == 0 do para(&e, "Nothing was chosen to export.", th.muted)
	// page numbers
	for pg, i in e.pages {
		s := fmt.tprintf("%d / %d", i + 1, len(e.pages))
		pdf_out = pg
		pdf_text(s, pg.w - MARGIN - pdf_text_w(s, 8, .Sans), pg.h - MARGIN + 10, 8, th.muted, .Sans)
		pdf_finish_page(pg)
	}
	pdf_out = nil
	return pdf_write(e.pages[:], e.title, "Schematic and simulation"), e.skipped[:]
}
