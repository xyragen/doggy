// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Keyboard and mouse handling: combo lookup, key encoding for xterm and
// kitty keyboard flags, mouse reporting, wheel scrolling, and selection drag.

package main

import "core:fmt"
import "core:strings"
import cfg "src/config"
import lua "src/lua"
import vt "src/vt"
import window "src/window"

// ------------------------------------------------------------ key names

write_key_token :: proc(b: ^strings.Builder, ks: u64) {
	names := [12]string{
		"f1", "f2", "f3", "f4", "f5", "f6",
		"f7", "f8", "f9", "f10", "f11", "f12",
	}
	switch ks {
	case 0xFF0D, 0xFF8D:
		strings.write_string(b, "return")
	case 0xFF08:
		strings.write_string(b, "backspace")
	case 0xFF09:
		strings.write_string(b, "tab")
	case 0xFE20:
		strings.write_string(b, "tab")
	case 0xFF1B:
		strings.write_string(b, "escape")
	case 0xFFFF:
		strings.write_string(b, "delete")
	case 0xFF50:
		strings.write_string(b, "home")
	case 0xFF57:
		strings.write_string(b, "end")
	case 0xFF55:
		strings.write_string(b, "pageup")
	case 0xFF56:
		strings.write_string(b, "pagedown")
	case 0xFF51:
		strings.write_string(b, "left")
	case 0xFF52:
		strings.write_string(b, "up")
	case 0xFF53:
		strings.write_string(b, "right")
	case 0xFF54:
		strings.write_string(b, "down")
	case 0xFF63:
		strings.write_string(b, "insert")
	case 0xFFBE ..= 0xFFC9:
		strings.write_string(b, names[int(ks - 0xFFBE)])
	case 0x20:
		strings.write_string(b, "space")
	case 0x2D:
		strings.write_string(b, "minus")
	case 0x3D, 0x2B:
		strings.write_string(b, "equal")
	case 0x2C:
		strings.write_string(b, "comma")
	case 0x2E:
		strings.write_string(b, "period")
	case 0x2F:
		strings.write_string(b, "slash")
	case 0x3B:
		strings.write_string(b, "semicolon")
	case 0x27:
		strings.write_string(b, "apostrophe")
	case 0x5B:
		strings.write_string(b, "bracketleft")
	case 0x5D:
		strings.write_string(b, "bracketright")
	case 0x5C:
		strings.write_string(b, "backslash")
	case 0x60:
		strings.write_string(b, "grave")
	case 0x41 ..= 0x5A:
		strings.write_byte(b, u8(ks + 32))
	case 0x61 ..= 0x7A, 0x30 ..= 0x39:
		strings.write_byte(b, u8(ks))
	case 0x21 ..= 0x7E:
		strings.write_byte(b, u8(ks))
	case:
		fmt.sbprintf(b, "0x%x", ks)
	}
}

combo_for_key :: proc(info: window.Key_Info) -> string {
	b := strings.builder_make()
	if info.mods.ctrl {
		strings.write_string(&b, "ctrl+")
	}
	if info.mods.alt {
		strings.write_string(&b, "alt+")
	}
	if info.mods.shift {
		strings.write_string(&b, "shift+")
	}
	if info.mods.super {
		strings.write_string(&b, "super+")
	}
	write_key_token(&b, info.keysym)
	return strings.to_string(b)
}

// ------------------------------------------------------------ key encoding

mod_param :: proc(info: window.Key_Info) -> int {
	m := 1
	if info.mods.shift {
		m += 1
	}
	if info.mods.alt {
		m += 2
	}
	if info.mods.ctrl {
		m += 4
	}
	if info.mods.super {
		m += 8
	}
	return m
}

