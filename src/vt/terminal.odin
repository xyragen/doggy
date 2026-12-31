// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Headless terminal emulator state.
//
// Terminal owns two grids, the cursor, rendition attributes, modes, and the
// VT dispatchers. It has no window or GPU dependency: feeding bytes and
// inspecting the grid is enough to run every escape sequence in tests.
// Outgoing replies (DA, DSR, XTGETTCAP, colors) are collected in responses.

package vt

import "core:fmt"
import grid "../grid"

Mouse_Mode :: enum u8 {
	Off,
	X10,
	Normal,
	Button,
	Any,
}

Saved_Cursor :: struct {
	x:           int,
	y:           int,
	pen_fg:      u32,
	pen_bg:      u32,
	pen_style:   u16,
	origin_mode: bool,
	wrap_pending: bool,
	charset_g0:  u8,
	charset_g1:  u8,
	charset_gl:  u8,
	valid:       bool,
}

Terminal :: struct {
	cols:          int,
	rows:          int,
	primary:       grid.Grid,
	alt:           grid.Grid,
	using_alt:     bool,

	cur_x:         int,
	cur_y:         int,
	wrap_pending:  bool,
	scroll_top:    int,
	scroll_bottom: int,
	tab_stops:     [dynamic]bool,

	pen_fg:        u32,
	pen_bg:        u32,
	pen_style:     u16,

	// Modes
	autowrap:        bool,
	origin_mode:     bool,
	insert_mode:     bool,
	cursor_keys_app: bool,
	keypad_app:      bool,
	lnm:             bool,
	cursor_visible:  bool,
	cursor_blink:    bool,
	cursor_style:    u8,
	bracketed_paste: bool,
	focus_events:    bool,
	sync_output:     bool,
	alt_scroll:      bool,
	mouse_mode:      Mouse_Mode,
	mouse_sgr:       bool,
	mouse_urxvt:     bool,
	mouse_utf8:      bool,
	mouse_pixels:    bool,
	kitty_flags:     u32,
	kitty_stack:     [16]u32,
	kitty_depth:     int,

	charset_g0:    u8, // 0 ASCII, 1 DEC special graphics
	charset_g1:    u8,
	charset_gl:    u8, // 0 or 1

	saved:         Saved_Cursor,
	last_char:     u32,

	palette:       [256]u32,
	base_palette:  [16]u32,
	default_fg:    u32,
	default_bg:    u32,
	default_cursor: u32,
	osc_fg:        u32,
	osc_bg:        u32,
	osc_cursor:    u32,
	osc_fg_set:    bool,
	osc_bg_set:    bool,
	osc_cursor_set: bool,

	title:             [dynamic]u8,
	cwd:               [dynamic]u8,
	clipboard_pending: [dynamic]u8,
	clipboard_ready:   bool,

	responses:         [dynamic]u8,
	responses_enabled: bool,

	parser:        Parser,
	bell_count:    u32,
	generation:    u64,
	cell_px_w:     int,
	cell_px_h:     int,
	term_name:     string,

	// DCS request state captured at hook time.
	dcs_priv:      u8,
	dcs_params:    [MAX_PARAMS]Param,
	dcs_nparams:   int,
	dcs_inter:     [MAX_INTER]u8,
	dcs_ninter:    int,
	dcs_final:     u8,
	xtgettcap:     bool,
}

DEFAULT_PALETTE16 :: [16]u32{
	0xFF000000, 0xFFCD0000, 0xFF00CD00, 0xFFCDCD00,
	0xFF0000EE, 0xFFCD00CD, 0xFF00CDCD, 0xFFE5E5E5,
	0xFF7F7F7F, 0xFFFF0000, 0xFF00FF00, 0xFFFFFF00,
	0xFF5C5CFF, 0xFFFF00FF, 0xFF00FFFF, 0xFFFFFFFF,
}

// ---------------------------------------------------------------- helpers

@(private = "file")
active_grid :: proc(t: ^Terminal) -> ^grid.Grid {
	if t.using_alt {
		return &t.alt
	}
	return &t.primary
}

// terminal_grid returns the active screen grid (alt while the alternate
// buffer is active, primary otherwise).
terminal_grid :: proc(t: ^Terminal) -> ^grid.Grid {
	return active_grid(t)
}

@(private = "file")
blank :: proc(t: ^Terminal) -> grid.Cell {
	return grid.blank_cell(t.pen_bg)
}

@(private = "file")
touch :: proc(t: ^Terminal) {
	t.generation += 1
}

@(private = "file")
emit_bytes :: proc(t: ^Terminal, data: []u8) {
	if !t.responses_enabled {
		return
	}
	for b in data {
		append(&t.responses, b)
	}
}

@(private = "file")
emit_str :: proc(t: ^Terminal, s: string) {
	emit_bytes(t, transmute([]u8)s)
}

@(private = "file")
emit_fmt :: proc(t: ^Terminal, format: string, args: ..any) {
	emit_str(t, fmt.tprintf(format, ..args))
}

@(private = "file")
arg :: proc(params: []Param, idx: int, def: i32) -> i32 {
	if idx >= len(params) || params[idx].n == 0 {
		return def
	}
	v := params[idx].vals[0]
	if v == 0 {
		return def
	}
	return v
}

@(private = "file")
raw_arg :: proc(params: []Param, idx: int, def: i32) -> i32 {
	if idx >= len(params) || params[idx].n == 0 {
		return def
	}
	return params[idx].vals[0]
}

// ---------------------------------------------------------------- palette

@(private = "file")
rebuild_extended_palette :: proc(t: ^Terminal) {
	levels := [6]u32{0, 95, 135, 175, 215, 255}
	for i in 0 ..< 216 {
		r := levels[i / 36]
		g := levels[(i / 6) % 6]
		b := levels[i % 6]
		t.palette[16 + i] = 0xFF000000 | (r << 16) | (g << 8) | b
	}
	for i in 0 ..< 24 {
		v := u32(8 + i * 10)
		t.palette[232 + i] = 0xFF000000 | (v << 16) | (v << 8) | v
	}
}

// set_palette applies the configured 16 ANSI colors and regenerates the 6x6x6
// cube and grayscale ramp used by 256 color SGR.
terminal_set_palette :: proc(t: ^Terminal, palette16: [16]u32) {
	t.base_palette = palette16
	for i in 0 ..< 16 {
		t.palette[i] = palette16[i]
	}
	rebuild_extended_palette(t)
	touch(t)
}

// set_defaults updates the default foreground, background, and cursor colors
// used for queries and OSC overrides.
terminal_set_defaults :: proc(t: ^Terminal, fg, bg, cursor: u32) {
	t.default_fg = fg
	t.default_bg = bg
	t.default_cursor = cursor
	touch(t)
}

// set_cell_pixels informs the terminal of the cell size in pixels so window
// size queries (CSI 14t/16t) answer correctly.
terminal_set_cell_pixels :: proc(t: ^Terminal, w, h: int) {
	t.cell_px_w = w
	t.cell_px_h = h
}

// effective colors return OSC overrides when present, else defaults.
terminal_fg :: proc(t: ^Terminal) -> u32 {
	return t.osc_fg if t.osc_fg_set else t.default_fg
}

terminal_bg :: proc(t: ^Terminal) -> u32 {
	return t.osc_bg if t.osc_bg_set else t.default_bg
}

terminal_cursor_color :: proc(t: ^Terminal) -> u32 {
	return t.osc_cursor if t.osc_cursor_set else t.default_cursor
}

// ---------------------------------------------------------------- lifecycle

