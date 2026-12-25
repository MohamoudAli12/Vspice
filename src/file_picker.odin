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
import "core:log"
import "core:os"
import "core:strings"
import rl "vendor:raylib"

// Files picked with the system's own dialog rather than Vspice's built-in browser
// (:ui :file-picker of settings.edn):
//   auto      Windows: its file dialog (file_picker_windows.odin); macOS: its own, through
//             osascript; Linux and the BSDs: zenity or kdialog when one is installed (kdialog
//             first on KDE), else the built-in browser
//   built-in  always the built-in browser
//   a terminal file manager (yazi, ranger, lf, nnn, vifm, or a command with {out} and {dir}):
//             run in the terminal (:ui :terminal), it writes the files picked to {out}; it opens
//             and imports, saving stays in the built-in browser (it cannot type a new name)
// The pick runs beside Vspice's loop (a process, or a thread on Windows): its window keeps
// drawing, and file_pick_poll says when it is done. A picker that cannot start, or fails, leaves
// the built-in browser to do it.

File_Pick_Mode :: enum {Open, Open_Many, Save}

File_Pick :: struct {
	mode:  File_Pick_Mode,
	title: string,
	dir:   string, // where it starts
	name:  string, // a file name to start with (saving)
	exts:  []string, // the files it shows ("": any)
}

File_Pick_State :: enum {Waiting, Picked, Cancelled, Failed}

// The terminal file managers known by name: how each writes the files picked to a file.
@(private = "file")
TERMINAL_PICKERS := [?][2]string {
	{"yazi", "yazi --chooser-file={out} {dir}"},
	{"ranger", "ranger --choosefiles={out} {dir}"},
	{"lf", "lf -selection-path={out} {dir}"},
	{"nnn", "nnn -p {out} {dir}"},
	{"vifm", "vifm --choose-files {out} {dir}"},
}

// A dialog program that ends this soon after it started showed nothing: nobody cancels that fast.
// (zenity 4 ends with 1, as when cancelled, when GTK cannot show its file dialog.)
@(private = "file")
QUICK_END :: 0.5

@(private = "file")
Picker :: struct {
	active:   bool,
	tool:     string, // what is picking (the log and the waiting dialog say it)
	// a dialog program (zenity, kdialog, osascript): its output read as it comes
	running:  bool,
	proc_:    os.Process,
	out, err: ^os.File,
	out_rd:   Link_Reader,
	err_rd:   Link_Reader,
	started:  f64, // when (an end within QUICK_END: it could not show its dialog)
	// a terminal file manager: what it picked (out), and a mark written when it has ended
	out_path: string,
	mark:     string,
	// Windows: its dialog on a thread of its own
	os_pick:  bool,
}

@(private = "file")
picker: Picker

// Starts the system's picker. False: none to use here (the built-in browser picks).
file_pick_start :: proc(req: File_Pick) -> bool {
	if picker.active do return false
	choice := strings.trim_space(S.file_picker)
	if choice == "built-in" || choice == "builtin" do return false
	auto := len(choice) == 0 || choice == "auto"
	// the test hooks drive the built-in browser (unless their settings name a picker)
	if auto &&
			(len(os.get_env("VSPICE_ACTIONS", context.temp_allocator)) > 0 ||
			len(os.get_env("VSPICE_SCREENSHOT", context.temp_allocator)) > 0) {
		return false
	}
	when ODIN_OS == .Windows {
		if len(choice) > 0 && choice != "auto" {
			status(
				tcat(
					"settings.edn :ui :file-picker: ", choice,
					" – Windows has its own file dialog (auto) or the built-in browser",
				),
				true,
			)
		}
		if !file_pick_os_start(req) do return false
		picker = {active = true, tool = strings.clone("the Windows file dialog"), os_pick = true}
		return true
	} else when ODIN_OS == .Darwin {
		if len(choice) > 0 && choice != "auto" do return terminal_pick_start(req, choice)
		return program_pick_start("osascript", {"osascript", "-e", applescript_pick(req)})
	} else {
		kde := strings.contains(
			strings.to_upper(os.get_env("XDG_CURRENT_DESKTOP", context.temp_allocator), context.temp_allocator), "KDE",
		)
		order := []string{"kdialog", "zenity"} if kde else []string{"zenity", "kdialog"}
		if choice == "zenity" || choice == "kdialog" do order = {choice}
		else if !auto do return terminal_pick_start(req, choice)
		for t in order {
			p, ok := find_program_now(t)
			if !ok do continue
			cmd := zenity_args(p, req) if t == "zenity" else kdialog_args(p, req)
			return program_pick_start(t, cmd)
		}
		return false
	}
}

