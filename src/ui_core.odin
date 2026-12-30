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
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"

// A small immediate-mode UI toolkit on raylib (same spirit as loomer's and zapped's).

Rect :: struct {
	x, y, w, h: f32,
}

r_contains :: proc(r: Rect, p: [2]f32) -> bool {return p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h}
// The area two rectangles share.
r_overlap :: proc(a, b: Rect) -> f32 {
	return max(0, min(a.x + a.w, b.x + b.w) - max(a.x, b.x)) * max(0, min(a.y + a.h, b.y + b.h) - max(a.y, b.y))
}
r_inset :: proc(r: Rect, d: f32) -> Rect {return {r.x + d, r.y + d, r.w - 2 * d, r.h - 2 * d}}
cut_left :: proc(r: ^Rect, w: f32) -> Rect {o := Rect{r.x, r.y, w, r.h}; r.x += w; r.w -= w; return o}
cut_right :: proc(r: ^Rect, w: f32) -> Rect {r.w -= w; return {r.x + r.w, r.y, w, r.h}}
cut_top :: proc(r: ^Rect, h: f32) -> Rect {o := Rect{r.x, r.y, r.w, h}; r.y += h; r.h -= h; return o}
cut_bottom :: proc(r: ^Rect, h: f32) -> Rect {r.h -= h; return {r.x, r.y + r.h, r.w, h}}
rlr :: proc(r: Rect) -> rl.Rectangle {return {r.x, r.y, r.w, r.h}}
rlc :: proc(c: Color) -> rl.Color {return rl.Color{c[0], c[1], c[2], c[3]}}

// ---------------------------------------------------------------------------
// Fonts (no font files are bundled: a system font, or the one set in settings.edn)

SANS_FONTS := [?]string {
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
	"/usr/share/fonts/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/TTF/LiberationSans-Regular.ttf",
	"/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf",
	"/usr/share/fonts/gnu-free/FreeSans.otf",
	"/usr/share/fonts/truetype/freefont/FreeSans.ttf",
	"C:\\Windows\\Fonts\\segoeui.ttf",
	"C:\\Windows\\Fonts\\arial.ttf",
	"/System/Library/Fonts/Supplemental/Arial.ttf",
	"/Library/Fonts/Arial.ttf",
}

MONO_FONTS := [?]string {
	"/usr/share/fonts/TTF/DejaVuSansMono.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
	"/usr/share/fonts/dejavu/DejaVuSansMono.ttf",
	"/usr/share/fonts/TTF/JetBrainsMono-Regular.ttf",
	"/usr/share/fonts/TTF/FiraCode-Regular.ttf",
	"/usr/share/fonts/noto/NotoSansMono-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf",
	"/usr/share/fonts/liberation/LiberationMono-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
	"/usr/share/fonts/TTF/LiberationMono-Regular.ttf",
	"C:\\Windows\\Fonts\\consola.ttf",
	"/System/Library/Fonts/Menlo.ttc",
}

FONT_EXTRA :: "•−↶↷▶◀▼▲⚠ΩΩµμΔηφθτω°±·×≤≥→←↑↓–—…‹›✓✗∞√∑≈≠▸▾∠⏵⏹■●"

Font_Set :: struct {
	path:    string,
	cache:   map[i32]rl.Font, // the glyph atlases, by size: every character of font_cps
	big:     map[i32]Big_Atlas, // those of sizes above BIG_TEXT_PX
	big_cps: [dynamic]rune, // the characters drawn so big
}

// Big text (a zoomed schematic) has an atlas of its exact size too, so it is sharp at every
// zoom, but of the characters drawn so big only, and kept only while it is drawn: all the
// characters at every size zoomed through would take hundreds of MB.
Big_Atlas :: struct {
	font:  rl.Font,
	count: int, // the characters of big_cps it has
	used:  bool, // since the last frame began
}

BIG_TEXT_PX :: 64
MAX_TEXT_PX :: 512 // text above this is drawn from this size, enlarged

sans, mono: Font_Set
font_cps: [dynamic]rune
font_known: map[rune]bool // the characters in font_cps
font_stale: bool // new characters seen: rebuild the glyph atlases at the next frame
ui_scale: f32 = 1

fonts_init :: proc() {
	pick :: proc(set: ^Font_Set, user: string, list: []string) {
		for _, f in set.cache do rl.UnloadFont(f)
		clear(&set.cache)
		for _, a in set.big do rl.UnloadFont(a.font)
		clear(&set.big)
		clear(&set.big_cps)
		set.path = ""
		if len(user) > 0 {
			if file_exists(user) do set.path = strings.clone(user)
			else do config_error(tcat("settings.edn: font file not found: ", user))
		}
		if len(set.path) == 0 do for p in list do if file_exists(p) {
			set.path = p
			break
		}
	}
	pick(&sans, S.font, SANS_FONTS[:])
	pick(&mono, S.mono_font, MONO_FONTS[:])
	if len(mono.path) == 0 do mono.path = sans.path
	clear(&font_cps)
	for r in 32 ..< 127 do append(&font_cps, rune(r))
	for r in 160 ..< 256 do if r != 0xAD do append(&font_cps, rune(r))
	for r in FONT_EXTRA do append(&font_cps, r)
	clear(&font_known)
	for r in font_cps do font_known[r] = true
}

// Any text may hold characters outside the preloaded set (file names in other scripts …):
// remember them, and the atlases are rebuilt with them before the next frame.
note_glyphs :: proc(s: string) {
	for i in 0 ..< len(s) do if s[i] >= 0x80 {
		for r in s[i:] do if r >= 0x80 && r != utf8.RUNE_ERROR && !font_known[r] {
			font_known[r] = true
			append(&font_cps, r)
			font_stale = true
		}
		return
	}
}

// Called at the start of a frame, when no draw call still uses the old textures.
fonts_refresh :: proc() {
	for set in ([]^Font_Set{&sans, &mono}) {
		unused := make([dynamic]i32, context.temp_allocator)
		for size, &a in set.big {
			if !a.used do append(&unused, size)
			a.used = false
		}
		for size in unused {
			rl.UnloadFont(set.big[size].font)
			delete_key(&set.big, size)
		}
	}
	if !font_stale do return
	font_stale = false
	for set in ([]^Font_Set{&sans, &mono}) {
		for _, f in set.cache do if f.texture.id != rl.GetFontDefault().texture.id do rl.UnloadFont(f)
		clear(&set.cache)
	}}

// The atlas for text s at a size, and the size to draw it at: the atlas's own, so that each of
// its pixels is one on the screen (a size between two whole ones is drawn at the nearest).
@(private = "file")
font_for :: proc(set: ^Font_Set, s: string, px: f32) -> (f: rl.Font, at: f32) {
	if len(set.path) == 0 do return rl.GetFontDefault(), px
	size := clamp(i32(math.round(px)), 6, MAX_TEXT_PX)
	at = f32(size) if abs(f32(size) - px) <= 0.5 else px
	if size > BIG_TEXT_PX do return big_font(set, s, size), at
	note_glyphs(s)
	if known, ok := set.cache[size]; ok do return known, at
	f = load_atlas(set.path, size, font_cps[:])
	set.cache[size] = f
	return f, at
}

@(private = "file")
big_font :: proc(set: ^Font_Set, s: string, size: i32) -> rl.Font {
	if len(set.big_cps) == 0 do append(&set.big_cps, '?') // (drawn for a character the font lacks)
	for r in s do if !slice.contains(set.big_cps[:], r) do append(&set.big_cps, r)
	a, ok := set.big[size]
	if !ok || a.count < len(set.big_cps) {
		if ok {
			rlgl.DrawRenderBatchActive() // what was drawn with it
			rl.UnloadFont(a.font)
		}
		a.font, a.count = load_atlas(set.path, size, set.big_cps[:]), len(set.big_cps)
	}
	a.used = true
	set.big[size] = a
	return a.font
}

@(private = "file")
load_atlas :: proc(path: string, size: i32, cps: []rune) -> rl.Font {
	rl.SetTraceLogLevel(.ERROR)
	f := rl.LoadFontEx(cstr(path), size, raw_data(cps), i32(len(cps)))
	rl.SetTraceLogLevel(.WARNING)
	font_atlas_gamma(f, S.font_gamma)
	rl.SetTextureFilter(f.texture, .BILINEAR)
	return f
}

// The glyph atlas's coverage raised to gamma (S.font_gamma). The fonts are drawn without
// hinting, so a stem rarely fills whole pixels: its edges are pale and the text looks soft at
// small sizes; below 1 fills them out, as the system's own text rendering does.
@(private = "file")
font_atlas_gamma :: proc(f: rl.Font, gamma: f32) {
	if f.texture.id == 0 || abs(gamma - 1) < 0.01 || f.texture.format != .UNCOMPRESSED_GRAY_ALPHA do return
	img := rl.LoadImageFromTexture(f.texture)
	defer rl.UnloadImage(img)
	if img.data == nil || img.format != .UNCOMPRESSED_GRAY_ALPHA do return
	lut: [256]u8
	for i in 0 ..< 256 do lut[i] = u8(math.round(255 * math.pow(f32(i) / 255, gamma)))
	px := ([^]u8)(img.data)[:img.width * img.height * 2]
	for i := 1; i < len(px); i += 2 do px[i] = lut[px[i]] // the alpha of each gray-alpha pixel
	rl.UpdateTexture(f.texture, img.data)
}

@(private = "file")
run_w :: proc(set: ^Font_Set, s: string, size: f32) -> f32 {
	f, at := font_for(set, s, size)
	return rl.MeasureTextEx(f, cstr(s), at, 0).x
}

@(private = "file")
draw_run :: proc(set: ^Font_Set, s: string, x, y: f32, col: Color, size: f32) {
	tsel_record(s, x, y, size, set == &mono)
	f, at := font_for(set, s, size)
	rl.DrawTextEx(f, cstr(s), {math.round(x), math.round(y)}, at, 0, rlc(col))
}

fs :: proc(k: f32 = 1) -> f32 {return math.round(S.font_size * ui_scale * k)}

cstr :: proc(s: string) -> cstring {return strings.clone_to_cstring(s, context.temp_allocator)}

text_w :: proc(s: string, size: f32 = 0) -> f32 {
	sz := size if size > 0 else fs()
	if len(s) == 0 do return 0
	if pdf_out != nil do return pdf_text_w(s, sz, .Sans)
	return run_w(&sans, s, sz)
}

