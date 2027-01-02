// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Doggy terminal entry point: sets up configuration, Lua scripting, fonts,
// the X11/GL window, the headless terminal core, and the PTY child, then
// runs the poll driven event loop.

package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import cfg "src/config"
import grid "src/grid"
import lua "src/lua"
import pty "src/pty"
import render "src/render"
import sys "src/sys"
import vt "src/vt"
import window "src/window"

App :: struct {
	win:          ^window.Window,
	cfg:          cfg.Config,
	lu:           lua.Lua,
	config_path:  string,
	config_source: []u8,
	last_config_check: f64,
	default_socket: string,

	term:     vt.Terminal,
	child:    pty.Pty,
	pty_open: bool,

	rend:         render.Renderer,
	font:         render.Font,
	atlas:        render.Atlas,
	render_ready: bool,
	zoom:         f32,

	diag:       [dynamic]string,
	diag_until: f64,

	view_offset:    int,
	sel_active:     bool,
	sel_selecting:  bool,
	sel_anchor_line: int,
	sel_anchor_col:  int,
	sel_end_line:   int,
	sel_end_col:    int,

	mouse_x:       i32,
	mouse_y:       i32,
	report_button: i32,
	drag_selection: bool,

	search_open:    bool,
	preedit:        [256]u8,
	preedit_len:    int,
	preedit_active: bool,
	search_query:   [128]u8,
	search_len:     int,
	search_matches: [dynamic]grid.Match,
	search_current: int,
	marks:          [dynamic]render.Mark,

	confirm_pending: bool,
	last_title:      [dynamic]u8,
	last_bell:       u32,

	frame:         render.Frame,
	frame_lines:   [dynamic][]grid.Cell,
	overlay_lines: [dynamic]render.Overlay_Line,
	overlay_bufs:  [dynamic][dynamic]u8,

	clipboard_primary: bool,

	running:  bool,
	cols:     int,
	rows:     int,
	cell_w:   f32,
	cell_h:   f32,
	origin_x: f32,
	origin_y: f32,

	// Daemon session state, active after a successful detach.
	daemon_fd:     i32,
	daemon_active: bool,

	// Render scheduling and input state.
	frame_interval:   f64,
	dirty:            bool,
	focused:          bool,
	blink_on:         bool,
	last_blink:       f64,
	sync_since:       f64,
	click_count:      int,
	last_click_ms:    f64,
	last_click_line:  int,
	last_click_col:   int,
}

// DEFAULT_FRAME_INTERVAL is the fallback when neither fps nor a display
// refresh rate is available. Poll waits for the next tick so input and PTY
// reads are serviced only between frames, and dirty tracking skips rendering
// when nothing changed.
DEFAULT_FRAME_INTERVAL :: 1.0 / 60.0

// update_frame_interval picks the frame interval from the fps setting, or the
// display refresh rate when fps is 0 (automatic).
update_frame_interval :: proc(a: ^App) {
	fps := a.cfg.fps
	if fps <= 0 {
		fps = 60
		if a.win != nil {
			if rate := window.window_refresh_rate(a.win); rate > 1 {
				fps = rate
			}
		}
	}
	a.frame_interval = 1.0 / f64(fps)
}

// base_config builds compiled defaults with the desktop font and colors, the
// default daemon socket, and the loaded config path.
base_config :: proc(a: ^App) -> cfg.Config {
	base := cfg.default_config()
	cfg.apply_desktop_defaults(&base)
	if len(a.default_socket) > 0 {
		delete(base.daemon.socket_path)
		base.daemon.socket_path = strings.clone(a.default_socket)
	}
	delete(base.loaded_path)
	base.loaded_path = strings.clone(a.config_path)
	return base
}

USAGE :: "Usage: doggy [options]\n" +
	"  --config PATH   read configuration from PATH\n" +
	"  --new-session   always create a new daemon session\n" +
	"  --help, -h      show this help and exit\n" +
	"\n" +
	"Environment: DOGGY_CONFIG, DOGGY_BACKEND (x11 or wayland), DOGGY_SHADERS,\n" +
	"DOGGY_DAEMON. Default config: $XDG_CONFIG_HOME/doggy/init.lua or\n" +
	"~/.config/doggy/init.lua."

now_seconds :: proc() -> f64 {
	return f64(time.now()._nsec) / 1.0e9
}

