// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Embedded Lua 5.4 configuration loader, hot reload support, key binding
// callbacks, and plugin hooks.
//
// lua_load_config evaluates ~/.config/doggy/init.lua in protected mode into a
// fresh Config. Syntax errors and bad field types never crash the terminal:
// the candidate falls back to defaults and records diagnostics in cfg.errors.
// The global table "doggy" exposes write, log, and on(event, fn) for user
// scripts; key bindings may hold Lua functions kept in the registry.

package lua

import "core:c"
import "core:fmt"
import "base:runtime"
import "core:strings"
import l "vendor:lua/5.4"
import cfg "../config"

Lua :: struct {
	L:            ^l.State,
	loaded:       bool,
	host:         rawptr,
	write_cb:     proc(user: rawptr, data: []u8),
	log_cb:       proc(user: rawptr, msg: string),
	user_context: runtime.Context,
}

// ------------------------------------------------------------ doggy API

@(private = "file")
lu_from_upvalue :: proc "contextless" (L: ^l.State) -> ^Lua {
	return cast(^Lua)l.touserdata(L, l.REGISTRYINDEX - 1)
}

@(private = "file")
cf_write :: proc "c" (L: ^l.State) -> c.int {
	count: c.size_t
	s := l.tolstring(L, 1, &count)
	if s == nil {
		return 0
	}
	lu := lu_from_upvalue(L)
	if lu == nil {
		return 0
	}
	context = lu.user_context
	if lu.write_cb != nil {
		raw := transmute([]u8)string(s)
		lu.write_cb(lu.host, raw)
	}
	return 0
}

@(private = "file")
cf_log :: proc "c" (L: ^l.State) -> c.int {
	s := l.tolstring(L, 1, nil)
	if s == nil {
		return 0
	}
	lu := lu_from_upvalue(L)
	if lu == nil {
		return 0
	}
	context = lu.user_context
	msg := string(s)
	if lu.log_cb != nil {
		lu.log_cb(lu.host, msg)
	} else {
		fmt.eprintln("doggy.log:", msg)
	}
	return 0
}

@(private = "file")
register_doggy_table :: proc(lu: ^Lua) {
	L := lu.L
	l.newtable(L)
	l.pushlightuserdata(L, rawptr(lu))
	l.pushcclosure(L, cf_write, 1)
	l.setfield(L, -2, "write")
	l.pushlightuserdata(L, rawptr(lu))
	l.pushcclosure(L, cf_log, 1)
	l.setfield(L, -2, "log")
	l.setglobal(L, "doggy")
}

// lua_open creates the Lua state, opens the standard libraries, and installs
// the doggy table. host is passed back to write_cb and log_cb.
lua_open :: proc(
	lu: ^Lua,
	host: rawptr,
	write_cb: proc(user: rawptr, data: []u8),
	log_cb: proc(user: rawptr, msg: string),
) -> (ok: bool, err: string) {
	lu^ = {}
	lu.host = host
	lu.write_cb = write_cb
	lu.log_cb = log_cb
	lu.user_context = context
	L := l.L_newstate()
	if L == nil {
		return false, "luaL_newstate failed"
	}
	lu.L = L
	l.L_openlibs(L)
	register_doggy_table(lu)
	// doggy.on is implemented in Lua so handlers live in the state and need
	// no host allocations.
	on_helper := "doggy._events = {}\n" +
		"function doggy.on(event, fn)\n" +
		"  local list = doggy._events[event]\n" +
		"  if not list then\n" +
		"    list = {}\n" +
		"    doggy._events[event] = list\n" +
		"  end\n" +
		"  list[#list + 1] = fn\n" +
		"end\n"
	helper_c := strings.clone_to_cstring(on_helper)
	defer delete(helper_c)
	if l.L_loadstring(L, helper_c) != .OK || l.pcall(L, 0, 0, 0) != 0 {
		err := fmt.aprintf("doggy helper failed: %s", string(l.tostring(L, -1)))
		pop(L, 1)
		l.close(L)
		lu.L = nil
		return false, err
	}
	lu.loaded = true
	return true, ""
}

// lua_close closes the Lua state and drops event callbacks.
lua_close :: proc(lu: ^Lua) {
	if lu == nil {
		return
	}
	if lu.L != nil {
		l.close(lu.L)
		lu.L = nil
	}
	lu.loaded = false
}

