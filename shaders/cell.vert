#version 330 core
// Instanced quad shader shared by cell backgrounds, cursor, selection,
// search highlights, and glyph quads. All geometry is drawn in one instanced
// draw call.

layout(location = 0) in vec2 a_vertex; // unit quad 0..1
layout(location = 1) in vec2 a_pos;    // top left corner in pixels
layout(location = 2) in vec2 a_size;   // quad size in pixels
layout(location = 3) in vec4 a_color;  // rgba
layout(location = 4) in vec4 a_uv;     // atlas rect (xy = min, zw = max)

uniform vec2 u_resolution;

out vec2 v_uv;
out vec4 v_color;

void main() {
	vec2 p = a_pos + a_vertex * a_size;
	vec2 ndc = vec2((p.x / u_resolution.x) * 2.0 - 1.0,
	                1.0 - (p.y / u_resolution.y) * 2.0);
	gl_Position = vec4(ndc, 0.0, 1.0);
	v_uv = mix(a_uv.xy, a_uv.zw, a_vertex);
	v_color = a_color;
}
