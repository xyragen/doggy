// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Session daemon: owns PTYs across window detach and reattach and speaks a
// small length prefixed binary protocol over a Unix stream socket.
//
// The daemon keeps a live Terminal mirror for every session. While a client
// window is attached, raw PTY output is forwarded to it and the mirror is
// parsed in lockstep without emitting duplicate terminal replies. When the
// window detaches, the daemon keeps reading the PTY, answers queries, and
// updates the terminal so a later reattach can restore the exact grid,
// colors, and scrollback.

package daemon

import "core:fmt"
import "core:strings"
import sys "../sys"
import pty "../pty"
import vt "../vt"

MSG_HELLO      :: u8(1)
MSG_SNAPSHOT   :: u8(2)
MSG_OUTPUT     :: u8(3)
MSG_INPUT      :: u8(4)
MSG_RESIZE     :: u8(5)
MSG_DETACH     :: u8(6)
MSG_DETACHED   :: u8(7)
MSG_CHILD_EXIT :: u8(8)
MSG_ERROR      :: u8(9)
MSG_CLIPBOARD  :: u8(10)

HELLO_MODE_ATTACH    :: u8(0) // attach any detached session, else create
HELLO_MODE_CREATE    :: u8(1) // always create a new session
HELLO_MODE_ATTACH_ID :: u8(2) // attach a specific session id

MAX_FRAME :: 64 * 1024 * 1024

// Hello is the first client message on a new connection.
Hello :: struct {
	mode:       u8,
	session_id: u32,
	cols:       int,
	rows:       int,
	cell_w:     int,
	cell_h:     int,
	scrollback: int,
	palette:    [16]u32,
	fg:         u32,
	bg:         u32,
	cursor:     u32,
	shell:      string,
}

// ------------------------------------------------------------ encoding

@(private = "file")
put_u16 :: proc(buf: ^[dynamic]u8, v: u16) {
	append(buf, u8(v & 0xFF), u8((v >> 8) & 0xFF))
}

@(private = "file")
put_u32 :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v & 0xFF), u8((v >> 8) & 0xFF), u8((v >> 16) & 0xFF), u8((v >> 24) & 0xFF))
}

@(private = "file")
get_u16 :: proc(data: []u8, off: int) -> (u16, bool) {
	if off < 0 || off + 2 > len(data) {
		return 0, false
	}
	return u16(data[off]) | (u16(data[off + 1]) << 8), true
}

@(private = "file")
get_u32 :: proc(data: []u8, off: int) -> (u32, bool) {
	if off < 0 || off + 4 > len(data) {
		return 0, false
	}
	return u32(data[off]) | (u32(data[off + 1]) << 8) | (u32(data[off + 2]) << 16) | (u32(data[off + 3]) << 24), true
}

// encode_hello serializes a Hello into a heap allocated frame payload.
encode_hello :: proc(h: Hello) -> []u8 {
	buf := make([dynamic]u8, 0, 98 + len(h.shell))
	append(&buf, 1) // protocol version
	append(&buf, h.mode)
	put_u32(&buf, h.session_id)
	put_u16(&buf, u16(clamp(h.cols, 1, 65535)))
	put_u16(&buf, u16(clamp(h.rows, 1, 65535)))
	put_u16(&buf, u16(clamp(h.cell_w, 0, 65535)))
	put_u16(&buf, u16(clamp(h.cell_h, 0, 65535)))
	put_u32(&buf, u32(max(h.scrollback, 0)))
	for c in h.palette {
		put_u32(&buf, c)
	}
	put_u32(&buf, h.fg)
	put_u32(&buf, h.bg)
	put_u32(&buf, h.cursor)
	put_u32(&buf, u32(len(h.shell)))
	for b in transmute([]u8)h.shell {
		append(&buf, b)
	}
	return buf[:]
}

