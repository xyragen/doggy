// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Config defaults, color parsing, and key combo normalization tests.

package tests

import "core:testing"
import config "../src/config"

@(test)
test_desktop_parsers :: proc(t: ^testing.T) {
	kde := `[General]
fixed=JetBrainsMono Nerd Font,11,-1,5,400,0,0,0,0,0,0,0,0,0,0,1
other=no
`
	fam, pt, ok := config.parse_kde_fixed_font(kde)
	testing.expect(t, ok, "kde fixed font parsed")
	testing.expect_value(t, fam, "JetBrainsMono Nerd Font")
	testing.expect(t, abs(pt - 11) < 0.001, "kde point size parsed")
	_, _, ok = config.parse_kde_fixed_font("[Colors:Window]\nBackgroundNormal=#123456\n")
	testing.expect(t, !ok, "missing fixed key rejected")

	scss := "$term0: #1A1A1A;\n$term7: #CFDBCF;\n$onSecondaryContainer: #E2E2E2;\n"
	col, cok := config.scss_color(scss, "term0")
	testing.expect(t, cok, "scss color parsed")
	testing.expect_value(t, col, u32(0xFF1A1A1A))
	col, cok = config.scss_color(scss, "term7")
	testing.expect(t, cok, "scss foreground parsed")
	testing.expect_value(t, col, u32(0xFFCFDBCF))
	_, cok = config.scss_color(scss, "missing")
	testing.expect(t, !cok, "missing scss variable rejected")
}


@(test)
test_config_defaults :: proc(t: ^testing.T) {
	c := config.default_config()
	defer config.config_destroy(&c)

	testing.expect_value(t, c.font.family, "monospace")
	testing.expect_value(t, c.font.size, f32(13.0))
	testing.expect(t, c.font.ligatures, "ligatures default on")
	testing.expect_value(t, c.font.cell_width_scale, f32(1.0))
	testing.expect_value(t, c.font.cell_height_scale, f32(1.0))
	testing.expect_value(t, c.window.padding, 8)
	testing.expect_value(t, c.window.opacity, f32(1.0))
	testing.expect(t, c.window.decorations, "decorations default on")
	testing.expect(t, !c.window.confirm_close, "confirm close default off")
	testing.expect(t, c.window.dynamic_title, "dynamic title default on")
	testing.expect_value(t, c.colors.foreground, u32(0xFFD4D4D4))
	testing.expect_value(t, c.colors.background, u32(0xFF1E1E1E))
	testing.expect_value(t, c.scrollback.lines, 10000)
	testing.expect_value(t, c.scrollback.multiplier, f32(3.0))
	testing.expect_value(t, c.daemon.enabled, false)
	testing.expect(t, len(c.daemon.socket_path) > 0, "socket path default set")
	testing.expect_value(t, c.colors.palette[1], u32(0xFFCD0000))
	testing.expect_value(t, len(c.errors), 0)

	// Default key bindings resolve through normalized lookup.
	action, ref, found := config.config_find_binding(&c, "Shift+Ctrl+C")
	testing.expect(t, found, "ctrl shift c bound")
	testing.expect_value(t, action, config.ACTION_COPY)
	testing.expect_value(t, ref, i32(-1))
	action, _, found = config.config_find_binding(&c, "ctrl+alt+shift+x")
	testing.expect(t, !found, "unbound combo not found")
	_ = action
}

@(test)
test_config_color_parse :: proc(t: ^testing.T) {
	c, ok := config.parse_color("#ff8800")
	testing.expect(t, ok, "#rrggbb parses")
	testing.expect_value(t, c, u32(0xFFFF8800))
	c, ok = config.parse_color("0aF")
	testing.expect(t, ok, "#rgb parses")
	testing.expect_value(t, c, u32(0xFF00AAFF))
	_, ok = config.parse_color("#12345")
	testing.expect(t, !ok, "five digits rejected")
	_, ok = config.parse_color("#gggggg")
	testing.expect(t, !ok, "non hex rejected")
}

@(test)
test_config_combo_and_bindings :: proc(t: ^testing.T) {
	checks := [10][2]string{
		{"Shift+Ctrl+C", "ctrl+shift+c"},
		{" Meta + Page_Up ", "alt+pageup"},
		{"ctrl+shift++", "ctrl+shift+equal"},
		{"Ctrl+0", "ctrl+0"},
		{"ctrl+alt+shift+x", "ctrl+alt+shift+x"},
		{"page_up+ctrl", "ctrl+pageup"},
		{"enter+shift", "shift+return"},
		{"plus", "equal"},
		{"+", "equal"},
		{"underscore+alt", "alt+minus"},
	}
	for check in checks {
		got := config.normalize_combo(check[0])
		testing.expect_value(t, got, check[1])
		delete(got)
	}

	c := config.default_config()
	defer config.config_destroy(&c)
	config.config_set_keybind(&c, "Alt+K", "paste")
	action, ref, found := config.config_find_binding(&c, "alt+k")
	testing.expect(t, found, "alt k bound")
	testing.expect_value(t, action, "paste")
	testing.expect_value(t, ref, i32(-1))
	// Replacing an existing combo keeps one entry per combo.
	config.config_set_keybind(&c, "alt+k", "copy", 7)
	action, ref, found = config.config_find_binding(&c, "alt+k")
	testing.expect(t, found, "alt k replaced")
	testing.expect_value(t, action, "copy")
	testing.expect_value(t, ref, i32(7))
	count := 0
	for kb in c.keybinds {
		if kb.combo == "alt+k" {
			count += 1
		}
	}
	testing.expect_value(t, count, 1)
	testing.expect(t, config.is_known_action("detach_session"), "detach known")
	testing.expect(t, !config.is_known_action("explode"), "unknown action rejected")
}

@(test)
test_config_default_insert_clipboard_bindings :: proc(t: ^testing.T) {
	c := config.default_config()
	defer config.config_destroy(&c)
	combos := [4]string{"ctrl+shift+c", "ctrl+insert", "ctrl+shift+v", "shift+insert"}
	actions := [4]string{config.ACTION_COPY, config.ACTION_COPY, config.ACTION_PASTE, config.ACTION_PASTE}
	for combo, i in combos {
		action, ref, found := config.config_find_binding(&c, combo)
		testing.expect(t, found, combo)
		testing.expect_value(t, action, actions[i])
		testing.expect_value(t, ref, i32(-1))
	}
}
