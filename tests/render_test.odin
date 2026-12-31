// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Headless font shaping and glyph atlas tests.

package tests

import "core:testing"
import render "../src/render"

@(test)
test_font_metrics_and_shaping :: proc(t: ^testing.T) {
	f: render.Font
	ok, err := render.font_init(&f, render.Font_Spec{
		family            = "monospace",
		px                = 16,
		cell_width_scale  = 1,
		cell_height_scale = 1,
		ligatures         = true,
	})
	if !ok {
		testing.fail_now(t, err)
	}
	defer render.font_destroy(&f)
	testing.expect(t, f.valid)
	testing.expect(t, f.cell_w >= 4)
	testing.expect(t, f.cell_h >= 12)
	testing.expect(t, f.baseline > 0)
	testing.expect(t, f.faces[0].loaded)

	cps := []u32{u32('A'), u32('V'), u32(' '), u32('f'), u32('i')}
	out: [dynamic]render.Shaped_Glyph
	defer delete(out)
	render.font_shape(&f, u8(render.Face_Index.Regular), cps, &out)
	testing.expect(t, len(out) >= 4)
	testing.expect(t, out[0].glyph != 0)
	testing.expect(t, out[0].x_advance > 0)

	// Ligature disabling must split "fi" into two glyphs for fonts that
	// support the ligature; the ligature-enabled shape may merge them.
	f2: render.Font
	ok2, err2 := render.font_init(&f2, render.Font_Spec{
		family            = "monospace",
		px                = 16,
		cell_width_scale  = 1,
		cell_height_scale = 1,
		ligatures         = false,
	})
	if !ok2 {
		testing.fail_now(t, err2)
	}
	defer render.font_destroy(&f2)
	fi := []u32{u32('f'), u32('i')}
	out2: [dynamic]render.Shaped_Glyph
	defer delete(out2)
	render.font_shape(&f2, 0, fi, &out2)
	testing.expect_value(t, len(out2), 2)
}

@(test)
test_atlas_rasterizes_glyphs :: proc(t: ^testing.T) {
	f: render.Font
	ok, err := render.font_init(&f, render.Font_Spec{
		family            = "monospace",
		px                = 16,
		cell_width_scale  = 1,
		cell_height_scale = 1,
		ligatures         = true,
	})
	if !ok {
		testing.fail_now(t, err)
	}
	defer render.font_destroy(&f)
	a: render.Atlas
	render.atlas_init(&a, &f, 512)
	defer render.atlas_destroy(&a)

	cps := []u32{u32('A')}
	out: [dynamic]render.Shaped_Glyph
	defer delete(out)
	render.font_shape(&f, 0, cps, &out)
	testing.expect(t, len(out) == 1)
	g, gok := render.atlas_get(&a, 0, out[0].glyph)
	testing.expect(t, gok)
	testing.expect(t, g.present)
	testing.expect(t, g.width > 0)
	testing.expect(t, g.height > 0)
	testing.expect(t, g.u1 > g.u0 && g.v1 > g.v0)
	// White texel remains reserved at index 0.
	testing.expect_value(t, a.data[0], u8(255))
	// Second lookup returns the cached copy with identical coordinates.
	g2, gok2 := render.atlas_get(&a, 0, out[0].glyph)
	testing.expect(t, gok2)
	testing.expect_value(t, g2.u0, g.u0)
	testing.expect_value(t, g2.v0, g.v0)
	// Missing-glyph id 0xFFFFFFFF usually maps to .notdef or fails cleanly.
	_, _ = render.atlas_get(&a, 0, 0xFFFFFFFF)
	// The solid pixel center is inside (0,0).
	u, v := render.atlas_solid_uv(&a)
	testing.expect(t, u > 0 && v > 0)
}
