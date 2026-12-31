// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Window shared dispatch and backend preference tests.

package tests

import "core:testing"
import window "../src/window"

@(test)
test_window_backend_preference :: proc(t: ^testing.T) {
	testing.expect_value(t, window.window_backend_preference("x11"), window.Backend_Preference.X11)
	testing.expect_value(t, window.window_backend_preference("wayland"), window.Backend_Preference.Wayland)
	testing.expect_value(t, window.window_backend_preference(""), window.Backend_Preference.Auto)
	testing.expect_value(t, window.window_backend_preference("auto"), window.Backend_Preference.Auto)
	testing.expect_value(t, window.window_backend_preference("bogus"), window.Backend_Preference.Auto)
}

@(test)
test_window_nil_safe_dispatch :: proc(t: ^testing.T) {
	testing.expect_value(t, window.window_backend(nil), "")
	testing.expect_value(t, window.window_fd(nil), i32(-1))
	testing.expect_value(t, window.window_describe(nil), "window(nil)")
	w, ok := window.window_take_clipboard(nil)
	testing.expect(t, !ok && w == nil, "take clipboard on nil window fails")

	// Nil window guards must not dereference the window.
	window.window_set_title(nil, "title")
	window.window_set_opacity(nil, 0.5)
	window.window_resize_request(nil, 80, 24)
	window.window_swap(nil)
	window.window_set_clipboard(nil, []u8{1, 2}, false)
	window.window_request_clipboard(nil, false)
	window.window_set_ime_cursor(nil, 0, 0, 1, 1)
	window.window_pump(nil)
	window.window_destroy(nil)

	x := window.Window{backend = .X11, width = 80, height = 24}
	testing.expect_value(t, window.window_backend(&x), "x11")
	testing.expect_value(t, window.window_describe(&x), "window(x11 80x24)")
	wl := window.Window{backend = .Wayland, width = 100, height = 30}
	testing.expect_value(t, window.window_backend(&wl), "wayland")
	testing.expect_value(t, window.window_describe(&wl), "window(wayland 100x30)")
}