// push_diag_fmt records a non fatal diagnostic, prints it to stderr, and
// schedules the overlay banner.
push_diag_fmt :: proc(a: ^App, format: string, args: ..any) {
	msg := fmt.aprintf(format, ..args)
	append(&a.diag, msg)
	if len(a.diag) > 6 {
		delete(a.diag[0])
		ordered_remove(&a.diag, 0)
	}
	a.diag_until = now_seconds() + 6.0
	a.dirty = true
	fmt.eprintln("doggy:", msg)
}

push_diag_str :: proc(a: ^App, msg: string) {
	push_diag_fmt(a, "%s", msg)
}

resolve_config_path :: proc() -> string {
	env := sys.get_env("DOGGY_CONFIG")
	if len(env) > 0 {
		return strings.clone(env)
	}
	for i in 1 ..< len(os.args) - 1 {
		if os.args[i] == "--config" {
			return strings.clone(os.args[i + 1])
		}
	}
	xdg := sys.get_env("XDG_CONFIG_HOME")
	if len(xdg) > 0 {
		return fmt.aprintf("%s/doggy/init.lua", xdg)
	}
	home := sys.get_env("HOME")
	if len(home) > 0 {
		return fmt.aprintf("%s/.config/doggy/init.lua", home)
	}
	return strings.clone("doggy.lua")
}

font_spec_for :: proc(a: ^App) -> render.Font_Spec {
	return render.Font_Spec{
		family            = a.cfg.font.family,
		bold_family       = a.cfg.font.bold_family,
		italic_family     = a.cfg.font.italic_family,
		px                = max(a.cfg.font.size + a.zoom, 4.0),
		cell_width_scale  = a.cfg.font.cell_width_scale,
		cell_height_scale = a.cfg.font.cell_height_scale,
		ligatures         = a.cfg.font.ligatures,
	}
}

lua_write_cb :: proc(user: rawptr, data: []u8) {
	a := cast(^App)user
	app_pty_write(a, data)
}

lua_log_cb :: proc(user: rawptr, msg: string) {
	a := cast(^App)user
	push_diag_fmt(a, "lua: %s", msg)
}

// load_config_at_startup reads the Lua config file when present and builds
// the initial Config, falling back to compiled defaults on any error.
load_config_at_startup :: proc(a: ^App) {
	base := base_config(a)
	if len(a.config_path) > 0 {
		if data, err := os.read_entire_file(a.config_path, context.allocator); err == nil {
			a.config_source = data
			out, ok, lerr := lua.lua_load_config_with_base(&a.lu, a.config_path, a.default_socket, base)
			a.cfg = out
			if !ok {
				push_diag_fmt(a, "config: %s", lerr)
				delete(lerr)
			}
			for e in a.cfg.errors {
				push_diag_fmt(a, "config: %s", e)
			}
			return
		}
	}
	a.cfg = base
}

// check_config_reload polls the config file contents and reloads when they
// change. Missing files are ignored so the running config stays active.
check_config_reload :: proc(a: ^App) {
	if len(a.config_path) == 0 {
		return
	}
	data, err := os.read_entire_file(a.config_path, context.allocator)
	if err != nil {
		return
	}
	if string(data) == string(a.config_source) {
		delete(data)
		return
	}
	delete(a.config_source)
	a.config_source = data
	reload_config(a)
}

reload_config :: proc(a: ^App) {
	base := base_config(a)
	out, ok, lerr := lua.lua_load_config_with_base(&a.lu, a.config_path, a.default_socket, base)
	if !ok {
		push_diag_fmt(a, "config: %s", lerr)
		delete(lerr)
	}
	for e in out.errors {
		push_diag_fmt(a, "config: %s", e)
	}
	apply_config(a, out)
	lua.lua_emit(&a.lu, "config_reload", nil)
}