@(private = "file")
write_functional :: proc(b: ^strings.Builder, ks: u64, mod: int, app_cursor: bool, kitty: u32, event_type: u8) -> bool {
	arrow_final: u8 = 0
	switch ks {
	case 0xFF51:
		arrow_final = 'D'
	case 0xFF52:
		arrow_final = 'A'
	case 0xFF53:
		arrow_final = 'C'
	case 0xFF54:
		arrow_final = 'B'
	case 0xFF50:
		arrow_final = 'H'
	case 0xFF57:
		arrow_final = 'F'
	}
	ev_report := kitty & 2 != 0
	if arrow_final != 0 {
		if mod > 1 || ev_report {
			if ev_report {
				fmt.sbprintf(b, "\x1b[1;%d:%d%c", mod, event_type, arrow_final)
			} else {
				fmt.sbprintf(b, "\x1b[1;%d%c", mod, arrow_final)
			}
		} else if app_cursor {
			strings.write_string(b, "\x1bO")
			strings.write_byte(b, arrow_final)
		} else {
			strings.write_string(b, "\x1b[")
			strings.write_byte(b, arrow_final)
		}
		return true
	}
	if ks >= 0xFFBE && ks <= 0xFFC1 {
		final := u8('P' + u8(ks - 0xFFBE))
		if mod > 1 || ev_report {
			if ev_report {
				fmt.sbprintf(b, "\x1b[1;%d:%d%c", mod, event_type, final)
			} else {
				fmt.sbprintf(b, "\x1b[1;%d%c", mod, final)
			}
		} else {
			strings.write_string(b, "\x1bO")
			strings.write_byte(b, final)
		}
		return true
	}
	num := 0
	switch ks {
	case 0xFF63:
		num = 2
	case 0xFFFF:
		num = 3
	case 0xFF55:
		num = 5
	case 0xFF56:
		num = 6
	case 0xFFC2:
		num = 15
	case 0xFFC3:
		num = 17
	case 0xFFC4:
		num = 18
	case 0xFFC5:
		num = 19
	case 0xFFC6:
		num = 20
	case 0xFFC7:
		num = 21
	case 0xFFC8:
		num = 23
	case 0xFFC9:
		num = 24
	}
	if num != 0 {
		if mod > 1 || ev_report {
			if ev_report {
				fmt.sbprintf(b, "\x1b[%d;%d:%d~", num, mod, event_type)
			} else {
				fmt.sbprintf(b, "\x1b[%d;%d~", num, mod)
			}
		} else {
			fmt.sbprintf(b, "\x1b[%d~", num)
		}
		return true
	}
	return false
}

// decode_first_utf8 returns the first code point of a short UTF-8 buffer.
@(private = "file")
decode_first_utf8 :: proc(text: []u8) -> u32 {
	if len(text) == 0 {
		return 0
	}
	b := text[0]
	if b < 0x80 {
		return u32(b)
	}
	if (b & 0xE0) == 0xC0 && len(text) >= 2 {
		return (u32(b & 0x1F) << 6) | u32(text[1] & 0x3F)
	}
	if (b & 0xF0) == 0xE0 && len(text) >= 3 {
		return (u32(b & 0x0F) << 12) | (u32(text[1] & 0x3F) << 6) | u32(text[2] & 0x3F)
	}
	if (b & 0xF8) == 0xF0 && len(text) >= 4 {
		return (u32(b & 0x07) << 18) | (u32(text[1] & 0x3F) << 12) | (u32(text[2] & 0x3F) << 6) | u32(text[3] & 0x3F)
	}
	return u32(b)
}

// decode_utf8_cps extracts printable Unicode code points from UTF-8 text.
@(private = "file")
decode_utf8_cps :: proc(text: []u8, out: []u32) -> int {
	n := 0
	i := 0
	for i < len(text) && n < len(out) {
		b := text[i]
		step := 1
		if (b & 0xF8) == 0xF0 {
			step = 4
		} else if (b & 0xF0) == 0xE0 {
			step = 3
		} else if (b & 0xE0) == 0xC0 {
			step = 2
		}
		if i + step > len(text) {
			break
		}
		cp := decode_first_utf8(text[i:i + step])
		i += step
		if cp >= 0x20 && cp != 0x7F && !(cp >= 0x80 && cp <= 0x9F) {
			out[n] = cp
			n += 1
		}
	}
	return n
}

