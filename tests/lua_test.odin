// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Embedded Lua config loader, diagnostics, and callback tests.

package tests

import "core:os"
import "core:strings"
import "core:testing"
import cfg "../src/config"
import lua "../src/lua"

@(private = "file")
test_lua_write_buf: [dynamic]u8
@(private = "file")
test_lua_log_buf: [dynamic]u8

@(private = "file")
test_lua_write_cb :: proc(user: rawptr, data: []u8) {
	for b in data {
		append(&test_lua_write_buf, b)
	}
}

@(private = "file")
test_lua_log_cb :: proc(user: rawptr, msg: string) {
	for b in transmute([]u8)msg {
		append(&test_lua_log_buf, b)
	}
	append(&test_lua_log_buf, '\n')
}

@(private = "file")
test_lua_log_contains :: proc(needle: string) -> bool {
	return strings.contains(string(test_lua_log_buf[:]), needle)
}

@(private = "file")
test_lua_event_log_buf: [dynamic]u8

@(private = "file")
test_lua_event_write_cb :: proc(user: rawptr, data: []u8) {
	_ = user
	_ = data
}

@(private = "file")
test_lua_event_log_cb :: proc(user: rawptr, msg: string) {
	_ = user
	for b in transmute([]u8)msg {
		append(&test_lua_event_log_buf, b)
	}
	append(&test_lua_event_log_buf, '\n')
}

@(test)
test_lua_config_loading :: proc(t: ^testing.T) {
	path := "/tmp/doggy_lua_test_config.lua"
	script := `
font = {
    family = "DejaVu Sans Mono",
    size = 16,
    bold_family = "DejaVu Sans Mono Bold",
    italic_family = "DejaVu Sans Mono Oblique",
    ligatures = false,
    cell_width_scale = 1.1,
    cell_height_scale = 1.2,
}
window = { padding = 12, opacity = 0.85, decorations = false, confirm_close = true, dynamic_title = false }
colors = {
    foreground = "#eeeeee",
    background = "#101010",
    cursor = "#ff0000",
    selection_fg = "#ffffff",
    selection_bg = "#264f78",
    palette = { [0] = "#010101", [1] = "#aa0000" },
}
scrollback = { lines = 5000, multiplier = 2.5 }
daemon = { enabled = true, socket_path = "/tmp/doggy_test.sock" }
fps = 144
keys = {
    ["ctrl+shift+c"] = "copy",
    ["ctrl+alt+k"] = function()
        CALLED = true
        doggy.log("kb fired")
    end,
}
doggy.write("booting\n")
doggy.on("startup", function() doggy.log("startup event") end)
`
	err := os.write_entire_file(path, transmute([]u8)script)
	testing.expect(t, err == nil, "write temp lua config")

	clear(&test_lua_write_buf)
	clear(&test_lua_log_buf)
	defer {
		delete(test_lua_write_buf)
		test_lua_write_buf = nil
		delete(test_lua_log_buf)
		test_lua_log_buf = nil
	}
	lu: lua.Lua
	ok, oerr := lua.lua_open(&lu, nil, test_lua_write_cb, test_lua_log_cb)
	testing.expect(t, ok, oerr)

	out, load_ok, lerr := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	defer cfg.config_destroy(&out)
	testing.expect(t, load_ok, lerr)
	testing.expect_value(t, string(test_lua_write_buf[:]), "booting\n")
	testing.expect_value(t, len(out.errors), 0)
	testing.expect_value(t, out.font.family, "DejaVu Sans Mono")
	testing.expect_value(t, out.font.size, f32(16))
	testing.expect_value(t, out.font.bold_family, "DejaVu Sans Mono Bold")
	testing.expect_value(t, out.font.italic_family, "DejaVu Sans Mono Oblique")
	testing.expect(t, !out.font.ligatures, "ligatures off")
	testing.expect_value(t, out.font.cell_width_scale, f32(1.1))
	testing.expect_value(t, out.font.cell_height_scale, f32(1.2))
	testing.expect_value(t, out.window.padding, 12)
	testing.expect(t, !out.window.decorations, "decorations off")
	testing.expect(t, out.window.confirm_close, "confirm close on")
	testing.expect(t, !out.window.dynamic_title, "dynamic title off")
	testing.expect(t, abs(out.window.opacity - 0.85) < 0.001, "opacity parsed")
	testing.expect_value(t, out.colors.foreground, u32(0xFFEEEEEE))
	testing.expect_value(t, out.colors.background, u32(0xFF101010))
	testing.expect_value(t, out.colors.cursor, u32(0xFFFF0000))
	testing.expect_value(t, out.colors.palette[0], u32(0xFF010101))
	testing.expect_value(t, out.colors.palette[1], u32(0xFFAA0000))
	testing.expect_value(t, out.colors.palette[2], u32(0xFF00CD00))
	testing.expect_value(t, out.scrollback.lines, 5000)
	testing.expect(t, abs(out.scrollback.multiplier - 2.5) < 0.001, "multiplier parsed")
	testing.expect(t, out.daemon.enabled, "daemon enabled")
	testing.expect_value(t, out.daemon.socket_path, "/tmp/doggy_test.sock")
	testing.expect_value(t, out.fps, f32(144))

	action, ref, found := cfg.config_find_binding(&out, "ctrl+shift+c")
	testing.expect(t, found, "copy binding present")
	testing.expect_value(t, action, cfg.ACTION_COPY)
	testing.expect_value(t, ref, i32(-1))
	action, ref, found = cfg.config_find_binding(&out, "Ctrl+Alt+K")
	testing.expect(t, found, "callback binding present")
	testing.expect_value(t, action, "")
	testing.expect(t, ref >= 0, "callback has registry ref")

	testing.expect(t, len(test_lua_log_buf) == 0, "no log output before callback")
	cok, cerr := lua.lua_call_ref(&lu, ref)
	testing.expect(t, cok, cerr)
	testing.expect(t, test_lua_log_contains("kb fired"), "key callback log")
	clear(&test_lua_log_buf)
	lua.lua_emit(&lu, "startup", nil)
	testing.expect(t, test_lua_log_contains("startup event"), "startup event handler ran")
	lua.lua_close(&lu)
	_ = os.remove(path)
}

