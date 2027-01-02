// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// OpenGL 3.3 instanced cell renderer.
//
// Every visible cell background, glyph, decoration, cursor, selection and
// search highlight is collected into one instance buffer and drawn with a
// single glDrawArraysInstanced call. Glyphs come from a packed coverage
// atlas. Row shaping is cached by content hash so HarfBuzz only runs when a
// row actually changes.

package render

import "core:fmt"
import "core:os"
import "core:strings"
import gl "vendor:OpenGL"
import grid "../grid"
import sys "../sys"

Instance :: struct {
	pos:   [2]f32,
	size:  [2]f32,
	color: [4]f32,
	uv:    [4]f32,
}

// Selection uses combined line coordinates (history + screen). start is
// inclusive and end is exclusive; when start_line == end_line the selection
// covers [start_col, end_col) on that line.
Selection :: struct {
	active:     bool,
	start_line: int,
	start_col:  int,
	end_line:   int,
	end_col:    int,
}

// Mark is one search highlight on a single combined line.
Mark :: struct {
	line:  int,
	start: int,
	end:   int,
}

// Overlay_Line draws a small UI row over the grid, used by the search bar,
// the confirm close prompt, and the diagnostic banner. width is in cells.
Overlay_Line :: struct {
	row:   int,
	col:   int,
	width: int,
	text:  []u8,
	count: int,
	fg:    u32,
	bg:    u32,
}

// Frame is the complete input for one rendered frame. The application fills
// it from terminal state; the renderer never reads terminal internals.
Frame :: struct {
	cols:          int,
	rows:          int,
	line_offset:   int, // combined line index of the top visible row
	lines:         [dynamic][]grid.Cell,
	cell_w:        f32,
	cell_h:        f32,
	origin_x:      f32,
	origin_y:      f32,
	width_px:      i32,
	height_px:     i32,
	default_fg:    u32,
	default_bg:    u32,
	cursor_color:  u32,
	selection_fg:  u32,
	selection_bg:  u32,
	cursor_x:      int,
	cursor_y:      int,
	cursor_visible: bool,
	cursor_style:  u8,
	selection:     Selection,
	marks:         []Mark,
	current_mark:  int,
	overlays:      []Overlay_Line,
	scroll_total:  int,
	scroll_offset: int,
	// opacity is in [0, 1] and scales the whole window including the buffer
	// alpha. The application sets 1 on X11 and window.opacity on Wayland.
	opacity:       f32,
}

Row_Glyph :: struct {
	face:   u8,
	glyph:  u32,
	x:      f32,
	cell_x: i32,
}

Row_Cache :: struct {
	hash:   u64,
	valid:  bool,
	glyphs: [dynamic]Row_Glyph,
}

Renderer :: struct {
	loaded:    bool,
	prog:      u32,
	vao:       u32,
	quad_vbo:  u32,
	inst_vbo:  u32,
	atlas_tex: u32,
	u_res:     i32,
	u_atlas:   i32,
	u_opacity: i32,
	instances: [dynamic]Instance,
	row_cache: [dynamic]Row_Cache,
	shape_out: [dynamic]Shaped_Glyph,
	run_cps:   [dynamic]u32,
	run_cols:  [dynamic]int,
	font:      ^Font,
	atlas:     ^Atlas,
	vp_w:      f32,
	vp_h:      f32,
}

MARK_BG         :: u32(0xFFFFD75F)
MARK_CURRENT_BG :: u32(0xFFFF9E64)
MARK_FG         :: u32(0xFF1E1E1E)

// is_block_element reports whether cp is a block fill character: Unicode
// Block Elements (U+2580..U+259F) or the partial upper and right blocks from
// Symbols for Legacy Computing (U+1FB82..U+1FB8B). These are drawn as cell
// geometry instead of font glyphs so bars and meters tile without seams.
is_block_element :: proc(cp: u32) -> bool {
	return (cp >= 0x2580 && cp <= 0x259F) || (cp >= 0x1FB82 && cp <= 0x1FB8B)
}

color_f4 :: proc(c: u32) -> [4]f32 {
	a := f32((c >> 24) & 0xFF) / 255.0
	if a == 0 {
		a = 1.0
	}
	return {
		f32((c >> 16) & 0xFF) / 255.0,
		f32((c >> 8) & 0xFF) / 255.0,
		f32(c & 0xFF) / 255.0,
		a,
	}
}

@(private = "file")
push_quad :: proc(r: ^Renderer, pos: [2]f32, size: [2]f32, color: [4]f32, uv: [4]f32) {
	append(&r.instances, Instance{pos = pos, size = size, color = color, uv = uv})
}

