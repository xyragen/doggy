// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Milestone 1 headless checks: real PTY allocation, child output through the
// VT500 parser, cursor movement, colors, and line wrapping.

package tests

import "core:testing"
import "core:time"
import grid "../src/grid"
import pty "../src/pty"
import sys "../src/sys"
import vt "../src/vt"

@(private = "file")
wait_readable :: proc(fd: i32, timeout_ms: i32) -> bool {
	pfd := sys.Pollfd{fd = fd, events = sys.POLLIN}
	return sys.poll(&pfd, 1, timeout_ms) > 0
}

@(private = "file")
grid_contains :: proc(g: ^grid.Grid, needle: string) -> bool {
	buf: [256]u8
	for ln in 0 ..< grid.line_count(g) {
		line := grid.line_at(g, ln)
		if line == nil {
			continue
		}
		n := grid.line_text(line, buf[:])
		s := string(buf[:n])
		// Simple substring scan, avoids allocating in the poll loop.
		if len(needle) == 0 || len(needle) > len(s) {
			continue
		}
		for i in 0 ..= len(s) - len(needle) {
			if s[i:i + len(needle)] == needle {
				return true
			}
		}
	}
	return false
}

@(test)
test_pty_command_output_parsed :: proc(t: ^testing.T) {
	p, err := pty.spawn(pty.Spawn_Options{
		argv = []string{"/bin/sh", "-c", "printf '\\033[31mred\\033[0m\\r\\n'; printf '\\033[2;5Hpos'; stty size"},
		cols = 80,
		rows = 24,
	})
	if err != "" {
		testing.fail_now(t, err)
	}
	defer pty.close(&p)

	term := new(vt.Terminal)
	vt.terminal_init(term, 80, 24, 50)
	defer {
		vt.terminal_destroy(term)
		free(term)
	}

	buf: [4096]u8
	start := time.now()
	for time.duration_seconds(time.since(start)) < 5.0 {
		if wait_readable(p.master, 50) {
			for {
				n, eof := pty.read(&p, buf[:])
				if n > 0 {
					vt.terminal_feed(term, buf[:n])
				} else {
					if eof {
						break
					}
					break
				}
			}
		}
		if grid_contains(&term.primary, "24 80") {
			break
		}
	}
	testing.expect(t, grid_contains(&term.primary, "24 80"))
	// Row 0: "red" in ANSI red
	c0 := grid.get(&term.primary, 0, 0)
	testing.expect_value(t, c0.cp, u32('r'))
	testing.expect_value(t, c0.fg, vt.DEFAULT_PALETTE16[1])
	// Row 1 column 4 starts "pos" because of CUP 2;5
	testing.expect_value(t, grid.get(&term.primary, 4, 1).cp, u32('p'))
	testing.expect_value(t, grid.get(&term.primary, 5, 1).cp, u32('o'))
	testing.expect_value(t, grid.get(&term.primary, 6, 1).cp, u32('s'))
	// stty size reflects the 24x80 window size passed at spawn
	testing.expect(t, grid_contains(&term.primary, "24 80"))
}

@(test)
test_pty_line_wrapping_from_shell :: proc(t: ^testing.T) {
	p, err := pty.spawn(pty.Spawn_Options{
		argv = []string{"/bin/sh", "-c", "printf '0123456789'"},
		cols = 4,
		rows = 3,
	})
	if err != "" {
		testing.fail_now(t, err)
	}
	defer pty.close(&p)
	term := new(vt.Terminal)
	vt.terminal_init(term, 4, 3, 10)
	defer {
		vt.terminal_destroy(term)
		free(term)
	}
	buf: [1024]u8
	start := time.now()
	seen := 0
	for seen < 10 && time.duration_seconds(time.since(start)) < 5.0 {
		if wait_readable(p.master, 50) {
			n, _ := pty.read(&p, buf[:])
			if n > 0 {
				seen += n
				vt.terminal_feed(term, buf[:n])
			}
		}
	}
	testing.expect_value(t, seen, 10)
	testing.expect_value(t, grid.get(&term.primary, 0, 0).cp, u32('0'))
	testing.expect_value(t, grid.get(&term.primary, 3, 0).cp, u32('3'))
	testing.expect_value(t, grid.get(&term.primary, 0, 1).cp, u32('4'))
	testing.expect_value(t, grid.get(&term.primary, 1, 2).cp, u32('9'))
}

@(test)
test_pty_interactive_shell_and_resize :: proc(t: ^testing.T) {
	p, err := pty.spawn(pty.Spawn_Options{
		argv = []string{"/bin/sh"},
		cols = 60,
		rows = 20,
	})
	if err != "" {
		testing.fail_now(t, err)
	}
	defer pty.close(&p)
	term := new(vt.Terminal)
	vt.terminal_init(term, 60, 20, 50)
	defer {
		vt.terminal_destroy(term)
		free(term)
	}
	buf: [4096]u8
	drain :: proc(p: ^pty.Pty, term: ^vt.Terminal, buf: []u8) {
		for {
			n, _ := pty.read(p, buf)
			if n <= 0 {
				break
			}
			vt.terminal_feed(term, buf[:n])
		}
	}
	cmd := "echo DOGGY_OK; stty size\n"
	pty.write(&p, transmute([]u8)cmd)
	start := time.now()
	for time.duration_seconds(time.since(start)) < 5.0 && !grid_contains(&term.primary, "DOGGY_OK") {
		if wait_readable(p.master, 50) {
			drain(&p, term, buf[:])
		}
	}
	testing.expect(t, grid_contains(&term.primary, "DOGGY_OK"))
	// Resize the PTY and ask stty for the new size.
	pty.resize(&p, 100, 30, 8, 16)
	vt.terminal_resize(term, 100, 30)
	size_cmd := "stty size\n"
	pty.write(&p, transmute([]u8)size_cmd)
	start = time.now()
	for time.duration_seconds(time.since(start)) < 5.0 && !grid_contains(&term.primary, "30 100") {
		if wait_readable(p.master, 50) {
			drain(&p, term, buf[:])
		}
	}
	testing.expect(t, grid_contains(&term.primary, "30 100"))
	exit_cmd := "exit\n"
	pty.write(&p, transmute([]u8)exit_cmd)
	// Wait for the shell to exit.
	exited := false
	start = time.now()
	for time.duration_seconds(time.since(start)) < 5.0 && !exited {
		if wait_readable(p.master, 50) {
			drain(&p, term, buf[:])
		}
		_, exited = pty.reap(&p)
	}
	testing.expect(t, exited)
}