mono_w :: proc(s: string, size: f32) -> f32 {
	if len(s) == 0 do return 0
	if pdf_out != nil do return pdf_text_w(s, size, .Mono)
	return run_w(&mono, s, size)
}

// A text's width in the sans or the mono font.
font_w :: proc(s: string, size: f32, mono: bool) -> f32 {return mono_w(s, size) if mono else text_w(s, size)}

// The start of s that fills a width w at least, however narrow its characters: what is past it is
// not on the screen, and measuring or drawing it takes time (a line of a million characters).
text_shown :: proc(s: string, w, size: f32) -> string {
	return text_start(s, 4 * (int(max(w, 0) / max(size * 0.2, 1)) + 1)) // (at most 4 bytes a character)
}

// Where in s (a byte, never inside a character) is nearest to x, from the text's left edge.
text_at :: proc(s: string, x: f32, size: f32, mono := false) -> int {
	if x <= 0 do return 0
	w0: f32 = 0
	for i := 0; i < len(s); {
		_, n := utf8.decode_rune_in_string(s[i:])
		w1 := font_w(s[:i + n], size, mono)
		if x < (w0 + w1) / 2 do return i
		w0 = w1
		i += n
	}
	return len(s)
}

draw_text :: proc(s: string, x, y: f32, col: Color, size: f32 = 0) {
	if len(s) == 0 do return
	sz := size if size > 0 else fs()
	if pdf_out != nil {
		pdf_text(s, x, y, sz, col, .Sans)
		return
	}
	draw_run(&sans, s, x, y, col, sz)
}

draw_mono :: proc(s: string, x, y: f32, col: Color, size: f32) {
	if len(s) == 0 do return
	if pdf_out != nil {
		pdf_text(s, x, y, size, col, .Mono)
		return
	}
	draw_run(&mono, s, x, y, col, size)
}

// Text in a rect: align 0 left, 1 centre, 2 right; vertically centred.
text_in :: proc(r: Rect, s: string, col: Color, align := 0, size: f32 = 0, pad: f32 = 6) {
	sz := size if size > 0 else fs()
	w := text_w(s, sz)
	x := r.x + pad
	if align == 1 do x = r.x + (r.w - w) / 2
	if align == 2 do x = r.x + r.w - w - pad
	draw_text(s, x, r.y + (r.h - sz) / 2, col, sz)
}

fit_text :: proc(s: string, w: f32, size: f32 = 0) -> string {
	if text_w(s, size) <= w do return s
	// the longest start of s that fits with "…" after it, by halving: a long text (the .meas
	// of a Monte Carlo in the status bar) takes a dozen measurements, not one per character
	cuts := make([dynamic]int, 0, len(s), context.temp_allocator) // where each character starts
	for _, i in s do append(&cuts, i)
	fits :: proc(s: string, cut: int, w, size: f32) -> bool {return text_w(tcat(s[:cut], "…"), size) <= w}
	if !fits(s, 0, w, size) do return ""
	lo, hi := 0, len(cuts) // s[:cuts[lo]] fits; s[:cuts[hi]] does not (hi = len(cuts): all of s)
	for hi - lo > 1 {
		mid := (lo + hi) / 2
		if fits(s, cuts[mid], w, size) do lo = mid
		else do hi = mid
	}
	return tcat(s[:cuts[lo]], "…")
}

fill :: proc(r: Rect, c: Color) {
	if pdf_out != nil do pdf_rect(r, c)
	else do rl.DrawRectangleRec(rlr(snap_rect(r)), rlc(c)) // edges on whole pixels: crisp
}
// Rounded rectangles as in loomer (FlatLaf): the radius is in UI units (it grows with the UI
// scale), the corners are smooth and the edges sit on whole pixels.
fill_round :: proc(r: Rect, c: Color, rad: f32 = 4) {
	if c[3] == 0 || r.w <= 0 || r.h <= 0 do return
	if pdf_out != nil {
		pdf_rect(r, c, rad * ui_scale)
		return
	}
	q := snap_rect(r)
	rr := min(rad * ui_scale, q.w / 2, q.h / 2)
	if rr <= 0.5 {
		rl.DrawRectangleRec(rlr(q), rlc(c))
		return
	}
	rl.DrawRectangleRounded(rlr(q), 2 * rr / min(q.w, q.h), corner_segments(rr), rlc(c))
}

// The rectangle with its edges on whole pixels.
snap_rect :: proc(r: Rect) -> Rect {
	x0, y0 := math.round(r.x), math.round(r.y)
	return {x0, y0, math.round(r.x + r.w) - x0, math.round(r.y + r.h) - y0}
}
stroke :: proc(r: Rect, c: Color, t: f32 = 1) {
	if pdf_out != nil do pdf_rect(r_inset(r, t / 2), c, 0, t)
	else do rl.DrawRectangleLinesEx(rlr(snap_rect(r)), max(math.round(t), 1), rlc(c)) // whole pixels: crisp
}
stroke_round :: proc(r: Rect, c: Color, rad: f32 = 4, t: f32 = 1) {
	if c[3] == 0 || r.w <= 0 || r.h <= 0 do return
	if pdf_out != nil {
		pdf_rect(r_inset(r, t / 2), c, rad * ui_scale, t)
		return
	}
	q := snap_rect(r)
	tt := max(math.round(t), 1)
	q = {q.x + tt / 2, q.y + tt / 2, q.w - tt, q.h - tt} // the line inside the rectangle, crisp
	rr := min(rad * ui_scale, q.w / 2, q.h / 2)
	if rr <= 0.5 {
		rl.DrawRectangleLinesEx(rlr({q.x - tt / 2, q.y - tt / 2, q.w + tt, q.h + tt}), tt, rlc(c))
		return
	}
	rl.DrawRectangleRoundedLinesEx(rlr(q), 2 * rr / min(q.w, q.h), corner_segments(rr), tt, rlc(c))
}

// The straight pieces a circle of radius r pixels is drawn with: as few as look round (within
// 0.1 pixel), an even number.
circle_segments :: proc(r: f32) -> i32 {
	return clamp(i32(math.ceil(3.6 * math.sqrt(max(r, 0)))) * 2, 8, 36)
}

// Of a rounded corner, a quarter of one (4 at least: with fewer raylib takes a number of its own).
@(private = "file")
corner_segments :: proc(r: f32) -> i32 {return clamp((circle_segments(r) + 3) / 4, 4, 8)}

// Text on the selection colour: white or black, whichever reads better.
sel_fg :: proc() -> Color {
	return Color{255, 255, 255, 255} if luma(th.sel) < 0.6 else Color{0x10, 0x10, 0x10, 255}
}
line :: proc(x0, y0, x1, y1: f32, c: Color, t: f32 = 1) {
	if pdf_out != nil {
		pdf_poly({{x0, y0}, {x1, y1}}, c, t)
		return
	}
	x0, y0, x1, y1 := x0, y0, x1, y1
	// a level or upright line of whole-pixel width: on the pixel grid (a 1 px line at x = 10.0
	// would cover two pixels at half strength: soft and grey)
	if tw := math.round(t); abs(t - tw) < 0.01 && (x0 == x1 || y0 == y1) {
		off: f32 = 0.5 if int(tw) % 2 == 1 else 0
		if x0 == x1 {x0 = math.floor(x0) + off; x1 = x0}
		if y0 == y1 {y0 = math.floor(y0) + off; y1 = y0}
	}
	rl.DrawLineEx({x0, y0}, {x1, y1}, t, rlc(c))
}

// A line through the points, joined (a waveform).
polyline :: proc(pts: [][2]f32, t: f32, c: Color) {
	if len(pts) < 2 do return
	if pdf_out != nil do pdf_poly(pts, c, t)
	else do rl.DrawSplineLinear(raw_data(pts), i32(len(pts)), t, rlc(c))
}

// A filled circle. As a strip of triangles, which raylib's thick lines are too: a line and the
// round ends of it are then drawn together (its own circles are quads, a draw call apart).
disc :: proc(p: [2]f32, r: f32, c: Color) {
	if pdf_out != nil {
		pdf_circle(p, r, c)
		return
	}
	n := int(circle_segments(r))
	pts: [36]rl.Vector2 // (circle_segments' most)
	for i in 0 ..< n {
		// from side to side: the points 0, 1, n-1, 2, n-2 … round the circle
		k := (i + 1) / 2 if i % 2 == 1 else n - i / 2
		a := f32(k) * math.TAU / f32(n)
		pts[i] = {p.x + r * math.cos(a), p.y + r * math.sin(a)}
	}
	rl.DrawTriangleStrip(raw_data(&pts), i32(n), rlc(c))
}

// A circle's outline t wide, centred on the radius r.
ring :: proc(p: [2]f32, r, t: f32, c: Color) {
	if pdf_out != nil do pdf_circle(p, r, c, t)
	else do rl.DrawRing(p, r - t / 2, r + t / 2, 0, 360, 48, rlc(c))
}

// A filled polygon (convex, as a symbol's).
fill_poly :: proc(pts: [][2]f32, c: Color) {
	if len(pts) < 3 do return
	if pdf_out != nil {
		pdf_poly(pts, c)
		return
	}
	// both windings: the points may go either way round
	for i in 1 ..< len(pts) - 1 {
		rl.DrawTriangle(pts[0], pts[i], pts[i + 1], rlc(c))
		rl.DrawTriangle(pts[0], pts[i + 1], pts[i], rlc(c))
	}
}

// A level or upright line of dashes on long and off between (1 wide), crisp on the screen.
dashes :: proc(x0, y0, x1, y1: f32, c: Color, on, off: f32) {
	if pdf_out != nil {
		pdf_poly({{x0, y0}, {x1, y1}}, c, 1, dash = {on, off})
		return
	}
	if x0 == x1 {for y := y0; y < y1; y += on + off do fill({x0, y, 1, min(on, y1 - y)}, c)}
	else {for x := x0; x < x1; x += on + off do fill({x, y0, min(on, x1 - x), 1}, c)}
}

clip_stack: [dynamic]Rect