@(private = "file")
push_block_quad :: proc(r: ^Renderer, x, y, w, h: f32, fg: u32, alpha: f32, solid_uv: [4]f32) {
	if w <= 0 || h <= 0 {
		return
	}
	c := color_f4(fg)
	c[3] *= alpha
	push_quad(r, {x, y}, {w, h}, c, solid_uv)
}

// emit_block_element draws one U+2580..U+259F character into the cell rect
// (x, y, w, h) using the foreground color. Shades use partial alpha.
@(private = "file")
emit_block_element :: proc(r: ^Renderer, cp: u32, x, y, w, h: f32, fg: u32, solid_uv: [4]f32) {
	eighth_w := w / 8.0
	eighth_h := h / 8.0
	half_w := w * 0.5
	half_h := h * 0.5
	switch cp {
	case 0x2580: // upper half
		push_block_quad(r, x, y, w, half_h, fg, 1, solid_uv)
	case 0x2581 ..= 0x2588: // lower one eighth .. full block
		n := f32(cp - 0x2580)
		push_block_quad(r, x, y + h - eighth_h * n, w, eighth_h * n, fg, 1, solid_uv)
	case 0x2589 ..= 0x258F: // left seven eighths .. left one eighth
		n := f32(0x2590 - cp)
		push_block_quad(r, x, y, eighth_w * n, h, fg, 1, solid_uv)
	case 0x2590: // right half
		push_block_quad(r, x + half_w, y, half_w, h, fg, 1, solid_uv)
	case 0x2591: // light shade
		push_block_quad(r, x, y, w, h, fg, 0.25, solid_uv)
	case 0x2592: // medium shade
		push_block_quad(r, x, y, w, h, fg, 0.5, solid_uv)
	case 0x2593: // dark shade
		push_block_quad(r, x, y, w, h, fg, 0.75, solid_uv)
	case 0x2594: // upper one eighth
		push_block_quad(r, x, y, w, eighth_h, fg, 1, solid_uv)
	case 0x2595: // right one eighth
		push_block_quad(r, x + w - eighth_w, y, eighth_w, h, fg, 1, solid_uv)
	case 0x1FB82 ..= 0x1FB86: // upper quarter, 3/8, 5/8, 3/4, 7/8
		n: f32
		switch cp {
		case 0x1FB82: n = 2
		case 0x1FB83: n = 3
		case 0x1FB84: n = 5
		case 0x1FB85: n = 6
		case 0x1FB86: n = 7
		}
		push_block_quad(r, x, y, w, eighth_h * n, fg, 1, solid_uv)
	case 0x1FB87 ..= 0x1FB8B: // right quarter, 3/8, 5/8, 3/4, 7/8
		n: f32
		switch cp {
		case 0x1FB87: n = 2
		case 0x1FB88: n = 3
		case 0x1FB89: n = 5
		case 0x1FB8A: n = 6
		case 0x1FB8B: n = 7
		}
		push_block_quad(r, x + w - eighth_w * n, y, eighth_w * n, h, fg, 1, solid_uv)
	case 0x2596 ..= 0x259F: // quadrant blocks
		mask: u8
		switch cp {
		case 0x2596: mask = 1 << 2 // lower left
		case 0x2597: mask = 1 << 3 // lower right
		case 0x2598: mask = 1 << 0 // upper left
		case 0x2599: mask = (1 << 0) | (1 << 2) | (1 << 3)
		case 0x259A: mask = (1 << 0) | (1 << 3)
		case 0x259B: mask = (1 << 0) | (1 << 1) | (1 << 2)
		case 0x259C: mask = (1 << 0) | (1 << 1) | (1 << 3)
		case 0x259D: mask = 1 << 1 // upper right
		case 0x259E: mask = (1 << 1) | (1 << 2)
		case 0x259F: mask = (1 << 1) | (1 << 2) | (1 << 3)
		}
		if mask & (1 << 0) != 0 {
			push_block_quad(r, x, y, half_w, half_h, fg, 1, solid_uv)
		}
		if mask & (1 << 1) != 0 {
			push_block_quad(r, x + half_w, y, half_w, half_h, fg, 1, solid_uv)
		}
		if mask & (1 << 2) != 0 {
			push_block_quad(r, x, y + half_h, half_w, half_h, fg, 1, solid_uv)
		}
		if mask & (1 << 3) != 0 {
			push_block_quad(r, x + half_w, y + half_h, half_w, half_h, fg, 1, solid_uv)
		}
	}
}

@(private = "file")
load_path :: proc(path: string) -> (data: []u8, ok: bool) {
	d, err := os.read_entire_file(path, context.allocator)
	return d, err == nil
}

