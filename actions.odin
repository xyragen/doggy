// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Actions, selection helpers, search overlay, URL opening, and frame
// assembly for the renderer.

package main

import "core:fmt"
import "core:strings"
import cfg "src/config"
import grid "src/grid"
import render "src/render"
import sys "src/sys"
import vt "src/vt"
import window "src/window"

// perform_action runs a built in key binding action.
perform_action :: proc(a: ^App, action: string, info: window.Key_Info) {
	switch action {
	case cfg.ACTION_COPY:
		txt := selection_text(a)
		if len(txt) > 0 {
			window.window_set_clipboard(a.win, transmute([]u8)txt, false)
		}
		delete(txt)
	case cfg.ACTION_PASTE:
		a.clipboard_primary = false
		window.window_request_clipboard(a.win, false)
	case cfg.ACTION_SEARCH_OPEN:
		if a.search_open {
			close_search(a)
		} else {
			open_search(a)
		}
	case cfg.ACTION_FONT_SIZE_DELTA:
		adjust_font_size(a, info)
	case cfg.ACTION_SPAWN_WINDOW:
		spawn_new_window(a)
	case cfg.ACTION_DETACH_SESSION:
		app_detach(a)
	case cfg.ACTION_TOGGLE_FULLSCREEN:
		window.window_control(a.win, .Toggle_Fullscreen)
	case cfg.ACTION_TOGGLE_MAXIMIZE:
		window.window_control(a.win, .Toggle_Maximize)
	case cfg.ACTION_MINIMIZE:
		window.window_control(a.win, .Minimize)
	}
}

// adjust_font_size zooms the font with ctrl+equal or ctrl+minus, and resets
// the zoom with ctrl+0.
adjust_font_size :: proc(a: ^App, info: window.Key_Info) {
	if info.keysym == 0x30 {
		a.zoom = 0
		rebuild_fonts(a)
		return
	}
	delta: f32 = 1.0
	if info.keysym == 0x2D {
		delta = -1.0
	}
	current := clamp(a.cfg.font.size + a.zoom + delta, 4.0, 96.0)
	a.zoom = current - a.cfg.font.size
	if a.zoom == 0 {
		a.zoom = 0
	}
	rebuild_fonts(a)
}

// spawn_detached starts argv in a new session with a double fork so the
// parent never keeps a zombie child around.
@(private = "file")
spawn_detached :: proc(argv: [^]cstring) -> bool {
	pid := sys.fork()
	if pid < 0 {
		return false
	}
	if pid > 0 {
		status: i32
		sys.waitpid(pid, &status, 0)
		return true
	}
	sys.setsid()
	pid2 := sys.fork()
	if pid2 > 0 {
		sys._exit(0)
	}
	if pid2 < 0 {
		sys._exit(127)
	}
	sys.close_extra_fds()
	sys.execvp(argv[0], argv)
	sys._exit(127)
	return false
}

// spawn_new_window forks and execs a fresh doggy process.
spawn_new_window :: proc(a: ^App) {
	argv := [3]cstring{cstring("/proc/self/exe"), cstring("--new-session"), nil}
	if !spawn_detached(&argv[0]) {
		push_diag_str(a, "cannot start new window")
	}
}

// ------------------------------------------------------------ selection

// order_selection normalizes the anchor and drag end so start <= end. The end
// position is exclusive.
order_selection :: proc(a: ^App) {
	if a.sel_anchor_line > a.sel_end_line ||
	   (a.sel_anchor_line == a.sel_end_line && a.sel_anchor_col > a.sel_end_col) {
		tl := a.sel_anchor_line
		tc := a.sel_anchor_col
		a.sel_anchor_line = a.sel_end_line
		a.sel_anchor_col = a.sel_end_col
		a.sel_end_line = tl
		a.sel_end_col = tc
	}
	empty := a.sel_anchor_line == a.sel_end_line && a.sel_anchor_col >= a.sel_end_col
	if a.sel_selecting {
		a.sel_active = !empty
	} else if empty {
		a.sel_active = false
	}
}

