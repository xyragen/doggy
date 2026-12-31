// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Daemon protocol codec and Unix socket address tests.

package tests

import "core:testing"
import daemon "../src/daemon"
import sys "../src/sys"

@(test)
test_daemon_hello_and_resize_codec :: proc(t: ^testing.T) {
	pal: [16]u32
	for i in 0 ..< 16 {
		pal[i] = 0xFF000000 + u32(i)
	}
	h := daemon.Hello{
		mode       = daemon.HELLO_MODE_ATTACH,
		session_id = 7,
		cols       = 120,
		rows       = 40,
		cell_w     = 9,
		cell_h     = 18,
		scrollback = 5000,
		palette    = pal,
		fg         = 0xFFD4D4D4,
		bg         = 0xFF1E1E1E,
		cursor     = 0xFFFFFFFF,
		shell      = "/bin/sh",
	}
	data := daemon.encode_hello(h)
	defer delete(data)
	testing.expect_value(t, len(data), 98 + len("/bin/sh"))

	out, ok := daemon.decode_hello(data)
	testing.expect(t, ok, "hello decodes")
	testing.expect_value(t, out.mode, daemon.HELLO_MODE_ATTACH)
	testing.expect_value(t, out.session_id, u32(7))
	testing.expect_value(t, out.cols, 120)
	testing.expect_value(t, out.rows, 40)
	testing.expect_value(t, out.cell_w, 9)
	testing.expect_value(t, out.cell_h, 18)
	testing.expect_value(t, out.scrollback, 5000)
	testing.expect_value(t, out.palette[5], u32(0xFF000000 + 5))
	testing.expect_value(t, out.fg, u32(0xFFD4D4D4))
	testing.expect_value(t, out.bg, u32(0xFF1E1E1E))
	testing.expect_value(t, out.cursor, u32(0xFFFFFFFF))
	testing.expect_value(t, out.shell, "/bin/sh")

	// Bad version, truncated payloads, and mismatched shell length fail.
	data[0] = 2
	_, ok = daemon.decode_hello(data)
	testing.expect(t, !ok, "bad version rejected")
	data[0] = 1
	_, ok = daemon.decode_hello(data[:97])
	testing.expect(t, !ok, "short hello rejected")
	_, ok = daemon.decode_hello(data[:len(data) - 1])
	testing.expect(t, !ok, "shell length mismatch rejected")
	data[1] = daemon.HELLO_MODE_ATTACH
	data[94] = 0
	data[95] = 1
	_, ok = daemon.decode_hello(data)
	testing.expect(t, !ok, "oversized shell length rejected")

	rp := daemon.encode_resize(132, 43, 9, 18)
	defer delete(rp)
	cols, rows, cw, ch, rok := daemon.decode_resize(rp)
	testing.expect(t, rok, "resize decodes")
	testing.expect_value(t, cols, 132)
	testing.expect_value(t, rows, 43)
	testing.expect_value(t, cw, 9)
	testing.expect_value(t, ch, 18)
	_, _, _, _, rok = daemon.decode_resize(rp[:7])
	testing.expect(t, !rok, "short resize rejected")

	sp := daemon.encode_snapshot_payload(42, true, data[:4])
	defer delete(sp)
	testing.expect_value(t, len(sp), 9)
	testing.expect_value(t, sp[4], u8(1))
	testing.expect_value(t, u32(sp[0]) | (u32(sp[1]) << 8) | (u32(sp[2]) << 16) | (u32(sp[3]) << 24), u32(42))
}

@(test)
test_daemon_sockaddr_un_is_clean :: proc(t: ^testing.T) {
	path := "/tmp/doggy_sock_path_test.sock"
	addr, ok := sys.sockaddr_un(path)
	testing.expect(t, ok, "paths under 107 bytes accepted")
	testing.expect_value(t, addr.sa_family, u16(sys.AF_UNIX))
	bytes := transmute([]u8)path
	for i in 0 ..< len(bytes) {
		testing.expect_value(t, addr.sa_path[i], bytes[i])
	}
	testing.expect_value(t, addr.sa_path[len(bytes)], u8(0))
	testing.expect_value(t, addr.sa_path[107], u8(0))

	_, empty_ok := sys.sockaddr_un("")
	testing.expect(t, !empty_ok, "empty path rejected")
	long: [120]u8
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	_, long_ok := sys.sockaddr_un(string(long[:]))
	testing.expect(t, !long_ok, "path that does not fit rejected")
}