// load_file finds a shader next to the working tree, in DOGGY_SHADERS, or in
// the installed share directory relative to the executable.
@(private = "file")
load_file :: proc(name: string) -> (data: []u8, ok: bool) {
	if env := sys.get_env("DOGGY_SHADERS"); len(env) > 0 {
		path := fmt.aprintf("%s/%s", env, name)
		d, found := load_path(path)
		delete(path)
		if found {
			return d, true
		}
	}
	if d, found := load_path(name); found {
		return d, true
	}
	for prefix in ([2]string{"shaders/", "../shaders/"}) {
		path := strings.concatenate({prefix, name})
		d, found := load_path(path)
		delete(path)
		if found {
			return d, true
		}
	}
	exe_buf: [4096]u8
	if n := sys.readlink("/proc/self/exe", rawptr(&exe_buf[0]), uint(len(exe_buf) - 1)); n > 0 {
		exe := string(exe_buf[:int(n)])
		slash := -1
		for i in 0 ..< len(exe) {
			if exe[i] == '/' {
				slash = i
			}
		}
		if slash >= 0 {
			path := fmt.aprintf("%s/../share/doggy/shaders/%s", exe[:slash], name)
			d, found := load_path(path)
			delete(path)
			if found {
				return d, true
			}
		}
	}
	for dir in ([2]string{"/usr/local/share/doggy/shaders", "/usr/share/doggy/shaders"}) {
		path := fmt.aprintf("%s/%s", dir, name)
		d, found := load_path(path)
		delete(path)
		if found {
			return d, true
		}
	}
	return nil, false
}

@(private = "file")
log_string :: proc(buf: []u8) -> string {
	n := 0
	for n < len(buf) && buf[n] != 0 {
		n += 1
	}
	return strings.clone(string(buf[:n]))
}

@(private = "file")
compile_shader :: proc(kind: u32, src: []u8) -> (shader: u32, log: string) {
	shader = gl.CreateShader(kind)
	cstr := strings.clone_to_cstring(string(src))
	defer delete(cstr)
	ptr := cstr
	gl.ShaderSource(shader, 1, &ptr, nil)
	gl.CompileShader(shader)
	status: i32
	gl.GetShaderiv(shader, gl.COMPILE_STATUS, &status)
	if status == 0 {
		buf: [2048]u8
		gl.GetShaderInfoLog(shader, i32(len(buf)), nil, &buf[0])
		log = log_string(buf[:])
		gl.DeleteShader(shader)
		return 0, log
	}
	return shader, ""
}

// renderer_init loads the cell shaders, sets up the instanced vertex array,
// and creates the atlas texture. Requires the current GL context to be
// OpenGL 3.3 or newer.
renderer_init :: proc(r: ^Renderer, font: ^Font, atlas: ^Atlas) -> (ok: bool, err: string) {
	r^ = {}
	r.font = font
	r.atlas = atlas

	vs_src, vs_ok := load_file("cell.vert")
	if !vs_ok {
		return false, "cannot read shaders/cell.vert"
	}
	defer delete(vs_src)
	fs_src, fs_ok := load_file("cell.frag")
	if !fs_ok {
		return false, "cannot read shaders/cell.frag"
	}
	defer delete(fs_src)
	vs, vs_log := compile_shader(gl.VERTEX_SHADER, vs_src)
	if vs == 0 {
		return false, vs_log
	}
	fs, fs_log := compile_shader(gl.FRAGMENT_SHADER, fs_src)
	if fs == 0 {
		gl.DeleteShader(vs)
		return false, fs_log
	}
	prog := gl.CreateProgram()
	gl.AttachShader(prog, vs)
	gl.AttachShader(prog, fs)
	gl.LinkProgram(prog)
	status: i32
	gl.GetProgramiv(prog, gl.LINK_STATUS, &status)
	if status == 0 {
		buf: [2048]u8
		gl.GetProgramInfoLog(prog, i32(len(buf)), nil, &buf[0])
		log := log_string(buf[:])
		gl.DeleteShader(vs)
		gl.DeleteShader(fs)
		gl.DeleteProgram(prog)
		return false, log
	}
	gl.DeleteShader(vs)
	gl.DeleteShader(fs)
	r.prog = prog
	r.u_res = gl.GetUniformLocation(prog, "u_resolution")
	r.u_atlas = gl.GetUniformLocation(prog, "u_atlas")
	r.u_opacity = gl.GetUniformLocation(prog, "u_opacity")

	// Unit quad.
	quad := [8]f32{0, 0, 1, 0, 0, 1, 1, 1}
	gl.GenVertexArrays(1, &r.vao)
	gl.BindVertexArray(r.vao)
	gl.GenBuffers(1, &r.quad_vbo)
	gl.BindBuffer(gl.ARRAY_BUFFER, r.quad_vbo)
	gl.BufferData(gl.ARRAY_BUFFER, size_of(quad), &quad[0], gl.STATIC_DRAW)
	gl.EnableVertexAttribArray(0)
	gl.VertexAttribPointer(0, 2, gl.FLOAT, false, 2 * size_of(f32), 0)

	// Per instance data.
	gl.GenBuffers(1, &r.inst_vbo)
	gl.BindBuffer(gl.ARRAY_BUFFER, r.inst_vbo)
	stride := i32(size_of(Instance))
	offsets := [4]uintptr{
		offset_of(Instance, pos),
		offset_of(Instance, size),
		offset_of(Instance, color),
		offset_of(Instance, uv),
	}
	sizes := [4]i32{2, 2, 4, 4}
	for i in 0 ..< 4 {
		loc := u32(1 + i)
		gl.EnableVertexAttribArray(loc)
		gl.VertexAttribPointer(loc, sizes[i], gl.FLOAT, false, stride, offsets[i])
		gl.VertexAttribDivisor(loc, 1)
	}

	gl.Enable(gl.BLEND)
	// RGB uses premultiplied alpha. The destination alpha stays at the clear
	// value so every pixel shares the window opacity on Wayland.
	gl.BlendFuncSeparate(gl.ONE, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE)

	if !renderer_bind_atlas(r, atlas) {
		renderer_destroy(r)
		return false, "failed to create atlas texture"
	}
	r.loaded = true
	return true, ""
}