// selection_text extracts the selected cells as UTF-8 text. Trailing blanks
// are trimmed per line and lines are joined with newlines.
selection_text :: proc(a: ^App) -> string {
	if !a.sel_active {
		return strings.clone("")
	}
	g := vt.terminal_grid(&a.term)
	sline := a.sel_anchor_line
	scol := a.sel_anchor_col
	eline := a.sel_end_line
	ecol := a.sel_end_col
	out := strings.builder_make()
	line_b := strings.builder_make()
	defer strings.builder_destroy(&line_b)
	prev_wrapped := false
	for ln in sline ..= eline {
		line := grid.line_at(g, ln)
		if line == nil {
			prev_wrapped = false
			continue
		}
		c0 := scol if ln == sline else 0
		c1 := ecol if ln == eline else g.cols
		c0 = clamp(c0, 0, g.cols)
		c1 = clamp(c1, 0, g.cols)
		strings.builder_reset(&line_b)
		last_non_space := 0
		for x in c0 ..< c1 {
			cell := line[x]
			if cell.width == 0 {
				continue
			}
			cp := cell.cp
			if cp == 0 {
				cp = ' '
			}
			write_utf8_builder(&line_b, cp)
			if cp != ' ' {
				last_non_space = strings.builder_len(line_b)
			}
		}
		wrapped := len(line) > 0 && (line[len(line) - 1].flags & grid.FLAG_WRAPPED) != 0
		if ln > sline && !prev_wrapped {
			strings.write_byte(&out, '\n')
		}
		if wrapped {
			// Soft wrapped rows keep their full width and join the next row.
			strings.write_bytes(&out, line_b.buf[:])
		} else if last_non_space > 0 {
			strings.write_bytes(&out, line_b.buf[:last_non_space])
		}
		prev_wrapped = wrapped
	}
	return strings.to_string(out)
}

// word_char reports whether a code point belongs to a selectable word.
ascii_word_char :: proc(cp: u32) -> bool {
	if cp >= 'a' && cp <= 'z' || cp >= 'A' && cp <= 'Z' || cp >= '0' && cp <= '9' {
		return true
	}
	if cp == '_' || cp == '-' || cp == '.' || cp == '/' || cp == '~' {
		return true
	}
	if cp == 0x3A || cp == '@' || cp == '?' || cp == '&' || cp == '=' || cp == '%' || cp == '#' || cp == '+' {
		return true
	}
	return cp >= 0x80
}

// select_word_at selects the word that contains (line, col). Non word cells
// select the single cell under the cursor.
select_word_at :: proc(a: ^App, line, col: int) {
	g := vt.terminal_grid(&a.term)
	row := grid.line_at(g, line)
	if row == nil {
		return
	}
	c := clamp(col, 0, g.cols - 1)
	if row[c].width == 0 && c > 0 {
		c -= 1
	}
	start := c
	end := c + 1
	if ascii_word_char(row[c].cp) {
		for start > 0 && ascii_word_char(row[start - 1].cp) {
			start -= 1
		}
		for end < g.cols && ascii_word_char(row[end].cp) {
			end += 1
		}
	}
	a.sel_anchor_line = line
	a.sel_anchor_col = start
	a.sel_end_line = line
	a.sel_end_col = end
	a.sel_active = true
}

// select_line_at selects the full visible row at line.
select_line_at :: proc(a: ^App, line: int) {
	a.sel_anchor_line = line
	a.sel_anchor_col = 0
	a.sel_end_line = line
	a.sel_end_col = a.term.cols
	a.sel_active = true
}

// ------------------------------------------------------------ search

open_search :: proc(a: ^App) {
	a.search_open = true
	run_search(a)
}

close_search :: proc(a: ^App) {
	a.search_open = false
	a.search_len = 0
	clear(&a.search_matches)
	clear(&a.marks)
	a.search_current = 0
}

run_search :: proc(a: ^App) {
	search_recompute(a, 0, true)
}

// refresh_search rebuilds matches after new output without moving the
// viewport or dropping the current match index.
refresh_search :: proc(a: ^App) {
	if !a.search_open || a.search_len == 0 {
		return
	}
	search_recompute(a, a.search_current, false)
}

