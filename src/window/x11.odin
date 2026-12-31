// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Native X11 window, GLX OpenGL 3.3 context, input translation, and
// clipboard selection handling.
//
// The window owns the Xlib display connection, the GLX drawable and context,
// and the X selections for CLIPBOARD and PRIMARY. Events are translated into
// a small queue consumed by the main loop; clipboard requests are served
// internally so the application only receives finished clipboard data.
// Window opacity uses _NET_WM_WINDOW_OPACITY when a compositor is present.

package window

import "core:fmt"
import "core:strings"
import gl "vendor:OpenGL"
import xlib "vendor:x11/xlib"
import sys "../sys"

// ------------------------------------------------------------ GLX ABI

GLX_RGBA               :: i32(4)
GLX_DOUBLEBUFFER       :: i32(5)
GLX_RED_SIZE           :: i32(8)
GLX_GREEN_SIZE         :: i32(9)
GLX_BLUE_SIZE          :: i32(10)
GLX_DEPTH_SIZE         :: i32(12)
GLX_X_RENDERABLE       :: i32(0x8012)
GLX_DRAWABLE_TYPE      :: i32(0x8010)
GLX_RENDER_TYPE        :: i32(0x8011)
GLX_WINDOW_BIT         :: i32(0x00000001)
GLX_RGBA_BIT           :: i32(0x00000001)
GLX_CONTEXT_MAJOR_VERSION_ARB :: i32(0x2091)
GLX_CONTEXT_MINOR_VERSION_ARB :: i32(0x2092)
GLX_CONTEXT_PROFILE_MASK_ARB  :: i32(0x9126)
GLX_CONTEXT_CORE_PROFILE_BIT_ARB :: i32(0x00000001)

Create_Context_Attribs_Proc :: #type proc "c" (
	dpy: rawptr,
	config: rawptr,
	share: rawptr,
	direct: b32,
	attribs: [^]i32,
) -> rawptr

foreign import gl_lib "system:GL"
@(default_calling_convention = "c")
foreign gl_lib {
	glXChooseFBConfig :: proc(dpy: rawptr, screen: i32, attribs: [^]i32, nelements: ^i32) -> [^]rawptr ---
	glXGetVisualFromFBConfig :: proc(dpy: rawptr, config: rawptr) -> ^xlib.XVisualInfo ---
	glXChooseVisual :: proc(dpy: rawptr, screen: i32, attribs: [^]i32) -> ^xlib.XVisualInfo ---
	glXCreateContext :: proc(dpy: rawptr, vi: ^xlib.XVisualInfo, share: rawptr, direct: b32) -> rawptr ---
	glXMakeCurrent :: proc(dpy: rawptr, drawable: xlib.XID, ctx: rawptr) -> b32 ---
	glXSwapBuffers :: proc(dpy: rawptr, drawable: xlib.XID) ---
	glXGetProcAddress :: proc(name: cstring) -> rawptr ---
	glXDestroyContext :: proc(dpy: rawptr, ctx: rawptr) ---
}

@(private = "file")
gl_proc_loader :: proc(p: rawptr, name: cstring) {
	(cast(^rawptr)p)^ = glXGetProcAddress(name)
}

// set_swap_interval sets the GLX swap interval. Doggy keeps interval 0 so a
// hidden or obscured window can never block the event loop inside a buffer
// swap; redraws are paced by the poll loop and frame dirty tracking instead.
@(private = "file")
set_swap_interval :: proc(dpy: rawptr, drawable: xlib.XID, interval: i32) {
	Swap_Interval_EXT :: #type proc "c" (dpy: rawptr, drawable: xlib.XID, interval: i32)
	Swap_Interval :: #type proc "c" (interval: i32) -> i32
	if p := glXGetProcAddress("glXSwapIntervalEXT"); p != nil {
		f := cast(Swap_Interval_EXT)p
		f(dpy, drawable, interval)
		return
	}
	if p := glXGetProcAddress("glXSwapIntervalMESA"); p != nil {
		f := cast(Swap_Interval)p
		f(interval)
		return
	}
	if p := glXGetProcAddress("glXSwapIntervalSGI"); p != nil {
		f := cast(Swap_Interval)p
		f(interval)
	}
}

// ------------------------------------------------------------ events

Mods :: struct {
	ctrl:  bool,
	shift: bool,
	alt:   bool,
	super: bool,
}

