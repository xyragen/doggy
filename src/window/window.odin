// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Window frontend shared types and backend dispatch.
//
// A window runs on the native Wayland backend when a compositor is reachable,
// otherwise it falls back to X11 (which also covers XWayland). Set
// DOGGY_BACKEND=wayland or DOGGY_BACKEND=x11 to force one backend.
// Backends translate their native events into Event values and share the
// clipboard and IME entry points below.

package window

import "core:fmt"
import sys "../sys"

Mods :: struct {
	ctrl:  bool,
	shift: bool,
	alt:   bool,
	super: bool,
}

Key_Info :: struct {
	keysym:       u64,
	keycode:      u32,
	text:         [64]u8,
	text_len:     int,
	mods:         Mods,
	pressed:      bool,
	// event_type is 1 for press, 2 for repeat, 3 for release.
	event_type:   u8,
	// unshifted is the unshifted Unicode code point of the key in the
	// current layout, shifted is the shifted code point, and base is the
	// code point on the standard PC-101 layout. Zero means none.
	unshifted:    u32,
	shifted:      u32,
	base:         u32,
}

Event_Kind :: enum u8 {
	None,
	Key,
	Mouse_Down,
	Mouse_Up,
	Mouse_Motion,
	Wheel,
	Resize,
	Focus_In,
	Focus_Out,
	Close,
	Clipboard,
	Expose,
	Ime_Preedit,
	Ime_Commit,
}

Event :: struct {
	kind:     Event_Kind,
	x:        i32,
	y:        i32,
	button:   i32,
	mods:     Mods,
	key:      Key_Info,
	width:    i32,
	height:   i32,
	text:     [256]u8,
	text_len: int,
}

Backend :: enum u8 {
	X11,
	Wayland,
}

Backend_Preference :: enum u8 {
	Auto,
	X11,
	Wayland,
}

// Window_Control names a top level window operation sent to the compositor
// or window manager through the native window control protocol.
Window_Control :: enum u8 {
	Minimize,
	Maximize,
	Unmaximize,
	Toggle_Maximize,
	Fullscreen,
	Unfullscreen,
	Toggle_Fullscreen,
	Move,
	Resize,
}

// window_backend_preference maps a DOGGY_BACKEND value to a backend choice.
// Unknown or empty values select Auto, which tries Wayland and then X11.
window_backend_preference :: proc(value: string) -> Backend_Preference {
	if value == "x11" {
		return .X11
	}
	if value == "wayland" {
		return .Wayland
	}
	return .Auto
}

Window :: struct {
	backend: Backend,
	x11:     ^X11_Window,
	wl:      ^Wayland_Window,
	width:   i32,
	height:  i32,
	events:  [dynamic]Event,
	should_close: bool,
}

// window_create opens a window and makes its OpenGL context current. The
// backend is chosen by DOGGY_BACKEND when set ("wayland" or "x11"); otherwise
// Wayland is tried first and X11 is the fallback. width and height are the
// requested size in pixels. Returns the window or an error string.
window_create :: proc(width, height: i32, title: string) -> (w: ^Window, err: string) {
	w = new(Window)
	w.width = max(width, 1)
	w.height = max(height, 1)
	w.events = make([dynamic]Event)

	prefer := window_backend_preference(sys.get_env("DOGGY_BACKEND"))
	wl_err := ""
	if prefer != .X11 {
		wl_err = wl_create(w, title)
		if len(wl_err) == 0 {
			w.backend = .Wayland
			return w, ""
		}
	}
	if prefer == .Wayland {
		delete(w.events)
		free(w)
		return nil, wl_err
	}
	x11_err := x11_create(w, title)
	if len(x11_err) == 0 {
		w.backend = .X11
		return w, ""
	}
	delete(w.events)
	free(w)
	if len(wl_err) > 0 {
		return nil, fmt.aprintf("x11: %s; wayland: %s", x11_err, wl_err)
	}
	return nil, x11_err
}

// window_fd returns the descriptor the main poll loop waits on.
window_fd :: proc(w: ^Window) -> i32 {
	if w == nil {
		return -1
	}
	switch w.backend {
	case .X11:
		return x11_fd(w.x11)
	case .Wayland:
		return wl_fd(w.wl)
	}
	return -1
}

// window_backend returns "wayland" or "x11" for the backend in use.
window_backend :: proc(w: ^Window) -> string {
	if w == nil {
		return ""
	}
	switch w.backend {
	case .Wayland:
		return "wayland"
	case .X11:
		return "x11"
	}
	return ""
}

