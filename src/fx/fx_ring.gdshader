shader_type spatial;
// Ground decals for battle FX on a flat quad: an expanding shockwave ring
// (mode 0), a scorch mark (mode 1), a pulsing mine sensor ring (mode 2).
render_mode unshaded, depth_draw_never, cull_disabled, shadows_disabled;
uniform int mode = 0;
uniform float k = 0.0;          // ring: 0..1 progress; scorch: fade 1..0; sensor: pulse
uniform vec4 tint : source_color = vec4(1.0, 0.85, 0.6, 1.0);

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (mode == 0) {
		float w = 0.08 + 0.1 * k;
		float rr = 0.15 + 0.85 * k;
		float a = smoothstep(w, 0.0, abs(r - rr)) * (1.0 - k);
		ALBEDO = tint.rgb;
		ALPHA = a * tint.a;
	} else if (mode == 1) {
		float n = noise(p * 4.0) * 0.5 + noise(p * 9.0) * 0.3;
		float a = smoothstep(1.0, 0.25, r + n * 0.35) * k;
		ALBEDO = vec3(0.02, 0.018, 0.016);
		ALPHA = a * 0.85;
	} else {
		float ring = smoothstep(0.06, 0.0, abs(r - 0.94));
		float sweep = smoothstep(0.0, 0.94, r) * smoothstep(1.0, 0.9, r) * 0.18;
		float pulse = 0.55 + 0.45 * k;
		ALBEDO = tint.rgb;
		ALPHA = (ring * pulse + sweep * k) * tint.a;
	}
}
