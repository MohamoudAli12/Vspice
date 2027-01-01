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
import "core:strings"

// The waveform tabs of a schematic: views of the same run, each with its own panes, traces,
// zoom, cursors and analysis (tab 1 the transient, tab 2 the AC …). The shown tab's view is
// Doc.wave, where everything that draws or adds traces (the probe, + Trace) finds it; the
// others wait in Doc.wave_tabs, swapped in when shown. No Doc.wave_tabs (the usual case): one
// tab, "Plot 1".
//
// Saved with the schematic: one tab as wave_save_setup writes it; more as
// {:tabs [{:plot "tran" :panes [...] :name "Plot 1"} {...}] :tab 1}.

Wave_Tab :: struct {
	name: string,
	view: Wave_View, // (the shown tab's: empty, it is in Doc.wave)
}

wave_tab_count :: proc(d: ^Doc) -> int {return max(1, len(d.wave_tabs))}

@(private = "file")
tab_name :: proc(d: ^Doc, i: int) -> string {
	if i < len(d.wave_tabs) && len(d.wave_tabs[i].name) > 0 do return d.wave_tabs[i].name
	return fmt.tprintf("Plot %d", i + 1)
}

// The tabs made real: the one there was when there were none.
wave_tabs_ensure :: proc(d: ^Doc) {
	if len(d.wave_tabs) > 0 do return
	append(&d.wave_tabs, Wave_Tab{name = strings.clone("Plot 1")})
	d.wave_tab = 0
}

@(private = "file")
tab_free :: proc(t: ^Wave_Tab) {
	delete(t.name)
	wave_free(&t.view)
	t^ = {}
}

wave_tabs_free :: proc(d: ^Doc) {
	for &t in d.wave_tabs do tab_free(&t)
	delete(d.wave_tabs)
	d.wave_tabs = nil
	d.wave_tab = 0
}

// A view for a tab of d: the run's analysis of the kind it names (or the shown one's), to be
// read when drawn.
@(private = "file")
view_init :: proc(d: ^Doc, w: ^Wave_View, kind: string) {
	if len(w.panes) == 0 do wave_init(w)
	set_str(&w.plot_kind, kind if len(kind) > 0 else d.wave.plot_kind)
	w.plot_idx = wave_plot_of_kind(w, &d.run)
	w.auto_x = true
	w.dirty = true
}

// Tab i shown: its view into Doc.wave, the one shown before back into its tab.
wave_tab_show :: proc(d: ^Doc, i: int) {
	if i == d.wave_tab || i < 0 || i >= len(d.wave_tabs) do return
	d.wave, d.wave_tabs[d.wave_tab].view = d.wave_tabs[d.wave_tab].view, d.wave
	d.wave_tab = i
	d.wave, d.wave_tabs[i].view = d.wave_tabs[i].view, d.wave
	d.wave.dirty = true // (the run may have changed while it was hidden)
}

// A new, empty tab, shown: new probes plot into it.
wave_tab_new :: proc(d: ^Doc) {
	wave_tabs_ensure(d)
	n := len(d.wave_tabs)
	// the next "Plot N" no tab has
	name := ""
	for k := n + 1; ; k += 1 {
		name = fmt.tprintf("Plot %d", k)
		taken := false
		for t in d.wave_tabs do if t.name == name do taken = true
		if !taken do break
	}
	t := Wave_Tab{name = strings.clone(name)}
	view_init(d, &t.view, "")
	append(&d.wave_tabs, t)
	wave_tab_show(d, n)
	status(tcat(name, ": probe the schematic to plot into it"))
}

// Tab i closed. The last one, as the last schematic: an empty Plot 1 in its place (of a docked
// results file: the file closed).
wave_tab_close :: proc(d: ^Doc, i: int) {
	if i < 0 || i >= wave_tab_count(d) do return
	if wave_tab_count(d) == 1 {
		if d.results_of != 0 {
			wave_file_close(d)
			return
		}
		wave_tabs_free(d)
		wave_clear(&d.wave)
		return
	}
	if i == d.wave_tab do wave_tab_show(d, i + 1 if i + 1 < len(d.wave_tabs) else i - 1)
	tab_free(&d.wave_tabs[i])
	ordered_remove(&d.wave_tabs, i)
	if d.wave_tab > i do d.wave_tab -= 1
}

