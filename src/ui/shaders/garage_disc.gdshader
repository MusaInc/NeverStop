shader_type spatial;
// Turntable: machined graphite with fine concentric grooves (they catch
// the light as it turns), a polished bevel ring and a darker hub plate.
varying vec3 lp;
void vertex() {
	lp = VERTEX;
}
float hash(float x) { return fract(sin(x * 91.7) * 43758.5453); }
void fragment() {
	float r = length(lp.xz) / 4.3;   // 0 centre .. 1 rim (mesh radius 4.3)
	float groove = 0.5 + 0.5 * sin(r * 520.0);
	float band = hash(floor(r * 40.0));
	vec3 base = vec3(0.034, 0.036, 0.041) * (0.9 + 0.2 * band);
	float bevel = smoothstep(0.93, 0.95, r);
	float hub = 1.0 - smoothstep(0.30, 0.305, r);
	float hub_line = 1.0 - smoothstep(0.0, 0.004, abs(r - 0.305));
	base = mix(base, vec3(0.06, 0.062, 0.068), bevel);
	base = mix(base, vec3(0.022, 0.023, 0.026), hub);
	ALBEDO = base + vec3(0.05) * hub_line;
	METALLIC = mix(0.55, 0.85, bevel);
	ROUGHNESS = mix(0.18 + groove * 0.14, 0.1, bevel);
	ROUGHNESS = mix(ROUGHNESS, 0.35, hub);
	SPECULAR = 0.55;
}