@(private = "file")
write_kitty_csi_u :: proc(
	b: ^strings.Builder,
	key_cp: u32,
	mod: int,
	event_type: u8,
	kitty: u32,
	shifted: u32,
	base: u32,
	text_cps: []u32,
) {
	fmt.sbprintf(b, "\x1b[%d", key_cp)
	if kitty & 4 != 0 && (shifted != 0 || base != 0) {
		if shifted != 0 {
			fmt.sbprintf(b, ":%d", shifted)
			if base != 0 {
				fmt.sbprintf(b, ":%d", base)
			}
		} else {
			fmt.sbprintf(b, "::%d", base)
		}
	}
	include_event := kitty & 2 != 0
	include_text := kitty & 16 != 0 && event_type != 3 && len(text_cps) > 0
	if mod > 1 || include_event || include_text {
		fmt.sbprintf(b, ";%d", mod)
		if include_event {
			fmt.sbprintf(b, ":%d", event_type)
		}
		if include_text {
			strings.write_byte(b, ';')
			for cp, i in text_cps {
				if i > 0 {
					strings.write_byte(b, ':')
				}
				fmt.sbprintf(b, "%d", cp)
			}
		}
	}
	strings.write_byte(b, 'u')
}

// is_modifier_key reports keysyms that only change keyboard state and must not
// be typed as Unicode text.
@(private = "file")
is_modifier_key :: proc(ks: u64) -> bool {
	switch ks {
	case 0xFFE1 ..= 0xFFEE, 0xFF14, 0xFF7F, 0xFE03, 0xFE11, 0xFF7E:
		return true
	}
	return false
}

// kitty_modifier_key maps modifier and lock keysyms to kitty functional key
// codes for flag 8.
@(private = "file")
kitty_modifier_key :: proc(ks: u64) -> u32 {
	switch ks {
	case 0xFFE1:
		return 57441 // left shift
	case 0xFFE2:
		return 57447 // right shift
	case 0xFFE3:
		return 57442 // left control
	case 0xFFE4:
		return 57448 // right control
	case 0xFFE5:
		return 57358 // caps lock
	case 0xFFE7:
		return 57446 // left meta
	case 0xFFE8:
		return 57452 // right meta
	case 0xFFE9:
		return 57443 // left alt
	case 0xFFEA:
		return 57449 // right alt
	case 0xFFEB:
		return 57444 // left super
	case 0xFFEC:
		return 57450 // right super
	case 0xFFED:
		return 57445 // left hyper
	case 0xFFEE:
		return 57451 // right hyper
	case 0xFF14:
		return 57359 // scroll lock
	case 0xFF7F:
		return 57360 // num lock
	case 0xFE03:
		return 57453 // iso level3 shift
	case 0xFE11:
		return 57454 // iso level5 shift
	}
	return 0
}