push_clip :: proc(r: Rect) {
	if pdf_out != nil {
		pdf_clip(r)
		return
	}
	c := r
	if len(clip_stack) > 0 {
		p := clip_stack[len(clip_stack) - 1]
		x0, y0 := max(c.x, p.x), max(c.y, p.y)
		x1, y1 := min(c.x + c.w, p.x + p.w), min(c.y + c.h, p.y + p.h)
		c = {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
	}
	append(&clip_stack, c)
	scissor(c)
}

@(private = "file")
scissor :: proc(c: Rect) {
	if win_input == nil {
		rl.BeginScissorMode(i32(c.x), i32(c.y), i32(c.w), i32(c.h))
		return
	}
	rlgl.DrawRenderBatchActive()
	rlgl.EnableScissorTest()
	rlgl.Scissor(i32(c.x), i32(win_input.size.y - (c.y + c.h)), i32(c.w), i32(c.h))
}

pop_clip :: proc() {
	if pdf_out != nil {
		pdf_unclip()
		return
	}
	pop(&clip_stack)
	if win_input == nil do rl.EndScissorMode()
	else {
		rlgl.DrawRenderBatchActive()
		rlgl.DisableScissorTest()
	}
	if len(clip_stack) > 0 do scissor(clip_stack[len(clip_stack) - 1])
}

// ---------------------------------------------------------------------------
// Input of the window being drawn. win_input = nil: the main window, read through raylib;
// else a pop-out window, whose input arrives through GLFW callbacks (popout.odin).

Window_Input :: struct {
	mouse:    [2]f32,
	down:     [3]bool,
	pressed:  [3]bool,
	released: [3]bool,
	wheel:    f32,
	kdown:    [512]bool,
	khit:     [512]bool,
	krep:     [512]bool,
	chars:    [dynamic]rune,
	size:     [2]f32,
}

win_input: ^Window_Input

// test hooks (VSPICE_ACTIONS click:x,y, dblclick:x,y, rclick:x,y, drag:x,y,x2,y2, type:text,
// key:enter): played
// in turn after the run, through the same input as the mouse and keyboard
Test_Event_Kind :: enum u8 {Click, Double, Right, Drag, Type, Key, Action, Wait}
Test_Event :: struct {
	kind: Test_Event_Kind,
	pos:  [2]f32, // fractions of the window
	to:   [2]f32, // the end of a drag
	text: string,
	key:  rl.KeyboardKey,
}
TEST_EVENT_FRAMES :: 6
test_events: [dynamic]Test_Event
test_ev_frame := -2 // -2 off, -1 waiting for the run, then the frame of the first event
test_wait_until: f64 // a wait: event's end
test_mouse: Maybe([2]f32) // after a click the mouse stays there (the screenshot shows its hover)
test_key: rl.KeyboardKey // a key:… event: pressed for one frame

test_events_pending :: proc() -> bool {return test_ev_frame != -2 && len(test_events) > 0}

key_pressed :: proc(k: rl.KeyboardKey) -> bool {
	if win_input != nil do return int(k) >= 0 && int(k) < 512 && win_input.khit[int(k)]
	return rl.IsKeyPressed(k) || (test_key != .KEY_NULL && test_key == k)
}
key_repeated :: proc(k: rl.KeyboardKey) -> bool {
	if win_input != nil do return int(k) >= 0 && int(k) < 512 && win_input.krep[int(k)]
	return rl.IsKeyPressedRepeat(k)
}
key_down :: proc(k: rl.KeyboardKey) -> bool {
	if win_input != nil do return int(k) >= 0 && int(k) < 512 && win_input.kdown[int(k)]
	return rl.IsKeyDown(k)
}
screen_w :: proc() -> f32 {return win_input.size.x if win_input != nil else f32(rl.GetScreenWidth())}
screen_h :: proc() -> f32 {return win_input.size.y if win_input != nil else f32(rl.GetScreenHeight())}

// ---------------------------------------------------------------------------
// Input state

UI_State :: struct {
	mouse:        [2]f32,
	press_pos:    [2]f32,
	delta:        [2]f32,
	wheel:        f32,
	down:         [3]bool,
	pressed:      [3]bool,
	released:     [3]bool,
	double:       bool,
	last_click:   f64,
	last_click_pos: [2]f32,
	ctrl, shift, alt: bool,
	chars:        [dynamic]rune,
	time:         f64,
	hot:          u64,
	active:       u64,
	focus:        u64,
	edit_buf:     [dynamic]u8,
	edit_cur:     int,
	edit_sel_all: bool, // select everything (turned into the anchor below)
	edit_anchor:  int, // the other end of the selection; -1 = none
	edit_drag:    bool, // the mouse is selecting text in the focused field
	edit_caret:   Rect, // where the focused field's cursor was drawn (its line's height)
	popup_id:     u64,
	popup_rect:   Rect,
	popup_items:  [dynamic]string,
	popup_sel:    int,
	popup_result: int,
	popup_result_id: u64,
	popup_open_frame: bool,
	block:        bool, // mouse over a popup
	modal:        bool, // a dialog is open
	tsel:         Tsel_State, // the selection in read-only text (textsel.odin)
	in_modal:     bool, // drawing the dialog now
	tip:          string,
	tip_id:       u64,
	tip_since:    f64,
	cursor:       rl.MouseCursor,
	scroll:       map[u64]f32,
	id_scope:     int, // mixed into every id: the editor tab being drawn (0: none)
	focus_next:   u64, // give this field focus on its next frame
	fields:       [dynamic]u64, // the text fields drawn this frame, in order (Tab goes along them)
	fields_prev:  [dynamic]u64, // the last frame's
	field_menu:   u64, // the field whose right-click menu (cut, copy, paste) is open
	field_lines:  bool, // it takes several lines
	menu:         Open_Menu, // the items of the menu opened last (menu.odin)
	sub_open:     int, // the parent item whose submenu is open; -1 = none
	sub_rect:     Rect,
	sub_result:   int, // the submenu item picked (menu_result gives the parent item)
	sb_drag:      u64, // the scroll area whose scrollbar thumb is being dragged
	sb_grab:      f32, // where in the thumb it was grabbed
}

ui: UI_State

id_of :: proc(s: string, salt: int = 0) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in transmute([]u8)s {
		h ~= u64(b)
		h *= 0x100000001b3
	}
	h ~= u64(salt) * 0x9E3779B97F4A7C15
	h ~= u64(ui.id_scope) * 0xC2B2AE3D27D4EB4F
	return h
}

ui_begin_frame :: proc() {
	m := win_input.mouse if win_input != nil else ([2]f32)(rl.GetMousePosition())
	ui.delta = {m.x - ui.mouse.x, m.y - ui.mouse.y}
	ui.mouse = {m.x, m.y}
	ui.wheel = win_input.wheel if win_input != nil else rl.GetMouseWheelMove()
	btns := [3]rl.MouseButton{.LEFT, .RIGHT, .MIDDLE}
	for b, i in btns {
		if win_input != nil {
			ui.down[i] = win_input.down[i]
			ui.pressed[i] = win_input.pressed[i]
			ui.released[i] = win_input.released[i]
		} else {
			ui.down[i] = rl.IsMouseButtonDown(b)
			ui.pressed[i] = rl.IsMouseButtonPressed(b)
			ui.released[i] = rl.IsMouseButtonReleased(b)
		}
		if ui.pressed[i] do ui.press_pos = ui.mouse
	}
	ui.time = rl.GetTime()
	ui.double = false
	if ui.pressed[0] {
		d := ui.mouse - ui.last_click_pos
		if ui.time - ui.last_click < 0.35 && d.x * d.x + d.y * d.y < 36 do ui.double = true
		ui.last_click = ui.time
		ui.last_click_pos = ui.mouse
	}
	ui.ctrl = key_down(.LEFT_CONTROL) || key_down(.RIGHT_CONTROL) || key_down(.LEFT_SUPER) || key_down(.RIGHT_SUPER)
	ui.shift = key_down(.LEFT_SHIFT) || key_down(.RIGHT_SHIFT)
	ui.alt = key_down(.LEFT_ALT) || key_down(.RIGHT_ALT)
	clear(&ui.chars)
	if win_input != nil do append(&ui.chars, ..win_input.chars[:])
	else do for {
		c := rl.GetCharPressed()
		if c == 0 do break
		append(&ui.chars, c)
	}
	if win_input == nil do test_event_frame()
	ui.block = ui.popup_id != 0 &&
		(r_contains(ui.popup_rect, ui.mouse) || (ui.sub_open >= 0 && r_contains(ui.sub_rect, ui.mouse)))
	ui.hot = 0
	ui.cursor = .DEFAULT
	if !ui.down[0] && !ui.released[0] do ui.active = 0
	ui.popup_open_frame = false
	ui.fields, ui.fields_prev = ui.fields_prev, ui.fields
	clear(&ui.fields)
}

// One frame of the test event being played: a click is pressed and released (a double-click
// twice), text is typed on its first frame.
@(private = "file")
test_event_frame :: proc() {
	if test_ev_frame >= 0 && len(test_events) > 0 {
		ev := test_events[0]
		f := test_ev_frame
		test_key = .KEY_NULL
		switch ev.kind {
		case .Type:
			if f == 0 do for c in ev.text do append(&ui.chars, c)
		case .Key:
			if f == 0 {
				test_key = ev.key
				// Like a real key press, a printable key also types its character.
				k := int(ev.key)
				if k >= 32 && k < 127 do append(&ui.chars, rune(k + 32 if k >= 'A' && k <= 'Z' else k))
			}
		case .Action:
			if f == 0 do test_action(ev.text)
		case .Wait: // wait:<seconds> (pos.x): the next events after that long
			if f == 0 do test_wait_until = ui.time + f64(ev.pos.x)
			else if ui.time < test_wait_until do return // held at its second frame till then
		case .Drag: // pressed, moved in two steps, released
			test_mouse = ev.pos + (ev.to - ev.pos) * min(f32(f) / 2, 1)
			ui.pressed[0] = f == 0
			ui.down[0] = f < 4
			ui.released[0] = f == 4
		case .Click, .Double, .Right:
			test_mouse = ev.pos
			b := 1 if ev.kind == .Right else 0
			n := 2 if ev.kind == .Double else 1
			if f < 2 * n {
				if f % 2 == 0 {
					ui.pressed[b] = true
					ui.down[b] = true
				} else do ui.released[b] = true
			}
			if b == 0 do ui.double = ev.kind == .Double && f == 2
		}
		test_ev_frame += 1
		if test_ev_frame >= TEST_EVENT_FRAMES {
			ordered_remove(&test_events, 0)
			test_ev_frame = 0
		}
	}
	if m, ok := test_mouse.?; ok {
		ui.mouse = {m.x * screen_w(), m.y * screen_h()}
		ui.delta = {}
		if ui.pressed[0] || ui.pressed[1] do ui.press_pos = ui.mouse
	}
}

