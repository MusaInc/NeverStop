shader_type spatial;
// NOS exhaust flame: a cone pointing back from the tip. White-blue core at
// the pipe, violet-blue body, orange flicker at the tail; additive, so it
// glows at night and still reads by day. `power` 0..1 from CarVisual.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;
uniform float power = 0.0;
uniform float seed = 0.0;
uniform float len_m = 0.7;
varying float h;

void vertex() {
	// CylinderMesh along Y, base (r>0) at -len/2, tip at +len/2.
	h = clamp(VERTEX.y / len_m + 0.5, 0.0, 1.0);
	float w = sin(TIME * 47.0 + seed * 7.0 + h * 9.0) * 0.5 + sin(TIME * 31.0 + seed * 3.0) * 0.5;
	VERTEX.xz *= 1.0 + 0.18 * w * h;
}

float hash(float n) { return fract(sin(n) * 43758.5453); }

void fragment() {
	float edge = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float core = 0.35 + 0.65 * pow(edge, 1.2);
	float flick = 0.75 + 0.25 * hash(floor(TIME * 40.0) + seed * 13.0);
	vec3 c_core = vec3(0.85, 0.92, 1.0);
	vec3 c_mid = vec3(0.25, 0.42, 1.0);
	vec3 c_tail = vec3(1.0, 0.45, 0.12);
	vec3 c = mix(c_core, c_mid, smoothstep(0.0, 0.35, h));
	c = mix(c, c_tail, smoothstep(0.55, 1.0, h) * 0.7);
	float a = (1.0 - smoothstep(0.35, 1.0, h)) * core * power * flick;
	ALBEDO = c * a * 3.0;
}
