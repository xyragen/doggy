// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Font loading, FreeType rasterization support, and HarfBuzz shaping.
//
// Font loads regular, bold, italic, and bold italic faces for a family. Family
// names are resolved through fontconfig with a small path fallback. Code
// points missing from the primary faces resolve to cached fontconfig fallback
// faces stored after the four primary slots. Shaping returns glyph ids and
// pixel advances in 26.6 scaled units divided by 64, so the renderer can place
// ligature clusters directly from HarfBuzz results. This module has no window
// or GL dependency and can be used headless.

package render

import "core:fmt"
import "core:strings"

// ------------------------------------------------------------ FreeType ABI

FT_Library :: rawptr
FT_Face      :: ^FT_FaceRec

FT_Generic :: struct {
	data:      rawptr,
	finalizer: rawptr,
}

FT_Vector :: struct {
	x: i64,
	y: i64,
}

FT_Bitmap :: struct {
	rows:         u32,
	width:        u32,
	pitch:        i32,
	buffer:       [^]u8,
	num_grays:    u16,
	pixel_mode:   u8,
	palette_mode: u8,
	palette:      rawptr,
}

FT_Glyph_Metrics :: struct {
	width:        i64,
	height:       i64,
	horiBearingX: i64,
	horiBearingY: i64,
	horiAdvance:  i64,
	vertBearingX: i64,
	vertBearingY: i64,
	vertAdvance:  i64,
}

FT_GlyphSlotRec :: struct {
	library:           rawptr,
	face:              FT_Face,
	next:              rawptr,
	glyph_index:       u32,
	generic:           FT_Generic,
	metrics:           FT_Glyph_Metrics,
	linearHoriAdvance: i64,
	linearVertAdvance: i64,
	advance:           FT_Vector,
	format:            u32,
	bitmap:            FT_Bitmap,
	bitmap_left:       i32,
	bitmap_top:        i32,
}

FT_Size_Metrics :: struct {
	x_ppem:      u16,
	y_ppem:      u16,
	x_scale:     i64,
	y_scale:     i64,
	ascender:    i64,
	descender:   i64,
	height:      i64,
	max_advance: i64,
}

FT_SizeRec :: struct {
	generic:  FT_Generic,
	face:     FT_Face,
	metrics:  FT_Size_Metrics,
	internal: rawptr,
}

FT_FaceRec :: struct {
	num_faces:           i64,
	face_index:          i64,
	face_flags:          i64,
	style_flags:         i64,
	num_glyphs:          i64,
	family_name:         cstring,
	style_name:          cstring,
	num_fixed_sizes:     i32,
	available_sizes:     rawptr,
	num_charmaps:        i32,
	charmaps:            rawptr,
	generic:             FT_Generic,
	bbox:                [4]i64,
	units_per_EM:        u16,
	ascender:            i16,
	descender:           i16,
	height:              i16,
	max_advance_width:   i16,
	max_advance_height:  i16,
	underline_position:  i16,
	underline_thickness: i16,
	glyph:               ^FT_GlyphSlotRec,
	size:                ^FT_SizeRec,
	charmap:             rawptr,
}

FT_LOAD_DEFAULT      :: i32(0)
FT_LOAD_RENDER       :: i32(4)
FT_LOAD_NO_BITMAP    :: i32(8)
FT_LOAD_TARGET_LIGHT :: i32(1 << 16)
FT_RENDER_MODE_NORMAL :: i32(0)

