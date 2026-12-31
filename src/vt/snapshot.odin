// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Binary snapshot serialization of the full terminal state, used by the
// detach and reattach daemon protocol. The format is versioned and little
// endian with explicit field encoding so grid dimensions, colors, modes,
// scrollback, and in flight parser state survive the transfer exactly.

package vt

import "core:fmt"
import grid "../grid"

SNAPSHOT_MAGIC :: "DGS1"
SNAPSHOT_VERSION :: u32(1)

@(private = "file")
Snapshot_Writer :: struct {
	buf: [dynamic]u8,
}

@(private = "file")
w_u8 :: proc(w: ^Snapshot_Writer, v: u8) {
	append(&w.buf, v)
}

@(private = "file")
w_bool :: proc(w: ^Snapshot_Writer, v: bool) {
	append(&w.buf, 1 if v else 0)
}

@(private = "file")
w_u16 :: proc(w: ^Snapshot_Writer, v: u16) {
	append(&w.buf, u8(v & 0xFF), u8((v >> 8) & 0xFF))
}

@(private = "file")
w_u32 :: proc(w: ^Snapshot_Writer, v: u32) {
	append(&w.buf, u8(v & 0xFF), u8((v >> 8) & 0xFF), u8((v >> 16) & 0xFF), u8((v >> 24) & 0xFF))
}

@(private = "file")
w_i32 :: proc(w: ^Snapshot_Writer, v: i32) {
	w_u32(w, transmute(u32)v)
}

@(private = "file")
w_u64 :: proc(w: ^Snapshot_Writer, v: u64) {
	lo := u32(v & 0xFFFFFFFF)
	hi := u32(v >> 32)
	w_u32(w, lo)
	w_u32(w, hi)
}

@(private = "file")
w_bytes :: proc(w: ^Snapshot_Writer, data: []u8) {
	w_u32(w, u32(len(data)))
	for b in data {
		append(&w.buf, b)
	}
}

@(private = "file")
w_param :: proc(w: ^Snapshot_Writer, p: Param) {
	for i in 0 ..< MAX_SUB {
		w_i32(w, p.vals[i])
	}
	w_u8(w, p.n)
}

@(private = "file")
w_cell :: proc(w: ^Snapshot_Writer, c: grid.Cell) {
	w_u32(w, c.cp)
	w_u32(w, c.fg)
	w_u32(w, c.bg)
	w_u16(w, c.style)
	w_u8(w, c.width)
	w_u8(w, c.flags)
}

@(private = "file")
Snapshot_Reader :: struct {
	data: []u8,
	pos:  int,
	ok:   bool,
}

@(private = "file")
r_u8 :: proc(r: ^Snapshot_Reader) -> u8 {
	if !r.ok || r.pos + 1 > len(r.data) {
		r.ok = false
		return 0
	}
	v := r.data[r.pos]
	r.pos += 1
	return v
}

@(private = "file")
r_bool :: proc(r: ^Snapshot_Reader) -> bool {
	return r_u8(r) != 0
}

@(private = "file")
r_u16 :: proc(r: ^Snapshot_Reader) -> u16 {
	if !r.ok || r.pos + 2 > len(r.data) {
		r.ok = false
		return 0
	}
	v := u16(r.data[r.pos]) | (u16(r.data[r.pos + 1]) << 8)
	r.pos += 2
	return v
}

@(private = "file")
r_u32 :: proc(r: ^Snapshot_Reader) -> u32 {
	if !r.ok || r.pos + 4 > len(r.data) {
		r.ok = false
		return 0
	}
	v := u32(r.data[r.pos]) |
		(u32(r.data[r.pos + 1]) << 8) |
		(u32(r.data[r.pos + 2]) << 16) |
		(u32(r.data[r.pos + 3]) << 24)
	r.pos += 4
	return v
}

@(private = "file")
r_i32 :: proc(r: ^Snapshot_Reader) -> i32 {
	return transmute(i32)r_u32(r)
}