ui_end_frame :: proc() {
	// (a click in a menu, the field's own right-click menu among them, keeps it)
	if ui.pressed[0] && ui.hot == 0 && ui.focus != 0 && ui.focus_next == 0 && !ui.block do ui.focus = 0
	if win_input == nil {
		cur := ui.cursor
		// X11 draws the diagonal and "not allowed" shapes only from a cursor theme: without
		// one GLFW warns ("Standard cursor shape unavailable") and shows none
		when ODIN_OS == .Linux {
			#partial switch cur {
			case .RESIZE_NWSE, .RESIZE_NESW: cur = .RESIZE_ALL
			case .NOT_ALLOWED: cur = .ARROW
			}
		}
		// set when it changes (raylib makes a new GLFW cursor each time)
		@(static) shown: rl.MouseCursor = .DEFAULT
		if cur != shown {
			rl.SetMouseCursor(cur)
			shown = cur
		}
	}
}

mouse_free :: proc() -> bool {
	if ui.block do return false
	if ui.modal && !ui.in_modal do return false
	return true
}

hover :: proc(r: Rect) -> bool {
	if !mouse_free() do return false
	if len(clip_stack) > 0 && !r_contains(clip_stack[len(clip_stack) - 1], ui.mouse) do return false
	return r_contains(r, ui.mouse)
}

typing :: proc() -> bool {return ui.focus != 0}

key :: proc(k: rl.KeyboardKey) -> bool {return key_pressed(k) || key_repeated(k)}

tooltip :: proc(id: u64, text: string) {
	if !S.tooltips do return
	if ui.tip_id != id {
		ui.tip_id = id
		ui.tip_since = ui.time
	}
	ui.tip = text
}

// ---------------------------------------------------------------------------
// Widgets

// Whether the mouse is over a widget that takes clicks: the hand, its tip, and a press begun on
// it (ui.active: released on it, it is a click).
@(private = "file")
pressable :: proc(id: u64, r: Rect, enabled: bool, tip := "") -> bool {
	if !enabled || !hover(r) do return false
	ui.hot = id
	ui.cursor = .POINTING_HAND
	if ui.pressed[0] do ui.active = id
	if len(tip) > 0 do tooltip(id, tip)
	return true
}

button :: proc(
	id_s: string, r: Rect, text: string, enabled := true, primary := false, selected := false, tip := "",
	icon := Icon.None,
) -> bool {
	id := id_of(id_s)
	h := pressable(id, r, enabled, tip)
	// as loomer: a filled rounded button with a thin border; hover and press darken it a little
	bg := mix(th.bg, th.fg, 0.13) if th.dark else th.input
	if primary do bg = th.accent
	if selected do bg = mix(th.bg, th.accent, 0.45)
	if ui.active == id && h do bg = mix(bg, th.fg, 0.15)
	else if h do bg = mix(bg, th.fg, 0.07)
	fill_round(r, bg, 4)
	stroke_round(r, th.accent if primary || selected else th.border, 4)
	col := th.accent_fg if primary else th.fg
	if !enabled do col = th.muted
	tr := r
	if icon != .None {
		// before the text
		ir := cut_left(&tr, fs() * 2)
		draw_icon(icon, ir.x + ir.w * 0.55, ir.y + ir.h / 2, fs(), col)
		tr.w -= fs() * 0.5
	}
	text_in(tr, fit_text(text, tr.w - 8), col, 1)
	return h && ui.released[0] && ui.active == id
}

// Icons drawn as shapes, not font characters: fonts lack many symbols (Segoe UI on Windows
// has no ▶ ⚠ ✓), and raylib draws a missing character as "?".
Icon :: enum {None, Play, Stop, Warn, Check, Cross, Up, Down, Left, Right, Back, Wave, Resistor, Chip}

// Draws an icon centred on (cx, cy), about s pixels tall.
draw_icon :: proc(icon: Icon, cx, cy, s: f32, col: Color) {
	c := rlc(col)
	h := s / 2
	switch icon {
	case .None:
	case .Play: rl.DrawTriangle({cx - h * 0.8, cy - h}, {cx - h * 0.8, cy + h}, {cx + h, cy}, c)
	case .Stop: rl.DrawRectangleRec({cx - h * 0.8, cy - h * 0.8, h * 1.6, h * 1.6}, c)
	case .Up: rl.DrawTriangle({cx, cy - h * 0.6}, {cx - h, cy + h * 0.6}, {cx + h, cy + h * 0.6}, c)
	case .Down: rl.DrawTriangle({cx - h, cy - h * 0.6}, {cx, cy + h * 0.6}, {cx + h, cy - h * 0.6}, c)
	case .Left: rl.DrawTriangle({cx + h * 0.6, cy - h}, {cx - h * 0.6, cy}, {cx + h * 0.6, cy + h}, c)
	case .Right: rl.DrawTriangle({cx - h * 0.6, cy - h}, {cx - h * 0.6, cy + h}, {cx + h * 0.6, cy}, c)
	case .Back:
		// an arrow to the left
		t := max(1.6, s * 0.14)
		rl.DrawLineEx({cx - h, cy}, {cx + h, cy}, t, c)
		rl.DrawSplineLinear(
			raw_data([][2]f32{{cx - h * 0.2, cy - h * 0.8}, {cx - h, cy}, {cx - h * 0.2, cy + h * 0.8}}), 3, t, c,
		)
	case .Warn:
		rl.DrawTriangle({cx, cy - h}, {cx - h * 1.1, cy + h}, {cx + h * 1.1, cy + h}, c)
		bg := rlc(th.bg)
		t := max(1.2, s * 0.12)
		rl.DrawLineEx({cx, cy - h * 0.35}, {cx, cy + h * 0.35}, t, bg)
		rl.DrawCircleV({cx, cy + h * 0.68}, t * 0.6, bg)
	case .Check:
		t := max(1.4, s * 0.14)
		rl.DrawLineEx({cx - h * 0.8, cy}, {cx - h * 0.2, cy + h * 0.6}, t, c)
		rl.DrawLineEx({cx - h * 0.2, cy + h * 0.6}, {cx + h * 0.85, cy - h * 0.6}, t, c)
	case .Cross:
		t := max(1.4, s * 0.14)
		rl.DrawLineEx({cx - h * 0.6, cy - h * 0.6}, {cx + h * 0.6, cy + h * 0.6}, t, c)
		rl.DrawLineEx({cx - h * 0.6, cy + h * 0.6}, {cx + h * 0.6, cy - h * 0.6}, t, c)
	case .Wave:
		// one period of a sine
		t := max(1.4, s * 0.12)
		N :: 16
		pts: [N + 1][2]f32
		for i in 0 ..= N {
			a := f32(i) / N
			pts[i] = {cx - h + 2 * h * a, cy - h * 0.6 * math.sin(a * 2 * math.PI)}
		}
		for i in 0 ..< N do rl.DrawLineEx(pts[i], pts[i + 1], t, c)
	case .Resistor:
		// a resistor's zigzag between its two leads
		t := max(1.4, s * 0.12)
		z := h * 0.6
		p := [8][2]f32{
			{cx - h, cy}, {cx - h * 0.6, cy}, {cx - h * 0.45, cy - z}, {cx - h * 0.15, cy + z}, {cx + h * 0.15, cy - z},
			{cx + h * 0.45, cy + z}, {cx + h * 0.6, cy}, {cx + h, cy},
		}
		for i in 0 ..< 7 do rl.DrawLineEx(p[i], p[i + 1], t, c)
	case .Chip:
		// a package with two pins on each side
		t := max(1.4, s * 0.12)
		rl.DrawRectangleLinesEx({cx - h * 0.55, cy - h * 0.7, h * 1.1, h * 1.4}, t, c)
		for k in 0 ..< 2 {
			y := cy - h * 0.3 + f32(k) * h * 0.6
			rl.DrawLineEx({cx - h, y}, {cx - h * 0.55, y}, t, c)
			rl.DrawLineEx({cx + h * 0.55, y}, {cx + h, y}, t, c)
		}
	}
}

// Cards: rounded panels on the window's colour, a header with a badge (an icon on a tint of
// its colour), a title, a quieter line under it and a rule; as KiPI's start screen and panels.
CARD_RAD :: 6 // UI units
CARD_GAP :: 3 // between cards and at the window's edges, UI units

// A card's panel: filled and bordered.
card_panel :: proc(r: Rect, col: Color = {}) {
	fill_round(r, th.panel if col[3] == 0 else col, CARD_RAD)
	stroke_round(r, th.border, CARD_RAD)
}

// After square content was drawn into a card's lower part (a schematic, a plot): its bottom
// corners rounded again, outside them the window's colour, and the border over it.
card_corners :: proc(r: Rect) {
	q := snap_rect(r)
	rr := min(CARD_RAD * ui_scale, q.w / 2, q.h / 2)
	if rr <= 0.5 || pdf_out != nil do return
	N :: 8
	bg := rlc(th.bg)
	for k in 0 ..< 2 {
		// the bottom-left (arc from π/2 to π), then the bottom-right corner (0 to π/2): the
		// square minus its quarter circle, as triangles from the corner point
		cx := q.x + rr if k == 0 else q.x + q.w - rr
		cy := q.y + q.h - rr
		corner := [2]f32{q.x if k == 0 else q.x + q.w, q.y + q.h}
		a := f32(math.PI / 2) if k == 0 else 0
		for i in 0 ..< N {
			a0 := a + f32(i) / N * math.PI / 2
			a1 := a + f32(i + 1) / N * math.PI / 2
			p0 := [2]f32{cx + rr * math.cos(a0), cy + rr * math.sin(a0)}
			p1 := [2]f32{cx + rr * math.cos(a1), cy + rr * math.sin(a1)}
			// both windings: raylib draws only one of them
			rl.DrawTriangle(corner, p0, p1, bg)
			rl.DrawTriangle(corner, p1, p0, bg)
		}
	}
	stroke_round(r, th.border, CARD_RAD)
}

// A tab's background: the open one a small card (col: its colour, the panel's by default), a
// hovered one shaded.
tab_back :: proc(r: Rect, open, hovered: bool, col: Color = {}) {
	if open {
		fill_round(r, th.panel if col[3] == 0 else col, 6)
		stroke_round(r, th.border, 6)
	} else if hovered do fill_round(r, th.hover, 6)
}

