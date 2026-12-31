// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Headless VT500 parser, escape sequence, grid state, and responder tests.
// Every implemented escape sequence family has an exact before/after cursor
// and cell state check here.

package tests

import "core:testing"
import grid "../src/grid"
import vt "../src/vt"

@(private = "file")
new_term :: proc(cols := 10, rows := 5, sb := 100) -> ^vt.Terminal {
	t := new(vt.Terminal)
	vt.terminal_init(t, cols, rows, sb)
	return t
}

@(private = "file")
free_term :: proc(t: ^vt.Terminal) {
	vt.terminal_destroy(t)
	free(t)
}

@(private = "file")
responses :: proc(t: ^vt.Terminal) -> string {
	return string(t.responses[:])
}

@(private = "file")
clear_responses :: proc(t: ^vt.Terminal) {
	vt.terminal_clear_responses(t)
}

@(test)
test_print_and_wrap :: proc(t: ^testing.T) {
	term := new_term(4, 2)
	defer free_term(term)
	vt.terminal_feed_str(term, "abcdef")
	testing.expect_value(t, term.cur_x, 2)
	testing.expect_value(t, term.cur_y, 1)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('a'))
	testing.expect_value(t, grid.get(&term.primary, 3, 0).cp, u32('d'))
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('e'))
	testing.expect_value(t, grid.get(&term.primary, 1, 1).cp, u32('f'))
	testing.expect(t, (grid.get(&term.primary, 3, 0).flags & grid.FLAG_WRAPPED) != 0, "wrapped row is marked")
	testing.expect(t, (grid.get(&term.primary, 3, 1).flags & grid.FLAG_WRAPPED) == 0, "last row is not marked")
}