@(test)
test_lua_syntax_error_falls_back :: proc(t: ^testing.T) {
	path := "/tmp/doggy_lua_bad_syntax.lua"
	broken := "font = { size = 20,\n"
	err := os.write_entire_file(path, transmute([]u8)broken)
	testing.expect(t, err == nil, "write broken lua file")

	lu: lua.Lua
	ok, _ := lua.lua_open(&lu, nil, test_lua_write_cb, test_lua_log_cb)
	testing.expect(t, ok, "lua open")
	out, load_ok, lerr := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	defer cfg.config_destroy(&out)
	testing.expect(t, !load_ok, "broken syntax reports failure")
	testing.expect(t, len(lerr) > 0, "error text present")
	delete(lerr)
	testing.expect_value(t, out.font.family, "monospace")
	testing.expect_value(t, out.font.size, f32(13.0))
	testing.expect_value(t, out.scrollback.lines, 10000)
	testing.expect_value(t, out.window.padding, 8)
	lua.lua_close(&lu)
	_ = os.remove(path)
}

@(test)
test_lua_invalid_fields_diagnostics :: proc(t: ^testing.T) {
	path := "/tmp/doggy_lua_bad_fields.lua"
	script := `
font = { family = "Mono", size = "huge", cell_width_scale = -1 }
window = { padding = 1000, opacity = 4.0, decorations = "yes" }
colors = { background = "#zzzzzz", palette = { [0] = "#010101", [1] = 123 } }
scrollback = { lines = -5 }
daemon = { enabled = true, socket_path = "../escape.sock" }
fps = "fast"
keys = { ["ctrl+k"] = "not_an_action", ["ctrl+j"] = 42, ["ctrl+l"] = "paste" }
`
	err := os.write_entire_file(path, transmute([]u8)script)
	testing.expect(t, err == nil, "write invalid field config")

	lu: lua.Lua
	ok, _ := lua.lua_open(&lu, nil, test_lua_write_cb, test_lua_log_cb)
	testing.expect(t, ok, "lua open")
	out, load_ok, lerr := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	defer cfg.config_destroy(&out)
	testing.expect(t, load_ok, lerr)
	// bad font.size, cell_width_scale, padding, opacity, decorations, color,
	// palette[1], scrollback.lines, socket_path, unknown action, bad key value.
	testing.expect(t, len(out.errors) >= 10, "diagnostics recorded for bad fields")
	testing.expect_value(t, out.font.size, f32(13.0))
	testing.expect_value(t, out.font.family, "Mono")
	testing.expect_value(t, out.font.cell_width_scale, f32(1.0))
	testing.expect_value(t, out.window.padding, 64)
	testing.expect_value(t, out.window.opacity, f32(1.0))
	testing.expect(t, out.window.decorations, "decorations keeps default")
	testing.expect_value(t, out.colors.background, u32(0xFF1E1E1E))
	testing.expect_value(t, out.colors.palette[0], u32(0xFF010101))
	testing.expect_value(t, out.colors.palette[1], u32(0xFFCD0000))
	testing.expect_value(t, out.scrollback.lines, 0)
	testing.expect_value(t, out.fps, f32(0))
	testing.expect(t, out.daemon.enabled, "daemon enabled kept")
	testing.expect_value(t, out.daemon.socket_path, "/tmp/default_socket.sock")
	action, _, found := cfg.config_find_binding(&out, "ctrl+l")
	testing.expect(t, found, "valid binding kept")
	testing.expect_value(t, action, "paste")
	_, _, found = cfg.config_find_binding(&out, "ctrl+k")
	testing.expect(t, !found, "unknown action dropped")
	lua.lua_close(&lu)
	_ = os.remove(path)
}

