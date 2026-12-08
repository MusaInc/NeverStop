shader_type canvas_item;
// The NS logo's metallic light sweep: a soft diagonal band of light crosses
// the brushed silver, only where the artwork is bright metal (the red slash
// takes a red glint instead). `sweep` runs 0 → 1 per pass; `reveal` wipes
// the logo in left to right on the intro (1 = fully shown).

uniform float sweep = -1.0;           // band position across the logo (0..1, <0 = off)
uniform float width = 0.11;           // band half-width (UV)
uniform float strength = 0.85;
uniform float reveal = 1.0;           // 0..1 wipe-in
uniform float lean = 0.32;            // band slant (matches the logo's italic)
uniform vec4 glint : source_color = vec4(1.0, 1.0, 1.0, 1.0);

void fragment() {
	vec4 c = texture(TEXTURE, UV) * COLOR;
	// Wipe-in edge, slanted like the letters, with a thin red leading edge.
	float x = UV.x + (1.0 - UV.y) * lean * 0.25;
	float edge = reveal * 1.25 - 0.1;
	float shown = smoothstep(edge, edge - 0.06, x);
	float lead = smoothstep(0.035, 0.0, abs(x - edge + 0.03)) * step(0.001, 1.0 - reveal);
	// Highlight band.
	float d = abs(x - sweep * 1.3 + 0.15);
	float band = sweep < 0.0 ? 0.0 : pow(smoothstep(width, 0.0, d), 1.6);
	float metal = smoothstep(0.35, 0.85, dot(c.rgb, vec3(0.33)));
	float redness = clamp(c.r - max(c.g, c.b), 0.0, 1.0);
	vec3 add = glint.rgb * band * strength * metal * (1.0 - redness * 2.0)
		+ vec3(1.0, 0.25, 0.2) * band * strength * redness * 1.4;
	COLOR = vec4(c.rgb + add, c.a * shown);
	COLOR.rgb = mix(COLOR.rgb, vec3(1.0, 0.12, 0.1), lead * 0.85);
	COLOR.a = max(COLOR.a, lead * c.a * 0.9);
}