// ------------------------------------------------------------ field readers

@(private = "file")
pop :: proc(L: ^l.State, n: c.int) {
	l.settop(L, -n - 1)
}

@(private = "file")
read_string :: proc(L: ^l.State, idx: c.int, key: cstring, dst: ^string, out: ^cfg.Config, table: string) {
	t := l.Type(l.getfield(L, idx, key))
	if t == l.TSTRING {
		s := l.tostring(L, -1)
		delete(dst^)
		dst^ = strings.clone(string(s))
	} else if t != l.TNIL {
		cfg.config_add_error(out, "%s.%s must be a string", table, key)
	}
	pop(L, 1)
}

@(private = "file")
read_number :: proc(L: ^l.State, idx: c.int, key: cstring, dst: ^f32, out: ^cfg.Config, table: string) {
	t := l.Type(l.getfield(L, idx, key))
	if t == l.TNUMBER {
		dst^ = f32(l.tonumber(L, -1))
	} else if t != l.TNIL {
		cfg.config_add_error(out, "%s.%s must be a number", table, key)
	}
	pop(L, 1)
}

@(private = "file")
read_bool :: proc(L: ^l.State, idx: c.int, key: cstring, dst: ^bool, out: ^cfg.Config, table: string) {
	t := l.Type(l.getfield(L, idx, key))
	if t == l.TBOOLEAN {
		dst^ = bool(l.toboolean(L, -1))
	} else if t != l.TNIL {
		cfg.config_add_error(out, "%s.%s must be a boolean", table, key)
	}
	pop(L, 1)
}

@(private = "file")
read_color :: proc(L: ^l.State, idx: c.int, key: cstring, dst: ^u32, out: ^cfg.Config, table: string) {
	t := l.Type(l.getfield(L, idx, key))
	if t == l.TSTRING {
		s := l.tostring(L, -1)
		if c, good := cfg.parse_color(string(s)); good {
			dst^ = c
		} else {
			cfg.config_add_error(out, "%s.%s is not a color: %s", table, key, string(s))
		}
	} else if t != l.TNIL {
		cfg.config_add_error(out, "%s.%s must be a color string", table, key)
	}
	pop(L, 1)
}

// soak_tables drops the top value if it is a table and returns false when it
// is something else, recording a diagnostic.
@(private = "file")
get_global_table :: proc(L: ^l.State, name: cstring, out: ^cfg.Config) -> (ok: bool) {
	t := l.Type(l.getglobal(L, name))
	if t == l.TNIL {
		pop(L, 1)
		return false
	}
	if t != l.TTABLE {
		cfg.config_add_error(out, "%s must be a table", name)
		pop(L, 1)
		return false
	}
	return true
}

@(private = "file")
load_font :: proc(L: ^l.State, out: ^cfg.Config) {
	if !get_global_table(L, "font", out) {
		return
	}
	read_string(L, -1, "family", &out.font.family, out, "font")
	read_number(L, -1, "size", &out.font.size, out, "font")
	read_string(L, -1, "bold_family", &out.font.bold_family, out, "font")
	read_string(L, -1, "italic_family", &out.font.italic_family, out, "font")
	read_bool(L, -1, "ligatures", &out.font.ligatures, out, "font")
	read_number(L, -1, "cell_width_scale", &out.font.cell_width_scale, out, "font")
	read_number(L, -1, "cell_height_scale", &out.font.cell_height_scale, out, "font")
	pop(L, 1)
	if out.font.size < 4 || out.font.size > 96 {
		cfg.config_add_error(out, "font.size must be between 4 and 96")
		out.font.size = clamp(out.font.size, 4, 96)
	}
	if out.font.cell_width_scale <= 0 {
		out.font.cell_width_scale = 1
	}
	if out.font.cell_height_scale <= 0 {
		out.font.cell_height_scale = 1
	}
	if len(out.font.family) == 0 {
		delete(out.font.family)
		out.font.family = strings.clone("monospace")
	}
}

