shader_type spatial;
render_mode cull_back;
// Showroom floor: dark polished resin with a soft mottle, inset panel seams,
// the overhead softboxes caught as long blurred streaks (the Mobile renderer
// has no screen-space reflections), a brushed inner apron round the
// turntable with a thin red inlay, all falling off into the dark.
varying vec3 wp;
void vertex() {
	wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
void fragment() {
	float r = length(wp.xz);
	float fade = 1.0 - smoothstep(6.0, 15.0, r);
	// Resin: graphite with a slow cloudy mottle and a fine grain.
	float m = vnoise(wp.xz * 0.35) * 0.6 + vnoise(wp.xz * 1.3) * 0.3 + vnoise(wp.xz * 9.0) * 0.1;
	vec3 base = vec3(0.016, 0.017, 0.020) * (0.75 + 0.5 * m);
	// Inset panels (3.2 m), seams dark with a faint lit lip.
	vec2 g = abs(fract(wp.xz / 3.2 + 0.5) - 0.5) * 3.2;
	float d = min(g.x, g.y);
	float seam = 1.0 - smoothstep(0.006, 0.02, d);
	float lip = smoothstep(0.02, 0.03, d) * (1.0 - smoothstep(0.03, 0.05, d));
	float apron_r = 5.4;
	float in_apron = 1.0 - smoothstep(apron_r - 0.02, apron_r + 0.02, r);
	base = mix(base, base * 0.25, seam * (1.0 - in_apron));
	base += vec3(0.03) * lip * fade * (1.0 - in_apron);
	// The apron: brushed dark steel in rings round the turntable.
	float brush = vnoise(vec2(atan(wp.z, wp.x) * 40.0, r * 60.0));
	vec3 apron = vec3(0.028, 0.029, 0.033) * (0.85 + 0.3 * brush);
	base = mix(base, apron, in_apron);
	// A thin red inlay at the apron's edge, and a silver hairline inside it.
	float inlay = 1.0 - smoothstep(0.0, 0.025, abs(r - apron_r));
	float hair = 1.0 - smoothstep(0.0, 0.012, abs(r - (apron_r - 0.22)));
	ALBEDO = base;
	EMISSION = vec3(0.93, 0.04, 0.06) * inlay * 1.4 + vec3(0.5) * hair * 0.25;
	// Softbox streaks: where the floor mirrors the two overhead strips.
	vec3 vd = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);   // fragment -> eye
	vec3 rd = reflect(-vd, vec3(0.0, 1.0, 0.0));
	float lat = asin(clamp(rd.y, -1.0, 1.0));
	float sx = rd.x / max(length(rd.xz), 1e-3);
	float blur = mix(0.008, 0.04, smoothstep(2.0, 12.0, r));
	float strip = smoothstep(0.035 + blur, 0.035 - blur * 0.5, min(abs(sx - 0.35), abs(sx + 0.35)));
	strip *= smoothstep(0.06, 0.22, lat) * (1.0 - smoothstep(0.7, 1.1, lat));
	EMISSION += vec3(0.2, 0.21, 0.23) * strip * fade * (0.35 + 0.65 * (1.0 - seam)) * mix(1.0, 0.55, in_apron);
	ROUGHNESS = mix(mix(0.12, 0.45, smoothstep(4.0, 14.0, r)), 0.3, in_apron) + m * 0.08;
	METALLIC = in_apron * 0.6;
	SPECULAR = 0.6;
}
