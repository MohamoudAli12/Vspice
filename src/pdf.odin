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
import "core:slice"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

// A small vector PDF writer (loomer's, with Courier for netlists and without pictures).
// Page units are points with the origin top-left, y down, as on the screen: while pdf_out is
// set, the drawing helpers of ui_core.odin (fill, line, draw_text, text_w …) draw on its page
// instead of the window, so the schematic and the waveforms are drawn by the code that draws
// them on the screen.

Pdf_Page :: struct {
	w, h:    f32,
	content: strings.Builder,
	alphas:  map[int]bool,
	depth:   int, // clips open
}

pdf_out: ^Pdf_Page // the page being drawn on (nil: the window)

pdf_page_new :: proc(w, h: f32) -> ^Pdf_Page {
	p := new(Pdf_Page, context.temp_allocator)
	p.w, p.h = w, h
	p.content = strings.builder_make(context.temp_allocator)
	p.alphas = make(map[int]bool, 8, context.temp_allocator)
	return p
}

pdf_finish_page :: proc(pg: ^Pdf_Page) {
	for pg.depth > 0 {
		strings.write_string(&pg.content, "Q\n")
		pg.depth -= 1
	}
}

// Compact decimal (3 decimals at most).
@(private = "file")
pn :: proc(x: f32) -> string {
	r := math.round(f64(x) * 1000.0)
	if r == 0 || math.is_nan(r) || math.is_inf(r) do return "0"
	neg := r < 0
	a := i64(abs(r))
	ip, fp := a / 1000, a % 1000
	s := fmt.tprintf("%d", ip)
	if fp != 0 do s = fmt.tprintf("%d.%s", ip, strings.trim_right(fmt.tprintf("%03d", fp), "0"))
	return tcat("-", s) if neg else s
}

// The Windows-1252 byte of a character, or a replacement text.
@(private = "file")
cp1252 :: proc(r: rune) -> (b: u8, rep: string, ok: bool) {
	if (r >= 32 && r < 127) || (r >= 0xA0 && r <= 0xFF) do return u8(r), "", true
	switch r {
	case 0x20AC: return 0x80, "", true
	case 0x201A: return 0x82, "", true
	case 0x0192: return 0x83, "", true
	case 0x201E: return 0x84, "", true
	case 0x2026: return 0x85, "", true
	case 0x2020: return 0x86, "", true
	case 0x2021: return 0x87, "", true
	case 0x02C6: return 0x88, "", true
	case 0x2030: return 0x89, "", true
	case 0x0160: return 0x8A, "", true
	case 0x2039: return 0x8B, "", true
	case 0x0152: return 0x8C, "", true
	case 0x017D: return 0x8E, "", true
	case 0x2018: return 0x91, "", true
	case 0x2019: return 0x92, "", true
	case 0x201C: return 0x93, "", true
	case 0x201D: return 0x94, "", true
	case 0x2022, 0x00B7: return 0x95 if r == 0x2022 else 0xB7, "", true
	case 0x2013: return 0x96, "", true
	case 0x2014: return 0x97, "", true
	case 0x02DC: return 0x98, "", true
	case 0x2122: return 0x99, "", true
	case 0x0161: return 0x9A, "", true
	case 0x203A: return 0x9B, "", true
	case 0x0153: return 0x9C, "", true
	case 0x017E: return 0x9E, "", true
	case 0x0178: return 0x9F, "", true
	case 0x03BC: return 0xB5, "", true // Greek mu: the micro sign
	case 0x2194: return 0, "<->", false
	case 0x2192: return 0, "->", false
	case 0x2190: return 0, "<-", false
	case 0x2212: return 0, "-", false
	case 0x2264: return 0, "<=", false
	case 0x2265: return 0, ">=", false
	case 0x2248: return 0, "~", false
	case 0x2260: return 0, "!=", false
	case 0x2220: return 0, "<", false // the angle of a phase
	case 0x0394: return 0, "d", false // Δ
	case 0x03A9, 0x2126: return 0, "Ohm", false
	case 0x2501, 0x2500: return 0, "-", false
	case 0x2191: return 0, "^", false
	case 0x221A: return 0, "rt", false // nV/√Hz: nV/rtHz
	}
	return '?', "", true
}

@(private = "file")
encode_bytes :: proc(s: string) -> []u8 {
	out := make([dynamic]u8, 0, len(s), context.temp_allocator)
	for r in s {
		b, rep, ok := cp1252(r)
		if ok do append(&out, b)
		else do append(&out, ..transmute([]u8)rep)
	}
	return out[:]
}

// Helvetica / Helvetica-Bold advance widths (1/1000 em) for 32 … 126; Courier's are all 600.
@(private = "file")
HELV := [95]u16 {
	278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278,
	556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
	1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
	667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
	333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
	556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
}
@(private = "file")
HELV_BOLD := [95]u16 {
	278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278,
	556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611,
	975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778,
	667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556,
	333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
	611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584,
}

