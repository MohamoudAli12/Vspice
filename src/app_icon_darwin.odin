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

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"

// The Dock icon. A bare binary has no app bundle to take it from, so it is
// set at run time; it shows while Vspice runs.
app_icon_dock :: proc(png: []u8) {
	@(static) done: bool
	if done do return
	done = true
	data := NS.Data.alloc()->initWithBytes(png)
	defer data->release()
	img := intrinsics.objc_send(^NS.Image, NS.Image.alloc(), "initWithData:", data)
	if img == nil do return
	defer img->release()
	intrinsics.objc_send(nil, NS.Application.sharedApplication(), "setApplicationIconImage:", img)
}