Tab_Hit :: enum u8 {None, Open, Close}

// A tab at x^ in the strip r: its title, a × to close it (closable), a tooltip; x^ moves past
// it. Open: clicked; Close: its × or a middle click. col: the colour of the open tab.
tab_item :: proc(
	id: string, r: Rect, x: ^f32, title: string, sel: bool, tip := "", col: Color = {}, closable := true,
) -> Tab_Hit {
	xs := max(fs() + 4, 18) if closable else 0 // the close box, as big as the text
	w := min(text_w(title) + xs + 26 * ui_scale, 260 * ui_scale)
	tr := Rect{x^, r.y + 3, w, r.h - 3}
	x^ += w + 2
	h := hover(tr)
	tab_back(tr, sel, h, col)
	text_in(
		{tr.x, tr.y, tr.w - xs - 4, tr.h}, fit_text(title, tr.w - xs - 16 * ui_scale), th.fg if sel else th.muted, 0, 0,
		10 * ui_scale,
	)
	if h && len(tip) > 0 do tooltip(id_of(id), tip)
	if closable {
		xr := Rect{tr.x + tr.w - xs - 4, tr.y + (tr.h - xs) / 2, xs, xs}
		if tool_button(tcat(id, ".x"), xr, "×") || (h && ui.pressed[2]) do return .Close
		if h && ui.pressed[0] && !r_contains(xr, ui.mouse) do return .Open
	} else if h && ui.pressed[0] do return .Open
	return .None
}

// The height of a card's header: one row.
card_header_h :: proc() -> f32 {return fs() + 12 * ui_scale}

// A card's header, cut from the top of r: one row of the badge (icon on a tint of col), the
// title and, beside it, the subtitle (quiet); a rule under it. The rest of the row, right of
// the text, is for the card's buttons.
card_header :: proc(r: ^Rect, icon: Icon, col: Color, title, subtitle: string) -> (rest: Rect) {
	hr := cut_top(r, card_header_h())
	line(hr.x + 1, hr.y + hr.h - 0.5, hr.x + hr.w - 1, hr.y + hr.h - 0.5, th.border)
	b := Rect{hr.x + 5 * ui_scale, hr.y + 3 * ui_scale, hr.w - 10 * ui_scale, hr.h - 6 * ui_scale}
	bs := min(b.h, 18 * ui_scale)
	badge := Rect{b.x, b.y + (b.h - bs) / 2, bs, bs}
	fill_round(badge, mix(th.panel, col, 0.22), bs / 4 / ui_scale)
	draw_icon(icon, badge.x + bs / 2, badge.y + bs / 2, bs * 0.6, col)
	cut_left(&b, bs + 6 * ui_scale)
	if len(title) + len(subtitle) == 0 do return b
	// the title, then the subtitle on the same baseline: together at most 45% of the row
	room := max(b.w * 0.45, 80 * ui_scale)
	tw := min(text_w(title), room)
	sw := min(text_w(subtitle, fs(0.85)), room - tw - 8 * ui_scale) if len(subtitle) > 0 else 0
	draw_text(fit_text(title, tw), b.x, b.y + (b.h - fs()) / 2, th.fg)
	if sw > 0 {
		draw_text(
			fit_text(subtitle, sw, fs(0.85)), b.x + tw + 8 * ui_scale, b.y + (b.h - fs()) / 2 + fs() - fs(0.85) - 1,
			th.muted, fs(0.85),
		)
	}
	cut_left(&b, tw + (sw + 8 * ui_scale if sw > 0 else 0) + 10 * ui_scale)
	return b
}

// Menu text: a leading "✓ " is drawn as a check icon (the font may not have ✓).
menu_text :: proc(r: Rect, label: string, col: Color, pad: f32) {
	// as loomer: a dot for the chosen item, a ring for the other choices
	if strings.has_prefix(label, "✓ ") {
		rl.DrawCircleV({r.x + pad + fs(0.4), r.y + r.h / 2}, fs(0.25), rlc(col))
		text_in({r.x + fs(1.1), r.y, r.w - fs(1.1), r.h}, label[len("✓ "):], col, 0, 0, pad)
		return
	}
	if strings.has_prefix(label, "   ") {
		rl.DrawCircleLinesV({r.x + pad + fs(0.4), r.y + r.h / 2}, fs(0.25), rlc(th.muted))
		text_in({r.x + fs(1.1), r.y, r.w - fs(1.1), r.h}, strings.trim_left(label, " "), col, 0, 0, pad)
		return
	}
	text_in(r, label, col, 0, 0, pad)
}

tool_button :: proc(
	id_s: string, r: Rect, text: string, enabled := true, selected := false, tip := "", col: Color = {},
	icon := Icon.None,
) -> bool {
	id := id_of(id_s)
	h := pressable(id, r, enabled, tip)
	// flat until hovered (loomer)
	if selected do fill_round(r, mix(th.bar, th.accent, 0.35), 4)
	if h && ui.active == id && ui.down[0] do fill_round(r, th.pressed, 4)
	else if h do fill_round(r, th.hover, 4)
	c := col if col[3] != 0 else th.fg
	if !enabled do c = th.muted
	if icon != .None {
		// icon, then the text, centred together
		is := fs(0.8)
		gap: f32 = 6 if len(text) > 0 else 0
		tw := text_w(text)
		x := r.x + (r.w - is - gap - tw) / 2
		draw_icon(icon, x + is / 2, r.y + r.h / 2, is, c)
		if len(text) > 0 do draw_text(text, x + is + gap, r.y + (r.h - fs()) / 2, c)
	} else do text_in(r, text, c, 1)
	return h && ui.released[0] && ui.active == id
}

// enabled false: greyed, it does not change.
checkbox :: proc(id_s: string, r: Rect, text: string, v: ^bool, enabled := true) -> bool {
	id := id_of(id_s)
	h := pressable(id, r, enabled)
	bs := fs(1.05)
	b := Rect{r.x + 2, r.y + (r.h - bs) / 2, bs, bs}
	fill_round(b, th.accent if v^ else th.input, 3)
	stroke_round(b, th.accent if v^ || h else th.border, 3)
	if v^ {
		line(b.x + bs * 0.22, b.y + bs * 0.52, b.x + bs * 0.42, b.y + bs * 0.72, th.accent_fg, 2)
		line(b.x + bs * 0.42, b.y + bs * 0.72, b.x + bs * 0.78, b.y + bs * 0.3, th.accent_fg, 2)
	}
	text_in({r.x + bs + 4, r.y, r.w - bs - 4, r.h}, text, th.fg if enabled else th.muted, 0, 0, 4)
	if h && ui.released[0] && ui.active == id {
		v^ = !v^
		return true
	}
	return false
}

// Segmented choice (tabs-like buttons); returns true when changed.
segmented :: proc(id_s: string, r: Rect, names: []string, sel: ^int) -> bool {
	changed := false
	w := r.w / f32(len(names))
	for n, i in names {
		br := Rect{r.x + f32(i) * w, r.y, w - 2, r.h}
		if button(tcat(id_s, ".", n), br, n, true, false, sel^ == i) && sel^ != i {
			sel^ = i
			changed = true
		}
	}
	return changed
}

// Single-line text editing core. Returns committed / cancelled.
@(private = "file")
edit_line :: proc(id: u64, r: Rect, init: string) -> (commit: bool, cancelled: bool) {
	h := hover(r)
	if h {
		ui.hot = id
		ui.cursor = .IBEAM
	}
	if field_take(id, h, init, true) {
		field_start(id, init, true)
		return
	}
	if ui.focus != id do return
	field_menu_pick(id, false)
	edit_keys(false)
	if key_pressed(.ENTER) || key_pressed(.KP_ENTER) || key_pressed(.TAB) {
		if key_pressed(.TAB) do field_tab(id)
		ui.focus = 0
		return true, false
	}
	if key_pressed(.ESCAPE) {
		ui.focus = 0
		return false, true
	}
	// a click elsewhere (not in a menu over it) saves it
	if (ui.pressed[0] || ui.pressed[1]) && !h && !ui.block {
		ui.focus = 0
		return true, false
	}
	if (h && ui.pressed[0]) || (ui.edit_drag && ui.down[0]) {
		// place the cursor at the click; dragging (or Shift+click) selects
		s := string(ui.edit_buf[:])
		x := r.x + 6
		if tw := text_w(s[:ui.edit_cur]); tw > r.w - 14 do x -= tw - (r.w - 14)
		best := text_at(s, ui.mouse.x - x, fs())
		if ui.pressed[0] {
			sel_norm()
			if !ui.shift || ui.edit_anchor < 0 do ui.edit_anchor = ui.edit_cur if ui.shift else best
			ui.edit_drag = true
		}
		ui.edit_cur = best
	}
	if !ui.down[0] do ui.edit_drag = false
	return false, false
}

// The text fields: a click, a right-click or Tab gives one the focus. A field that is focused
// when another is clicked saves its text first: it sees the click outside it (in this frame,
// whether drawn before or after the other), and the other takes the focus on the next frame.
// Returns whether field id starts being edited now. A right-click opens the field's menu; on a
// field not being edited it starts the editing as a click does: its text selected (one line, so
// that Copy copies it and Paste replaces it) or the cursor at the end (a text area: select_all
// false). text: the field's text.
@(private = "file")
field_take :: proc(id: u64, h: bool, text: string, select_all: bool) -> (start: bool) {
	if !ui.modal || ui.in_modal do append(&ui.fields, id)
	if h && ui.pressed[1] {
		ui.field_menu = id
		sel := select_all && len(text) > 0
		if ui.focus == id {
			sel_norm()
			_, _, sel = sel_range()
		}
		// (a field's keys are its own, not the actions')
		menu_open("field.menu", ui.mouse.x, ui.mouse.y, {
			{item = "Cut\tCtrl+X" if sel else "~Cut\tCtrl+X", pick = proc(_: string) {edit_copy(true)}},
			{item = "Copy\tCtrl+C", pick = proc(_: string) {edit_copy(false)}},
			{item = "Paste\tCtrl+V", pick = proc(_: string) {edit_paste(ui.field_lines)}},
			{item = "-"},
			{
				item = "Select all\tCtrl+A",
				pick = proc(_: string) {ui.edit_anchor, ui.edit_cur = 0, len(ui.edit_buf)},
			},
		})
	}
	if ui.focus_next == id do return true
	if h && (ui.pressed[0] || ui.pressed[1]) && ui.focus != id {
		if ui.focus == 0 do return true
		ui.focus_next = id
	}
	return false
}