foreign import freetype_lib "system:freetype"
@(default_calling_convention = "c")
foreign freetype_lib {
	@(link_name = "FT_Init_FreeType")
	ft_init_free_type :: proc(alibrary: ^FT_Library) -> i32 ---
	@(link_name = "FT_Done_FreeType")
	ft_done_free_type :: proc(library: FT_Library) -> i32 ---
	@(link_name = "FT_New_Face")
	ft_new_face :: proc(library: FT_Library, path: cstring, face_index: i64, aface: ^FT_Face) -> i32 ---
	@(link_name = "FT_Done_Face")
	ft_done_face :: proc(face: FT_Face) -> i32 ---
	@(link_name = "FT_Set_Pixel_Sizes")
	ft_set_pixel_sizes :: proc(face: FT_Face, width: u32, height: u32) -> i32 ---
	@(link_name = "FT_Load_Glyph")
	ft_load_glyph :: proc(face: FT_Face, glyph_index: u32, flags: i32) -> i32 ---
	@(link_name = "FT_Load_Char")
	ft_load_char :: proc(face: FT_Face, charcode: u64, flags: i32) -> i32 ---
	@(link_name = "FT_Get_Char_Index")
	ft_get_char_index :: proc(face: FT_Face, charcode: u64) -> u32 ---
	@(link_name = "FT_GlyphSlot_Embolden")
	ft_glyph_slot_embolden :: proc(slot: ^FT_GlyphSlotRec) ---
	@(link_name = "FT_Render_Glyph")
	ft_render_glyph :: proc(slot: ^FT_GlyphSlotRec, render_mode: i32) -> i32 ---
}

// ------------------------------------------------------------ HarfBuzz ABI

Hb_Blob   :: rawptr
Hb_Face   :: rawptr
Hb_Font   :: rawptr
Hb_Buffer :: rawptr

Hb_Glyph_Info :: struct {
	codepoint: u32,
	mask:      u32,
	cluster:   u32,
	var1:      u32,
	var2:      u32,
}

Hb_Glyph_Pos :: struct {
	x_advance: i32,
	y_advance: i32,
	x_offset:  i32,
	y_offset:  i32,
	var:       u32,
}

Hb_Feature :: struct {
	tag:   u32,
	value: u32,
	start: u32,
	end:   u32,
}

foreign import hb_lib "system:harfbuzz"
@(default_calling_convention = "c")
foreign hb_lib {
	@(link_name = "hb_blob_create_from_file")
	hb_blob_create_from_file :: proc(file: cstring) -> Hb_Blob ---
	@(link_name = "hb_blob_destroy")
	hb_blob_destroy :: proc(blob: Hb_Blob) ---
	@(link_name = "hb_face_create")
	hb_face_create :: proc(blob: Hb_Blob, index: u32) -> Hb_Face ---
	@(link_name = "hb_face_destroy")
	hb_face_destroy :: proc(face: Hb_Face) ---
	@(link_name = "hb_font_create")
	hb_font_create :: proc(face: Hb_Face) -> Hb_Font ---
	@(link_name = "hb_font_destroy")
	hb_font_destroy :: proc(font: Hb_Font) ---
	@(link_name = "hb_ot_font_set_funcs")
	hb_ot_font_set_funcs :: proc(font: Hb_Font) ---
	@(link_name = "hb_font_set_scale")
	hb_font_set_scale :: proc(font: Hb_Font, x_scale, y_scale: i32) ---
	@(link_name = "hb_buffer_create")
	hb_buffer_create :: proc() -> Hb_Buffer ---
	@(link_name = "hb_buffer_destroy")
	hb_buffer_destroy :: proc(buffer: Hb_Buffer) ---
	@(link_name = "hb_buffer_clear_contents")
	hb_buffer_clear_contents :: proc(buffer: Hb_Buffer) ---
	@(link_name = "hb_buffer_add_utf32")
	hb_buffer_add_utf32 :: proc(buffer: Hb_Buffer, text: [^]u32, text_length: i32, item_offset: u32, item_length: i32) ---
	@(link_name = "hb_buffer_guess_segment_properties")
	hb_buffer_guess_segment_properties :: proc(buffer: Hb_Buffer) ---
	@(link_name = "hb_shape")
	hb_shape :: proc(font: Hb_Font, buffer: Hb_Buffer, features: [^]Hb_Feature, num_features: u32) ---
	@(link_name = "hb_buffer_get_glyph_infos")
	hb_buffer_get_glyph_infos :: proc(buffer: Hb_Buffer, length: ^u32) -> [^]Hb_Glyph_Info ---
	@(link_name = "hb_buffer_get_glyph_positions")
	hb_buffer_get_glyph_positions :: proc(buffer: Hb_Buffer, length: ^u32) -> [^]Hb_Glyph_Pos ---
	@(link_name = "hb_feature_from_string")
	hb_feature_from_string :: proc(str: cstring, len: i32, feature: ^Hb_Feature) -> b32 ---
}