Pdf_Font :: enum u8 {Sans, Bold, Mono}

// The text sizes of the screen are the height of a line (raylib: ascent − descent of the font,
// DejaVu's 1.164 em); a PDF font size is its em. The same size in points gives the same look.
@(private = "file")
EM_PER_SIZE :: 0.859
@(private = "file")
BASELINE :: 0.797 // the baseline under the top of the line, in sizes

pdf_text_w :: proc(s: string, size: f32, font: Pdf_Font) -> f32 {
	t := &HELV_BOLD if font == .Bold else &HELV
	w := 0
	for c in encode_bytes(s) {
		if font == .Mono do w += 600
		else if c >= 32 && c <= 126 do w += int(t[c - 32])
		else do w += 556
	}
	return f32(w) * size * EM_PER_SIZE / 1000.0
}

@(private = "file")
alpha_gs :: proc(pg: ^Pdf_Page, c: Color) -> string {
	if c[3] == 255 do return ""
	k := int(math.round(f32(c[3]) / 255 * 1000))
	pg.alphas[k] = true
	return fmt.tprintf("/GA%d gs\n", k)
}

@(private = "file")
rgb_op :: proc(c: Color, op: string) -> string {
	return fmt.tprintf("%s %s %s %s\n", pn(f32(c[0]) / 255), pn(f32(c[1]) / 255), pn(f32(c[2]) / 255), op)
}

// ---------------------------------------------------------------------------
// Paths

@(private = "file")
KAPPA :: 0.5522847498

@(private = "file")
path_poly :: proc(b: ^strings.Builder, pts: [][2]f32, closed: bool) {
	for p, i in pts do fmt.sbprintf(b, "%s %s %s\n", pn(p.x), pn(p.y), "m" if i == 0 else "l")
	if closed do strings.write_string(b, "h\n")
}

@(private = "file")
path_curve :: proc(b: ^strings.Builder, x1, y1, x2, y2, x3, y3: f32) {
	fmt.sbprintf(b, "%s %s %s %s %s %s c\n", pn(x1), pn(y1), pn(x2), pn(y2), pn(x3), pn(y3))
}

@(private = "file")
path_round_rect :: proc(b: ^strings.Builder, r: Rect, rad: f32) {
	rr := min(rad, r.w / 2, r.h / 2)
	if rr <= 0.01 {
		fmt.sbprintf(b, "%s %s %s %s re\n", pn(r.x), pn(r.y), pn(r.w), pn(r.h))
		return
	}
	k := rr * KAPPA
	x, y, w, h := r.x, r.y, r.w, r.h
	fmt.sbprintf(b, "%s %s m\n", pn(x + rr), pn(y))
	fmt.sbprintf(b, "%s %s l\n", pn(x + w - rr), pn(y))
	path_curve(b, x + w - rr + k, y, x + w, y + rr - k, x + w, y + rr)
	fmt.sbprintf(b, "%s %s l\n", pn(x + w), pn(y + h - rr))
	path_curve(b, x + w, y + h - rr + k, x + w - rr + k, y + h, x + w - rr, y + h)
	fmt.sbprintf(b, "%s %s l\n", pn(x + rr), pn(y + h))
	path_curve(b, x + rr - k, y + h, x, y + h - rr + k, x, y + h - rr)
	fmt.sbprintf(b, "%s %s l\n", pn(x), pn(y + rr))
	path_curve(b, x, y + rr - k, x + rr - k, y, x + rr, y)
	strings.write_string(b, "h\n")
}

@(private = "file")
path_circle :: proc(b: ^strings.Builder, ctr: [2]f32, r: f32) {
	k := r * KAPPA
	x, y := ctr.x, ctr.y
	fmt.sbprintf(b, "%s %s m\n", pn(x + r), pn(y))
	path_curve(b, x + r, y + k, x + k, y + r, x, y + r)
	path_curve(b, x - k, y + r, x - r, y + k, x - r, y)
	path_curve(b, x - r, y - k, x - k, y - r, x, y - r)
	path_curve(b, x + k, y - r, x + r, y - k, x + r, y)
	strings.write_string(b, "h\n")
}