// Whether the pick is done, and the files picked (in the temp allocator).
file_pick_poll :: proc() -> (state: File_Pick_State, paths: []string) {
	if !picker.active do return .Cancelled, nil
	if picker.os_pick {
		done, ok, ps := file_pick_os_poll()
		if !done do return .Waiting, nil
		picker_end()
		return (.Picked if len(ps) > 0 else .Cancelled) if ok else .Failed, ps
	}
	if len(picker.mark) > 0 {
		if !file_exists(picker.mark) do return .Waiting, nil
		text, _ := read_text(picker.out_path, context.temp_allocator)
		os.remove(picker.out_path)
		os.remove(picker.mark)
		picker_end()
		ps := lines_of(text)
		return .Picked if len(ps) > 0 else .Cancelled, ps
	}
	link_read(&picker.out_rd, picker.out)
	link_read(&picker.err_rd, picker.err)
	st, err := os.process_wait(picker.proc_, 0)
	if err == .Timeout do return .Waiting, nil
	link_read(&picker.out_rd, picker.out)
	link_read(&picker.err_rd, picker.err)
	out := strings.clone(string(picker.out_rd.buf[:]), context.temp_allocator)
	errs := strings.clone(string(picker.err_rd.buf[:]), context.temp_allocator)
	tool := strings.clone(picker.tool, context.temp_allocator)
	quick := rl.GetTime() - picker.started < QUICK_END
	picker_end()
	if err == nil && st.exited && st.exit_code == 0 {
		ps := lines_of(out)
		return .Picked if len(ps) > 0 else .Cancelled, ps
	}
	// cancelled: zenity and kdialog end with 1; osascript with error -128
	cancelled := strings.contains(errs, "-128") if tool == "osascript" else err == nil && st.exit_code == 1
	if cancelled && !quick do return .Cancelled, nil
	log.warnf(
		"%s failed (exit code %d%s): %s", tool, st.exit_code, ", at once: it showed no dialog" if quick else "",
		strings.trim_space(errs),
	)
	return .Failed, nil
}

// The pick no longer wanted (Esc while it is open): a dialog program ended; a terminal's and
// Windows' dialog are left to their user, their answer ignored.
file_pick_cancel :: proc() {
	if !picker.active do return
	if picker.running do _ = os.process_kill(picker.proc_)
	if picker.os_pick do file_pick_os_forget()
	picker_end()
}

@(private = "file")
picker_end :: proc() {
	if picker.running do _, _ = os.process_wait(picker.proc_, 0)
	if picker.out != nil do os.close(picker.out)
	if picker.err != nil do os.close(picker.err)
	delete(picker.out_rd.buf)
	delete(picker.err_rd.buf)
	delete(picker.tool)
	delete(picker.out_path)
	delete(picker.mark)
	picker = {}
}

// The lines of a picker's answer: a path each (NUL also separates: nnn).
@(private = "file")
lines_of :: proc(text: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for l in strings.split_multi(text, {"\n", "\x00", "\r"}, context.temp_allocator) {
		p := strings.trim_space(l)
		if len(p) > 0 do append(&out, p)
	}
	return out[:]
}

// A GTK theme "vspice" in the current theme's colours, for zenity: Adwaita under it (libadwaita's
// for GTK 4, GTK's own for GTK 3), the colours over it. The folder to put first in XDG_DATA_DIRS.
@(private = "file")
gtk_theme_write :: proc() -> (data_dir: string, ok: bool) {
	data_dir = path_join(state_dir(), "pick", "gtk")
	theme := path_join(data_dir, "themes", "vspice")
	b := strings.builder_make(context.temp_allocator)
	color :: proc(b: ^strings.Builder, name: string, c: Color) {
		fmt.sbprintf(b, "  --%s: %s;\n", name, color_hex(c))
	}
	strings.write_string(&b, "/* Written by Vspice from its theme for its file dialogs. */\n")
	strings.write_string(&b, "@import url(\"resource:///org/gnome/Adwaita/styles/gtk.css\");\n:root {\n")
	color(&b, "window-bg-color", th.bg); color(&b, "window-fg-color", th.fg)
	color(&b, "dialog-bg-color", th.bg); color(&b, "dialog-fg-color", th.fg)
	color(&b, "view-bg-color", th.input); color(&b, "view-fg-color", th.fg)
	color(&b, "headerbar-bg-color", th.bar); color(&b, "headerbar-fg-color", th.fg)
	color(&b, "headerbar-backdrop-color", th.bar)
	color(&b, "sidebar-bg-color", th.panel); color(&b, "sidebar-fg-color", th.fg)
	color(&b, "sidebar-backdrop-color", th.panel)
	color(&b, "card-bg-color", th.panel); color(&b, "card-fg-color", th.fg)
	color(&b, "popover-bg-color", th.popup); color(&b, "popover-fg-color", th.fg)
	color(&b, "accent-bg-color", th.accent); color(&b, "accent-fg-color", th.accent_fg)
	color(&b, "accent-color", th.accent)
	strings.write_string(&b, "}\n")
	gtk4 := strings.to_string(b)
	gtk3 := fmt.tprintf(
		"/* Written by Vspice from its theme for its file dialogs. */\n" +
		"@import url(\"resource:///org/gtk/libgtk/theme/Adwaita/gtk-contained%s.css\");\n" +
		"@define-color theme_bg_color %s;\n@define-color theme_fg_color %s;\n" +
		"@define-color theme_base_color %s;\n@define-color theme_text_color %s;\n" +
		"@define-color theme_selected_bg_color %s;\n@define-color theme_selected_fg_color %s;\n",
		"-dark" if th.dark else "", color_hex(th.bg), color_hex(th.fg), color_hex(th.input),
		color_hex(th.fg), color_hex(th.accent), color_hex(th.accent_fg),
	)
	ok = write_text(path_join(theme, "gtk-4.0", "gtk.css"), gtk4)
	ok = write_text(path_join(theme, "gtk-3.0", "gtk.css"), gtk3) && ok
	return
}

