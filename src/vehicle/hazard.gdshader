shader_type spatial;
// Yellow/black hazard chevrons in the piece's own space (Workshop kit: plough
// lip, hopper band, mine cross). Symmetric about x = 0 so they point up.
uniform vec4 col_a : source_color = vec4(0.95, 0.66, 0.04, 1.0);
uniform vec4 col_b : source_color = vec4(0.025, 0.025, 0.03, 1.0);
uniform float width = 0.07;
uniform float glow = 0.12;
varying vec3 lp;

void vertex() {
	lp = VERTEX;
}

void fragment() {
	float s = (abs(lp.x) + lp.y + lp.z * 0.3) / (2.0 * width);
	float f = fract(s);
	float aa = clamp(fwidth(s) * 1.5, 0.001, 0.25);
	float t = smoothstep(0.5 - aa, 0.5 + aa, f) * (1.0 - smoothstep(1.0 - aa, 1.0, f)) + (1.0 - smoothstep(0.0, aa, f));
	t = clamp(t, 0.0, 1.0);
	vec3 c = mix(col_a.rgb, col_b.rgb, t);
	ALBEDO = c;
	ROUGHNESS = mix(0.45, 0.7, t);
	METALLIC = 0.05;
	EMISSION = col_a.rgb * glow * (1.0 - t);
}