@(test)
test_autowrap_off_overwrites_last_column :: proc(t: ^testing.T) {
	term := new_term(3, 1)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[?7labcdef")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('a'))
	testing.expect_value(t, grid.get(&term.primary, 2, 0).cp, u32('f'))
	testing.expect_value(t, term.cur_x, 2)
	testing.expect_value(t, term.cur_y, 0)
}

@(test)
test_cursor_movement :: proc(t: ^testing.T) {
	term := new_term(10, 5)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[3;4H")
	testing.expect_value(t, term.cur_y, 2)
	testing.expect_value(t, term.cur_x, 3)
	vt.terminal_feed_str(term, "\x1b[2A")
	testing.expect_value(t, term.cur_y, 0)
	vt.terminal_feed_str(term, "\x1b[2B")
	testing.expect_value(t, term.cur_y, 2)
	vt.terminal_feed_str(term, "\x1b[5C")
	testing.expect_value(t, term.cur_x, 8)
	vt.terminal_feed_str(term, "\x1b[3D")
	testing.expect_value(t, term.cur_x, 5)
	vt.terminal_feed_str(term, "\x1b[9G")
	testing.expect_value(t, term.cur_x, 8)
	vt.terminal_feed_str(term, "\x1b[2d")
	testing.expect_value(t, term.cur_y, 1)
	vt.terminal_feed_str(term, "\x1b[2E")
	testing.expect_value(t, term.cur_y, 3)
	testing.expect_value(t, term.cur_x, 0)
	vt.terminal_feed_str(term, "\x1b[1F")
	testing.expect_value(t, term.cur_y, 2)
	vt.terminal_feed_str(term, "\x1b[2;5f")
	testing.expect_value(t, term.cur_y, 1)
	testing.expect_value(t, term.cur_x, 4)
	vt.terminal_feed_str(term, "\x1b[H")
	testing.expect_value(t, term.cur_y, 0)
	testing.expect_value(t, term.cur_x, 0)
	// clamped moves
	vt.terminal_feed_str(term, "\x1b[999A\x1b[999D")
	testing.expect_value(t, term.cur_y, 0)
	testing.expect_value(t, term.cur_x, 0)
}

@(test)
test_backspace_tab_cr_lf :: proc(t: ^testing.T) {
	term := new_term(20, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "abc\b\bX")
	testing.expect_value(t, grid.get(&term.primary, 1, 0).cp, u32('X'))
	testing.expect_value(t, grid.get(&term.primary, 2, 0).cp, u32('c'))
	vt.terminal_feed_str(term, "\r\n\tZ")
	testing.expect_value(t, term.cur_y, 1)
	testing.expect_value(t, grid.get(&term.primary, 8, 1).cp, u32('Z'))
	// HTS at column 3, TBC clears it
	vt.terminal_feed_str(term, "\r\x1b[4G\x1bH\r\tY")
	testing.expect_value(t, grid.get(&term.primary, 3, 1).cp, u32('Y'))
	vt.terminal_feed_str(term, "\x1b[4G\x1b[g\r\t")
	testing.expect_value(t, term.cur_x, 8)
	vt.terminal_feed_str(term, "\x1b[3Z")
	testing.expect_value(t, term.cur_x, 0)
}

@(test)
test_sgr_basic_and_256_and_truecolor :: proc(t: ^testing.T) {
	term := new_term(20, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[31mR")
	c := grid.get(&term.primary, 0, 0)
	testing.expect_value(t, c.fg, vt.DEFAULT_PALETTE16[1])
	vt.terminal_feed_str(term, "\x1b[1;3;4;7;9mS")
	c = grid.get(&term.primary, 1, 0)
	testing.expect(t, (c.style & grid.ST_BOLD) != 0)
	testing.expect(t, (c.style & grid.ST_ITALIC) != 0)
	testing.expect(t, (c.style & grid.ST_UNDERLINE) != 0)
	testing.expect(t, (c.style & grid.ST_INVERT) != 0)
	testing.expect(t, (c.style & grid.ST_STRIKE) != 0)
	vt.terminal_feed_str(term, "\x1b[0;38;5;196;48;5;21mX")
	c = grid.get(&term.primary, 2, 0)
	testing.expect_value(t, c.fg, u32(0xFFFF0000))
	testing.expect_value(t, c.bg, u32(0xFF0000FF))
	vt.terminal_feed_str(term, "\x1b[38;2;10;20;30;48;2;40;50;60mY")
	c = grid.get(&term.primary, 3, 0)
	testing.expect_value(t, c.fg, u32(0xFF0A141E))
	testing.expect_value(t, c.bg, u32(0xFF28323C))
	vt.terminal_feed_str(term, "\x1b[0;38:2::1:2:3;4:3mZ")
	c = grid.get(&term.primary, 4, 0)
	testing.expect_value(t, c.fg, u32(0xFF010203))
	testing.expect_value(t, (c.style >> u16(grid.ST_UL_SHIFT)) & 7, u16(2))
	vt.terminal_feed_str(term, "\x1b[0;91;104mA")
	c = grid.get(&term.primary, 5, 0)
	testing.expect_value(t, c.fg, vt.DEFAULT_PALETTE16[9])
	testing.expect_value(t, c.bg, vt.DEFAULT_PALETTE16[12])
	vt.terminal_feed_str(term, "\x1b[39;49mB")
	c = grid.get(&term.primary, 6, 0)
	testing.expect_value(t, c.fg, u32(0))
	testing.expect_value(t, c.bg, u32(0))
}

@(test)
test_erase_display_and_line :: proc(t: ^testing.T) {
	term := new_term(6, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "abcdefghi\x1b[2;3Hjklmno\x1b[3;1Hpqrstu")
	// cursor at column 5 on row 2. EL 0 clears "u"
	vt.terminal_feed_str(term, "\x1b[0K")
	testing.expect_value(t, grid.get(&term.primary, 1, 2).cp, u32('q'))
	testing.expect_value(t, grid.get(&term.primary, 5, 2).cp, u32(' '))
	// ED 0 clears rest of screen including lines below
	vt.terminal_feed_str(term, "\x1b[2;2H\x1b[0J")
	testing.expect_value(t, grid.get(&term.primary, 1, 1).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 5, 2).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('a'))
	vt.terminal_feed_str(term, "\x1b[1;4H\x1b[1J")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 3, 0).cp, u32(' '))
	vt.terminal_feed_str(term, "\x1b[2;2H\x1b[1K")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32(' '))
	vt.terminal_feed_str(term, "\x1b[2J")
	testing.expect_value(t, grid.get(&term.primary, 5, 2).cp, u32(' '))
	testing.expect_value(t, term.cur_y, 1)
	testing.expect_value(t, term.cur_x, 1)
}