// terminal_init creates a terminal with blank primary and alternate screens.
// scrollback_lines sets the history ring capacity. palette16 sets ANSI colors.
terminal_init :: proc(
	t: ^Terminal,
	cols, rows, scrollback_lines: int,
	palette16: [16]u32 = DEFAULT_PALETTE16,
	default_fg: u32 = 0xFFD4D4D4,
	default_bg: u32 = 0xFF1E1E1E,
	default_cursor: u32 = 0xFFFFFFFF,
	cell_px_w := 0,
	cell_px_h := 0,
) {
	t^ = {}
	t.cols = max(cols, 1)
	t.rows = max(rows, 1)
	grid.init(&t.primary, t.cols, t.rows, scrollback_lines, true)
	grid.init(&t.alt, t.cols, t.rows, 0, false)
	t.tab_stops = make([dynamic]bool, t.cols)
	t.title = make([dynamic]u8)
	t.cwd = make([dynamic]u8)
	t.clipboard_pending = make([dynamic]u8)
	t.responses = make([dynamic]u8)
	t.responses_enabled = true
	t.default_fg = default_fg
	t.default_bg = default_bg
	t.default_cursor = default_cursor
	t.cell_px_w = cell_px_w
	t.cell_px_h = cell_px_h
	t.term_name = "xterm-256color"
	terminal_set_palette(t, palette16)
	parser_init(&t.parser, Emitter{
		user       = t,
		print      = cb_print,
		execute    = cb_execute,
		esc        = cb_esc,
		csi        = cb_csi,
		osc        = cb_osc,
		dcs_hook   = cb_dcs_hook,
		dcs_unhook = cb_dcs_unhook,
	})
	full_reset(t)
}

// terminal_destroy frees grids, parser buffers, and string buffers.
terminal_destroy :: proc(t: ^Terminal) {
	parser_destroy(&t.parser)
	grid.destroy(&t.primary)
	grid.destroy(&t.alt)
	delete(t.tab_stops)
	delete(t.title)
	delete(t.cwd)
	delete(t.clipboard_pending)
	delete(t.responses)
}

// full_reset implements RIS and initial state.
full_reset :: proc(t: ^Terminal) {
	grid.clear_all(&t.primary, grid.DEFAULT_CELL)
	grid.clear_all(&t.alt, grid.DEFAULT_CELL)
	grid.clear_scrollback(&t.primary)
	t.using_alt = false
	t.cur_x = 0
	t.cur_y = 0
	t.wrap_pending = false
	t.scroll_top = 0
	t.scroll_bottom = t.rows - 1
	for i in 0 ..< t.cols {
		t.tab_stops[i] = (i % 8) == 0
	}
	t.pen_fg = 0
	t.pen_bg = 0
	t.pen_style = 0
	t.autowrap = true
	t.origin_mode = false
	t.insert_mode = false
	t.cursor_keys_app = false
	t.keypad_app = false
	t.lnm = false
	t.cursor_visible = true
	t.cursor_blink = true
	t.cursor_style = 0
	t.bracketed_paste = false
	t.focus_events = false
	t.sync_output = false
	t.alt_scroll = false
	t.mouse_mode = .Off
	t.mouse_sgr = false
	t.mouse_urxvt = false
	t.mouse_utf8 = false
	t.mouse_pixels = false
	t.kitty_flags = 0
	t.kitty_depth = 0
	t.charset_g0 = 0
	t.charset_g1 = 0
	t.charset_gl = 0
	t.saved = {}
	t.last_char = 0
	t.osc_fg = 0
	t.osc_bg = 0
	t.osc_cursor = 0
	t.osc_fg_set = false
	t.osc_bg_set = false
	t.osc_cursor_set = false
	t.clipboard_ready = false
	clear(&t.clipboard_pending)
	for i in 0 ..< 16 {
		t.palette[i] = t.base_palette[i]
	}
	rebuild_extended_palette(t)
	parser_reset(&t.parser)
	touch(t)
}

// soft_reset implements DECSTR (CSI ! p). Screen contents and palette stay.
soft_reset :: proc(t: ^Terminal) {
	t.pen_fg = 0
	t.pen_bg = 0
	t.pen_style = 0
	t.autowrap = true
	t.origin_mode = false
	t.insert_mode = false
	t.cursor_keys_app = false
	t.keypad_app = false
	t.lnm = false
	t.cursor_visible = true
	t.cursor_blink = true
	t.cursor_style = 0
	t.bracketed_paste = false
	t.mouse_mode = .Off
	t.mouse_sgr = false
	t.mouse_urxvt = false
	t.mouse_utf8 = false
	t.mouse_pixels = false
	t.kitty_flags = 0
	t.kitty_depth = 0
	t.charset_g0 = 0
	t.charset_g1 = 0
	t.charset_gl = 0
	t.saved = {}
	t.scroll_top = 0
	t.scroll_bottom = t.rows - 1
	t.wrap_pending = false
	touch(t)
}

// ---------------------------------------------------------------- feeding

// terminal_feed parses raw bytes from the PTY and updates terminal state.
terminal_feed :: proc(t: ^Terminal, data: []u8) {
	parser_feed(&t.parser, data)
	touch(t)
}

// terminal_feed_str is a convenience for tests and internal strings.
terminal_feed_str :: proc(t: ^Terminal, s: string) {
	terminal_feed(t, transmute([]u8)s)
}

// terminal_resize changes grid dimensions and clamps cursor and margins.
terminal_resize :: proc(t: ^Terminal, new_cols, new_rows: int) {
	cols := max(new_cols, 1)
	rows := max(new_rows, 1)
	if cols == t.cols && rows == t.rows {
		return
	}
	old_cols := t.cols
	grid.resize(&t.primary, cols, rows)
	grid.resize(&t.alt, cols, rows)
	t.cols = cols
	t.rows = rows
	if cols > old_cols {
		resize(&t.tab_stops, cols)
		for i in old_cols ..< cols {
			t.tab_stops[i] = (i % 8) == 0
		}
	} else {
		resize(&t.tab_stops, cols)
	}
	t.cur_x = clamp(t.cur_x, 0, cols - 1)
	t.cur_y = clamp(t.cur_y, 0, rows - 1)
	t.scroll_top = 0
	t.scroll_bottom = rows - 1
	t.wrap_pending = false
	touch(t)
}

// terminal_reset clears parser and state (used when replacing state from a
// daemon snapshot).
terminal_soft_clear :: proc(t: ^Terminal) {
	parser_reset(&t.parser)
}

// terminal_clear_responses drops collected replies after the caller writes
// them to the PTY.
terminal_clear_responses :: proc(t: ^Terminal) {
	clear(&t.responses)
}

// terminal_take_clipboard returns the decoded OSC 52 payload once. The
// returned slice is owned by the terminal and valid until the next OSC 52.
terminal_take_clipboard :: proc(t: ^Terminal) -> ([]u8, bool) {
	if !t.clipboard_ready {
		return nil, false
	}
	t.clipboard_ready = false
	return t.clipboard_pending[:], true
}

// ---------------------------------------------------------------- callbacks

@(private = "file")
cb_print :: proc(user: rawptr, cp: u32) {
	terminal_print_cp(cast(^Terminal)user, cp)
}

@(private = "file")
cb_execute :: proc(user: rawptr, b: u8) {
	execute_byte(cast(^Terminal)user, b)
}

@(private = "file")
cb_esc :: proc(user: rawptr, inter: []u8, final: u8) {
	esc_dispatch(cast(^Terminal)user, inter, final)
}

@(private = "file")
cb_csi :: proc(user: rawptr, priv: u8, params: []Param, inter: []u8, final: u8) {
	csi_dispatch(cast(^Terminal)user, priv, params, inter, final)
}