@(private = "file")
load_window :: proc(L: ^l.State, out: ^cfg.Config) {
	if !get_global_table(L, "window", out) {
		return
	}
	pad: f32 = f32(out.window.padding)
	read_number(L, -1, "padding", &pad, out, "window")
	read_number(L, -1, "opacity", &out.window.opacity, out, "window")
	read_bool(L, -1, "decorations", &out.window.decorations, out, "window")
	read_bool(L, -1, "confirm_close", &out.window.confirm_close, out, "window")
	read_bool(L, -1, "dynamic_title", &out.window.dynamic_title, out, "window")
	pop(L, 1)
	if pad < 0 || pad > 64 {
		cfg.config_add_error(out, "window.padding must be between 0 and 64")
		pad = clamp(pad, 0, 64)
	}
	out.window.padding = int(pad)
	if out.window.opacity < 0 || out.window.opacity > 1 {
		cfg.config_add_error(out, "window.opacity must be between 0 and 1")
		out.window.opacity = clamp(out.window.opacity, 0, 1)
	}
}

@(private = "file")
load_colors :: proc(L: ^l.State, out: ^cfg.Config) {
	if !get_global_table(L, "colors", out) {
		return
	}
	read_color(L, -1, "foreground", &out.colors.foreground, out, "colors")
	read_color(L, -1, "background", &out.colors.background, out, "colors")
	read_color(L, -1, "cursor", &out.colors.cursor, out, "colors")
	read_color(L, -1, "selection_fg", &out.colors.selection_fg, out, "colors")
	read_color(L, -1, "selection_bg", &out.colors.selection_bg, out, "colors")
	pt := l.Type(l.getfield(L, -1, "palette"))
	if pt == l.TTABLE {
		// Accept both 0-based (palette[0..15]) and 1-based arrays.
		base := i32(0)
		probe := l.Type(l.rawgeti(L, -1, 0))
		if probe == l.TSTRING {
			base = 0
		} else {
			base = 1
		}
		pop(L, 1) // remove probe value
		for i in 0 ..< 16 {
			vt := l.Type(l.rawgeti(L, -1, l.Integer(i) + l.Integer(base)))
			if vt == l.TSTRING {
				s := l.tostring(L, -1)
				if c, good := cfg.parse_color(string(s)); good {
					out.colors.palette[i] = c
				} else {
					cfg.config_add_error(out, "colors.palette[%d] is not a color: %s", i, string(s))
				}
			} else if vt != l.TNIL {
				cfg.config_add_error(out, "colors.palette[%d] must be a color string", i)
			}
			pop(L, 1)
		}
		pop(L, 1) // palette table
	} else {
		if pt != l.TNIL {
			cfg.config_add_error(out, "colors.palette must be a table")
		}
		pop(L, 1) // palette value or nil
	}
	pop(L, 1) // colors table
}

@(private = "file")
load_scrollback :: proc(L: ^l.State, out: ^cfg.Config) {
	if !get_global_table(L, "scrollback", out) {
		return
	}
	lines: f32 = f32(out.scrollback.lines)
	read_number(L, -1, "lines", &lines, out, "scrollback")
	read_number(L, -1, "multiplier", &out.scrollback.multiplier, out, "scrollback")
	pop(L, 1)
	if lines < 0 || lines > 2000000 {
		cfg.config_add_error(out, "scrollback.lines must be between 0 and 2000000")
		lines = clamp(lines, 0, 2000000)
	}
	out.scrollback.lines = int(lines)
	if out.scrollback.multiplier <= 0 || out.scrollback.multiplier > 100 {
		cfg.config_add_error(out, "scrollback.multiplier must be between 0 and 100")
		out.scrollback.multiplier = clamp(out.scrollback.multiplier, 1, 100)
	}
}

@(private = "file")
valid_socket_path :: proc(path: string) -> bool {
	if len(path) == 0 || len(path) >= 108 || path[0] != '/' {
		return false
	}
	// Reject traversal segments and control characters.
	start := 0
	for i in 0 ..= len(path) {
		if i == len(path) || path[i] == '/' {
			seg := path[start:i]
			if len(seg) == 2 && seg[0] == '.' && seg[1] == '.' {
				return false
			}
			start = i + 1
		} else if path[i] < 0x20 {
			return false
		}
	}
	return true
}