Key_Info :: struct {
	keysym:   u64,
	keycode:  u32,
	text:     [16]u8,
	text_len: int,
	mods:     Mods,
	pressed:  bool,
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
}

Event :: struct {
	kind:   Event_Kind,
	x:      i32,
	y:      i32,
	button: i32,
	mods:   Mods,
	key:    Key_Info,
	width:  i32,
	height: i32,
}

Atoms :: struct {
	wm_delete:       xlib.Atom,
	clipboard:       xlib.Atom,
	primary:         xlib.Atom,
	targets:         xlib.Atom,
	utf8_string:     xlib.Atom,
	text:            xlib.Atom,
	text_plain:      xlib.Atom,
	text_plain_utf8: xlib.Atom,
	property:        xlib.Atom,
	net_wm_name:     xlib.Atom,
	net_wm_opacity:  xlib.Atom,
}

Window :: struct {
	dpy:     ^xlib.Display,
	win:     xlib.Window,
	root:    xlib.Window,
	visual:  ^xlib.XVisualInfo,
	colormap: xlib.Colormap,
	gl_ctx:  rawptr,
	width:   i32,
	height:  i32,
	gl_ok:   bool,
	atoms:   Atoms,
	events:  [dynamic]Event,

	// Clipboard state.
	clipboard_out:     [dynamic]u8,
	clipboard_owned:   xlib.Atom,
	clipboard_in:      [dynamic]u8,
	clipboard_ready:   bool,
	clipboard_waiting: bool,

	should_close: bool,
}

@(private = "file")
make_atom :: proc(dpy: ^xlib.Display, name: cstring) -> xlib.Atom {
	return xlib.InternAtom(dpy, name, false)
}

@(private = "file")
ev_mask :: proc() -> xlib.EventMask {
	return xlib.EventMask{
		.KeyPress,
		.KeyRelease,
		.ButtonPress,
		.ButtonRelease,
		.PointerMotion,
		.Exposure,
		.StructureNotify,
		.FocusChange,
		.PropertyChange,
	}
}

// on_x_error swallows asynchronous X errors such as a clipboard requestor
// window disappearing before its selection reply is written. The default
// Xlib handler would terminate the whole terminal.
@(private = "file")
on_x_error :: proc "c" (dpy: ^xlib.Display, ev: ^xlib.XErrorEvent) -> i32 {
	return 0
}