// ------------------------------------------------------------ fontconfig

foreign import fc_lib "system:fontconfig"
@(default_calling_convention = "c")
foreign fc_lib {
	@(link_name = "FcInitLoadConfigAndFonts")
	fc_init_load_config_and_fonts :: proc() -> rawptr ---
	@(link_name = "FcNameParse")
	fc_name_parse :: proc(name: cstring) -> rawptr ---
	@(link_name = "FcConfigSubstitute")
	fc_config_substitute :: proc(config: rawptr, pat: rawptr, kind: i32) -> i32 ---
	@(link_name = "FcDefaultSubstitute")
	fc_default_substitute :: proc(pat: rawptr) ---
	@(link_name = "FcFontMatch")
	fc_font_match :: proc(config: rawptr, pat: rawptr, result: ^i32) -> rawptr ---
	@(link_name = "FcPatternGetString")
	fc_pattern_get_string :: proc(pat: rawptr, obj: cstring, n: i32, out: ^cstring) -> i32 ---
	@(link_name = "FcPatternDestroy")
	fc_pattern_destroy :: proc(pat: rawptr) ---
	@(link_name = "FcPatternCreate")
	fc_pattern_create :: proc() -> rawptr ---
	@(link_name = "FcPatternAddCharSet")
	fc_pattern_add_char_set :: proc(pat: rawptr, obj: cstring, cs: rawptr, append: i32) -> i32 ---
	@(link_name = "FcPatternAddString")
	fc_pattern_add_string :: proc(pat: rawptr, obj: cstring, str: cstring) -> i32 ---
	@(link_name = "FcCharSetCreate")
	fc_char_set_create :: proc() -> rawptr ---
	@(link_name = "FcCharSetAddChar")
	fc_char_set_add_char :: proc(cs: rawptr, ch: u32) -> i32 ---
	@(link_name = "FcCharSetDestroy")
	fc_char_set_destroy :: proc(cs: rawptr) ---
	@(link_name = "FcFontSort")
	fc_font_sort :: proc(config: rawptr, pat: rawptr, trim: i32, csp: rawptr, result: ^i32) -> ^Fc_Font_Set ---
	@(link_name = "FcFontSetDestroy")
	fc_font_set_destroy :: proc(set: ^Fc_Font_Set) ---
}

Fc_Font_Set :: struct {
	nfont: i32,
	sfont: i32,
	fonts: [^]rawptr,
}

@(private = "file")
fc_config_cache: rawptr

// resolve_font_path asks fontconfig for the best file matching family and
// style ("Bold", "Italic", "Bold Italic", or "" for regular). Returns "" if
// no font could be resolved.
resolve_font_path :: proc(family: string, style: string) -> string {
	if fc_config_cache == nil {
		fc_config_cache = fc_init_load_config_and_fonts()
	}
	if fc_config_cache == nil {
		return ""
	}
	pattern_str: string
	if len(style) > 0 {
		pattern_str = fmt.tprintf("%s:style=%s", family, style)
	} else {
		pattern_str = family
	}
	cpat := strings.clone_to_cstring(pattern_str)
	pat := fc_name_parse(cpat)
	delete(cpat)
	if pat == nil {
		return ""
	}
	fc_config_substitute(fc_config_cache, pat, 0)
	fc_default_substitute(pat)
	res: i32
	match := fc_font_match(fc_config_cache, pat, &res)
	fc_pattern_destroy(pat)
	if match == nil {
		return ""
	}
	out: cstring
	path := ""
	if fc_pattern_get_string(match, "file", 0, &out) == 0 && out != nil {
		path = strings.clone(string(out))
	}
	fc_pattern_destroy(match)
	return path
}

// ------------------------------------------------------------ Font

Face_Index :: enum u8 {
	Regular,
	Bold,
	Italic,
	BoldItalic,
}

Font_Face :: struct {
	ft:      FT_Face,
	hb_blob: Hb_Blob,
	hb_face: Hb_Face,
	hb_font: Hb_Font,
	loaded:  bool,
}