@(private = "file")
cb_osc :: proc(user: rawptr, data: []u8) {
	osc_dispatch(cast(^Terminal)user, data)
}

@(private = "file")
cb_dcs_hook :: proc(user: rawptr, priv: u8, params: []Param, inter: []u8, final: u8) {
	t := cast(^Terminal)user
	t.dcs_priv = priv
	t.dcs_nparams = min(len(params), MAX_PARAMS)
	for i in 0 ..< t.dcs_nparams {
		t.dcs_params[i] = params[i]
	}
	t.dcs_ninter = min(len(inter), MAX_INTER)
	for i in 0 ..< t.dcs_ninter {
		t.dcs_inter[i] = inter[i]
	}
	t.dcs_final = final
	t.xtgettcap = (final == 'q') && (len(inter) == 1 && inter[0] == '+') && priv == 0
}

@(private = "file")
cb_dcs_unhook :: proc(user: rawptr) {
	t := cast(^Terminal)user
	if t.xtgettcap {
		handle_xtgettcap(t, t.parser.dcs[:])
	}
	t.xtgettcap = false
}

// ---------------------------------------------------------------- printing

// DEC special graphics mapping for 0x60..0x7E.
@(private = "file")
DEC_GRAPHICS := [31]u32{
	0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0, 0x00B1,
	0x2424, 0x240B, 0x2518, 0x2510, 0x250C, 0x2514, 0x253C, 0x23BA,
	0x23BB, 0x2500, 0x23BC, 0x23BD, 0x251C, 0x2524, 0x2534, 0x252C,
	0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7,
}

// rune_width returns 0 for combining/marks, 2 for wide East Asian and emoji
// characters, and 1 for everything else printable.
rune_width :: proc(cp: u32) -> int {
	if cp == 0 {
		return 0
	}
	if cp < 0x20 || (cp >= 0x7F && cp < 0xA0) {
		return 0
	}
	switch cp {
	case 0x0300 ..= 0x036F, 0x0483 ..= 0x0489, 0x0591 ..= 0x05BD,
	     0x0610 ..= 0x061A, 0x064B ..= 0x065F, 0x0670,
	     0x06D6 ..= 0x06DC, 0x0730 ..= 0x074A, 0x07A6 ..= 0x07B0,
	     0x0900 ..= 0x0903, 0x093A, 0x093C, 0x0941 ..= 0x0948,
	     0x1AB0 ..= 0x1AFF, 0x1DC0 ..= 0x1DFF, 0x200B ..= 0x200F,
	     0x202A ..= 0x202E, 0x20D0 ..= 0x20FF, 0xFE00 ..= 0xFE0F,
	     0xFE20 ..= 0xFE2F, 0xFEFF, 0xE0100 ..= 0xE01EF:
		return 0
	case 0x1100 ..= 0x115F, 0x2E80 ..= 0x303E, 0x3041 ..= 0x33FF,
	     0x3400 ..= 0x4DBF, 0x4E00 ..= 0x9FFF, 0xA000 ..= 0xA4CF,
	     0xAC00 ..= 0xD7A3, 0xF900 ..= 0xFAFF, 0xFE10 ..= 0xFE19,
	     0xFE30 ..= 0xFE6F, 0xFF00 ..= 0xFF60, 0xFFE0 ..= 0xFFE6,
	     0x1F300 ..= 0x1F64F, 0x1F680 ..= 0x1F6FF, 0x1F900 ..= 0x1F9FF,
	     0x1FA70 ..= 0x1FAFF, 0x20000 ..= 0x3FFFD:
		return 2
	}
	return 1
}

@(private = "file")
translate_charset :: proc(t: ^Terminal, cp: u32) -> u32 {
	cs := t.charset_g0 if t.charset_gl == 0 else t.charset_g1
	if cs == 1 && cp >= 0x60 && cp <= 0x7E {
		return DEC_GRAPHICS[cp - 0x60]
	}
	return cp
}

// mark_row_wrapped flags the last cell of a row so copied text can join
// soft wrapped lines.
@(private = "file")
mark_row_wrapped :: proc(g: ^grid.Grid, y: int) {
	if g.cols > 0 && y >= 0 && y < g.rows {
		g.cells[y * g.cols + g.cols - 1].flags |= grid.FLAG_WRAPPED
	}
}

terminal_print_cp :: proc(t: ^Terminal, cp: u32) {
	if cp < 0x20 || cp == 0x7F {
		return
	}
	g := active_grid(t)
	w := rune_width(cp)
	if w == 0 {
		return // combining marks are not stored in the single codepoint cell
	}
	mapped := translate_charset(t, cp)

	if t.wrap_pending {
		if t.autowrap {
			mark_row_wrapped(g, t.cur_y)
			t.cur_x = 0
			line_feed(t)
		}
		t.wrap_pending = false
	}
	if w == 2 && t.cur_x + 1 >= t.cols {
		if t.autowrap {
			mark_row_wrapped(g, t.cur_y)
			t.cur_x = 0
			line_feed(t)
		} else if t.cols < 2 {
			return
		} else {
			t.cur_x = t.cols - 2
		}
	}
	if t.insert_mode {
		row := grid.row_slice(g, t.cur_y)
		for x := t.cols - 1; x >= t.cur_x + w; x -= 1 {
			row[x] = row[x - w]
		}
		grid.erase_range(g, t.cur_y, t.cur_x, min(t.cur_x + w - 1, t.cols - 1), blank(t))
	}
	c := grid.Cell{
		cp    = mapped,
		fg    = t.pen_fg,
		bg    = t.pen_bg,
		style = t.pen_style,
		width = u8(w),
	}
	if !grid.put_cell(g, t.cur_x, t.cur_y, c) {
		return
	}
	t.last_char = mapped
	next_x := t.cur_x + w
	if next_x >= t.cols {
		t.cur_x = t.cols - 1
		if t.autowrap {
			t.wrap_pending = true
		}
	} else {
		t.cur_x = next_x
	}
}

// ---------------------------------------------------------------- cursor

@(private = "file")
line_feed :: proc(t: ^Terminal) {
	g := active_grid(t)
	if t.cur_y == t.scroll_bottom {
		grid.scroll_up(g, t.scroll_top, t.scroll_bottom, 1, blank(t), !t.using_alt)
	} else if t.cur_y < t.rows - 1 {
		t.cur_y += 1
	}
	t.wrap_pending = false
}

@(private = "file")
reverse_index :: proc(t: ^Terminal) {
	g := active_grid(t)
	if t.cur_y == t.scroll_top {
		grid.scroll_down(g, t.scroll_top, t.scroll_bottom, 1, blank(t))
	} else if t.cur_y > 0 {
		t.cur_y -= 1
	}
	t.wrap_pending = false
}

@(private = "file")
cursor_home :: proc(t: ^Terminal) {
	t.cur_x = 0
	t.cur_y = t.scroll_top if t.origin_mode else 0
	t.wrap_pending = false
}

@(private = "file")
save_cursor :: proc(t: ^Terminal) {
	t.saved = Saved_Cursor{
		x            = t.cur_x,
		y            = t.cur_y,
		pen_fg       = t.pen_fg,
		pen_bg       = t.pen_bg,
		pen_style    = t.pen_style,
		origin_mode  = t.origin_mode,
		wrap_pending = t.wrap_pending,
		charset_g0   = t.charset_g0,
		charset_g1   = t.charset_g1,
		charset_gl   = t.charset_gl,
		valid        = true,
	}
}