@(private = "file")
r_u64 :: proc(r: ^Snapshot_Reader) -> u64 {
	lo := u64(r_u32(r))
	hi := u64(r_u32(r))
	return lo | (hi << 32)
}

@(private = "file")
r_bytes :: proc(r: ^Snapshot_Reader) -> []u8 {
	n := int(r_u32(r))
	if !r.ok || n < 0 || r.pos + n > len(r.data) {
		r.ok = false
		return nil
	}
	s := r.data[r.pos:r.pos + n]
	r.pos += n
	return s
}

@(private = "file")
r_param :: proc(r: ^Snapshot_Reader) -> Param {
	p: Param
	for i in 0 ..< MAX_SUB {
		p.vals[i] = r_i32(r)
	}
	p.n = r_u8(r)
	return p
}

@(private = "file")
r_cell :: proc(r: ^Snapshot_Reader) -> grid.Cell {
	c: grid.Cell
	c.cp = r_u32(r)
	c.fg = r_u32(r)
	c.bg = r_u32(r)
	c.style = r_u16(r)
	c.width = r_u8(r)
	c.flags = r_u8(r)
	return c
}

// snapshot_save serializes the complete terminal state, including history
// scrollback and pending parser input, into a caller owned byte slice.
snapshot_save :: proc(t: ^Terminal) -> []u8 {
	w := Snapshot_Writer{buf = make([dynamic]u8, 0, 4096)}
	for ch in SNAPSHOT_MAGIC {
		append(&w.buf, u8(ch))
	}
	w_u32(&w, SNAPSHOT_VERSION)

	w_u32(&w, u32(t.cols))
	w_u32(&w, u32(t.rows))
	w_bool(&w, t.using_alt)
	w_i32(&w, i32(t.cur_x))
	w_i32(&w, i32(t.cur_y))
	w_bool(&w, t.wrap_pending)
	w_i32(&w, i32(t.scroll_top))
	w_i32(&w, i32(t.scroll_bottom))
	w_u32(&w, u32(len(t.tab_stops)))
	for ts in t.tab_stops {
		w_bool(&w, ts)
	}

	w_u32(&w, t.pen_fg)
	w_u32(&w, t.pen_bg)
	w_u16(&w, t.pen_style)

	w_bool(&w, t.autowrap)
	w_bool(&w, t.origin_mode)
	w_bool(&w, t.insert_mode)
	w_bool(&w, t.cursor_keys_app)
	w_bool(&w, t.keypad_app)
	w_bool(&w, t.lnm)
	w_bool(&w, t.cursor_visible)
	w_bool(&w, t.cursor_blink)
	w_bool(&w, t.bracketed_paste)
	w_bool(&w, t.focus_events)
	w_bool(&w, t.sync_output)
	w_bool(&w, t.alt_scroll)
	w_bool(&w, t.mouse_sgr)
	w_bool(&w, t.mouse_urxvt)
	w_bool(&w, t.mouse_utf8)
	w_bool(&w, t.mouse_pixels)

	w_u8(&w, t.cursor_style)
	w_u8(&w, u8(t.mouse_mode))
	w_u32(&w, t.kitty_flags)
	w_i32(&w, i32(t.kitty_depth))
	for i in 0 ..< 16 {
		w_u32(&w, t.kitty_stack[i])
	}
	w_u8(&w, t.charset_g0)
	w_u8(&w, t.charset_g1)
	w_u8(&w, t.charset_gl)
	w_u32(&w, t.last_char)

	// Saved cursor.
	w_i32(&w, i32(t.saved.x))
	w_i32(&w, i32(t.saved.y))
	w_u32(&w, t.saved.pen_fg)
	w_u32(&w, t.saved.pen_bg)
	w_u16(&w, t.saved.pen_style)
	w_bool(&w, t.saved.origin_mode)
	w_bool(&w, t.saved.wrap_pending)
	w_u8(&w, t.saved.charset_g0)
	w_u8(&w, t.saved.charset_g1)
	w_u8(&w, t.saved.charset_gl)
	w_bool(&w, t.saved.valid)

	// Colors.
	for i in 0 ..< 256 {
		w_u32(&w, t.palette[i])
	}
	for i in 0 ..< 16 {
		w_u32(&w, t.base_palette[i])
	}
	w_u32(&w, t.default_fg)
	w_u32(&w, t.default_bg)
	w_u32(&w, t.default_cursor)
	w_u32(&w, t.osc_fg)
	w_u32(&w, t.osc_bg)
	w_u32(&w, t.osc_cursor)
	w_bool(&w, t.osc_fg_set)
	w_bool(&w, t.osc_bg_set)
	w_bool(&w, t.osc_cursor_set)

	// Text state.
	w_bytes(&w, t.title[:])
	w_bytes(&w, t.cwd[:])

	// Cell pixels and in flight DCS request state.
	w_i32(&w, i32(t.cell_px_w))
	w_i32(&w, i32(t.cell_px_h))
	w_u8(&w, t.dcs_priv)
	w_u32(&w, u32(t.dcs_nparams))
	for i in 0 ..< t.dcs_nparams {
		w_param(&w, t.dcs_params[i])
	}
	w_u32(&w, u32(t.dcs_ninter))
	for i in 0 ..< t.dcs_ninter {
		w_u8(&w, t.dcs_inter[i])
	}
	w_u8(&w, t.dcs_final)
	w_bool(&w, t.xtgettcap)

	// Parser state, including partial UTF-8 and OSC/DCS buffers.
	p := &t.parser
	w_u8(&w, u8(p.state))
	w_u8(&w, p.priv)
	for i in 0 ..< MAX_INTER {
		w_u8(&w, p.intermediates[i])
	}
	w_u32(&w, u32(p.n_inter))
	for i in 0 ..< MAX_PARAMS {
		w_param(&w, p.params[i])
	}
	w_u32(&w, u32(p.n_params))
	w_bytes(&w, p.osc[:])
	w_bytes(&w, p.dcs[:])
	w_bool(&w, p.osc_overflow)
	w_bool(&w, p.esc_from_string)
	w_u32(&w, p.u8_cp)
	w_i32(&w, i32(p.u8_rem))
	w_u32(&w, p.u8_min)
	w_u64(&w, p.malformed)

	// Primary grid cells and scrollback.
	w_u32(&w, u32(t.primary.sb_cap))
	w_u32(&w, u32(t.primary.sb_count))
	for y in 0 ..< t.primary.rows {
		row := grid.row_slice(&t.primary, y)
		for x in 0 ..< t.primary.cols {
			w_cell(&w, row[x])
		}
	}
	hist_lines := min(t.primary.sb_count, t.primary.sb_cap)
	for i in 0 ..< hist_lines {
		row := grid.scrollback_row(&t.primary, i)
		for x in 0 ..< t.primary.cols {
			w_cell(&w, row[x])
		}
	}

	// Alternate grid cells.
	for y in 0 ..< t.alt.rows {
		row := grid.row_slice(&t.alt, y)
		for x in 0 ..< t.alt.cols {
			w_cell(&w, row[x])
		}
	}

	return w.buf[:]
}