// apply_config swaps in a validated Config and applies live changes: colors,
// scrollback capacity, window opacity, and font metrics.
apply_config :: proc(a: ^App, next: cfg.Config) {
	old := a.cfg
	a.cfg = next
	update_frame_interval(a)

	vt.terminal_set_palette(&a.term, a.cfg.colors.palette)
	vt.terminal_set_defaults(
		&a.term,
		a.cfg.colors.foreground,
		a.cfg.colors.background,
		a.cfg.colors.cursor,
	)
	grid.set_scrollback_cap(&a.term.primary, a.cfg.scrollback.lines)
	if a.view_offset > a.term.primary.sb_count {
		a.view_offset = a.term.primary.sb_count
	}
	padding_changed := old.window.padding != a.cfg.window.padding
	a.origin_x = f32(a.cfg.window.padding)
	a.origin_y = f32(a.cfg.window.padding)
	if a.win != nil {
		window.window_set_opacity(a.win, a.cfg.window.opacity)
		if old.window.decorations != a.cfg.window.decorations {
			window.window_set_decorations(a.win, a.cfg.window.decorations)
		}
	}

	font_changed := old.font.family != a.cfg.font.family ||
		old.font.bold_family != a.cfg.font.bold_family ||
		old.font.italic_family != a.cfg.font.italic_family ||
		old.font.size != a.cfg.font.size ||
		old.font.ligatures != a.cfg.font.ligatures ||
		old.font.cell_width_scale != a.cfg.font.cell_width_scale ||
		old.font.cell_height_scale != a.cfg.font.cell_height_scale
	if font_changed {
		if !rebuild_fonts(a) {
			push_diag_str(a, "font reload failed; keeping previous font")
		}
	}
	if padding_changed && a.win != nil {
		app_resize(a, a.win.width, a.win.height)
	}
	for kb in old.keybinds {
		if kb.callback_ref >= 0 {
			lua.lua_unref(&a.lu, kb.callback_ref)
		}
	}
	cfg.config_destroy(&old)
	a.dirty = true
}

// rebuild_fonts recreates the font, glyph atlas, and GL renderer after a
// size or family change, then resizes the window grid to the new metrics.
rebuild_fonts :: proc(a: ^App) -> bool {
	new_font: render.Font
	if ok, err := render.font_init(&new_font, font_spec_for(a)); !ok {
		push_diag_fmt(a, "font: %s", err)
		return false
	}
	new_atlas: render.Atlas
	render.atlas_init(&new_atlas, &new_font)
	new_rend: render.Renderer
	if ok, err := render.renderer_init(&new_rend, &new_font, &new_atlas); !ok {
		push_diag_fmt(a, "renderer: %s", err)
		render.atlas_destroy(&new_atlas)
		render.font_destroy(&new_font)
		return false
	}
	if a.render_ready {
		render.renderer_destroy(&a.rend)
		a.render_ready = false
	}
	render.atlas_destroy(&a.atlas)
	render.font_destroy(&a.font)
	a.font = new_font
	a.atlas = new_atlas
	a.rend = new_rend
	a.atlas.font = &a.font
	a.rend.font = &a.font
	a.rend.atlas = &a.atlas
	a.render_ready = true
	vt.terminal_set_cell_pixels(&a.term, int(a.font.cell_w), int(a.font.cell_h))
	a.cell_w = a.font.cell_w
	a.cell_h = a.font.cell_h
	if a.win != nil {
		app_resize(a, a.win.width, a.win.height)
	}
	return true
}

// app_pty_write sends bytes to the child PTY, retrying on partial writes and
// waiting briefly for room when the non blocking master is full.
app_pty_write :: proc(a: ^App, data: []u8) {
	if !a.pty_open || len(data) == 0 {
		return
	}
	off := 0
	waits := 0
	for off < len(data) {
		n := pty.write(&a.child, data[off:])
		if n > 0 {
			off += n
			waits = 0
			continue
		}
		if n < 0 && sys.errno_value() == sys.EAGAIN && waits < 100 {
			pfd: [1]sys.Pollfd
			pfd[0] = sys.Pollfd{fd = a.child.master, events = sys.POLLOUT}
			sys.poll(&pfd[0], 1, 20)
			waits += 1
			continue
		}
		break
	}
}

// flush_terminal_side_effects forwards terminal replies, clipboard updates,
// title changes, and bells produced while parsing PTY output.
flush_terminal_side_effects :: proc(a: ^App) {
	t := &a.term
	if len(t.responses) > 0 {
		send_input(a, t.responses[:])
		vt.terminal_clear_responses(t)
	}
	if data, ok := vt.terminal_take_clipboard(t); ok {
		window.window_set_clipboard(a.win, data, false)
	}
	if a.cfg.window.dynamic_title {
		if string(t.title[:]) != string(a.last_title[:]) {
			clear(&a.last_title)
			for b in t.title {
				append(&a.last_title, b)
			}
			title := "doggy"
			if len(t.title) > 0 {
				title = string(t.title[:])
			}
			window.window_set_title(a.win, title)
		}
	}
	if t.bell_count != a.last_bell {
		a.last_bell = t.bell_count
		lua.lua_emit(&a.lu, "bell", nil)
	}
	if t.clipboard_ready {
		// Host originated OSC 52 data: clear pending marker.
		vt.terminal_take_clipboard(t)
	}
}

