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

import "core:log"
import "core:os"
import "core:strings"

// Opening Vspice's text files (settings.edn, themes.edn …) and folders for the user. Windows
// and macOS have a program for each; on Linux xdg-open goes by the desktop's choice, and
// without a desktop (a tiling window manager) that may be none, or a word processor for plain
// text: nothing seems to happen. So on Linux Vspice looks for a program itself:
//   a text file: VSPICE_EDITOR, :ui :editor of settings.edn, a text editor with a window (VS Code,
//     Zed, gedit, Kate …), then $VISUAL, $EDITOR, nvim, vim or nano in a terminal ($TERMINAL, WezTerm, kitty …);
//   a folder: a file manager, else a terminal in the folder;
// and xdg-open when it finds none. "" when a program was started, else why not.

@(private = "file")
GUI_EDITORS := [?]string{
	"code", "codium", "zed", "subl", "gnome-text-editor", "gedit", "kate", "kwrite", "mousepad", "xed", "pluma",
	"featherpad", "geany", "lite-xl",
}
@(private = "file")
TERM_EDITORS := [?]string{"nvim", "vim", "nano", "micro", "helix", "hx", "vi"}
@(private = "file")
FILE_MANAGERS := [?]string{"nautilus", "dolphin", "thunar", "nemo", "pcmanfm", "pcmanfm-qt", "caja"}
@(private = "file")
TERMINALS := [?]string{
	"wezterm", "kitty", "alacritty", "foot", "ghostty", "gnome-terminal", "konsole", "xfce4-terminal",
	"x-terminal-emulator", "xterm",
}

@(private = "file")
start :: proc(cmd: []string) -> bool {
	if _, err := os.process_start({command = cmd}); err != nil do return false
	log.infof("started %s", strings.join(cmd, " ", context.temp_allocator))
	return true
}

// A command in a terminal window; cwd: the folder it starts in ("": as Vspice's).
in_terminal :: proc(cmd: []string, cwd := "") -> bool {
	terms := make([dynamic]string, context.temp_allocator)
	if len(S.terminal) > 0 do append(&terms, S.terminal) // :ui :terminal of settings.edn
	if t := os.get_env("TERMINAL", context.temp_allocator); len(t) > 0 do append(&terms, t)
	for t in TERMINALS do append(&terms, t)
	for t in terms {
		path, ok := find_program_now(t)
		if !ok do continue
		line := make([dynamic]string, context.temp_allocator)
		append(&line, path)
		name := base_name(t)
		switch name {
		case "wezterm":
			append(&line, "start")
			if len(cwd) > 0 do append(&line, "--cwd", cwd)
			if len(cmd) > 0 do append(&line, "--")
		case "kitty":
			if len(cwd) > 0 do append(&line, "--directory", cwd)
		case "foot":
			if len(cwd) > 0 do append(&line, tcat("--working-directory=", cwd))
		case "alacritty":
			if len(cwd) > 0 do append(&line, "--working-directory", cwd)
			if len(cmd) > 0 do append(&line, "-e")
		case "ghostty":
			if len(cwd) > 0 do append(&line, tcat("--working-directory=", cwd))
			if len(cmd) > 0 do append(&line, "-e")
		case "gnome-terminal":
			if len(cwd) > 0 do append(&line, tcat("--working-directory=", cwd))
			if len(cmd) > 0 do append(&line, "--")
		case "konsole":
			if len(cwd) > 0 do append(&line, "--workdir", cwd)
			if len(cmd) > 0 do append(&line, "-e")
		case "xfce4-terminal":
			if len(cwd) > 0 do append(&line, tcat("--working-directory=", cwd))
			if len(cmd) > 0 do append(&line, "-x")
		case:
			// xterm, x-terminal-emulator, $TERMINAL: -e; the folder through a shell
			if len(cmd) > 0 {
				append(&line, "-e")
			} else if len(cwd) > 0 {
				sh := os.get_env("SHELL", context.temp_allocator)
				if len(sh) == 0 do sh = "/bin/sh"
				append(&line, "-e", "sh", "-c", tcat("cd ", sh_quote(cwd), " && exec ", sh))
			}
		}
		append(&line, ..cmd)
		if start(line[:]) do return true
	}
	return false
}

// A text file in an editor.
open_text_file :: proc(path: string) -> string {
	if !file_exists(path) do return tcat("not found: ", path)
	if e := os.get_env("VSPICE_EDITOR", context.temp_allocator); len(e) > 0 {
		cmd := make([dynamic]string, context.temp_allocator)
		append(&cmd, ..strings.fields(e, context.temp_allocator))
		append(&cmd, path)
		if start(cmd[:]) do return ""
		return tcat("cannot run VSPICE_EDITOR (", e, ")")
	}
	// :ui :editor of settings.edn: a terminal editor (nvim, emacs -nw …) in a terminal
	if f := strings.fields(S.editor, context.temp_allocator); len(f) > 0 {
		p, found := find_program_now(f[0])
		if !found do return tcat("settings.edn :ui :editor: ", f[0], " not found")
		cmd := make([dynamic]string, context.temp_allocator)
		append(&cmd, p)
		append(&cmd, ..f[1:])
		append(&cmd, path)
		in_term := false
		for t in TERM_EDITORS do if strings.equal_fold(strings.trim_suffix(base_name(p), ".exe"), t) do in_term = true
		for a in f[1:] do if a == "-nw" do in_term = true // emacs in the terminal
		when ODIN_OS == .Windows || ODIN_OS == .Darwin {
			if start(cmd[:]) do return ""
		} else {
			if in_term ? in_terminal(cmd[:], dir_name(path)) : start(cmd[:]) do return ""
		}
		return tcat("cannot run ", S.editor, " (settings.edn :ui :editor)")
	}
	when ODIN_OS == .Windows {
		return "" if open_external(path) else tcat("cannot open ", path)
	} else when ODIN_OS == .Darwin {
		return "" if start({"open", "-t", path}) else tcat("cannot open ", path)
	} else {
		for ed in GUI_EDITORS {
			if p, ok := find_program_now(ed); ok && start({p, path}) do return ""
		}
		eds := make([dynamic]string, context.temp_allocator)
		for v in ([]string{"VISUAL", "EDITOR"}) {
			if x := os.get_env(v, context.temp_allocator); len(x) > 0 do append(&eds, x)
		}
		for x in TERM_EDITORS do append(&eds, x)
		for x in eds {
			f := strings.fields(x, context.temp_allocator)
			if len(f) == 0 do continue
			p, ok := find_program_now(f[0])
			if !ok do continue
			cmd := make([dynamic]string, context.temp_allocator)
			append(&cmd, p)
			append(&cmd, ..f[1:])
			append(&cmd, path)
			if in_terminal(cmd[:], dir_name(path)) do return ""
		}
		if start({"xdg-open", path}) do return ""
		return tcat("no text editor found to open ", path, " (set VSPICE_EDITOR)")
	}
}

// A folder in a file manager (on Linux without one: a terminal in it).
open_folder :: proc(dir: string) -> string {
	if !dir_exists(dir) do os.make_directory_all(dir)
	when ODIN_OS == .Windows || ODIN_OS == .Darwin {
		return "" if open_external(dir) else tcat("cannot open ", dir)
	} else {
		for fm in FILE_MANAGERS {
			if p, ok := find_program_now(fm); ok && start({p, dir}) do return ""
		}
		if in_terminal(nil, dir) do return ""
		if start({"xdg-open", dir}) do return ""
		return tcat("no file manager found to open ", dir)
	}
}