// window_create opens the default X display, creates a window with a GLX
// visual, makes an OpenGL 3.3 core context current, loads the GL entry
// points, and maps the window. width and height are in pixels.
window_create :: proc(width, height: i32, title: string) -> (w: ^Window, err: string) {
	xlib.SetErrorHandler(on_x_error)
	dpy := xlib.OpenDisplay(nil)
	if dpy == nil {
		return nil, "cannot open X display"
	}
	screen := xlib.DefaultScreen(dpy)
	root := xlib.RootWindow(dpy, screen)

	// Pick an RGBA double buffered framebuffer config. Fall back to a plain
	// GLX visual if FBConfig selection fails.
	fb_attribs := [?]i32{
		GLX_X_RENDERABLE, 1,
		GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT,
		GLX_RENDER_TYPE, GLX_RGBA_BIT,
		GLX_DOUBLEBUFFER, 1,
		GLX_RED_SIZE, 8,
		GLX_GREEN_SIZE, 8,
		GLX_BLUE_SIZE, 8,
		GLX_DEPTH_SIZE, 24,
		0,
	}
	fb_config: rawptr = nil
	n_fb: i32
	configs := glXChooseFBConfig(dpy, screen, &fb_attribs[0], &n_fb)
	vi: ^xlib.XVisualInfo
	if configs != nil && n_fb > 0 {
		fb_config = configs[0]
		vi = glXGetVisualFromFBConfig(dpy, fb_config)
	}
	if vi == nil {
		visual_attribs := [?]i32{
			GLX_RGBA, GLX_DOUBLEBUFFER,
			GLX_RED_SIZE, 8, GLX_GREEN_SIZE, 8, GLX_BLUE_SIZE, 8,
			GLX_DEPTH_SIZE, 24, 0,
		}
		vi = glXChooseVisual(dpy, screen, &visual_attribs[0])
	}
	if vi == nil {
		xlib.CloseDisplay(dpy)
		return nil, "no GLX visual available"
	}
	colormap := xlib.CreateColormap(dpy, root, vi.visual, .AllocNone)
	attrs: xlib.XSetWindowAttributes
	attrs.colormap = colormap
	attrs.border_pixel = 0
	attrs.background_pixel = 0
	attrs.event_mask = ev_mask()
	mask := xlib.WindowAttributeMask{.CWEventMask, .CWColormap, .CWBorderPixel}
	win := xlib.CreateWindow(
		dpy, root, 0, 0, u32(max(width, 1)), u32(max(height, 1)), 0,
		vi.depth, .InputOutput, vi.visual, mask, &attrs,
	)
	if win == 0 {
		xlib.CloseDisplay(dpy)
		return nil, "XCreateWindow failed"
	}

	w = new(Window)
	w.dpy = dpy
	w.win = win
	w.root = root
	w.visual = vi
	w.colormap = colormap
	w.width = max(width, 1)
	w.height = max(height, 1)

	w.atoms.wm_delete = make_atom(dpy, "WM_DELETE_WINDOW")
	w.atoms.clipboard = make_atom(dpy, "CLIPBOARD")
	w.atoms.primary = make_atom(dpy, "PRIMARY")
	w.atoms.targets = make_atom(dpy, "TARGETS")
	w.atoms.utf8_string = make_atom(dpy, "UTF8_STRING")
	w.atoms.text = make_atom(dpy, "TEXT")
	w.atoms.text_plain = make_atom(dpy, "text/plain")
	w.atoms.text_plain_utf8 = make_atom(dpy, "text/plain;charset=utf-8")
	w.atoms.property = make_atom(dpy, "DOGGY_SELECTION")
	w.atoms.net_wm_name = make_atom(dpy, "_NET_WM_NAME")
	w.atoms.net_wm_opacity = make_atom(dpy, "_NET_WM_WINDOW_OPACITY")

	protocols := [1]xlib.Atom{w.atoms.wm_delete}
	xlib.SetWMProtocols(dpy, win, &protocols[0], 1)
	// Window identity for taskbars, tiling rules, and compositors.
	class_hint := xlib.XClassHint{res_name = "doggy", res_class = "Doggy"}
	xlib.SetClassHint(dpy, win, &class_hint)
	size_hints := xlib.XSizeHints{}
	size_hints.flags = {.PMinSize}
	size_hints.min_width = 160
	size_hints.min_height = 100
	xlib.SetWMNormalHints(dpy, win, &size_hints)
	pid_atom := make_atom(dpy, "_NET_WM_PID")
	pid_value := u64(sys.getpid())
	xlib.ChangeProperty(dpy, win, pid_atom, 6, 32, xlib.PropModeReplace, &pid_value, 1)
	window_set_title(w, title)

	// GLX context: try a 3.3 core profile through the ARB entry point, then
	// fall back to a legacy GLX context.
	ctx: rawptr = nil
	if fb_config != nil {
		p := glXGetProcAddress("glXCreateContextAttribsARB")
		if p != nil {
			create_arb := cast(Create_Context_Attribs_Proc)p
			ctx_attribs := [?]i32{
				GLX_CONTEXT_MAJOR_VERSION_ARB, 3,
				GLX_CONTEXT_MINOR_VERSION_ARB, 3,
				GLX_CONTEXT_PROFILE_MASK_ARB, GLX_CONTEXT_CORE_PROFILE_BIT_ARB,
				0,
			}
			ctx = create_arb(rawptr(dpy), fb_config, nil, true, &ctx_attribs[0])
		}
	}
	if ctx == nil {
		ctx = glXCreateContext(rawptr(dpy), vi, nil, true)
	}
	if ctx == nil {
		xlib.DestroyWindow(dpy, win)
		xlib.CloseDisplay(dpy)
		return nil, "cannot create GLX context"
	}
	w.gl_ctx = ctx
	if !glXMakeCurrent(rawptr(dpy), xlib.XID(win), ctx) {
		xlib.DestroyWindow(dpy, win)
		xlib.CloseDisplay(dpy)
		return nil, "glXMakeCurrent failed"
	}
	gl.load_up_to(3, 3, gl_proc_loader)
	set_swap_interval(rawptr(dpy), xlib.XID(win), 0)
	w.gl_ok = true

	xlib.MapWindow(dpy, win)
	xlib.Flush(dpy)
	return w, ""
}