// Font_Spec is the resolved rendering configuration for one font size.
Font_Spec :: struct {
	family:            string,
	bold_family:       string,
	italic_family:     string,
	px:                f32, // pixel size (already scaled by DPI scale)
	cell_width_scale:  f32,
	cell_height_scale: f32,
	ligatures:         bool,
}

Font :: struct {
	lib:        FT_Library,
	faces:      [4]Font_Face,
	// fallback_faces holds system fonts loaded on demand for code points the
	// primary family does not cover. Face slot 4 + i maps to fallback_faces[i].
	fallback_faces: [dynamic]Font_Face,
	fallback_map:   map[u32]u8,
	px:         f32,
	ascent:     f32,
	descent:    f32,
	line_height: f32,
	cell_w:     f32,
	cell_h:     f32,
	baseline:   f32,
	ligatures:  bool,
	valid:      bool,
	shaping_buffer: Hb_Buffer,
}

// font_init loads the four faces and computes cell metrics. Returns ok=false
// with a short error when FreeType or every font file failed to load.
font_init :: proc(f: ^Font, spec: Font_Spec) -> (ok: bool, err: string) {
	f^ = {}
	if spec.px <= 0 {
		return false, "font size must be positive"
	}
	if ft_init_free_type(&f.lib) != 0 || f.lib == nil {
		return false, "FT_Init_FreeType failed"
	}
	f.px = spec.px
	f.ligatures = spec.ligatures
	f.fallback_faces = make([dynamic]Font_Face)
	f.fallback_map = make(map[u32]u8)

	reg_path := resolve_font_path(spec.family, "")
	if len(reg_path) == 0 {
		leave_fallback := [3]string{
			"/usr/share/fonts/hack/Hack-Regular.ttf",
			"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
			"/usr/share/fonts/liberation-fonts/LiberationMono-Regular.ttf",
		}
		for p in leave_fallback {
			if load_face(&f.faces[0], f.lib, p, spec.px) {
				reg_path = strings.clone(p)
				break
			}
		}
	} else {
		load_face(&f.faces[0], f.lib, reg_path, spec.px)
	}
	if !f.faces[0].loaded {
		delete(reg_path)
		ft_done_free_type(f.lib)
		f.lib = nil
		return false, "no usable font found"
	}

	// Bold, italic, bold italic: explicit families override the base family,
	// and any failure falls back to the regular face file.
	bold_family := spec.family
	if len(spec.bold_family) > 0 {
		bold_family = spec.bold_family
	}
	italic_family := spec.family
	if len(spec.italic_family) > 0 {
		italic_family = spec.italic_family
	}
	bold_path := resolve_font_path(bold_family, "Bold")
	if len(bold_path) == 0 || !load_face(&f.faces[1], f.lib, bold_path, spec.px) {
		load_face(&f.faces[1], f.lib, reg_path, spec.px)
	}
	italic_path := resolve_font_path(italic_family, "Italic")
	if len(italic_path) == 0 || !load_face(&f.faces[2], f.lib, italic_path, spec.px) {
		load_face(&f.faces[2], f.lib, reg_path, spec.px)
	}
	bi_path := resolve_font_path(italic_family, "Bold Italic")
	if len(bi_path) == 0 || !load_face(&f.faces[3], f.lib, bi_path, spec.px) {
		if f.faces[1].loaded {
			load_face(&f.faces[3], f.lib, bold_path, spec.px)
		}
		if !f.faces[3].loaded && f.faces[2].loaded {
			load_face(&f.faces[3], f.lib, italic_path, spec.px)
		}
		if !f.faces[3].loaded {
			load_face(&f.faces[3], f.lib, reg_path, spec.px)
		}
	}
	delete(reg_path)
	delete(bold_path)
	delete(italic_path)
	delete(bi_path)

	// Metrics from the regular face at the requested pixel size.
	face := f.faces[0].ft
	metrics := face.size.metrics
	ascender := f32(metrics.ascender) / 64.0
	descender := -f32(metrics.descender) / 64.0
	if ascender <= 0 {
		ascender = spec.px * 0.8
	}
	if descender <= 0 {
		descender = spec.px * 0.2
	}
	f.ascent = ascender
	f.descent = descender
	f.line_height = ascender + descender

	adv := f32(0)
	if ft_load_char(face, 'M', FT_LOAD_DEFAULT) == 0 && face.glyph != nil {
		adv = f32(face.glyph.advance.x) / 64.0
	}
	if adv <= 0 {
		adv = spec.px * 0.6
	}
	cw_scale := spec.cell_width_scale if spec.cell_width_scale > 0 else 1.0
	ch_scale := spec.cell_height_scale if spec.cell_height_scale > 0 else 1.0
	f.cell_w = max(adv * cw_scale, 1.0)
	f.cell_h = max(f.line_height * ch_scale, 1.0)
	f.baseline = f32(i32(f.ascent * (f.cell_h / max(f.line_height, 1.0)) + 0.5))
	f.shaping_buffer = hb_buffer_create()
	f.valid = true
	return true, ""
}