// renderer_bind_atlas creates a GL_R8 texture for atlas and uploads its
// bitmap. Call again after atlas_clear/atlas_init with a new font size.
renderer_bind_atlas :: proc(r: ^Renderer, atlas: ^Atlas) -> bool {
	if atlas == nil || len(atlas.data) == 0 || atlas.size <= 0 {
		return false
	}
	r.atlas = atlas
	if atlas.atlas_tex == 0 {
		gl.GenTextures(1, &atlas.atlas_tex)
	}
	r.atlas_tex = atlas.atlas_tex
	gl.BindTexture(gl.TEXTURE_2D, r.atlas_tex)
	gl.PixelStorei(gl.UNPACK_ALIGNMENT, 1)
	gl.TexParameteri(gl.TEXTURE_2D, 0x2801, gl.LINEAR) // GL_TEXTURE_MIN_FILTER
	gl.TexParameteri(gl.TEXTURE_2D, 0x2800, gl.LINEAR) // GL_TEXTURE_MAG_FILTER
	gl.TexParameteri(gl.TEXTURE_2D, 0x2802, gl.CLAMP_TO_EDGE) // WRAP_S
	gl.TexParameteri(gl.TEXTURE_2D, 0x2803, gl.CLAMP_TO_EDGE) // WRAP_T
	gl.TexImage2D(
		gl.TEXTURE_2D, 0, gl.R8,
		atlas.size, atlas.size, 0,
		gl.RED, gl.UNSIGNED_BYTE, raw_data(atlas.data),
	)
	atlas.dirty = false
	atlas.full_dirty = false
	for i in 0 ..< len(r.row_cache) {
		r.row_cache[i].valid = false
	}
	return true
}

@(private = "file")
upload_atlas :: proc(r: ^Renderer) {
	a := r.atlas
	if a == nil || !a.dirty || a.atlas_tex == 0 || len(a.data) == 0 {
		return
	}
	gl.BindTexture(gl.TEXTURE_2D, a.atlas_tex)
	gl.PixelStorei(gl.UNPACK_ALIGNMENT, 1)
	if a.full_dirty {
		gl.TexSubImage2D(
			gl.TEXTURE_2D, 0, 0, 0, a.size, a.size,
			gl.RED, gl.UNSIGNED_BYTE, raw_data(a.data),
		)
		a.full_dirty = false
	} else {
		y0 := clamp(a.dirty_y0, 0, a.size - 1)
		y1 := clamp(a.dirty_y1, y0 + 1, a.size)
		h := y1 - y0
		ptr := &a.data[int(y0) * int(a.size)]
		gl.TexSubImage2D(
			gl.TEXTURE_2D, 0, 0, y0, a.size, h,
			gl.RED, gl.UNSIGNED_BYTE, ptr,
		)
	}
	a.dirty = false
}

@(private = "file")
cell_at :: proc(line: []grid.Cell, x: int) -> grid.Cell {
	if x < 0 || x >= len(line) {
		return grid.DEFAULT_CELL
	}
	return line[x]
}

