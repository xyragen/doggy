// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Client side of the session daemon protocol: connects (spawning doggyd when
// needed), attaches or creates a session from the initial snapshot, forwards
// input and resize messages, and handles detach.

package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import daemon "src/daemon"
import pty "src/pty"
import sys "src/sys"
import vt "src/vt"
import window "src/window"

@(private = "file")
daemon_try_connect :: proc(path: string) -> i32 {
	addr, ok := sys.sockaddr_un(path)
	if !ok {
		return -1
	}
	fd := sys.socket(sys.AF_UNIX, sys.SOCK_STREAM, 0)
	if fd < 0 {
		return -1
	}
	if sys.connect(fd, &addr, u32(size_of(sys.Sockaddr_Un))) != 0 {
		sys.close(fd)
		return -1
	}
	return fd
}

@(private = "file")
daemon_spawn_server :: proc(path: string) {
	sock_c := strings.clone_to_cstring(path)
	exe := len(os.args) > 0 ? os.args[0] : "doggy"
	dir := ""
	last_slash := -1
	for i in 0 ..< len(exe) {
		if exe[i] == '/' {
			last_slash = i
		}
	}
	local_path := ""
	if last_slash >= 0 {
		dir = exe[:last_slash]
		if len(dir) == 0 {
			dir = "/"
		}
		local_path = fmt.aprintf("%s/doggyd", dir)
	}
	env_path := sys.get_env("DOGGY_DAEMON")
	env_c := strings.clone_to_cstring(env_path)
	local_c := strings.clone_to_cstring(local_path)

	pid := sys.fork()
	if pid == 0 {
		sys.close_extra_fds()
		sys.setsid()
		argv := [5]cstring{local_c, cstring("--socket"), sock_c, cstring("--no-daemonize"), nil}
		if len(env_path) > 0 {
			argv[0] = env_c
			sys.execvp(env_c, &argv[0])
		}
		if len(local_path) > 0 {
			argv[0] = local_c
			sys.execvp(local_c, &argv[0])
		}
		argv[0] = cstring("doggyd")
		sys.execvp(argv[0], &argv[0])
		sys._exit(127)
	}
	delete(sock_c)
	delete(env_c)
	delete(local_c)
	delete(local_path)
}

// daemon_ensure_server returns a connected socket, spawning doggyd on demand.
@(private = "file")
daemon_ensure_server :: proc(path: string) -> i32 {
	fd := daemon_try_connect(path)
	if fd >= 0 {
		return fd
	}
	daemon_spawn_server(path)
	for _ in 0 ..< 60 {
		time.sleep(25 * time.Millisecond)
		fd = daemon_try_connect(path)
		if fd >= 0 {
			return fd
		}
	}
	return -1
}

// daemon_connect_session attaches to a detached session or creates a new one
// according to force_new. On success the local terminal is replaced by the
// session snapshot and the app switches to daemon transport.
daemon_connect_session :: proc(a: ^App, force_new: bool) -> bool {
	path := a.cfg.daemon.socket_path
	fd := daemon_ensure_server(path)
	if fd < 0 {
		push_diag_fmt(a, "daemon: cannot connect to %s", path)
		return false
	}
	shell := sys.get_env("SHELL")
	if len(shell) == 0 {
		shell = "/bin/sh"
	}
	hello := daemon.Hello{
		mode    = daemon.HELLO_MODE_CREATE if force_new else daemon.HELLO_MODE_ATTACH,
		cols    = a.cols,
		rows    = a.rows,
		cell_w  = int(a.cell_w),
		cell_h  = int(a.cell_h),
		scrollback = a.cfg.scrollback.lines,
		palette = a.cfg.colors.palette,
		fg      = a.cfg.colors.foreground,
		bg      = a.cfg.colors.background,
		cursor  = a.cfg.colors.cursor,
		shell   = shell,
	}
	payload := daemon.encode_hello(hello)
	sent := daemon.send_frame(fd, daemon.MSG_HELLO, payload)
	delete(payload)
	if !sent {
		sys.close(fd)
		push_diag_str(a, "daemon: hello failed")
		return false
	}
	kind, reply, ok := daemon.read_frame(fd)
	if !ok {
		sys.close(fd)
		push_diag_str(a, "daemon: no reply to hello")
		return false
	}
	defer delete(reply)
	if kind == daemon.MSG_ERROR {
		push_diag_fmt(a, "daemon: %s", string(reply))
		sys.close(fd)
		return false
	}
	if kind != daemon.MSG_SNAPSHOT || len(reply) < 5 {
		push_diag_str(a, "daemon: unexpected reply")
		sys.close(fd)
		return false
	}
	if !vt.snapshot_restore(&a.term, reply[5:]) {
		push_diag_str(a, "daemon: invalid session snapshot")
		sys.close(fd)
		return false
	}
	a.cols = a.term.cols
	a.rows = a.term.rows
	a.daemon_fd = fd
	a.daemon_active = true
	a.pty_open = false
	a.view_offset = 0
	a.sel_active = false
	a.sel_selecting = false
	a.confirm_pending = false
	// Apply restored title and bell state to the fresh window.
	flush_terminal_side_effects(a)
	// Keep selection colors from local config but terminal colors come from
	// the restored session snapshot.
	a.dirty = true
	return true
}

