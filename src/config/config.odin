// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Typed configuration model and compiled defaults.
//
// The Lua loader in src/lua fills a fresh Config produced by default_config.
// On reload the caller builds a candidate; if loading fails the candidate is
// destroyed and the running configuration stays untouched. All strings in a
// Config are heap owned and released by config_destroy.

package config

import "core:fmt"
import "core:strings"

Font_Config :: struct {
	family:            string,
	size:              f32,
	bold_family:       string,
	italic_family:     string,
	ligatures:         bool,
	cell_width_scale:  f32,
	cell_height_scale: f32,
}

Window_Config :: struct {
	padding:       int,
	opacity:       f32,
	decorations:   bool,
	confirm_close: bool,
	dynamic_title: bool,
}

Colors_Config :: struct {
	foreground:   u32,
	background:   u32,
	cursor:       u32,
	selection_fg: u32,
	selection_bg: u32,
	palette:      [16]u32,
}

Scrollback_Config :: struct {
	lines:      int,
	multiplier: f32,
}

Daemon_Config :: struct {
	enabled:     bool,
	socket_path: string,
}

// Keybind maps a normalized combo ("ctrl+shift+c") to either a built in
// action name or a Lua callback kept alive in the Lua registry. callback_ref
// is -1 for action bindings.
Keybind :: struct {
	combo:        string,
	action:       string,
	callback_ref: i32,
}

Config :: struct {
	font:       Font_Config,
	window:     Window_Config,
	colors:     Colors_Config,
	scrollback: Scrollback_Config,
	daemon:     Daemon_Config,
	// fps caps presentation. 0 selects the display refresh rate, falling
	// back to 60 when the backend does not report one.
	fps:        f32,
	keybinds:   [dynamic]Keybind,
	errors:     [dynamic]string,
	loaded_path: string,
}

// Known action names accepted from Lua keybind values.
ACTION_COPY             :: "copy"
ACTION_PASTE            :: "paste"
ACTION_SEARCH_OPEN      :: "search_open"
ACTION_FONT_SIZE_DELTA  :: "font_size_delta"
ACTION_SPAWN_WINDOW     :: "spawn_window"
ACTION_DETACH_SESSION   :: "detach_session"
ACTION_TOGGLE_FULLSCREEN :: "toggle_fullscreen"
ACTION_TOGGLE_MAXIMIZE   :: "toggle_maximize"
ACTION_MINIMIZE          :: "minimize"

is_known_action :: proc(action: string) -> bool {
	switch action {
	case ACTION_COPY, ACTION_PASTE, ACTION_SEARCH_OPEN,
	     ACTION_FONT_SIZE_DELTA, ACTION_SPAWN_WINDOW, ACTION_DETACH_SESSION,
	     ACTION_TOGGLE_FULLSCREEN, ACTION_TOGGLE_MAXIMIZE, ACTION_MINIMIZE:
		return true
	}
	return false
}

DEFAULT_PALETTE16 :: [16]u32{
	0xFF000000, 0xFFCD0000, 0xFF00CD00, 0xFFCDCD00,
	0xFF0000EE, 0xFFCD00CD, 0xFF00CDCD, 0xFFE5E5E5,
	0xFF7F7F7F, 0xFFFF0000, 0xFF00FF00, 0xFFFFFF00,
	0xFF5C5CFF, 0xFFFF00FF, 0xFF00FFFF, 0xFFFFFFFF,
}

// default_socket_path builds /run/user/<uid>/doggy.sock.
default_socket_path :: proc(uid: u32) -> string {
	return fmt.aprintf("/run/user/%d/doggy.sock", uid)
}