// encode_key turns a key event into the byte sequence expected by the child,
// honoring cursor key mode, xterm modifiers, and kitty keyboard flags 1, 2,
// 4, 8, and 16. Release events encode only when flag 2 is active.
encode_key :: proc(t: ^vt.Terminal, info: window.Key_Info) -> string {
	b := strings.builder_make()
	ks := info.keysym
	mod := mod_param(info)
	kitty := t.kitty_flags
	ev := info.event_type
	if ev == 0 {
		ev = 1 if info.pressed else 3
	}
	release := ev == 3 || !info.pressed
	all_keys := kitty & 8 != 0

	if is_modifier_key(ks) {
		if all_keys && (!release || kitty & 2 != 0) {
			if code := kitty_modifier_key(ks); code != 0 {
				write_kitty_csi_u(&b, code, mod, ev, kitty, 0, 0, nil)
			}
		}
		return strings.to_string(b)
	}

	if write_functional(&b, ks, mod, t.cursor_keys_app, kitty, ev) {
		if release && kitty & 2 == 0 {
			strings.builder_reset(&b)
		}
		return strings.to_string(b)
	}

	switch ks {
	case 0xFF0D, 0xFF8D:
		if release && !all_keys {
			return strings.to_string(b)
		}
		if all_keys || (kitty & 1 != 0 && mod > 1) {
			write_kitty_csi_u(&b, 13, mod, ev, kitty, 0, 0, nil)
		} else {
			if info.mods.alt {
				strings.write_byte(&b, 0x1B)
			}
			strings.write_byte(&b, '\r')
		}
		return strings.to_string(b)
	case 0xFF08:
		if release && !all_keys {
			return strings.to_string(b)
		}
		if all_keys || (kitty & 1 != 0 && mod > 1) {
			write_kitty_csi_u(&b, 127, mod, ev, kitty, 0, 0, nil)
		} else {
			if info.mods.alt {
				strings.write_byte(&b, 0x1B)
			}
			if info.mods.ctrl {
				strings.write_byte(&b, 0x08)
			} else {
				strings.write_byte(&b, 0x7F)
			}
		}
		return strings.to_string(b)
	case 0xFF09:
		if release && !all_keys {
			return strings.to_string(b)
		}
		if all_keys {
			write_kitty_csi_u(&b, 9, mod, ev, kitty, 0, 0, nil)
		} else if info.mods.shift && !info.mods.ctrl && !info.mods.alt && !info.mods.super {
			strings.write_string(&b, "\x1b[Z")
		} else if kitty & 1 != 0 && mod > 1 {
			write_kitty_csi_u(&b, 9, mod, ev, kitty, 0, 0, nil)
		} else {
			if info.mods.alt {
				strings.write_byte(&b, 0x1B)
			}
			strings.write_byte(&b, '\t')
		}
		return strings.to_string(b)
	case 0xFE20:
		if all_keys {
			write_kitty_csi_u(&b, 9, mod, ev, kitty, 0, 0, nil)
		} else if !release {
			strings.write_string(&b, "\x1b[Z")
		}
		return strings.to_string(b)
	case 0xFF1B:
		if all_keys || kitty & 1 != 0 {
			write_kitty_csi_u(&b, 27, mod, ev, kitty, 0, 0, nil)
		} else if !release {
			if info.mods.alt {
				strings.write_byte(&b, 0x1B)
			}
			strings.write_byte(&b, 0x1B)
		}
		return strings.to_string(b)
	}

	// Printable and control character path. Control bytes from XLookupString
	// are mapped back to their keysym so ctrl chords keep their letter.
	text_arr := info.text
	text := text_arr[:info.text_len]
	cp: u32 = 0
	if len(text) > 0 && text[0] >= 0x20 {
		cp = decode_first_utf8(text)
	} else if ks >= 0x01000000 && ks <= 0x0110FFFF {
		cp = u32(ks - 0x01000000)
	} else if ks >= 0x20 && ks < 0x110000 {
		cp = u32(ks)
	}
	if cp == 0 {
		return strings.to_string(b)
	}

	modified := info.mods.ctrl || info.mods.alt || info.mods.super
	want_kitty := all_keys || ((kitty & 1 != 0) && modified)
	if release && !want_kitty {
		return strings.to_string(b)
	}
	if want_kitty {
		key_cp := info.unshifted
		if key_cp == 0 {
			key_cp = cp
		}
		shifted: u32 = 0
		if info.mods.shift && info.shifted != 0 && info.shifted != key_cp {
			shifted = info.shifted
		}
		base: u32 = 0
		if info.base != 0 && info.base != key_cp {
			base = info.base
		}
		text_cps: [8]u32
		text_n := 0
		if kitty & 16 != 0 && ev != 3 && !modified {
			text_n = decode_utf8_cps(text, text_cps[:])
		}
		write_kitty_csi_u(&b, key_cp, mod, ev, kitty, shifted, base, text_cps[:text_n])
		return strings.to_string(b)
	}

	if info.mods.ctrl {
		ctrl: u8 = 0
		switch cp {
		case 'a' ..= 'z':
			ctrl = u8(cp - 'a' + 1)
		case 'A' ..= 'Z':
			ctrl = u8(cp - 'A' + 1)
		case '@', ' ':
			ctrl = 0
		case '[':
			ctrl = 0x1B
		case '\\':
			ctrl = 0x1C
		case ']':
			ctrl = 0x1D
		case '^':
			ctrl = 0x1E
		case '_':
			ctrl = 0x1F
		case '?':
			ctrl = 0x7F
		case:
			ctrl = 0
		}
		if ctrl != 0 || cp == ' ' || cp == '@' {
			if info.mods.alt {
				strings.write_byte(&b, 0x1B)
			}
			strings.write_byte(&b, ctrl)
			return strings.to_string(b)
		}
	}

	if info.mods.alt {
		strings.write_byte(&b, 0x1B)
	}
	if len(text) > 0 {
		strings.write_bytes(&b, text)
	} else {
		write_utf8_builder(&b, cp)
	}
	return strings.to_string(b)
}