@(private = "file")
load_face :: proc(face: ^Font_Face, lib: FT_Library, path: string, px: f32) -> bool {
	if len(path) == 0 {
		return false
	}
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	ft: FT_Face
	if ft_new_face(lib, cpath, 0, &ft) != 0 || ft == nil {
		return false
	}
	pixel_size := u32(max(i32(px + 0.5), 1))
	if ft_set_pixel_sizes(ft, 0, pixel_size) != 0 {
		ft_done_face(ft)
		return false
	}
	blob := hb_blob_create_from_file(cpath)
	hbface := hb_face_create(blob, 0)
	hbfont := hb_font_create(hbface)
	hb_ot_font_set_funcs(hbfont)
	// 26.6 fixed point, matching FreeType advances.
	scale := i32(pixel_size * 64)
	hb_font_set_scale(hbfont, scale, scale)
	face.ft = ft
	face.hb_blob = blob
	face.hb_face = hbface
	face.hb_font = hbfont
	face.loaded = true
	return true
}

@(private = "file")
unload_face :: proc(face: ^Font_Face) {
	if face.hb_font != nil {
		hb_font_destroy(face.hb_font)
	}
	if face.hb_face != nil {
		hb_face_destroy(face.hb_face)
	}
	if face.hb_blob != nil {
		hb_blob_destroy(face.hb_blob)
	}
	if face.ft != nil {
		ft_done_face(face.ft)
	}
	face^ = {}
}

// load_fallback_face asks fontconfig for fonts covering cp, preferring the
// monospace family first, and returns the first face whose character map has
// the code point.
@(private = "file")
load_fallback_face :: proc(f: ^Font, cp: u32) -> (result: Font_Face, ok: bool) {
	if fc_config_cache == nil {
		fc_config_cache = fc_init_load_config_and_fonts()
	}
	if fc_config_cache == nil {
		return {}, false
	}
	pat := fc_pattern_create()
	if pat == nil {
		return {}, false
	}
	defer fc_pattern_destroy(pat)
	cs := fc_char_set_create()
	if cs == nil {
		return {}, false
	}
	defer fc_char_set_destroy(cs)
	fc_char_set_add_char(cs, cp)
	fc_pattern_add_char_set(pat, "charset", cs, 0)
	fc_pattern_add_string(pat, "family", "monospace")
	fc_config_substitute(fc_config_cache, pat, 0)
	fc_default_substitute(pat)
	res: i32
	set := fc_font_sort(fc_config_cache, pat, 1, nil, &res)
	if set == nil {
		return {}, false
	}
	defer fc_font_set_destroy(set)
	for i in 0 ..< int(set.nfont) {
		match := set.fonts[i]
		if match == nil {
			continue
		}
		out: cstring
		if fc_pattern_get_string(match, "file", 0, &out) != 0 || out == nil {
			continue
		}
		path := string(out)
		if len(path) == 0 {
			continue
		}
		ff: Font_Face
		if !load_face(&ff, f.lib, path, f.px) {
			continue
		}
		if ft_get_char_index(ff.ft, u64(cp)) != 0 {
			return ff, true
		}
		unload_face(&ff)
	}
	return {}, false
}

