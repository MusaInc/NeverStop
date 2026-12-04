// Facade shader for all procedural buildings. Geometry is plain massing; this
// draws windows, mullions, floor bands, shopfronts and roof gravel from
// world-metre UVs, so detail costs no vertices (mobile-friendly).
//   COLOR.rgb  base tint            COLOR.a  surface kind (see KIND_*)
//   UV         (metres along wall, metres above street)
//   UV2        x: window style 0..7 (+0..1 across a wall face)
//              y: per-building random 0..1 (+ face width in ¼ m steps)
shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// Sky colours (linear) and the sun, set by Atmosphere every frame as the day
// turns; `night` 0..1 lights the windows, `wetness` 0..1 darkens and glosses.
global uniform vec3 sky_top;
global uniform vec3 sky_horizon;
global uniform vec3 sun_dir;
#include "res://src/world/shaders/fake_reflect.gdshaderinc"
global uniform float night;
global uniform float wetness;
uniform sampler2D asph_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform bool pbr_on = false;
uniform sampler2D wall_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D brick_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D metal_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D struct_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
#include "res://src/world/shaders/pbr_detail.gdshaderinc"
uniform vec3 interior_warm : source_color = vec3(1.0, 0.78, 0.48);
uniform float lit_fraction = 0.025;
uniform float lit_strength = 0.35;
uniform float detail_fade_start = 250.0;
uniform float detail_fade_end = 700.0;
// Street graffiti (tools/graffiti/make_atlas.py): 8 x 4 cells of 256 px,
// GRAFFITI_N pieces in reading order, each centred in its cell.
uniform sampler2D graffiti_atlas : source_color, filter_linear_mipmap, repeat_disable;
uniform bool has_graffiti = false;
const float GRAFFITI_N = 27.0;

const float KIND_WALL = 0.0;
const float KIND_TRIM = 1.0;
const float KIND_ROOF = 2.0;
const float KIND_GLASS = 3.0;
const float KIND_SIGN = 4.0;
const float KIND_STONE = 6.0;  // BuildingMesher.KIND_STONE

const float KIND_BRIDGE_ROAD = 7.0;

varying flat float v_kind;
varying vec3 v_world_normal;
varying vec3 v_wpos;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Smooth value noise (weathering patterns; detail range only).
float vnoise_b(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash12(i), hash12(i + vec2(1, 0)), f.x), mix(hash12(i + vec2(0, 1)), hash12(i + vec2(1, 1)), f.x), f.y);
}

// Which quarter a point is in (mirrors CityLayout.district on the island;
// everything west of the strait is Westbank): 0 cbd, 1 midtown,
// 2 waterfront, 3 docks, 4 old town (georgian), 5 Westbank.
float quarter(vec2 p) {
	if (p.x < 30.0) return 5.0;
	if (p.x < 250.0 && p.y > -330.0 && p.y < 260.0) return 2.0;
	if (p.y >= 260.0 && p.x < 560.0) return 3.0;
	if (p.x > 780.0 || p.y < -540.0 || p.y > 520.0) return 4.0;
	if (distance(p, vec2(560.0, -170.0)) < 330.0) return 0.0;
	return 1.0;
}

// How worn a building is, 0 (new, kept up) .. 1 (old, neglected): set by
// its quarter (the financial core is new and maintained, the docks and
// Westbank's older streets the most worn), varied per building, and some
// buildings recently renovated whatever the area.
float building_age(vec2 p, float seed) {
	float q = quarter(p);
	float a = q == 0.0 ? 0.22 : (q == 1.0 ? 0.45 : (q == 2.0 ? 0.42 : (q == 3.0 ? 0.88 : (q == 4.0 ? 0.68 : 0.72))));
	// Softer at the CBD's edge: older stock creeps in towards midtown.
	a = mix(a, 0.35, q == 0.0 ? smoothstep(240.0, 330.0, distance(p, vec2(560.0, -170.0))) : 0.0);
	a = clamp(a + (fract(seed * 17.31 + 0.13) - 0.5) * 0.45, 0.0, 1.0);
	a = fract(seed * 3.91 + 0.7) < 0.18 ? a * 0.45 : a;
	// (2026-11-26, "make all the buildings dirty": nothing in the city is
	// showroom-clean – soot, streaks and splash-back start at 0.42.)
	return mix(0.42, 1.0, a);
}

#include "res://src/world/shaders/mirror_clip.gdshaderinc"