@(private = "file")
restore_cursor :: proc(t: ^Terminal) {
	if !t.saved.valid {
		t.cur_x = 0
		t.cur_y = 0
		t.wrap_pending = false
		return
	}
	t.cur_x = clamp(t.saved.x, 0, t.cols - 1)
	t.cur_y = clamp(t.saved.y, 0, t.rows - 1)
	t.pen_fg = t.saved.pen_fg
	t.pen_bg = t.saved.pen_bg
	t.pen_style = t.saved.pen_style
	t.origin_mode = t.saved.origin_mode
	t.wrap_pending = t.saved.wrap_pending
	t.charset_g0 = t.saved.charset_g0
	t.charset_g1 = t.saved.charset_g1
	t.charset_gl = t.saved.charset_gl
}

@(private = "file")
tab_forward :: proc(t: ^Terminal, n: int) {
	for _ in 0 ..< max(n, 1) {
		x := t.cur_x + 1
		for x < t.cols && !t.tab_stops[x] {
			x += 1
		}
		t.cur_x = min(x, t.cols - 1)
	}
	t.wrap_pending = false
}

@(private = "file")
tab_backward :: proc(t: ^Terminal, n: int) {
	for _ in 0 ..< max(n, 1) {
		x := t.cur_x - 1
		for x > 0 && !t.tab_stops[x] {
			x -= 1
		}
		t.cur_x = clamp(x, 0, t.cols - 1)
	}
	t.wrap_pending = false
}

// ---------------------------------------------------------------- execute

@(private = "file")
execute_byte :: proc(t: ^Terminal, b: u8) {
	switch b {
	case 0x07:
		t.bell_count += 1
	case 0x08: // BS
		t.wrap_pending = false
		if t.cur_x > 0 {
			t.cur_x -= 1
		}
	case 0x09: // HT
		tab_forward(t, 1)
	case 0x0A, 0x0B, 0x0C: // LF, VT, FF
		line_feed(t)
		if t.lnm {
			t.cur_x = 0
		}
	case 0x0D: // CR
		t.cur_x = 0
		t.wrap_pending = false
	case 0x0E: // SO
		t.charset_gl = 1
	case 0x0F: // SI
		t.charset_gl = 0
	}
}

// ---------------------------------------------------------------- ESC

@(private = "file")
esc_dispatch :: proc(t: ^Terminal, inter: []u8, final: u8) {
	if len(inter) == 0 {
		switch final {
		case '7':
			save_cursor(t)
		case '8':
			restore_cursor(t)
		case 'D':
			line_feed(t)
		case 'E':
			t.cur_x = 0
			line_feed(t)
		case 'H':
			if t.cur_x < len(t.tab_stops) {
				t.tab_stops[t.cur_x] = true
			}
		case 'M':
			reverse_index(t)
		case '=':
			t.keypad_app = true
		case '>':
			t.keypad_app = false
		case 'c':
			full_reset(t)
		}
		return
	}
	if len(inter) == 1 {
		switch inter[0] {
		case '(', ')':
			cs := u8(0)
			if final == '0' {
				cs = 1 // DEC special graphics
			}
			if inter[0] == '(' {
				t.charset_g0 = cs
			} else {
				t.charset_g1 = cs
			}
		case '#':
			if final == '8' {
				// DECALN: fill active screen with 'E' and reset margins.
				g := active_grid(t)
				fill := grid.Cell{cp = 'E', width = 1}
				for i in 0 ..< len(g.cells) {
					g.cells[i] = fill
				}
				t.scroll_top = 0
				t.scroll_bottom = t.rows - 1
				t.origin_mode = false
				t.cur_x = 0
				t.cur_y = 0
				t.wrap_pending = false
			}
		}
	}
}

// ---------------------------------------------------------------- SGR

@(private = "file")
color_from_index :: proc(t: ^Terminal, idx: i32) -> u32 {
	i := clamp(idx, 0, 255)
	return t.palette[i]
}

@(private = "file")
color_from_rgb :: proc(r, g, b: i32) -> u32 {
	rr := u32(clamp(r, 0, 255))
	gg := u32(clamp(g, 0, 255))
	bb := u32(clamp(b, 0, 255))
	return 0xFF000000 | (rr << 16) | (gg << 8) | bb
}

// apply_extended_color parses 38/48 color arguments in both colon and
// semicolon forms and advances *pi past consumed semicolon parameters.
@(private = "file")
apply_extended_color :: proc(t: ^Terminal, params: []Param, pi: ^int, bg: bool) {
	p := &params[pi^]
	color: u32
	have := false
	if p.n >= 2 {
		mode := p.vals[1]
		if mode == 5 && p.n >= 3 {
			color = color_from_index(t, p.vals[2])
			have = true
		} else if mode == 2 {
			if p.n >= 6 {
				color = color_from_rgb(p.vals[3], p.vals[4], p.vals[5])
				have = true
			} else if p.n >= 5 {
				color = color_from_rgb(p.vals[2], p.vals[3], p.vals[4])
				have = true
			}
		}
	} else if pi^ + 1 < len(params) {
		mode := params[pi^ + 1].vals[0]
		if mode == 5 && pi^ + 2 < len(params) {
			color = color_from_index(t, params[pi^ + 2].vals[0])
			have = true
			pi^ += 2
		} else if mode == 2 && pi^ + 4 < len(params) {
			color = color_from_rgb(params[pi^ + 2].vals[0], params[pi^ + 3].vals[0], params[pi^ + 4].vals[0])
			have = true
			pi^ += 4
		}
	}
	if have {
		if bg {
			t.pen_bg = color
		} else {
			t.pen_fg = color
		}
	}
}

@(private = "file")
set_underline_style :: proc(t: ^Terminal, sub: i32) {
	t.pen_style &= ~(grid.ST_UNDERLINE | grid.ST_UL_MASK)
	if sub > 0 {
		t.pen_style |= grid.ST_UNDERLINE
		style := u16(clamp(sub - 1, 0, 4))
		t.pen_style |= style << u16(grid.ST_UL_SHIFT)
	}
}

@(private = "file")
apply_sgr :: proc(t: ^Terminal, params: []Param) {
	if len(params) == 0 {
		t.pen_fg = 0
		t.pen_bg = 0
		t.pen_style = 0
		return
	}
	i := 0
	for i < len(params) {
		v := params[i].vals[0]
		switch v {
		case 0:
			t.pen_fg = 0
			t.pen_bg = 0
			t.pen_style = 0
		case 1:
			t.pen_style |= grid.ST_BOLD
		case 2:
			t.pen_style |= grid.ST_FAINT
		case 3:
			t.pen_style |= grid.ST_ITALIC
		case 4:
			if params[i].n >= 2 {
				set_underline_style(t, params[i].vals[1])
			} else {
				set_underline_style(t, 1)
			}
		case 5, 6:
			t.pen_style |= grid.ST_BLINK
		case 7:
			t.pen_style |= grid.ST_INVERT
		case 8:
			t.pen_style |= grid.ST_INVISIBLE
		case 9:
			t.pen_style |= grid.ST_STRIKE
		case 21:
			set_underline_style(t, 2) // double underline
		case 22:
			t.pen_style &= ~(grid.ST_BOLD | grid.ST_FAINT)
		case 23:
			t.pen_style &= ~grid.ST_ITALIC
		case 24:
			set_underline_style(t, 0)
		case 25:
			t.pen_style &= ~grid.ST_BLINK
		case 27:
			t.pen_style &= ~grid.ST_INVERT
		case 28:
			t.pen_style &= ~grid.ST_INVISIBLE
		case 29:
			t.pen_style &= ~grid.ST_STRIKE
		case 30 ..= 37:
			t.pen_fg = color_from_index(t, v - 30)
		case 38:
			apply_extended_color(t, params, &i, false)
		case 39:
			t.pen_fg = 0
		case 40 ..= 47:
			t.pen_bg = color_from_index(t, v - 40)
		case 48:
			apply_extended_color(t, params, &i, true)
		case 49:
			t.pen_bg = 0
		case 53:
			t.pen_style |= grid.ST_OVERLINE
		case 55:
			t.pen_style &= ~grid.ST_OVERLINE
		case 58:
			// Underline color: parsed and consumed, styling keeps foreground.
			apply_extended_color(t, params, &i, false)
		case 59:
			// Default underline color: nothing stored.
		case 90 ..= 97:
			t.pen_fg = color_from_index(t, v - 90 + 8)
		case 100 ..= 107:
			t.pen_bg = color_from_index(t, v - 100 + 8)
		}
		i += 1
	}
}