@(private = "file")
face_for_style :: proc(style: u16) -> u8 {
	bold := (style & grid.ST_BOLD) != 0
	italic := (style & grid.ST_ITALIC) != 0
	switch {
	case bold && italic:
		return u8(Face_Index.BoldItalic)
	case bold:
		return u8(Face_Index.Bold)
	case italic:
		return u8(Face_Index.Italic)
	}
	return u8(Face_Index.Regular)
}

@(private = "file")
row_hash :: proc(line: []grid.Cell, cols: int) -> u64 {
	h: u64 = 1469598103934665603
	for x in 0 ..< cols {
		c := cell_at(line, x)
		h = (h ~ u64(c.cp)) * 1099511628211
		h = (h ~ u64(c.fg)) * 1099511628211
		h = (h ~ u64(c.bg)) * 1099511628211
		h = (h ~ u64(c.style)) * 1099511628211
		h = (h ~ u64(c.width)) * 1099511628211
	}
	return h
}

@(private = "file")
reshape_row :: proc(r: ^Renderer, cache: ^Row_Cache, line: []grid.Cell, cols: int, cell_w: f32) {
	clear(&cache.glyphs)
	if r.font == nil || !r.font.valid {
		return
	}
	x := 0
	for x < cols {
		c0 := cell_at(line, x)
		if c0.width == 0 {
			x += 1
			continue
		}
		if c0.cp == 0 || c0.cp < 0x20 || is_block_element(c0.cp) {
			x += 1
			continue
		}
		face := face_for_style(c0.style)
		run_fg := c0.fg
		run_start := x
		clear(&r.run_cps)
		clear(&r.run_cols)
		for x < cols {
			c := cell_at(line, x)
			if c.width == 0 {
				x += 1
				continue
			}
			if c.cp == 0 || c.cp < 0x20 || is_block_element(c.cp) {
				break
			}
			if face_for_style(c.style) != face || c.fg != run_fg {
				break
			}
			append(&r.run_cps, c.cp)
			append(&r.run_cols, x)
			x += 1
		}
		if len(r.run_cps) == 0 {
			continue
		}
		font_shape(r.font, face, r.run_cps[:], &r.shape_out)
		pen := f32(run_start) * cell_w
		for sg in r.shape_out {
			col_idx := run_start
			if int(sg.cluster) < len(r.run_cols) {
				col_idx = r.run_cols[int(sg.cluster)]
			}
			gface := face
			gglyph := sg.glyph
			if gglyph == 0 && int(sg.cluster) < len(r.run_cps) {
				cp := r.run_cps[int(sg.cluster)]
				slot := font_fallback_face(r.font, cp)
				if slot != 0 {
					if ff := font_face_at(r.font, slot); ff != nil && ff.ft != nil {
						if gid := ft_get_char_index(ff.ft, u64(cp)); gid != 0 {
							gface = slot
							gglyph = gid
						}
					}
				}
			}
			append(&cache.glyphs, Row_Glyph{
				face   = gface,
				glyph  = gglyph,
				x      = pen + sg.x_offset,
				cell_x = i32(col_idx),
			})
			pen += sg.x_advance
		}
	}
}

@(private = "file")
selection_contains :: proc(sel: Selection, line: int, x: int) -> bool {
	if !sel.active {
		return false
	}
	if line < sel.start_line || line > sel.end_line {
		return false
	}
	if sel.start_line == sel.end_line {
		return line == sel.start_line && x >= sel.start_col && x < sel.end_col
	}
	if line == sel.start_line {
		return x >= sel.start_col
	}
	if line == sel.end_line {
		return x < sel.end_col
	}
	return true
}

@(private = "file")
mark_kind :: proc(frame: ^Frame, line: int, x: int) -> int {
	// 0 none, 1 match, 2 current match
	for m, i in frame.marks {
		if m.line == line && x >= m.start && x < m.end {
			if i == frame.current_mark {
				return 2
			}
			return 1
		}
	}
	return 0
}

@(private = "file")
dim_toward :: proc(fg, bg: u32) -> u32 {
	fr := i32((fg >> 16) & 0xFF)
	fgc := i32((fg >> 8) & 0xFF)
	fb := i32(fg & 0xFF)
	br := i32((bg >> 16) & 0xFF)
	bgc := i32((bg >> 8) & 0xFF)
	bb := i32(bg & 0xFF)
	r := u32(fr + (br - fr) * 45 / 100)
	g := u32(fgc + (bgc - fgc) * 45 / 100)
	b := u32(fb + (bb - fb) * 45 / 100)
	return 0xFF000000 | (r << 16) | (g << 8) | b
}