// font_face_at returns the face slot for a primary or fallback face index, or
// nil when the slot is not loaded. Missing primary faces fall back to slot 0.
font_face_at :: proc(f: ^Font, idx: u8) -> ^Font_Face {
	if f == nil {
		return nil
	}
	if idx < 4 {
		face := &f.faces[int(idx)]
		if face.loaded {
			return face
		}
		if f.faces[0].loaded {
			return &f.faces[0]
		}
		return nil
	}
	fi := int(idx) - 4
	if fi >= 0 && fi < len(f.fallback_faces) && f.fallback_faces[fi].loaded {
		return &f.fallback_faces[fi]
	}
	return nil
}

// font_fallback_face returns the face slot covering cp, loading a system
// fallback font through fontconfig on first use. Returns 0 if no font covers
// the code point or the fallback cache is full.
font_fallback_face :: proc(f: ^Font, cp: u32) -> u8 {
	if f == nil || !f.valid || cp == 0 {
		return 0
	}
	if slot, exists := f.fallback_map[cp]; exists {
		return slot
	}
	if len(f.fallback_faces) >= 120 {
		f.fallback_map[cp] = 0
		return 0
	}
	ff, ok := load_fallback_face(f, cp)
	if !ok {
		f.fallback_map[cp] = 0
		return 0
	}
	append(&f.fallback_faces, ff)
	slot := u8(4 + len(f.fallback_faces) - 1)
	f.fallback_map[cp] = slot
	return slot
}

// font_destroy releases faces, HarfBuzz objects, and FreeType.
font_destroy :: proc(f: ^Font) {
	for i in 0 ..< 4 {
		unload_face(&f.faces[i])
	}
	for i in 0 ..< len(f.fallback_faces) {
		unload_face(&f.fallback_faces[i])
	}
	delete(f.fallback_faces)
	delete(f.fallback_map)
	if f.shaping_buffer != nil {
		hb_buffer_destroy(f.shaping_buffer)
		f.shaping_buffer = nil
	}
	if f.lib != nil {
		ft_done_free_type(f.lib)
		f.lib = nil
	}
	f.valid = false
}

// Shaped_Glyph is one glyph produced by HarfBuzz for a text run.
Shaped_Glyph :: struct {
	glyph:     u32,
	cluster:   u32, // index of the source code point in the shaped run
	x_offset:  f32, // pixels added before the pen advance
	x_advance: f32, // pen advance in pixels
}

// font_shape shapes codepoints with the given face index. When ligatures are
// disabled through Font_Spec the liga/calt/clig features are turned off.
// Glyphs are appended to out; the caller owns out.
font_shape :: proc(f: ^Font, face_idx: u8, cps: []u32, out: ^[dynamic]Shaped_Glyph) {
	clear(out)
	if !f.valid || len(cps) == 0 || f.shaping_buffer == nil {
		return
	}
	idx := int(face_idx)
	if idx < 0 || idx >= 4 || !f.faces[idx].loaded {
		idx = 0
	}
	face := &f.faces[idx]
	buf := f.shaping_buffer
	hb_buffer_clear_contents(buf)
	hb_buffer_add_utf32(buf, raw_data(cps), i32(len(cps)), 0, i32(len(cps)))
	hb_buffer_guess_segment_properties(buf)
	features: [3]Hb_Feature
	nfeat := u32(0)
	if !f.ligatures {
		if hb_feature_from_string("liga=0", -1, &features[0]) {
			nfeat += 1
		}
		if hb_feature_from_string("calt=0", -1, &features[1]) {
			nfeat += 1
		}
		if hb_feature_from_string("clig=0", -1, &features[2]) {
			nfeat += 1
		}
	}
	if nfeat > 0 {
		hb_shape(face.hb_font, buf, &features[0], nfeat)
	} else {
		hb_shape(face.hb_font, buf, nil, 0)
	}
	count := u32(0)
	infos := hb_buffer_get_glyph_infos(buf, &count)
	positions := hb_buffer_get_glyph_positions(buf, &count)
	for i in 0 ..< int(count) {
		append(out, Shaped_Glyph{
			glyph     = infos[i].codepoint,
			cluster   = infos[i].cluster,
			x_offset  = f32(positions[i].x_offset) / 64.0,
			x_advance = f32(positions[i].x_advance) / 64.0,
		})
	}
}
