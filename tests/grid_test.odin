// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Grid layout, wide character repair, scrollback ring, and search tests.

package tests

import "core:testing"
import grid "../src/grid"

@(test)
test_cell_is_packed_16_bytes :: proc(t: ^testing.T) {
	testing.expect_value(t, grid.byte_size_of_cell(), 16)
}

@(test)
test_grid_erase_range_repairs_wide_halves :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.init(&g, 6, 2, 0, false)
	defer grid.destroy(&g)
	wide := grid.Cell{cp = 0x4E2D, width = 2}
	testing.expect(t, grid.put_cell(&g, 2, 0, wide))
	// Erasing only the trailing half turns the lead into a space.
	grid.erase_range(&g, 0, 3, 3, grid.blank_cell())
	testing.expect_value(t, grid.get(&g, 2, 0).cp, u32(' '))
	testing.expect_value(t, grid.get(&g, 2, 0).width, u8(1))
	// Erasing only the lead turns the trailing half into a space.
	testing.expect(t, grid.put_cell(&g, 4, 0, wide))
	grid.erase_range(&g, 0, 4, 4, grid.blank_cell())
	testing.expect_value(t, grid.get(&g, 5, 0).cp, u32(' '))
	testing.expect_value(t, grid.get(&g, 5, 0).width, u8(1))
}

@(test)
test_grid_scrollback_ring_wraps :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.init(&g, 4, 2, 3, true)
	defer grid.destroy(&g)
	// Push 5 lines through scroll_up: cap 3 keeps lines 2, 3, 4
	for i in 0 ..< 5 {
		row := grid.row_slice(&g, 0)
		row[0] = grid.Cell{cp = u32('0' + i), width = 1}
		grid.scroll_up(&g, 0, 1, 1, grid.blank_cell(), true)
	}
	testing.expect_value(t, g.sb_count, 3)
	oldest := grid.line_at(&g, 0)
	middle := grid.line_at(&g, 1)
	newest := grid.line_at(&g, 2)
	testing.expect_value(t, oldest[0].cp, u32('2'))
	testing.expect_value(t, middle[0].cp, u32('3'))
	testing.expect_value(t, newest[0].cp, u32('4'))
}

@(test)
test_grid_resize_preserves_scrollback_width :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.init(&g, 6, 2, 4, true)
	defer grid.destroy(&g)
	for i in 0 ..< 3 {
		row := grid.row_slice(&g, 0)
		for x in 0 ..< 6 {
			row[x] = grid.Cell{cp = u32('a' + i), width = 1}
		}
		grid.scroll_up(&g, 0, 1, 1, grid.blank_cell(), true)
	}
	grid.resize(&g, 4, 2)
	testing.expect_value(t, g.sb_count, 3)
	oldest := grid.line_at(&g, 0)
	testing.expect_value(t, len(oldest), 4)
	testing.expect_value(t, oldest[0].cp, u32('a'))
	testing.expect_value(t, oldest[3].cp, u32('a'))
	// Shrinking the scrollback capacity keeps the newest lines.
	grid.set_scrollback_cap(&g, 2)
	testing.expect_value(t, g.sb_count, 2)
	oldest = grid.line_at(&g, 0)
	testing.expect_value(t, oldest[0].cp, u32('b'))
	newest := grid.line_at(&g, 1)
	testing.expect_value(t, newest[0].cp, u32('c'))
}

@(test)
test_grid_find_case_insensitive_and_wide :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.init(&g, 8, 1, 0, false)
	defer grid.destroy(&g)
	row := grid.row_slice(&g, 0)
	text := []u32{u32('H'), u32('e'), u32('L'), u32('l'), u32('O')}
	for r, i in text {
		row[i] = grid.Cell{cp = r, width = 1}
	}
	row[6] = grid.Cell{cp = 0x4E2D, width = 2}
	row[7] = grid.Cell{cp = 0, width = 0}
	m1 := grid.find(&g, []u32{u32('h'), u32('e'), u32('l'), u32('l'), u32('o')})
	defer delete(m1)
	testing.expect_value(t, len(m1), 1)
	testing.expect_value(t, m1[0].start, 0)
	testing.expect_value(t, m1[0].end, 5)
	m2 := grid.find(&g, []u32{0x4E2D})
	defer delete(m2)
	testing.expect_value(t, len(m2), 1)
	testing.expect_value(t, m2[0].start, 6)
	testing.expect_value(t, m2[0].end, 8)
}

@(test)
test_grid_scroll_down_blank :: proc(t: ^testing.T) {
	g: grid.Grid
	grid.init(&g, 4, 3, 0, false)
	defer grid.destroy(&g)
	for y in 0 ..< 3 {
		row := grid.row_slice(&g, y)
		for x in 0 ..< 4 {
			row[x] = grid.Cell{cp = u32('0' + y), width = 1}
		}
	}
	grid.scroll_down(&g, 0, 2, 1, grid.blank_cell())
	testing.expect_value(t, grid.get(&g, 0, 0).cp, u32(' '))
	testing.expect_value(t, grid.get(&g, 0, 1).cp, u32('0'))
	testing.expect_value(t, grid.get(&g, 0, 2).cp, u32('1'))
}
