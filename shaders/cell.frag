#version 330 core
// Samples the glyph atlas coverage channel. Solid rectangles point at the
// reserved white texel so backgrounds and text share one pipeline.

uniform sampler2D u_atlas;
uniform float u_opacity;

in vec2 v_uv;
in vec4 v_color;

out vec4 frag_color;

void main() {
	float coverage = texture(u_atlas, v_uv).r;
	// Slightly raise mid coverage: sRGB compositing of raw glyph coverage
	// makes antialiased strokes look thinner than the font design.
	coverage = pow(coverage, 0.8);
	float a = v_color.a * coverage;
	// Premultiplied RGB so translucent Wayland buffers composite correctly;
	// u_opacity scales the whole window including the clear colour alpha.
	frag_color = vec4(v_color.rgb * u_opacity * a, a);
}