// window_set_title updates the window title.
window_set_title :: proc(w: ^Window, title: string) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_set_title(w.x11, title)
	case .Wayland:
		wl_set_title(w.wl, title)
	}
}

// window_set_decorations asks the window manager or compositor to draw
// window decorations when enabled, or to hide them when disabled.
window_set_decorations :: proc(w: ^Window, enabled: bool) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_set_decorations(w.x11, enabled)
	case .Wayland:
		wl_set_decorations(w, enabled)
	}
}

// window_control performs a window manager or compositor window operation.
// Move and Resize use the last pointer serial on Wayland.
window_control :: proc(w: ^Window, action: Window_Control) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_window_control(w.x11, action)
	case .Wayland:
		wl_window_control(w, action)
	}
}

// window_set_opacity applies opacity in [0, 1]. X11 sets
// _NET_WM_WINDOW_OPACITY for the compositing manager. Wayland applies opacity
// as buffer alpha in the renderer, so this is a no-op on that backend.
window_set_opacity :: proc(w: ^Window, opacity: f32) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_set_opacity(w.x11, opacity)
	case .Wayland:
	}
}

// window_resize_request asks for a new window size in pixels.
window_resize_request :: proc(w: ^Window, width, height: i32) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_resize_request(w.x11, width, height)
	case .Wayland:
		wl_resize_request(w, width, height)
	}
}

// window_tick lets a backend synthesize time based events, such as keyboard
// repeat on Wayland. New events are appended to w.events.
window_tick :: proc(w: ^Window) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
	case .Wayland:
		wl_tick(w)
	}
}

// window_refresh_rate returns the current display refresh rate in Hz when the
// backend knows it, or 0 otherwise.
window_refresh_rate :: proc(w: ^Window) -> f32 {
	if w == nil {
		return 0
	}
	switch w.backend {
	case .X11:
		return 0
	case .Wayland:
		return wl_refresh_rate(w)
	}
	return 0
}

// window_swap presents the current GL framebuffer.
window_swap :: proc(w: ^Window) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_swap(w.x11)
	case .Wayland:
		wl_swap(w)
	}
}

// window_set_clipboard stores data for the CLIPBOARD (primary=false) or
// PRIMARY (primary=true) selection.
window_set_clipboard :: proc(w: ^Window, data: []u8, primary: bool) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_set_clipboard(w.x11, data, primary)
	case .Wayland:
		wl_set_clipboard(w, data, primary)
	}
}

// window_request_clipboard asks the selection owner for text. A Clipboard
// event arrives on a later pump when the data is readable.
window_request_clipboard :: proc(w: ^Window, primary: bool) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_request_clipboard(w.x11, primary)
	case .Wayland:
		wl_request_clipboard(w, primary)
	}
}

// window_take_clipboard returns bytes received from the last request. The
// slice stays valid until the next request.
window_take_clipboard :: proc(w: ^Window) -> ([]u8, bool) {
	if w == nil {
		return nil, false
	}
	switch w.backend {
	case .X11:
		return x11_take_clipboard(w.x11)
	case .Wayland:
		return wl_take_clipboard(w)
	}
	return nil, false
}

// window_set_ime_cursor tells the input method where the text cursor is, in
// window pixels. Used to place candidate windows for the IME.
window_set_ime_cursor :: proc(w: ^Window, x, y, width, height: i32) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
	case .Wayland:
		wl_set_ime_cursor(w, x, y, width, height)
	}
}

// window_pump drains pending backend events into w.events, updating the
// cached window size and serving clipboard requests internally.
window_pump :: proc(w: ^Window) {
	if w == nil {
		return
	}
	clear(&w.events)
	switch w.backend {
	case .X11:
		x11_pump(w)
	case .Wayland:
		wl_pump(w)
	}
}

// window_destroy releases the backend window and its resources.
window_destroy :: proc(w: ^Window) {
	if w == nil {
		return
	}
	switch w.backend {
	case .X11:
		x11_destroy(w.x11)
	case .Wayland:
		wl_destroy(w.wl)
	}
	delete(w.events)
	free(w)
}

// window_describe returns a short diagnostic string for the window.
window_describe :: proc(w: ^Window) -> string {
	if w == nil {
		return "window(nil)"
	}
	return fmt.tprintf("window(%s %dx%d)", window_backend(w), w.width, w.height)
}