@(private = "file")
load_daemon :: proc(L: ^l.State, out: ^cfg.Config) {
	if !get_global_table(L, "daemon", out) {
		return
	}
	read_bool(L, -1, "enabled", &out.daemon.enabled, out, "daemon")
	t := l.Type(l.getfield(L, -1, "socket_path"))
	if t == l.TSTRING {
		s := l.tostring(L, -1)
		candidate := strings.clone(string(s))
		if valid_socket_path(candidate) {
			delete(out.daemon.socket_path)
			out.daemon.socket_path = candidate
		} else {
			cfg.config_add_error(out, "daemon.socket_path must be an absolute path under 108 bytes without '..'")
			delete(candidate)
		}
	} else if t != l.TNIL {
		cfg.config_add_error(out, "daemon.socket_path must be a string")
	}
	pop(L, 1)
	pop(L, 1)
}

@(private = "file")
load_keys :: proc(L: ^l.State, out: ^cfg.Config) {
	t := l.Type(l.getglobal(L, "keys"))
	if t == l.TNIL {
		pop(L, 1)
		return
	}
	if t != l.TTABLE {
		cfg.config_add_error(out, "keys must be a table")
		pop(L, 1)
		return
	}
	// A user keys table replaces the compiled defaults.
	cfg.config_clear_keybinds(out)
	l.pushnil(L)
	for l.next(L, -2) != 0 {
		// stack: -2 key, -1 value
		kt := l.type(L, -2)
		if kt != l.TSTRING {
			cfg.config_add_error(out, "keys entries must have string combos")
			pop(L, 1)
			continue
		}
		combo := string(l.tostring(L, -2))
		vt := l.type(L, -1)
		if vt == l.TSTRING {
			action := string(l.tostring(L, -1))
			if cfg.is_known_action(action) {
				_, old_ref, existed := cfg.config_find_binding(out, combo)
				if existed && old_ref >= 0 {
					l.L_unref(L, l.REGISTRYINDEX, old_ref)
				}
				cfg.config_set_keybind(out, combo, action)
			} else {
				cfg.config_add_error(out, "unknown key action '%s' for '%s'", action, combo)
			}
		} else if vt == l.TFUNCTION {
			l.pushvalue(L, -1)
			ref := l.L_ref(L, l.REGISTRYINDEX)
			_, old_ref, existed := cfg.config_find_binding(out, combo)
			if existed && old_ref >= 0 {
				l.L_unref(L, l.REGISTRYINDEX, old_ref)
			}
			cfg.config_set_keybind(out, combo, "", ref)
		} else {
			cfg.config_add_error(out, "keys entry '%s' must be an action string or function", combo)
		}
		pop(L, 1)
	}
	pop(L, 1)
}

// ------------------------------------------------------------ loading

// load_fps reads the optional top-level fps setting. 0 selects automatic
// pacing at the display refresh rate.
@(private = "file")
load_fps :: proc(L: ^l.State, out: ^cfg.Config) {
	t := l.Type(l.getglobal(L, "fps"))
	if t == l.TNUMBER {
		v := f32(l.tonumber(L, -1))
		if v < 0 || v > 1000 {
			cfg.config_add_error(out, "fps must be 0 (automatic) or between 1 and 1000")
			v = clamp(v, 0, 1000)
		}
		out.fps = v
	} else if t != l.TNIL {
		cfg.config_add_error(out, "fps must be a number")
	}
	pop(L, 1)
}

// lua_load_config evaluates the Lua file at path into a fresh Config. On
// syntax or runtime errors it returns ok=false with the error text; the
// returned Config is still valid (defaults plus any fields read before the
// failure) and must be destroyed by the caller with config_destroy.
// default_socket is used for daemon.socket_path when the script leaves it
// unset.
lua_load_config :: proc(lu: ^Lua, path: string, default_socket: string) -> (out: cfg.Config, ok: bool, err: string) {
	return lua_load_config_with_base(lu, path, default_socket, cfg.default_config())
}

