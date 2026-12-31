// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Terminal grid and scrollback ring buffer.
//
// Cell is 16 bytes so a full 200x50 viewport fits in 160 KiB and stays in CPU
// cache while large outputs are parsed. The grid stores rows in a flat array.
// Scrollback lines live in a fixed ring buffer; line indexing is exposed as a
// combined oldest-to-newest view so search and selection can run directly on
// the in-memory buffer.

package grid

// Style bit flags stored in Cell.style.
ST_BOLD       :: u16(1 << 0)
ST_FAINT      :: u16(1 << 1)
ST_ITALIC     :: u16(1 << 2)
ST_UNDERLINE  :: u16(1 << 3)
ST_BLINK      :: u16(1 << 4)
ST_INVERT     :: u16(1 << 5)
ST_INVISIBLE  :: u16(1 << 6)
ST_STRIKE     :: u16(1 << 7)
ST_OVERLINE   :: u16(1 << 8)
// Underline style is packed in bits 9..11 (0 single, 1 double, 2 curly,
// 3 dotted, 4 dashed). ST_UNDERLINE is set for every style.
ST_UL_SHIFT   :: u32(9)
ST_UL_MASK    :: u16(0x7 << 9)

// Cell flags.
FLAG_WRAPPED :: u8(1 << 0) // line was soft wrapped at its end

// A single terminal cell. Colors are 0 for "terminal default" or ARGB with
// the top byte 0xFF for an explicit color. width is 2 for the leading half of
// a wide character, 0 for its trailing half, 1 for a normal cell.
Cell :: struct {
	cp:    u32,
	fg:    u32,
	bg:    u32,
	style: u16,
	width: u8,
	flags: u8,
}

#assert(size_of(Cell) == 16)

DEFAULT_CELL :: Cell{cp = ' ', width = 1}

// Grid is one screen buffer (primary or alternate). The primary grid owns
// scrollback; the alternate grid is created with use_scrollback=false.
Grid :: struct {
	cols:           int,
	rows:           int,
	cells:          [dynamic]Cell,
	sb_cap:         int,       // maximum history lines (0 disables history)
	sb_ring:        []Cell,    // ring buffer of sb_cap * cols cells, lazily allocated
	sb_count:       int,       // number of valid history lines (<= sb_cap)
	sb_head:        int,       // ring line index where the next line is written
	sb_pushed:      u64,       // total history lines pushed since init
	use_scrollback: bool,
}

// init prepares a grid of rows x cols blank cells. scrollback_lines is the
// ring capacity; it is ignored when use_scrollback is false.
init :: proc(g: ^Grid, cols, rows, scrollback_lines: int, use_scrollback := true) {
	g.cols = max(cols, 1)
	g.rows = max(rows, 1)
	g.use_scrollback = use_scrollback
	g.sb_cap = max(scrollback_lines, 0) if use_scrollback else 0
	g.cells = make([dynamic]Cell, g.cols * g.rows)
	clear_all(g, DEFAULT_CELL)
	g.sb_count = 0
	g.sb_head = 0
	g.sb_pushed = 0
	g.sb_ring = nil
}

// destroy frees all memory owned by the grid.
destroy :: proc(g: ^Grid) {
	delete(g.cells)
	if g.sb_ring != nil {
		delete(g.sb_ring)
		g.sb_ring = nil
	}
	g.sb_count = 0
	g.sb_head = 0
}

// blank returns the blank cell used by normal erases: space with default
// foreground and no attributes, keeping only the background color.
blank_cell :: proc(bg: u32 = 0) -> Cell {
	return Cell{cp = ' ', fg = 0, bg = bg, style = 0, width = 1}
}

// cell_ptr returns a pointer to (x, y) or nil when out of bounds. The pointer
// is invalidated by resize.
cell_ptr :: proc(g: ^Grid, x, y: int) -> ^Cell {
	if x < 0 || x >= g.cols || y < 0 || y >= g.rows {
		return nil
	}
	return &g.cells[y * g.cols + x]
}

// get returns the cell at (x, y), or the default cell when out of bounds.
get :: proc(g: ^Grid, x, y: int) -> Cell {
	p := cell_ptr(g, x, y)
	if p == nil {
		return DEFAULT_CELL
	}
	return p^
}

// clear_all fills the whole active area.
clear_all :: proc(g: ^Grid, c: Cell) {
	for i in 0 ..< len(g.cells) {
		g.cells[i] = c
	}
}

row_slice :: proc(g: ^Grid, y: int) -> []Cell {
	return g.cells[y * g.cols:(y + 1) * g.cols]
}