// ---------------------------------------------------------------- erase

@(private = "file")
erase_display :: proc(t: ^Terminal, mode: i32) {
	g := active_grid(t)
	b := blank(t)
	switch mode {
	case 0:
		grid.erase_range(g, t.cur_y, t.cur_x, t.cols - 1, b)
		for y in t.cur_y + 1 ..< t.rows {
			grid.erase_range(g, y, 0, t.cols - 1, b)
		}
	case 1:
		for y in 0 ..< t.cur_y {
			grid.erase_range(g, y, 0, t.cols - 1, b)
		}
		grid.erase_range(g, t.cur_y, 0, t.cur_x, b)
	case 2:
		grid.clear_all(g, b)
	case 3:
		grid.clear_scrollback(&t.primary)
	}
	t.wrap_pending = false
}

@(private = "file")
erase_line :: proc(t: ^Terminal, mode: i32) {
	g := active_grid(t)
	b := blank(t)
	switch mode {
	case 0:
		grid.erase_range(g, t.cur_y, t.cur_x, t.cols - 1, b)
	case 1:
		grid.erase_range(g, t.cur_y, 0, t.cur_x, b)
	case 2:
		grid.erase_range(g, t.cur_y, 0, t.cols - 1, b)
	}
	t.wrap_pending = false
}

// ---------------------------------------------------------------- modes

@(private = "file")
switch_alt :: proc(t: ^Terminal, clear_alt: bool) {
	t.using_alt = true
	if clear_alt {
		grid.clear_all(&t.alt, grid.DEFAULT_CELL)
	}
	t.scroll_top = 0
	t.scroll_bottom = t.rows - 1
}

@(private = "file")
switch_primary :: proc(t: ^Terminal) {
	t.using_alt = false
	t.scroll_top = 0
	t.scroll_bottom = t.rows - 1
}

@(private = "file")
set_mouse_mode :: proc(t: ^Terminal, mode: Mouse_Mode, on: bool) {
	if on {
		t.mouse_mode = mode
		if mode == .X10 {
			t.mouse_sgr = false
			t.mouse_urxvt = false
			t.mouse_pixels = false
		}
	} else if t.mouse_mode == mode {
		t.mouse_mode = .Off
	}
}

@(private = "file")
set_private_mode :: proc(t: ^Terminal, mode: i32, on: bool) {
	switch mode {
	case 1:
		t.cursor_keys_app = on
	case 6:
		t.origin_mode = on
		cursor_home(t)
	case 7:
		t.autowrap = on
		if !on {
			t.wrap_pending = false
		}
	case 9:
		set_mouse_mode(t, .X10, on)
	case 12:
		t.cursor_blink = on
	case 25:
		t.cursor_visible = on
	case 47:
		if on {
			switch_alt(t, false)
		} else if t.using_alt {
			switch_primary(t)
		}
	case 1000:
		set_mouse_mode(t, .Normal, on)
	case 1002:
		set_mouse_mode(t, .Button, on)
	case 1003:
		set_mouse_mode(t, .Any, on)
	case 1004:
		t.focus_events = on
	case 1005:
		t.mouse_utf8 = on
	case 1006:
		t.mouse_sgr = on
	case 1007:
		t.alt_scroll = on
	case 1015:
		t.mouse_urxvt = on
	case 1016:
		t.mouse_pixels = on
	case 1047:
		if on {
			switch_alt(t, false)
		} else {
			grid.clear_all(&t.alt, grid.DEFAULT_CELL)
			switch_primary(t)
		}
	case 1048:
		if on {
			save_cursor(t)
		} else {
			restore_cursor(t)
		}
	case 1049:
		if on {
			if !t.using_alt {
				save_cursor(t)
				switch_alt(t, true)
			}
		} else if t.using_alt {
			switch_primary(t)
			restore_cursor(t)
		}
	case 2004:
		t.bracketed_paste = on
	case 2026:
		t.sync_output = on
	}
}

@(private = "file")
set_ansi_mode :: proc(t: ^Terminal, mode: i32, on: bool) {
	switch mode {
	case 4:
		t.insert_mode = on
	case 20:
		t.lnm = on
	}
}

@(private = "file")
query_private_mode :: proc(t: ^Terminal, mode: i32) {
	status := i32(0) // 0 not recognized, 1 set, 2 reset, 3 permanently set
	recognized := true
	state := false
	switch mode {
	case 1:
		state = t.cursor_keys_app
	case 6:
		state = t.origin_mode
	case 7:
		state = t.autowrap
	case 12:
		state = t.cursor_blink
	case 25:
		state = t.cursor_visible
	case 47:
		state = t.using_alt
	case 1000:
		state = t.mouse_mode == .Normal
	case 1002:
		state = t.mouse_mode == .Button
	case 1003:
		state = t.mouse_mode == .Any
	case 1004:
		state = t.focus_events
	case 1005:
		state = t.mouse_utf8
	case 1006:
		state = t.mouse_sgr
	case 1007:
		state = t.alt_scroll
	case 1015:
		state = t.mouse_urxvt
	case 1016:
		state = t.mouse_pixels
	case 1047:
		state = t.using_alt
	case 1048:
		state = t.saved.valid
	case 1049:
		state = t.using_alt
	case 2004:
		state = t.bracketed_paste
	case 2026:
		state = t.sync_output
	case:
		recognized = false
	}
	if recognized {
		status = 1 if state else 2
	}
	emit_fmt(t, "\x1b[?%d;%d$p", mode, status)
}

// ---------------------------------------------------------------- CSI