// decode_hello parses a HELLO payload. The returned shell string aliases data.
decode_hello :: proc(data: []u8) -> (h: Hello, ok: bool) {
	if len(data) < 98 {
		return h, false
	}
	if data[0] != 1 {
		return h, false
	}
	h.mode = data[1]
	sid, ok1 := get_u32(data, 2)
	cols, ok2 := get_u16(data, 6)
	rows, ok3 := get_u16(data, 8)
	cw, ok4 := get_u16(data, 10)
	ch, ok5 := get_u16(data, 12)
	sb, ok6 := get_u32(data, 14)
	if !(ok1 && ok2 && ok3 && ok4 && ok5 && ok6) {
		return h, false
	}
	h.session_id = sid
	h.cols = int(cols)
	h.rows = int(rows)
	h.cell_w = int(cw)
	h.cell_h = int(ch)
	h.scrollback = int(min(sb, 2000000))
	for i in 0 ..< 16 {
		v, vok := get_u32(data, 18 + i * 4)
		if !vok {
			return h, false
		}
		h.palette[i] = v
	}
	fg, ok7 := get_u32(data, 82)
	bg, ok8 := get_u32(data, 86)
	cursor, ok9 := get_u32(data, 90)
	shell_len, ok10 := get_u32(data, 94)
	if !(ok7 && ok8 && ok9 && ok10) {
		return h, false
	}
	if int(shell_len) != len(data) - 98 {
		return h, false
	}
	h.fg = fg
	h.bg = bg
	h.cursor = cursor
	h.shell = string(data[98:])
	if h.cols < 1 || h.rows < 1 || h.cols > 4096 || h.rows > 4096 {
		return h, false
	}
	if len(h.shell) == 0 || len(h.shell) > 4096 {
		return h, false
	}
	return h, true
}

// encode_resize serializes a resize payload: cols, rows, cell_w, cell_h.
encode_resize :: proc(cols, rows, cell_w, cell_h: int) -> []u8 {
	buf := make([dynamic]u8, 0, 8)
	put_u16(&buf, u16(clamp(cols, 1, 65535)))
	put_u16(&buf, u16(clamp(rows, 1, 65535)))
	put_u16(&buf, u16(clamp(cell_w, 0, 65535)))
	put_u16(&buf, u16(clamp(cell_h, 0, 65535)))
	return buf[:]
}

// decode_resize parses a resize payload.
decode_resize :: proc(data: []u8) -> (cols, rows, cell_w, cell_h: int, ok: bool) {
	if len(data) < 8 {
		return 0, 0, 0, 0, false
	}
	c, _ := get_u16(data, 0)
	r, _ := get_u16(data, 2)
	cw, _ := get_u16(data, 4)
	ch, _ := get_u16(data, 6)
	return int(c), int(r), int(cw), int(ch), true
}

// encode_snapshot_payload prefixes a snapshot with the session id and a flag
// telling the client whether an existing detached session was attached.
encode_snapshot_payload :: proc(session_id: u32, existing: bool, snapshot: []u8) -> []u8 {
	buf := make([dynamic]u8, 0, 5 + len(snapshot))
	put_u32(&buf, session_id)
	append(&buf, 1 if existing else 0)
	for b in snapshot {
		append(&buf, b)
	}
	return buf[:]
}

// ------------------------------------------------------------ socket io

// sock_write_all writes every byte, suppressing SIGPIPE on closed peers.
sock_write_all :: proc(fd: i32, data: []u8) -> bool {
	total := len(data)
	off := 0
	for off < total {
		n := sys.send(fd, rawptr(&data[off]), uint(total - off), sys.MSG_NOSIGNAL)
		if n <= 0 {
			return false
		}
		off += n
	}
	return true
}

// sock_read_all reads exactly len(data) bytes from a blocking socket.
sock_read_all :: proc(fd: i32, data: []u8) -> bool {
	total := len(data)
	off := 0
	for off < total {
		n := sys.recv(fd, rawptr(&data[off]), uint(total - off), 0)
		if n <= 0 {
			return false
		}
		off += n
	}
	return true
}

// send_frame writes one protocol frame: kind byte and u32 little endian
// payload length followed by the payload.
send_frame :: proc(fd: i32, kind: u8, payload: []u8) -> bool {
	hdr: [5]u8
	hdr[0] = kind
	ln := u32(len(payload))
	hdr[1] = u8(ln & 0xFF)
	hdr[2] = u8((ln >> 8) & 0xFF)
	hdr[3] = u8((ln >> 16) & 0xFF)
	hdr[4] = u8((ln >> 24) & 0xFF)
	if !sock_write_all(fd, hdr[:]) {
		return false
	}
	if len(payload) > 0 {
		return sock_write_all(fd, payload)
	}
	return true
}

