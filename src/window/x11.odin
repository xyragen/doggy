// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Native X11 window, GLX OpenGL 3.3 context, input translation, XIM input
// method support, and clipboard selection handling.
//
// The window owns the Xlib display connection, the GLX drawable and context,
// the XIM input context, and the X selections for CLIPBOARD and PRIMARY.
// Events are translated into a small queue consumed by the main loop;
// clipboard requests are served internally so the application only receives
// finished clipboard data. Window opacity uses _NET_WM_WINDOW_OPACITY when a
// compositor is present.

package window

import "core:strings"
import gl "vendor:OpenGL"
import xlib "vendor:x11/xlib"
import sys "../sys"

foreign import x11_extra "system:X11"
@(default_calling_convention = "c")
foreign x11_extra {
	@(link_name = "XDestroyIC")
	destroy_ic :: proc(ic: xlib.XIC) ---
	@(link_name = "XCloseIM")
	close_im :: proc(im: xlib.XIM) ---
	@(link_name = "XFree")
	x_free :: proc(data: rawptr) ---
}

// XIM preedit callback attributes and style. The vendored xlib only declares
// the Nothing style, so the callback style constants are defined here.
XIMPreeditCallbacks :: 0x0002
XNPreeditStartCallback: cstring : "preeditStartCallback"
XNPreeditDoneCallback:  cstring : "preeditDoneCallback"
XNPreeditDrawCallback:  cstring : "preeditDrawCallback"
XNPreeditCaretCallback: cstring : "preeditCaretCallback"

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
	net_wm_state:    xlib.Atom,
	state_max_horz:  xlib.Atom,
	state_max_vert:  xlib.Atom,
	state_fullscreen: xlib.Atom,
	net_wm_moveresize: xlib.Atom,
	motif_wm_hints:  xlib.Atom,
}

