// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// doggyd session daemon entry point. Listens on a Unix socket and keeps
// terminal sessions alive while windows detach and reattach.

package main

import "core:fmt"
import "core:os"
import "core:strings"
import sys "../src/sys"
import daemon "../src/daemon"

main :: proc() {
	socket_path := ""
	foreground := false
	i := 1
	for i < len(os.args) {
		arg := os.args[i]
		if arg == "--socket" && i + 1 < len(os.args) {
			socket_path = os.args[i + 1]
			i += 2
			continue
		} else if arg == "--foreground" || arg == "--no-daemonize" {
			foreground = true
		}
		i += 1
	}
	owned_socket := false
	if len(socket_path) == 0 {
		env := sys.get_env("DOGGY_SOCKET")
		if len(env) > 0 {
			socket_path = env
		} else {
			socket_path = fmt.aprintf("/run/user/%d/doggy.sock", sys.getuid())
			owned_socket = true
		}
	} else {
		socket_path = strings.clone(socket_path)
		owned_socket = true
	}
	if !foreground {
		// Daemonize: parent exits, child starts a new session so closing a
		// terminal window does not deliver SIGHUP.
		pid := sys.fork()
		if pid < 0 {
			fmt.eprintln("doggyd: fork failed")
			os.exit(1)
		}
		if pid > 0 {
			os.exit(0)
		}
		sys.close_extra_fds()
		sys.setsid()
		sys.signal(1, rawptr(uintptr(1)))
	}

	ok, err := daemon.daemon_run(socket_path)
	if owned_socket {
		delete(socket_path)
	}
	if !ok {
		fmt.eprintln("doggyd:", err)
		os.exit(1)
	}
}