@(private = "file")
csi_dispatch :: proc(t: ^Terminal, priv: u8, params: []Param, inter: []u8, final: u8) {
	// DECRQM (private) and DECRQM (ANSI)
	if len(inter) == 1 && inter[0] == '$' && final == 'p' {
		ps := raw_arg(params, 0, 0)
		if priv == '?' {
			query_private_mode(t, ps)
		} else {
			status := i32(0)
			state := false
			recognized := true
			switch ps {
			case 4:
				state = t.insert_mode
			case 20:
				state = t.lnm
			case:
				recognized = false
			}
			if recognized {
				status = 1 if state else 2
			}
			emit_fmt(t, "\x1b[%d;%d$p", ps, status)
		}
		return
	}
	// DECSCUSR: CSI Ps SP q
	if len(inter) == 1 && inter[0] == ' ' && final == 'q' && priv == 0 {
		style := raw_arg(params, 0, 0)
		if style < 0 {
			style = 0
		}
		if style > 6 {
			style = 6
		}
		t.cursor_style = u8(style)
		return
	}
	// DECSTR: CSI ! p
	if len(inter) == 1 && inter[0] == '!' && final == 'p' && priv == 0 {
		soft_reset(t)
		return
	}
	// Kitty keyboard protocol
	if final == 'u' && priv != 0 {
		switch priv {
		case '>':
			flags := u32(max(raw_arg(params, 0, 0), 0))
			if t.kitty_depth >= len(t.kitty_stack) {
				for i in 1 ..< len(t.kitty_stack) {
					t.kitty_stack[i - 1] = t.kitty_stack[i]
				}
				t.kitty_depth = len(t.kitty_stack) - 1
			}
			t.kitty_stack[t.kitty_depth] = t.kitty_flags
			t.kitty_depth += 1
			t.kitty_flags = flags
		case '<':
			count := max(raw_arg(params, 0, 1), 1)
			for _ in 0 ..< count {
				if t.kitty_depth > 0 {
					t.kitty_depth -= 1
					t.kitty_flags = t.kitty_stack[t.kitty_depth]
				}
			}
		case '=':
			flags := u32(max(raw_arg(params, 0, 0), 0))
			mode := raw_arg(params, 1, 1)
			switch mode {
			case 1:
				t.kitty_flags = flags
			case 2:
				t.kitty_flags |= flags
			case 3:
				t.kitty_flags &= ~flags
			}
		case '?':
			emit_fmt(t, "\x1b[?%du", t.kitty_flags)
		}
		return
	}
	if len(inter) > 0 && !(len(inter) == 1 && inter[0] == '$') {
		// Unhandled intermediate sequence.
		return
	}

	switch final {
	case '@': // ICH
		n := min(int(arg(params, 0, 1)), t.cols)
		g := active_grid(t)
		row := grid.row_slice(g, t.cur_y)
		if t.cur_x + n < t.cols {
			for x := t.cols - 1; x >= t.cur_x + n; x -= 1 {
				row[x] = row[x - n]
			}
		}
		grid.erase_range(g, t.cur_y, t.cur_x, min(t.cur_x + n - 1, t.cols - 1), blank(t))
		t.wrap_pending = false
	case 'A': // CUU
		n := int(arg(params, 0, 1))
		if t.cur_y >= t.scroll_top && t.cur_y <= t.scroll_bottom {
			t.cur_y = max(t.cur_y - n, t.scroll_top)
		} else {
			t.cur_y = max(t.cur_y - n, 0)
		}
		t.wrap_pending = false
	case 'B': // CUD
		n := int(arg(params, 0, 1))
		if t.cur_y >= t.scroll_top && t.cur_y <= t.scroll_bottom {
			t.cur_y = min(t.cur_y + n, t.scroll_bottom)
		} else {
			t.cur_y = min(t.cur_y + n, t.rows - 1)
		}
		t.wrap_pending = false
	case 'C': // CUF
		n := int(arg(params, 0, 1))
		t.cur_x = min(t.cur_x + n, t.cols - 1)
		t.wrap_pending = false
	case 'D': // CUB
		n := int(arg(params, 0, 1))
		t.cur_x = max(t.cur_x - n, 0)
		t.wrap_pending = false
	case 'E': // CNL
		n := int(arg(params, 0, 1))
		if t.cur_y >= t.scroll_top && t.cur_y <= t.scroll_bottom {
			t.cur_y = min(t.cur_y + n, t.scroll_bottom)
		} else {
			t.cur_y = min(t.cur_y + n, t.rows - 1)
		}
		t.cur_x = 0
		t.wrap_pending = false
	case 'F': // CPL
		n := int(arg(params, 0, 1))
		if t.cur_y >= t.scroll_top && t.cur_y <= t.scroll_bottom {
			t.cur_y = max(t.cur_y - n, t.scroll_top)
		} else {
			t.cur_y = max(t.cur_y - n, 0)
		}
		t.cur_x = 0
		t.wrap_pending = false
	case 'G', '`': // CHA, HPA
		col := int(arg(params, 0, 1)) - 1
		t.cur_x = clamp(col, 0, t.cols - 1)
		t.wrap_pending = false
	case 'H', 'f': // CUP, HVP
		row := int(arg(params, 0, 1)) - 1
		col := int(arg(params, 1, 1)) - 1
		if t.origin_mode {
			row = clamp(row, 0, t.scroll_bottom - t.scroll_top) + t.scroll_top
			t.cur_y = clamp(row, t.scroll_top, t.scroll_bottom)
		} else {
			t.cur_y = clamp(row, 0, t.rows - 1)
		}
		t.cur_x = clamp(col, 0, t.cols - 1)
		t.wrap_pending = false
	case 'I': // CHT
		tab_forward(t, int(arg(params, 0, 1)))
	case 'J': // ED
		erase_display(t, raw_arg(params, 0, 0))
	case 'K': // EL
		erase_line(t, raw_arg(params, 0, 0))
	case 'L': // IL
		if t.cur_y >= t.scroll_top && t.cur_y <= t.scroll_bottom {
			n := int(arg(params, 0, 1))
			grid.scroll_down(active_grid(t), t.cur_y, t.scroll_bottom, n, blank(t))
			t.cur_x = 0
			t.wrap_pending = false
		}
	case 'M': // DL
		if t.cur_y >= t.scroll_top && t.cur_y <= t.scroll_bottom {
			n := int(arg(params, 0, 1))
			grid.scroll_up(active_grid(t), t.cur_y, t.scroll_bottom, n, blank(t), false)
			t.cur_x = 0
			t.wrap_pending = false
		}
	case 'P': // DCH
		g := active_grid(t)
		n := min(int(arg(params, 0, 1)), t.cols)
		row := grid.row_slice(g, t.cur_y)
		for x in t.cur_x ..< t.cols {
			if x + n < t.cols {
				row[x] = row[x + n]
			}
		}
		tail_start := max(t.cols - n, t.cur_x)
		grid.erase_range(g, t.cur_y, tail_start, t.cols - 1, blank(t))
		t.wrap_pending = false
	case 'S': // SU
		n := int(arg(params, 0, 1))
		grid.scroll_up(active_grid(t), t.scroll_top, t.scroll_bottom, n, blank(t), !t.using_alt)
	case 'T': // SD
		n := int(arg(params, 0, 1))
		grid.scroll_down(active_grid(t), t.scroll_top, t.scroll_bottom, n, blank(t))
	case 'X': // ECH
		n := int(arg(params, 0, 1))
		grid.erase_range(active_grid(t), t.cur_y, t.cur_x, min(t.cur_x + n - 1, t.cols - 1), blank(t))
		t.wrap_pending = false
	case 'Z': // CBT
		tab_backward(t, int(arg(params, 0, 1)))
	case 'a': // HPR
		n := int(arg(params, 0, 1))
		t.cur_x = min(t.cur_x + n, t.cols - 1)
		t.wrap_pending = false
	case 'b': // REP
		n := int(arg(params, 0, 1))
		if t.last_char != 0 {
			for _ in 0 ..< min(n, 4096) {
				terminal_print_cp(t, t.last_char)
			}
		}
	case 'c': // DA1 / DA2
		if priv == '>' {
			emit_str(t, "\x1b[>0;400;0c")
		} else if priv == 0 || priv == '?' {
			emit_str(t, "\x1b[?62;1;2;6;18;22;29c")
		}
	case 'd': // VPA
		row := int(arg(params, 0, 1)) - 1
		if t.origin_mode {
			t.cur_y = clamp(row + t.scroll_top, t.scroll_top, t.scroll_bottom)
		} else {
			t.cur_y = clamp(row, 0, t.rows - 1)
		}
		t.wrap_pending = false
	case 'e': // VPR
		n := int(arg(params, 0, 1))
		t.cur_y = min(t.cur_y + n, t.rows - 1)
		t.wrap_pending = false
	case 'g': // TBC
		mode := raw_arg(params, 0, 0)
		if mode == 0 {
			if t.cur_x < len(t.tab_stops) {
				t.tab_stops[t.cur_x] = false
			}
		} else if mode == 3 {
			for i in 0 ..< len(t.tab_stops) {
				t.tab_stops[i] = false
			}
		}
	case 'h': // SM
		if priv == '?' {
			for p in params {
				set_private_mode(t, p.vals[0], true)
			}
		} else {
			for p in params {
				set_ansi_mode(t, p.vals[0], true)
			}
		}
	case 'l': // RM
		if priv == '?' {
			for p in params {
				set_private_mode(t, p.vals[0], false)
			}
		} else {
			for p in params {
				set_ansi_mode(t, p.vals[0], false)
			}
		}
	case 'm': // SGR
		apply_sgr(t, params)
	case 'n': // DSR
		ps := raw_arg(params, 0, 0)
		if priv == '?' && ps == 6 {
			row := t.cur_y - (t.scroll_top if t.origin_mode else 0) + 1
			emit_fmt(t, "\x1b[?%d;%dR", row, t.cur_x + 1)
		} else if priv == 0 {
			switch ps {
			case 5:
				emit_str(t, "\x1b[0n")
			case 6:
				row := t.cur_y - (t.scroll_top if t.origin_mode else 0) + 1
				emit_fmt(t, "\x1b[%d;%dR", row, t.cur_x + 1)
			}
		}
	case 'r': // DECSTBM
		if priv == 0 {
			top := int(arg(params, 0, 1)) - 1
			bottom := int(arg(params, 1, i32(t.rows))) - 1
			top = clamp(top, 0, t.rows - 1)
			bottom = clamp(bottom, 0, t.rows - 1)
			if top < bottom {
				t.scroll_top = top
				t.scroll_bottom = bottom
				cursor_home(t)
			}
		}
	case 's': // SCOSC
		if priv == 0 && len(params) == 0 {
			save_cursor(t)
		}
	case 't': // Window manipulation
		ps := raw_arg(params, 0, 0)
		switch ps {
		case 14:
			emit_fmt(t, "\x1b[4;%d;%dt", t.rows * t.cell_px_h, t.cols * t.cell_px_w)
		case 16:
			emit_fmt(t, "\x1b[6;%d;%dt", t.cell_px_h, t.cell_px_w)
		case 18:
			emit_fmt(t, "\x1b[8;%d;%dt", t.rows, t.cols)
		}
	case 'u': // SCORC
		if priv == 0 && len(params) == 0 {
			restore_cursor(t)
		}
	}
}

