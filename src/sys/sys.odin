// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Thin libc/libutil bindings shared by the PTY, PTY daemon, and main loop.
// Only the calls Doggy needs are declared here instead of pulling in a full
// libc package, which keeps the binary self contained and predictable.

package sys

Fd :: i32

// Terminal window size passed to the kernel with TIOCSWINSZ/forkpty.
Winsize :: struct {
	ws_row:    u16,
	ws_col:    u16,
	ws_xpixel: u16,
	ws_ypixel: u16,
}

// poll(2) descriptor and flags.
Pollfd :: struct {
	fd:      i32,
	events:  i16,
	revents: i16,
}

POLLIN  :: i16(0x0001)
POLLOUT :: i16(0x0004)
POLLERR :: i16(0x0008)
POLLHUP :: i16(0x0010)

// Socket address for AF_UNIX sockets.
Sockaddr_Un :: struct {
	sa_family: u16,
	sa_path:   [108]u8,
}

AF_UNIX       :: i32(1)
SOCK_STREAM   :: i32(1)
SOL_SOCKET    :: i32(1)
SO_REUSEADDR  :: i32(2)
MSG_NOSIGNAL  :: i32(0x4000)
MSG_DONTWAIT  :: i32(0x0040)

// fcntl commands and flags on Linux.
F_GETFL    :: i32(3)
F_SETFL    :: i32(4)
O_NONBLOCK :: i32(0x800)

// ioctls used for PTY setup on Linux.
TIOCSCTTY  :: uint(0x540E)
TIOCSWINSZ :: uint(0x5414)
TIOCGWINSZ :: uint(0x5413)

// errno values on Linux.
EIO    :: i32(5)
EAGAIN :: i32(11)

// mmap protection and flags.
PROT_READ  :: i32(1)
PROT_WRITE :: i32(2)
MAP_PRIVATE :: i32(2)

// Locale category for setlocale.
LC_ALL :: i32(6)

// Signals.
SIGHUP  :: i32(1)
SIGINT  :: i32(2)
SIGKILL :: i32(9)
SIGTERM :: i32(15)
SIGPIPE :: i32(13)
SIGCHLD :: i32(17)

WNOHANG :: i32(1)

foreign import libc "system:c"
foreign import util "system:util"

