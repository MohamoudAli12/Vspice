package spicy

import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"

// The Dock icon. A bare binary has no app bundle to take it from, so it is
// set at run time; it shows while spicy runs.
app_icon_dock :: proc(png: []u8) {
	@(static) done: bool
	if done do return
	done = true
	data := NS.Data.alloc()->initWithBytes(raw_data(png), NS.UInteger(len(png)))
	defer data->release()
	img := AK.Image.alloc()->initWithData(data)
	if img == nil do return
	defer img->release()
	AK.Application.sharedApplication()->setApplicationIconImage(img)
}