@(private = "file")
field_start :: proc(id: u64, init: string, select_all: bool) {
	ui.focus = id
	ui.focus_next = 0
	clear(&ui.edit_buf)
	append(&ui.edit_buf, ..transmute([]u8)unix_lines(init))
	ui.edit_cur = len(ui.edit_buf)
	ui.edit_sel_all = select_all
	ui.edit_anchor = -1
	ui.edit_drag = false
	// A key that opened this field (".", a shortcut) is not typed into it.
	clear(&ui.chars)
}

// What was picked in the focused field's right-click menu.
@(private = "file")
field_menu_pick :: proc(id: u64, multiline: bool) {
	if ui.field_menu != id do return
	sel_norm()
	ui.field_lines = multiline
	if menu_run("field.menu") do ui.field_menu = 0
}

// Tab: the focus to the next field (Shift+Tab: the one before), in the order the fields were
// drawn in the last frame (a dialog's only, while one is open).
@(private = "file")
field_tab :: proc(id: u64) {
	n := len(ui.fields_prev)
	for f, i in ui.fields_prev do if f == id {
		k := (i + (n - 1 if ui.shift else 1)) % n
		if ui.fields_prev[k] != id do ui.focus_next = ui.fields_prev[k]
		return
	}
}

// Copies the selection, or the whole text when nothing is selected; cut: and removes the
// selection.
edit_copy :: proc(cut: bool) {
	a, b, ok := sel_range()
	if !ok do a, b = 0, len(ui.edit_buf)
	rl.SetClipboardText(cstr(string(ui.edit_buf[a:b])))
	if cut && ok do sel_delete()
}

// Pastes the clipboard over the selection (one line in a one-line field).
edit_paste :: proc(multiline: bool) {
	clip := string(rl.GetClipboardText())
	clip = unix_lines(clip) if multiline else one_line(clip)
	sel_delete()
	inject_at(&ui.edit_buf, ui.edit_cur, ..transmute([]u8)clip)
	ui.edit_cur += len(clip)
}

// Turns "select all" into a selection range.
sel_norm :: proc() {
	if ui.edit_sel_all {
		ui.edit_anchor = 0
		ui.edit_cur = len(ui.edit_buf)
		ui.edit_sel_all = false
	}
	ui.edit_anchor = min(ui.edit_anchor, len(ui.edit_buf))
}

// The selected byte range of the focused field.
sel_range :: proc() -> (a, b: int, ok: bool) {
	if ui.edit_anchor < 0 || ui.edit_anchor == ui.edit_cur do return ui.edit_cur, ui.edit_cur, false
	return min(ui.edit_anchor, ui.edit_cur), max(ui.edit_anchor, ui.edit_cur), true
}

// Deletes the selection; false when there was none.
sel_delete :: proc() -> bool {
	a, b, ok := sel_range()
	ui.edit_anchor = -1
	if !ok do return false
	remove_range(&ui.edit_buf, a, b)
	ui.edit_cur = a
	return true
}

// Shift+movement extends the selection, plain movement ends it.
@(private = "file")
sel_move_begin :: proc() {
	if ui.shift {
		if ui.edit_anchor < 0 do ui.edit_anchor = ui.edit_cur
	} else do ui.edit_anchor = -1
}

// Typing, deleting, moving and clipboard keys for the focused field. enter_newline = false: in
// a multi-line field Shift+Enter starts a line, and Enter is left to end the editing.
edit_keys :: proc(multiline: bool, enter_newline := true) {
	sel_norm()
	if len(ui.chars) > 0 {
		sel_delete()
		for c in ui.chars {
			b, n := utf8.encode_rune(c)
			inject_at(&ui.edit_buf, ui.edit_cur, ..b[:n])
			ui.edit_cur += n
		}
	}
	if key(.BACKSPACE) {
		if !sel_delete() && ui.edit_cur > 0 {
			_, n := utf8.decode_last_rune(ui.edit_buf[:ui.edit_cur])
			remove_range(&ui.edit_buf, ui.edit_cur - n, ui.edit_cur)
			ui.edit_cur -= n
		}
	}
	if key(.DELETE) {
		if !sel_delete() && ui.edit_cur < len(ui.edit_buf) {
			_, n := utf8.decode_rune(ui.edit_buf[ui.edit_cur:])
			remove_range(&ui.edit_buf, ui.edit_cur, ui.edit_cur + n)
		}
	}
	if key(.LEFT) {
		a, _, had := sel_range()
		sel_move_begin()
		if had && !ui.shift do ui.edit_cur = a
		else if ui.edit_cur > 0 {_, n := utf8.decode_last_rune(ui.edit_buf[:ui.edit_cur]); ui.edit_cur -= n}
	}
	if key(.RIGHT) {
		_, b, had := sel_range()
		sel_move_begin()
		if had && !ui.shift do ui.edit_cur = b
		else if ui.edit_cur < len(ui.edit_buf) {_, n := utf8.decode_rune(ui.edit_buf[ui.edit_cur:]); ui.edit_cur += n}
	}
	s := string(ui.edit_buf[:])
	if key(.HOME) {
		sel_move_begin()
		if multiline {
			for ui.edit_cur > 0 && s[ui.edit_cur - 1] != '\n' do ui.edit_cur -= 1
		} else do ui.edit_cur = 0
	}
	if key(.END) {
		sel_move_begin()
		if multiline {
			for ui.edit_cur < len(s) && s[ui.edit_cur] != '\n' do ui.edit_cur += 1
		} else do ui.edit_cur = len(ui.edit_buf)
	}
	if multiline && (key(.UP) || key(.DOWN)) {
		sel_move_begin()
		ls := ui.edit_cur
		for ls > 0 && s[ls - 1] != '\n' do ls -= 1
		// the column in characters: a line of others may have wider ones
		col := utf8.rune_count_in_string(s[ls:ui.edit_cur])
		at_col :: proc(l: string, col: int) -> int {
			n := col
			for _, i in l {
				if n == 0 do return i
				n -= 1
			}
			return len(l)
		}
		if key(.UP) && ls > 0 {
			ps := ls - 1
			for ps > 0 && s[ps - 1] != '\n' do ps -= 1
			ui.edit_cur = ps + at_col(s[ps:ls - 1], col)
		} else if key(.DOWN) {
			ne := ui.edit_cur
			for ne < len(s) && s[ne] != '\n' do ne += 1
			if ne < len(s) {
				ns := ne + 1
				nend := ns
				for nend < len(s) && s[nend] != '\n' do nend += 1
				ui.edit_cur = ns + at_col(s[ns:nend], col)
			}
		}
	}
	if ui.ctrl && key_pressed(.A) {
		ui.edit_anchor = 0
		ui.edit_cur = len(ui.edit_buf)
	}
	if ui.ctrl && (key_pressed(.C) || key_pressed(.X)) do edit_copy(key_pressed(.X))
	if ui.ctrl && key_pressed(.V) do edit_paste(multiline)
	if multiline && (key_pressed(.ENTER) || key_pressed(.KP_ENTER)) && !ui.ctrl && (enter_newline || ui.shift) {
		sel_delete()
		inject_at(&ui.edit_buf, ui.edit_cur, '\n')
		ui.edit_cur += 1
	}
	ui.edit_cur = clamp(ui.edit_cur, 0, len(ui.edit_buf))
}

@(private = "file")
draw_field :: proc(id: u64, r: Rect, shown: string, col: Color, placeholder := "") {
	focused := ui.focus == id
	fill_round(r, th.input, 3)
	stroke_round(r, th.accent if focused else (th.muted if ui.hot == id else th.border), 3, 1.5 if focused else 1)
	push_clip(r_inset(r, 1))
	if focused {
		s := string(ui.edit_buf[:])
		tw := text_w(s[:ui.edit_cur])
		x := r.x + 6
		if tw > r.w - 14 do x -= tw - (r.w - 14)
		sel_norm()
		if a, b, ok := sel_range(); ok do fill({x + text_w(s[:a]) - 1, r.y + 3, text_w(s[a:b]) + 2, r.h - 6}, th.sel)
		draw_text(s, x, r.y + (r.h - fs()) / 2, th.fg)
		ui.edit_caret = {x + tw, r.y, 0, r.h}
		if math.mod(ui.time, 1.0) < 0.6 do fill({x + tw, r.y + 4, 1.5, r.h - 8}, th.fg)
		idle_redraw_blink(ui.time)
	} else if len(shown) == 0 && len(placeholder) > 0 {
		text_in(r, fit_text(placeholder, r.w - 10), th.muted, 0)
	} else {
		text_in(r, fit_text(shown, r.w - 10), col, 0)
	}
	pop_clip()
}

// Text field editing a heap string. Returns true when the text was committed and changed.
text_field :: proc(id_s: string, r: Rect, s: ^string, placeholder := "") -> bool {
	id := id_of(id_s)
	commit, _ := edit_line(id, r, s^)
	draw_field(id, r, s^, th.fg, placeholder)
	if commit {
		ns := string(ui.edit_buf[:])
		if ns != s^ {
			set_str(s, ns)
			return true
		}
	}
	return false
}

// Live text field: the string follows every key press (search boxes). Returns true on change.
live_field :: proc(id_s: string, r: Rect, s: ^string, placeholder := "") -> bool {
	id := id_of(id_s)
	before := s^
	_, cancelled := edit_line(id, r, s^)
	if ui.focus == id && string(ui.edit_buf[:]) != s^ do set_str(s, string(ui.edit_buf[:]))
	if cancelled do set_str(s, "")
	draw_field(id, r, s^, th.fg, placeholder)
	return s^ != before
}

focus_field :: proc(id_s: string) {ui.focus_next = id_of(id_s)}

// A field that edits init and reports how the editing ended: committed (Enter, Tab, a click
// elsewhere) with the text, or cancelled (Esc). For editors that live only while focused.
edit_field :: proc(id_s: string, r: Rect, init: string) -> (commit: bool, cancelled: bool, text: string) {
	id := id_of(id_s)
	commit, cancelled = edit_line(id, r, init)
	draw_field(id, r, init, th.fg)
	return commit, cancelled, string(ui.edit_buf[:])
}

field_focused :: proc(id_s: string) -> bool {return ui.focus == id_of(id_s)}