write_utf8_builder :: proc(b: ^strings.Builder, cp: u32) {
	if cp < 0x80 {
		strings.write_byte(b, u8(cp))
	} else if cp < 0x800 {
		strings.write_byte(b, u8(0xC0 | (cp >> 6)))
		strings.write_byte(b, u8(0x80 | (cp & 0x3F)))
	} else if cp < 0x10000 {
		strings.write_byte(b, u8(0xE0 | (cp >> 12)))
		strings.write_byte(b, u8(0x80 | ((cp >> 6) & 0x3F)))
		strings.write_byte(b, u8(0x80 | (cp & 0x3F)))
	} else {
		strings.write_byte(b, u8(0xF0 | (cp >> 18)))
		strings.write_byte(b, u8(0x80 | ((cp >> 12) & 0x3F)))
		strings.write_byte(b, u8(0x80 | ((cp >> 6) & 0x3F)))
		strings.write_byte(b, u8(0x80 | (cp & 0x3F)))
	}
}

// ------------------------------------------------------------ key events

handle_key :: proc(a: ^App, ev: ^window.Event) {
	info := ev.key
	if info.event_type == 0 {
		info.event_type = 1 if info.pressed else 3
	}
	if !info.pressed {
		if a.term.kitty_flags & 2 != 0 && !a.confirm_pending && !a.search_open && (a.pty_open || a.daemon_active) {
			encoded := encode_key(&a.term, info)
			defer delete(encoded)
			if len(encoded) > 0 {
				send_input(a, transmute([]u8)encoded)
			}
		}
		return
	}

	if a.confirm_pending {
		if info.keysym == 'y' || info.keysym == 'Y' {
			a.running = false
		} else {
			a.confirm_pending = false
		}
		return
	}

	if a.search_open {
		switch info.keysym {
		case 0xFF1B:
			close_search(a)
			return
		case 0xFF0D, 0xFF8D:
			search_next(a, 1)
			return
		case 0xFF08:
			if a.search_len > 0 {
				a.search_len -= 1
				run_search(a)
			}
			return
		case 0xFF52:
			search_next(a, -1)
			return
		case 0xFF54:
			search_next(a, 1)
			return
		}
		if info.mods.ctrl || info.mods.alt || info.mods.super {
			// Fall through to key binding lookup so ctrl+f can toggle closed.
		} else if info.text_len > 0 {
			added := false
			for i in 0 ..< info.text_len {
				b := info.text[i]
				if b >= 0x20 && b < 0x7F && a.search_len < len(a.search_query) {
					a.search_query[a.search_len] = b
					a.search_len += 1
					added = true
				}
			}
			if added {
				run_search(a)
			}
			return
		} else {
			return
		}
	}

	combo := combo_for_key(info)
	defer delete(combo)
	if action, ref, found := cfg.config_find_binding(&a.cfg, combo); found {
		if ref >= 0 {
			ok, err := lua.lua_call_ref(&a.lu, ref)
			if !ok {
				push_diag_fmt(a, "key %s: %s", combo, err)
				delete(err)
			}
		} else {
			perform_action(a, action, info)
		}
		return
	}

	if info.keysym == 0xFF55 && info.mods.shift {
		scroll_view(a, max(1, a.rows / 2))
		return
	}
	if info.keysym == 0xFF56 && info.mods.shift {
		scroll_view(a, -max(1, a.rows / 2))
		return
	}
	if a.search_open {
		return
	}

	if !a.pty_open && !a.daemon_active {
		return
	}
	encoded := encode_key(&a.term, info)
	defer delete(encoded)
	if len(encoded) > 0 {
		if a.view_offset != 0 {
			a.view_offset = 0
		}
		send_input(a, transmute([]u8)encoded)
	}
}