// parse_color parses "#rgb", "#rrggbb", or the same forms without '#'. The
// result is ARGB with full alpha.
parse_color :: proc(s: string) -> (color: u32, ok: bool) {
	t := strings.trim_space(s)
	if len(t) > 0 && t[0] == '#' {
		t = t[1:]
	}
	hex_digit :: proc(c: u8) -> (u32, bool) {
		switch c {
		case '0' ..= '9':
			return u32(c - '0'), true
		case 'a' ..= 'f':
			return u32(c - 'a' + 10), true
		case 'A' ..= 'F':
			return u32(c - 'A' + 10), true
		}
		return 0, false
	}
	if len(t) == 3 {
		vals: [3]u32
		for i in 0 ..< 3 {
			v, good := hex_digit(t[i])
			if !good {
				return 0, false
			}
			vals[i] = v * 17
		}
		return 0xFF000000 | (vals[0] << 16) | (vals[1] << 8) | vals[2], true
	}
	if len(t) == 6 {
		vals: [3]u32
		for i in 0 ..< 3 {
			hi, ok1 := hex_digit(t[i * 2])
			lo, ok2 := hex_digit(t[i * 2 + 1])
			if !ok1 || !ok2 {
				return 0, false
			}
			vals[i] = (hi << 4) | lo
		}
		return 0xFF000000 | (vals[0] << 16) | (vals[1] << 8) | vals[2], true
	}
	return 0, false
}

// normalize_combo canonicalizes a key combo so "Shift+Ctrl+C", "ctrl+shift+c"
// and "c+shift+ctrl" all become "ctrl+shift+c". Modifier order is ctrl, alt,
// shift, super; the key is lowercased.
normalize_combo :: proc(combo: string) -> string {
	trimmed := strings.trim_space(combo)
	plus_key := trimmed == "+"
	if len(trimmed) >= 2 && trimmed[len(trimmed) - 1] == '+' && trimmed[len(trimmed) - 2] == '+' {
		plus_key = true
		trimmed = trimmed[:len(trimmed) - 1]
	}
	parts := strings.split(trimmed, "+")
	defer delete(parts)
	ctrl, alt, shift, super := false, false, false, false
	key_buf: [128]u8
	key_len := 0
	low_buf: [128]u8
	for raw in parts {
		t := strings.trim_space(raw)
		if len(t) == 0 || len(t) > len(low_buf) {
			continue
		}
		for i in 0 ..< len(t) {
			c := t[i]
			if c >= 'A' && c <= 'Z' {
				c += 32
			}
			low_buf[i] = c
		}
		p := string(low_buf[:len(t)])
		switch p {
		case "ctrl", "control", "ctl":
			ctrl = true
		case "alt", "meta", "option":
			alt = true
		case "shift":
			shift = true
		case "super", "win", "cmd":
			super = true
		case "page_up", "page-up":
			copy(key_buf[:6], "pageup")
			key_len = 6
		case "page_down", "page-down":
			copy(key_buf[:8], "pagedown")
			key_len = 8
		case "enter":
			copy(key_buf[:6], "return")
			key_len = 6
		case "plus":
			key_buf[0] = 'e'; key_buf[1] = 'q'; key_buf[2] = 'u'; key_buf[3] = 'a'
			key_buf[4] = 'l'
			key_len = 5
		case:
			copy(key_buf[:len(t)], p)
			key_len = len(t)
		}
	}
	if plus_key {
		copy(key_buf[:5], "equal")
		key_len = 5
	}
	key := string(key_buf[:key_len])
	switch key {
	case "_", "underscore":
		key = "minus"
	}
	b := strings.builder_make()
	if ctrl {
		strings.write_string(&b, "ctrl+")
	}
	if alt {
		strings.write_string(&b, "alt+")
	}
	if shift {
		strings.write_string(&b, "shift+")
	}
	if super {
		strings.write_string(&b, "super+")
	}
	strings.write_string(&b, key)
	return strings.to_string(b)
}