void vertex() {
	mirror_clip_vertex(VERTEX, MODEL_MATRIX, INV_VIEW_MATRIX);
	v_kind = floor(COLOR.a * 8.0 + 0.5);
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

// Returns window mask (1 = glass) and cell id, for a style.
// style: 0 stone office, 1 brick flats, 2 glass curtain, 3 warehouse,
//        4 modern grid, 5 sandstone, 6 dark glass, 7 deco bands
void window_layout(float style, float seed, vec2 uv, float face_origin, float face_w, out float glass, out vec2 cell, out float frame, out vec2 wpos,
		out vec2 whalf, out vec2 csize) {
	vec2 size = vec2(3.0, 3.6);
	vec2 win = vec2(0.55, 0.6);
	if (style == 1.0) { size = vec2(3.2, 3.0); win = vec2(0.42, 0.55); }
	else if (style == 2.0) { size = vec2(1.6, 3.8); win = vec2(0.92, 0.78); }
	else if (style == 3.0) { size = vec2(4.0, 4.4); win = vec2(0.42, 0.5); }
	else if (style == 4.0) { size = vec2(2.6, 3.6); win = vec2(0.7, 0.62); }
	else if (style == 5.0) { size = vec2(3.6, 4.2); win = vec2(0.4, 0.56); }
	else if (style == 6.0) { size = vec2(1.5, 3.7); win = vec2(0.94, 0.9); }
	else if (style == 7.0) { size = vec2(2.2, 3.6); win = vec2(0.5, 0.7); }
	// Each building its own rhythm (constant per building, from its seed):
	// bay width, storey height and window proportions, plus a few distinct
	// patterns, so two towers of one style never share a facade.
	float h1 = fract(seed * 7.13 + 0.17);
	float h2 = fract(seed * 13.71 + 0.43);
	float h3 = fract(seed * 23.37 + 0.61);
	float h4 = fract(seed * 41.93 + 0.29);
	bool curtain = style == 2.0 || style == 6.0;
	if (curtain) {
		size.x *= mix(0.9, 2.1, h1);               // mullion spacing
		size.y *= mix(0.94, 1.1, h2);
		win.y = mix(win.y, 0.62, step(0.55, h3));  // deeper spandrels on some
	} else {
		size.x *= mix(0.82, 1.32, h1);
		size.y *= mix(0.94, 1.1, h2);
		win *= vec2(mix(0.82, 1.16, h3), mix(0.9, 1.12, h2));
		if (style == 4.0 && h4 < 0.4) {
			win = vec2(0.97, mix(0.42, 0.55, h3));  // ribbon windows
		} else if ((style == 0.0 || style == 7.0 || style == 5.0) && h4 < 0.35) {
			win = vec2(mix(0.3, 0.38, h3), 0.78);   // tall narrow windows
		} else if (style == 1.0 && h4 < 0.3) {
			size.x *= 1.45;                          // wide sash pairs
			win.x = 0.6;
		}
	}
	// Snap a complete number of bays between the corner piers. A bay
	// never wraps across a corner or ends as a sliver beside the stonework.
	vec2 pattern = uv;
	if (face_w > 1.0) {
		float corner = min(face_w * 0.16, curtain ? 0.36 : 0.85);
		float span = face_w - 2.0 * corner;
		size.x = span / max(1.0, floor(span / size.x + 0.5));
		pattern.x -= face_origin + corner;
	}
	float sill = curtain ? 0.14 : 0.23;
	// The base course finishes below the first complete window opening.
	if (!curtain && uv.y >= 0.0 && uv.y < size.y) {
		sill = max(sill, 1.04 / size.y);
	}
	float head = min(sill + win.y, 0.90);
	win = min(vec2(win.x, head - sill), vec2(0.97));
	cell = floor(pattern / size);
	vec2 f = fract(pattern / size) - vec2(0.5, 0.5 * (sill + head));
	vec2 edge = abs(f) - win * 0.5;
	vec2 footprint = max(fwidth(pattern / size), vec2(0.001));
	vec2 aa = footprint * 0.65;
	vec2 pane = 1.0 - smoothstep(-aa, aa, edge);
	// Once a pixel spans a bay, converge to that axis's mean glass coverage.
	pane = mix(pane, win, smoothstep(vec2(0.4), vec2(1.0), footprint));
	float in_run = 1.0;
	if (face_w > 1.0) {
		float corner = min(face_w * 0.16, curtain ? 0.36 : 0.85);
		in_run = step(0.0, pattern.x) * step(pattern.x, face_w - 2.0 * corner);
	}
	glass = pane.x * pane.y * in_run;
	wpos = f * size;
	whalf = win * size * 0.5;
	vec2 surround = 1.0 - smoothstep(-aa * 2.0, aa, edge + 0.04);
	frame = surround.x * surround.y * in_run;
	csize = size;
}

// What you see through a window: the room behind it as a box (interior
// mapping). o = point on the glass in the room's frame (x across, y up, from
// the cell centre), d = view ray into the building in the same frame, room =
// (width, height, depth). Back wall with a desk/sofa line and the odd
// picture, side walls, floor and ceiling, darker with depth; lit rooms glow
// from the ceiling.
vec3 room(vec2 o, vec3 d, vec3 rsize, float rnd, float lit, vec3 lamp, float daylight) {
	vec3 lo = vec3(-rsize.x * 0.5, -rsize.y * 0.5, 0.0);
	vec3 hi = vec3(rsize.x * 0.5, rsize.y * 0.5, rsize.z);
	vec3 p0 = vec3(o, 0.0);
	vec3 inv = 1.0 / max(abs(d), vec3(1e-4)) * sign(d + 1e-6);
	vec3 tf = ((step(0.0, d) * hi + (1.0 - step(0.0, d)) * lo) - p0) * inv;
	float t = min(tf.x, min(tf.y, tf.z));
	vec3 h = p0 + d * t;
	vec3 wallc = rnd < 0.3 ? vec3(0.72, 0.7, 0.64) : (rnd < 0.55 ? vec3(0.6, 0.62, 0.63)
		: (rnd < 0.8 ? vec3(0.68, 0.6, 0.5) : vec3(0.56, 0.6, 0.66)));
	vec3 c;
	if (t == tf.z) {
		c = wallc;
		// Furniture line along the back (desks, sofas) and a picture/screen.
		float desk = step(h.y, lo.y + 0.85 + 0.3 * fract(rnd * 7.0));
		c = mix(c, vec3(0.2, 0.18, 0.17) * (0.8 + 0.6 * fract(rnd * 13.0)), desk * 0.85);
		float pic = step(abs(h.x - (fract(rnd * 3.3) - 0.5) * rsize.x * 0.5), 0.45) * step(abs(h.y - 0.25), 0.3);
		c = mix(c, vec3(0.15, 0.2, 0.28) + vec3(fract(rnd * 5.1), fract(rnd * 9.7), 0.3) * 0.3, pic * step(0.5, fract(rnd * 17.0)));
	} else if (t == tf.y) {
		c = d.y > 0.0 ? wallc * 0.96 : mix(wallc * 0.64, vec3(0.26, 0.24, 0.21), 0.46);
		if (d.y > 0.0) {
			// Ceiling light panel.
			float panel = step(abs(h.x), 0.5) * step(abs(h.z - rsize.z * 0.5), 0.6);
			c += lamp * panel * lit * mix(0.32, 2.0, night);
		}
	} else {
		c = wallc * 0.85;
	}
	float depth_k = mix(1.0, 0.45, h.z / rsize.z);
	// Daylight falls off into the room; lamps light it evenly.
	vec3 light = vec3(daylight) * depth_k + lamp * lit * 0.55 * mix(1.0, 0.75, h.z / rsize.z);
	return c * light;
}

// What kind of business a painted shopfront bay is (independent of its sign
// colour): 0 café, 1 convenience, 2 boutique, 3 restaurant, 4 estate agent /
// office, 5 salon, 6 empty unit (whitewashed glass).
int shop_kind(float sid) {
	float k = fract(sid * 13.7 + 0.37);
	return k < 0.18 ? 0 : (k < 0.34 ? 1 : (k < 0.48 ? 2 : (k < 0.62 ? 3 : (k < 0.75 ? 4 : (k < 0.86 ? 5 : 6)))));
}

// Interior of a shop seen through its window (interior mapping, like room()):
// a box room plus one furniture plane (tables / desks / counters at their real
// height), dressed by kind so a street of shops reads as different businesses
// rather than rows of shelving. Shops are lit all day; empty units are not.
vec3 shop_room(vec2 o, vec3 d, vec3 rsize, float sid, vec3 lamp, float daylight) {
	vec3 lo = vec3(-rsize.x * 0.5, -rsize.y * 0.5, 0.0);
	vec3 hi = vec3(rsize.x * 0.5, rsize.y * 0.5, rsize.z);
	vec3 p0 = vec3(o, 0.0);
	vec3 inv = 1.0 / max(abs(d), vec3(1e-4)) * sign(d + 1e-6);
	vec3 tf = ((step(0.0, d) * hi + (1.0 - step(0.0, d)) * lo) - p0) * inv;
	float t = min(tf.x, min(tf.y, tf.z));
	vec3 h = p0 + d * t;
	float fy = h.y - lo.y;  // height above the shop floor
	int kind = shop_kind(sid);
	float v = fract(sid * 4.7);
	vec3 wallc = kind == 0 ? vec3(0.55, 0.42, 0.32) : (kind == 3 ? vec3(0.34, 0.2, 0.15) : (kind == 6 ? vec3(0.62, 0.6, 0.56)
		: (v < 0.5 ? vec3(0.86, 0.85, 0.82) : vec3(0.7, 0.74, 0.76))));
	vec3 c;
	if (t == tf.y) {
		if (d.y > 0.0) {
			c = vec3(0.86, 0.85, 0.83);
			if (kind == 3) {
				// Restaurant: dark ceiling, a warm pendant over each table.
				c = vec3(0.2, 0.15, 0.12);
				vec2 g = fract(h.xz / 1.8) - 0.5;
				c += lamp * (1.0 - smoothstep(0.05, 0.14, length(g))) * 5.0;
			} else if (kind != 6) {
				vec2 g = fract(h.xz / vec2(1.6, 1.8)) - 0.5;
				c += lamp * step(abs(g.x), 0.16) * step(abs(g.y), 0.16) * 4.0;
			}
		} else {
			vec2 tl = floor(h.xz / 0.6);
			c = (kind == 0 || kind == 3) ? vec3(0.36, 0.25, 0.17) * (0.9 + 0.1 * mod(floor(h.x / 0.18), 2.0))
				: (kind == 6 ? vec3(0.45, 0.44, 0.42) * (0.85 + 0.2 * hash12(floor(h.xz * 1.3) + sid))
				: mix(vec3(0.62, 0.6, 0.57), vec3(0.74, 0.72, 0.69), mod(tl.x + tl.y, 2.0)));
		}
	} else {
		float along = t == tf.z ? h.x : h.z;
		bool back = t == tf.z;
		c = wallc;
		if (kind == 0) {
			// Café: counter, dark menu board with chalk lines.
			float counter = step(fy, 1.05) * (back ? 1.0 : 0.0);
			c = mix(c, vec3(0.22, 0.14, 0.09), counter);
			float board = step(abs(fy - 2.35), 0.45) * step(abs(along), rsize.x * 0.3) * (back ? 1.0 : 0.0);
			float chalk = step(0.62, hash12(floor(vec2(along / 0.12, fy / 0.11)) + sid * 31.0)) * step(abs(fy - 2.35), 0.36);
			c = mix(c, mix(vec3(0.08, 0.09, 0.08), vec3(0.85), chalk * 0.7), board);
		} else if (kind == 1) {
			// Convenience: one side a wall of lit fridges; elsewhere low
			// shelving bays (1.2 m uprights) of chunky, muted packs, plain
			// wall above with a category band.
			if (!back && h.x > 0.0) {
				float door = abs(fract(along / 0.8) - 0.5);
				float in_f = step(0.15, fy) * step(fy, 2.0);
				vec3 fr = mix(vec3(0.8, 0.88, 0.92), vec3(0.95), step(fract(fy / 0.45), 0.08));
				fr = mix(fr, vec3(0.25), step(0.46, door));
				c = mix(c, fr * 1.3, in_f);
			} else {
				float in_rows = step(0.1, fy) * step(fy, 1.75);
				float row = floor((fy - 0.1) / 0.4);
				float shelf = step(fract((fy - 0.1) / 0.4), 0.08);
				float pk = floor(along / 0.32);
				float hr = hash12(vec2(pk, row) + sid * 57.0);
				vec3 goods = mix(vec3(0.55, 0.5, 0.45), vec3(fract(hr * 7.1), fract(hr * 3.3), fract(hr * 5.9)), 0.45);
				float tall = 0.4 * mix(0.55, 0.85, fract(hr * 11.0));
				float stocked = step(0.08, fract((fy - 0.1) / 0.4)) * step(fract((fy - 0.1) / 0.4) * 0.4, tall) * step(0.06, fract(along / 0.32)) * step(0.12, hr);
				c = mix(c, mix(vec3(0.42, 0.42, 0.44), goods, stocked), in_rows);
				c = mix(c, vec3(0.88), shelf * in_rows);
				c = mix(c, vec3(0.3), step(abs(fract(along / 1.2) - 0.5), 0.015) * in_rows);
				float band = step(abs(fy - 2.25), 0.16);
				c = mix(c, vec3(0.75, 0.2, 0.15) * (0.7 + 0.5 * fract(sid * 19.0)), band);
			}
		} else if (kind == 2) {
			// Boutique: a rail of hanging garments, framed prints above.
			float g = floor(along / 0.16);
			float hg = hash12(vec2(g, 3.0) + sid * 23.0);
			float hang = step(0.9, fy) * step(fy, 1.75 - 0.35 * fract(hg * 7.0)) * step(0.35, hg)
				* step(abs(fract(along / 2.4) - 0.5), 0.33);
			vec3 cloth = mix(vec3(0.15, 0.15, 0.17), vec3(fract(hg * 3.7), fract(hg * 8.3), fract(hg * 5.3)), 0.55 * step(0.5, fract(hg * 13.0)));
			c = mix(c, cloth, hang);
			c = mix(c, vec3(0.3, 0.3, 0.32), step(abs(fy - 1.82), 0.025) * step(abs(fract(along / 2.4) - 0.5), 0.35));
			float print_ = step(abs(fract(along / 2.4) - 0.5), 0.18) * step(abs(fy - 2.6), 0.28);
			c = mix(c, vec3(0.2, 0.25, 0.3) + vec3(fract(sid * 7.7), 0.2, fract(sid * 2.3)) * 0.4, print_);
		} else if (kind == 3) {
			// Restaurant: panelled dado, framed art, a bar along the back.
			c = mix(c, c * 0.6, step(fy, 1.0));
			c = mix(c, vec3(0.75, 0.62, 0.4), step(abs(fy - 1.0), 0.03));
			float art = step(abs(fract(along / 2.0) - 0.5), 0.2) * step(abs(fy - 1.85), 0.35);
			c = mix(c, mix(vec3(0.6, 0.45, 0.25), vec3(0.15, 0.2, 0.25) + 0.3 * fract(sid * vec3(3.1, 5.3, 7.9)), step(abs(fract(along / 2.0) - 0.5), 0.17) * step(abs(fy - 1.85), 0.31)), art);
			if (back) {
				c = mix(c, vec3(0.12, 0.08, 0.06), step(fy, 1.1));
				float bottles = step(1.5, fy) * step(fy, 2.3) * step(fract(along / 0.13), 0.5) * step(fract((fy - 1.5) / 0.4), 0.7);
				c = mix(c, vec3(0.3, 0.45, 0.3) * (0.6 + 0.8 * hash12(vec2(floor(along / 0.13), floor(fy / 0.4)))), bottles);
			}
		} else if (kind == 4) {
			// Estate agent / office: white walls, listing boards on the back
			// wall (card grid: picture over text), a dark skirting.
			if (back) {
				vec2 cg = vec2(fract(along / 0.7), fract((fy - 0.9) / 0.6));
				float card = step(0.9, fy) * step(fy, 2.7) * step(0.1, cg.x) * step(cg.x, 0.9) * step(0.08, cg.y) * step(cg.y, 0.92);
				float pic = step(0.45, cg.y);
				vec3 cc = mix(vec3(0.95), vec3(0.4, 0.55, 0.7) * (0.7 + 0.5 * hash12(floor(vec2(along / 0.7, fy / 0.6)))), pic);
				c = mix(c, cc, card);
			}
			c = mix(c, vec3(0.2), step(fy, 0.1));
		} else if (kind == 5) {
			// Salon: mirrors along the walls over a ledge, black chairs.
			float bay = abs(fract(along / 1.4) - 0.5);
			float mirror = step(bay, 0.32) * step(0.95, fy) * step(fy, 2.0);
			c = mix(c, mix(sky_horizon * 0.55, vec3(0.75, 0.78, 0.8), 0.4) * (0.85 + 0.3 * fract(fy * 0.7)), mirror);
			c = mix(c, vec3(0.15), step(abs(fy - 0.92), 0.04) * step(bay, 0.4));
			c = mix(c, vec3(0.06), step(bay, 0.14) * step(0.2, fy) * step(fy, 0.95));
		} else {
			// Empty unit: patchy plaster, a cable dangling, nothing on show.
			c *= 0.8 + 0.25 * vnoise_b(vec2(along, fy) * 1.3 + sid * 9.0);
		}
		if (!back) c *= 0.85;
	}
	// One furniture plane at table / desk height in front of the walls.
	if (kind == 0 || kind == 3 || kind == 4) {
		float ty = lo.y + (kind == 4 ? 0.74 : 0.76);
		if (d.y < -1e-4) {
			float tp = (ty - p0.y) / d.y;
			if (tp > 0.0 && tp < t) {
				vec3 q = p0 + d * tp;
				if (q.z > 0.9) {
					if (kind == 4) {
						vec2 g = vec2(fract(q.x / 2.4) - 0.5, fract((q.z - 0.9) / 2.2) - 0.5);
						if (abs(g.x) < 0.38 && abs(g.y) < 0.22) {
							c = vec3(0.42, 0.3, 0.2);
							t = tp;
						}
					} else {
						vec2 g = fract(vec2(q.x, q.z - 0.9) / 1.8) - 0.5;
						if (length(g) < (kind == 3 ? 0.42 : 0.3)) {
							c = kind == 3 ? vec3(0.92, 0.9, 0.86) : vec3(0.78, 0.76, 0.72);
							t = tp;
						}
					}
				}
			}
		}
	}
	// Foreground window-display plane (z = 0.55 m behind the glass) so every
	// non-enterable shopfront has multi-layered parallax depth: display stands,
	// backlit listing racks, pastry vitrines, boutique pedestals & hanging lamps.
	if (kind != 6 && d.z > 1e-4) {
		float tz = (kind == 4 ? 0.42 : 0.58) / d.z;
		if (tz > 0.0 && tz < t) {
			vec3 q = p0 + d * tz;
			float qy = q.y - lo.y;
			if (abs(q.x) < rsize.x * 0.46 && qy > 0.0 && qy < rsize.y) {
				if (kind == 0) {
					// Café: pastry display vitrine + warm hanging window pendants.
					float vit = step(0.45, qy) * step(qy, 1.18) * step(0.65, abs(q.x)) * step(abs(q.x), 2.15);
					float tray = step(fract((qy - 0.45) / 0.24), 0.12);
					float pastry = step(0.32, hash12(floor(vec2(q.x * 5.0, qy * 4.2)) + sid * 17.0));
					if (vit > 0.5) {
						c = mix(vec3(0.72, 0.54, 0.34), vec3(0.36, 0.24, 0.16), pastry * 0.65);
						c = mix(c, vec3(0.88, 0.85, 0.78), tray);
						t = tz;
					} else if (qy > 2.15 && qy < 2.65 && abs(fract(q.x / 1.35 + 0.5) - 0.5) < 0.09) {
						c = lamp * 1.8;
						t = tz;
					}
				} else if (kind == 1) {
					// Convenience: front promo stand / low window shelf with colourful packs.
					if (qy > 0.50 && qy < 1.38 && abs(q.x) > 0.72 && abs(q.x) < 2.15) {
						float row = floor((qy - 0.50) / 0.28);
						float shelf = step(fract((qy - 0.50) / 0.28), 0.10);
						float hr = hash12(vec2(floor(q.x / 0.22), row) + sid * 43.0);
						if (shelf > 0.5 || hr > 0.22) {
							vec3 pkc = mix(vec3(0.76, 0.24, 0.18), vec3(0.22, 0.52, 0.74), fract(hr * 5.3));
							pkc = mix(pkc, vec3(0.86, 0.74, 0.28), step(0.66, fract(hr * 9.1)));
							c = mix(pkc * 0.78, vec3(0.88), shelf);
							t = tz;
						}
					}
				} else if (kind == 2) {
					// Boutique: window display plinths & mannequin silhouettes under track spots.
					float mx = abs(abs(q.x) - 1.45);
					if (mx < 0.42 && qy > 0.35 && qy < 0.85) {
						c = vec3(0.82, 0.80, 0.76);
						t = tz;
					} else if (mx < 0.19 && qy >= 0.85 && qy < 1.88) {
						vec3 outfit = mix(vec3(0.14, 0.16, 0.22), vec3(0.62, 0.24, 0.22), fract(sid * 7.3));
						c = outfit * (0.85 + 0.3 * smoothstep(0.85, 1.88, qy));
						t = tz;
					}
				} else if (kind == 4) {
					// Estate agent / office: illuminated backlit window listing cards.
					if (qy > 0.75 && qy < 2.15 && abs(q.x) > 0.72 && abs(q.x) < 2.18) {
						vec2 cg = vec2(fract(q.x / 0.42), fract((qy - 0.75) / 0.34));
						if (cg.x > 0.12 && cg.x < 0.88 && cg.y > 0.12 && cg.y < 0.88) {
							float pic = step(0.42, cg.y);
							vec3 card = mix(vec3(0.95, 0.94, 0.90), vec3(0.35, 0.52, 0.68) * (0.75 + 0.4 * hash12(floor(vec2(q.x * 2.4, qy * 3.0)))), pic);
							c = card * 1.45;
							t = tz;
						}
					}
				} else if (kind == 5) {
					// Salon: glass product display shelf in front window.
					if (qy > 0.70 && qy < 1.65 && abs(q.x) > 0.85 && abs(q.x) < 2.05) {
						float shelf = step(fract((qy - 0.70) / 0.32), 0.08);
						float bottle = step(0.45, fract(q.x / 0.16)) * step(0.28, hash12(floor(vec2(q.x * 6.0, qy * 3.1)) + sid * 19.0));
						if (shelf > 0.5 || bottle > 0.5) {
							c = mix(vec3(0.75, 0.64, 0.48), vec3(0.92), shelf);
							t = tz;
						}
					}
				}
			}
		}
	}
	vec3 hpos = p0 + d * t;
	float depth_k = mix(1.0, 0.68, hpos.z / rsize.z);
	float lit = kind == 6 ? 0.25 : (kind == 3 ? 0.82 : 1.0);
	return c * (vec3(daylight) * depth_k * 0.48 + lamp * 0.58 * lit);
}

// Street-level reveals are evaluated only inside the near facade range.
float entrance_mask(vec2 p, float half_width, float top_y, float edge) {
	float dist = max(abs(p.x) - half_width, p.y - top_y);
	return 1.0 - smoothstep(-edge, edge, dist);
}

float entrance_recess(vec2 p, float half_width, float top_y, vec3 view_dir, vec3 normal_w, vec3 along) {
	float front = max(dot(view_dir, normal_w), 0.24);
	vec2 travel = clamp(vec2(-dot(view_dir, along), view_dir.y) * 0.21 / front, vec2(-0.27), vec2(0.27));
	vec2 inside = p + travel;
	float inside_edge = min(half_width - abs(inside.x), top_y - inside.y);
	return mix(0.48, 0.96, smoothstep(-0.025, 0.23, inside_edge));
}

void fragment() {
	float camera_distance = length(VERTEX);
	vec3 base = COLOR.rgb;
	float style = floor(UV2.x);
	if (v_kind == KIND_GLASS && style == 30.0) {
		// Closed representation for the unloaded frontage. Follow the
		// facade only, so there is no transparent overlay over a nearby room.
		if (camera_distance < 62.0) {
			discard;
		}
		// Keep the basic storefront composition visible after the real room
		// streams out: a masonry sill, display bays and a glazed transom.
		vec2 bay = vec2(UV.x / 1.95, UV.y);
		float bay_id = floor(bay.x);
		float tint_k = hash12(vec2(bay_id, UV2.y * 391.0));
		float divided = abs(fract(bay.x + 0.5) - 0.5) * 1.95;
		float mullion = 1.0 - smoothstep(0.028, 0.028 + max(0.009, fwidth(UV.x)), divided);
		float solid = max(1.0 - smoothstep(0.44, 0.53, bay.y), 1.0 - smoothstep(0.032, 0.10, abs(bay.y - 2.36)));
		vec3 pane = mix(vec3(0.045, 0.054, 0.055), sky_horizon * 0.31, 0.49 + tint_k * 0.23);
		float interior = night * smoothstep(0.6, 0.82, tint_k) * smoothstep(0.45, 1.72, bay.y);
		float frame = max(mullion, solid);
		ALBEDO = mix(pane + vec3(0.13, 0.090, 0.047) * interior, COLOR.rgb * 0.37, frame);
		ROUGHNESS = mix(0.27, 0.78, frame);
		EMISSION = vec3(0.14, 0.095, 0.052) * interior * (1.0 - frame);
	} else {
	// Footings and signs use their own style values, including these
	// numbers. Only wall and glazing surfaces carry the façade variants.
	bool facade = v_kind == KIND_WALL || v_kind == KIND_GLASS;
	bool tall_street_floor = facade && style >= 60.0 && style <= 67.0;
	bool solid_belt = facade && style >= 40.0 && style <= 47.0;
	bool real_street_floor = (facade && style >= 20.0 && style <= 27.0) || tall_street_floor;
	// An apartment tower's street floor (2026-11-27): residential – no
	// painted shopfronts or fake doors; its real entrance is a mesh
	// (ApartmentElevator). BuildingMesher.residential_tower() sets it.
	bool residential_floor = facade && style >= 80.0 && style <= 87.0;
	if (real_street_floor || solid_belt || residential_floor) {
		style = mod(style, 20.0);
	}
	float face_t = fract(UV2.x) / 0.999;
	float face_w = floor(UV2.y) * 0.25;
	// Wall faces pack the seed beside their width (see BuildingMesher
	// _face_span); interpolation adds noise in the low bits, so snap it.
	float seed = face_w > 0.0 ? floor(fract(UV2.y) * 256.0) / 256.0 : UV2.y;
	vec2 uv = UV;
	// (Taken here, in uniform control flow: the graffiti is sampled with
	// explicit gradients from inside per-wall branches.)
	vec2 uv_dx = dFdx(uv);
	vec2 uv_dy = dFdy(uv);
	float rough = 0.85;
	float metal = 0.0;
	vec4 brick_d = vec4(0.0);   // set on brick walls (pbr)
	vec3 albedo = base;
	vec3 emit = vec3(0.0);
	float detail = 1.0 - smoothstep(detail_fade_start, detail_fade_end, camera_distance);
	vec3 bend_n = vec3(0.0);  // world-space relief normal (reveals, sills), when relief > 0
	float relief = 0.0;
	float front_insert = 0.0;
	vec2 wall_csize = vec2(3.0, 3.6);
	vec2 wall_whalf = vec2(0.8, 1.0);
	float wall_origin = 0.0;
	float wall_corner = 0.85;
	bool wall_curtain = false;
	float age = building_age(v_wpos.xz, seed);
	float qd = quarter(v_wpos.xz);

	if (v_kind == KIND_ROOF) {
		// Building roofs pack their half-extents in UV2.x (negative) and
		// measure UV from the roof's centre: `edge` = metres to the parapet.
		float edge = 1e4;
		if (UV2.x < -0.5) {
			float pk = floor(-UV2.x - 1.0 + 0.5);
			vec2 half_ext = vec2(mod(pk, 4096.0), floor(pk / 4096.0)) * 0.25;
			edge = min(half_ext.x - abs(uv.x), half_ext.y - abs(uv.y));
			seed = UV2.y;
		}
		bool metal_roof = seed >= 7.5;
		seed = fract(seed);
		// Roof membrane panels, softly varied (no per-pixel noise: it shimmers).
		float n = hash12(floor(uv / 4.0) + seed * 91.0);
		vec2 pf = abs(fract(uv / 4.0) - 0.5);
		float seam = step(0.47, max(pf.x, pf.y)) * detail;
		// Pale finishes were reading as white slabs in full sun: real roofs
		// sit in the mid greys.
		vec3 rb = base * mix(1.0, 0.72, smoothstep(0.36, 0.56, dot(base, vec3(0.33))));
		albedo = rb * (0.9 + 0.1 * n) * (1.0 - 0.15 * seam);
		// Weathering: broad soft patches (puddle stains, newer membrane) from
		// a smoothed 9 m lattice, and a paver walkway on some roofs.
		vec2 g = uv / 9.0 + seed * 17.0;
		vec2 gi = floor(g);
		vec2 gf = smoothstep(0.0, 1.0, fract(g));
		float blot = mix(mix(hash12(gi), hash12(gi + vec2(1, 0)), gf.x),
			mix(hash12(gi + vec2(0, 1)), hash12(gi + vec2(1, 1)), gf.x), gf.y);
		albedo *= mix(0.8, 1.08, blot);
		// Gravel aggregate, only up close (where a pixel covers a few stones).
		float near_k = 1.0 - smoothstep(0.025, 0.06, length(fwidth(uv)));
		if (near_k > 0.0) {
			float grit = hash12(floor(uv * 9.0) + seed * 7.0);
			albedo *= 1.0 + (grit - 0.5) * 0.16 * near_k;
		}
		if (fract(seed * 13.7) < 0.45) {
			float lane = abs(fract(uv.x / 23.0 + seed) - 0.5) * 23.0;
			vec2 pv = abs(fract(uv / vec2(1.0, 1.0)) - 0.5);
			albedo = mix(albedo, vec3(0.55, 0.53, 0.5) * (1.0 - 0.25 * step(0.44, max(pv.x, pv.y))), step(lane, 0.8) * detail * step(1.5, edge));
		}
		if (edge < 1e3) {
			// Dirt and standing water collect along the parapet; a lighter
			// metal flashing strip runs right at its foot; drains every ~12 m.
			albedo *= mix(0.7, 1.0, smoothstep(0.25, 2.2, edge));
			float flash = step(edge, 0.3) * detail;
			albedo = mix(albedo, vec3(0.5, 0.51, 0.52), flash * 0.7);
			vec2 dpos = abs(fract(uv / 12.0 + 0.5) - 0.5) * 12.0;
			float drain = step(edge, 0.9) * step(0.35, edge) * step(min(dpos.x, dpos.y), 0.28) * detail;
			albedo = mix(albedo, vec3(0.08, 0.08, 0.09), drain * 0.9);
			// Water stain fanning out from each drain.
			albedo *= 1.0 - 0.18 * detail * (1.0 - smoothstep(0.0, 2.2, length(vec2(min(dpos.x, dpos.y), edge - 0.6))));
		}
		rough = 0.95;
		if (metal_roof) {
			// Warehouses: ribbed metal sheeting (a rib every 0.33 m across
			// 1 m sheets, the seams darker), a little sheen, rust and dirt
			// gathering towards the eaves on older sheds, and a row of
			// translucent skylights on a sparse 12 x 18 m grid.
			float rib = abs(fract(uv.x / 0.33) - 0.5);
			float sheet = step(fract(uv.y / 6.0), 0.012) + step(fract(uv.x / 1.0), 0.02);
			vec3 tin = mix(vec3(0.58, 0.6, 0.62), base * 0.9, 0.35) * (0.92 + 0.08 * hash12(floor(uv / vec2(1.0, 6.0)) + seed));
			tin *= 1.0 - 0.18 * smoothstep(0.32, 0.5, rib) * detail;
			tin *= 1.0 - 0.15 * clamp(sheet, 0.0, 1.0) * detail;
			vec3 rust = vec3(0.42, 0.24, 0.13);
			float rusty = age * smoothstep(0.55, 0.85, vnoise_b(uv * 0.35 + seed * 9.0)) * (1.0 - smoothstep(0.0, 6.0, edge));
			tin = mix(tin, rust * (0.8 + 0.3 * vnoise_b(uv * 2.0)), rusty * 0.8);
			float sky = step(abs(fract(uv.y / 18.0) - 0.5) * 18.0, 1.0) * step(abs(fract(uv.x / 12.0) - 0.5) * 12.0, 1.5) * step(4.0, edge);
			tin = mix(tin, vec3(0.6, 0.66, 0.66), sky * 0.6);
			albedo = tin;
			rough = mix(0.42, 0.75, rusty);
			metal = 0.45 * (1.0 - rusty) * (1.0 - sky);
		}
	} else if (v_kind == KIND_TRIM || v_kind == KIND_BRIDGE_ROAD) {
		albedo = base;
		rough = 0.7;
		if (v_kind == KIND_TRIM && style > 49.5 && style < 51.5) {
			// Entrance portal brass lantern: subtle warm emissive glow at night.
			rough = 0.28;
			metal = 0.35;
			emit = vec3(1.0, 0.76, 0.42) * (0.10 + 1.75 * night);
		} else if (v_kind == KIND_TRIM && style > 51.5 && style < 53.5) {
			// Dark-tinted balcony balustrade glass panel.
			rough = 0.16;
			metal = 0.08;
			vec3 vw_b = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
			vec3 nw_b = normalize(v_world_normal);
			float fr_b = pow(1.0 - clamp(dot(vw_b, nw_b), 0.0, 1.0), 3.0);
			vec3 rb = reflect(-vw_b, nw_b);
			vec3 sky_b = mix(sky_horizon, sky_top, clamp(rb.y * 1.6, 0.0, 1.0));
			albedo = mix(base, sky_b * 0.75, 0.22 + 0.52 * fr_b);
		}
	} else if (v_kind == KIND_STONE) {
		// Dressed-stone base course: ashlar in 0.45 m courses, joints
		// staggered every other course, a little tone per block, and a
		// splash line of grime where it meets the pavement. (UV: metres.)
		float course = floor(uv.y / 0.45);
		float bx = uv.x / 1.1 + mod(course, 2.0) * 0.5;
		float block = hash12(vec2(floor(bx), course) + seed * 13.0);
		float jy = step(fract(uv.y / 0.45), 0.05);
		float jx = step(fract(bx), 0.025);
		albedo = base * (0.9 + 0.16 * block);
		albedo *= 1.0 - 0.32 * max(jx, jy) * detail;
		albedo *= mix(0.72, 1.0, smoothstep(0.3, 0.75, uv.y));
		rough = 0.9;
	} else if (v_kind == KIND_SIGN) {
		// Billboard: UV.y is metres up the panel. Frame, a bold headline bar
		// broken into "words", a thinner strapline and a contrasting stripe.
		float h = uv.y;
		vec3 ink = dot(base, vec3(0.33)) > 0.6 ? vec3(0.08, 0.1, 0.14) : vec3(0.97, 0.95, 0.9);
		float word = step(0.25, hash12(vec2(floor(uv.x / 1.7), seed * 37.0)));
		float gap = step(0.18, fract(uv.x / 1.7));
		float headline = step(2.6, h) * step(h, 4.1) * word * gap;
		float strap = step(1.3, h) * step(h, 1.8) * step(0.4, hash12(vec2(floor(uv.x / 0.9), seed * 53.0)));
		float stripe = step(0.35, h) * step(h, 0.9);
		albedo = mix(base, ink, max(headline, strap) * detail);
		albedo = mix(albedo, base * 0.35, stripe);
		// Printed vinyl in 1.5 m drops: faint seams and a slight sheen change.
		float drop = abs(fract(uv.x / 1.5) - 0.5);
		albedo *= 1.0 - 0.08 * step(0.48, drop) * detail;
		albedo *= 0.97 + 0.03 * hash12(vec2(floor(uv.x / 1.5), seed * 9.0));
		// Lit by the goosenecks on the bottom rail (one every ~4.5 m): bright
		// pools at the foot of the advert fading up the panel, night only.
		// By day it's just a printed panel in the sun.
		float lamp_u = fract(uv.x / 4.5) - 0.5;
		float pool = exp(-lamp_u * lamp_u * 9.0);
		float wash = 0.28 + 0.75 * exp(-max(h - 0.6, 0.0) / 2.6) * (0.55 + 0.45 * pool);
		emit = base * night * wash * 0.42 + base * 0.02 * (1.0 - night);
		rough = 0.55;
	} else {
		float glass;
		vec2 cell;
		float frame;
		vec2 wpos;
		vec2 whalf;
		vec2 csize;
		float face_origin = uv.x - face_t * face_w;
		window_layout(style, seed, uv, face_origin, face_w, glass, cell, frame, wpos, whalf, csize);
		wall_csize = csize;
		wall_whalf = whalf;
		wall_origin = face_origin;
		wall_curtain = (style == 2.0 || style == 6.0);
		wall_corner = face_w > 1.0 ? min(face_w * 0.16, wall_curtain ? 0.36 : 0.85) : 0.0;
		bool corner_clear = face_w <= 1.0 || min(face_t, 1.0 - face_t) * face_w
			>= min(face_w * 0.16, (style == 2.0 || style == 6.0) ? 0.36 : 0.85);
		float sill_y = uv.y - wpos.y - whalf.y;
		bool window_zone = !solid_belt && corner_clear
			&& (!real_street_floor || sill_y >= (tall_street_floor ? 5.90 : 4.85));
		if (!window_zone) {
			glass = 0.0;
			frame = 0.0;
		}
		// Ground floor: tall shopfront glazing + fascia band.
		// (Only some buildings have shops on the ground floor; the rest carry
		// their windows down. BuildingMesher.ground_shops() matches this.)
		bool shop = !real_street_floor && !solid_belt && !residential_floor && uv.y < 4.6 && style != 3.0 && fract(seed * 5.37 + 0.21) < 0.5;
		if (shop) {
			float bay = fract(uv.x / 6.0);
			glass = step(0.08, bay) * step(bay, 0.92) * step(0.25, uv.y) * step(uv.y, 3.6);
			cell = vec2(floor(uv.x / 6.0), -1.0);
		}
		// Brick courses / stone joints at close range only.
		float tex = 1.0;
		if ((style == 1.0 || style == 3.0) && pbr_on && detail > 0.0) {
			// Real brick (the WorldState brick study, packed with a derived
			// normal: codex_brick.png), 1.77 m a tile = the old 0.077 m
			// courses; the building keeps its own brick tint.
			vec2 tile_offset = vec2(seed * 71.8 + face_origin, seed * 107.7);
			brick_d = textureGrad(brick_tex, (uv + tile_offset) / 1.77, uv_dx / 1.77, uv_dy / 1.77);
			float firing = vnoise_b(uv * vec2(0.37, 1.12) + tile_offset) * 0.20 - 0.10;
			tex = mix(1.0, (brick_d.r * 2.0) * (0.94 + firing), detail);
		} else if (style == 1.0 || style == 3.0) {
			vec2 b = uv * vec2(4.2, 13.0);
			b.x += step(1.0, mod(floor(b.y), 2.0)) * 0.5;
			vec2 bf = fract(b);
			float mortar = step(bf.x, 0.06) + step(bf.y, 0.1);
			tex = mix(1.0, 0.82 + 0.18 * hash12(floor(b) + seed), detail) * mix(1.0, 1.0 - 0.18 * clamp(mortar, 0.0, 1.0), detail);
		} else if (style == 5.0 || style == 0.0 || style == 7.0) {
			float course = step(fract(uv.y / 0.6), 0.04) * detail;
			tex = 1.0 - 0.08 * course;
		}
		// Floor bands for deco/stone styles.
		if (style == 7.0 || style == 0.0) {
			float band = step(fract(uv.y / 3.6), 0.09);
			tex *= 1.0 - 0.12 * band;
		}
		if (detail > 0.0 && (solid_belt || (real_street_floor && uv.y < (tall_street_floor ? 5.9 : 4.85)))) {
			// Blind elevations and mechanical bands get actual module spacing
			// and spandrel joints. The vertical joints follow the window grid.
			float module = max(0.8, csize.x * (style == 3.0 ? 0.5 : 1.0));
			float plinth = 1.0 - smoothstep(0.79, 0.97, uv.y);
			vec2 joint_uv = vec2((uv.x - face_origin) / module, uv.y / (solid_belt ? 0.66 : 1.10));
			joint_uv.x += 0.5 * mod(floor(joint_uv.y), 2.0);
			vec2 joint_gap = abs(fract(joint_uv + 0.5) - 0.5);
			float footprint = max(length(uv_dx), length(uv_dy));
			float joint = (1.0 - smoothstep(0.007, 0.028, min(joint_gap.x, joint_gap.y)))
				* (1.0 - smoothstep(0.045, 0.19, footprint));
			float panel = hash12(floor(joint_uv + 0.5) + seed * 91.0);
			tex *= (1.0 - 0.10 * plinth) * (1.0 - 0.19 * joint * detail);
			tex *= mix(1.0, 0.87 + 0.19 * panel, detail);
			if (solid_belt && (style == 2.0 || style == 4.0 || style == 6.0)) {
				float between_floors = abs(fract(uv.y / csize.y + 0.5) - 0.5) * csize.y;
				float grille = (1.0 - smoothstep(0.17, 0.22, between_floors)) * step(0.38, panel);
				float slat = cos(uv.y * 87.266) * (1.0 - smoothstep(0.022, 0.079, footprint));
				tex *= 1.0 - detail * grille * (0.34 + 0.12 * slat);
			}
		}
		if (!shop && !solid_belt && uv.y > 4.8 && (style == 0.0 || style == 4.0 || style == 5.0 || style == 7.0)) {
			float joint_d = abs(fract(uv.y / csize.y + 0.5) - 0.5) * csize.y;
			float joint_pixel = max(0.018, abs(uv_dx.y) + abs(uv_dy.y));
			float seam = 1.0 - smoothstep(0.025, 0.025 + joint_pixel, joint_d);
			tex *= 1.0 - 0.16 * seam * detail;
		}
		// Rain runs from the ends of the sills. Use the fitted bay so
		// stains begin under the actual window instead of arbitrary columns.
		if (window_zone && !shop && style != 2.0 && style != 6.0 && v_kind == KIND_WALL && detail > 0.0) {
			float down = -(wpos.y + whalf.y);
			float sill_run = 1.0 - smoothstep(0.0, 0.28, abs(wpos.x) - whalf.x);
			float drip_end = abs(abs(wpos.x) - whalf.x * 0.77);
			float drip_var = hash12(cell + seed * 73.0);
			float streak_width = mix(0.045, 0.16, drip_var);
			float streak_length = mix(0.22, 0.85, drip_var);
			float drip = 1.0 - smoothstep(streak_width * 0.25, streak_width, drip_end);
			float tail = 1.0 - smoothstep(0.05, streak_length, down);
			float ledge = sill_run * (1.0 - smoothstep(0.015, 0.20, down));
			float mineral = step(0.018, down) * max(ledge * 0.59, tail * drip)
				* (0.55 + 0.45 * vnoise_b(vec2(uv.x * 3.1, uv.y * 0.8) + seed * 9.0));
			tex *= 1.0 - mineral * detail * (0.15 + 0.49 * age);
		}
		vec3 wall = base * tex;

		// Glass: gate expensive city_reflection() + room() interior mapping behind
		// glass > 0.005 so opaque masonry/spandrel pixels skip glazing ALU.
		vec3 view_w = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
		vec3 n_w = normalize(v_world_normal);
		vec3 tang = normalize(cross(vec3(0.0, 1.0, 0.0), n_w));
		bool curtain = style == 2.0 || style == 6.0 || v_kind == KIND_GLASS;
		bool punched = !shop && style != 2.0 && style != 6.0 && v_kind != KIND_GLASS;
		float fres = pow(1.0 - clamp(dot(view_w, n_w), 0.0, 1.0), 3.0);
		vec3 r_sky = reflect(-view_w, n_w);
		vec3 refl = mix(sky_horizon, sky_top, clamp(r_sky.y * 1.6, 0.0, 1.0));
		float rnd = 0.5;
		float clear_pane = 0.0;
		// Lightweight fallback glass colour (used by doorway fanlights when glass == 0).
		vec3 gcol = mix(vec3(0.07, 0.08, 0.10), refl * 0.72, 0.22 + 0.55 * fres)
			+ interior_warm * 0.16 * night;
		if (glass > 0.005) {
			vec2 jt = vec2(hash12(cell * 1.7 + seed * 5.0), hash12(cell * 2.3 + seed * 3.0)) - 0.5;
			vec3 n_g = normalize(n_w + (tang * jt.x + vec3(0.0, 1.0, 0.0) * jt.y) * (curtain ? 0.014 : 0.010) * detail);
			vec3 r = reflect(-view_w, n_g);
			refl = mix(sky_horizon, sky_top, clamp(r.y * 1.6, 0.0, 1.0));
			if (detail > 0.02) {
				refl = mix(refl, city_reflection(r, v_wpos, sky_top, sky_horizon, sun_dir, night),
					smoothstep(0.02, 0.4, detail));
			}
			rnd = hash12(cell + seed * 113.0);
			vec3 tint = style == 6.0 ? vec3(0.12, 0.16, 0.2) : (style == 2.0 ? vec3(0.2, 0.32, 0.38) : vec3(0.1, 0.11, 0.12));
			// Curtain-wall towers pick a glass colour per building (teal, bronze,
			// green, blue, champagne, silver) so the skyline isn't one blue mass;
			// reflections are seen through that coating like real glass.
			float pick = fract(seed * 7.31);
			if (style == 2.0) {
				tint = pick < 0.18 ? vec3(0.16, 0.34, 0.36) : (pick < 0.36 ? vec3(0.42, 0.28, 0.15)
					: (pick < 0.5 ? vec3(0.17, 0.33, 0.24) : (pick < 0.64 ? vec3(0.18, 0.27, 0.42)
					: (pick < 0.82 ? vec3(0.46, 0.42, 0.34) : vec3(0.36, 0.38, 0.4)))));
			} else if (style == 6.0) {
				tint = pick < 0.4 ? vec3(0.1, 0.14, 0.2) : (pick < 0.75 ? vec3(0.22, 0.15, 0.09) : vec3(0.13, 0.13, 0.12));
			}
			if (curtain) {
				float lum = dot(refl, vec3(0.3, 0.55, 0.15));
				refl = mix(refl, clamp(tint * 1.85, 0.0, 1.0) * lum * 1.35, 0.40);
			}
			// Neighbours often share the same fittings, but adjust them independently.
			float blind_setting = hash12(cell * 2.7 + seed * 17.0);
			float blind_h = smoothstep(0.56, 0.62, blind_setting) * (shop ? 0.0 : 1.0);
			float blind_edge = mix(-0.88, 0.67, hash12(cell + 5.1 + seed)) * whalf.y;
			float window_pixel = clamp(max(length(uv_dx), length(uv_dy)) * 0.65, 0.008, 0.23);
			// Project the sight line back to the actual inset of the pane. What
			// falls outside it is the masonry return inside the same aperture.
			float recess_depth = punched ? mix(0.19, 0.36, fract(seed * 17.73)) : 0.035;
			vec3 v_local = vec3(dot(view_w, tang), view_w.y, max(dot(view_w, n_w), 0.12));
			vec2 pane_pos = wpos - v_local.xy * recess_depth / v_local.z;
			vec2 margin = whalf - abs(pane_pos);
			clear_pane = smoothstep(-window_pixel, window_pixel, min(margin.x, margin.y));
			float in_blind = blind_h * smoothstep(blind_edge - window_pixel, blind_edge + window_pixel, pane_pos.y);
			// Lit rooms: a few by day; after dusk they come on one by one (each
			// window has its own threshold) up to a per-building share, in warm
			// tungsten, cool office white or the odd blue TV glow.
			bool office = style == 0.0 || style == 2.0 || style == 4.0 || style == 6.0 || style == 7.0;
			float day_share = office ? 0.18 + 0.16 * fract(seed * 5.3) : lit_fraction;
			float occupied_share = pow(fract(seed * 3.7), 1.4);
			float night_share = office ? mix(0.07, 0.42, occupied_share) : mix(0.15, 0.62, occupied_share);
			float lit_share = mix(day_share, night_share, night);
			float lit = step(1.0 - lit_share, hash12(cell * 1.31 + seed * 7.0)) * (shop ? 1.0 : 0.7);
			if (office && !shop) {
				float floors_on = night * (0.04 + 0.15 * fract(seed * 9.1));
				float occupied = step(1.0 - floors_on, hash12(vec2(cell.y * 1.7, seed * 31.0)));
				lit = max(lit, occupied * mix(0.32, 0.82, rnd) * step(0.18, rnd));
			}
			float lk = hash12(cell * 3.17 + seed * 11.0);
			vec3 lamp_col = mix(interior_warm, vec3(0.93, 0.96, 1.0), smoothstep(0.45, 0.93, lk));
			if (office) {
				lamp_col = mix(vec3(1.0, 0.91, 0.75), vec3(0.91, 0.97, 1.0), lk);
			}
			lamp_col = mix(office ? vec3(0.95, 0.95, 0.9) : interior_warm, lamp_col, night);
			float lit_k = mix(lit_strength, 1.3, night) * (0.45 + 0.75 * hash12(cell * 0.71 + seed));
			vec3 interior = tint * (0.75 + 0.35 * rnd);
			if (detail > 0.0 && !shop) {
				vec3 d_in = -view_w;
				vec3 dl = vec3(dot(d_in, tang), d_in.y, dot(d_in, -n_w));
				vec2 o = clamp(pane_pos, -whalf, whalf);
				vec3 rs = vec3(csize.x * (curtain ? 2.0 : 1.0), csize.y, curtain ? 6.0 : 4.2);
				float daylight = dot(sky_horizon, vec3(0.3, 0.55, 0.15)) * 0.5 * (1.0 - 0.85 * night);
				vec3 rm = room(o, dl, rs, rnd, lit, lamp_col * mix(0.7, lit_k, night), daylight);
				rm *= curtain ? (tint * 2.2 + 0.15) : vec3(0.85, 0.88, 0.9);
				interior = mix(interior, rm * 0.64, detail * 0.83);
			}
			// (Real reflections live: the pane's colour is the room behind it and
			// its coating; the probe's specular reflection does the mirroring.)
			gcol = mix(interior, refl * fake_keep(), curtain ? 0.38 + 0.60 * fres : 0.24 + 0.70 * fres);
			// Crisp sun glint on architectural glazing.
			float sun_g = pow(max(dot(r, normalize(sun_dir)), 0.0), 140.0) * (1.0 - night) * (curtain ? 0.65 : 0.42);
			gcol += vec3(1.0, 0.96, 0.88) * sun_g;
			vec3 fabric = mix(vec3(0.26, 0.25, 0.23), vec3(0.48, 0.45, 0.39), rnd);
			fabric = mix(fabric, lamp_col * (0.35 + 0.16 * rnd), lit);
			float blind_slats = sin(pane_pos.y * 105.0) * (1.0 - smoothstep(0.01, 0.05, window_pixel));
			gcol = mix(gcol, fabric * (0.94 + 0.06 * blind_slats), in_blind * detail * mix(0.70, 0.8, night));
			gcol += lamp_col * lit * lit_k * mix(0.04, 0.095, night) * (1.0 - detail * 0.7);
			vec3 room_glow = mix(lamp_col * lit_k * 0.38, interior * 0.86, detail);
			room_glow *= 1.0 - in_blind * 0.58 * detail;
			float head_shade = smoothstep(whalf.y * 0.55, whalf.y, wpos.y);
			float sill_shade = 1.0 - smoothstep(-whalf.y, -whalf.y * 0.57, wpos.y);
			float aperture = 1.0 - detail * max(head_shade * 0.34, sill_shade * 0.48);
			emit = room_glow * lit * glass * mix(0.24, 1.0, night) * aperture * (1.0 - 0.48 * fres);
			// Recessed glazing: sun shadow across top and sun-side edge of glass.
			float lit_face = dot(n_w, sun_dir);
			float depth = recess_depth;
			float reveal = 0.0;
			if (!shop) {
				if (lit_face > 0.04) {
					float top_sh = clamp(depth * max(sun_dir.y, 0.0) / lit_face, 0.0, whalf.y * 1.2);
					float lt = dot(sun_dir, tang);
					float side_sh = clamp(depth * abs(lt) / lit_face, 0.0, whalf.x * 1.2);
					float side_edge = lt > 0.0 ? wpos.x - (whalf.x - side_sh) : -(whalf.x - side_sh) - wpos.x;
					reveal = max(step(whalf.y - top_sh, wpos.y), step(0.0, side_edge));
				}
				float rim = 1.0 - smoothstep(0.0, 0.07, min(whalf.x - abs(wpos.x), whalf.y - abs(wpos.y)));
				reveal = max(reveal * 0.85, rim * 0.6);
			}
			gcol *= 1.0 - reveal * 0.68 * detail;
			if (punched) {
				float return_weight = (1.0 - clear_pane) * detail;
				float lower_return = step(margin.y, margin.x) * step(pane_pos.y, 0.0);
				gcol = mix(gcol, wall * mix(0.46, 0.78, lower_return), return_weight);
				emit *= 1.0 - return_weight;
			}
			// Punched sash windows get a visible frame at walking distance.
			if (punched && window_zone && detail > 0.0 && whalf.x > 0.42) {
				float window_near = (1.0 - smoothstep(18.0, 88.0, camera_distance)) * glass;
				float rail = (1.0 - smoothstep(0.027 - window_pixel, 0.027 + window_pixel,
					abs(pane_pos.y + whalf.y * 0.12))) * (0.027 / (0.027 + window_pixel));
				float stile = (1.0 - smoothstep(0.021 - window_pixel, 0.021 + window_pixel, abs(pane_pos.x)))
					* (0.021 / (0.021 + window_pixel)) * step(0.53, rnd);
				float sash = max(rail, stile) * window_near * clear_pane;
				gcol = mix(gcol, wall * 0.73, sash);
				emit *= 1.0 - sash * 0.91;
			}
			// Dirty glass on older buildings: heavier at the bottom of each pane.
			float grime = age * (0.3 + 0.7 * vnoise_b(uv * vec2(1.3, 0.8) + seed * 3.0))
				* (0.6 + 0.4 * (1.0 - smoothstep(-whalf.y, 0.0, wpos.y)));
			gcol = mix(gcol, gcol * 0.72 + vec3(0.07, 0.065, 0.055), grime * 0.55 * detail);
		}
		// Night walls never go black: a faint city-glow bounce everywhere and
		// warm light washing up from the street lamps over the lowest floors.
		float facade_wash = exp(-max(uv.y, 0.0) / 6.5);
		float uplights = pow(0.5 + 0.5 * cos(uv.x * 0.68 + seed * 21.0), 3.0);
		float architectural = style == 0.0 || style == 5.0 || style == 7.0 ? 0.12 : 0.03;
		emit += wall * (1.0 - glass) * night * (0.012 + (0.034 + architectural * uplights) * facade_wash)
			* vec3(1.0, 0.87, 0.74);
		// Window reveal: slightly darker frame around each opening.
		vec3 framed = mix(wall, wall * 0.72, (1.0 - glass) * frame * detail);
		if (punched && window_zone && detail > 0.0) {
			// Stone sill under each window and (brick) a lintel over it.
			vec3 stone = (style == 1.0 || style == 3.0) ? vec3(0.8, 0.76, 0.68) : base * 1.16;
			float in_x = step(abs(wpos.x), whalf.x + 0.12);
			float sill = in_x * step(-whalf.y - 0.16, wpos.y) * step(wpos.y, -whalf.y);
			float lintel = in_x * step(whalf.y, wpos.y) * step(wpos.y, whalf.y + 0.22)
				* ((style == 1.0 || style == 3.0) ? 1.0 : 0.0);
			framed = mix(framed, stone, max(sill, lintel) * detail);
			framed = mix(framed, stone * 0.55, in_x * step(-whalf.y - 0.22, wpos.y) * step(wpos.y, -whalf.y - 0.16)
				* detail * 0.6);
		}
		// Shutters beside the windows on some homes in the old town, the
		// waterfront and Westbank (each building its own colour).
		bool residential = style == 1.0 || style == 5.0 || style == 0.0;
		if (punched && window_zone && residential && (qd == 4.0 || qd == 5.0 || qd == 2.0) && fract(seed * 29.7 + 0.3) < 0.4
				&& whalf.x * 1.65 + 0.06 < csize.x * 0.5 && detail > 0.0) {
			float sx = abs(wpos.x) - whalf.x;
			float sh = step(0.03, sx) * step(sx, 0.03 + whalf.x * 0.6) * step(abs(wpos.y), whalf.y);
			float sp = fract(seed * 61.3);
			vec3 sc = sp < 0.25 ? vec3(0.13, 0.27, 0.2) : (sp < 0.5 ? vec3(0.12, 0.17, 0.3)
				: (sp < 0.7 ? vec3(0.45, 0.13, 0.12) : (sp < 0.85 ? vec3(0.08, 0.08, 0.09) : vec3(0.82, 0.8, 0.72))));
			sc *= 1.0 - 0.3 * step(fract(wpos.y / 0.07), 0.25);          // slats
			sc = mix(sc, sc * 0.7 + vec3(0.08), age * 0.5);                // sun-faded when old
			framed = mix(framed, sc, sh * detail);
		}
		albedo = mix(framed, gcol, glass);
		float pane_coverage = glass * (punched ? mix(1.0, clear_pane, detail) : 1.0);
		rough = mix(0.86, mix(0.12 + 0.06 * rnd, 0.03 + 0.05 * rnd, refl_probe), pane_coverage);   // (float glass: near-mirror once it reflects the real city; panes vary a touch)
		metal = mix(0.0, 0.06, pane_coverage);
		// Real relief for the light: the inner 15 cm round a punched window is
		// its reveal (wall facing into the opening), the sill below tilts up
		// to catch the sun, the lintel tilts down – so as the sun moves round
		// (and the moon at night) each side lights or falls into shade.
		if (punched && window_zone && detail > 0.0) {
			float dx = whalf.x - abs(wpos.x);
			float dy = whalf.y - abs(wpos.y);
			float band = 0.15;
			vec3 up = vec3(0.0, 1.0, 0.0);
			if (glass > 0.5 && min(dx, dy) < band) {
				vec3 into = dx < dy ? -sign(wpos.x) * tang : -sign(wpos.y) * up;
				bend_n = normalize(into * 0.92 + n_w * 0.4);
				albedo = mix(albedo, wall * 0.9, 0.85 * detail);
				rough = 0.85;
				metal = 0.0;
				relief = detail;
			} else if (abs(wpos.x) < whalf.x + 0.12 && wpos.y < -whalf.y && wpos.y > -whalf.y - 0.16) {
				bend_n = normalize(n_w * 0.55 + up * 0.85);
				relief = detail;
			} else if (abs(wpos.x) < whalf.x + 0.12 && wpos.y > whalf.y && wpos.y < whalf.y + 0.12) {
				bend_n = normalize(n_w * 0.8 - up * 0.6);
				relief = detail;
			}
		}
		// Opaque entrance trim should replace the window's relief and gloss.
		// These are visual entrances on the city shell. Enterable premises
		// still own their door meshes, floor levels and interaction points.
		if (!real_street_floor && !solid_belt && !residential_floor && !shop && face_w > 7.0 && uv.y < 4.3 && detail > 0.0) {
			float edge = clamp(max(length(uv_dx), length(uv_dy)) * 0.65, 0.006, 0.12);
			float face_x = (face_t - 0.5) * face_w;
			vec2 entrance = vec2(face_x, uv.y);
			if (style == 3.0 && face_w > 11.0) {
				// A loading door sits behind concrete jambs and a steel header.
				entrance.x = fract(uv.x / 9.0) * 9.0 - 4.5;
				float face_edge = min(face_t, 1.0 - face_t) * face_w;
				float bay_centre = face_x - entrance.x;
				if (abs(bay_centre) + 2.25 < face_w * 0.5 && face_edge > 0.6) {
					float surround = entrance_mask(entrance, 2.1, 4.08, edge);
					float shutter = entrance_mask(entrance, 1.79, 3.68, edge);
					float head = entrance_mask(entrance, 1.8, 3.92, edge) - shutter;
					float ribs = cos(uv.y * 62.832) * (1.0 - smoothstep(0.018, 0.075, edge));
					float recess = entrance_recess(entrance, 1.79, 3.68, view_w, n_w, tang);
					vec3 steel = mix(vec3(0.36, 0.39, 0.40), vec3(0.27, 0.31, 0.29), fract(seed * 19.7));
					steel *= (0.93 + 0.085 * ribs) * recess * (0.84 + 0.16 * smoothstep(0.0, 1.4, uv.y));
					float rubber = entrance_mask(entrance, 1.78, 0.12, edge);
					steel = mix(steel, vec3(0.09, 0.095, 0.095), rubber);
					vec3 concrete = mix(base, vec3(0.52, 0.49, 0.44), 0.8);
					albedo = mix(albedo, concrete, surround * detail);
					albedo = mix(albedo, vec3(0.15, 0.16, 0.15), head * detail);
					albedo = mix(albedo, steel, shutter * detail);
					rough = mix(rough, 0.76, surround * detail);
					metal = mix(metal, 0.18, surround * detail);
					front_insert = (shutter + head) * detail;
					emit *= 1.0 - surround * detail;
					relief *= 1.0 - surround * detail;
				}
			} else if (style != 3.0 && uv.y < 3.34) {
				// Residential and civic entries use masonry surrounds with a
				// dark inner reveal, recessed panelled door and a fanlight.
				float surround = entrance_mask(entrance, 1.13, 3.12, edge);
				float opening = entrance_mask(entrance, 0.87, 2.82, edge);
				float lintel = entrance_mask(entrance, 1.23, 3.27, edge) - surround;
				float recess = entrance_recess(entrance, 0.87, 2.82, view_w, n_w, tang);
				vec3 stone = mix(base, vec3(0.66, 0.60, 0.51), style == 1.0 ? 0.74 : 0.37);
				vec3 door_c = mix(vec3(0.10, 0.16, 0.15), vec3(0.26, 0.12, 0.08), fract(seed * 83.1));
				door_c = mix(door_c, vec3(0.15, 0.19, 0.22), float(curtain));
				float panel = 1.0 - smoothstep(-edge, edge, max(abs(abs(entrance.x) - 0.39) - 0.25,
					abs(abs(uv.y - 1.20) - 0.46) - 0.29));
				door_c *= 1.0 - 0.23 * panel;
				float fan = entrance_mask(entrance, 0.75, 2.76, edge)
					* smoothstep(2.12 - edge, 2.12 + edge, uv.y);
				float muntin = 1.0 - smoothstep(0.025 - edge, 0.025 + edge, abs(entrance.x));
				float handle = 1.0 - smoothstep(0.046 - edge, 0.046 + edge,
					length(entrance - vec2(0.14, 1.05)));
				door_c = mix(door_c, mix(gcol * 0.83, door_c * 0.7, muntin), fan);
				door_c = mix(door_c, vec3(0.58, 0.44, 0.24), handle);
				float trim = max(surround, lintel);
				albedo = mix(albedo, stone, surround * detail);
				albedo = mix(albedo, stone * 1.16, lintel * detail);
				albedo = mix(albedo, door_c * recess, opening * detail);
				rough = mix(rough, mix(0.73, 0.34, fan * opening), trim * detail);
				metal = mix(metal, 0.0, trim * detail);
				front_insert = opening * detail;
				emit *= 1.0 - trim * detail;
				relief *= 1.0 - trim * detail;
			}
		}
		if (shop) {
			// Shopfront: stall riser, central door, mullions, lit interior and
			// a signage fascia coloured per shop.
			float bay_x = fract(uv.x / 6.0) * 6.0;
			float sid = hash12(vec2(floor(uv.x / 6.0), seed * 41.0));
			vec3 sign_col = sid < 0.2 ? vec3(0.40, 0.16, 0.13) : (sid < 0.4 ? vec3(0.13, 0.25, 0.21)
				: (sid < 0.6 ? vec3(0.14, 0.20, 0.30) : (sid < 0.75 ? vec3(0.49, 0.38, 0.17) : base * 0.42)));
			if (curtain) {
				sign_col = mix(sign_col, base * 0.46, 0.63);
			}
			float riser = step(uv.y, 0.6) * glass;
			float door = step(abs(bay_x - 3.0), 0.55) * step(uv.y, 2.5) * step(0.25, uv.y);
			float mull = step(abs(abs(bay_x - 3.0) - 1.75), 0.05) * step(uv.y, 3.6);
			float transom = step(abs(uv.y - 2.65), 0.05);
			vec3 shop_in = mix(vec3(0.05, 0.05, 0.06), interior_warm * 0.5, 0.2 + 0.35 * sid);
			if (detail > 0.0) {
				vec3 d_in = -view_w;
				vec3 dl = vec3(dot(d_in, tang), d_in.y, dot(d_in, -n_w));
				float daylight = dot(sky_horizon, vec3(0.3, 0.55, 0.15)) * 0.5 * (1.0 - 0.85 * night);
				vec3 shop_lamp = mix(vec3(1.0, 0.93, 0.8), interior_warm, 0.35 + 0.4 * fract(sid * 3.1));
				vec3 sr = shop_room(vec2(bay_x - 3.0, uv.y - 1.93), dl, vec3(5.0, 3.36, 6.0), sid, shop_lamp, daylight);
				shop_in = mix(shop_in, sr, detail);
			}
			// Dark plate glass: the shop shows through, the street reflects.
			vec3 shop_glass = mix(shop_in, refl * 0.85, 0.1 + 0.55 * fres);
			if (shop_kind(sid) == 6) {
				// Empty unit: whitewashed glass in swirls, a little see-through.
				float ww = smoothstep(0.3, 0.7, vnoise_b(vec2(uv.x * 1.6, uv.y * 2.2) + sid * 13.0));
				shop_glass = mix(shop_glass, vec3(0.86, 0.85, 0.8), (0.55 + 0.35 * ww) * detail);
			}
			albedo = mix(albedo, shop_glass, glass * (1.0 - riser));
			// Tiled / masonry stall riser beneath the display window + crisp anodized mullions.
			float riser_tile = step(fract(bay_x / 0.30), 0.06) + step(fract(uv.y / 0.20), 0.08);
			vec3 riser_col = mix(base * 0.42, sign_col * 0.55, 0.35) * (1.0 - 0.18 * clamp(riser_tile, 0.0, 1.0));
			albedo = mix(albedo, riser_col, riser * detail);
			albedo = mix(albedo, vec3(0.09, 0.10, 0.11), max(mull, transom) * glass * detail);
			// Recessed glazed doorway with dark bronze frame, vestibule shadow & chrome push bar.
			float door_frame = door * (1.0 - step(abs(bay_x - 3.0), 0.46) * step(uv.y, 2.40));
			float push_bar = door * step(abs(uv.y - 1.05), 0.035) * step(abs(bay_x - 3.0), 0.38);
			albedo = mix(albedo, vec3(0.06, 0.065, 0.07), door_frame * detail);
			albedo = mix(albedo, albedo * 0.58, door * (1.0 - door_frame) * detail);
			albedo = mix(albedo, vec3(0.76, 0.77, 0.79), push_bar * detail);
			emit += shop_in * glass * (1.0 - riser) * mix(0.20, 1.12, night) * mix(detail, 1.0, night);
			emit += interior_warm * glass * (1.0 - riser) * 0.25 * night * (1.0 - detail);
			float pier = smoothstep(2.56, 2.64, abs(bay_x - 3.0)) * step(uv.y, 4.59);
			float fascia = step(3.7, uv.y) * step(uv.y, 4.5) * (1.0 - pier);
			albedo = mix(albedo, sign_col, fascia);
			// Old painted fascias fade and chalk in the sun.
			albedo = mix(albedo, albedo * 0.7 + vec3(0.17, 0.16, 0.15), fascia * smoothstep(0.4, 1.0, age) * 0.7);
			// Lettering blocks on the fascia (softly illuminated at night on active units).
			float letters = step(0.35, hash12(vec2(floor(uv.x / 0.45), sid * 77.0))) * step(abs(bay_x - 3.0), 1.9)
				* step(abs(uv.y - 4.1), 0.16);
			float active_shop = float(shop_kind(sid) != 6);
			albedo = mix(albedo, vec3(0.95, 0.92, 0.84), letters * fascia * detail * step(0.25, sid));
			emit += (sign_col * 0.10 + vec3(1.0, 0.94, 0.80) * letters * step(0.25, sid) * 0.72) * fascia * detail * active_shop * night;
			// Mostly closed units have painted roller shutters behind the
			// joinery. Projecting canopies are handled by the building mesh.
			float sk = fract(sid * 13.7);
			if (sk < 0.1 + 0.15 * age) {
				float sh = step(0.25, uv.y) * step(uv.y, 3.6) * step(abs(bay_x - 3.0), 2.75);
				vec3 shc = vec3(0.5, 0.51, 0.52) * (1.0 - 0.2 * step(fract(uv.y / 0.08), 0.3)) * (1.0 - 0.2 * age);
				albedo = mix(albedo, shc, sh * detail);
				emit *= 1.0 - sh;
				rough = mix(rough, 0.6, sh);
			}
			// Separate each lease visually with stone piers or aluminium
			// posts. The sill and lintel break up long runs of glazing.
			float sill = step(abs(uv.y - 0.58), 0.075) * (1.0 - pier);
			float head_trim = step(abs(uv.y - 3.65), 0.065) * (1.0 - pier);
			vec3 joinery = curtain ? base * 0.47 : mix(base, vec3(0.55, 0.49, 0.41), 0.44);
			float arris = smoothstep(2.64, 2.76, abs(bay_x - 3.0));
			albedo = mix(albedo, joinery * mix(0.72, 1.0, arris), pier * detail);
			albedo = mix(albedo, joinery * 1.14, max(sill, head_trim) * detail);
			float trim_mask = max(pier, max(sill, head_trim)) * detail;
			rough = mix(rough, curtain ? 0.53 : 0.82, trim_mask);
			emit *= 1.0 - trim_mask;
		}
		// Corners: dressed stone quoins on masonry (alternating long/short
		// blocks), and on every face a fine shaded arris so box edges read
		// crisply up close instead of melting into the next face.
		if (face_w > 0.0) {
			float dc = min(face_t, 1.0 - face_t) * face_w;
			bool masonry = style == 0.0 || style == 1.0 || style == 3.0 || style == 5.0 || style == 7.0;
			if (masonry && v_kind == KIND_WALL && !shop) {
				float course = floor(uv.y / 0.62);
				float qw = mod(course, 2.0) < 0.5 ? 0.95 : 0.55;
				float joint = step(fract(uv.y / 0.62), 0.07);
				vec3 qcol = (style == 1.0 || style == 3.0) ? mix(base, vec3(0.66, 0.60, 0.52), 0.61) : base * 1.14;
				float q = step(dc, qw) * detail * (1.0 - glass);
				albedo = mix(albedo, qcol * (1.0 - 0.25 * joint), q);
			}
			float arris = 1.0 - smoothstep(0.0, fwidth(dc) * 1.5 + 0.02, dc);
			float corner_ao = (1.0 - smoothstep(0.0, 0.42, dc)) * 0.085;
			albedo *= 1.0 - (0.32 * arris + corner_ao) * detail;
		}
		// Contact shading: walls darken toward the street (light blocked by
		// the canyon), so buildings sit on the ground instead of floating;
		// and a long gradient up the facade (tops catch more sky).
		albedo *= mix(vec3(0.56, 0.57, 0.6), vec3(1.0), smoothstep(0.0, 12.0, uv.y));
		albedo *= mix(0.86, 1.04, smoothstep(6.0, 80.0, uv.y));
	}
	// Weathering on solid walls (not glass, not signs): vertical rain
	// streaks washed down the facade, broad soot/damp patches, and a
	// darker band where splash-back hits the lowest metre. Value noise in
	// metres, only within the detail range (no far shimmer).
	if ((v_kind == KIND_WALL || v_kind == KIND_STONE || v_kind == KIND_TRIM) && rough > 0.5 && detail > 0.0) {
		vec2 sq = vec2(uv.x * 1.3, uv.y * 0.05) + seed * 37.0;
		float streak = vnoise_b(sq) * vnoise_b(sq * vec2(2.7, 1.4) + 9.1);
		float patches = smoothstep(0.45, 0.9, vnoise_b(uv * 0.06 + seed * 11.0));
		float splash = 1.0 - smoothstep(0.08, 0.62 + 0.70 * patches, uv.y);
		float street_splash = splash * (0.48 + 0.52 * vnoise_b(uv * vec2(0.95, 2.7) + 13.7));
		float damp = street_splash * detail * (0.15 + 0.3 * age) * float(v_kind != KIND_TRIM);
		albedo = mix(albedo, albedo * vec3(0.55, 0.51, 0.44), damp);
		rough = mix(rough, 0.78 + 0.09 * (1.0 - wetness), damp);
		// (How much by the building's age: kept-up towers stay clean.)
		albedo *= 1.0 - detail * ((0.07 + 0.25 * age) * streak + (0.045 + 0.17 * age) * patches
			+ (0.05 + 0.11 * age) * street_splash * float(v_kind != KIND_TRIM));
		// (Base courses always: their shops are above them.)
		bool street_wall = v_kind == KIND_STONE || (v_kind == KIND_WALL && (real_street_floor || residential_floor || !(uv.y < 4.6 && style != 3.0 && fract(seed * 5.37 + 0.21) < 0.5)));
		// Peeling render on old painted walls: patches showing the darker
		// substrate, a pale lip at the edge.
		if (street_wall && (style == 0.0 || style == 5.0 || style == 7.0 || style == 4.0) && age > 0.5) {
			float pn = vnoise_b(uv * 0.55 + seed * 3.0) + 0.3 * vnoise_b(uv * 2.2);
			float peel = smoothstep(0.98, 1.02, pn) * (age - 0.5) * 2.0;
			float lip = smoothstep(0.94, 0.98, pn) * (1.0 - smoothstep(0.98, 1.02, pn)) * (age - 0.5) * 2.0;
			albedo = mix(albedo, base * vec3(0.62, 0.55, 0.5), peel * 0.85 * detail);
			albedo = mix(albedo, albedo * 1.18, lip * detail);
		}
		// Street level on older walls: fly-posters (some torn, all faded) and
		// the odd graffiti tag. Never on the shopfronts.
		if (street_wall && uv.y < 2.6 && age > 0.35) {
			float pc = floor(uv.x / 3.4);
			float ph = hash12(vec2(pc, seed * 51.0));
			if (ph < (age - 0.35) * 1.1) {
				float lx = fract(uv.x / 3.4) * 3.4;
				float k = floor((lx - 0.6) / 0.46);
				float in_p = step(0.6, lx) * step(lx, 0.6 + 0.46 * 3.0) * step(abs(fract((lx - 0.6) / 0.46) - 0.5), 0.46)
					* step(1.05, uv.y) * step(uv.y, 1.72);
				// Mostly whole; the rest torn along a ragged diagonal (the
				// lower part ripped away, the top still pasted up).
				vec2 pq = vec2(fract((lx - 0.6) / 0.46), (uv.y - 1.05) / 0.67);
				float tear_k = hash12(vec2(k, pc));
				float line = 0.25 + 0.5 * (tear_k < 0.8 ? pq.x : 1.0 - pq.x) + 0.12 * vnoise_b(pq * 7.0 + k);
				float torn = tear_k < 0.6 ? 1.0 : step(line, pq.y);
				float pk = hash12(vec2(k, pc + seed));
				vec3 pcol = pk < 0.25 ? vec3(0.9, 0.85, 0.3) : (pk < 0.5 ? vec3(0.85, 0.35, 0.3)
					: (pk < 0.75 ? vec3(0.35, 0.55, 0.8) : vec3(0.92, 0.9, 0.85)));
				pcol *= 1.0 - 0.35 * step(abs(fract(uv.y / 0.12) - 0.5), 0.12) * step(uv.y, 1.5);   // print lines
				pcol = mix(pcol, vec3(0.75, 0.73, 0.68), age * 0.5);                                // faded
				albedo = mix(albedo, pcol, in_p * torn * detail);
			}
		}
		// Graffiti: one piece per 3.6 m slot of older street walls, of all
		// sizes – stickers and tags (0.45–0.9 m), pieces (1.1–1.8 m) and the
		// odd big wall piece (2.2–3.0 m) – sprayed onto the wall: faded by
		// sun and age, worn off in patches, the wall's grime showing through.
		// Never across a window.
		if (street_wall && has_graffiti && age > 0.3 && uv.y < 3.4) {
			float gc = floor(uv.x / 3.6) + 13.0;
			float gh = hash12(vec2(gc, seed * 23.0));
			// (The stone base course under the windows takes the most: no
			// windows to avoid, but kept below its top.)
			bool plinth = v_kind == KIND_STONE;
			if (gh < (age - 0.3) * (plinth ? 1.5 : 1.0)) {
				float lx = fract(uv.x / 3.6) * 3.6;
				float sk = fract(gh * 19.31);
				// (Base course: style = 10 + its height in quarter metres; its
				// foot is buried, its top is a kerb over the lot.)
				float ptop = (style - 10.0) * 0.25;
				// Analytic sill/pier/height clearance check (zero window_layout()
				// calls or fwidth() inside dynamic branches).
				float sz = 0.0;
				float x0 = 0.0;
				float y0 = 0.0;
				float clear = 0.0;
				float gf_sill = wall_curtain ? 0.14 * wall_csize.y : max(0.23 * wall_csize.y, 1.04);
				bool no_low_win = plinth || real_street_floor || solid_belt;
				if (plinth) {
					sz = min(mix(0.5, 1.3, fract(gh * 7.7)), ptop - 0.85);
					y0 = ptop - 0.2 - sz;
					x0 = 0.2 + (3.2 - sz) * fract(gh * 53.1);
					clear = 1.0;
				} else if (!wall_curtain) {
					sz = sk < 0.38 ? mix(0.45, 0.9, fract(gh * 7.7))
						: (sk < 0.84 ? mix(1.1, 1.8, fract(gh * 7.7)) : mix(2.2, 3.0, fract(gh * 7.7)));
					y0 = sz < 1.0 ? mix(0.9, 1.6, fract(gh * 3.3)) : mix(0.3, 0.5, fract(gh * 3.3));
					x0 = 0.2 + (3.2 - sz) * fract(gh * 53.1);
					if (no_low_win || (y0 + sz <= gf_sill - 0.06)) {
						clear = 1.0;
					} else {
						// Check if horizontal span [gx0, gx1] sits on a solid pier or corner.
						float gx0 = (gc - 13.0) * 3.6 + x0;
						float gx1 = gx0 + sz;
						float run_lo = wall_origin + wall_corner;
						float run_hi = wall_origin + face_w - wall_corner;
						bool on_corner = face_w > 1.0 && (gx1 <= run_lo - 0.05 || gx0 >= run_hi + 0.05);
						float bay_x0 = gx0 - run_lo;
						float bay_x1 = gx1 - run_lo;
						float bay_i = floor((bay_x0 + bay_x1) * 0.5 / wall_csize.x);
						float bay_c = (bay_i + 0.5) * wall_csize.x;
						float half_open = wall_whalf.x + 0.09;
						bool clear_bay = (bay_x1 < bay_c - half_open || bay_x0 > bay_c + half_open)
							&& (bay_x1 - bay_x0 < max(wall_csize.x - 2.0 * half_open, 0.0));
						if (on_corner || clear_bay) {
							clear = 1.0;
						} else {
							// Fallback: compact tag below the ground-floor sill.
							sz = mix(0.45, min(0.72, gf_sill - 0.32), fract(gh * 7.7));
							y0 = 0.24;
							x0 = 0.2 + (3.2 - sz) * fract(gh * 53.1);
							clear = step(0.40, sz);
						}
					}
				}
				vec2 q = vec2((lx - x0) / sz, 1.0 - (uv.y - y0) / sz);
				if (q.x > 0.0 && q.x < 1.0 && q.y > 0.0 && q.y < 1.0 && sz > 0.4) {
					if (clear > 0.5) {
						float id = floor(fract(gh * 97.13) * GRAFFITI_N);
						vec2 cell = vec2(mod(id, 8.0), floor(id / 8.0));
						// (A slight lean, mirrored now and then: the same piece
						// twice doesn't read as a stamp.)
						float flip = step(0.8, fract(gh * 41.7));
						vec2 qq = vec2(mix(q.x, 1.0 - q.x, flip), q.y);
						vec2 auv = (cell + qq) / vec2(8.0, 4.0);
						vec2 sc = vec2((flip > 0.5 ? -1.0 : 1.0) / (sz * 8.0), -1.0 / (sz * 4.0));
						vec4 g = textureGrad(graffiti_atlas, auv, uv_dx * sc, uv_dy * sc);
						// Worn: paint lost in patches and speckles where the
						// wall is rough, more the older the building.
						float wear = vnoise_b(uv * 3.1 + gh * 31.0) * 0.65 + vnoise_b(uv * 17.0 + gh * 5.0) * 0.35;
						float keep = smoothstep(0.08 + 0.2 * age, 0.3 + 0.2 * age, wear);
						float strength = mix(0.97, 0.8, age) * (0.85 + 0.15 * fract(gh * 13.7));
						// Faded: sun-bleached towards grey, a little of the
						// wall's colour through the thin coats.
						vec3 paint = mix(g.rgb, vec3(dot(g.rgb, vec3(0.3, 0.59, 0.11))), 0.08 + 0.17 * age);
						paint = mix(paint, base, 0.05 + 0.08 * age);
						// The wall's own shading (grime, streaks, mortar) carries on under it.
						float shade = clamp(dot(albedo, vec3(0.33)) / max(dot(base, vec3(0.33)), 0.04), 0.7, 1.1);
						albedo = mix(albedo, paint * shade, g.a * (0.5 + 0.5 * keep) * strength * detail);
					}
				}
			}
		}
		// Lit faces get per-floor & broad-block tonal drift (repaints, concrete
		// pours, weathered brick batches) so walls never look procedurally uniform.
		float floor_var = (hash12(vec2(floor(uv.y / 3.6), seed * 19.3)) - 0.5) * 0.065;
		albedo *= 1.0 + ((vnoise_b(uv * vec2(0.08, 0.03) + seed * 5.0) - 0.5) * 0.14 + floor_var) * detail;
	}
	if ((v_kind == KIND_STONE || v_kind == KIND_WALL) && uv.y >= 0.0 && uv.y < 0.78 && abs(v_world_normal.y) < 0.18) {
		float base_contact = 1.0 - smoothstep(0.02, 0.78, uv.y);
		albedo *= 1.0 - base_contact * detail * (0.34 + 0.09 * wetness);
	}
	// Preserve window reveal/sill normal relief (bend_n) when blending PBR
	// masonry detail up close instead of overwriting it.
	vec3 base_wn = relief > 0.0
		? normalize(mix(normalize(v_world_normal), bend_n, relief))
		: normalize(v_world_normal);
	if (relief > 0.0) {
		NORMAL = normalize((VIEW_MATRIX * vec4(base_wn, 0.0)).xyz);
	}
	{
	// Road decks (bridge approaches, viaducts, ramps: dark neutral kit tops)
	// get the streets' asphalt (ground.gdshader, 2026-11-21): darker, stone
	// aggregate faded by pixel size, a broad tone drift.
	float bl = dot(base, vec3(0.333));
	if (v_kind == KIND_BRIDGE_ROAD || (v_kind == KIND_TRIM && v_world_normal.y > 0.8 && bl < 0.3 && abs(base.r - base.b) < 0.04)) {  // (decks 0.2-0.26, stone 0.43)
		vec2 p = v_wpos.xz;
		float fpx = fwidth(p.x) + fwidth(p.y);
		float agg = (hash12(floor(p * 9.0)) - 0.5) * (1.0 - smoothstep(0.03, 0.12, fpx))
			+ (hash12(floor(p * 23.0) + 5.0) - 0.5) * 0.7 * (1.0 - smoothstep(0.01, 0.05, fpx));
		float drift = vnoise_b(p * 0.03 + 31.0) * 0.6 + vnoise_b(p * 0.12) * 0.4;
		agg *= pbr_on ? 0.0 : 1.0;
		// (The streets' own asphalt tone, ground.gdshader: a lighter deck read
		// as a pale slab where the approach meets Westbank's junction.)
		albedo = vec3(0.080, 0.078, 0.075) * (0.82 + 0.36 * drift) * (1.0 + 0.32 * agg);
		rough = 0.86 - 0.08 * agg;
		if (pbr_on) {
			float kd = pbr_fade(camera_distance);
			vec4 d = texture(asph_tex, p / 1.5);
			albedo *= mix(1.0, d.r * 2.0, 0.85 * kd);
			rough = mix(rough, d.a, 0.55 * kd * (1.0 - wetness));
			NORMAL = normalize((VIEW_MATRIX * vec4(pbr_flat_normal(d, normalize(v_world_normal), 0.63 * kd), 0.0)).xyz);
		}
		if (v_kind == KIND_BRIDGE_ROAD) {
			float across = abs(uv.y);
			float aa = max(fwidth(uv.y), 0.005);
			float centre = clamp((0.08 - abs(across - 0.25)) / aa + 0.5, 0.0, 1.0);
			float edge = clamp((0.08 - abs(across - 7.5)) / aa + 0.5, 0.0, 1.0);
			float dash = clamp((0.07 - abs(across - 3.8)) / aa + 0.5, 0.0, 1.0);
			float dash_end = abs(mod(uv.x + 4.5, 9.0) - 4.5) - 1.5;
			dash *= clamp(0.5 - dash_end / max(fwidth(uv.x), 0.01), 0.0, 1.0);
			// (Lanes start just past the junction box the approach lands in –
			// they used to begin 12–20 m up the deck, leaving a blank slab.)
			float coverage = min(1.0, 0.15 / aa) * smoothstep(UV2.y + 7.0, UV2.y + 9.0, uv.x);
			albedo = mix(albedo, vec3(0.70, 0.55, 0.22), centre * coverage);
			albedo = mix(albedo, vec3(0.75, 0.75, 0.70), max(edge, dash) * coverage);
			if (wetness > 0.08) {
				float bp = smoothstep(0.42, 0.72, vnoise_b(p * vec2(0.18, 0.14) + 17.0)) * smoothstep(0.15, 0.75, wetness);
				rough = mix(rough, 0.06, bp);
				vec3 to_e = normalize(CAMERA_POSITION_WORLD - v_wpos);
				float br_fres = pow(1.0 - clamp(dot(normalize(v_world_normal), to_e), 0.0, 1.0), 3.4);
				vec3 br_sky = mix(sky_horizon * 0.34, max(sky_horizon * 0.42, vec3(0.06, 0.08, 0.12)), night);
				emit += br_sky * mix(0.12, 0.75, br_fres) * (0.18 * wetness + 0.55 * bp);
			}
		}
	}
	}
	// Photographic wall detail (CC0 concrete_wall_008): weathered render /
	// concrete grain and relief on masonry (not glass: rough > 0.5), up close.
	if (pbr_on && (v_kind == KIND_WALL || v_kind == KIND_STONE) && rough > 0.5 && abs(v_world_normal.y) < 0.5) {
		float kw = pbr_fade(camera_distance) * (1.0 - front_insert);
		if (kw > 0.0) {
			bool brick = brick_d.a > 0.0;
			vec4 d = brick ? brick_d : texture(wall_tex, uv / 2.2);
			albedo *= brick ? 1.0 : mix(1.0, d.r * 2.0, 0.55 * kw);   // (brick: already in tex)
			rough = mix(rough, max(rough, d.a), 0.5 * kw);
			vec3 t_w = normalize(cross(vec3(0.0, 1.0, 0.0), normalize(v_world_normal)) + vec3(1e-4));
			vec2 nxy = (d.gb * 2.0 - 1.0) * (0.49 * kw * (1.0 - 0.35 * relief));
			vec3 nw = normalize(base_wn + t_w * nxy.x + vec3(0.0, 1.0, 0.0) * nxy.y);
			NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
		}
	}
	// Structures (2026-11-21): bridges, viaducts, pylons, parapets (kit TRIM
	// that isn't a road deck) and flat roofs get real material – painted steel
	// where the colour is saturated (the red bridge), concrete where neutral –
	// mapped in world metres along the dominant axis, faded with distance.
	bool deck = v_kind == KIND_TRIM && v_world_normal.y > 0.8 && dot(base, vec3(0.333)) < 0.3 && abs(base.r - base.b) < 0.04;
	if (pbr_on && !deck && rough > 0.45 && ((v_kind == KIND_TRIM) || (v_kind == KIND_ROOF && metal < 0.05))) {
		float ks = pbr_fade(camera_distance);
		if (ks > 0.0) {
			vec3 an = abs(v_world_normal);
			bool flat_s = an.y > max(an.x, an.z);
			vec2 tp = flat_s ? v_wpos.xz : (an.x > an.z ? v_wpos.zy : v_wpos.xy);
			float sat = max(base.r, max(base.g, base.b)) - min(base.r, min(base.g, base.b));
			bool painted = sat > 0.12 && v_kind == KIND_TRIM;
			vec4 d = painted ? texture(metal_tex, tp / 1.6) : texture(struct_tex, tp / 2.6);
			albedo *= mix(1.0, d.r * 2.0, (painted ? 0.45 : 0.6) * ks);
			rough = mix(rough, painted ? clamp(d.a, 0.35, 0.7) : d.a, 0.55 * ks);
			vec3 nw2 = flat_s ? pbr_flat_normal(d, normalize(v_world_normal), 0.7 * ks) : pbr_wall_normal(d, normalize(v_world_normal), 0.7 * ks);
			NORMAL = normalize((VIEW_MATRIX * vec4(nw2, 0.0)).xyz);
			if (painted) {
				metal = max(metal, 0.25 * ks);
			}
		}
	}
	// Trodden and driven-on tops of kits and structures – plazas, quays,
	// promenades, decks, platforms (wear pass 2026-11-25: plazas are kit
	// slabs drawn here, not by the ground shader, and stayed spotless pale
	// stone): broad grime patches and a dust tone at any distance, low
	// frequency only. Glass, signs and lamps are left alone.
	if (v_world_normal.y > 0.9 && (v_kind == KIND_WALL || v_kind == KIND_STONE || v_kind == KIND_TRIM || v_kind == KIND_BRIDGE_ROAD)) {
		vec2 pw = v_wpos.xz;
		float age_t = clamp(building_age(pw, 0.37) * 0.8 + 0.2, 0.0, 1.0);
		float g1 = vnoise_b(pw * 0.06 + 41.0) * 0.55 + vnoise_b(pw * 0.21 + 5.0) * 0.3 + vnoise_b(pw * 0.7 + 9.0) * 0.15;
		albedo *= 1.0 - (0.07 + 0.17 * age_t) * smoothstep(0.36, 0.84, g1);
		albedo = mix(albedo, albedo * vec3(0.86, 0.82, 0.76), 0.2 + 0.25 * age_t);
	}
	ALBEDO = albedo * (1.0 - 0.16 * wetness);
	float wet_rough = mix(rough, min(rough, 0.32), wetness * 0.75);
	ROUGHNESS = wet_rough;
	METALLIC = metal;
	SPECULAR = mix(0.28, 0.62, 1.0 - smoothstep(0.14, 0.52, wet_rough));
	EMISSION = emit;
	}
}