// A dialog program started, its output and errors read from pipes.
@(private = "file")
program_pick_start :: proc(tool: string, cmd: []string) -> bool {
	r1, w1, e1 := os.pipe()
	if e1 != nil do return false
	r2, w2, e2 := os.pipe()
	if e2 != nil {
		os.close(r1); os.close(w1)
		return false
	}
	// GTK 4 (zenity 4) shows its file dialog through the desktop's portal, and shows nothing
	// where none answers (a window manager without a desktop): its own dialog instead. It also
	// sets up OpenGL before its window shows (half its start): a file dialog draws fine without
	// (unless the user chose a renderer). It is drawn in Vspice's theme (gtk_theme_write), unless
	// the user chose a GTK theme.
	env: []string
	if tool == "zenity" {
		all, _ := os.environ(context.temp_allocator)
		e := make([dynamic]string, context.temp_allocator)
		gdk := "no-portals"
		gsk := "GSK_RENDERER=cairo"
		data_dirs := "/usr/local/share:/usr/share"
		own_theme := false
		for x in all {
			if strings.has_prefix(x, "GDK_DEBUG=") {
				if len(x) > len("GDK_DEBUG=") do gdk = tcat(x[len("GDK_DEBUG="):], ",no-portals")
				continue
			}
			if strings.has_prefix(x, "XDG_DATA_DIRS=") {
				if len(x) > len("XDG_DATA_DIRS=") do data_dirs = x[len("XDG_DATA_DIRS="):]
				continue
			}
			if strings.has_prefix(x, "GSK_RENDERER=") do gsk = ""
			if strings.has_prefix(x, "GTK_THEME=") do own_theme = true
			append(&e, x)
		}
		append(&e, tcat("GDK_DEBUG=", gdk))
		if len(gsk) > 0 do append(&e, gsk)
		append(&e, tcat("ADW_DEBUG_COLOR_SCHEME=", "force-dark" if th.dark else "force-light"))
		if dir, ok := gtk_theme_write(); ok && !own_theme {
			append(&e, "GTK_THEME=vspice")
			data_dirs = tcat(dir, ":", data_dirs)
		}
		append(&e, tcat("XDG_DATA_DIRS=", data_dirs))
		env = e[:]
	}
	p, perr := os.process_start({command = cmd, env = env, stdout = w1, stderr = w2})
	os.close(w1)
	os.close(w2)
	if perr != nil {
		os.close(r1); os.close(r2)
		log.warnf("cannot start %s (%v): the built-in file browser instead", tool, perr)
		return false
	}
	picker = {
		active = true, tool = strings.clone(tool), running = true, proc_ = p, out = r1, err = r2,
		started = rl.GetTime(),
	}
	log.infof("picking files with %s", tool)
	return true
}