// window_fd returns the X connection descriptor for poll().
window_fd :: proc(w: ^Window) -> i32 {
	return xlib.ConnectionNumber(w.dpy)
}

// window_set_title updates WM_NAME and the UTF-8 _NET_WM_NAME property.
window_set_title :: proc(w: ^Window, title: string) {
	if w == nil || w.dpy == nil {
		return
	}
	ctitle := strings.clone_to_cstring(title)
	xlib.StoreName(w.dpy, w.win, ctitle)
	utf8 := w.atoms.utf8_string
	if utf8 == 0 {
		utf8 = make_atom(w.dpy, "UTF8_STRING")
	}
	bytes := transmute([]u8)title
	if len(bytes) > 0 {
		xlib.ChangeProperty(
			w.dpy, w.win, w.atoms.net_wm_name, utf8, 8,
			xlib.PropModeReplace, raw_data(bytes), i32(len(bytes)),
		)
	}
	xlib.Flush(w.dpy)
}

// window_set_opacity applies an opacity value in [0, 1] using the EWMH
// _NET_WM_WINDOW_OPACITY property. Compositors that ignore it show the
// window opaque.
window_set_opacity :: proc(w: ^Window, opacity: f32) {
	if w == nil || w.dpy == nil {
		return
	}
	value := u64(clamp(opacity, 0.0, 1.0) * 0xFFFFFFFF)
	xlib.ChangeProperty(
		w.dpy, w.win, w.atoms.net_wm_opacity, 6, // XA_CARDINAL = 6
		32, xlib.PropModeReplace, &value, 1,
	)
	xlib.Flush(w.dpy)
}

// window_resize asks the window manager to resize the window.
window_resize_request :: proc(w: ^Window, width, height: i32) {
	if w == nil || w.dpy == nil {
		return
	}
	xlib.ResizeWindow(w.dpy, w.win, u32(max(width, 1)), u32(max(height, 1)))
	xlib.Flush(w.dpy)
}

// window_swap presents the current GL framebuffer.
window_swap :: proc(w: ^Window) {
	if w == nil || w.gl_ctx == nil {
		return
	}
	glXSwapBuffers(rawptr(w.dpy), xlib.XID(w.win))
}

@(private = "file")
mods_from_state :: proc(state: xlib.InputMask) -> Mods {
	return Mods{
		ctrl  = .ControlMask in state,
		shift = .ShiftMask in state,
		alt   = .Mod1Mask in state,
		super = .Mod4Mask in state,
	}
}

@(private = "file")
encode_utf8 :: proc(out: []u8, count: ^int, cp: u32) {
	n := count^
	if cp < 0x80 {
		if n < len(out) { out[n] = u8(cp); count^ = n + 1 }
	} else if cp < 0x800 {
		if n + 1 < len(out) {
			out[n] = u8(0xC0 | (cp >> 6))
			out[n + 1] = u8(0x80 | (cp & 0x3F))
			count^ = n + 2
		}
	} else if cp < 0x10000 {
		if n + 2 < len(out) {
			out[n] = u8(0xE0 | (cp >> 12))
			out[n + 1] = u8(0x80 | ((cp >> 6) & 0x3F))
			out[n + 2] = u8(0x80 | (cp & 0x3F))
			count^ = n + 3
		}
	} else {
		if n + 3 < len(out) {
			out[n] = u8(0xF0 | (cp >> 18))
			out[n + 1] = u8(0x80 | ((cp >> 12) & 0x3F))
			out[n + 2] = u8(0x80 | ((cp >> 6) & 0x3F))
			out[n + 3] = u8(0x80 | (cp & 0x3F))
			count^ = n + 4
		}
	}
}

// translate_key builds a Key_Info from an X key event. Printable text comes
// from XLookupString (Latin-1 promoted to UTF-8); Unicode keysyms in the
// 0x01000000 range are converted directly.
@(private = "file")
translate_key :: proc(ev: ^xlib.XKeyEvent, pressed: bool) -> Key_Info {
	ks: xlib.KeySym
	status: xlib.XComposeStatus
	tmp: [32]u8
	n := xlib.LookupString(ev, &tmp[0], i32(len(tmp)), &ks, &status)
	info := Key_Info{
		keysym   = u64(ks),
		keycode  = ev.keycode,
		mods     = mods_from_state(ev.state),
		pressed  = pressed,
	}
	ksv := u64(ks)
	if ksv >= 0x01000000 && ksv <= 0x0110FFFF {
		cp := u32(ksv - 0x01000000)
		encode_utf8(info.text[:], &info.text_len, cp)
	} else if n > 0 {
		for i in 0 ..< int(n) {
			b := tmp[i]
			if b < 0x80 {
				if info.text_len < len(info.text) {
					info.text[info.text_len] = b
					info.text_len += 1
				}
			} else {
				encode_utf8(info.text[:], &info.text_len, u32(b))
			}
		}
	} else if ksv >= 0x20 && ksv < 0x80 {
		encode_utf8(info.text[:], &info.text_len, u32(ksv))
	}
	return info
}