// default_config returns a Config filled with compiled defaults and the
// default keybind table. socket_path defaults to /run/user/<uid>/doggy.sock.
default_config :: proc() -> Config {
	c: Config
	c.font = Font_Config{
		family            = strings.clone("monospace"),
		size              = 13.0,
		bold_family       = strings.clone(""),
		italic_family     = strings.clone(""),
		ligatures         = true,
		cell_width_scale  = 1.0,
		cell_height_scale = 1.0,
	}
	c.window = Window_Config{
		padding       = 8,
		opacity       = 1.0,
		decorations   = true,
		confirm_close = false,
		dynamic_title = true,
	}
	c.colors = Colors_Config{
		foreground   = 0xFFD4D4D4,
		background   = 0xFF1E1E1E,
		cursor       = 0xFFFFFFFF,
		selection_fg = 0xFFFFFFFF,
		selection_bg = 0xFF264F78,
		palette      = DEFAULT_PALETTE16,
	}
	c.scrollback = Scrollback_Config{
		lines      = 10000,
		multiplier = 3.0,
	}
	c.daemon = Daemon_Config{
		enabled     = false,
		socket_path = default_socket_path(0),
	}
	c.fps = 0
	c.loaded_path = strings.clone("")
	c.keybinds = make([dynamic]Keybind)
	c.errors = make([dynamic]string)
	// Default key table.
	add_default_binding(&c, "ctrl+shift+c", ACTION_COPY)
	add_default_binding(&c, "ctrl+insert", ACTION_COPY)
	add_default_binding(&c, "ctrl+shift+v", ACTION_PASTE)
	add_default_binding(&c, "shift+insert", ACTION_PASTE)
	add_default_binding(&c, "ctrl+f", ACTION_SEARCH_OPEN)
	add_default_binding(&c, "ctrl+equal", ACTION_FONT_SIZE_DELTA)
	add_default_binding(&c, "ctrl+shift+equal", ACTION_FONT_SIZE_DELTA)
	add_default_binding(&c, "ctrl+minus", ACTION_FONT_SIZE_DELTA)
	add_default_binding(&c, "ctrl+0", ACTION_FONT_SIZE_DELTA)
	add_default_binding(&c, "ctrl+shift+n", ACTION_SPAWN_WINDOW)
	add_default_binding(&c, "ctrl+shift+d", ACTION_DETACH_SESSION)
	add_default_binding(&c, "f11", ACTION_TOGGLE_FULLSCREEN)
	return c
}

@(private = "file")
add_default_binding :: proc(c: ^Config, combo, action: string) {
	append(&c.keybinds, Keybind{
		combo        = strings.clone(combo),
		action       = strings.clone(action),
		callback_ref = -1,
	})
}

// config_destroy frees owned strings and dynamic arrays.
config_destroy :: proc(c: ^Config) {
	delete(c.font.family)
	delete(c.font.bold_family)
	delete(c.font.italic_family)
	delete(c.daemon.socket_path)
	delete(c.loaded_path)
	for kb in c.keybinds {
		delete(kb.combo)
		delete(kb.action)
	}
	delete(c.keybinds)
	for e in c.errors {
		delete(e)
	}
	delete(c.errors)
	c^ = {}
}

// config_clear_keybinds removes all key bindings, including defaults, so a Lua
// keys table can replace them.
config_clear_keybinds :: proc(c: ^Config) {
	for kb in c.keybinds {
		delete(kb.combo)
		delete(kb.action)
	}
	clear(&c.keybinds)
}

// config_set_keybind stores one binding, replacing any existing binding for
// the same normalized combo.
config_set_keybind :: proc(c: ^Config, combo: string, action: string, callback_ref := i32(-1)) {
	norm := normalize_combo(combo)
	for kb, i in c.keybinds {
		if kb.combo == norm {
			delete(kb.action)
			c.keybinds[i].action = strings.clone(action)
			c.keybinds[i].callback_ref = callback_ref
			delete(norm)
			return
		}
	}
	append(&c.keybinds, Keybind{
		combo        = norm,
		action       = strings.clone(action),
		callback_ref = callback_ref,
	})
}

// config_find_binding looks up a combo (already normalized or raw) and
// returns the action, Lua callback reference, and whether it was found.
config_find_binding :: proc(c: ^Config, combo: string) -> (action: string, callback_ref: i32, found: bool) {
	norm := normalize_combo(combo)
	defer delete(norm)
	for kb in c.keybinds {
		if kb.combo == norm {
			return kb.action, kb.callback_ref, true
		}
	}
	return "", -1, false
}

// config_add_error attaches a non fatal diagnostic message.
config_add_error :: proc(c: ^Config, format: string, args: ..any) {
	append(&c.errors, fmt.aprintf(format, ..args))
}