// read_frame reads one protocol frame. The payload is allocated with the
// caller's allocator and must be deleted by the caller when non nil.
read_frame :: proc(fd: i32) -> (kind: u8, payload: []u8, ok: bool) {
	hdr: [5]u8
	if !sock_read_all(fd, hdr[:]) {
		return 0, nil, false
	}
	ln := int(hdr[1]) | (int(hdr[2]) << 8) | (int(hdr[3]) << 16) | (int(hdr[4]) << 24)
	if ln < 0 || ln > MAX_FRAME {
		return 0, nil, false
	}
	if ln == 0 {
		return hdr[0], nil, true
	}
	buf := make([]u8, ln)
	if !sock_read_all(fd, buf) {
		delete(buf)
		return 0, nil, false
	}
	return hdr[0], buf, true
}

// ------------------------------------------------------------ server

Session :: struct {
	id:         u32,
	term:       vt.Terminal,
	child:      pty.Pty,
	pty_open:   bool,
	client_fd:  i32,
	dead:       bool,
	// OSC 52 clipboard writes received while detached are kept here and
	// delivered to the next attached window as a MSG_CLIPBOARD frame.
	pending_clipboard:       [dynamic]u8,
	pending_clipboard_ready: bool,
}

Daemon :: struct {
	listen_fd:   i32,
	socket_path: string,
	sessions:    [dynamic]^Session,
	next_id:     u32,
	running:     bool,
}

@(private = "file")
stop_flag: bool

@(private = "file")
on_signal :: proc "c" (sig: i32) {
	stop_flag = true
}

@(private = "file")
pty_write_all :: proc(s: ^Session, data: []u8) {
	if !s.pty_open {
		return
	}
	off := 0
	for off < len(data) {
		n := pty.write(&s.child, data[off:])
		if n <= 0 {
			break
		}
		off += n
	}
}

// flush_mirror forwards terminal replies when no window is attached and
// drains side effect buffers that the daemon does not serve itself.
@(private = "file")
flush_mirror :: proc(s: ^Session) {
	if len(s.term.responses) > 0 {
		if s.client_fd < 0 {
			pty_write_all(s, s.term.responses[:])
		}
		vt.terminal_clear_responses(&s.term)
	}
	if data, ok := vt.terminal_take_clipboard(&s.term); ok {
		if s.client_fd < 0 {
			clear(&s.pending_clipboard)
			for b in data {
				append(&s.pending_clipboard, b)
			}
			s.pending_clipboard_ready = true
		}
	}
}

@(private = "file")
close_client :: proc(s: ^Session) {
	if s.client_fd >= 0 {
		sys.close(s.client_fd)
		s.client_fd = -1
	}
	s.term.responses_enabled = true
}

@(private = "file")
find_session :: proc(d: ^Daemon, id: u32) -> ^Session {
	for i in 0 ..< len(d.sessions) {
		if d.sessions[i].id == id {
			return d.sessions[i]
		}
	}
	return nil
}

@(private = "file")
find_detached :: proc(d: ^Daemon) -> ^Session {
	for i := len(d.sessions) - 1; i >= 0; i -= 1 {
		s := d.sessions[i]
		if s != nil && !s.dead && s.client_fd < 0 {
			return s
		}
	}
	return nil
}

@(private = "file")
send_error :: proc(fd: i32, msg: string) {
	bytes := transmute([]u8)msg
	send_frame(fd, MSG_ERROR, bytes)
}