// ------------------------------------------------------------ clipboard

// window_set_clipboard takes ownership of CLIPBOARD (primary=false) or
// PRIMARY (primary=true) and stores a copy of data to serve to requestors.
window_set_clipboard :: proc(w: ^Window, data: []u8, primary: bool) {
	if w == nil || w.dpy == nil {
		return
	}
	clear(&w.clipboard_out)
	for b in data {
		append(&w.clipboard_out, b)
	}
	sel := w.atoms.primary if primary else w.atoms.clipboard
	w.clipboard_owned = sel
	xlib.SetSelectionOwner(w.dpy, sel, w.win, xlib.Time(xlib.CurrentTime))
	xlib.Flush(w.dpy)
}

// window_request_clipboard asks the current selection owner for UTF-8 text.
// A Clipboard event arrives later when the data is readable.
window_request_clipboard :: proc(w: ^Window, primary: bool) {
	if w == nil || w.dpy == nil {
		return
	}
	sel := w.atoms.primary if primary else w.atoms.clipboard
	w.clipboard_waiting = true
	w.clipboard_ready = false
	xlib.ConvertSelection(
		w.dpy, sel, w.atoms.utf8_string, w.atoms.property,
		w.win, xlib.Time(xlib.CurrentTime),
	)
	xlib.Flush(w.dpy)
}

// window_take_clipboard returns the clipboard bytes received from the last
// request. The slice stays valid until the next request.
window_take_clipboard :: proc(w: ^Window) -> ([]u8, bool) {
	if w == nil || !w.clipboard_ready {
		return nil, false
	}
	w.clipboard_ready = false
	return w.clipboard_in[:], true
}

@(private = "file")
handle_selection_request :: proc(w: ^Window, ev: ^xlib.XSelectionRequestEvent) {
	property := ev.property
	if property == 0 {
		property = ev.target
	}
	data := w.clipboard_out[:]
	served := false
	if ev.target == w.atoms.targets {
		targets := [5]xlib.Atom{
			w.atoms.targets,
			w.atoms.utf8_string,
			w.atoms.text_plain_utf8,
			w.atoms.text_plain,
			w.atoms.text,
		}
		xlib.ChangeProperty(
			w.dpy, ev.requestor, property, w.atoms.targets, 32,
			xlib.PropModeReplace, &targets[0], i32(len(targets)),
		)
		served = true
	} else if ev.target == w.atoms.utf8_string || ev.target == w.atoms.text_plain_utf8 ||
	          ev.target == w.atoms.text_plain || ev.target == w.atoms.text ||
	          ev.target == w.atoms.clipboard {
		if len(data) > 0 {
			xlib.ChangeProperty(
				w.dpy, ev.requestor, property, ev.target, 8,
				xlib.PropModeReplace, raw_data(data), i32(len(data)),
			)
		}
		served = true
	}
	if !served {
		property = 0
	}
	notify: xlib.XEvent
	notify.xselection.type = .SelectionNotify
	notify.xselection.display = w.dpy
	notify.xselection.requestor = ev.requestor
	notify.xselection.selection = ev.selection
	notify.xselection.target = ev.target
	notify.xselection.property = property
	notify.xselection.time = ev.time
	xlib.SendEvent(w.dpy, ev.requestor, false, xlib.EventMask{}, &notify)
	xlib.Flush(w.dpy)
}