// handle_pty_output feeds output into the terminal, keeps the scrollback
// viewport pinned to the same content while history grows, refreshes search
// marks, and forwards terminal side effects.
handle_pty_output :: proc(a: ^App, data: []u8) {
	was_alt := a.term.using_alt
	before_pushed := a.term.primary.sb_pushed
	before_count := a.term.primary.sb_count
	vt.terminal_feed(&a.term, data)
	if !was_alt && a.term.using_alt {
		// Entering the alternate screen drops primary viewport state.
		a.view_offset = 0
		a.sel_active = false
		a.sel_selecting = false
	}
	if !was_alt && !a.term.using_alt {
		after_pushed := a.term.primary.sb_pushed
		if after_pushed > before_pushed {
			delta := int(after_pushed - before_pushed)
			after_count := a.term.primary.sb_count
			if a.view_offset > 0 {
				a.view_offset = min(a.view_offset + delta, after_count)
			}
			// When the ring is full, old lines leave and every surviving
			// combined line index moves down. Keep selection on its text.
			evicted := before_count + delta - after_count
			if evicted > 0 && (a.sel_active || a.sel_selecting) {
				a.sel_anchor_line -= evicted
				a.sel_end_line -= evicted
				if a.sel_end_line < 0 {
					a.sel_active = false
					a.sel_selecting = false
				} else {
					a.sel_anchor_line = max(a.sel_anchor_line, 0)
					a.sel_end_line = max(a.sel_end_line, 0)
				}
			}
		}
		if a.view_offset > a.term.primary.sb_count {
			a.view_offset = a.term.primary.sb_count
		}
	}
	flush_terminal_side_effects(a)
	if a.search_open && a.search_len > 0 {
		refresh_search(a)
	}
	a.dirty = true
}

// pump_pty reads all available child output, feeds the terminal parser, and
// handles EOF when the shell exits.
pump_pty :: proc(a: ^App) {
	if !a.pty_open {
		return
	}
	buf: [65536]u8
	for {
		n, eof := pty.read(&a.child, buf[:])
		if n > 0 {
			handle_pty_output(a, buf[:n])
			continue
		}
		if eof {
			a.pty_open = false
			pty.reap(&a.child)
			pty.close(&a.child)
			a.running = false
			break
		}
		break
	}
}

// app_resize recomputes grid dimensions from the pixel size and current font
// metrics, resizes the terminal and PTY, and clamps transient state.
app_resize :: proc(a: ^App, width, height: i32) {
	if a.cell_w <= 0 || a.cell_h <= 0 {
		return
	}
	pad := f32(a.cfg.window.padding)
	avail_w := max(f32(width) - pad * 2.0, 1.0)
	avail_h := max(f32(height) - pad * 2.0, 1.0)
	cols := max(int(avail_w / a.cell_w), 1)
	rows := max(int(avail_h / a.cell_h), 1)
	a.origin_x = pad
	a.origin_y = pad
	if cols == a.cols && rows == a.rows {
		return
	}
	a.cols = cols
	a.rows = rows
	vt.terminal_resize(&a.term, cols, rows)
	if a.daemon_active {
		daemon_send_resize(a, cols, rows, int(a.cell_w), int(a.cell_h))
	} else if a.pty_open {
		pty.resize(&a.child, cols, rows, int(a.cell_w), int(a.cell_h))
	}
	a.view_offset = 0
	a.sel_active = false
	a.sel_selecting = false
	if a.search_open {
		run_search(a)
	}
	a.dirty = true
}

// handle_window_event dispatches one translated X11 event.
handle_window_event :: proc(a: ^App, ev: ^window.Event) {
	switch ev.kind {
	case .Key:
		handle_key(a, ev)
	case .Mouse_Down:
		handle_mouse_down(a, ev)
	case .Mouse_Up:
		handle_mouse_up(a, ev)
	case .Mouse_Motion:
		handle_mouse_motion(a, ev)
	case .Wheel:
		handle_wheel(a, ev)
	case .Resize:
		app_resize(a, ev.width, ev.height)
	case .Close:
		if a.cfg.window.confirm_close {
			a.confirm_pending = true
		} else {
			a.running = false
		}
	case .Clipboard:
		handle_clipboard(a)
	case .Ime_Commit:
		handle_ime_commit(a, ev)
	case .Ime_Preedit:
		handle_ime_preedit(a, ev)
	case .Focus_In:
		a.focused = true
		a.blink_on = true
		a.last_blink = now_seconds()
		if a.term.focus_events {
			send_pty_str(a, "\x1b[I")
		}
	case .Focus_Out:
		a.focused = false
		a.blink_on = true
		if a.term.focus_events {
			send_pty_str(a, "\x1b[O")
		}
	case .Expose, .None:
	}
	a.dirty = true
}