// Fills (width 0) or strokes the path the build proc writes.
@(private = "file")
pdf_paint :: proc(
	col: Color, width: f32, round_caps: bool, dash: []f32, build: proc(b: ^strings.Builder, data: rawptr), data: rawptr,
) {
	pg := pdf_out
	if pg == nil || col[3] == 0 do return
	b := &pg.content
	strings.write_string(b, "q\n")
	strings.write_string(b, alpha_gs(pg, col))
	if width <= 0 {
		strings.write_string(b, rgb_op(col, "rg"))
	} else {
		strings.write_string(b, rgb_op(col, "RG"))
		fmt.sbprintf(b, "%s w %d J 1 j\n", pn(max(0.1, width)), 1 if round_caps else 0)
		if len(dash) > 0 {
			strings.write_string(b, "[")
			for d, i in dash do fmt.sbprintf(b, "%s%s", " " if i > 0 else "", pn(d))
			strings.write_string(b, "] 0 d\n")
		}
	}
	build(b, data)
	strings.write_string(b, "f\nQ\n" if width <= 0 else "S\nQ\n")
}

pdf_rect :: proc(r: Rect, col: Color, rad: f32 = 0, width: f32 = 0) {
	R :: struct {r: Rect, rad: f32}
	x := R{r, rad}
	pdf_paint(
		col, width, false, nil,
		proc(b: ^strings.Builder, data: rawptr) {x := (^R)(data); path_round_rect(b, x.r, x.rad)}, &x,
	)
}

// A polyline (closed: a polygon), stroked with width, or filled when width is 0.
pdf_poly :: proc(pts: [][2]f32, col: Color, width: f32 = 0, closed := false, round_caps := false, dash: []f32 = nil) {
	if len(pts) < 2 do return
	P :: struct {pts: [][2]f32, closed: bool}
	x := P{pts, closed || width <= 0}
	pdf_paint(
		col, width, round_caps, dash,
		proc(b: ^strings.Builder, data: rawptr) {x := (^P)(data); path_poly(b, x.pts, x.closed)}, &x,
	)
}

pdf_circle :: proc(c: [2]f32, r: f32, col: Color, width: f32 = 0) {
	C :: struct {c: [2]f32, r: f32}
	x := C{c, r}
	pdf_paint(
		col, width, false, nil, proc(b: ^strings.Builder, data: rawptr) {x := (^C)(data); path_circle(b, x.c, x.r)}, &x,
	)
}

// Text with its line's top at y (as draw_text places it).
pdf_text :: proc(s: string, x, y, size: f32, col: Color, font: Pdf_Font) {
	pg := pdf_out
	if pg == nil || len(s) == 0 || col[3] == 0 do return
	b := &pg.content
	enc := strings.builder_make(context.temp_allocator)
	for c in encode_bytes(s) do fmt.sbprintf(&enc, "%02X", c)
	fname := "F2" if font == .Bold else "F3" if font == .Mono else "F1"
	// the page is drawn with y down: the text matrix turns the letters upright again
	fmt.sbprintf(
		b, "q\n%s%sBT /%s %s Tf 1 0 0 -1 %s %s Tm <%s> Tj ET\nQ\n", alpha_gs(pg, col), rgb_op(col, "rg"), fname,
		pn(size * EM_PER_SIZE), pn(x), pn(y + size * BASELINE), strings.to_string(enc),
	)
}

pdf_clip :: proc(r: Rect) {
	pg := pdf_out
	if pg == nil do return
	fmt.sbprintf(&pg.content, "q\n%s %s %s %s re W n\n", pn(r.x), pn(r.y), pn(r.w), pn(r.h))
	pg.depth += 1
}

pdf_unclip :: proc() {
	pg := pdf_out
	if pg == nil || pg.depth == 0 do return
	strings.write_string(&pg.content, "Q\n")
	pg.depth -= 1
}

// ---------------------------------------------------------------------------
// The file

@(private = "file")
adler32 :: proc(data: []u8) -> u32 {
	a, b: u32 = 1, 0
	for c in data {
		a = (a + u32(c)) % 65521
		b = (b + a) % 65521
	}
	return b << 16 | a
}

// The zlib stream (FlateDecode) of data.
@(private = "file")
zlib_compress :: proc(data: []u8) -> ([]u8, bool) {
	if len(data) == 0 do return nil, false
	n: i32
	raw := rl.CompressData(raw_data(data), i32(len(data)), &n)
	if raw == nil || n <= 0 do return nil, false
	defer rl.MemFree(raw)
	out := make([]u8, int(n) + 6, context.temp_allocator)
	out[0], out[1] = 0x78, 0x9C
	copy(out[2:], raw[:n])
	ad := adler32(data)
	out[len(out) - 4] = u8(ad >> 24)
	out[len(out) - 3] = u8(ad >> 16)
	out[len(out) - 2] = u8(ad >> 8)
	out[len(out) - 1] = u8(ad)
	return out, true
}