// daemon_send_input forwards keyboard or paste bytes to the daemon session.
daemon_send_input :: proc(a: ^App, data: []u8) {
	if !a.daemon_active || a.daemon_fd < 0 || len(data) == 0 {
		return
	}
	daemon.send_frame(a.daemon_fd, daemon.MSG_INPUT, data)
}

// daemon_send_resize informs the daemon of a new grid size and cell pixels.
daemon_send_resize :: proc(a: ^App, cols, rows, cell_w, cell_h: int) {
	if !a.daemon_active || a.daemon_fd < 0 {
		return
	}
	payload := daemon.encode_resize(cols, rows, cell_w, cell_h)
	daemon.send_frame(a.daemon_fd, daemon.MSG_RESIZE, payload)
	delete(payload)
}

// daemon_pump reads and processes one frame from the daemon.
daemon_pump :: proc(a: ^App) {
	if !a.daemon_active || a.daemon_fd < 0 {
		return
	}
	kind, payload, ok := daemon.read_frame(a.daemon_fd)
	if !ok {
		delete(payload)
		push_diag_str(a, "daemon: connection lost")
		sys.close(a.daemon_fd)
		a.daemon_fd = -1
		a.daemon_active = false
		a.running = false
		return
	}
	defer delete(payload)
	switch kind {
	case daemon.MSG_OUTPUT:
		handle_pty_output(a, payload)
	case daemon.MSG_CLIPBOARD:
		if a.win != nil && len(payload) > 0 {
			window.window_set_clipboard(a.win, payload, false)
		}
	case daemon.MSG_CHILD_EXIT:
		a.running = false
	case daemon.MSG_ERROR:
		push_diag_fmt(a, "daemon: %s", string(payload))
	case:
	}
}

// app_detach hands the current terminal snapshot to the daemon and closes the
// window without hanging up the child.
app_detach :: proc(a: ^App) {
	if !a.cfg.daemon.enabled {
		push_diag_str(a, "daemon is disabled in config")
		return
	}
	if !a.daemon_active || a.daemon_fd < 0 {
		push_diag_str(a, "not attached to a daemon session")
		return
	}
	blob := vt.snapshot_save(&a.term)
	sent := daemon.send_frame(a.daemon_fd, daemon.MSG_DETACH, blob)
	delete(blob)
	if !sent {
		push_diag_str(a, "daemon: detach failed")
		return
	}
	// Output frames may be queued ahead of the detach acknowledgement.
	for {
		kind, reply, ok := daemon.read_frame(a.daemon_fd)
		if !ok {
			delete(reply)
			push_diag_str(a, "daemon: detach was not acknowledged")
			break
		}
		if kind == daemon.MSG_DETACHED {
			delete(reply)
			break
		}
		if kind == daemon.MSG_OUTPUT {
			handle_pty_output(a, reply)
		} else if kind == daemon.MSG_ERROR {
			push_diag_fmt(a, "daemon: %s", string(reply))
		}
		delete(reply)
	}
	sys.close(a.daemon_fd)
	a.daemon_fd = -1
	a.daemon_active = false
	a.running = false
}

// suppress unused import warning for pty when daemon code path is compiled.
_ :: pty.Pty