@(private = "file")
search_recompute :: proc(a: ^App, keep: int, scroll: bool) {
	clear(&a.search_matches)
	clear(&a.marks)
	a.search_current = 0
	if a.search_len == 0 {
		return
	}
	q: [128]u32
	for i in 0 ..< a.search_len {
		q[i] = u32(a.search_query[i])
	}
	g := vt.terminal_grid(&a.term)
	res := grid.find(g, q[:a.search_len])
	for m in res {
		append(&a.search_matches, m)
	}
	delete(res)
	for m in a.search_matches {
		append(&a.marks, render.Mark{line = m.line, start = m.start, end = m.end})
	}
	if len(a.search_matches) > 0 {
		a.search_current = clamp(keep, 0, len(a.search_matches) - 1)
		if scroll {
			search_scroll_to(a, a.search_current)
		}
	}
}

search_next :: proc(a: ^App, dir: int) {
	if len(a.search_matches) == 0 {
		return
	}
	n := len(a.search_matches)
	a.search_current = ((a.search_current + dir) % n + n) % n
	search_scroll_to(a, a.search_current)
}

search_scroll_to :: proc(a: ^App, idx: int) {
	if idx < 0 || idx >= len(a.search_matches) {
		return
	}
	m := a.search_matches[idx]
	g := vt.terminal_grid(&a.term)
	if a.term.using_alt || g.sb_count == 0 {
		a.view_offset = 0
		return
	}
	if m.line >= g.sb_count {
		a.view_offset = 0
		return
	}
	off := g.sb_count - m.line + a.rows / 3
	a.view_offset = clamp(off, 0, g.sb_count)
}

// ------------------------------------------------------------ URLs

// url_at returns the URL under the given line and column, or an empty string.
url_at :: proc(a: ^App, line_idx, col: int) -> string {
	g := vt.terminal_grid(&a.term)
	line := grid.line_at(g, line_idx)
	if line == nil {
		return strings.clone("")
	}
	n := len(line)
	// Decode the row into a simple byte string; URLs are ASCII only.
	plain := make([dynamic]u8, 0, n)
	defer delete(plain)
	for i in 0 ..< n {
		c := line[i]
		if c.width == 0 {
			continue
		}
		cp := c.cp
		if cp >= 0x20 && cp < 0x7F {
			append(&plain, u8(cp))
		} else {
			append(&plain, ' ')
		}
	}
	s := string(plain[:])
	start := 0
	for start < len(s) {
		idx := strings.index(s[start:], "http")
		if idx < 0 {
			break
		}
		p := start + idx
		scheme_len := 0
		if strings.has_prefix(s[p:], "https://") {
			scheme_len = 8
		} else if strings.has_prefix(s[p:], "http://") {
			scheme_len = 7
		} else {
			start = p + 4
			continue
		}
		end := p + scheme_len
		for end < len(s) {
			ch := s[end]
			if ch == ' ' || ch == '\t' || ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == '`' {
				break
			}
			end += 1
		}
		if col >= p && col < end {
			return strings.clone(s[p:end])
		}
		start = end
	}
	return strings.clone("")
}

// open_url launches xdg-open for an http or https URL.
open_url :: proc(url: string) {
	if !strings.has_prefix(url, "http://") && !strings.has_prefix(url, "https://") {
		return
	}
	curl := strings.clone_to_cstring(url)
	defer delete(curl)
	argv := [2]cstring{curl, nil}
	_ = spawn_detached(&argv[0])
}

// ------------------------------------------------------------ overlays

@(private = "file")
overlay_add :: proc(a: ^App, row, col, width: int, fg, bg: u32, text: string) {
	idx := len(a.overlay_lines)
	if idx >= len(a.overlay_bufs) {
		append(&a.overlay_bufs, make([dynamic]u8))
	}
	buf := &a.overlay_bufs[idx]
	clear(buf)
	for b in transmute([]u8)text {
		append(buf, b)
	}
	append(&a.overlay_lines, render.Overlay_Line{
		row   = row,
		col   = col,
		width = width,
		text  = buf[:],
		count = len(buf),
		fg    = fg,
		bg    = bg,
	})
}

