// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Dynamic glyph atlas packed into a single channel texture.
//
// Glyphs are rasterized on demand with FreeType and packed shelf by shelf into
// an 8 bit coverage bitmap. The renderer uploads only the dirty row band of
// the atlas to a GL_R8 texture. Pixel (0, 0) is kept white so solid quads can
// sample the same texture as glyphs.

package render

// Glyph_Key identifies a cached glyph by face slot and HarfBuzz glyph id.
Glyph_Key :: struct {
	face:  u8,
	glyph: u32,
}

// Glyph describes the atlas rectangle and FreeType placement metrics.
Glyph :: struct {
	u0:        f32,
	v0:        f32,
	u1:        f32,
	v1:        f32,
	bearing_x: f32, // pixels from the pen position to the left edge
	bearing_y: f32, // pixels from the baseline up to the top edge
	width:     f32,
	height:    f32,
	advance:   f32,
	present:   bool, // true when the glyph has a bitmap
}

Atlas :: struct {
	size:       i32,
	data:       []u8,
	cx:         i32,
	cy:         i32,
	row_h:      i32,
	glyphs:     map[Glyph_Key]Glyph,
	font:       ^Font,
	// Dirty row band since the last upload to the GPU texture.
	dirty:      bool,
	dirty_y0:   i32,
	dirty_y1:   i32,
	full_dirty: bool,
	atlas_tex:  u32,
}

// atlas_init allocates a size x size coverage bitmap for font and reserves
// the white pixel at (0, 0). size is clamped to at least 256.
atlas_init :: proc(a: ^Atlas, font: ^Font, size := 2048) {
	a^ = {}
	a.size = i32(max(size, 256))
	a.data = make([]u8, int(a.size) * int(a.size))
	a.font = font
	reset_generation(a)
	a.dirty = true
	a.full_dirty = true
}

@(private = "file")
reset_generation :: proc(a: ^Atlas) {
	clear(&a.glyphs)
	for i in 0 ..< len(a.data) {
		a.data[i] = 0
	}
	if len(a.data) > 0 {
		a.data[0] = 255 // solid white texel used by background quads
	}
	a.cx = 1
	a.cy = 0
	a.row_h = 1
}

// atlas_destroy frees the bitmap. The GL texture, if any, is owned by the
// renderer and must be deleted there before calling this.
atlas_destroy :: proc(a: ^Atlas) {
	delete(a.glyphs)
	delete(a.data)
	a.data = nil
	a.size = 0
	a.atlas_tex = 0
}

// atlas_clear drops cached glyphs, used after a font size or family change.
atlas_clear :: proc(a: ^Atlas, font: ^Font) {
	a.font = font
	reset_generation(a)
	a.dirty = true
	a.full_dirty = true
}

// atlas_mark_dirty expands the pending upload band to [y0, y1].
@(private = "file")
mark_dirty_rows :: proc(a: ^Atlas, y0, y1: i32) {
	if !a.dirty {
		a.dirty = true
		a.dirty_y0 = y0
		a.dirty_y1 = y1
	} else {
		a.dirty_y0 = min(a.dirty_y0, y0)
		a.dirty_y1 = max(a.dirty_y1, y1)
	}
}

// atlas_get returns the cached glyph for (face_idx, glyph_id), rasterizing
// and packing it when unknown. Returns ok=false when no font is loaded or the
// glyph id is invalid; callers then skip drawing. A glyph that renders to an
// empty bitmap (such as space) returns ok=true with width/height zero.
atlas_get :: proc(a: ^Atlas, face_idx: u8, glyph_id: u32) -> (g: Glyph, ok: bool) {
	if a.font == nil || !a.font.valid || len(a.data) == 0 {
		return {}, false
	}
	key := Glyph_Key{face_idx, glyph_id}
	if cached, exists := a.glyphs[key]; exists {
		return cached, true
	}
	face := font_face_at(a.font, face_idx)
	if face == nil || face.ft == nil {
		return {}, false
	}
	// Light hinting keeps horizontal stems smooth. Bold faces get a small
	// synthetic embolden so bold text reads clearly heavier than regular.
	bold := face_idx == u8(Face_Index.Bold) || face_idx == u8(Face_Index.BoldItalic)
	flags := FT_LOAD_RENDER | FT_LOAD_TARGET_LIGHT | FT_LOAD_NO_BITMAP
	if bold {
		flags &= ~FT_LOAD_RENDER
	}
	if ft_load_glyph(face.ft, glyph_id, flags) != 0 || face.ft.glyph == nil {
		return {}, false
	}
	slot := face.ft.glyph
	if bold {
		ft_glyph_slot_embolden(slot)
		if ft_render_glyph(slot, FT_RENDER_MODE_NORMAL) != 0 {
			return {}, false
		}
	}
	bm := slot.bitmap
	bw := i32(bm.width)
	bh := i32(bm.rows)
	advance := f32(slot.advance.x) / 64.0
	g.advance = advance
	g.present = bw > 0 && bh > 0

	if bw == 0 || bh == 0 {
		a.glyphs[key] = g
		return g, true
	}
	if bw + 2 > a.size || bh + 2 > a.size {
		// Larger than the atlas: report failure instead of writing out of bounds.
		return {}, false
	}
	if a.cx + bw + 1 > a.size {
		a.cx = 1
		a.cy += a.row_h + 1
		a.row_h = 1
	}
	if a.cy + bh + 1 > a.size {
		// Atlas full: reset and try once from the top. Existing cache entries
		// are dropped; callers re-request glyphs on the next frame.
		reset_generation(a)
		a.dirty = true
		a.full_dirty = true
	}
	place_x := a.cx
	place_y := a.cy

	// Blit coverage rows. Negative pitch means bottom-up rows.
	pitch := int(bm.pitch)
	abs_pitch := pitch
	if abs_pitch < 0 {
		abs_pitch = -abs_pitch
	}
	size := int(a.size)
	for row in 0 ..< int(bh) {
		src_row := row
		if pitch < 0 {
			src_row = int(bh) - 1 - row
		}
		src := bm.buffer
		if src == nil {
			break
		}
		src_row_ptr := src[src_row * abs_pitch:]
		dst_off := (int(place_y) + row) * size + int(place_x)
		for col in 0 ..< int(bw) {
			a.data[dst_off + col] = src_row_ptr[col]
		}
	}
	inv := 1.0 / f32(size)
	g.u0 = f32(place_x) * inv
	g.v0 = f32(place_y) * inv
	g.u1 = f32(place_x + bw) * inv
	g.v1 = f32(place_y + bh) * inv
	g.bearing_x = f32(slot.bitmap_left)
	g.bearing_y = f32(slot.bitmap_top)
	g.width = f32(bw)
	g.height = f32(bh)
	g.present = true

	a.cx = place_x + bw + 1
	a.row_h = max(a.row_h, bh)
	a.glyphs[key] = g
	mark_dirty_rows(a, place_y, place_y + bh)
	return g, true
}

// atlas_solid_uv returns UV coordinates of the white pixel center.
atlas_solid_uv :: proc(a: ^Atlas) -> (u, v: f32) {
	if a.size <= 0 {
		return 0, 0
	}
	half := 0.5 / f32(a.size)
	return half, half
}
