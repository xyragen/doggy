// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Desktop integration defaults.
//
// Before a Lua config is evaluated, doggy fills otherwise unset values from
// the desktop: the fixed-width font in KDE's kdeglobals ([General] fixed) and
// the terminal palette that Quickshell generates from the Material You
// wallpaper theme (material_colors.scss). Explicit Lua values win over these
// defaults. Missing or malformed files leave the compiled defaults untouched.

package config

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import sys "../sys"

// parse_kde_fixed_font extracts the family and point size from the [General]
// fixed= key of a kdeglobals file. The value has the form
// "Family,pointsize,style,...". Returned slices point into text. Returns
// ok=false when the key is missing or malformed.
parse_kde_fixed_font :: proc(text: string) -> (family: string, points: f32, ok: bool) {
	section := ""
	rest := text
	for {
		line, has := strings.split_lines_iterator(&rest)
		if !has {
			break
		}
		t := strings.trim_space(line)
		if len(t) == 0 || t[0] == '#' {
			continue
		}
		if t[0] == '[' && t[len(t) - 1] == ']' {
			section = t[1:len(t) - 1]
			continue
		}
		if section != "General" {
			continue
		}
		eq := strings.index_byte(t, '=')
		if eq < 0 || strings.trim_space(t[:eq]) != "fixed" {
			continue
		}
		value := strings.trim_space(t[eq + 1:])
		comma := strings.index_byte(value, ',')
		if comma <= 0 {
			return "", 0, false
		}
		fam := strings.trim_space(value[:comma])
		size_part := value[comma + 1:]
		if next := strings.index_byte(size_part, ','); next >= 0 {
			size_part = size_part[:next]
		}
		pt, pok := strconv.parse_f32(strings.trim_space(size_part))
		if len(fam) == 0 || !pok || pt <= 0 {
			return "", 0, false
		}
		return fam, pt, true
	}
	return "", 0, false
}

// scss_color finds the value of "$name: #rrggbb;" in a Material You
// material_colors.scss file. Returns ok=false when the variable is absent or
// its value is not a color.
scss_color :: proc(text: string, name: string) -> (color: u32, ok: bool) {
	rest := text
	for {
		line, has := strings.split_lines_iterator(&rest)
		if !has {
			break
		}
		t := strings.trim_space(line)
		if len(t) < 2 || t[0] != '$' {
			continue
		}
		colon := strings.index_byte(t, ':')
		if colon <= 1 || strings.trim_space(t[1:colon]) != name {
			continue
		}
		val := t[colon + 1:]
		if semi := strings.index_byte(val, ';'); semi >= 0 {
			val = val[:semi]
		}
		return parse_color(val)
	}
	return 0, false
}

// apply_scss_colors maps term0..term15 to the palette and uses the same
// foreground, cursor, and selection roles as the Quickshell kitty template.
@(private = "file")
apply_scss_colors :: proc(c: ^Config, text: string) {
	palette: [16]u32
	for i in 0 ..< 16 {
		col, ok := scss_color(text, fmt.tprintf("term%d", i))
		if !ok {
			return
		}
		palette[i] = col
	}
	c.colors.palette = palette
	c.colors.background = palette[0]
	c.colors.foreground = palette[7]
	c.colors.cursor = palette[7]
	if col, ok := scss_color(text, "onSecondaryContainer"); ok {
		c.colors.selection_bg = col
	}
	if col, ok := scss_color(text, "secondaryContainer"); ok {
		c.colors.selection_fg = col
	}
}

// apply_desktop_defaults replaces font and color defaults with the user's
// desktop settings when those settings can be read.
apply_desktop_defaults :: proc(c: ^Config) {
	home := sys.get_env("HOME")
	if len(home) == 0 {
		return
	}
	config_home := sys.get_env("XDG_CONFIG_HOME")
	state_home := sys.get_env("XDG_STATE_HOME")

	kde_path: string
	if len(config_home) > 0 {
		kde_path = fmt.aprintf("%s/kdeglobals", config_home)
	} else {
		kde_path = fmt.aprintf("%s/.config/kdeglobals", home)
	}
	if data, err := os.read_entire_file(kde_path, context.allocator); err == nil {
		if fam, pt, ok := parse_kde_fixed_font(string(data)); ok {
			delete(c.font.family)
			c.font.family = strings.clone(fam)
			// Point size to pixels at the standard 96 DPI.
			c.font.size = pt * 96.0 / 72.0
		}
		delete(data)
	}
	delete(kde_path)

	scss_path: string
	if len(state_home) > 0 {
		scss_path = fmt.aprintf("%s/quickshell/user/generated/material_colors.scss", state_home)
	} else {
		scss_path = fmt.aprintf("%s/.local/state/quickshell/user/generated/material_colors.scss", home)
	}
	if data, err := os.read_entire_file(scss_path, context.allocator); err == nil {
		apply_scss_colors(c, string(data))
		delete(data)
	}
	delete(scss_path)
}