// handle_ime_commit delivers committed input method text to the child or to
// the open search overlay, like typed key text.
handle_ime_commit :: proc(a: ^App, ev: ^window.Event) {
	n := min(ev.text_len, len(ev.text))
	if n == 0 || a.confirm_pending {
		return
	}
	if a.search_open {
		added := false
		for i in 0 ..< n {
			b := ev.text[i]
			if b >= 0x20 && b < 0x7F && a.search_len < len(a.search_query) {
				a.search_query[a.search_len] = b
				a.search_len += 1
				added = true
			}
		}
		if added {
			run_search(a)
		}
		return
	}
	a.preedit_active = false
	a.preedit_len = 0
	if !a.pty_open && !a.daemon_active {
		return
	}
	if a.view_offset != 0 {
		a.view_offset = 0
	}
	send_input(a, ev.text[:n])
}

// handle_ime_preedit shows the in progress composition text at the cursor.
handle_ime_preedit :: proc(a: ^App, ev: ^window.Event) {
	n := min(ev.text_len, len(a.preedit))
	a.preedit_len = n
	for i in 0 ..< n {
		a.preedit[i] = ev.text[i]
	}
	a.preedit_active = a.preedit_len > 0
	a.dirty = true
}

// send_input routes bytes either to the local PTY or to the attached daemon
// session.
send_input :: proc(a: ^App, data: []u8) {
	if a.daemon_active {
		daemon_send_input(a, data)
	} else {
		app_pty_write(a, data)
	}
}

// ------------------------------------------------------------ mouse

grid_top :: proc(a: ^App) -> int {
	g := vt.terminal_grid(&a.term)
	return g.sb_count - a.view_offset
}

cell_from_mouse :: proc(a: ^App, mx, my: i32) -> (col, row, line: int) {
	col = clamp(int((f32(mx) - a.origin_x) / a.cell_w), 0, a.cols - 1)
	row = clamp(int((f32(my) - a.origin_y) / a.cell_h), 0, a.rows - 1)
	line = grid_top(a) + row
	return
}

@(private = "file")
mouse_cell_coords :: proc(a: ^App, mx, my: i32) -> (cx, cy: int) {
	if a.term.mouse_pixels {
		cx = max(int(f32(mx) - a.origin_x) + 1, 1)
		cy = max(int(f32(my) - a.origin_y) + 1, 1)
		return cx, cy
	}
	col, row, _ := cell_from_mouse(a, mx, my)
	return col + 1, row + 1
}

@(private = "file")
button_code :: proc(button: i32) -> int {
	switch button {
	case 1:
		return 0
	case 2:
		return 1
	case 3:
		return 2
	}
	return 0
}

