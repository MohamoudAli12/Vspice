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

import "core:c"
import rl "vendor:raylib"

// The program icon, built into the binary. Windows also gets it from the
// resource in assets/vspice.rc (Explorer, the taskbar before a window opens);
// macOS takes it as the Dock icon (app_icon_darwin.odin). All sizes come
// from assets/vspice-v.svg (rsvg-convert -w N -h N).
@(private = "file")
ICON_PNGS := [?][]u8 {
	#load("../assets/icons/16.png"),
	#load("../assets/icons/24.png"),
	#load("../assets/icons/32.png"),
	#load("../assets/icons/48.png"),
	#load("../assets/icons/64.png"),
	#load("../assets/icons/128.png"),
	#load("../assets/icons/256.png"),
}

@(private = "file")
ICON_PNG_LARGE :: #load("../assets/icons/512.png")

when ODIN_OS == .Windows {
	foreign import glfw_icon "system:kernel32.lib"
} else {
	foreign import glfw_icon "system:c"
}

@(private = "file")
Glfw_Image :: struct {
	width, height: c.int,
	pixels:        [^]u8,
}

@(default_calling_convention = "c", private = "file")
foreign glfw_icon {
	glfwSetWindowIcon :: proc(w: rawptr, count: c.int, images: [^]Glfw_Image) ---
}

@(private = "file")
icon_images: [len(ICON_PNGS)]Glfw_Image
@(private = "file")
icon_count: int
@(private = "file")
icon_loaded: bool

// Sets the icon of a GLFW window (the main one or a pop-out). GLFW ignores
// it on macOS and on native Wayland, where the desktop entry names the icon.
app_icon_apply :: proc(win: rawptr) {
	if win == nil do return
	when ODIN_OS == .Darwin {
		app_icon_dock(ICON_PNG_LARGE)
	} else {
		glfw_icon_set(win)
	}
}

@(private = "file")
glfw_icon_set :: proc(win: rawptr) {
	if !icon_loaded {
		icon_loaded = true
		for png in ICON_PNGS {
			img := rl.LoadImageFromMemory(".png", raw_data(png), c.int(len(png)))
			if img.data == nil do continue
			rl.ImageFormat(&img, .UNCOMPRESSED_R8G8B8A8) // kept for the program's lifetime
			icon_images[icon_count] = {img.width, img.height, cast([^]u8)img.data}
			icon_count += 1
		}
	}
	if icon_count > 0 do glfwSetWindowIcon(win, c.int(icon_count), &icon_images[0])
}