// Multi-line text editor (directives). Ctrl+Enter or clicking OK commits outside.
text_area :: proc(id_s: string, r: Rect, s: ^string, mono_font := true) {
	id := id_of(id_s)
	h := hover(r)
	if h {
		ui.hot = id
		ui.cursor = .IBEAM
	}
	if field_take(id, h, s^, false) do field_start(id, s^, false)
	focused := ui.focus == id
	if focused {
		field_menu_pick(id, true)
		edit_keys(true)
		if string(ui.edit_buf[:]) != s^ do set_str(s, string(ui.edit_buf[:]))
		// Tab: on to the next field (the text is kept as typed)
		if key_pressed(.TAB) {
			field_tab(id)
			ui.focus = 0
			focused = false
		}
	}
	fill_round(r, th.input, 3)
	stroke_round(r, th.accent if focused else th.border, 3, 1.5 if focused else 1)
	sz := fs()
	lh := sz + 4
	txt := s^
	sc := ui.scroll[id]
	if focused {
		cy := f32(caret_line(txt)) * lh
		if cy - sc > r.h - lh - 8 do sc = cy - r.h + lh + 8
		if cy < sc do sc = cy
	}
	if h && ui.wheel != 0 {
		text_h := f32(strings.count(txt, "\n") + 1) * lh + 12
		sc = clampf32(sc - ui.wheel * lh * 3, 0, max(0, text_h - r.h))
	}
	ui.scroll[id] = sc
	push_clip(r_inset(r, 2))
	lines_body(r, txt, focused, h, sz, lh, {8, 6}, mono_font, sc)
	pop_clip()
}

// A multi-line text edited where it is shown (a directive on the schematic): Enter or a click
// elsewhere ends it with the text, Shift+Enter starts a line, Esc cancels. sz, lh: the text's
// size and line height; pad: from r to the first line.
edit_lines :: proc(
	id_s: string, r: Rect, init: string, sz, lh: f32, pad: [2]f32, mono_font := true,
) -> (commit: bool, cancelled: bool, text: string) {
	id := id_of(id_s)
	h := hover(r)
	if h {
		ui.hot = id
		ui.cursor = .IBEAM
	}
	if field_take(id, h, init, false) do field_start(id, init, false)
	focused := ui.focus == id
	if focused {
		field_menu_pick(id, true)
		edit_keys(true, enter_newline = false)
		switch {
		case (key_pressed(.ENTER) || key_pressed(.KP_ENTER)) && !ui.shift && !ui.ctrl: commit = true
		case key_pressed(.ESCAPE): cancelled = true
		case (ui.pressed[0] || ui.pressed[1]) && !h && !ui.block: commit = true // a click elsewhere
		}
		if commit || cancelled do ui.focus = 0
	}
	text = string(ui.edit_buf[:]) if focused else init
	fill_round(r, th.input, 3)
	stroke_round(r, th.accent, 3, 1.5)
	push_clip(r_inset(r, 1))
	lines_body(r, text, focused && ui.focus == id, h, sz, lh, pad, mono_font, 0)
	pop_clip()
	return
}

// The line the cursor of the focused field is on.
@(private = "file")
caret_line :: proc(txt: string) -> int {
	n := 0
	for i in 0 ..< min(ui.edit_cur, len(txt)) do if txt[i] == '\n' do n += 1
	return n
}

// The lines of a multi-line field: the text, its selection and cursor, and a click or drag
// moving the cursor. h: the mouse is over r; sc: scrolled by so much.
@(private = "file")
lines_body :: proc(r: Rect, txt: string, focused, h: bool, sz, lh: f32, pad: [2]f32, mono_font: bool, sc: f32) {
	lines := split_lines(txt)
	wf := mono_w if mono_font else text_w
	x0 := r.x + pad.x
	// cursor line / column
	cl, cc := 0, 0
	if focused {
		for i in 0 ..< min(ui.edit_cur, len(txt)) {
			if txt[i] == '\n' {cl += 1; cc = 0} else do cc += 1
		}
	}
	sa, sb, has_sel := sel_range()
	loff := 0
	for l, i in lines {
		y := r.y + pad.y + f32(i) * lh - sc
		if y > r.y + r.h do break
		if focused && has_sel && sa <= loff + len(l) && sb >= loff {
			// the selected part of this line
			a := clamp(sa - loff, 0, len(l))
			b := clamp(sb - loff, 0, len(l))
			xa := x0 + wf(l[:a], sz)
			xb := x0 + wf(l[:b], sz) + (sz * 0.4 if sb > loff + len(l) else 0)
			fill({xa, y - 1, xb - xa, lh}, th.sel)
		}
		loff += len(l) + 1
		if mono_font do draw_mono(l, x0, y, th.fg, sz)
		else do draw_text(l, x0, y, th.fg, sz)
		if focused && i == cl {
			idle_redraw_blink(ui.time)
			x := x0 + wf(l[:min(cc, len(l))], sz)
			ui.edit_caret = {x, y - 1, 0, lh}
			if math.mod(ui.time, 1.0) < 0.6 do fill({x, y, 1.5, sz + 2}, th.fg)
		}
	}
	if !ui.down[0] do ui.edit_drag = false
	if focused && ((h && ui.pressed[0]) || (ui.edit_drag && ui.down[0])) {
		// click: move the cursor
		row := int((ui.mouse.y - r.y - pad.y + sc) / lh)
		row = clamp(row, 0, len(lines) - 1)
		off := 0
		for k in 0 ..< row do off += len(lines[k]) + 1
		best := text_at(lines[row], ui.mouse.x - x0, sz, mono_font)
		if ui.pressed[0] {
			sel_norm()
			if !ui.shift || ui.edit_anchor < 0 do ui.edit_anchor = ui.edit_cur if ui.shift else off + best
			ui.edit_drag = true
		}
		ui.edit_cur = off + best
	}
}

combo :: proc(id_s: string, r: Rect, items: []string, sel: ^int, enabled := true) -> bool {
	id := id_of(id_s)
	h := enabled && hover(r)
	if h {
		ui.hot = id
		ui.cursor = .POINTING_HAND
	}
	// as loomer: rounded, the accent border while its list is open
	fill_round(r, mix(th.input, th.fg, 0.05) if h else th.input, 4)
	stroke_round(r, th.accent if ui.popup_id == id else th.border, 4)
	cur := items[sel^] if sel^ >= 0 && sel^ < len(items) else ""
	text_in({r.x, r.y, r.w - 18, r.h}, fit_text(cur, r.w - 26), th.fg if enabled else th.muted)
	ax, ay, k := r.x + r.w - 12 * ui_scale, r.y + r.h / 2, 3.5 * ui_scale
	rl.DrawTriangle({ax - k, ay - k * 0.5}, {ax, ay + k * 0.7}, {ax + k, ay - k * 0.5}, rlc(th.muted))
	if h && ui.pressed[0] && ui.popup_id != id {
		ph := min(menu_height(items), 420)
		y := r.y + r.h + 2
		if y + ph > screen_h() do y = max(0, r.y - ph - 2)
		w := r.w
		for it in items do w = max(w, text_w(it) + 24)
		popup_open(id, {r.x, y, w, ph}, items, sel^)
	}
	if ui.popup_result_id == id {
		ui.popup_result_id = 0
		if ui.popup_result >= 0 && ui.popup_result < len(items) && ui.popup_result != sel^ {
			sel^ = ui.popup_result
			return true
		}
	}
	return false
}

popup_open :: proc(id: u64, r: Rect, items: []string, sel := -1) {
	ui.popup_id = id
	for it in ui.popup_items do delete(it)
	clear(&ui.popup_items)
	for it in items do append(&ui.popup_items, strings.clone(it))
	ui.popup_rect = r
	ui.popup_sel = sel
	ui.popup_open_frame = true
	// scrolled to show the current item when the list is longer than the popup
	ih := fs() + 10
	total := menu_height(items)
	ui.scroll[id] = clampf32(f32(max(sel, 0)) * ih - (r.h - ih) / 2, 0, max(0, total - r.h)) if sel >= 0 else 0
	ui.sub_open = -1
	ui.sub_result = -1
}

// A menu's height with all its items.
@(private = "file")
menu_height :: proc(items: []string) -> f32 {
	h: f32 = 6
	for it in items do h += 8 if it == "-" else fs() + 10
	return h
}

// Menu items: "Label\tShortcut", "-" separator, "~Label" disabled, "✓ Label" checked.
menu_size :: proc(items: []string) -> (w, h: f32) {
	w = 180 * ui_scale
	for it in items {
		label, short := menu_split(it)
		w = max(w, text_w(label) + text_w(short) + 60)
	}
	return w, menu_height(items)
}

menu_split :: proc(it: string) -> (label, short: string) {
	t := strings.index_byte(it, '\t')
	if t < 0 do return it, ""
	return it[:t], it[t + 1:]
}

open_menu :: proc(id_s: string, x, y: f32, items: []string) {
	w, h := menu_size(items)
	sw, sh := screen_w(), screen_h()
	xx := min(x, sw - w - 2)
	yy := y
	if yy + h > sh do yy = max(0, sh - h)
	popup_open(id_of(id_s), {xx, yy, w, min(h, sh)}, items)
}

menu_result :: proc(id_s: string) -> int {
	id := id_of(id_s)
	if ui.popup_result_id == id {
		ui.popup_result_id = 0
		return ui.popup_result
	}
	return -1
}