// ---------------------------------------------------------------- OSC

@(private = "file")
hex_digit :: proc(c: u8) -> i32 {
	switch c {
	case '0' ..= '9':
		return i32(c - '0')
	case 'a' ..= 'f':
		return i32(c - 'a' + 10)
	case 'A' ..= 'F':
		return i32(c - 'A' + 10)
	}
	return -1
}

@(private = "file")
hex_val :: proc(s: []u8, out: ^u32) -> bool {
	v: u32
	if len(s) == 0 || len(s) > 6 {
		return false
	}
	for c in s {
		d := hex_digit(c)
		if d < 0 {
			return false
		}
		v = (v << 4) | u32(d)
	}
	out^ = v
	return true
}

@(private = "file")
scale_hex_component :: proc(v: u32, digits: int) -> u32 {
	maxv: u32 = 1
	for _ in 0 ..< digits {
		maxv *= 16
	}
	maxv -= 1
	return (v * 255 + maxv / 2) / maxv
}

// parse_osc_color parses X11 rgb:r/g/b and #rgb forms. Components with 1 to 4
// hex digits are scaled to 8 bits.
@(private = "file")
parse_osc_color :: proc(s: []u8) -> (u32, bool) {
	if len(s) == 0 || len(s) > 64 {
		return 0, false
	}
	if len(s) >= 4 && s[0] == 'r' && s[1] == 'g' && s[2] == 'b' && s[3] == ':' {
		rest := s[4:]
		parts: [3][]u8
		pi := 0
		start := 0
		for i in 0 ..= len(rest) {
			if i == len(rest) || rest[i] == '/' {
				if pi >= 3 {
					return 0, false
				}
				parts[pi] = rest[start:i]
				pi += 1
				start = i + 1
			}
		}
		if pi != 3 {
			return 0, false
		}
		vals: [3]u32
		for k in 0 ..< 3 {
			if !hex_val(parts[k], &vals[k]) {
				return 0, false
			}
		}
		r := scale_hex_component(vals[0], len(parts[0]))
		g := scale_hex_component(vals[1], len(parts[1]))
		b := scale_hex_component(vals[2], len(parts[2]))
		return 0xFF000000 | (r << 16) | (g << 8) | b, true
	}
	if s[0] == '#' {
		hex := s[1:]
		n := len(hex)
		if n != 3 && n != 6 && n != 9 && n != 12 {
			return 0, false
		}
		d := n / 3
		vals: [3]u32
		for k in 0 ..< 3 {
			if !hex_val(hex[k * d:(k + 1) * d], &vals[k]) {
				return 0, false
			}
		}
		r := scale_hex_component(vals[0], d)
		g := scale_hex_component(vals[1], d)
		b := scale_hex_component(vals[2], d)
		return 0xFF000000 | (r << 16) | (g << 8) | b, true
	}
	return 0, false
}

@(private = "file")
format_rgb :: proc(color: u32) -> string {
	r := (color >> 16) & 0xFF
	g := (color >> 8) & 0xFF
	b := color & 0xFF
	return fmt.tprintf("rgb:%04x/%04x/%04x", r * 0x101, g * 0x101, b * 0x101)
}

@(private = "file")
set_title :: proc(t: ^Terminal, data: []u8) {
	clear(&t.title)
	for b in data {
		if len(t.title) >= 1024 {
			break
		}
		if b < 0x20 || b == 0x7F {
			continue
		}
		append(&t.title, b)
	}
}

// decode_hex_byte parses two hex digits.
@(private = "file")
decode_hex_byte :: proc(a, b: u8) -> (u8, bool) {
	hi := hex_digit(a)
	lo := hex_digit(b)
	if hi < 0 || lo < 0 {
		return 0, false
	}
	return u8((hi << 4) | lo), true
}

// validate_cwd_path rejects relative paths, NUL bytes, and ".." segments.
@(private = "file")
validate_path :: proc(path: []u8) -> bool {
	if len(path) == 0 || len(path) > 4096 || path[0] != '/' {
		return false
	}
	start := 0
	for i in 0 ..= len(path) {
		if i == len(path) || path[i] == '/' {
			seg := path[start:i]
			if len(seg) == 2 && seg[0] == '.' && seg[1] == '.' {
				return false
			}
			start = i + 1
		} else if path[i] == 0 {
			return false
		}
	}
	return true
}

@(private = "file")
handle_osc7 :: proc(t: ^Terminal, data: []u8) {
	// Expected: file://host/absolute/path
	prefix := "file://"
	if len(data) < len(prefix) + 1 {
		return
	}
	for i in 0 ..< len(prefix) {
		if data[i] != prefix[i] {
			return
		}
	}
	rest := data[len(prefix):]
	slash := -1
	for i in 0 ..< len(rest) {
		if rest[i] == '/' {
			slash = i
			break
		}
	}
	if slash < 0 {
		return
	}
	raw := rest[slash:]
	decoded: [4096]u8
	n := 0
	i := 0
	for i < len(raw) {
		if n >= len(decoded) {
			return
		}
		if raw[i] == '%' && i + 2 < len(raw) {
			b, ok := decode_hex_byte(raw[i + 1], raw[i + 2])
			if !ok {
				return
			}
			decoded[n] = b
			n += 1
			i += 3
		} else {
			decoded[n] = raw[i]
			n += 1
			i += 1
		}
	}
	path := decoded[:n]
	if validate_path(path) {
		clear(&t.cwd)
		for b in path {
			append(&t.cwd, b)
		}
	}
}