@(default_calling_convention = "c")
foreign libc {
	@(link_name="__errno_location")
	__errno_location :: proc() -> ^i32 ---
	read :: proc(fd: i32, buf: rawptr, count: uint) -> int ---
	write :: proc(fd: i32, buf: rawptr, count: uint) -> int ---
	close :: proc(fd: i32) -> i32 ---
	fork :: proc() -> i32 ---
	setsid :: proc() -> i32 ---
	dup2 :: proc(oldfd, newfd: i32) -> i32 ---
	execvp :: proc(file: cstring, argv: [^]cstring) -> i32 ---
	_exit :: proc(status: i32) ---
	ioctl :: proc(fd: i32, request: uint, #c_vararg args: ..any) -> i32 ---
	fcntl :: proc(fd: i32, cmd: i32, #c_vararg args: ..any) -> i32 ---
	waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
	kill :: proc(pid: i32, sig: i32) -> i32 ---
	poll :: proc(fds: [^]Pollfd, nfds: uint, timeout: i32) -> i32 ---
	getenv :: proc(name: cstring) -> cstring ---
	setenv :: proc(name, value: cstring, overwrite: i32) -> i32 ---
	getuid :: proc() -> u32 ---
	getpid :: proc() -> i32 ---
	pipe :: proc(fds: ^[2]i32) -> i32 ---
	mmap :: proc(addr: rawptr, len: uint, prot: i32, flags: i32, fd: i32, offset: i64) -> rawptr ---
	munmap :: proc(addr: rawptr, len: uint) -> i32 ---
	setlocale :: proc(category: i32, locale: cstring) -> cstring ---
	signal :: proc(sig: i32, handler: rawptr) -> rawptr ---
	unlink :: proc(path: cstring) -> i32 ---
	chmod :: proc(path: cstring, mode: u32) -> i32 ---
	readlink :: proc(path: cstring, buf: rawptr, bufsiz: uint) -> int ---
	socket :: proc(domain, type, protocol: i32) -> i32 ---
	bind :: proc(fd: i32, addr: ^Sockaddr_Un, len: u32) -> i32 ---
	listen :: proc(fd: i32, backlog: i32) -> i32 ---
	accept :: proc(fd: i32, addr: rawptr, len: ^u32) -> i32 ---
	connect :: proc(fd: i32, addr: ^Sockaddr_Un, len: u32) -> i32 ---
	setsockopt :: proc(fd: i32, level, optname: i32, optval: rawptr, optlen: u32) -> i32 ---
	recv :: proc(fd: i32, buf: rawptr, len: uint, flags: i32) -> int ---
	send :: proc(fd: i32, buf: rawptr, len: uint, flags: i32) -> int ---
}

@(default_calling_convention = "c")
foreign util {
	forkpty :: proc(amaster: ^i32, name: cstring, termp: rawptr, winp: ^Winsize) -> i32 ---
	openpty :: proc(amaster, aslave: ^i32, name: cstring, termp: rawptr, winp: ^Winsize) -> i32 ---
}

// errno_value returns the thread local errno for the calling thread.
errno_value :: proc() -> i32 {
	p := __errno_location()
	if p == nil {
		return 0
	}
	return p^
}

// Make a descriptor non blocking. Returns true on success.
set_nonblocking :: proc(fd: i32) -> bool {
	flags := fcntl(fd, F_GETFL)
	if flags < 0 {
		return false
	}
	return fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0
}

// Set the child terminal size and let the kernel deliver SIGWINCH.
set_winsize :: proc(fd: i32, cols, rows, cell_w, cell_h: int) -> bool {
	ws := Winsize{
		ws_row    = u16(clamp(rows, 1, 0xFFFF)),
		ws_col    = u16(clamp(cols, 1, 0xFFFF)),
		ws_xpixel = u16(clamp(cols * cell_w, 0, 0xFFFF)),
		ws_ypixel = u16(clamp(rows * cell_h, 0, 0xFFFF)),
	}
	return ioctl(fd, TIOCSWINSZ, &ws) == 0
}

// Close every descriptor from 3 up to limit. Used in forked children right
// before exec so sockets, PTY masters, and X connections are not inherited.
close_extra_fds :: proc(limit := 1024) {
	fd: i32 = 3
	for fd < i32(limit) {
		close(fd)
		fd += 1
	}
}

// Read an environment variable as an Odin string. Returns "" when unset.
get_env :: proc(name: cstring) -> string {
	v := getenv(name)
	if v == nil {
		return ""
	}
	return string(v)
}

// Write every byte of a buffer to a blocking descriptor.
write_all :: proc "contextless" (fd: i32, data: []u8) -> bool {
	off := 0
	total := uint(len(data))
	for off < int(total) {
		n := write(fd, rawptr(&data[off]), total - uint(off))
		if n <= 0 {
			return false
		}
		off += n
	}
	return true
}

// Format a sockaddr_un path from an Odin string. Paths longer than the
// kernel limit are rejected so the address can never be truncated.
sockaddr_un :: proc(path: string) -> (addr: Sockaddr_Un, ok: bool) {
	// Zero the whole address so the bytes after the path stay NUL and the
	// kernel binds a filesystem socket instead of an abstract one.
	addr = {}
	if len(path) == 0 || len(path) >= len(addr.sa_path) {
		return addr, false
	}
	addr.sa_family = u16(AF_UNIX)
	bytes := transmute([]u8)path
	for i in 0 ..< len(bytes) {
		addr.sa_path[i] = bytes[i]
	}
	return addr, true
}