build_overlays :: proc(a: ^App) {
	clear(&a.overlay_lines)
	row := 0
	if a.search_open {
		total := len(a.search_matches)
		pos := 0
		if total > 0 {
			pos = a.search_current + 1
		}
		line := fmt.aprintf("/%s  [%d/%d]", string(a.search_query[:a.search_len]), pos, total)
		overlay_add(a, 0, 0, a.cols, 0xFFFFFFFF, 0xFF1F3A5F, line)
		delete(line)
		row = 1
	}
	if a.confirm_pending {
		overlay_add(a, 0, 0, a.cols, 0xFF1E1E1E, 0xFFFFD75F, "Close doggy? Press y to confirm, any other key to cancel")
	}
	if a.preedit_active && a.preedit_len > 0 && !a.search_open && a.view_offset == 0 {
		col := clamp(a.term.cur_x, 0, max(a.cols - 1, 0))
		row := clamp(a.term.cur_y, 0, max(a.rows - 1, 0))
		width := max(a.cols - col, 1)
		overlay_add(a, row, col, width, vt.terminal_fg(&a.term), 0xFF1F3A5F, string(a.preedit[:a.preedit_len]))
	}
	now := now_seconds()
	if now < a.diag_until && len(a.diag) > 0 {
		msg := a.diag[len(a.diag) - 1]
		text := fmt.aprintf("! %s", msg)
		overlay_add(a, row, 0, a.cols, 0xFFFFFFFF, 0xFF7F1D1D, text)
		delete(text)
	}
}

// ------------------------------------------------------------ frame

build_frame :: proc(a: ^App) {
	t := &a.term
	g := vt.terminal_grid(t)

	max_offset := g.sb_count
	if t.using_alt {
		max_offset = 0
	}
	a.view_offset = clamp(a.view_offset, 0, max_offset)
	top := g.sb_count - a.view_offset

	clear(&a.frame_lines)
	for r in 0 ..< t.rows {
		line := grid.line_at(g, top + r)
		append(&a.frame_lines, line)
	}

	// Wayland compositors blend buffer alpha, so the renderer applies window
	// opacity directly. X11 uses _NET_WM_WINDOW_OPACITY instead.
	opacity := f32(1.0)
	if a.win != nil && a.win.backend == .Wayland {
		opacity = clamp(a.cfg.window.opacity, 0.0, 1.0)
	}

	sel := render.Selection{}
	if a.sel_active {
		sline := a.sel_anchor_line
		scol := a.sel_anchor_col
		eline := a.sel_end_line
		ecol := a.sel_end_col
		nonempty := !(sline == eline && scol >= ecol)
		if nonempty {
			sel = render.Selection{
				active     = true,
				start_line = sline,
				start_col  = scol,
				end_line   = eline,
				end_col    = ecol,
			}
		}
	}

	a.frame = render.Frame{
		cols          = t.cols,
		rows          = t.rows,
		line_offset   = top,
		cell_w        = a.cell_w,
		cell_h        = a.cell_h,
		origin_x      = a.origin_x,
		origin_y      = a.origin_y,
		width_px      = a.win.width,
		height_px     = a.win.height,
		default_fg    = vt.terminal_fg(t),
		default_bg    = vt.terminal_bg(t),
		cursor_color  = vt.terminal_cursor_color(t),
		selection_fg  = a.cfg.colors.selection_fg,
		selection_bg  = a.cfg.colors.selection_bg,
		cursor_x      = t.cur_x,
		cursor_y      = t.cur_y,
		cursor_visible = t.cursor_visible && a.view_offset == 0 && (a.blink_on || !t.cursor_blink),
		cursor_style  = t.cursor_style,
		selection     = sel,
		marks         = a.marks[:],
		current_mark  = a.search_current,
		overlays      = a.overlay_lines[:],
		scroll_total  = 0 if t.using_alt else g.sb_count,
		scroll_offset = 0 if t.using_alt else a.view_offset,
		opacity       = opacity,
	}
	a.frame.lines = a.frame_lines
}

render_app :: proc(a: ^App) {
	build_frame(a)
	build_overlays(a)
	a.frame.overlays = a.overlay_lines[:]
	window.window_set_ime_cursor(
		a.win,
		i32(a.origin_x + f32(a.term.cur_x) * a.cell_w),
		i32(a.origin_y + f32(a.term.cur_y) * a.cell_h),
		i32(a.cell_w),
		i32(a.cell_h),
	)
	if a.render_ready {
		render.renderer_render(&a.rend, &a.frame)
	}
}