@(private = "file")
resolve_fg_bg :: proc(
	frame: ^Frame,
	cell: grid.Cell,
	line: int,
	x: int,
	reverse_cursor: bool,
) -> (fg: u32, bg: u32) {
	fg = cell.fg if cell.fg != 0 else frame.default_fg
	bg = cell.bg if cell.bg != 0 else frame.default_bg
	if (cell.style & grid.ST_INVERT) != 0 {
		fg, bg = bg, fg
	}
	if (cell.style & grid.ST_FAINT) != 0 && (cell.style & grid.ST_BOLD) == 0 {
		fg = dim_toward(fg, bg)
	}
	mk := mark_kind(frame, line, x)
	if mk > 0 {
		bg = MARK_CURRENT_BG if mk == 2 else MARK_BG
		fg = MARK_FG
	}
	if selection_contains(frame.selection, line, x) {
		bg = frame.selection_bg
		fg = frame.selection_fg
	}
	if reverse_cursor && frame.cursor_visible && frame.cursor_style <= 2 &&
	   x == frame.cursor_x && (line == frame.line_offset + frame.cursor_y) {
		bg = frame.cursor_color
		fg = frame.default_bg
	}
	return
}

// renderer_render draws one frame. All geometry is issued as a single
// instanced draw call after the instance buffer and atlas are updated.
renderer_render :: proc(r: ^Renderer, frame: ^Frame) {
	if !r.loaded || r.atlas == nil || r.font == nil {
		return
	}
	w := max(frame.width_px, 1)
	h := max(frame.height_px, 1)
	r.vp_w = f32(w)
	r.vp_h = f32(h)
	gl.Viewport(0, 0, w, h)
	opacity := clamp(frame.opacity, 0.0, 1.0)
	gl.ClearColor(0.0, 0.0, 0.0, opacity)
	gl.Clear(gl.COLOR_BUFFER_BIT)

	clear(&r.instances)
	solid_u, solid_v := atlas_solid_uv(r.atlas)
	solid_uv := [4]f32{solid_u, solid_v, solid_u, solid_v}
	cw := frame.cell_w
	ch := frame.cell_h
	font_baseline := r.font.baseline

	// Default background quad. The clear colour is transparent black so the
	// buffer alpha equals the window opacity everywhere.
	push_quad(r, {0, 0}, {f32(w), f32(h)}, color_f4(frame.default_bg), solid_uv)

	// Keep one row cache slot per visible row.
	if len(r.row_cache) != frame.rows {
		if frame.rows < len(r.row_cache) {
			for i in frame.rows ..< len(r.row_cache) {
				delete(r.row_cache[i].glyphs)
			}
		}
		resize(&r.row_cache, frame.rows)
		for i in 0 ..< len(r.row_cache) {
			r.row_cache[i].valid = false
		}
	}

	// Pass 1: backgrounds, cursor blocks, selection, search marks.
	for y in 0 ..< frame.rows {
		line: []grid.Cell
		if y < len(frame.lines) {
			line = frame.lines[y]
		}
		global_line := frame.line_offset + y
		y_px := frame.origin_y + f32(y) * ch
		for x in 0 ..< frame.cols {
			cell := cell_at(line, x)
			_, bg := resolve_fg_bg(frame, cell, global_line, x, true)
			if bg != frame.default_bg {
				push_quad(
					r,
					{frame.origin_x + f32(x) * cw, y_px},
					{cw, ch},
					color_f4(bg),
					solid_uv,
				)
			}
			// Underline / bar cursor styles.
			if frame.cursor_visible && y == frame.cursor_y && x == frame.cursor_x && frame.cursor_style >= 3 {
				cx := frame.origin_x + f32(x) * cw
				if frame.cursor_style == 3 || frame.cursor_style == 4 {
					th := f32(max(i32(ch * 0.12), 2))
					push_quad(r, {cx, y_px + ch - th}, {cw, th}, color_f4(frame.cursor_color), solid_uv)
				} else {
					bw := f32(max(i32(cw * 0.15), 2))
					push_quad(r, {cx, y_px}, {bw, ch}, color_f4(frame.cursor_color), solid_uv)
				}
			}
		}
	}

	// Pass 2: decorations and glyphs.
	for y in 0 ..< frame.rows {
		line: []grid.Cell
		if y < len(frame.lines) {
			line = frame.lines[y]
		}
		global_line := frame.line_offset + y
		y_px := frame.origin_y + f32(y) * ch

		// Decorations.
		for x in 0 ..< frame.cols {
			cell := cell_at(line, x)
			if cell.width == 0 {
				continue
			}
			style := cell.style
			if style == 0 {
				continue
			}
			need_dec := (style & (grid.ST_UNDERLINE | grid.ST_STRIKE | grid.ST_OVERLINE)) != 0
			if !need_dec {
				continue
			}
			fg, _ := resolve_fg_bg(frame, cell, global_line, x, true)
			total_w := cw * 2.0 if cell.width == 2 else cw
			x_px := frame.origin_x + f32(x) * cw
			if (style & grid.ST_UNDERLINE) != 0 {
				ul_style := (style >> u16(grid.ST_UL_SHIFT)) & 7
				th := f32(2) if ul_style == 1 else f32(1)
				uy := y_px + font_baseline + ch * 0.10
				if uy + th > y_px + ch {
					uy = y_px + ch - th
				}
				push_quad(r, {x_px, uy}, {total_w, th}, color_f4(fg), solid_uv)
				if ul_style == 1 {
					push_quad(r, {x_px, uy + th + 1}, {total_w, th}, color_f4(fg), solid_uv)
				} else if ul_style == 2 {
					// Curly underline approximated with two offset segments.
					seg := total_w / 2.0
					push_quad(r, {x_px, uy - 1}, {seg, th}, color_f4(fg), solid_uv)
					push_quad(r, {x_px + seg, uy + 1}, {seg, th}, color_f4(fg), solid_uv)
				} else if ul_style == 3 {
					// Dotted underline.
					n_dots := int(total_w / 3.0)
					for i in 0 ..< max(n_dots, 1) {
						push_quad(r, {x_px + f32(i) * 3.0 + 0.5, uy}, {1.5, th}, color_f4(fg), solid_uv)
					}
				} else if ul_style == 4 {
					// Dashed underline.
					n_dash := int(total_w / 6.0)
					for i in 0 ..< max(n_dash, 1) {
						push_quad(r, {x_px + f32(i) * 6.0, uy}, {4.0, th}, color_f4(fg), solid_uv)
					}
				}
			}
			if (style & grid.ST_STRIKE) != 0 {
				sy := y_px + font_baseline - ch * 0.30
				push_quad(r, {x_px, sy}, {total_w, f32(1)}, color_f4(fg), solid_uv)
			}
			if (style & grid.ST_OVERLINE) != 0 {
				push_quad(r, {x_px, y_px + 1}, {total_w, f32(1)}, color_f4(fg), solid_uv)
			}
		}

		// Block elements are drawn as exact cell geometry.
		for x in 0 ..< frame.cols {
			cell := cell_at(line, x)
			if cell.width == 0 || !is_block_element(cell.cp) || (cell.style & grid.ST_INVISIBLE) != 0 {
				continue
			}
			fg, _ := resolve_fg_bg(frame, cell, global_line, x, true)
			total_w := cw * 2.0 if cell.width == 2 else cw
			emit_block_element(r, cell.cp, frame.origin_x + f32(x) * cw, y_px, total_w, ch, fg, solid_uv)
		}

		// Shaped glyphs (cached by row content).
		cache := &r.row_cache[y]
		hash := row_hash(line, frame.cols)
		if !cache.valid || cache.hash != hash {
			reshape_row(r, cache, line, frame.cols, cw)
			cache.hash = hash
			cache.valid = true
		}
		for rg in cache.glyphs {
			cell_x := clamp(int(rg.cell_x), 0, frame.cols - 1)
			cell := cell_at(line, cell_x)
			if (cell.style & grid.ST_INVISIBLE) != 0 {
				continue
			}
			fg, _ := resolve_fg_bg(frame, cell, global_line, cell_x, true)
			g, gok := atlas_get(r.atlas, rg.face, rg.glyph)
			if !gok || !g.present || g.width <= 0 || g.height <= 0 {
				continue
			}
			pos := [2]f32{
				frame.origin_x + rg.x + g.bearing_x,
				y_px + font_baseline - g.bearing_y,
			}
			push_quad(r, pos, {g.width, g.height}, color_f4(fg), {g.u0, g.v0, g.u1, g.v1})
		}
	}

	// Scrollback indicator: a thin thumb over the right edge while the
	// viewport is scrolled into history.
	if frame.scroll_total > 0 && frame.scroll_offset > 0 && frame.rows > 0 {
		track_x := frame.origin_x + f32(frame.cols) * cw - 3.0
		track_y := frame.origin_y
		track_h := f32(frame.rows) * ch
		view_frac := f32(frame.rows) / f32(frame.scroll_total + frame.rows)
		thumb_h := max(track_h * view_frac, 24.0)
		off_frac := clamp(f32(frame.scroll_offset) / f32(frame.scroll_total), 0.0, 1.0)
		thumb_y := track_y + (track_h - thumb_h) * (1.0 - off_frac)
		push_quad(r, {track_x - 2.0, track_y}, {7.0, track_h}, {0.0, 0.0, 0.0, 0.22}, solid_uv)
		push_quad(r, {track_x, thumb_y}, {3.0, thumb_h}, color_f4(frame.cursor_color), solid_uv)
	}

	// Overlays: UI text boxes drawn above the grid.
	for ov in frame.overlays {
		if ov.width <= 0 || ov.row < 0 || ov.row >= frame.rows || ov.col < 0 {
			continue
		}
		box_x := frame.origin_x + f32(ov.col) * cw
		box_y := frame.origin_y + f32(ov.row) * ch
		box_w := f32(min(ov.width, frame.cols - ov.col)) * cw
		push_quad(r, {box_x, box_y}, {box_w, ch}, color_f4(ov.bg), solid_uv)
		// Decode UTF-8 to code points and shape as a single regular run.
		clear(&r.run_cps)
		count := min(ov.count, len(ov.text))
		i := 0
		for i < count {
			b := ov.text[i]
			cp: u32
			if b < 0x80 {
				cp = u32(b)
				i += 1
			} else if (b & 0xE0) == 0xC0 && i + 1 < count {
				cp = (u32(b & 0x1F) << 6) | u32(ov.text[i + 1] & 0x3F)
				i += 2
			} else if (b & 0xF0) == 0xE0 && i + 2 < count {
				cp = (u32(b & 0x0F) << 12) | (u32(ov.text[i + 1] & 0x3F) << 6) | u32(ov.text[i + 2] & 0x3F)
				i += 3
			} else if (b & 0xF8) == 0xF0 && i + 3 < count {
				cp = (u32(b & 0x07) << 18) | (u32(ov.text[i + 1] & 0x3F) << 12) | (u32(ov.text[i + 2] & 0x3F) << 6) | u32(ov.text[i + 3] & 0x3F)
				i += 4
			} else {
				cp = 0xFFFD
				i += 1
			}
			append(&r.run_cps, cp)
		}
		font_shape(r.font, 0, r.run_cps[:], &r.shape_out)
		pen := box_x + 3.0
		limit := box_x + box_w - 2.0
		for sg in r.shape_out {
			if pen > limit {
				break
			}
			gface: u8 = 0
			gglyph := sg.glyph
			if gglyph == 0 && int(sg.cluster) < len(r.run_cps) {
				cp := r.run_cps[int(sg.cluster)]
				slot := font_fallback_face(r.font, cp)
				if slot != 0 {
					if ff := font_face_at(r.font, slot); ff != nil && ff.ft != nil {
						if gid := ft_get_char_index(ff.ft, u64(cp)); gid != 0 {
							gface = slot
							gglyph = gid
						}
					}
				}
			}
			g, gok := atlas_get(r.atlas, gface, gglyph)
			if gok && g.present && g.width > 0 && g.height > 0 {
				pos := [2]f32{pen + sg.x_offset + g.bearing_x, box_y + font_baseline - g.bearing_y}
				push_quad(r, pos, {g.width, g.height}, color_f4(ov.fg), {g.u0, g.v0, g.u1, g.v1})
			}
			pen += sg.x_advance
		}
	}

	upload_atlas(r)

	if len(r.instances) == 0 {
		return
	}
	gl.UseProgram(r.prog)
	gl.Uniform2f(r.u_res, r.vp_w, r.vp_h)
	gl.Uniform1i(r.u_atlas, 0)
	gl.Uniform1f(r.u_opacity, opacity)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, r.atlas_tex)
	gl.BindVertexArray(r.vao)
	gl.BindBuffer(gl.ARRAY_BUFFER, r.inst_vbo)
	gl.BufferData(
		gl.ARRAY_BUFFER,
		len(r.instances) * size_of(Instance),
		raw_data(r.instances),
		gl.DYNAMIC_DRAW,
	)
	gl.DrawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, i32(len(r.instances)))
}

// renderer_destroy deletes GL objects owned by the renderer. Must be called
// with the context still current.
renderer_destroy :: proc(r: ^Renderer) {
	if r.atlas != nil && r.atlas.atlas_tex != 0 {
		gl.DeleteTextures(1, &r.atlas.atlas_tex)
		r.atlas.atlas_tex = 0
	}
	if r.inst_vbo != 0 {
		gl.DeleteBuffers(1, &r.inst_vbo)
	}
	if r.quad_vbo != 0 {
		gl.DeleteBuffers(1, &r.quad_vbo)
	}
	if r.vao != 0 {
		gl.DeleteVertexArrays(1, &r.vao)
	}
	if r.prog != 0 {
		gl.DeleteProgram(r.prog)
	}
	for i in 0 ..< len(r.row_cache) {
		delete(r.row_cache[i].glyphs)
	}
	delete(r.row_cache)
	delete(r.instances)
	delete(r.shape_out)
	delete(r.run_cps)
	delete(r.run_cols)
	r.loaded = false
}