// Draws the open popup (menus, combo lists) and handles its input. Call last.
draw_popup :: proc() {
	if ui.popup_id == 0 do return
	r := ui.popup_rect
	ih := fs() + 10
	fill_round({r.x + 3, r.y + 3, r.w, r.h}, th.shadow, 6)
	fill_round(r, th.popup, 6)
	stroke_round(r, th.border, 6)
	sc := ui.scroll[ui.popup_id]
	total := menu_height(ui.popup_items[:])
	if r_contains(r, ui.mouse) && ui.wheel != 0 do sc = clampf32(sc - ui.wheel * ih * 3, 0, max(0, total - r.h))
	// a scrollbar when the list is longer than the popup: shows there is more; drag it or use the wheel
	has_bar := total > r.h + 1
	track := Rect{r.x + r.w - 10, r.y + 2, 10, r.h - 4}
	on_bar := false // the items ignore the mouse while on the bar
	thumb: Rect
	if has_bar do on_bar, thumb = scrollbar(ui.popup_id, track, r.h, total, &sc, r_contains(track, ui.mouse))
	ui.scroll[ui.popup_id] = sc
	in_sub := ui.sub_open >= 0 && r_contains(ui.sub_rect, ui.mouse)
	push_clip(r)
	y := r.y + 3 - sc
	for it, i in ui.popup_items {
		if it == "-" {
			line(r.x + 8, y + 4, r.x + r.w - 8, y + 4, th.border)
			y += 8
			continue
		}
		ir := Rect{r.x + 4 * ui_scale, y, r.w - 8 * ui_scale, ih}
		y += ih
		label, short := menu_split(it)
		disabled := strings.has_prefix(label, "~")
		if disabled do label = label[1:]
		// only the visible part of the list: items scrolled out of it are clipped, not clickable
		hv := r_contains(ir, ui.mouse) && r_contains(r, ui.mouse) && !disabled && !in_sub && !on_bar
		sub := menu_sub_of(i)
		is_sub := sub != nil
		if is_sub && hv && ui.sub_open != i {
			// open the submenu beside the item (on the left when there is no room on the right)
			w, h := menu_size(menu_texts(sub))
			sx := r.x + r.w - 2
			if sx + w > screen_w() do sx = max(0, r.x - w + 2)
			sy := min(ir.y - 3, screen_h() - h)
			ui.sub_rect = {sx, max(0, sy), w, min(h, screen_h())}
			ui.sub_open = i
		} else if hv && !is_sub do ui.sub_open = -1
		open_here := is_sub && ui.sub_open == i
		// a soft rounded highlight (loomer): the selection colour, not the accent
		if hv || open_here do fill_round(ir, th.sel, 4)
		else if i == ui.popup_sel do fill_round(ir, th.hover, 4)
		col := sel_fg() if hv || open_here else (th.muted if disabled else th.fg)
		menu_text(ir, label, col, 10)
		if is_sub {
			// a small right-pointing triangle
			c := rlc(sel_fg() if hv || open_here else th.muted)
			ax := ir.x + ir.w - 12
			ay := ir.y + ir.h / 2
			k := fs(0.28)
			rl.DrawTriangle({ax - k, ay - k * 1.2}, {ax - k, ay + k * 1.2}, {ax + k, ay}, c)
		} else if len(short) > 0 do text_in(ir, short, sel_fg() if hv || open_here else th.muted, 2, fs(0.9), 10)
		if hv && !is_sub && ui.released[0] && !ui.popup_open_frame {
			ui.popup_result = i
			ui.popup_result_id = ui.popup_id
			ui.popup_id = 0
		}
	}
	pop_clip()
	if has_bar do scrollbar_draw(track, thumb, on_bar)
	if ui.sub_open >= 0 && ui.popup_id != 0 {
		// the open submenu
		sr := ui.sub_rect
		fill_round({sr.x + 3, sr.y + 3, sr.w, sr.h}, th.shadow, 6)
		fill_round(sr, th.popup, 6)
		stroke_round(sr, th.border, 6)
		push_clip(sr)
		sy := sr.y + 3
		for e, j in menu_sub_of(ui.sub_open) {
			it := e.item
			if it == "-" {
				line(sr.x + 8, sy + 4, sr.x + sr.w - 8, sy + 4, th.border)
				sy += 8
				continue
			}
			ir := Rect{sr.x + 4 * ui_scale, sy, sr.w - 8 * ui_scale, ih}
			sy += ih
			label, short := menu_split(it)
			disabled := strings.has_prefix(label, "~")
			if disabled do label = label[1:]
			hv := r_contains(ir, ui.mouse) && !disabled
			if hv do fill_round(ir, th.sel, 4)
			menu_text(ir, label, sel_fg() if hv else (th.muted if disabled else th.fg), 10)
			if len(short) > 0 do text_in(ir, short, sel_fg() if hv else th.muted, 2, fs(0.9), 10)
			if hv && ui.released[0] && !ui.popup_open_frame {
				ui.popup_result = ui.sub_open
				ui.sub_result = j
				ui.popup_result_id = ui.popup_id
				ui.popup_id = 0
			}
		}
		pop_clip()
		if in_sub do r = sr // a click in the submenu is not a click outside
	}
	if !ui.popup_open_frame && (ui.pressed[0] || ui.pressed[1]) && !r_contains(r, ui.mouse) {
		ui.popup_id = 0
		ui.popup_result_id = 0
		ui.pressed[0] = false
		ui.pressed[1] = false
	}
	if key_pressed(.ESCAPE) do ui.popup_id = 0
}

draw_tooltip :: proc() {
	if len(ui.tip) == 0 || ui.time - ui.tip_since < S.tooltip_delay {
		if len(ui.tip) == 0 do ui.tip_id = 0
		else do idle_redraw_at(ui.tip_since + S.tooltip_delay)
		ui.tip = ""
		return
	}
	lines := split_lines(ui.tip)
	sz := fs(0.9)
	w: f32 = 0
	for l in lines do w = max(w, text_w(l, sz))
	w += 16
	h := f32(len(lines)) * (sz + 4) + 10
	x := min(ui.mouse.x + 14, screen_w() - w - 4)
	y := ui.mouse.y + 20
	if y + h > screen_h() do y = ui.mouse.y - h - 6
	r := Rect{x, y, w, h}
	// as loomer: a small rounded popup with a border and a shadow
	fill_round({r.x + 2, r.y + 2, r.w, r.h}, th.shadow, 4)
	fill_round(r, th.popup, 4)
	stroke_round(r, th.border, 4)
	for l, i in lines do draw_text(l, x + 8, y + 5 + f32(i) * (sz + 4), th.fg, sz)
	ui.tip = ""
}

scroll_begin :: proc(id_s: string, r: Rect) -> f32 {
	push_clip(r)
	return ui.scroll[id_of(id_s)]
}

scroll_end :: proc(id_s: string, r: Rect, content_h: f32) {
	pop_clip()
	id := id_of(id_s)
	sc := ui.scroll[id]
	if hover(r) && ui.wheel != 0 && !ui.ctrl do sc -= ui.wheel * 50
	sc = clampf32(sc, 0, max(0, content_h - r.h))
	ui.scroll[id] = sc
	if content_h > r.h {
		track := Rect{r.x + r.w - 10, r.y, 10, r.h}
		over := hover(track)
		hot, thumb := scrollbar(id, track, r.h, content_h, &sc, over)
		if over do ui.pressed[0] = false
		ui.scroll[id] = sc
		scrollbar_draw(track, thumb, hot)
	}
}

// A scrollbar's thumb dragged, or its track clicked above or below the thumb to page. view: the
// height shown of content (more than view); over: the mouse is on the track. hot: it is in use.
@(private = "file")
scrollbar :: proc(id: u64, track: Rect, view, content: f32, sc: ^f32, over: bool) -> (hot: bool, thumb: Rect) {
	bh := min(max(track.h * view / content, 24), track.h)
	span := track.h - bh
	by := track.y + span * sc^ / (content - view)
	if over && ui.pressed[0] {
		if ui.mouse.y >= by && ui.mouse.y <= by + bh do ui.sb_drag, ui.sb_grab = id, ui.mouse.y - by
		else do sc^ = clampf32(sc^ + (view if ui.mouse.y > by else -view), 0, content - view)
	}
	if ui.sb_drag == id {
		if !ui.down[0] do ui.sb_drag = 0
		else if span > 0 {
			sc^ = clampf32((ui.mouse.y - ui.sb_grab - track.y) / span * (content - view), 0, content - view)
		}
	}
	return over || ui.sb_drag == id, {track.x + 2, track.y + span * sc^ / (content - view), 6, bh}
}

@(private = "file")
scrollbar_draw :: proc(track, thumb: Rect, hot: bool) {
	if hot do fill_round(track, alpha(th.muted, 40), 3)
	fill_round(thumb, alpha(th.muted, 205 if hot else 145), 3)
}

// The widths of a table's columns: each its widest text, head or cell, and gap.
column_widths :: proc(heads: []string, rows: [][]string, size, gap: f32) -> []f32 {
	n := len(heads)
	for r in rows do n = max(n, len(r))
	cw := make([]f32, n, context.temp_allocator)
	for h, c in heads do cw[c] = text_w(h, size)
	for r in rows do for s, c in r do cw[c] = max(cw[c], text_w(s, size))
	for &c in cw do c += gap
	return cw
}

// Wrapped text; returns the height used. clip: only the lines that fit in r, the last ending in "…".
draw_wrapped :: proc(s: string, r: Rect, col: Color, size: f32 = 0, clip := false) -> f32 {
	sz := size if size > 0 else fs()
	y := r.y
	lines := wrap_text(s, r.w, sz)
	n := min(len(lines), max(1, int((r.h + 4) / (sz + 4)))) if clip else len(lines)
	for ln, i in lines[:n] {
		cut := i == n - 1 && n < len(lines)
		draw_text(fit_text(tcat(ln, " ", lines[n]), r.w, sz) if cut else ln, r.x, y, col, sz)
		y += sz + 4
	}
	return y - r.y
}

// The lines of s at most w wide: broken between words, a word too long for a line where it
// fills it. mono: in the mono font, broken anywhere, the spaces kept (a netlist's indents).
wrap_text :: proc(s: string, w, size: f32, mono := false) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	// the longest start of s that fits (one character at least)
	cut :: proc(s: string, w, size: f32, mono: bool) -> int {
		n := 0
		for _, i in s {
			if i > 0 && font_w(s[:i], size, mono) > w do break
			n = i
		}
		if font_w(s, size, mono) <= w do n = len(s)
		if n == 0 do for _, i in s do if i > 0 {n = i; break}
		return n if n > 0 else len(s)
	}
	for para in split_lines(s) {
		if mono {
			rest := para
			if len(rest) == 0 do append(&out, "")
			for len(rest) > 0 {
				n := cut(rest, w, size, true)
				append(&out, rest[:n])
				rest = rest[n:]
			}
			continue
		}
		ln := ""
		for word in strings.fields(para, context.temp_allocator) {
			t := word if len(ln) == 0 else tcat(ln, " ", word)
			if text_w(t, size) <= w || len(t) == 0 {
				ln = t
				continue
			}
			if len(ln) > 0 do append(&out, ln)
			ln = word
			for text_w(ln, size) > w {
				n := cut(ln, w, size, false)
				if n >= len(ln) do break
				append(&out, ln[:n])
				ln = ln[n:]
			}
		}
		append(&out, ln)
	}
	return out[:]
}