@(private = "file")
base64_value :: proc(c: u8) -> i32 {
	switch c {
	case 'A' ..= 'Z':
		return i32(c - 'A')
	case 'a' ..= 'z':
		return i32(c - 'a' + 26)
	case '0' ..= '9':
		return i32(c - '0' + 52)
	case '+':
		return 62
	case '/':
		return 63
	}
	return -1
}

@(private = "file")
handle_osc52 :: proc(t: ^Terminal, data: []u8) {
	// Format: <selection>;<base64 payload>. Queries ('?') are refused so
	// remote programs cannot read the clipboard.
	semi := -1
	for i in 0 ..< len(data) {
		if data[i] == ';' {
			semi = i
			break
		}
	}
	if semi <= 0 || semi > 16 {
		return
	}
	sel := data[:semi]
	for c in sel {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
			return
		}
	}
	payload := data[semi + 1:]
	if len(payload) == 0 || (len(payload) == 1 && payload[0] == '?') {
		return
	}
	if len(payload) > 4 * 1024 * 1024 || len(payload) % 4 != 0 {
		return
	}
	out: [dynamic]u8
	defer delete(out)
	i := 0
	for i < len(payload) {
		c0 := base64_value(payload[i])
		c1 := base64_value(payload[i + 1])
		c2 := i32(-2)
		c3 := i32(-2)
		if payload[i + 2] != '=' {
			c2 = base64_value(payload[i + 2])
		}
		if payload[i + 3] != '=' {
			c3 = base64_value(payload[i + 3])
		}
		if c0 < 0 || c1 < 0 || c2 == -1 || c3 == -1 {
			return
		}
		if c2 == -2 && c3 != -2 {
			return
		}
		append(&out, u8((c0 << 2) | (c1 >> 4)))
		if c2 >= 0 {
			append(&out, u8(((c1 & 0xF) << 4) | (c2 >> 2)))
		}
		if c3 >= 0 {
			append(&out, u8(((c2 & 0x3) << 6) | c3))
		}
		if len(out) > 1024 * 1024 {
			return
		}
		i += 4
	}
	clear(&t.clipboard_pending)
	for b in out {
		append(&t.clipboard_pending, b)
	}
	t.clipboard_ready = true
}

@(private = "file")
parse_uint_prefix :: proc(s: []u8) -> (int, int) {
	v := 0
	n := 0
	for n < len(s) && s[n] >= '0' && s[n] <= '9' && n < 8 {
		v = v * 10 + int(s[n] - '0')
		n += 1
	}
	return v, n
}

@(private = "file")
handle_osc4 :: proc(t: ^Terminal, rest: []u8) {
	i := 0
	for i < len(rest) {
		// read index up to ';'
		idx_start := i
		for i < len(rest) && rest[i] != ';' {
			i += 1
		}
		if i >= len(rest) {
			return
		}
		idx := 0
		ok_idx := i > idx_start
		digits := 0
		for j in idx_start ..< i {
			c := rest[j]
			if c < '0' || c > '9' {
				return
			}
			idx = idx * 10 + int(c - '0')
			digits += 1
			if digits > 3 {
				return
			}
		}
		_ = ok_idx
		i += 1 // skip ';'
		spec_start := i
		for i < len(rest) && rest[i] != ';' {
			i += 1
		}
		spec := rest[spec_start:i]
		if i < len(rest) {
			i += 1 // skip separator
		}
		if len(spec) == 1 && spec[0] == '?' {
			if idx >= 0 && idx < 256 {
				emit_fmt(t, "\x1b]4;%d;%s\x1b\\", idx, format_rgb(t.palette[idx]))
			}
		} else if idx >= 0 && idx < 256 {
			if col, ok := parse_osc_color(spec); ok {
				t.palette[idx] = col
			}
		}
	}
}

@(private = "file")
handle_osc_dyn_color :: proc(t: ^Terminal, code: int, rest: []u8) {
	if len(rest) == 0 {
		return
	}
	// Use the first specification only.
	spec := rest
	for i in 0 ..< len(rest) {
		if rest[i] == ';' {
			spec = rest[:i]
			break
		}
	}
	if len(spec) == 1 && spec[0] == '?' {
		cur: u32
		switch code {
		case 10:
			cur = terminal_fg(t)
		case 11:
			cur = terminal_bg(t)
		case 12:
			cur = terminal_cursor_color(t)
		}
		emit_fmt(t, "\x1b]%d;%s\x1b\\", code, format_rgb(cur))
		return
	}
	if col, ok := parse_osc_color(spec); ok {
		switch code {
		case 10:
			t.osc_fg = col
			t.osc_fg_set = true
		case 11:
			t.osc_bg = col
			t.osc_bg_set = true
		case 12:
			t.osc_cursor = col
			t.osc_cursor_set = true
		}
	}
}

@(private = "file")
osc_dispatch :: proc(t: ^Terminal, data: []u8) {
	if len(data) == 0 {
		return
	}
	cmd, n := parse_uint_prefix(data)
	if n == 0 {
		return
	}
	rest: []u8
	if n < len(data) {
		if data[n] != ';' {
			return
		}
		rest = data[n + 1:]
	}
	switch cmd {
	case 0, 2:
		set_title(t, rest)
	case 4:
		handle_osc4(t, rest)
	case 7:
		handle_osc7(t, rest)
	case 10, 11, 12:
		handle_osc_dyn_color(t, cmd, rest)
	case 52:
		handle_osc52(t, rest)
	}
}

// ---------------------------------------------------------------- DCS

@(private = "file")
emit_hex_bytes :: proc(t: ^Terminal, s: []u8) {
	hex := "0123456789abcdef"
	for b in s {
		pair := [2]u8{hex[b >> 4], hex[b & 0xF]}
		emit_bytes(t, pair[:])
	}
}

@(private = "file")
lookup_capability :: proc(name: []u8) -> (string, bool) {
	s := string(name)
	switch s {
	case "TN":
		return "xterm-256color", true
	case "Co":
		return "256", true
	case "RGB":
		return "8/8/8", true
	case "Tc":
		return "1", true
	case "setrgbf":
		return "\x1b[38:2:%p1%p2%p3m", true
	case "setrgbb":
		return "\x1b[48:2:%p1%p2%p3m", true
	}
	return "", false
}

@(private = "file")
handle_xtgettcap :: proc(t: ^Terminal, data: []u8) {
	// Multiple names are separated by ';'. Each name is hex encoded.
	i := 0
	for i <= len(data) {
		start := i
		for i < len(data) && data[i] != ';' {
			i += 1
		}
		seg := data[start:i]
		if len(seg) > 0 {
			if len(seg) % 2 == 0 && len(seg) <= 128 {
				name_buf: [64]u8
				n := 0
				valid := true
				j := 0
				for j < len(seg) {
					b, ok := decode_hex_byte(seg[j], seg[j + 1])
					if !ok {
						valid = false
						break
					}
					if n < len(name_buf) {
						name_buf[n] = b
						n += 1
					}
					j += 2
				}
				if valid {
					name := name_buf[:n]
					val, found := lookup_capability(name)
					emit_str(t, "\x1bP")
					if found {
						emit_str(t, "1+r")
						emit_hex_bytes(t, name)
						emit_str(t, "=")
						emit_hex_bytes(t, transmute([]u8)val)
						emit_str(t, "\x1b\\")
					} else {
						emit_str(t, "0+r")
						emit_hex_bytes(t, name)
						emit_str(t, "\x1b\\")
					}
				}
			}
		}
		if i >= len(data) {
			break
		}
		i += 1 // skip ';'
	}
}