// set_size allocates a new history ring with the given line capacity. The
// most recent lines are preserved when shrinking or growing.
set_scrollback_cap :: proc(g: ^Grid, lines: int) {
	cap := max(lines, 0)
	if !g.use_scrollback {
		cap = 0
	}
	if cap == g.sb_cap {
		return
	}
	if cap == 0 {
		if g.sb_ring != nil {
			delete(g.sb_ring)
			g.sb_ring = nil
		}
		g.sb_cap = 0
		g.sb_count = 0
		g.sb_head = 0
		return
	}
	if g.sb_ring == nil {
		g.sb_cap = cap
		return // ring is allocated on the first push
	}
	old_cap := g.sb_cap
	old_head := g.sb_head
	old_ring := g.sb_ring
	cols := g.cols
	keep := min(g.sb_count, cap)
	new_ring := make([]Cell, cap * cols)
	for i in 0 ..< keep {
		src_idx := g.sb_count - keep + i // oldest kept line
		start := (old_head - g.sb_count + src_idx) % old_cap
		if start < 0 {
			start += old_cap
		}
		copy(new_ring[i * cols:(i + 1) * cols], old_ring[start * cols:(start + 1) * cols])
	}
	delete(old_ring)
	g.sb_ring = new_ring
	g.sb_cap = cap
	g.sb_count = keep
	g.sb_head = keep % cap
}

// ring_line_ptr returns the ring line with logical history index idx
// (0 = oldest valid line). Caller must ensure 0 <= idx < sb_count.
@(private = "file")
ring_line_ptr :: proc(g: ^Grid, idx: int) -> []Cell {
	cap := g.sb_cap
	start := (g.sb_head - g.sb_count + idx) % cap
	if start < 0 {
		start += cap
	}
	return g.sb_ring[start * g.cols:(start + 1) * g.cols]
}

// push_scrollback copies one screen row into the history ring.
push_scrollback :: proc(g: ^Grid, row: []Cell) {
	if !g.use_scrollback || g.sb_cap <= 0 {
		return
	}
	if g.sb_ring == nil {
		g.sb_ring = make([]Cell, g.sb_cap * g.cols)
		g.sb_head = 0
		g.sb_count = 0
	}
	dst := g.sb_ring[g.sb_head * g.cols:(g.sb_head + 1) * g.cols]
	copy(dst, row)
	g.sb_head = (g.sb_head + 1) % g.sb_cap
	g.sb_pushed += 1
	if g.sb_count < g.sb_cap {
		g.sb_count += 1
	}
}

// clear_scrollback drops every history line but keeps the ring allocation.
clear_scrollback :: proc(g: ^Grid) {
	g.sb_count = 0
	g.sb_head = 0
	g.sb_pushed = 0
}

// line_count returns history plus active rows.
line_count :: proc(g: ^Grid) -> int {
	return g.sb_count + g.rows
}

// line_at returns the cell slice for a combined line index:
// 0 .. sb_count-1 are history lines (oldest first), sb_count .. are screen
// rows. Returns nil when out of range. Do not keep the slice across edits.
line_at :: proc(g: ^Grid, line_idx: int) -> []Cell {
	if line_idx < 0 || line_idx >= line_count(g) {
		return nil
	}
	if line_idx < g.sb_count {
		return ring_line_ptr(g, line_idx)
	}
	return row_slice(g, line_idx - g.sb_count)
}

// Replace neighbor glyph halves when a wide character is partially erased.
@(private = "file")
fix_neighbor_width :: proc(g: ^Grid, x, y: int) {
	idx := y * g.cols + x
	if x > 0 && g.cells[idx].width == 0 {
		lead := &g.cells[idx - 1]
		if lead.width == 2 {
			lead.cp = ' '
			lead.width = 1
		}
	}
	if x + 1 < g.cols && g.cells[idx].width == 2 {
		trail := &g.cells[idx + 1]
		if trail.width == 0 {
			trail.cp = ' '
			trail.width = 1
		}
	}
}

// clear_cell erases one cell, repairing any wide character split by the erase.
clear_cell :: proc(g: ^Grid, x, y: int, c: Cell) {
	if x < 0 || x >= g.cols || y < 0 || y >= g.rows {
		return
	}
	fix_neighbor_width(g, x, y)
	g.cells[y * g.cols + x] = c
}