send_pty_str :: proc(a: ^App, s: string) {
	bytes := transmute([]u8)s
	send_input(a, bytes)
}

main :: proc() {
	for i in 1 ..< len(os.args) {
		if os.args[i] == "--help" || os.args[i] == "-h" {
			fmt.println(USAGE)
			return
		}
	}
	a := new(App)
	defer free(a)
	a.running = true
	a.focused = true
	a.dirty = true
	a.frame_interval = DEFAULT_FRAME_INTERVAL
	a.blink_on = true
	a.last_blink = now_seconds()
	a.diag = make([dynamic]string)
	a.frame_lines = make([dynamic][]grid.Cell)
	a.overlay_lines = make([dynamic]render.Overlay_Line)
	a.overlay_bufs = make([dynamic][dynamic]u8)
	a.search_matches = make([dynamic]grid.Match)
	a.marks = make([dynamic]render.Mark)
	a.last_title = make([dynamic]u8)
	a.daemon_fd = -1

	a.default_socket = cfg.default_socket_path(sys.getuid())
	a.config_path = resolve_config_path()

	if ok, err := lua.lua_open(&a.lu, a, lua_write_cb, lua_log_cb); !ok {
		fmt.eprintln("doggy: lua init failed:", err)
		os.exit(1)
	}
	load_config_at_startup(a)

	if ok, err := render.font_init(&a.font, font_spec_for(a)); !ok {
		fmt.eprintln("doggy: font init failed:", err)
		os.exit(1)
	}
	a.cell_w = a.font.cell_w
	a.cell_h = a.font.cell_h
	render.atlas_init(&a.atlas, &a.font)

	a.cols = 80
	a.rows = 24
	pad := f32(a.cfg.window.padding)
	win_w := i32(f32(a.cols) * a.cell_w + pad * 2.0 + 0.5)
	win_h := i32(f32(a.rows) * a.cell_h + pad * 2.0 + 0.5)
	a.origin_x = pad
	a.origin_y = pad

	win, werr := window.window_create(win_w, win_h, "doggy")
	if win == nil {
		fmt.eprintln("doggy: window failed:", werr)
		os.exit(1)
	}
	a.win = win
	update_frame_interval(a)
	window.window_set_opacity(win, a.cfg.window.opacity)
	window.window_set_decorations(win, a.cfg.window.decorations)

	if ok, rerr := render.renderer_init(&a.rend, &a.font, &a.atlas); !ok {
		fmt.eprintln("doggy: renderer failed:", rerr)
		os.exit(1)
	}
	a.render_ready = true

	vt.terminal_init(
		&a.term,
		a.cols,
		a.rows,
		a.cfg.scrollback.lines,
		a.cfg.colors.palette,
		a.cfg.colors.foreground,
		a.cfg.colors.background,
		a.cfg.colors.cursor,
		int(a.cell_w),
		int(a.cell_h),
	)
	vt.terminal_set_defaults(
		&a.term,
		a.cfg.colors.foreground,
		a.cfg.colors.background,
		a.cfg.colors.cursor,
	)

	force_new_session := false
	for arg in os.args {
		if arg == "--new-session" {
			force_new_session = true
		}
	}
	if a.cfg.daemon.enabled && daemon_connect_session(a, force_new_session) {
		// Session restored from or created by doggyd.
	} else {
		shell := sys.get_env("SHELL")
		if len(shell) == 0 {
			shell = "/bin/sh"
		}
		argv := []string{shell}
		child, perr := pty.spawn(pty.Spawn_Options{argv = argv, cols = a.cols, rows = a.rows})
		if len(perr) > 0 {
			push_diag_str(a, perr)
		} else {
			a.child = child
			a.pty_open = true
		}
	}

	lua.lua_emit(&a.lu, "startup", nil)
	// Dispatch events staged during window creation, such as the initial
	// Wayland configure resize, before the first poll clears the event list.
	for i in 0 ..< len(win.events) {
		handle_window_event(a, &win.events[i])
	}
	clear(&win.events)
	a.last_config_check = now_seconds()
	next_frame := now_seconds()

	for a.running {
		now := now_seconds()
		if now - a.last_config_check > 1.0 {
			a.last_config_check = now
			check_config_reload(a)
		}

		wfd := window.window_fd(win)
		fds: [2]sys.Pollfd
		nfds := 0
		fds[nfds] = sys.Pollfd{fd = wfd, events = sys.POLLIN}
		nfds += 1
		pty_idx := -1
		if a.pty_open && !a.daemon_active {
			fds[nfds] = sys.Pollfd{fd = a.child.master, events = sys.POLLIN}
			pty_idx = nfds
			nfds += 1
		}
		daemon_idx := -1
		if a.daemon_active && a.daemon_fd >= 0 {
			fds[nfds] = sys.Pollfd{fd = a.daemon_fd, events = sys.POLLIN}
			daemon_idx = nfds
			nfds += 1
		}

		// Wake for the next frame tick, or sooner for input and child output.
		wait_ms := i32(clamp(int((next_frame - now) * 1000.0 + 0.999), 0, 16))
		ready := sys.poll(&fds[0], uint(nfds), wait_ms)
		if ready > 0 {
			if fds[0].revents != 0 {
				window.window_pump(win)
				for i in 0 ..< len(win.events) {
					handle_window_event(a, &win.events[i])
				}
				clear(&win.events)
			}
			if pty_idx >= 0 && fds[pty_idx].revents != 0 {
				pump_pty(a)
			}
			if daemon_idx >= 0 && fds[daemon_idx].revents != 0 {
				daemon_pump(a)
			}
		}
		if !a.running {
			break
		}
		frame_now := now_seconds()
		if frame_now < next_frame {
			continue
		}
		next_frame += a.frame_interval
		if next_frame < frame_now {
			next_frame = frame_now + a.frame_interval
		}
		window.window_tick(win)
		for i in 0 ..< len(win.events) {
			handle_window_event(a, &win.events[i])
		}
		clear(&win.events)
		if a.diag_until > 0 && frame_now >= a.diag_until {
			a.diag_until = 0
			a.dirty = true
		}
		if a.focused && a.term.cursor_blink && a.term.cursor_visible && frame_now - a.last_blink >= 0.53 {
			a.blink_on = !a.blink_on
			a.last_blink = frame_now
			a.dirty = true
		}
		// Honor synchronized output: hold presentation while the child is
		// between begin and end, with a short safety timeout.
		if a.term.sync_output {
			if a.sync_since == 0 {
				a.sync_since = frame_now
			}
		} else {
			a.sync_since = 0
		}
		hold_frame := a.term.sync_output && a.sync_since > 0 && frame_now - a.sync_since < 0.15
		if a.dirty && !hold_frame {
			render_app(a)
			window.window_swap(win)
			a.dirty = false
		}
	}

	window.window_pump(win)
	render_clipboard_drain(a)

	if a.render_ready {
		render.renderer_destroy(&a.rend)
	}
	render.atlas_destroy(&a.atlas)
	render.font_destroy(&a.font)
	vt.terminal_destroy(&a.term)
	if a.pty_open {
		pty.terminate(&a.child)
		pty.close(&a.child)
	}
	if a.daemon_active && a.daemon_fd >= 0 {
		sys.close(a.daemon_fd)
	}
	window.window_destroy(win)
	for kb in a.cfg.keybinds {
		if kb.callback_ref >= 0 {
			lua.lua_unref(&a.lu, kb.callback_ref)
		}
	}
	cfg.config_destroy(&a.cfg)
	delete(a.config_path)
	delete(a.config_source)
	delete(a.default_socket)
	for d in a.diag {
		delete(d)
	}
	delete(a.diag)
	delete(a.frame_lines)
	delete(a.overlay_lines)
	for i in 0 ..< len(a.overlay_bufs) {
		delete(a.overlay_bufs[i])
	}
	delete(a.overlay_bufs)
	delete(a.search_matches)
	delete(a.marks)
	delete(a.last_title)
	lua.lua_close(&a.lu)
}

// render_clipboard_drain serves any pending selection requests before exit.
render_clipboard_drain :: proc(a: ^App) {
	if a.win != nil {
		window.window_pump(a.win)
	}
}
