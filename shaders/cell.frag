#version 330 core
// Samples the glyph atlas coverage channel. Solid rectangles point at the
// reserved white texel so backgrounds and text share one pipeline.

uniform sampler2D u_atlas;

in vec2 v_uv;
in vec4 v_color;

out vec4 frag_color;

void main() {
	float coverage = texture(u_atlas, v_uv).r;
	frag_color = vec4(v_color.rgb, v_color.a * coverage);
}