@(test)
test_erase_with_background_color_bce :: proc(t: ^testing.T) {
	term := new_term(4, 2)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[44m\x1b[2J")
	c := grid.get(&term.primary, 1, 1)
	testing.expect_value(t, c.cp, u32(' '))
	testing.expect_value(t, c.bg, vt.DEFAULT_PALETTE16[4])
}

@(test)
test_insert_delete_char_and_lines :: proc(t: ^testing.T) {
	term := new_term(6, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "abcdef\x1b[1;1H\x1b[2@")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 2, 0).cp, u32('a'))
	vt.terminal_feed_str(term, "\x1b[2P")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('a'))
	vt.terminal_feed_str(term, "\x1b[1;3H\x1b[2X")
	testing.expect_value(t, grid.get(&term.primary, 2, 0).cp, u32(' '))
	vt.terminal_feed_str(term, "\x1b[2;1Hline2\x1b[3;1Hline3\x1b[2;1H\x1b[1L")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 0, 2).cp, u32('l'))
	vt.terminal_feed_str(term, "\x1b[1M")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('l'))
}

@(test)
test_scroll_region_and_scrollback :: proc(t: ^testing.T) {
	term := new_term(6, 4)
	defer free_term(term)
	vt.terminal_feed_str(term, "l0\r\nl1\r\nl2\r\nl3")
	// scroll region rows 2..4 only, new lines should not enter scrollback
	vt.terminal_feed_str(term, "\x1b[2;4r\x1b[4;1H\nnew")
	testing.expect_value(t, term.primary.sb_count, 0)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('l'))
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('l'))
	testing.expect_value(t, grid.get(&term.primary, 0, 2).cp, u32('l'))
	// full screen scroll at bottom pushes into scrollback
	vt.terminal_feed_str(term, "\x1b[r\x1b[4;1H\nA\nB")
	testing.expect_value(t, term.primary.sb_count, 2)
	vt.terminal_feed_str(term, "\x1b[H\x1b[2S")
	testing.expect_value(t, term.primary.sb_count, 4)
	// SU/SD inside region
	vt.terminal_feed_str(term, "\x1b[2;3r\x1b[2;1Hx\x1b[3;1Hy\x1b[1T")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 0, 2).cp, u32('x'))
}

@(test)
test_reverse_index_and_ril :: proc(t: ^testing.T) {
	term := new_term(5, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "top\x1b[2;1Hmid\x1b[3;1Hbot")
	vt.terminal_feed_str(term, "\x1b[1;1H\x1bM")
	// RI at top scrolls down: old top row moves to row 1
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32(' '))
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('t'))
	testing.expect_value(t, grid.get(&term.primary, 0, 2).cp, u32('m'))
	// NEL: CR + LF
	vt.terminal_feed_str(term, "\x1b[1;4H\x1bE")
	testing.expect_value(t, term.cur_x, 0)
	testing.expect_value(t, term.cur_y, 1)
	// IND: LF without CR
	vt.terminal_feed_str(term, "\x1b[1;3H\x1bD")
	testing.expect_value(t, term.cur_x, 2)
	testing.expect_value(t, term.cur_y, 1)
}