// handle_new_client reads HELLO and either attaches a detached session or
// creates a new one, then sends the initial snapshot.
@(private = "file")
handle_new_client :: proc(d: ^Daemon, fd: i32) {
	kind, payload, ok := read_frame(fd)
	if !ok || kind != MSG_HELLO {
		delete(payload)
		sys.close(fd)
		return
	}
	hello, hok := decode_hello(payload)
	shell_copy := strings.clone(hello.shell)
	defer {
		delete(shell_copy)
		delete(payload)
	}
	if !hok {
		send_error(fd, "invalid hello")
		sys.close(fd)
		return
	}

	s: ^Session = nil
	existing := false
	switch hello.mode {
	case HELLO_MODE_CREATE:
		// Always spawn a new session below.
	case HELLO_MODE_ATTACH_ID:
		cand := find_session(d, hello.session_id)
		if cand != nil && !cand.dead && cand.client_fd < 0 {
			s = cand
			existing = true
		}
	case HELLO_MODE_ATTACH:
		fallthrough
	case:
		cand := find_detached(d)
		if cand != nil {
			s = cand
			existing = true
		}
	}

	if s == nil {
		if hello.mode == HELLO_MODE_ATTACH_ID {
			send_error(fd, "session not found or already attached")
			sys.close(fd)
			return
		}
		child, perr := pty.spawn(pty.Spawn_Options{
			argv = []string{shell_copy},
			cols = hello.cols,
			rows = hello.rows,
		})
		if len(perr) > 0 {
			send_error(fd, perr)
			sys.close(fd)
			return
		}
		// Sessions are heap allocated so the parser emitter pointer stored in
		// term stays valid when the session list grows.
		sess := new(Session)
		sess.id = d.next_id
		d.next_id += 1
		sess.child = child
		sess.pty_open = true
		sess.client_fd = -1
		sess.pending_clipboard = make([dynamic]u8)
		vt.terminal_init(
			&sess.term,
			hello.cols,
			hello.rows,
			hello.scrollback,
			hello.palette,
			hello.fg,
			hello.bg,
			hello.cursor,
			hello.cell_w,
			hello.cell_h,
		)
		append(&d.sessions, sess)
		s = sess
	}

	if s.client_fd >= 0 {
		send_error(fd, "session already attached")
		sys.close(fd)
		return
	}
	s.client_fd = fd
	s.term.responses_enabled = false
	vt.terminal_clear_responses(&s.term)
	if existing {
		// The new window owns the grid size for the attached session.
		pty.resize(&s.child, hello.cols, hello.rows, hello.cell_w, hello.cell_h)
		vt.terminal_resize(&s.term, hello.cols, hello.rows)
		vt.terminal_set_cell_pixels(&s.term, hello.cell_w, hello.cell_h)
	}

	snap := vt.snapshot_save(&s.term)
	out := encode_snapshot_payload(s.id, existing, snap)
	delete(snap)
	sent := send_frame(fd, MSG_SNAPSHOT, out)
	delete(out)
	if sent && s.pending_clipboard_ready {
		if len(s.pending_clipboard) > 0 && !send_frame(fd, MSG_CLIPBOARD, s.pending_clipboard[:]) {
			sent = false
		}
		s.pending_clipboard_ready = false
		clear(&s.pending_clipboard)
	}
	if !sent {
		close_client(s)
	}
}

@(private = "file")
handle_client_message :: proc(s: ^Session, kind: u8, payload: []u8) -> (close_now: bool) {
	switch kind {
	case MSG_INPUT:
		pty_write_all(s, payload)
	case MSG_RESIZE:
		cols, rows, cw, ch, ok := decode_resize(payload)
		if ok {
			pty.resize(&s.child, cols, rows, cw, ch)
			vt.terminal_resize(&s.term, cols, rows)
			vt.terminal_set_cell_pixels(&s.term, cw, ch)
		}
	case MSG_DETACH:
		if len(payload) > 0 {
			vt.snapshot_restore(&s.term, payload)
		}
		send_frame(s.client_fd, MSG_DETACHED, nil)
		s.term.responses_enabled = true
		return true
	case:
	}
	return false
}

@(private = "file")
pump_session_pty :: proc(s: ^Session) {
	if !s.pty_open {
		return
	}
	buf: [65536]u8
	for {
		n, eof := pty.read(&s.child, buf[:])
		if n > 0 {
			vt.terminal_feed(&s.term, buf[:n])
			flush_mirror(s)
			if s.client_fd >= 0 {
				if !send_frame(s.client_fd, MSG_OUTPUT, buf[:n]) {
					close_client(s)
				}
			}
			continue
		}
		if eof {
			s.pty_open = false
			code, _ := pty.reap(&s.child)
			if s.client_fd >= 0 {
				exit_payload := make([dynamic]u8, 0, 4)
				put_u32(&exit_payload, u32(i32(code)))
				send_frame(s.client_fd, MSG_CHILD_EXIT, exit_payload[:])
				delete(exit_payload)
				close_client(s)
			}
			pty.close(&s.child)
			s.dead = true
			break
		}
		break
	}
}