// Close tab i of d, asked first when it has traces.
wave_request_close_tab :: proc(d: ^Doc, i: int) {
	@(static) id, tab: int
	if i < 0 || i >= wave_tab_count(d) do return
	n := wave_trace_count(&d.wave if i == d.wave_tab else &d.wave_tabs[i].view)
	if n == 0 {
		wave_tab_close(d, i)
		return
	}
	id, tab = d.id, i
	confirm(
		"Close waveform", fmt.tprintf("Close %s and its %d trace%s?", tab_name(d, i), n, "" if n == 1 else "s"),
		"Close", proc() {if d := waves_doc_by_id(id); d != nil do wave_tab_close(d, tab)},
	)
}

// A run's results to every tab (the .plot directives' traces: the shown one).
wave_tabs_new_run :: proc(d: ^Doc, shown := false) {
	sim := doc_sim(d)
	wave_new_run(&d.wave, &d.run, &d.sch, sim, shown)
	for &t, i in d.wave_tabs do if i != d.wave_tab do wave_new_run(&t.view, &d.run, &d.sch, sim, shown, false)
}

// The waveform setup of d, every tab, as saved with the schematic; handover: as the schematic's
// window and the waveforms' own send it to each other (wave_handover.odin).
doc_waves_save :: proc(d: ^Doc, handover := false) -> string {
	// (one tab left of several has its name still: "Plot 2")
	if len(d.wave_tabs) < (1 if handover else 2) do return wave_save_setup(&d.wave, handover = handover)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "{:tabs [")
	for &t, i in d.wave_tabs {
		if i > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, wave_save_setup(&d.wave if i == d.wave_tab else &t.view, tab_name(d, i), handover))
	}
	fmt.sbprintf(&b, "] :tab %d}}", d.wave_tab)
	return strings.to_string(b)
}

// And back: the tabs of a setup (a setup of one tab, as before tabs: one).
doc_waves_load :: proc(d: ^Doc, text: string) {
	v, err := edn_parse(text, context.temp_allocator)
	items := make([dynamic]Edn, context.temp_allocator)
	if tl, has := edn_get(v, "tabs"); len(err) == 0 && has && edn_is_coll(tl) {
		for item in tl.items do if item.kind == .Map do append(&items, item)
	}
	if len(items) == 0 {
		wave_tabs_free(d)
		wave_load_setup(&d.wave, text)
		return
	}
	shown := 0
	if n, ok := edn_get(v, "tab"); ok && edn_is_num(n) do shown = clamp(int(edn_num(n)), 0, len(items) - 1)
	// the shown view stays in Doc.wave (its zoom and analysis); the others are made anew
	wave_tabs_free(d)
	for item, i in items {
		t := Wave_Tab{name = strings.clone(edn_str(item, "name"))}
		sub := text[item.start:item.end]
		if i == shown {
			d.wave_tab = i
			wave_load_setup(&d.wave, sub)
		} else {
			view_init(d, &t.view, edn_str(item, "plot"))
			wave_load_setup(&t.view, sub)
		}
		append(&d.wave_tabs, t)
	}
}

// The tabs strip, at the top of r (as the schematic's: one tab too), the results files' after the
// schematic's own: returns what is left, and whose waveforms are shown now (a tab picked, closed).
draw_wave_tabs :: proc(d: ^Doc, r: Rect) -> (body: Rect, shown: ^Doc) {
	body = r
	sr := cut_top(&body, fs() + 9 * ui_scale)
	fill(sr, mix(th.w_bg, th.bar, 0.6))
	line(sr.x, sr.y + sr.h - 1, sr.x + sr.w, sr.y + sr.h - 1, th.border)
	x := sr.x + CARD_GAP * ui_scale
	c := wave_files_owner(d)
	strip: for k in 0 ..= len(c.files) {
		t := c if k == 0 else c.files[k - 1]
		for i in 0 ..< wave_tab_count(t) {
			name := tab_name(t, i)
			if k > 0 do name = base_name(t.path) if wave_tab_count(t) == 1 else tcat(base_name(t.path), " · ", name)
			hit := tab_item(
				fmt.tprintf("wtab.%d.%d", t.id, i), sr, &x, name, t == d && i == t.wave_tab,
				"Probes and + Trace plot into the shown tab" if k == 0 else t.path, th.w_bg,
			)
			if hit == .Close {
				wave_request_close_tab(t, i)
				break strip
			}
			if hit == .Open {
				c.file = k
				wave_tab_show(t, i)
			}
		}
	}
	if tool_button(
		"wtab.new", {x + 2, sr.y + 3, sr.h - 3, sr.h - 3}, "+", true, false,
		with_keys("New waveform", "wave/new-tab"),
	) {
		run_action("wave/new-tab")
	}
	return body, doc_waves(c)
}