// erase_range erases columns [x0, x1] on row y with c. Partial coverage of a
// wide character also clears its other half.
erase_range :: proc(g: ^Grid, y, x0, x1: int, c: Cell) {
	if y < 0 || y >= g.rows {
		return
	}
	a := clamp(x0, 0, g.cols - 1)
	b := clamp(x1, 0, g.cols - 1)
	if a > b {
		return
	}
	base := y * g.cols
	// If the erase starts on the trailing half of a wide glyph, clear the lead.
	if a > 0 && g.cells[base + a].width == 0 {
		lead := &g.cells[base + a - 1]
		if lead.width == 2 {
			lead.cp = ' '
			lead.width = 1
		}
	}
	// If the cell just after the range is the trailing half of a wide glyph
	// whose lead is inside the range, make the trailing half a blank.
	if b + 1 < g.cols {
		nxt := base + b + 1
		if g.cells[nxt].width == 0 {
			trail := &g.cells[nxt]
			trail.cp = ' '
			trail.width = 1
		}
	}
	// If the last erased cell is the lead half of a wide glyph, clear its
	// trailing half outside the range.
	if g.cells[base + b].width == 2 && b + 1 < g.cols {
		trail := &g.cells[base + b + 1]
		if trail.width == 0 {
			trail.cp = ' '
			trail.width = 1
		}
	}
	for x in a ..= b {
		g.cells[base + x] = c
	}
}

// erase_box erases the inclusive rectangle [x0..x1] x [y0..y1].
erase_box :: proc(g: ^Grid, x0, y0, x1, y1: int, c: Cell) {
	for y in max(y0, 0) ..= min(y1, g.rows - 1) {
		erase_range(g, y, x0, x1, c)
	}
}

// put_cell writes c at (x, y), handling both halves of wide characters. When
// c.width == 2 the trailing half must fit on the row; otherwise false is
// returned and nothing is changed.
put_cell :: proc(g: ^Grid, x, y: int, c: Cell) -> bool {
	if x < 0 || x >= g.cols || y < 0 || y >= g.rows {
		return false
	}
	if c.width == 2 && x + 1 >= g.cols {
		return false
	}
	fix_neighbor_width(g, x, y)
	base := y * g.cols
	g.cells[base + x] = c
	if c.width == 2 {
		trail := Cell{cp = 0, fg = c.fg, bg = c.bg, style = c.style, width = 0}
		g.cells[base + x + 1] = trail
	}
	return true
}

// scroll_up scrolls rows [top..bottom] up by n lines and fills the new bottom
// lines with blank. When record is true and top == 0, the lines leaving the
// top of the grid are copied into scrollback history.
scroll_up :: proc(g: ^Grid, top_in, bottom_in, n_in: int, blank: Cell, record: bool) {
	top := max(top_in, 0)
	bottom := min(bottom_in, g.rows - 1)
	if top > bottom || n_in <= 0 {
		return
	}
	count := bottom - top + 1
	n := min(n_in, count)
	if record && top == 0 && g.use_scrollback {
		for i in 0 ..< n {
			push_scrollback(g, row_slice(g, i))
		}
	}
	for y in top ..= bottom - n {
		copy(row_slice(g, y), row_slice(g, y + n))
	}
	for y in bottom - n + 1 ..= bottom {
		for x in 0 ..< g.cols {
			g.cells[y * g.cols + x] = blank
		}
	}
}

// scroll_down scrolls rows [top..bottom] down by n lines and fills the new
// top lines with blank.
scroll_down :: proc(g: ^Grid, top_in, bottom_in, n_in: int, blank: Cell) {
	top := max(top_in, 0)
	bottom := min(bottom_in, g.rows - 1)
	if top > bottom || n_in <= 0 {
		return
	}
	count := bottom - top + 1
	n := min(n_in, count)
	for y := bottom; y >= top + n; y -= 1 {
		copy(row_slice(g, y), row_slice(g, y - n))
	}
	for y in top ..< top + n {
		for x in 0 ..< g.cols {
			g.cells[y * g.cols + x] = blank
		}
	}
}

// scrollback_row returns the mutable slice for logical history line idx.
scrollback_row :: proc(g: ^Grid, idx: int) -> []Cell {
	if idx < 0 || idx >= g.sb_count {
		return nil
	}
	return ring_line_ptr(g, idx)
}