@(private = "file")
handle_selection_notify :: proc(w: ^Window, ev: ^xlib.XSelectionEvent) {
	if !w.clipboard_waiting {
		return
	}
	w.clipboard_waiting = false
	if ev.property == 0 {
		return
	}
	act_type: xlib.Atom
	act_format: i32
	nitems: uint
	bytes_after: uint
	prop: rawptr
	status := xlib.GetWindowProperty(
		w.dpy, w.win, ev.property, 0, 1024 * 1024, true,
		xlib.Atom(0), &act_type, &act_format, &nitems, &bytes_after, &prop,
	)
	if status != 0 || prop == nil {
		return
	}
	defer xlib.Free(prop)
	clear(&w.clipboard_in)
	if act_format == 8 {
		src := cast([^]u8)prop
		for i in 0 ..< int(nitems) {
			append(&w.clipboard_in, src[i])
		}
		w.clipboard_ready = true
	}
}

// ------------------------------------------------------------ event pump

// window_pump drains all pending X events into w.events, updating cached
// window size and serving clipboard requests internally.
window_pump :: proc(w: ^Window) {
	if w == nil || w.dpy == nil {
		return
	}
	clear(&w.events)
	ev: xlib.XEvent
	for xlib.Pending(w.dpy) > 0 {
		xlib.NextEvent(w.dpy, &ev)
		#partial switch ev.type {
		case .KeyPress:
			info := translate_key(&ev.xkey, true)
			append(&w.events, Event{kind = .Key, key = info, mods = info.mods})
		case .KeyRelease:
			info := translate_key(&ev.xkey, false)
			append(&w.events, Event{kind = .Key, key = info, mods = info.mods})
		case .ButtonPress:
			b := &ev.xbutton
			mods := mods_from_state(b.state)
			#partial switch b.button {
			case .Button4:
				append(&w.events, Event{kind = .Wheel, x = b.x, y = b.y, button = 4, mods = mods})
			case .Button5:
				append(&w.events, Event{kind = .Wheel, x = b.x, y = b.y, button = 5, mods = mods})
			case:
				append(&w.events, Event{kind = .Mouse_Down, x = b.x, y = b.y, button = i32(b.button), mods = mods})
			}
		case .ButtonRelease:
			b := &ev.xbutton
			mods := mods_from_state(b.state)
			if b.button == .Button1 || b.button == .Button2 || b.button == .Button3 {
				append(&w.events, Event{kind = .Mouse_Up, x = b.x, y = b.y, button = i32(b.button), mods = mods})
			}
		case .MotionNotify:
			m := &ev.xmotion
			append(&w.events, Event{
				kind = .Mouse_Motion,
				x = m.x,
				y = m.y,
				mods = mods_from_state(m.state),
			})
		case .ConfigureNotify:
			c := &ev.xconfigure
			if c.width != w.width || c.height != w.height {
				w.width = c.width
				w.height = c.height
				append(&w.events, Event{kind = .Resize, width = c.width, height = c.height})
			}
		case .FocusIn:
			append(&w.events, Event{kind = .Focus_In})
		case .FocusOut:
			append(&w.events, Event{kind = .Focus_Out})
		case .Expose:
			append(&w.events, Event{kind = .Expose})
		case .ClientMessage:
			c := &ev.xclient
			if xlib.Atom(c.data.l[0]) == w.atoms.wm_delete {
				w.should_close = true
				append(&w.events, Event{kind = .Close})
			}
		case .SelectionRequest:
			handle_selection_request(w, &ev.xselectionrequest)
		case .SelectionNotify:
			handle_selection_notify(w, &ev.xselection)
			if w.clipboard_ready {
				append(&w.events, Event{kind = .Clipboard})
			}
		case .MappingNotify:
			xlib.RefreshKeyboardMapping(&ev.xmapping)
		}
	}
}

// window_destroy releases the GLX context, window, and display connection.
window_destroy :: proc(w: ^Window) {
	if w == nil {
		return
	}
	if w.gl_ctx != nil {
		glXMakeCurrent(rawptr(w.dpy), xlib.XID(0), nil)
		glXDestroyContext(rawptr(w.dpy), w.gl_ctx)
		w.gl_ctx = nil
	}
	if w.dpy != nil {
		if w.win != 0 {
			xlib.DestroyWindow(w.dpy, w.win)
		}
		xlib.CloseDisplay(w.dpy)
		w.dpy = nil
	}
	delete(w.events)
	delete(w.clipboard_out)
	delete(w.clipboard_in)
	free(w)
}

// describe_state returns a short diagnostic string for the window.
window_describe :: proc(w: ^Window) -> string {
	if w == nil {
		return "window(nil)"
	}
	return fmt.tprintf("window(%dx%d)", w.width, w.height)
}