// A PDF text string: (ASCII) or <FEFF…> UTF-16.
@(private = "file")
pdf_string :: proc(s: string) -> string {
	ascii := true
	for c in transmute([]u8)s do if c < 32 || c >= 127 do ascii = false
	if ascii {
		t, _ := strings.replace_all(s, "\\", "\\\\", context.temp_allocator)
		t, _ = strings.replace_all(t, "(", "\\(", context.temp_allocator)
		t, _ = strings.replace_all(t, ")", "\\)", context.temp_allocator)
		return tcat("(", t, ")")
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "<FEFF")
	for r in s {
		if r > 0xFFFF {
			v := u32(r) - 0x10000
			fmt.sbprintf(&b, "%04X%04X", 0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF))
		} else do fmt.sbprintf(&b, "%04X", u32(r))
	}
	strings.write_string(&b, ">")
	return strings.to_string(b)
}

pdf_write :: proc(pages: []^Pdf_Page, title, subject: string) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	offsets := make(map[int]int, 16, context.temp_allocator)
	put :: proc(out: ^[dynamic]u8, s: string) {append(out, ..transmute([]u8)s)}
	obj :: proc(out: ^[dynamic]u8, offsets: ^map[int]int, id: int, parts: ..string) {
		offsets[id] = len(out)
		put(out, fmt.tprintf("%d 0 obj\n", id))
		for p in parts do put(out, p)
		put(out, "\nendobj\n")
	}
	np := len(pages)
	FIRST :: 8 // objects 1 … 7: catalog, pages, three fonts, resources, info
	page_id :: proc(i: int) -> int {return FIRST + 2 * i}
	content_id :: proc(i: int) -> int {return FIRST + 1 + 2 * i}
	alphas := make(map[int]bool, 8, context.temp_allocator)
	for pg in pages do for k in pg.alphas do alphas[k] = true
	akeys := make([dynamic]int, context.temp_allocator)
	for k in alphas do append(&akeys, k)
	slice.sort(akeys[:])
	put(&out, "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n")
	obj(&out, &offsets, 1, "<< /Type /Catalog /Pages 2 0 R >>")
	kids := strings.builder_make(context.temp_allocator)
	for i in 0 ..< np do fmt.sbprintf(&kids, "%s%d 0 R", " " if i > 0 else "", page_id(i))
	obj(&out, &offsets, 2, fmt.tprintf("<< /Type /Pages /Count %d /Kids [%s] >>", np, strings.to_string(kids)))
	obj(&out, &offsets, 3, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
	obj(&out, &offsets, 4, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
	obj(&out, &offsets, 5, "<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>")
	gs := strings.builder_make(context.temp_allocator)
	for k in akeys do fmt.sbprintf(&gs, "/GA%d << /ca %s /CA %s >> ", k, pn(f32(k) / 1000), pn(f32(k) / 1000))
	obj(
		&out, &offsets, 6,
		fmt.tprintf("<< /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R >> /ExtGState << %s>> >>", strings.to_string(gs)),
	)
	now := time.now()
	y, mo, d := time.date(now)
	h, mi, s := time.clock(now)
	obj(&out, &offsets, 7, fmt.tprintf(
		"<< /Producer (vspice %s) /Creator %s%s%s /CreationDate (D:%04d%02d%02d%02d%02d%02dZ) >>",
		VSPICE_VERSION,
		pdf_string(strings.trim_space(generated_line(""))),
		tcat(" /Title ", pdf_string(title)) if len(title) > 0 else "",
		tcat(" /Subject ", pdf_string(subject)) if len(subject) > 0 else "",
		y, int(mo), d, h, mi, s,
	))
	for pg, i in pages {
		obj(
			&out, &offsets, page_id(i),
			fmt.tprintf(
				"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %s %s] /Resources 6 0 R /Contents %d 0 R >>", pn(pg.w),
				pn(pg.h), content_id(i),
			),
		)
		raw := tcat(fmt.tprintf("1 0 0 -1 0 %s cm\n", pn(pg.h)), strings.to_string(pg.content))
		if z, ok := zlib_compress(transmute([]u8)raw); ok {
			obj(
				&out, &offsets, content_id(i), fmt.tprintf("<< /Length %d /Filter /FlateDecode >>\nstream\n", len(z)),
				string(z), "\nendstream",
			)
		} else {
			obj(&out, &offsets, content_id(i), fmt.tprintf("<< /Length %d >>\nstream\n", len(raw)), raw, "\nendstream")
		}
	}
	xref := len(out)
	total := FIRST + 2 * np
	put(&out, fmt.tprintf("xref\n0 %d\n0000000000 65535 f \n", total))
	for id in 1 ..< total do put(&out, fmt.tprintf("%010d 00000 n \n", offsets[id] if id in offsets else 0))
	put(&out, fmt.tprintf("trailer\n<< /Size %d /Root 1 0 R /Info 7 0 R >>\nstartxref\n%d\n%%%%EOF\n", total, xref))
	return out[:]
}
