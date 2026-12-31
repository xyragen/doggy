// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Terminal snapshot serialization and restoration tests.

package tests

import "core:strings"
import "core:testing"
import grid "../src/grid"
import vt "../src/vt"

@(private = "file")
snapshot_lines_equal :: proc(a, b: []grid.Cell) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_snapshot_roundtrip_grid_scrollback_and_modes :: proc(t: ^testing.T) {
	src: vt.Terminal
	vt.terminal_init(&src, 40, 8, 64)
	defer vt.terminal_destroy(&src)

	vt.terminal_feed_str(&src, "\x1b]2;Snapshot Title\x07\x1b]11;#202020\x07\x1b]10;#e0e0e0\x07")
	vt.terminal_feed_str(&src, "\x1b[31mfirst\x1b[0m \x1b[1;4mbold\x1b[0m\r\n")
	for i in 0 ..< 30 {
		vt.terminal_feed_str(&src, "row ")
		vt.terminal_feed_str(&src, "0123456789")
		vt.terminal_feed_str(&src, "\r\n")
	}
	// Enter alt screen and enable modes, then leave a partial CSI pending.
	vt.terminal_feed_str(&src, "\x1b[?1049hALT \x1b[32mgreen\x1b[0m")
	vt.terminal_feed_str(&src, "\x1b[?25l\x1b[?1000h\x1b[?1006h\x1b[?2004h")
	vt.terminal_feed_str(&src, "\x1b[38;2;10;20;")

	blob := vt.snapshot_save(&src)
	defer delete(blob)
	testing.expect(t, len(blob) > 64, "snapshot has data")
	testing.expect(t, strings.has_prefix(vt.snapshot_describe(blob), "snapshot v1 40x8 ("), "snapshot header matches")

	dst: vt.Terminal
	vt.terminal_init(&dst, 80, 24, 10)
	defer vt.terminal_destroy(&dst)
	ok := vt.snapshot_restore(&dst, blob)
	testing.expect(t, ok, "restore succeeds")

	testing.expect_value(t, dst.cols, 40)
	testing.expect_value(t, dst.rows, 8)
	testing.expect(t, dst.using_alt, "alt screen active after restore")
	testing.expect(t, !dst.cursor_visible, "cursor hidden mode restored")
	testing.expect(t, dst.mouse_mode == .Normal, "mouse mode restored")
	testing.expect(t, dst.mouse_sgr, "sgr mouse restored")
	testing.expect(t, dst.bracketed_paste, "bracketed paste restored")
	testing.expect_value(t, string(dst.title[:]), "Snapshot Title")
	testing.expect_value(t, vt.terminal_bg(&dst), u32(0xFF202020))
	testing.expect_value(t, vt.terminal_fg(&dst), u32(0xFFE0E0E0))

	// Alt screen content matches.
	for y in 0 ..< dst.rows {
		testing.expect(t, snapshot_lines_equal(grid.row_slice(&dst.alt, y), grid.row_slice(&src.alt, y)), "alt row matches")
	}
	// Primary screen and scrollback match.
	for y in 0 ..< dst.rows {
		testing.expect(t, snapshot_lines_equal(grid.row_slice(&dst.primary, y), grid.row_slice(&src.primary, y)), "primary row matches")
	}
	testing.expect_value(t, dst.primary.sb_count, src.primary.sb_count)
	testing.expect(t, dst.primary.sb_count > 20, "history populated")
	for i in 0 ..< src.primary.sb_count {
		testing.expect(
			t,
			snapshot_lines_equal(grid.scrollback_row(&dst.primary, i), grid.scrollback_row(&src.primary, i)),
			"history row matches",
		)
	}

	// A partial SGR started before the snapshot must complete identically.
	vt.terminal_feed_str(&src, "200mX\x1b[0m")
	vt.terminal_feed_str(&dst, "200mX\x1b[0m")
	for y in 0 ..< dst.rows {
		testing.expect(t, snapshot_lines_equal(grid.row_slice(&dst.alt, y), grid.row_slice(&src.alt, y)), "alt row matches after Pending CSI")
	}
}

@(test)
test_snapshot_rejects_garbage :: proc(t: ^testing.T) {
	term: vt.Terminal
	vt.terminal_init(&term, 20, 4, 10)
	defer vt.terminal_destroy(&term)
	vt.terminal_feed_str(&term, "keep me")
	bad := [?]u8{1, 2, 3, 4, 5, 6, 7, 8}
	testing.expect(t, !vt.snapshot_restore(&term, bad[:]), "garbage rejected")
	row := grid.row_slice(&term.primary, 0)
	testing.expect_value(t, row[0].cp, u32('k'))
	// Truncated snapshot rejected without corrupting state.
	blob := vt.snapshot_save(&term)
	defer delete(blob)
	testing.expect(t, !vt.snapshot_restore(&term, blob[:len(blob) - 5]), "truncated rejected")
	row = grid.row_slice(&term.primary, 0)
	testing.expect_value(t, row[0].cp, u32('k'))
}
