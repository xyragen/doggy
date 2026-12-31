// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Pseudoterminal allocation and child process lifecycle.
//
// A Pty owns the master side of a kernel PTY and the pid of the shell or
// command running on the slave side. Reads are non blocking so the caller can
// multiplex the master with its event loop. Closing the master side hangs up
// the child unless the child was detached from it.

package pty

import "core:fmt"
import "core:strings"
import sys "../sys"

Pty :: struct {
	master: i32,
	pid:    i32,
	cols:   int,
	rows:   int,
	alive:  bool,
}

// Spawn_Options controls how the child process is started.
// argv[0] is the program. When it contains no '/', it is resolved through
// PATH by execvp. If argv is empty, the user's shell is started.
Spawn_Options :: struct {
	argv: []string,
	cols: int,
	rows: int,
}

// Spawn allocates a PTY, forks, and executes the requested program in the
// child with the PTY as its controlling terminal. The child inherits TERM and
// COLORTERM so remote and local tools see the advertised capabilities.
// Returns ok=false with an error message if allocation, fork, or exec setup
// fails before the child starts.
spawn :: proc(opts: Spawn_Options) -> (p: Pty, err: string) {
	cols := max(opts.cols, 1)
	rows := max(opts.rows, 1)
	ws := sys.Winsize{ws_row = u16(rows), ws_col = u16(cols)}
	master: i32 = -1
	pid := sys.forkpty(&master, nil, nil, &ws)
	if pid < 0 {
		return {}, "forkpty failed"
	}
	if pid == 0 {
		// Child: set up environment and exec. Only async signal safe calls.
		sys.close_extra_fds()
		sys.setenv("TERM", "xterm-256color", 1)
		sys.setenv("COLORTERM", "truecolor", 1)
		prog: cstring
		argv: []string
		if len(opts.argv) == 0 {
			shell := sys.get_env("SHELL")
			if len(shell) == 0 {
				shell = "/bin/sh"
			}
			argv = {shell}
		} else {
			argv = opts.argv
		}
		prog = strings.clone_to_cstring(argv[0])
		cargv := make([]cstring, len(argv) + 1)
		for a, i in argv {
			cargv[i] = strings.clone_to_cstring(a)
		}
		cargv[len(argv)] = nil
		sys.close_extra_fds()
		sys.execvp(prog, raw_data(cargv))
		sys._exit(127)
	}
	p.master = master
	p.pid = pid
	p.cols = cols
	p.rows = rows
	p.alive = true
	if !sys.set_nonblocking(master) {
		close(&p)
		return {}, "failed to set PTY non blocking"
	}
	return p, ""
}

// Close the master descriptor. The child receives SIGHUP when the last
// slave descriptor closes, which is the normal local mode shutdown.
close :: proc(p: ^Pty) {
	if p.master >= 0 {
		sys.close(p.master)
		p.master = -1
	}
}

// Read available output into buf without blocking. Returns the number of
// bytes read. n == 0 with eof=true means the slave side closed. n < 0 is a
// recoverable condition such as EAGAIN (eof stays false).
read :: proc(p: ^Pty, buf: []u8) -> (n: int, eof: bool) {
	if p.master < 0 {
		return 0, true
	}
	r := sys.read(p.master, raw_data(buf), uint(len(buf)))
	if r > 0 {
		return r, false
	}
	if r == 0 {
		p.alive = false
		return 0, true
	}
	// Linux reports EIO once the last slave closes.
	if sys.errno_value() == sys.EIO {
		p.alive = false
		return 0, true
	}
	return -1, false
}

// Write bytes to the child's input stream. Partial writes are retried only
// when progress is made; callers in non blocking mode should expect a false
// return under backpressure.
write :: proc(p: ^Pty, data: []u8) -> int {
	if p.master < 0 || len(data) == 0 {
		return 0
	}
	r := sys.write(p.master, raw_data(data), uint(len(data)))
	return r
}

// Resize updates the kernel window size and notifies the foreground process
// group with SIGWINCH. cell_w/cell_h are pixel sizes for TIOCSWINSZ.
resize :: proc(p: ^Pty, cols, rows, cell_w, cell_h: int) {
	p.cols = cols
	p.rows = rows
	if p.master >= 0 {
		sys.set_winsize(p.master, cols, rows, cell_w, cell_h)
	}
}

// Reap checks whether the child has exited. Returns (exit_code, exited).
reap :: proc(p: ^Pty) -> (code: int, exited: bool) {
	if p.pid <= 0 {
		return 0, false
	}
	status: i32
	r := sys.waitpid(p.pid, &status, sys.WNOHANG)
	if r == p.pid {
		p.alive = false
		p.pid = 0
		if (status & 0x7F) == 0 {
			return int((status >> 8) & 0xFF), true
		}
		return 128 + int(status & 0x7F), true
	}
	return 0, false
}

// Terminate sends SIGHUP to the child and closes the master side.
terminate :: proc(p: ^Pty) {
	if p.pid > 0 {
		sys.kill(p.pid, sys.SIGHUP)
	}
	close(p)
}

// Kill sends SIGHUP to the child's process group, used by daemon session
// shutdown. It leaves p valid so the caller can still reap the child.
hangup :: proc(p: ^Pty) {
	if p.pid > 0 {
		sys.kill(-p.pid, sys.SIGHUP)
	}
}

// Format a short description for diagnostics.
describe :: proc(p: ^Pty) -> string {
	return fmt.tprintf("pty(master=%d pid=%d %dx%d)", p.master, p.pid, p.cols, p.rows)
}