@(private = "file")
mod_bits :: proc(mods: window.Mods) -> int {
	m := 0
	if mods.shift {
		m |= 4
	}
	if mods.alt {
		m |= 8
	}
	if mods.ctrl {
		m |= 16
	}
	return m
}

// send_mouse_report writes one mouse sequence in the negotiated protocol.
@(private = "file")
send_mouse_report :: proc(a: ^App, cb: int, press: bool, cx, cy: int) {
	t := &a.term
	if t.mouse_sgr {
		final := 'M' if press else 'm'
		seq := fmt.aprintf("\x1b[<%d;%d;%d%c", cb, cx, cy, final)
		defer delete(seq)
		send_input(a, transmute([]u8)seq)
		return
	}
	// Legacy and urxvt protocols encode release as button + 3.
	code := cb if press else cb + 3
	if t.mouse_urxvt {
		seq := fmt.aprintf("\x1b[%d;%d;%dM", code + 32, cx, cy)
		defer delete(seq)
		send_input(a, transmute([]u8)seq)
		return
	}
	// Legacy X10 encoding: ESC [ M followed by three bytes offset by 32.
	raw: [6]u8
	raw[0] = 0x1B
	raw[1] = '['
	raw[2] = 'M'
	raw[3] = u8(clamp(code + 32, 0, 255))
	raw[4] = u8(clamp(cx + 32, 0, 255))
	raw[5] = u8(clamp(cy + 32, 0, 255))
	send_input(a, raw[:])
}

@(private = "file")
mouse_report_active :: proc(a: ^App, mods: window.Mods) -> bool {
	return a.term.mouse_mode != .Off && !mods.shift && a.view_offset == 0
}

handle_mouse_down :: proc(a: ^App, ev: ^window.Event) {
	a.mouse_x = ev.x
	a.mouse_y = ev.y
	if mouse_report_active(a, ev.mods) {
		cb := button_code(ev.button) + mod_bits(ev.mods)
		cx, cy := mouse_cell_coords(a, ev.x, ev.y)
		send_mouse_report(a, cb, true, cx, cy)
		a.report_button = ev.button
		return
	}
	if ev.button == 1 {
		col, _, line := cell_from_mouse(a, ev.x, ev.y)
		if ev.mods.ctrl {
			if url := url_at(a, line, col); len(url) > 0 {
				open_url(url)
				delete(url)
				return
			}
		}
		now_ms := now_seconds() * 1000.0
		if now_ms - a.last_click_ms <= 400.0 && line == a.last_click_line && col == a.last_click_col {
			a.click_count = (a.click_count % 3) + 1
		} else {
			a.click_count = 1
		}
		a.last_click_ms = now_ms
		a.last_click_line = line
		a.last_click_col = col
		if a.click_count == 2 {
			select_word_at(a, line, col)
			a.sel_selecting = true
			return
		}
		if a.click_count == 3 {
			select_line_at(a, line)
			a.sel_selecting = true
			return
		}
		a.sel_anchor_line = line
		a.sel_anchor_col = col
		a.sel_end_line = line
		a.sel_end_col = col
		a.sel_selecting = true
		a.sel_active = false
	} else if ev.button == 2 {
		a.clipboard_primary = true
		window.window_request_clipboard(a.win, true)
	}
}

