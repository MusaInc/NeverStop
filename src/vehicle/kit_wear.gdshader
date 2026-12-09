// Workshop kit wear (KitDamage): soot, scorch and bright scratches through
// the powder coat, drawn over a kit piece as it takes hits. One shared
// material; how worn each piece is comes from its instance uniform.
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back;

instance uniform float wear = 0.0;
varying vec3 lp;

void vertex() {
	lp = VERTEX;
}

float hash3(vec3 p) {
	return fract(sin(dot(p, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
}

float noise3(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = mix(mix(hash3(i), hash3(i + vec3(1, 0, 0)), f.x), mix(hash3(i + vec3(0, 1, 0)), hash3(i + vec3(1, 1, 0)), f.x), f.y);
	float b = mix(mix(hash3(i + vec3(0, 0, 1)), hash3(i + vec3(1, 0, 1)), f.x), mix(hash3(i + vec3(0, 1, 1)), hash3(i + vec3(1, 1, 1)), f.x), f.y);
	return mix(a, b, f.z);
}

void fragment() {
	float w = clamp(wear, 0.0, 1.0);
	// Soot / scorch blotches grow in as the piece wears.
	float blot = noise3(lp * 2.7) * 0.65 + noise3(lp * 7.3) * 0.35;
	float soot = smoothstep(1.0 - w * 0.85, 1.05 - w * 0.6, blot);
	// Scratches: thin wavy streaks, in patches.
	float s = abs(fract(lp.x * 8.0 + lp.z * 3.0 + noise3(lp * 1.9) * 2.4) - 0.5);
	float streak = 1.0 - smoothstep(0.0, 0.035, s);
	float patch = step(1.0 - w * 0.7, noise3(lp * 4.1 + 11.0));
	float scratch = streak * patch;
	ALBEDO = mix(vec3(0.025, 0.022, 0.02), vec3(0.72, 0.71, 0.69), scratch);
	METALLIC = scratch * 0.85;
	ROUGHNESS = mix(0.9, 0.28, scratch);
	ALPHA = clamp(max(soot * 0.82, scratch * 0.9), 0.0, 1.0) * smoothstep(0.03, 0.2, w);
}
