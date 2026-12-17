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

import "base:runtime"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:thread"
import rl "vendor:raylib"

// Windows' own file dialog (the one Explorer's programs show), on a thread of its own: Vspice's
// window keeps drawing while it is open (file_picker.odin).

@(private = "file")
Win_Pick :: struct {
	// asked (the thread's own copies)
	mode:   File_Pick_Mode,
	title:  string,
	dir:    string,
	name:   string,
	filter: string, // "label\x00*.a;*.b\x00All files\x00*.*\x00"
	defext: string,
	owner:  win.HWND,
	// answered
	done:   bool, // (atomic)
	ok:     bool, // false: the dialog could not be shown
	paths:  [dynamic]string,
	thread: ^thread.Thread,
}

@(private = "file")
win_pick: ^Win_Pick
@(private = "file")
win_forgotten: ^Win_Pick // no longer waited for, its dialog still open: freed once it closes

file_pick_os_start :: proc(req: File_Pick) -> bool {
	if win_pick != nil do return false
	if f := win_forgotten; f != nil {
		if !sync.atomic_load(&f.done) do return false // its dialog still open: the built-in browser
		thread.join(f.thread)
		win_pick_free(f)
		win_forgotten = nil
	}
	a := runtime.heap_allocator()
	w := new(Win_Pick, a)
	w.mode = req.mode
	w.title = strings.clone(req.title, a)
	w.dir = strings.clone(win_path(req.dir), a)
	w.name = strings.clone(req.name, a)
	pats := make([dynamic]string, context.temp_allocator)
	for e in req.exts do append(&pats, tcat("*.", e))
	f := strings.builder_make(context.temp_allocator)
	if len(pats) > 0 {
		p := strings.join(pats[:], ";", context.temp_allocator)
		strings.write_string(&f, tcat(req.title, " (", p, ")\x00", p, "\x00"))
	}
	strings.write_string(&f, "All files (*.*)\x00*.*\x00")
	w.filter = strings.clone(strings.to_string(f), a)
	if len(req.exts) > 0 do w.defext = strings.clone(req.exts[0], a)
	w.owner = win.HWND(rl.GetWindowHandle())
	w.paths = make([dynamic]string, a)
	w.thread = thread.create_and_start_with_data(w, win_pick_run)
	if w.thread == nil {
		win_pick_free(w)
		return false
	}
	win_pick = w
	return true
}

// done: the dialog has closed; ok false: it could not be shown; the paths in the temp allocator
// (none: cancelled).
file_pick_os_poll :: proc() -> (done, ok: bool, paths: []string) {
	w := win_pick
	if w == nil do return true, false, nil
	if !sync.atomic_load(&w.done) do return false, false, nil
	thread.join(w.thread)
	out := make([dynamic]string, context.temp_allocator)
	for p in w.paths do append(&out, strings.clone(p, context.temp_allocator))
	ok = w.ok
	win_pick_free(w)
	win_pick = nil
	return true, ok, out[:]
}

// Esc in Vspice's window: the dialog stays with its user; its answer is dropped.
file_pick_os_forget :: proc() {
	w := win_pick
	if w == nil do return
	win_pick = nil
	win_forgotten = w
}

@(private = "file")
win_pick_free :: proc(w: ^Win_Pick) {
	a := runtime.heap_allocator()
	if w.thread != nil do thread.destroy(w.thread)
	delete(w.title, a); delete(w.dir, a); delete(w.name, a); delete(w.filter, a); delete(w.defext, a)
	for p in w.paths do delete(p, a)
	delete(w.paths)
	free(w, a)
}

// Windows' paths: backslashes.
@(private = "file")
win_path :: proc(p: string) -> string {
	s, _ := strings.replace_all(p, "/", `\`, context.temp_allocator)
	return s
}

@(private = "file")
win_pick_run :: proc(data: rawptr) {
	w := (^Win_Pick)(data)
	a := runtime.heap_allocator()
	context.allocator = a
	// its dialog is a COM one (Vista's): the thread in an apartment of its own
	win.CoInitializeEx(nil, .APARTMENTTHREADED)
	defer win.CoUninitialize()
	BUF :: 64 * 1024 // many files picked: the folder and each name
	buf := make([]u16, BUF, a)
	defer delete(buf, a)
	if w.mode == .Save && len(w.name) > 0 {
		n := win.utf8_to_utf16(buf[:BUF - 1], w.name)
		buf[len(n)] = 0
	}
	OFN_NOCHANGEDIR :: 0x00000008
	OFN_OVERWRITEPROMPT :: 0x00000002
	OFN_PATHMUSTEXIST :: 0x00000800
	flags := u32(win.OFN_EXPLORER | win.OFN_ENABLESIZING | OFN_NOCHANGEDIR | OFN_PATHMUSTEXIST)
	switch w.mode {
	case .Open: flags |= win.OFN_FILEMUSTEXIST
	case .Open_Many: flags |= win.OFN_FILEMUSTEXIST | win.OFN_ALLOWMULTISELECT
	case .Save: flags |= OFN_OVERWRITEPROMPT
	}
	ofn := win.OPENFILENAMEW {
		lStructSize     = size_of(win.OPENFILENAMEW),
		hwndOwner       = w.owner,
		lpstrFilter     = win.utf8_to_wstring(w.filter, a),
		nFilterIndex    = 1,
		lpstrFile       = cast(win.wstring)&buf[0],
		nMaxFile        = BUF,
		lpstrInitialDir = win.utf8_to_wstring(w.dir, a),
		lpstrTitle      = win.utf8_to_wstring(w.title, a),
		lpstrDefExt     = win.utf8_to_wstring(w.defext, a) if len(w.defext) > 0 else nil,
		Flags           = flags,
	}
	picked := bool(win.GetOpenFileNameW(&ofn)) if w.mode != .Save else bool(win.GetSaveFileNameW(&ofn))
	// cancelled: no error; a dialog that could not be shown: CommDlgExtendedError says why
	w.ok = picked || win.CommDlgExtendedError() == 0
	if picked {
		// one file: its path; many: the folder, then each name (NUL between, two at the end)
		parts := make([dynamic]string, context.temp_allocator)
		start := 0
		for i in 0 ..< BUF {
			if buf[i] != 0 do continue
			if i == start do break
			s, _ := win.utf16_to_utf8(buf[start:i], context.temp_allocator)
			append(&parts, s)
			start = i + 1
		}
		if len(parts) == 1 do append(&w.paths, strings.clone(parts[0], a))
		else do for n in parts[1:] do append(&w.paths, strings.concatenate({parts[0], `\`, n}, a))
	}
	sync.atomic_store(&w.done, true)
}