// daemon_run binds the Unix socket and serves sessions until SIGINT/SIGTERM.
daemon_run :: proc(socket_path: string) -> (ok: bool, err: string) {
	addr, aok := sys.sockaddr_un(socket_path)
	if !aok {
		return false, "socket path is empty or too long"
	}
	cpath := strings.clone_to_cstring(socket_path)
	defer delete(cpath)

	// Refuse to steal a live socket; remove a stale one.
	probe := sys.socket(sys.AF_UNIX, sys.SOCK_STREAM, 0)
	if probe >= 0 {
		if sys.connect(probe, &addr, u32(size_of(sys.Sockaddr_Un))) == 0 {
			sys.close(probe)
			return false, "daemon is already listening on this socket"
		}
		sys.close(probe)
	}
	sys.unlink(cpath)

	lfd := sys.socket(sys.AF_UNIX, sys.SOCK_STREAM, 0)
	if lfd < 0 {
		return false, fmt.aprintf("socket() failed: errno %d", sys.errno_value())
	}
	if sys.bind(lfd, &addr, u32(size_of(sys.Sockaddr_Un))) != 0 {
		sys.close(lfd)
		return false, fmt.aprintf("bind() failed: errno %d", sys.errno_value())
	}
	sys.chmod(cpath, 0o600)
	if sys.listen(lfd, 16) != 0 {
		sys.close(lfd)
		sys.unlink(cpath)
		return false, fmt.aprintf("listen() failed: errno %d", sys.errno_value())
	}
	sys.set_nonblocking(lfd)

	// Signal handling: ignore SIGPIPE, stop cleanly on SIGINT/SIGTERM.
	sys.signal(13, rawptr(uintptr(1)))
	stop_flag = false
	sys.signal(15, cast(rawptr)on_signal)
	sys.signal(2, cast(rawptr)on_signal)

	d: Daemon
	d.listen_fd = lfd
	d.socket_path = socket_path
	d.sessions = make([dynamic]^Session)

	Poll_Entry :: struct {
		fd:      i32,
		session: int,
		role:    u8, // 0 listener, 1 pty, 2 client
	}
	entries: [160]Poll_Entry
	pfds: [160]sys.Pollfd

	for !stop_flag {
		n_entries := 0
		entries[n_entries] = Poll_Entry{fd = lfd, session = -1, role = 0}
		pfds[n_entries] = sys.Pollfd{fd = lfd, events = sys.POLLIN}
		n_entries += 1
		for i in 0 ..< len(d.sessions) {
			s := d.sessions[i]
			if s == nil || s.dead || n_entries >= len(entries) {
				continue
			}
			if s.pty_open {
				entries[n_entries] = Poll_Entry{fd = s.child.master, session = i, role = 1}
				pfds[n_entries] = sys.Pollfd{fd = s.child.master, events = sys.POLLIN}
				n_entries += 1
			}
			if s.client_fd >= 0 && n_entries < len(entries) {
				entries[n_entries] = Poll_Entry{fd = s.client_fd, session = i, role = 2}
				pfds[n_entries] = sys.Pollfd{fd = s.client_fd, events = sys.POLLIN}
				n_entries += 1
			}
		}
		ready := sys.poll(&pfds[0], uint(n_entries), 100)
		if ready > 0 {
			for e in 0 ..< n_entries {
				if pfds[e].revents == 0 {
					continue
				}
				entry := entries[e]
				switch entry.role {
				case 0:
					for {
						cfd := sys.accept(lfd, nil, nil)
						if cfd < 0 {
							break
						}
						handle_new_client(&d, cfd)
					}
				case 1:
					if entry.session < len(d.sessions) && d.sessions[entry.session] != nil {
						pump_session_pty(d.sessions[entry.session])
					}
				case 2:
					if entry.session >= len(d.sessions) {
						continue
					}
					s := d.sessions[entry.session]
					if s == nil || s.dead || s.client_fd != entry.fd {
						continue
					}
					kind, payload, rok := read_frame(s.client_fd)
					if !rok {
						delete(payload)
						close_client(s)
						continue
					}
					close_now := handle_client_message(s, kind, payload)
					delete(payload)
					if close_now {
						close_client(s)
					}
				}
			}
		}
		// Compact finished sessions once their child has been reaped.
		for i := 0; i < len(d.sessions); {
			s := d.sessions[i]
			if s != nil && s.dead {
				if s.child.pid > 0 {
					_, exited := pty.reap(&s.child)
					if !exited {
						i += 1
						continue
					}
				}
				close_client(s)
				if s.pty_open {
					pty.close(&s.child)
				}
				vt.terminal_destroy(&s.term)
				delete(s.pending_clipboard)
				free(s)
				ordered_remove(&d.sessions, i)
			} else {
				i += 1
			}
		}
	}

	for i in 0 ..< len(d.sessions) {
		s := d.sessions[i]
		if s == nil {
			continue
		}
		close_client(s)
		if s.pty_open {
			pty.terminate(&s.child)
			pty.close(&s.child)
		}
		vt.terminal_destroy(&s.term)
		delete(s.pending_clipboard)
		free(s)
	}
	delete(d.sessions)
	sys.close(lfd)
	sys.unlink(cpath)
	return true, ""
}
