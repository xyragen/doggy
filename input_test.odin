// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Key encoding tests for legacy xterm sequences and kitty keyboard protocol
// flags 1, 2, 4, 8, and 16.

package main

import "core:testing"
import vt "src/vt"
import window "src/window"

@(private = "file")
with_text :: proc(info: window.Key_Info, s: string) -> window.Key_Info {
	out := info
	for i in 0 ..< len(s) {
		out.text[i] = s[i]
	}
	out.text_len = len(s)
	return out
}

@(private = "file")
encode_with_flags :: proc(flags: u32, info: window.Key_Info) -> string {
	term: vt.Terminal
	vt.terminal_init(&term, 10, 3, 0)
	defer vt.terminal_destroy(&term)
	term.kitty_flags = flags
	return encode_key(&term, info)
}

@(test)
test_kitty_keyboard_encoding_flags :: proc(t: ^testing.T) {
	// Legacy printable key.
	s := encode_with_flags(0, with_text(window.Key_Info{
		keysym   = 'a',
		pressed  = true,
	}, "a"))
	defer delete(s)
	testing.expect_value(t, s, "a")

	// Flag 1 disambiguates ctrl chords as CSI u.
	s2 := encode_with_flags(1, with_text(window.Key_Info{
		keysym    = 'a',
		unshifted = 'a',
		mods      = window.Mods{ctrl = true},
		pressed   = true,
	}, "a"))
	defer delete(s2)
	testing.expect_value(t, s2, "\x1b[97;5u")

	// Flag 2 reports event types for presses, repeats, and releases.
	s3 := encode_with_flags(1 | 2, with_text(window.Key_Info{
		keysym     = 'a',
		unshifted  = 'a',
		mods       = window.Mods{ctrl = true},
		pressed    = true,
		event_type = 2,
	}, "a"))
	defer delete(s3)
	testing.expect_value(t, s3, "\x1b[97;5:2u")

	s4 := encode_with_flags(1 | 2, window.Key_Info{
		keysym     = 'a',
		unshifted  = 'a',
		mods       = window.Mods{ctrl = true},
		pressed    = false,
		event_type = 3,
	})
	defer delete(s4)
	testing.expect_value(t, s4, "\x1b[97;5:3u")

	// Flag 4 adds shifted and base layout keys.
	s5 := encode_with_flags(1 | 4, with_text(window.Key_Info{
		keysym    = 'A',
		unshifted = 'a',
		shifted   = 'A',
		base      = 'a',
		mods      = window.Mods{ctrl = true, shift = true},
		pressed   = true,
	}, "A"))
	defer delete(s5)
	testing.expect_value(t, s5, "\x1b[97:65;6u")

	// Base layout key only uses an empty shifted sub-field.
	s6 := encode_with_flags(1 | 4, window.Key_Info{
		keysym    = 0x0441,
		unshifted = 0x0441,
		base      = 'c',
		mods      = window.Mods{ctrl = true},
		pressed   = true,
	})
	defer delete(s6)
	testing.expect_value(t, s6, "\x1b[1089::99;5u")

	// Flags 8 and 16 encode plain text keys with associated code points.
	s7 := encode_with_flags(8 | 16, with_text(window.Key_Info{
		keysym    = 'a',
		unshifted = 'a',
		pressed   = true,
	}, "a"))
	defer delete(s7)
	testing.expect_value(t, s7, "\x1b[97;1;97u")

	s8 := encode_with_flags(4 | 8 | 16, with_text(window.Key_Info{
		keysym    = 'a',
		unshifted = 'a',
		shifted   = 'A',
		base      = 'a',
		mods      = window.Mods{shift = true},
		pressed   = true,
	}, "A"))
	defer delete(s8)
	testing.expect_value(t, s8, "\x1b[97:65;2;65u")

	// Functional keys append event types when flag 2 is active.
	s9 := encode_with_flags(2, window.Key_Info{
		keysym     = 0xFF52,
		pressed    = false,
		event_type = 3,
	})
	defer delete(s9)
	testing.expect_value(t, s9, "\x1b[1;1:3A")

	s10 := encode_with_flags(2, window.Key_Info{
		keysym     = 0xFFC8,
		mods       = window.Mods{ctrl = true},
		pressed    = true,
		event_type = 1,
	})
	defer delete(s10)
	testing.expect_value(t, s10, "\x1b[23;5:1~")

	// Enter release requires flag 8 as well as flag 2.
	s11 := encode_with_flags(2, window.Key_Info{
		keysym     = 0xFF0D,
		pressed    = false,
		event_type = 3,
	})
	defer delete(s11)
	testing.expect_value(t, s11, "")

	s12 := encode_with_flags(2 | 8, window.Key_Info{
		keysym     = 0xFF0D,
		pressed    = false,
		event_type = 3,
	})
	defer delete(s12)
	testing.expect_value(t, s12, "\x1b[13;1:3u")

	// Escape is disambiguated by flag 1 and carries event types.
	s13 := encode_with_flags(1 | 2, window.Key_Info{
		keysym     = 0xFF1B,
		pressed    = false,
		event_type = 3,
	})
	defer delete(s13)
	testing.expect_value(t, s13, "\x1b[27;1:3u")
}

@(test)
test_modifier_keys_are_not_typed_as_text :: proc(t: ^testing.T) {
	// Bare modifiers and lock keys must not leak as Unicode keysyms.
	for ks in ([5]u64{0xFFE1, 0xFFE3, 0xFFE9, 0xFFE5, 0xFF7F}) {
		s := encode_with_flags(0, window.Key_Info{keysym = ks, pressed = true})
		testing.expect_value(t, s, "")
		delete(s)
	}

	// Kitty flag 8 reports standalone modifiers as functional key events.
	s := encode_with_flags(8, window.Key_Info{
		keysym     = 0xFFE1,
		mods       = window.Mods{shift = true},
		pressed    = true,
		event_type = 1,
	})
	defer delete(s)
	testing.expect_value(t, s, "\x1b[57441;2u")

	r := encode_with_flags(8 | 2, window.Key_Info{
		keysym     = 0xFFE1,
		pressed    = false,
		event_type = 3,
	})
	defer delete(r)
	testing.expect_value(t, r, "\x1b[57441;1:3u")
}