// lua_load_config_with_base evaluates path on top of base, which is normally
// built from default_config plus desktop defaults. Ownership of base moves
// into the returned Config. Explicit Lua values override base values.
lua_load_config_with_base :: proc(
	lu: ^Lua,
	path: string,
	default_socket: string,
	base: cfg.Config,
) -> (out: cfg.Config, ok: bool, err: string) {
	out = base
	if len(default_socket) > 0 {
		delete(out.daemon.socket_path)
		out.daemon.socket_path = strings.clone(default_socket)
	}
	delete(out.loaded_path)
	out.loaded_path = strings.clone(path)
	if lu == nil || !lu.loaded || lu.L == nil {
		return out, false, "lua state is not initialized"
	}
	L := lu.L
	l.settop(L, 0)
	// Each load starts from fresh config globals so removing a section from
	// the file restores its default on reload.
	clear_tables := [7]cstring{"font", "window", "colors", "scrollback", "keys", "daemon", "fps"}
	for name in clear_tables {
		l.pushnil(L)
		l.setglobal(L, name)
	}
	// Drop event handlers registered by the previous config so reloads do
	// not stack duplicate callbacks.
	l.getglobal(L, "doggy")
	if l.type(L, -1) == l.TTABLE {
		l.newtable(L)
		l.setfield(L, -2, "_events")
	}
	pop(L, 1)
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	if l.L_loadfile(L, cpath) != .OK {
		msg := string(l.tostring(L, -1))
		pop(L, 1)
		return out, false, fmt.aprintf("%s: %s", path, msg)
	}
	if l.pcall(L, 0, 0, 0) != 0 {
		msg := string(l.tostring(L, -1))
		pop(L, 1)
		return out, false, fmt.aprintf("%s: %s", path, msg)
	}
	load_font(L, &out)
	load_window(L, &out)
	load_colors(L, &out)
	load_scrollback(L, &out)
	load_daemon(L, &out)
	load_fps(L, &out)
	load_keys(L, &out)
	l.settop(L, 0)
	return out, true, ""
}

// lua_call_ref invokes a Lua callback stored in the registry (for example a
// key binding function). Returns false with the error message on failure.
lua_call_ref :: proc(lu: ^Lua, ref: i32) -> (ok: bool, err: string) {
	if lu == nil || !lu.loaded || lu.L == nil || ref < 0 {
		return false, "invalid lua callback"
	}
	L := lu.L
	l.rawgeti(L, l.REGISTRYINDEX, l.Integer(ref))
	if l.type(L, -1) != l.TFUNCTION {
		pop(L, 1)
		return false, "callback is not a function"
	}
	if l.pcall(L, 0, 0, 0) != 0 {
		msg := strings.clone(string(l.tostring(L, -1)))
		pop(L, 1)
		return false, msg
	}
	return true, ""
}

// lua_emit runs every registered doggy.on handler for event. Errors are
// passed to diag_out when provided, otherwise logged to stderr.
lua_emit :: proc(lu: ^Lua, event: string, diag_out: ^[dynamic]string) {
	if lu == nil || !lu.loaded || lu.L == nil {
		return
	}
	L := lu.L
	l.settop(L, 0)
	if l.Type(l.getglobal(L, "doggy")) != l.TTABLE {
		pop(L, 1)
		return
	}
	if l.Type(l.getfield(L, -1, "_events")) != l.TTABLE {
		pop(L, 2)
		return
	}
	event_c := strings.clone_to_cstring(event)
	defer delete(event_c)
	if l.Type(l.getfield(L, -1, event_c)) != l.TTABLE {
		pop(L, 3)
		return
	}
	// Stack: doggy, _events, handlers list.
	l.pushnil(L)
	for l.next(L, -2) != 0 {
		// key at -2, value at -1
		if l.type(L, -1) == l.TFUNCTION {
			l.pushvalue(L, -1)
			if l.pcall(L, 0, 0, 0) != 0 {
				msg := string(l.tostring(L, -1))
				if diag_out != nil {
					append(diag_out, fmt.aprintf("lua %s handler: %s", event, msg))
				} else {
					fmt.eprintln("lua handler error:", msg)
				}
				pop(L, 1)
			}
		}
		pop(L, 1)
	}
	pop(L, 3)
}

// lua_unref releases a registry reference, used when a callback binding is
// replaced during hot reload of keys.
lua_unref :: proc(lu: ^Lua, ref: i32) {
	if lu == nil || lu.L == nil || ref < 0 {
		return
	}
	l.L_unref(lu.L, l.REGISTRYINDEX, ref)
}