@(test)
test_lua_reload_clears_removed_sections :: proc(t: ^testing.T) {
	path := "/tmp/doggy_lua_reload_clear.lua"
	first := "font = { size = 20 }\ncolors = { background = \"#010203\" }\nwindow = { padding = 20 }\n"
	testing.expect(t, os.write_entire_file(path, transmute([]u8)first) == nil, "write first config")
	lu: lua.Lua
	ok, _ := lua.lua_open(&lu, nil, test_lua_write_cb, test_lua_log_cb)
	testing.expect(t, ok, "lua open")
	out1, ok1, err1 := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	testing.expect(t, ok1, err1)
	testing.expect_value(t, out1.font.size, f32(20))
	testing.expect_value(t, out1.colors.background, u32(0xFF010203))
	testing.expect_value(t, out1.window.padding, 20)
	cfg.config_destroy(&out1)

	second := "font = { size = 24 }\n"
	testing.expect(t, os.write_entire_file(path, transmute([]u8)second) == nil, "write second config")
	out2, ok2, err2 := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	defer cfg.config_destroy(&out2)
	testing.expect(t, ok2, err2)
	testing.expect_value(t, out2.font.size, f32(24))
	testing.expect_value(t, out2.colors.background, u32(0xFF1E1E1E))
	testing.expect_value(t, out2.window.padding, 8)
	lua.lua_close(&lu)
	_ = os.remove(path)
}

@(test)
test_lua_reload_resets_event_handlers :: proc(t: ^testing.T) {
	path := "/tmp/doggy_lua_reload_events.lua"
	first := "doggy.on(\"startup\", function() doggy.log(\"startup fired\") end)\n"
	testing.expect(t, os.write_entire_file(path, transmute([]u8)first) == nil, "write first event config")
	clear(&test_lua_event_log_buf)
	defer {
		delete(test_lua_event_log_buf)
		test_lua_event_log_buf = nil
	}
	lu: lua.Lua
	ok, _ := lua.lua_open(&lu, nil, test_lua_event_write_cb, test_lua_event_log_cb)
	testing.expect(t, ok, "lua open")
	out1, ok1, err1 := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	testing.expect(t, ok1, err1)
	lua.lua_emit(&lu, "startup", nil)
	testing.expect(t, strings.contains(string(test_lua_event_log_buf[:]), "startup fired"), "startup handler ran")
	cfg.config_destroy(&out1)

	clear(&test_lua_event_log_buf)
	second := "font = { size = 14 }\n"
	testing.expect(t, os.write_entire_file(path, transmute([]u8)second) == nil, "write second event config")
	out2, ok2, err2 := lua.lua_load_config(&lu, path, "/tmp/default_socket.sock")
	defer cfg.config_destroy(&out2)
	testing.expect(t, ok2, err2)
	lua.lua_emit(&lu, "startup", nil)
	testing.expect_value(t, len(test_lua_event_log_buf), 0)
	lua.lua_close(&lu)
	_ = os.remove(path)
}