// A terminal file manager in the terminal, in a shell that marks its end.
@(private = "file")
terminal_pick_start :: proc(req: File_Pick, choice: string) -> bool {
	if req.mode == .Save do return false // a new file's name: the built-in browser
	tmpl := choice
	for t in TERMINAL_PICKERS do if choice == t[0] do tmpl = t[1]
	if !strings.contains(tmpl, "{out}") {
		status(
			tcat(
				"settings.edn :ui :file-picker: ", choice,
				" – not a known file manager, and no {out} in it for the files it picks",
			),
			true,
		)
		return false
	}
	words := strings.fields(tmpl, context.temp_allocator)
	if _, ok := find_program_now(words[0]); !ok {
		status(tcat("settings.edn :ui :file-picker: ", words[0], " not found"), true)
		return false
	}
	dir := path_join(state_dir(), "pick")
	os.make_directory_all(dir)
	out := path_join(dir, "picked.txt")
	mark := path_join(dir, "done")
	os.remove(out)
	os.remove(mark)
	line := make([dynamic]string, context.temp_allocator)
	for w in words {
		x, _ := strings.replace_all(w, "{out}", out, context.temp_allocator)
		x, _ = strings.replace_all(x, "{dir}", req.dir, context.temp_allocator)
		append(&line, sh_quote(x))
	}
	script := fmt.tprintf("%s; : > %s", strings.join(line[:], " ", context.temp_allocator), sh_quote(mark))
	if !in_terminal({"sh", "-c", script}, req.dir) {
		status("settings.edn :ui :file-picker: no terminal to run it in (:ui :terminal)", true)
		return false
	}
	picker = {
		active = true, tool = strings.clone(base_name(words[0])), out_path = strings.clone(out),
		mark = strings.clone(mark),
	}
	log.infof("picking files with %s in a terminal", picker.tool)
	return true
}

// The files' extensions as patterns: lower and upper case (*.edn *.EDN).
@(private = "file")
patterns :: proc(exts: []string, sep: string) -> string {
	ps := make([dynamic]string, context.temp_allocator)
	for e in exts {
		append(&ps, tcat("*.", strings.to_lower(e, context.temp_allocator)))
		append(&ps, tcat("*.", strings.to_upper(e, context.temp_allocator)))
	}
	return strings.join(ps[:], sep, context.temp_allocator)
}

@(private = "file")
zenity_args :: proc(prog: string, req: File_Pick) -> []string {
	a := make([dynamic]string, context.temp_allocator)
	append(&a, prog, "--file-selection", tcat("--title=", req.title))
	start := path_join(req.dir, req.name) if len(req.name) > 0 else tcat(strings.trim_suffix(req.dir, "/"), "/")
	append(&a, tcat("--filename=", start))
	switch req.mode {
	case .Save: append(&a, "--save", "--confirm-overwrite") // (zenity 3 asks only when told to; 4 always does)
	case .Open_Many: append(&a, "--multiple", "--separator=\n")
	case .Open:
	}
	if len(req.exts) > 0 do append(&a, tcat("--file-filter=", req.title, " | ", patterns(req.exts, " ")))
	append(&a, "--file-filter=All files | *")
	return a[:]
}

@(private = "file")
kdialog_args :: proc(prog: string, req: File_Pick) -> []string {
	a := make([dynamic]string, context.temp_allocator)
	append(&a, prog, "--title", req.title)
	filter := tcat(patterns(req.exts, " "), "|", req.title) if len(req.exts) > 0 else "*|All files"
	switch req.mode {
	case .Save: append(&a, "--getsavefilename", path_join(req.dir, req.name) if len(req.name) > 0 else req.dir, filter)
	case .Open: append(&a, "--getopenfilename", req.dir, filter)
	case .Open_Many: append(&a, "--getopenfilename", req.dir, filter, "--multiple", "--separate-output")
	}
	return a[:]
}

// macOS: the system's open and save panels, through AppleScript; the path(s) picked printed a line
// each.
@(private = "file")
applescript_pick :: proc(req: File_Pick) -> string {
	q :: proc(s: string) -> string {
		a, _ := strings.replace_all(s, `\`, `\\`, context.temp_allocator)
		a, _ = strings.replace_all(a, `"`, `\"`, context.temp_allocator)
		return tcat(`"`, a, `"`)
	}
	at := fmt.tprintf(" default location (POSIX file %s)", q(req.dir)) if dir_exists(req.dir) else ""
	if req.mode == .Save {
		return fmt.tprintf(
			"POSIX path of (choose file name with prompt %s default name %s%s)", q(req.title), q(req.name), at,
		)
	}
	types := ""
	if len(req.exts) > 0 {
		ts := make([dynamic]string, context.temp_allocator)
		for e in req.exts do append(&ts, q(e))
		types = tcat(" of type {", strings.join(ts[:], ", ", context.temp_allocator), "}")
	}
	if req.mode == .Open {
		return fmt.tprintf("POSIX path of (choose file with prompt %s%s%s)", q(req.title), types, at)
	}
	return fmt.tprintf(
		"set fs to (choose file with prompt %s%s%s with multiple selections allowed)\nset out to \"\"\n" +
		"repeat with f in fs\nset out to out & POSIX path of f & linefeed\nend repeat\nreturn out",
		q(req.title), types, at,
	)
}