X11_Window :: struct {
	dpy:      ^xlib.Display,
	win:      xlib.Window,
	root:     xlib.Window,
	visual:   ^xlib.XVisualInfo,
	colormap: xlib.Colormap,
	screen:   i32,
	gl_ctx:   rawptr,
	gl_ok:    bool,
	atoms:    Atoms,

	// Input method state. ic is nil when XIM is unavailable and input falls
	// back to plain XLookupString translation. With preedit callbacks, XIM
	// reports composition text through preedit and Draw, which is converted
	// to a UTF-8 Ime_Preedit event on the next pump.
	im: xlib.XIM,
	ic: xlib.XIC,
	preedit:       [256]u8,
	preedit_len:   int,
	preedit_dirty: bool,

	// X11 auto repeat arrives as KeyRelease followed by KeyPress with the
	// same keycode and timestamp. The release is held until the next event
	// so the pair can be reported as one repeat instead.
	pending_release:     bool,
	pending_release_ev:  xlib.XKeyEvent,

	// Clipboard state.
	clipboard_out:     [dynamic]u8,
	clipboard_owned:   xlib.Atom,
	clipboard_in:      [dynamic]u8,
	clipboard_ready:   bool,
	clipboard_waiting: bool,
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

// x11_create opens the default X display, creates a window with a GLX
// visual, makes an OpenGL 3.3 core context current, loads the GL entry
// points, sets up XIM when an input method is available, and maps the
// window. The requested size comes from w.width and w.height. Returns "" on
// success or an error string.
x11_create :: proc(w: ^Window, title: string) -> string {
	width := w.width
	height := w.height
	xlib.SetErrorHandler(on_x_error)
	dpy := xlib.OpenDisplay(nil)
	if dpy == nil {
		return "cannot open X display"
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
		return "no GLX visual available"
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
		return "XCreateWindow failed"
	}

	xw := new(X11_Window)
	xw.dpy = dpy
	xw.win = win
	xw.root = root
	xw.screen = screen
	xw.visual = vi
	xw.colormap = colormap

	xw.atoms.wm_delete = make_atom(dpy, "WM_DELETE_WINDOW")
	xw.atoms.clipboard = make_atom(dpy, "CLIPBOARD")
	xw.atoms.primary = make_atom(dpy, "PRIMARY")
	xw.atoms.targets = make_atom(dpy, "TARGETS")
	xw.atoms.utf8_string = make_atom(dpy, "UTF8_STRING")
	xw.atoms.text = make_atom(dpy, "TEXT")
	xw.atoms.text_plain = make_atom(dpy, "text/plain")
	xw.atoms.text_plain_utf8 = make_atom(dpy, "text/plain;charset=utf-8")
	xw.atoms.property = make_atom(dpy, "DOGGY_SELECTION")
	xw.atoms.net_wm_name = make_atom(dpy, "_NET_WM_NAME")
	xw.atoms.net_wm_opacity = make_atom(dpy, "_NET_WM_WINDOW_OPACITY")
	xw.atoms.net_wm_state = make_atom(dpy, "_NET_WM_STATE")
	xw.atoms.state_max_horz = make_atom(dpy, "_NET_WM_STATE_MAXIMIZED_HORZ")
	xw.atoms.state_max_vert = make_atom(dpy, "_NET_WM_STATE_MAXIMIZED_VERT")
	xw.atoms.state_fullscreen = make_atom(dpy, "_NET_WM_STATE_FULLSCREEN")
	xw.atoms.net_wm_moveresize = make_atom(dpy, "_NET_WM_MOVERESIZE")
	xw.atoms.motif_wm_hints = make_atom(dpy, "_MOTIF_WM_HINTS")

	protocols := [1]xlib.Atom{xw.atoms.wm_delete}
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
	x11_set_title(xw, title)

	// Input method setup. XIM supplies preedit through callbacks and committed
	// text through Xutf8LookupString when a locale input method exists;
	// otherwise keys fall back to plain XLookupString translation.
	sys.setlocale(sys.LC_ALL, "")
	xlib.SetLocaleModifiers("")
	if im := xlib.OpenIM(dpy, nil, nil, nil); im != nil {
		start_cb := xlib.XIMCallback{client_data = rawptr(xw), callback = x11_ime_preedit_start}
		done_cb := xlib.XIMCallback{client_data = rawptr(xw), callback = x11_ime_preedit_done}
		draw_cb := xlib.XIMCallback{client_data = rawptr(xw), callback = x11_ime_preedit_draw}
		caret_cb := xlib.XIMCallback{client_data = rawptr(xw), callback = x11_ime_preedit_caret}
		preedit_attrs := xlib.VaCreateNestedList(
			0,
			XNPreeditStartCallback, &start_cb,
			XNPreeditDoneCallback, &done_cb,
			XNPreeditDrawCallback, &draw_cb,
			XNPreeditCaretCallback, &caret_cb,
			rawptr(nil),
		)
		ic := xlib.CreateIC(
			im,
			cstring("inputStyle"), uintptr(XIMPreeditCallbacks | xlib.XIMStatusNothing),
			cstring("clientWindow"), uintptr(win),
			cstring("focusWindow"), uintptr(win),
			cstring("preeditAttributes"), preedit_attrs,
			nil,
		)
		if preedit_attrs != nil {
			x_free(rawptr(preedit_attrs))
		}
		if ic == nil {
			// Fall back to an input method with its own preedit window.
			ic = xlib.CreateIC(
				im,
				cstring("inputStyle"), uintptr(xlib.XIMPreeditNothing | xlib.XIMStatusNothing),
				cstring("clientWindow"), uintptr(win),
				cstring("focusWindow"), uintptr(win),
				nil,
			)
		}
		if ic != nil {
			xw.im = im
			xw.ic = ic
		}
	}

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
		if xw.ic != nil {
			destroy_ic(xw.ic)
		}
		if xw.im != nil {
			close_im(xw.im)
		}
		xlib.DestroyWindow(dpy, win)
		xlib.CloseDisplay(dpy)
		free(xw)
		return "cannot create GLX context"
	}
	xw.gl_ctx = ctx
	if !glXMakeCurrent(rawptr(dpy), xlib.XID(win), ctx) {
		if xw.ic != nil {
			destroy_ic(xw.ic)
		}
		if xw.im != nil {
			close_im(xw.im)
		}
		xlib.DestroyWindow(dpy, win)
		xlib.CloseDisplay(dpy)
		free(xw)
		return "glXMakeCurrent failed"
	}
	gl.load_up_to(3, 3, gl_proc_loader)
	set_swap_interval(rawptr(dpy), xlib.XID(win), 0)
	xw.gl_ok = true

	w.x11 = xw
	xlib.MapWindow(dpy, win)
	xlib.Flush(dpy)
	return ""
}