@(test)
test_save_restore_cursor :: proc(t: ^testing.T) {
	term := new_term(10, 4)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[2;3H\x1b[31m\x1b7\x1b[4;5H\x1b[32m\x1b8")
	testing.expect_value(t, term.cur_x, 2)
	testing.expect_value(t, term.cur_y, 1)
	vt.terminal_feed_str(term, "x")
	testing.expect_value(t, grid.get(&term.primary, 2, 1).fg, vt.DEFAULT_PALETTE16[1])
	// SCOSC/SCORC
	vt.terminal_feed_str(term, "\x1b[1;1H\x1b[s\x1b[3;3H\x1b[u")
	testing.expect_value(t, term.cur_x, 0)
	testing.expect_value(t, term.cur_y, 0)
}

@(test)
test_alternate_screen :: proc(t: ^testing.T) {
	term := new_term(8, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "primary\x1b[?1049h")
	testing.expect(t, term.using_alt)
	testing.expect_value(t, grid.get(&term.alt, 0, 0).cp, u32(' '))
	vt.terminal_feed_str(term, "ALT\x1b[?1049l")
	testing.expect(t, !term.using_alt)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('p'))
	testing.expect_value(t, grid.get(&term.primary, 6, 0).cp, u32('y'))
	// 47 switches without clearing
	vt.terminal_feed_str(term, "\x1b[?47hX\x1b[?47l")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('p'))
	// 1047 clears alt when leaving
	vt.terminal_feed_str(term, "\x1b[?1047hQ\x1b[?1047l\x1b[?1047h")
	testing.expect_value(t, grid.get(&term.alt, 0, 0).cp, u32(' '))
	// 1048 saves/restores cursor
	vt.terminal_feed_str(term, "\x1b[?1047l\x1b[3;2H\x1b[?1048h\x1b[1;1H\x1b[?1048l")
	testing.expect_value(t, term.cur_y, 2)
	testing.expect_value(t, term.cur_x, 1)
}

@(test)
test_origin_mode_and_margins :: proc(t: ^testing.T) {
	term := new_term(10, 6)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[2;5r\x1b[?6h\x1b[1;1H")
	testing.expect_value(t, term.cur_y, 1)
	vt.terminal_feed_str(term, "\x1b[2;2HX")
	testing.expect_value(t, grid.get(&term.primary, 1, 2).cp, u32('X'))
	// CPR in origin mode reports relative row
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[6n")
	testing.expect_value(t, responses(term), string("\x1b[2;3R"))
	vt.terminal_feed_str(term, "\x1b[?6l")
	testing.expect_value(t, term.cur_y, 0)
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[2;3H\x1b[6n")
	testing.expect_value(t, responses(term), string("\x1b[2;3R"))
}

@(test)
test_wide_characters :: proc(t: ^testing.T) {
	term := new_term(4, 2)
	defer free_term(term)
	// U+4E2D is width 2
	vt.terminal_feed_str(term, "ab\xe4\xb8\xadc")
	testing.expect_value(t, grid.get(&term.primary, 2, 0).width, u8(2))
	testing.expect_value(t, grid.get(&term.primary, 3, 0).width, u8(0))
	testing.expect_value(t, term.cur_y, 1)
	testing.expect_value(t, term.cur_x, 1)
	// writing again at a different column over the lead clears the trail
	vt.terminal_feed_str(term, "\x1b[1;3Hx")
	testing.expect_value(t, grid.get(&term.primary, 2, 0).cp, u32('x'))
	testing.expect_value(t, grid.get(&term.primary, 3, 0).width, u8(1))
	// wide char at last column wraps to next line
	vt.terminal_feed_str(term, "\x1b[1;4H\xe4\xb8\xad")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).width, u8(2))
	testing.expect_value(t, grid.get(&term.primary, 1, 1).width, u8(0))
}

@(test)
test_utf8_split_and_invalid :: proc(t: ^testing.T) {
	term := new_term(6, 2)
	defer free_term(term)
	// euro sign split across reads
	vt.terminal_feed(term, []u8{0xE2, 0x82})
	vt.terminal_feed(term, []u8{0xAC})
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32(0x20AC))
	// invalid byte becomes replacement character
	vt.terminal_feed(term, []u8{0xFF})
	testing.expect_value(t, grid.get(&term.primary, 1, 0).cp, u32(0xFFFD))
}

@(test)
test_dec_special_graphics_charset :: proc(t: ^testing.T) {
	term := new_term(8, 2)
	defer free_term(term)
	// ESC ( 0 selects DEC special graphics on G0; 'q' becomes horizontal line
	vt.terminal_feed_str(term, "\x1b(0qx\x1b(Bq")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32(0x2500))
	testing.expect_value(t, grid.get(&term.primary, 1, 0).cp, u32(0x2502))
	testing.expect_value(t, grid.get(&term.primary, 2, 0).cp, u32('q'))
	// SO/SI with G1
	vt.terminal_feed_str(term, "\x1b)0\x0eq\x0fq")
	testing.expect_value(t, grid.get(&term.primary, 3, 0).cp, u32(0x2500))
	testing.expect_value(t, grid.get(&term.primary, 4, 0).cp, u32('q'))
}

@(test)
test_insert_mode_and_lnm :: proc(t: ^testing.T) {
	term := new_term(6, 2)
	defer free_term(term)
	vt.terminal_feed_str(term, "abc\x1b[1;1H\x1b[4hX")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('X'))
	testing.expect_value(t, grid.get(&term.primary, 1, 0).cp, u32('a'))
	vt.terminal_feed_str(term, "\x1b[4l\x1b[20h\nY")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('Y'))
}

@(test)
test_rep_and_decaln :: proc(t: ^testing.T) {
	term := new_term(8, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "a\x1b[3b")
	for x in 0 ..< 4 {
		testing.expect_value(t, grid.get(&term.primary, x, 0).cp, u32('a'))
	}
	vt.terminal_feed_str(term, "\x1b#8")
	testing.expect_value(t, grid.get(&term.primary, 7, 2).cp, u32('E'))
	testing.expect_value(t, term.cur_x, 0)
	testing.expect_value(t, term.cur_y, 0)
}

@(test)
test_device_attributes_and_dsr :: proc(t: ^testing.T) {
	term := new_term(10, 5)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[c")
	testing.expect_value(t, responses(term), string("\x1b[?62;1;2;6;18;22;29c"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[>c")
	testing.expect_value(t, responses(term), string("\x1b[>0;400;0c"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[5n")
	testing.expect_value(t, responses(term), string("\x1b[0n"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[3;7H\x1b[6n")
	testing.expect_value(t, responses(term), string("\x1b[3;7R"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[?6n")
	testing.expect_value(t, responses(term), string("\x1b[?3;7R"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[?2004h\x1b[?2004$p")
	testing.expect_value(t, responses(term), string("\x1b[?2004;1$p"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[?9999$p")
	testing.expect_value(t, responses(term), string("\x1b[?9999;0$p"))
}

@(test)
test_window_size_reports :: proc(t: ^testing.T) {
	term := new_term(80, 24)
	defer free_term(term)
	vt.terminal_set_cell_pixels(term, 8, 16)
	vt.terminal_feed_str(term, "\x1b[14t")
	testing.expect_value(t, responses(term), string("\x1b[4;384;640t"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[18t")
	testing.expect_value(t, responses(term), string("\x1b[8;24;80t"))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[16t")
	testing.expect_value(t, responses(term), string("\x1b[6;16;8t"))
}

@(test)
test_xtgettcap :: proc(t: ^testing.T) {
	term := new_term(10, 3)
	defer free_term(term)
	// Hex for "TN" is 544e; value xterm-256color hex
	vt.terminal_feed_str(term, "\x1bP+q544e\x1b\\")
	want := "\x1bP1+r544e=787465726d2d323536636f6c6f72\x1b\\"
	testing.expect_value(t, responses(term), want)
	clear_responses(term)
	// Hex for "Co" is 436f -> "256" = 323536
	vt.terminal_feed_str(term, "\x1bP+q436f\x1b\\")
	testing.expect_value(t, responses(term), string("\x1bP1+r436f=323536\x1b\\"))
	clear_responses(term)
	// Unknown name "ZZ" -> 5a5a
	vt.terminal_feed_str(term, "\x1bP+q5a5a\x1b\\")
	testing.expect_value(t, responses(term), string("\x1bP0+r5a5a\x1b\\"))
}

@(test)
test_osc_title_cwd_clipboard_colors :: proc(t: ^testing.T) {
	term := new_term(10, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b]0;hello\x07")
	testing.expect_value(t, string(term.title[:]), "hello")
	vt.terminal_feed_str(term, "\x1b]2;world\x1b\\")
	testing.expect_value(t, string(term.title[:]), "world")
	// OSC 7 valid absolute path
	vt.terminal_feed_str(term, "\x1b]7;file://localhost/home/user/dir%20one\x07")
	testing.expect_value(t, string(term.cwd[:]), "/home/user/dir one")
	// traversal rejected, previous value kept
	vt.terminal_feed_str(term, "\x1b]7;file://host/home/../etc\x07")
	testing.expect_value(t, string(term.cwd[:]), "/home/user/dir one")
	// OSC 52 valid base64 "hi"
	vt.terminal_feed_str(term, "\x1b]52;c;aGk=\x07")
	got, ok := vt.terminal_take_clipboard(term)
	testing.expect(t, ok)
	testing.expect_value(t, string(got), "hi")
	// OSC 52 queries are refused and invalid base64 is ignored
	vt.terminal_feed_str(term, "\x1b]52;c;?\x07")
	_, ok2 := vt.terminal_take_clipboard(term)
	testing.expect(t, !ok2)
	vt.terminal_feed_str(term, "\x1b]52;c;!!!!\x07")
	_, ok3 := vt.terminal_take_clipboard(term)
	testing.expect(t, !ok3)
	// OSC 4 set and query
	vt.terminal_feed_str(term, "\x1b]4;1;#ff0000\x07")
	testing.expect_value(t, term.palette[1], u32(0xFFFF0000))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b]4;1;?\x07")
	testing.expect_value(t, responses(term), string("\x1b]4;1;rgb:ffff/0000/0000\x1b\\"))
	// OSC 10/11 query and set
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b]10;?\x07\x1b]11;rgb:0000/0000/0000\x07")
	testing.expect_value(t, responses(term), string("\x1b]10;rgb:d4d4/d4d4/d4d4\x1b\\"))
	testing.expect(t, term.osc_bg_set)
	testing.expect_value(t, vt.terminal_bg(term), u32(0xFF000000))
}

@(test)
test_modes_mouse_and_bracketed_paste_and_sync :: proc(t: ^testing.T) {
	term := new_term(10, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[?1006h\x1b[?1000h")
	testing.expect_value(t, term.mouse_mode, vt.Mouse_Mode.Normal)
	testing.expect(t, term.mouse_sgr)
	vt.terminal_feed_str(term, "\x1b[?1003h")
	testing.expect_value(t, term.mouse_mode, vt.Mouse_Mode.Any)
	vt.terminal_feed_str(term, "\x1b[?1003l")
	testing.expect_value(t, term.mouse_mode, vt.Mouse_Mode.Off)
	vt.terminal_feed_str(term, "\x1b[?2004h\x1b[?2026h\x1b[?1004h")
	testing.expect(t, term.bracketed_paste)
	testing.expect(t, term.sync_output)
	testing.expect(t, term.focus_events)
	vt.terminal_feed_str(term, "\x1b[?2026l\x1b[?2004l\x1b[?1004l")
	testing.expect(t, !term.sync_output)
	testing.expect(t, !term.bracketed_paste)
	testing.expect(t, !term.focus_events)
}

@(test)
test_kitty_keyboard_protocol :: proc(t: ^testing.T) {
	term := new_term(10, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[>5u")
	testing.expect_value(t, term.kitty_flags, u32(5))
	vt.terminal_feed_str(term, "\x1b[>1u")
	testing.expect_value(t, term.kitty_flags, u32(1))
	clear_responses(term)
	vt.terminal_feed_str(term, "\x1b[?u")
	testing.expect_value(t, responses(term), string("\x1b[?1u"))
	vt.terminal_feed_str(term, "\x1b[<u")
	testing.expect_value(t, term.kitty_flags, u32(5))
	vt.terminal_feed_str(term, "\x1b[=2;3u")
	testing.expect_value(t, term.kitty_flags, u32(5 & ~u32(2)))
}

@(test)
test_decscusr_soft_reset_and_full_reset :: proc(t: ^testing.T) {
	term := new_term(10, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "\x1b[4;1H\x1b[31m\x1b[4h\x1b[?25l\x1b[?1h\x1b[2 q")
	testing.expect_value(t, term.cursor_style, u8(2))
	vt.terminal_feed_str(term, "\x1b[!p")
	testing.expect(t, term.cursor_visible)
	testing.expect(t, !term.insert_mode)
	testing.expect(t, !term.cursor_keys_app)
	testing.expect_value(t, term.cur_y, 2)
	testing.expect_value(t, term.cursor_style, u8(0))
	vt.terminal_feed_str(term, "\x1bc")
	testing.expect_value(t, term.cur_x, 0)
	testing.expect_value(t, term.cur_y, 0)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32(' '))
}

@(test)
test_malformed_and_fuzz_recovery :: proc(t: ^testing.T) {
	term := new_term(20, 5)
	defer free_term(term)
	// Truncated OSC terminated by ESC then normal text, stray CSI and CAN/SUB
	vt.terminal_feed_str(term, "\x1b]0;unterminated\x1b\\ok")
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('o'))
	vt.terminal_feed_str(term, "\r\n\x1b[999999999999999999;12?999~after")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('a'))
	vt.terminal_feed_str(term, "\r\n\x1b[1\x18X")
	testing.expect_value(t, grid.get(&term.primary, 0, 2).cp, u32('X'))
	// Deterministic pseudo random byte fuzzing must not crash or hang.
	seed: u64 = 0x12345678
	for i in 0 ..< 20000 {
		seed = seed * 6364136223846793005 + 1442695040888963407
		b := u8((seed >> 33) & 0xFF)
		vt.terminal_feed(term, []u8{b})
	}
	// Terminal still accepts and prints after fuzzing.
	vt.terminal_feed_str(term, "\x1bc\r\nhealthy")
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('h'))
	_ = term.generation
}

@(test)
test_scrollback_cap_and_search :: proc(t: ^testing.T) {
	term := new_term(8, 2, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "l0\r\nl1\r\nl2\r\nl3\r\nl4")
	testing.expect_value(t, term.primary.sb_count, 3)
	// oldest kept line must be l1 (l0 evicted)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('l'))
	line := grid.line_at(&term.primary, 0)
	testing.expect_value(t, line[1].cp, u32('0'))
	q := []u32{u32('L'), u32('3')}
	matches := grid.find(&term.primary, q)
	defer delete(matches)
	testing.expect_value(t, len(matches), 1)
	testing.expect_value(t, matches[0].line, 3)
	// clear scrollback with ED 3
	vt.terminal_feed_str(term, "\x1b[3J")
	testing.expect_value(t, term.primary.sb_count, 0)
}

@(test)
test_resize_preserves_content_and_clamps :: proc(t: ^testing.T) {
	term := new_term(6, 3)
	defer free_term(term)
	vt.terminal_feed_str(term, "abcdef\r\nghijkl\r\nmnopqr\x1b[9;9H")
	vt.terminal_resize(term, 4, 2)
	testing.expect_value(t, term.cols, 4)
	testing.expect_value(t, term.rows, 2)
	testing.expect_value(t, term.cur_x, 3)
	testing.expect_value(t, term.cur_y, 1)
	testing.expect_value(t, grid.get(&term.primary, 3, 0).cp, u32('d'))
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('g'))
	vt.terminal_resize(term, 8, 4)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('a'))
}