// snapshot_restore replaces the terminal state with the contents of a
// snapshot produced by snapshot_save. Returns false and leaves the terminal
// untouched on malformed input.
snapshot_restore :: proc(t: ^Terminal, data: []u8) -> bool {
	if len(data) < 8 || string(data[0:4]) != SNAPSHOT_MAGIC {
		return false
	}
	r := Snapshot_Reader{data = data, pos = 4, ok = true}
	if r_u32(&r) != SNAPSHOT_VERSION {
		return false
	}
	cols := int(r_u32(&r))
	rows := int(r_u32(&r))
	if !r.ok || cols < 1 || rows < 1 || cols > 4096 || rows > 4096 {
		return false
	}
	using_alt := r_bool(&r)
	cur_x := int(r_i32(&r))
	cur_y := int(r_i32(&r))
	wrap_pending := r_bool(&r)
	scroll_top := int(r_i32(&r))
	scroll_bottom := int(r_i32(&r))
	ntabs := int(r_u32(&r))
	if !r.ok || ntabs < 0 || ntabs > 8192 {
		return false
	}
	tabs := make([]bool, ntabs)
	defer delete(tabs)
	for i in 0 ..< ntabs {
		tabs[i] = r_bool(&r)
	}
	pen_fg := r_u32(&r)
	pen_bg := r_u32(&r)
	pen_style := r_u16(&r)

	// Booleans in the same order as snapshot_save.
	b_autowrap := r_bool(&r)
	b_origin := r_bool(&r)
	b_insert := r_bool(&r)
	b_cursor_app := r_bool(&r)
	b_keypad_app := r_bool(&r)
	b_lnm := r_bool(&r)
	b_cursor_visible := r_bool(&r)
	b_cursor_blink := r_bool(&r)
	b_bracketed := r_bool(&r)
	b_focus := r_bool(&r)
	b_sync := r_bool(&r)
	b_alt_scroll := r_bool(&r)
	b_mouse_sgr := r_bool(&r)
	b_mouse_urxvt := r_bool(&r)
	b_mouse_utf8 := r_bool(&r)
	b_mouse_pixels := r_bool(&r)

	cursor_style := r_u8(&r)
	mouse_mode := Mouse_Mode(r_u8(&r))
	kitty_flags := r_u32(&r)
	kitty_depth := int(r_i32(&r))
	kitty_stack: [16]u32
	for i in 0 ..< 16 {
		kitty_stack[i] = r_u32(&r)
	}
	charset_g0 := r_u8(&r)
	charset_g1 := r_u8(&r)
	charset_gl := r_u8(&r)
	last_char := r_u32(&r)

	saved: Saved_Cursor
	saved.x = int(r_i32(&r))
	saved.y = int(r_i32(&r))
	saved.pen_fg = r_u32(&r)
	saved.pen_bg = r_u32(&r)
	saved.pen_style = r_u16(&r)
	saved.origin_mode = r_bool(&r)
	saved.wrap_pending = r_bool(&r)
	saved.charset_g0 = r_u8(&r)
	saved.charset_g1 = r_u8(&r)
	saved.charset_gl = r_u8(&r)
	saved.valid = r_bool(&r)

	palette: [256]u32
	for i in 0 ..< 256 {
		palette[i] = r_u32(&r)
	}
	base_palette: [16]u32
	for i in 0 ..< 16 {
		base_palette[i] = r_u32(&r)
	}
	default_fg := r_u32(&r)
	default_bg := r_u32(&r)
	default_cursor := r_u32(&r)
	osc_fg := r_u32(&r)
	osc_bg := r_u32(&r)
	osc_cursor := r_u32(&r)
	osc_fg_set := r_bool(&r)
	osc_bg_set := r_bool(&r)
	osc_cursor_set := r_bool(&r)

	title := r_bytes(&r)
	title_copy := make([]u8, len(title))
	copy(title_copy, title)
	defer delete(title_copy)
	cwd := r_bytes(&r)
	cwd_copy := make([]u8, len(cwd))
	copy(cwd_copy, cwd)
	defer delete(cwd_copy)

	cell_px_w := int(r_i32(&r))
	cell_px_h := int(r_i32(&r))
	dcs_priv := r_u8(&r)
	dcs_nparams := int(r_u32(&r))
	if !r.ok || dcs_nparams < 0 || dcs_nparams > MAX_PARAMS {
		return false
	}
	dcs_params: [MAX_PARAMS]Param
	for i in 0 ..< dcs_nparams {
		dcs_params[i] = r_param(&r)
	}
	dcs_ninter := int(r_u32(&r))
	if !r.ok || dcs_ninter < 0 || dcs_ninter > MAX_INTER {
		return false
	}
	dcs_inter: [MAX_INTER]u8
	for i in 0 ..< dcs_ninter {
		dcs_inter[i] = r_u8(&r)
	}
	dcs_final := r_u8(&r)
	xtgettcap := r_bool(&r)

	p_state := State(r_u8(&r))
	p_priv := r_u8(&r)
	p_inter: [MAX_INTER]u8
	for i in 0 ..< MAX_INTER {
		p_inter[i] = r_u8(&r)
	}
	p_ninter := int(r_u32(&r))
	if !r.ok || p_ninter < 0 || p_ninter > MAX_INTER {
		return false
	}
	p_params: [MAX_PARAMS]Param
	for i in 0 ..< MAX_PARAMS {
		p_params[i] = r_param(&r)
	}
	p_nparams := int(r_u32(&r))
	if !r.ok || p_nparams < 0 || p_nparams > MAX_PARAMS {
		return false
	}
	p_osc := r_bytes(&r)
	p_osc_copy := make([]u8, len(p_osc))
	copy(p_osc_copy, p_osc)
	defer delete(p_osc_copy)
	p_dcs := r_bytes(&r)
	p_dcs_copy := make([]u8, len(p_dcs))
	copy(p_dcs_copy, p_dcs)
	defer delete(p_dcs_copy)
	p_osc_overflow := r_bool(&r)
	p_esc_from_string := r_bool(&r)
	p_u8_cp := r_u32(&r)
	p_u8_rem := int(r_i32(&r))
	p_u8_min := r_u32(&r)
	p_malformed := r_u64(&r)

	primary_cap := int(r_u32(&r))
	primary_count := int(r_u32(&r))
	if !r.ok || primary_cap < 0 || primary_cap > 4000000 || primary_count < 0 || primary_count > primary_cap {
		return false
	}
	primary_cells := make([]grid.Cell, rows * cols)
	defer delete(primary_cells)
	for i in 0 ..< rows * cols {
		primary_cells[i] = r_cell(&r)
	}
	hist_lines := min(primary_count, primary_cap)
	history := make([]grid.Cell, hist_lines * cols)
	defer delete(history)
	for i in 0 ..< hist_lines * cols {
		history[i] = r_cell(&r)
	}
	alt_cells := make([]grid.Cell, rows * cols)
	defer delete(alt_cells)
	for i in 0 ..< rows * cols {
		alt_cells[i] = r_cell(&r)
	}
	if !r.ok {
		return false
	}

	// Apply geometry and grids.
	if t.cols != cols || t.rows != rows {
		terminal_resize(t, cols, rows)
	}
	t.cols = cols
	t.rows = rows
	resize(&t.tab_stops, cols)
	for i in 0 ..< min(cols, ntabs) {
		t.tab_stops[i] = tabs[i]
	}

	gp := &t.primary
	grid.set_scrollback_cap(gp, primary_cap)
	grid.clear_all(gp, grid.DEFAULT_CELL)
	grid.clear_scrollback(gp)
	for y in 0 ..< rows {
		row := grid.row_slice(gp, y)
		copy(row, primary_cells[y * cols:(y + 1) * cols])
	}
	if hist_lines > 0 {
		for i in 0 ..< hist_lines {
			grid.push_scrollback(gp, history[i * cols:(i + 1) * cols])
		}
	}
	ga := &t.alt
	grid.clear_all(ga, grid.DEFAULT_CELL)
	for y in 0 ..< rows {
		row := grid.row_slice(ga, y)
		copy(row, alt_cells[y * cols:(y + 1) * cols])
	}

	t.using_alt = using_alt
	t.cur_x = clamp(cur_x, 0, cols - 1)
	t.cur_y = clamp(cur_y, 0, rows - 1)
	t.wrap_pending = wrap_pending
	t.scroll_top = clamp(scroll_top, 0, rows - 1)
	t.scroll_bottom = clamp(scroll_bottom, t.scroll_top, rows - 1)
	t.pen_fg = pen_fg
	t.pen_bg = pen_bg
	t.pen_style = pen_style
	t.autowrap = b_autowrap
	t.origin_mode = b_origin
	t.insert_mode = b_insert
	t.cursor_keys_app = b_cursor_app
	t.keypad_app = b_keypad_app
	t.lnm = b_lnm
	t.cursor_visible = b_cursor_visible
	t.cursor_blink = b_cursor_blink
	t.bracketed_paste = b_bracketed
	t.focus_events = b_focus
	t.sync_output = b_sync
	t.alt_scroll = b_alt_scroll
	t.mouse_sgr = b_mouse_sgr
	t.mouse_urxvt = b_mouse_urxvt
	t.mouse_utf8 = b_mouse_utf8
	t.mouse_pixels = b_mouse_pixels
	t.cursor_style = cursor_style
	t.mouse_mode = mouse_mode
	t.kitty_flags = kitty_flags
	t.kitty_depth = clamp(kitty_depth, 0, 16)
	t.kitty_stack = kitty_stack
	t.charset_g0 = charset_g0
	t.charset_g1 = charset_g1
	t.charset_gl = charset_gl
	t.last_char = last_char
	t.saved = saved
	t.palette = palette
	t.base_palette = base_palette
	t.default_fg = default_fg
	t.default_bg = default_bg
	t.default_cursor = default_cursor
	t.osc_fg = osc_fg
	t.osc_bg = osc_bg
	t.osc_cursor = osc_cursor
	t.osc_fg_set = osc_fg_set
	t.osc_bg_set = osc_bg_set
	t.osc_cursor_set = osc_cursor_set
	clear(&t.title)
	for b in title_copy {
		append(&t.title, b)
	}
	clear(&t.cwd)
	for b in cwd_copy {
		append(&t.cwd, b)
	}
	t.cell_px_w = cell_px_w
	t.cell_px_h = cell_px_h
	t.dcs_priv = dcs_priv
	t.dcs_nparams = dcs_nparams
	t.dcs_params = dcs_params
	t.dcs_ninter = dcs_ninter
	t.dcs_inter = dcs_inter
	t.dcs_final = dcs_final
	t.xtgettcap = xtgettcap

	p := &t.parser
	p.state = p_state
	p.priv = p_priv
	p.intermediates = p_inter
	p.n_inter = p_ninter
	p.params = p_params
	p.n_params = p_nparams
	clear(&p.osc)
	for b in p_osc_copy {
		append(&p.osc, b)
	}
	clear(&p.dcs)
	for b in p_dcs_copy {
		append(&p.dcs, b)
	}
	p.osc_overflow = p_osc_overflow
	p.esc_from_string = p_esc_from_string
	p.u8_cp = p_u8_cp
	p.u8_rem = p_u8_rem
	p.u8_min = p_u8_min
	p.malformed = p_malformed

	clear(&t.responses)
	t.responses_enabled = true
	clear(&t.clipboard_pending)
	t.clipboard_ready = false
	t.generation += 1
	return true
}

// snapshot_describe returns a short human readable summary of a snapshot
// buffer without restoring it.
snapshot_describe :: proc(data: []u8) -> string {
	if len(data) < 16 || string(data[0:4]) != SNAPSHOT_MAGIC {
		return "invalid snapshot"
	}
	r := Snapshot_Reader{data = data, pos = 4, ok = true}
	ver := r_u32(&r)
	cols := r_u32(&r)
	rows := r_u32(&r)
	return fmt.tprintf("snapshot v%d %dx%d (%d bytes)", ver, cols, rows, len(data))
}