// x11_fd returns the X connection descriptor for poll().
x11_fd :: proc(w: ^X11_Window) -> i32 {
	return xlib.ConnectionNumber(w.dpy)
}

// x11_set_title updates WM_NAME and the UTF-8 _NET_WM_NAME property.
x11_set_title :: proc(w: ^X11_Window, title: string) {
	if w == nil || w.dpy == nil {
		return
	}
	ctitle := strings.clone_to_cstring(title)
	defer delete(ctitle)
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

// x11_set_opacity applies an opacity value in [0, 1] using the EWMH
// _NET_WM_WINDOW_OPACITY property. Compositors that ignore it show the
// window opaque.
x11_set_opacity :: proc(w: ^X11_Window, opacity: f32) {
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

// x11_set_decorations sets the Motif window manager hints decoration flag.
// Window managers that honor _MOTIF_WM_HINTS turn client decorations on or
// off immediately; others keep their own policy.
x11_set_decorations :: proc(w: ^X11_Window, enabled: bool) {
	if w == nil || w.dpy == nil {
		return
	}
	hints: [5]u64
	hints[0] = 2 // MWM_HINTS_DECORATIONS
	hints[2] = 1 if enabled else 0
	xlib.ChangeProperty(
		w.dpy, w.win, w.atoms.motif_wm_hints, w.atoms.motif_wm_hints,
		32, xlib.PropModeReplace, &hints[0], 5,
	)
	xlib.Flush(w.dpy)
}

@(private = "file")
x11_send_root_message :: proc(w: ^X11_Window, win: xlib.Window, msg_type: xlib.Atom, l0, l1, l2, l3, l4: int) {
	ev: xlib.XEvent
	ev.xclient.type = .ClientMessage
	ev.xclient.display = w.dpy
	ev.xclient.window = win
	ev.xclient.message_type = msg_type
	ev.xclient.format = 32
	ev.xclient.data.l[0] = l0
	ev.xclient.data.l[1] = l1
	ev.xclient.data.l[2] = l2
	ev.xclient.data.l[3] = l3
	ev.xclient.data.l[4] = l4
	xlib.SendEvent(w.dpy, w.root, false, xlib.EventMask{.SubstructureRedirect, .SubstructureNotify}, &ev)
	xlib.Flush(w.dpy)
}

// x11_window_control sends EWMH window state and move resize requests to the
// window manager. Minimize uses XIconifyWindow. Unsupported operations are
// harmless no ops when no EWMH window manager is running.
x11_window_control :: proc(w: ^X11_Window, action: Window_Control) {
	if w == nil || w.dpy == nil {
		return
	}
	switch action {
	case .Minimize:
		xlib.IconifyWindow(w.dpy, w.win, w.screen)
		xlib.Flush(w.dpy)
	case .Maximize:
		x11_send_root_message(w, w.win, w.atoms.net_wm_state, 1, int(w.atoms.state_max_horz), int(w.atoms.state_max_vert), 1, 0)
	case .Unmaximize:
		x11_send_root_message(w, w.win, w.atoms.net_wm_state, 0, int(w.atoms.state_max_horz), int(w.atoms.state_max_vert), 1, 0)
	case .Toggle_Maximize:
		x11_send_root_message(w, w.win, w.atoms.net_wm_state, 2, int(w.atoms.state_max_horz), int(w.atoms.state_max_vert), 1, 0)
	case .Fullscreen:
		x11_send_root_message(w, w.win, w.atoms.net_wm_state, 1, int(w.atoms.state_fullscreen), 0, 1, 0)
	case .Unfullscreen:
		x11_send_root_message(w, w.win, w.atoms.net_wm_state, 0, int(w.atoms.state_fullscreen), 0, 1, 0)
	case .Toggle_Fullscreen:
		x11_send_root_message(w, w.win, w.atoms.net_wm_state, 2, int(w.atoms.state_fullscreen), 0, 1, 0)
	case .Move, .Resize:
		root_ret, child_ret: xlib.Window
		root_x, root_y, win_x, win_y: i32
		mask: xlib.KeyMask
		xlib.QueryPointer(w.dpy, w.win, &root_ret, &child_ret, &root_x, &root_y, &win_x, &win_y, &mask)
		direction := 8 if action == .Move else 4
		x11_send_root_message(w, w.win, w.atoms.net_wm_moveresize, int(root_x), int(root_y), direction, 1, 1)
	}
}

// x11_resize_request asks the window manager to resize the window.
x11_resize_request :: proc(w: ^X11_Window, width, height: i32) {
	if w == nil || w.dpy == nil {
		return
	}
	xlib.ResizeWindow(w.dpy, w.win, u32(max(width, 1)), u32(max(height, 1)))
	xlib.Flush(w.dpy)
}

// x11_swap presents the current GL framebuffer.
x11_swap :: proc(w: ^X11_Window) {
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

// x11_ime_preedit_start clears the preedit buffer when composition begins.
@(private = "file")
x11_ime_preedit_start :: proc "c" (xim: xlib.XIM, client_data: rawptr, call_data: rawptr) {
	w := cast(^X11_Window)client_data
	if w == nil {
		return
	}
	w.preedit_len = 0
	w.preedit_dirty = true
}

// x11_ime_preedit_done clears the preedit buffer when composition ends.
@(private = "file")
x11_ime_preedit_done :: proc "c" (xim: xlib.XIM, client_data: rawptr, call_data: rawptr) {
	w := cast(^X11_Window)client_data
	if w == nil {
		return
	}
	w.preedit_len = 0
	w.preedit_dirty = true
}

@(private = "file")
keysym_to_cp :: proc "contextless" (ks: u64) -> u32 {
	if ks >= 0x01000000 && ks <= 0x0110FFFF {
		return u32(ks - 0x01000000)
	}
	if (ks >= 0x20 && ks <= 0x7E) || (ks >= 0xA0 && ks <= 0xFF) {
		return u32(ks)
	}
	return 0
}

@(private = "file")
preedit_char_to_byte :: proc "contextless" (buf: []u8, char_idx: int) -> int {
	if char_idx <= 0 {
		return 0
	}
	i := 0
	chars := 0
	for i < len(buf) && chars < char_idx {
		b := buf[i]
		i += 1
		if b >= 0xF0 {
			i += 3
		} else if b >= 0xE0 {
			i += 2
		} else if b >= 0xC0 {
			i += 1
		}
		chars += 1
	}
	return min(i, len(buf))
}

// x11_ime_preedit_draw applies one XIM preedit edit to the UTF-8 buffer. The
// edit range is in characters, matching the XIM callback protocol, while the
// replacement text may be UTF-8 bytes or wide characters.
@(private = "file")
x11_ime_preedit_draw :: proc "c" (xim: xlib.XIM, client_data: rawptr, call_data: rawptr) {
	w := cast(^X11_Window)client_data
	if w == nil || call_data == nil {
		return
	}
	d := cast(^xlib.XIMPreeditDrawCallbackStruct)call_data
	old := w.preedit[:w.preedit_len]
	start := preedit_char_to_byte(old, int(d.chg_first))
	end := preedit_char_to_byte(old, int(d.chg_first) + max(int(d.chg_length), 0))
	insert: [512]u8
	insert_len := 0
	if d.text != nil {
		t := d.text
		n := int(t.length)
		if t.encoding_is_wchar {
			if t.string.wide_char != nil {
				for i in 0 ..< min(n, 64) {
					cp := u32(t.string.wide_char[i])
					if cp < 0x80 {
						insert[insert_len] = u8(cp)
						insert_len += 1
					} else if cp < 0x800 && insert_len + 2 <= len(insert) {
						insert[insert_len] = u8(0xC0 | (cp >> 6))
						insert[insert_len + 1] = u8(0x80 | (cp & 0x3F))
						insert_len += 2
					} else if cp < 0x10000 && insert_len + 3 <= len(insert) {
						insert[insert_len] = u8(0xE0 | (cp >> 12))
						insert[insert_len + 1] = u8(0x80 | ((cp >> 6) & 0x3F))
						insert[insert_len + 2] = u8(0x80 | (cp & 0x3F))
						insert_len += 3
					} else if insert_len + 4 <= len(insert) {
						insert[insert_len] = u8(0xF0 | (cp >> 18))
						insert[insert_len + 1] = u8(0x80 | ((cp >> 12) & 0x3F))
						insert[insert_len + 2] = u8(0x80 | ((cp >> 6) & 0x3F))
						insert[insert_len + 3] = u8(0x80 | (cp & 0x3F))
						insert_len += 4
					}
				}
			}
		} else if t.string.multi_byte != nil && n > 0 {
			n = min(n, len(insert))
			for i in 0 ..< n {
				insert[i] = t.string.multi_byte[i]
			}
			insert_len = n
		}
	}
	next: [256]u8
	next_len := 0
	truncated := false
	take := min(start, len(next))
	for i in 0 ..< take {
		next[i] = old[i]
	}
	next_len = take
	for i in 0 ..< insert_len {
		if next_len >= len(next) {
			truncated = true
			break
		}
		next[next_len] = insert[i]
		next_len += 1
	}
	if end < len(old) {
		for i in end ..< len(old) {
			if next_len >= len(next) {
				truncated = true
				break
			}
			next[next_len] = old[i]
			next_len += 1
		}
	}
	if truncated {
		// Drop only a partial UTF-8 sequence at the truncation point.
		cut := next_len
		pos := cut
		for pos > 0 && (next[pos - 1] & 0xC0) == 0x80 {
			pos -= 1
		}
		if pos > 0 {
			lead := next[pos - 1]
			expected := 1
			if (lead & 0xF8) == 0xF0 {
				expected = 4
			} else if (lead & 0xF0) == 0xE0 {
				expected = 3
			} else if (lead & 0xE0) == 0xC0 {
				expected = 2
			}
			if cut - (pos - 1) < expected {
				cut = pos - 1
			}
		}
		next_len = cut
	}
	w.preedit_len = next_len
	for i in 0 ..< next_len {
		w.preedit[i] = next[i]
	}
	w.preedit_dirty = true
}

@(private = "file")
x11_ime_preedit_caret :: proc "c" (xim: xlib.XIM, client_data: rawptr, call_data: rawptr) {
	if call_data == nil {
		return
	}
	d := cast(^xlib.XIMPreeditCaretCallbackStruct)call_data
	// Keep the caret at the end of the preedit string.
	d.position = 0
	d.direction = .XIMDontChang
	d.style = .XIMIsInvisible
}

// translate_key builds a Key_Info from an X key event. With an XIM input
// context, composed text comes from Xutf8LookupString as ready UTF-8 and
// LookupChars status marks committed composition text; without one,
// XLookupString provides Latin-1 text that is promoted to UTF-8. Unicode
// keysyms in the 0x01000000 range are converted directly.
@(private = "file")
translate_key :: proc(w: ^X11_Window, ev: ^xlib.XKeyEvent, pressed: bool) -> (info: Key_Info, ime_commit: bool) {
	ks: xlib.KeySym
	tmp: [64]u8
	n: i32
	utf8_text := w != nil && w.ic != nil
	if utf8_text {
		status: xlib.LookupStringStatus
		n = xlib.Xutf8LookupString(w.ic, ev, cast(cstring)&tmp[0], i32(len(tmp)), &ks, &status)
		if n < 0 {
			n = 0
		}
		if status == .LookupChars {
			ime_commit = true
		}
	} else {
		status: xlib.XComposeStatus
		n = xlib.LookupString(ev, &tmp[0], i32(len(tmp)), &ks, &status)
	}
	info = Key_Info{
		keysym   = u64(ks),
		keycode  = ev.keycode,
		mods     = mods_from_state(ev.state),
		pressed  = pressed,
		event_type = 1 if pressed else 3,
	}
	if w != nil && w.dpy != nil {
		group := (transmute(i32)ev.state >> 13) & 3
		unshifted_ks := xlib.KeycodeToKeysym(w.dpy, u8(ev.keycode), i32(group * 2))
		shifted_ks := xlib.KeycodeToKeysym(w.dpy, u8(ev.keycode), i32(group * 2 + 1))
		base_ks := xlib.KeycodeToKeysym(w.dpy, u8(ev.keycode), 0)
		info.unshifted = keysym_to_cp(u64(unshifted_ks))
		info.shifted = keysym_to_cp(u64(shifted_ks))
		info.base = keysym_to_cp(u64(base_ks))
	}
	ksv := u64(ks)
	if ksv >= 0x01000000 && ksv <= 0x0110FFFF {
		cp := u32(ksv - 0x01000000)
		encode_utf8(info.text[:], &info.text_len, cp)
	} else if n > 0 {
		if utf8_text {
			for i in 0 ..< int(n) {
				if info.text_len < len(info.text) {
					info.text[info.text_len] = tmp[i]
					info.text_len += 1
				}
			}
		} else {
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
		}
	} else if ksv >= 0x20 && ksv < 0x80 {
		encode_utf8(info.text[:], &info.text_len, u32(ksv))
	}
	return info, ime_commit
}

// ------------------------------------------------------------ clipboard

// x11_set_clipboard takes ownership of CLIPBOARD (primary=false) or
// PRIMARY (primary=true) and stores a copy of data to serve to requestors.
x11_set_clipboard :: proc(w: ^X11_Window, data: []u8, primary: bool) {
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

// x11_request_clipboard asks the current selection owner for UTF-8 text.
// A Clipboard event arrives later when the data is readable.
x11_request_clipboard :: proc(w: ^X11_Window, primary: bool) {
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

// x11_take_clipboard returns the clipboard bytes received from the last
// request. The slice stays valid until the next request.
x11_take_clipboard :: proc(w: ^X11_Window) -> ([]u8, bool) {
	if w == nil || !w.clipboard_ready {
		return nil, false
	}
	w.clipboard_ready = false
	return w.clipboard_in[:], true
}

@(private = "file")
handle_selection_request :: proc(w: ^X11_Window, ev: ^xlib.XSelectionRequestEvent) {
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
handle_selection_notify :: proc(w: ^X11_Window, ev: ^xlib.XSelectionEvent) {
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

@(private = "file")
x11_emit_key :: proc(w: ^Window, info: Key_Info, ime_commit: bool) {
	if ime_commit && info.text_len > 0 {
		ev := Event{kind = .Ime_Commit}
		ev.text_len = min(info.text_len, len(ev.text))
		for i in 0 ..< ev.text_len {
			ev.text[i] = info.text[i]
		}
		append(&w.events, ev)
		return
	}
	append(&w.events, Event{kind = .Key, key = info, mods = info.mods})
}

@(private = "file")
x11_flush_pending_release :: proc(xw: ^X11_Window, w: ^Window) {
	if !xw.pending_release {
		return
	}
	xw.pending_release = false
	info, _ := translate_key(xw, &xw.pending_release_ev, false)
	x11_emit_key(w, info, false)
}

@(private = "file")
x11_flush_preedit :: proc(xw: ^X11_Window, w: ^Window) {
	if !xw.preedit_dirty {
		return
	}
	xw.preedit_dirty = false
	ev := Event{kind = .Ime_Preedit}
	n := min(xw.preedit_len, len(ev.text))
	for i in 0 ..< n {
		ev.text[i] = xw.preedit[i]
	}
	ev.text_len = n
	append(&w.events, ev)
}

// x11_pump drains all pending X events into w.events, updating cached window
// size and serving clipboard requests internally.
x11_pump :: proc(w: ^Window) {
	xw := w.x11
	if xw == nil || xw.dpy == nil {
		return
	}
	ev: xlib.XEvent
	for xlib.Pending(xw.dpy) > 0 {
		xlib.NextEvent(xw.dpy, &ev)
		// Let the input method consume keys it is composing.
		if xw.ic != nil && xlib.FilterEvent(&ev, xw.win) {
			x11_flush_preedit(xw, w)
			continue
		}
		x11_flush_preedit(xw, w)
		// Detect auto repeat: KeyRelease followed by KeyPress with the same
		// keycode and time is one repeat event, not a release and press.
		if ev.type == .KeyPress && xw.pending_release &&
		   ev.xkey.keycode == xw.pending_release_ev.keycode &&
		   ev.xkey.time == xw.pending_release_ev.time {
			xw.pending_release = false
			info, ime_commit := translate_key(xw, &ev.xkey, true)
			info.event_type = 2
			x11_emit_key(w, info, ime_commit)
			continue
		}
		x11_flush_pending_release(xw, w)
		#partial switch ev.type {
		case .KeyPress:
			info, ime_commit := translate_key(xw, &ev.xkey, true)
			x11_emit_key(w, info, ime_commit)
		case .KeyRelease:
			xw.pending_release = true
			xw.pending_release_ev = ev.xkey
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
			if xw.ic != nil {
				xlib.SetICFocus(xw.ic)
			}
			append(&w.events, Event{kind = .Focus_In})
		case .FocusOut:
			if xw.ic != nil {
				xlib.UnsetICFocus(xw.ic)
			}
			append(&w.events, Event{kind = .Focus_Out})
		case .Expose:
			append(&w.events, Event{kind = .Expose})
		case .ClientMessage:
			c := &ev.xclient
			if xlib.Atom(c.data.l[0]) == xw.atoms.wm_delete {
				w.should_close = true
				append(&w.events, Event{kind = .Close})
			}
		case .SelectionRequest:
			handle_selection_request(xw, &ev.xselectionrequest)
		case .SelectionNotify:
			handle_selection_notify(xw, &ev.xselection)
			if xw.clipboard_ready {
				append(&w.events, Event{kind = .Clipboard})
			}
		case .MappingNotify:
			xlib.RefreshKeyboardMapping(&ev.xmapping)
		}
		x11_flush_preedit(xw, w)
	}
	x11_flush_pending_release(xw, w)
	x11_flush_preedit(xw, w)
}

// x11_destroy releases the input method context, GLX context, window, and
// display connection.
x11_destroy :: proc(w: ^X11_Window) {
	if w == nil {
		return
	}
	if w.ic != nil {
		destroy_ic(w.ic)
		w.ic = nil
	}
	if w.im != nil {
		close_im(w.im)
		w.im = nil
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
	delete(w.clipboard_out)
	delete(w.clipboard_in)
	free(w)
}