handle_mouse_motion :: proc(a: ^App, ev: ^window.Event) {
	a.mouse_x = ev.x
	a.mouse_y = ev.y
	mods := ev.mods
	if a.term.mouse_mode != .Off && !mods.shift && a.view_offset == 0 {
		if a.report_button != 0 && (a.term.mouse_mode == .Button || a.term.mouse_mode == .Any) {
			cb := button_code(a.report_button) + 32 + mod_bits(mods)
			cx, cy := mouse_cell_coords(a, ev.x, ev.y)
			send_mouse_report(a, cb, true, cx, cy)
			return
		}
		if a.term.mouse_mode == .Any && a.report_button == 0 {
			cx, cy := mouse_cell_coords(a, ev.x, ev.y)
			send_mouse_report(a, 35 + mod_bits(mods), true, cx, cy)
			return
		}
	}
	if a.sel_selecting {
		g := vt.terminal_grid(&a.term)
		if !a.term.using_alt {
			if f32(ev.y) < a.origin_y && a.view_offset < g.sb_count {
				scroll_view(a, 1)
			} else if f32(ev.y) >= a.origin_y + f32(a.rows) * a.cell_h && a.view_offset > 0 {
				scroll_view(a, -1)
			}
		}
		col, _, line := cell_from_mouse(a, ev.x, ev.y)
		end_col := col + 1
		if line != a.sel_end_line || end_col != a.sel_end_col {
			a.sel_end_line = line
			a.sel_end_col = end_col
			a.sel_active = true
			order_selection(a)
		}
	}
}

handle_mouse_up :: proc(a: ^App, ev: ^window.Event) {
	a.mouse_x = ev.x
	a.mouse_y = ev.y
	if a.term.mouse_mode != .X10 && a.report_button == ev.button && mouse_report_active(a, ev.mods) {
		cb := button_code(ev.button) + mod_bits(ev.mods)
		cx, cy := mouse_cell_coords(a, ev.x, ev.y)
		send_mouse_report(a, cb, false, cx, cy)
		a.report_button = 0
		return
	}
	a.report_button = 0
	if ev.button == 1 && a.sel_selecting {
		a.sel_selecting = false
		order_selection(a)
		if a.sel_active {
			txt := selection_text(a)
			if len(txt) > 0 {
				window.window_set_clipboard(a.win, transmute([]u8)txt, true)
			}
			delete(txt)
		}
	}
}

handle_wheel :: proc(a: ^App, ev: ^window.Event) {
	a.mouse_x = ev.x
	a.mouse_y = ev.y
	if mouse_report_active(a, ev.mods) {
		cb := 64 if ev.button == 4 else 65
		cb += mod_bits(ev.mods)
		cx, cy := mouse_cell_coords(a, ev.x, ev.y)
		send_mouse_report(a, cb, true, cx, cy)
		return
	}
	if a.term.using_alt && a.term.alt_scroll {
		seq := "\x1b[A"
		if a.term.cursor_keys_app {
			seq = "\x1bOA"
		}
		if ev.button != 4 {
			seq = "\x1b[B"
			if a.term.cursor_keys_app {
				seq = "\x1bOB"
			}
		}
		send_input(a, transmute([]u8)seq)
		return
	}
	step := max(int(3.0 * a.cfg.scrollback.multiplier), 1)
	if ev.button == 4 {
		scroll_view(a, step)
	} else {
		scroll_view(a, -step)
	}
}

// scroll_view moves the scrollback viewport by delta lines, clamped to the
// available history on the primary grid.
scroll_view :: proc(a: ^App, delta: int) {
	g := vt.terminal_grid(&a.term)
	if a.term.using_alt || g.sb_count == 0 {
		a.view_offset = 0
		return
	}
	a.view_offset = clamp(a.view_offset + delta, 0, g.sb_count)
}

// handle_clipboard pastes clipboard data received from the X selection.
handle_clipboard :: proc(a: ^App) {
	data, ok := window.window_take_clipboard(a.win)
	if !ok || len(data) == 0 {
		a.clipboard_primary = false
		return
	}
	primary := a.clipboard_primary
	a.clipboard_primary = false
	if a.view_offset != 0 {
		a.view_offset = 0
	}
	b := strings.builder_make()
	if a.term.bracketed_paste {
		strings.write_string(&b, "\x1b[200~")
	}
	strings.write_bytes(&b, data)
	if a.term.bracketed_paste {
		strings.write_string(&b, "\x1b[201~")
	}
	out := strings.to_string(b)
	send_input(a, transmute([]u8)out)
	_ = primary
	delete(out)
}