// resize changes the active grid dimensions and preserves the overlapping
// top-left area. Scrollback is preserved and re-laid out for a new width.
resize :: proc(g: ^Grid, new_cols_in, new_rows_in: int) {
	new_cols := max(new_cols_in, 1)
	new_rows := max(new_rows_in, 1)
	if new_cols == g.cols && new_rows == g.rows {
		return
	}
	old_cols := g.cols
	old_rows := g.rows
	new_cells := make([dynamic]Cell, new_cols * new_rows)
	for i in 0 ..< len(new_cells) {
		new_cells[i] = DEFAULT_CELL
	}
	copy_cols := min(old_cols, new_cols)
	copy_rows := min(old_rows, new_rows)
	for y in 0 ..< copy_rows {
		copy(new_cells[y * new_cols:y * new_cols + copy_cols], g.cells[y * old_cols:y * old_cols + copy_cols])
	}
	delete(g.cells)
	g.cells = new_cells
	g.cols = new_cols
	g.rows = new_rows

	// Rebuild the history ring for the new width, keeping recent lines.
	if g.sb_ring != nil {
		cap := g.sb_cap
		old_head := g.sb_head
		new_ring := make([]Cell, cap * new_cols)
		for i in 0 ..< len(new_ring) {
			new_ring[i] = DEFAULT_CELL
		}
		for i in 0 ..< g.sb_count {
			start := (old_head - g.sb_count + i) % cap
			if start < 0 {
				start += cap
			}
			src := g.sb_ring[start * old_cols:start * old_cols + old_cols]
			keep := min(old_cols, new_cols)
			copy(new_ring[i * new_cols:i * new_cols + keep], src[:keep])
		}
		delete(g.sb_ring)
		g.sb_ring = new_ring
		g.sb_head = g.sb_count % cap
	}
}

// Match is a search hit in combined line coordinates.
Match :: struct {
	line:  int, // combined line index (history + screen)
	start: int, // first column
	end:   int, // exclusive last column
}

@(private = "file")
ascii_fold :: proc(r: u32) -> u32 {
	if r >= 'A' && r <= 'Z' {
		return r + 32
	}
	return r
}

// find searches every history and screen line for query, case-insensitively
// for ASCII letters. Matches never cross a line boundary and wide cells are
// matched by their leading code point. Returns matches in top-to-bottom
// order.
find :: proc(g: ^Grid, query: []u32, limit := 4096) -> [dynamic]Match {
	matches: [dynamic]Match
	if len(query) == 0 {
		return matches
	}
	total := line_count(g)
	for ln in 0 ..< total {
		line := line_at(g, ln)
		if line == nil {
			continue
		}
		// Build a compact rune list with column positions for this line.
		for start_col in 0 ..< len(line) {
			if len(matches) >= limit {
				return matches
			}
			c := line[start_col]
			if c.width == 0 || c.cp == 0 {
				continue
			}
			if ascii_fold(c.cp) != ascii_fold(query[0]) {
				continue
			}
			col := start_col
			qi := 0
			for qi < len(query) && col < len(line) {
				cc := line[col]
				if cc.width == 0 {
					col += 1
					continue
				}
				if ascii_fold(cc.cp) != ascii_fold(query[qi]) {
					break
				}
				col += int(max(cc.width, 1))
				qi += 1
			}
			if qi == len(query) {
				append(&matches, Match{line = ln, start = start_col, end = col})
			}
		}
	}
	return matches
}

// line_text copies the printable characters of a line into out, replacing the
// trailing half of wide characters with nothing. Returns the number of bytes
// written, truncated to the buffer size.
line_text :: proc(line: []Cell, out: []u8) -> int {
	// Minimal UTF-8 encoder, enough for titles and clipboard selection.
	n := 0
	for c in line {
		if c.width == 0 || c.cp == 0 {
			continue
		}
		cp := c.cp
		if cp < 0x80 {
			if n < len(out) { out[n] = u8(cp); n += 1 }
		} else if cp < 0x800 {
			if n + 1 < len(out) {
				out[n] = u8(0xC0 | (cp >> 6))
				out[n + 1] = u8(0x80 | (cp & 0x3F))
				n += 2
			}
		} else if cp < 0x10000 {
			if n + 2 < len(out) {
				out[n] = u8(0xE0 | (cp >> 12))
				out[n + 1] = u8(0x80 | ((cp >> 6) & 0x3F))
				out[n + 2] = u8(0x80 | (cp & 0x3F))
				n += 3
			}
		} else {
			if n + 3 < len(out) {
				out[n] = u8(0xF0 | (cp >> 18))
				out[n + 1] = u8(0x80 | ((cp >> 12) & 0x3F))
				out[n + 2] = u8(0x80 | ((cp >> 6) & 0x3F))
				out[n + 3] = u8(0x80 | (cp & 0x3F))
				n += 4
			}
		}
	}
	return n
}

// copy_cells_into copies a line into dst, padding with pad when dst is wider.
copy_cells_into :: proc(dst: []Cell, src: []Cell, pad: Cell) {
	for i in 0 ..< len(dst) {
		if i < len(src) {
			dst[i] = src[i]
		} else {
			dst[i] = pad
		}
	}
}

// byte_size_of_cell is used by tests to guard the packed layout contract.
byte_size_of_cell :: proc() -> int {
	return size_of(Cell)
}
