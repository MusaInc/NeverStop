"""NEVER STOP Workshop kit: bolt-on battle gear fitted to each player body.

Run:  blender -b --factory-startup --python tools/blender/build_workshop_kit.py -- [out_dir] [only,ids]
      (default out_dir assets/vehicles/kit)

The car bodies are finished GLBs (WorldState). Every kit piece here is built
*on* the real body: points are ray-cast onto its surface (BVH), smoothed into
a clean panel shape, pushed out a few centimetres and given thickness, so
plates follow the tumblehome, the hips and the nose of each car instead of
standing off it as flat slabs. Lamps, the number plate, glass and wheel
arches are kept clear.

Per body, <out>/<body>.glb holds these objects (names are what
src/vehicle/car_visual.gd looks up):
  ram_1          push bar: powder-coated tube bull bar, brackets, spot lamps
  ram_2          spiked plough: raked, curved blade, gussets, teeth, hazard lip
  plate_l_<t>    left armour for plating tier t (1-3); plate_rt_<t> right
  plate_f_<t>    bonnet plate;  plate_r_<t> rear bumper armour
  cage_3         Juggernaut window cages + windscreen guard
  dropper_caltrops / dropper_mines   rear hopper / mine rack under the bumper
And <out>/kit.json: per body, exhaust tips (Godot coords) for NOS flames.
Shared pieces: <out>/spike_hub.glb, caltrop.glb, mine.glb.

Coordinates: Blender +Y forward, Z up (the bodies' own import space), which
the glTF exporter turns into Godot's -Z forward, Y up, matching the body.
Materials: kit_steel, kit_frame, kit_bolt, kit_lamp, kit_amber, kit_red,
hazard (Godot keys off these names: CarVisual.kit_mat).
"""
import json
import math
import os
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree

ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = ARGS[0] if ARGS and ARGS[0] else "assets/vehicles/kit"
ONLY = set(ARGS[1].split(",")) if len(ARGS) > 1 and ARGS[1] else set()
BODIES = ["kestrel", "marlin", "scout", "brute", "vanta", "goliath", "warden", "halcyon", "mammoth", "stiletto"]
SRC = "assets/vehicles"
os.makedirs(OUT, exist_ok=True)
DIMS = json.load(open(os.path.join(SRC, "bodies.json")))

# Surfaces a plate may sit on; anything else (glass, lamps, plates, tyres,
# arch liners, the interior) is a hole.
SOLID = {"paint", "paint2", "plastic", "trim", "carbon", "chrome", "reflector", "disc"}
LAMPS = ("lamp", "lens", "reflex", "plate")


# ------------------------------------------------------------------ materials
_mats = {}


def mat(name, rgb, rough=0.6, metal=0.0, emit=None):
    if name in _mats:
        return _mats[name]
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*rgb, 1.0)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    if emit:
        b.inputs["Emission Color"].default_value = (*emit, 1.0)
        b.inputs["Emission Strength"].default_value = 2.0
    _mats[name] = m
    return m


def M():
    return {
        "steel": mat("kit_steel", (0.30, 0.31, 0.32), 0.5, 0.75),
        "frame": mat("kit_frame", (0.035, 0.036, 0.04), 0.45, 0.3),
        "bolt": mat("kit_bolt", (0.7, 0.7, 0.72), 0.25, 1.0),
        "lamp": mat("kit_lamp", (0.9, 0.92, 0.95), 0.05, 0.0, (1.0, 0.95, 0.85)),
        "amber": mat("kit_amber", (1.0, 0.55, 0.05), 0.2, 0.0, (1.0, 0.5, 0.05)),
        "red": mat("kit_red", (0.9, 0.06, 0.04), 0.2, 0.0, (1.0, 0.05, 0.03)),
        "hazard": mat("hazard", (0.95, 0.7, 0.05), 0.5),
    }


# ------------------------------------------------------------------ mesh builders
class Builder:
    """Collects geometry for one exported object (several materials)."""

    def __init__(self, name):
        self.name = name
        self.bm = bmesh.new()
        self.mats = []

    def mi(self, m):
        if m not in self.mats:
            self.mats.append(m)
        return self.mats.index(m)

    def add(self, verts, faces, m, smooth=False):
        idx = self.mi(m)
        vs = [self.bm.verts.new(v) for v in verts]
        for f in faces:
            try:
                face = self.bm.faces.new([vs[i] for i in f])
            except ValueError:
                continue
            face.material_index = idx
            face.smooth = smooth
        return vs

    def box(self, size, at, m, basis=None):
        sx, sy, sz = size[0] / 2, size[1] / 2, size[2] / 2
        c = [Vector((x, y, z)) for x in (-sx, sx) for y in (-sy, sy) for z in (-sz, sz)]
        B = basis or Matrix.Identity(3)
        c = [B @ v + Vector(at) for v in c]
        faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
        self.add(c, faces, m)

    def bevel_box(self, size, at, m, basis=None, r=0.01):
        """A box with chamfered edges (catches a highlight on every edge)."""
        tmp = bmesh.new()
        bmesh.ops.create_cube(tmp, size=1.0)
        bmesh.ops.scale(tmp, vec=Vector(size), verts=tmp.verts)
        bmesh.ops.bevel(tmp, geom=list(tmp.edges), offset=min(r, min(size) * 0.45), segments=1, affect="EDGES", profile=0.5)
        B = (basis or Matrix.Identity(3)).to_4x4()
        B.translation = Vector(at)
        bmesh.ops.transform(tmp, matrix=B, verts=tmp.verts)
        self.merge(tmp, m)

    def merge(self, other, m, smooth=False):
        idx = self.mi(m)
        remap = {v: self.bm.verts.new(v.co) for v in other.verts}
        for f in other.faces:
            try:
                nf = self.bm.faces.new([remap[v] for v in f.verts])
            except ValueError:
                continue
            nf.material_index = idx
            nf.smooth = smooth
        other.free()

    def tube(self, pts, r, m, segs=10, caps=True):
        """A tube along a polyline (parallel-transported rings)."""
        pts = [Vector(p) for p in pts]
        if len(pts) < 2:
            return
        rings = []
        prev_n = None
        for i, p in enumerate(pts):
            t = (pts[min(i + 1, len(pts) - 1)] - pts[max(i - 1, 0)]).normalized()
            if prev_n is None:
                ref = Vector((0, 0, 1)) if abs(t.z) < 0.9 else Vector((1, 0, 0))
                n = t.cross(ref).normalized()
            else:
                n = (prev_n - t * prev_n.dot(t)).normalized()
            prev_n = n
            b = t.cross(n)
            rings.append([p + (n * math.cos(a) + b * math.sin(a)) * r for a in [2 * math.pi * k / segs for k in range(segs)]])
        verts = [v for ring in rings for v in ring]
        faces = []
        for i in range(len(rings) - 1):
            for k in range(segs):
                a, b2 = i * segs + k, i * segs + (k + 1) % segs
                faces.append((a, b2, b2 + segs, a + segs))
        if caps:
            faces.append(tuple(reversed(range(segs))))
            faces.append(tuple((len(rings) - 1) * segs + k for k in range(segs)))
        self.add(verts, faces, m, smooth=True)

    def cyl(self, a, b, r, m, segs=12, r2=None):
        a, b = Vector(a), Vector(b)
        ax = (b - a).normalized()
        ref = Vector((0, 0, 1)) if abs(ax.z) < 0.9 else Vector((1, 0, 0))
        n = ax.cross(ref).normalized()
        bb = ax.cross(n)
        r2 = r if r2 is None else r2
        ring0 = [a + (n * math.cos(t) + bb * math.sin(t)) * r for t in [2 * math.pi * k / segs for k in range(segs)]]
        ring1 = [b + (n * math.cos(t) + bb * math.sin(t)) * r2 for t in [2 * math.pi * k / segs for k in range(segs)]]
        faces = [(k, (k + 1) % segs, segs + (k + 1) % segs, segs + k) for k in range(segs)]
        faces.append(tuple(reversed(range(segs))))
        if r2 > 1e-4:
            faces.append(tuple(segs + k for k in range(segs)))
            self.add(ring0 + ring1, faces, m, smooth=True)
        else:
            tip = b
            vs = ring0 + [tip]
            faces = [(k, (k + 1) % segs, segs) for k in range(segs)] + [tuple(reversed(range(segs)))]
            self.add(vs, faces, m, smooth=False)

    def spike(self, base, d, r, length, m, sides=4):
        """A faceted, sharp spike (pyramid): reads as a blade edge."""
        d = Vector(d).normalized()
        self.cyl(base, Vector(base) + d * length, r, m, segs=sides, r2=0.0)

    def bolt(self, at, n, m, r=0.014):
        n = Vector(n).normalized()
        self.cyl(Vector(at) - n * 0.004, Vector(at) + n * 0.008, r, m, segs=6)

    def to_object(self, coll):
        me = bpy.data.meshes.new(self.name)
        bmesh.ops.remove_doubles(self.bm, verts=self.bm.verts, dist=1e-5)
        self.bm.normal_update()
        # Box-projected UVs at 1 unit = 1 m (what the detail maps expect).
        uv = self.bm.loops.layers.uv.new("UVMap")
        for f in self.bm.faces:
            n = f.normal
            ax = max(range(3), key=lambda k: abs(n[k]))
            for lp in f.loops:
                c = lp.vert.co
                lp[uv].uv = (c.y, c.z) if ax == 0 else (c.x, c.z) if ax == 1 else (c.x, c.y)
        self.bm.to_mesh(me)
        self.bm.free()
        for m in self.mats:
            me.materials.append(m)
        ob = bpy.data.objects.new(self.name, me)
        coll.objects.link(ob)
        return ob


def shell(b, grid, valid, nrm_fn, thick, m, edge_m=None):
    """A panel from a grid of surface points: front face, back face, rim.
    grid[i][j] is a Vector, valid[i][j] cell flags (cell i,j uses corners
    i..i+1, j..j+1). nrm_fn(p) -> outward normal for the thickness."""
    ni, nj = len(grid), len(grid[0])
    tmp = bmesh.new()
    front = {}
    back = {}

    def fv(i, j):
        if (i, j) not in front:
            p = grid[i][j]
            front[(i, j)] = tmp.verts.new(p)
            back[(i, j)] = tmp.verts.new(p - nrm_fn(p) * thick)
        return front[(i, j)], back[(i, j)]

    cells = set()
    for i in range(ni - 1):
        for j in range(nj - 1):
            if valid[i][j]:
                cells.add((i, j))
    for (i, j) in cells:
        a, a2 = fv(i, j)
        bb, b2 = fv(i + 1, j)
        c, c2 = fv(i + 1, j + 1)
        d, d2 = fv(i, j + 1)
        tmp.faces.new((a, bb, c, d))
        tmp.faces.new((d2, c2, b2, a2))
    # Rim: every cell edge without a neighbour across it.
    for (i, j) in cells:
        for (di, dj, e0, e1) in ((0, -1, (i, j), (i + 1, j)), (1, 0, (i + 1, j), (i + 1, j + 1)),
                                 (0, 1, (i + 1, j + 1), (i, j + 1)), (-1, 0, (i, j + 1), (i, j))):
            if (i + di, j + dj) not in cells:
                f0, b0 = fv(*e0)
                f1, b1 = fv(*e1)
                try:
                    tmp.faces.new((f1, f0, b0, b1))
                except ValueError:
                    pass
    bmesh.ops.recalc_face_normals(tmp, faces=tmp.faces)
    b.merge(tmp, m)


def blur(field, valid_pts, passes=2, k=1):
    """Box blur of a 2D float grid (None = no data)."""
    ni, nj = len(field), len(field[0])
    for _ in range(passes):
        out = [row[:] for row in field]
        for i in range(ni):
            for j in range(nj):
                if field[i][j] is None:
                    continue
                s, n = 0.0, 0
                for di in range(-k, k + 1):
                    for dj in range(-k, k + 1):
                        ii, jj = i + di, j + dj
                        if 0 <= ii < ni and 0 <= jj < nj and field[ii][jj] is not None:
                            s += field[ii][jj]
                            n += 1
                out[i][j] = s / n
        field = out
    return field


def fill_holes(field, reach):
    ni, nj = len(field), len(field[0])
    out = [row[:] for row in field]
    for i in range(ni):
        for j in range(nj):
            if field[i][j] is not None:
                continue
            cand = []
            for (di, dj) in ((1, 0), (0, 1)):
                a = b = None
                for t in range(1, reach + 1):
                    ii, jj = i - di * t, j - dj * t
                    if 0 <= ii < ni and 0 <= jj < nj and field[ii][jj] is not None:
                        a = field[ii][jj]
                        break
                for t in range(1, reach + 1):
                    ii, jj = i + di * t, j + dj * t
                    if 0 <= ii < ni and 0 <= jj < nj and field[ii][jj] is not None:
                        b = field[ii][jj]
                        break
                if a is not None and b is not None:
                    cand.append(max(a, b))
            if cand:
                out[i][j] = max(cand)
    return out


def dilate(field, k, fn=max):
    ni, nj = len(field), len(field[0])
    out = [row[:] for row in field]
    for i in range(ni):
        for j in range(nj):
            if field[i][j] is None:
                continue
            vals = [field[ii][jj] for ii in range(max(0, i - k), min(ni, i + k + 1))
                    for jj in range(max(0, j - k), min(nj, j + k + 1)) if field[ii][jj] is not None]
            out[i][j] = fn(vals)
    return out


def frange(a, b, step):
    n = max(1, int(round(abs(b - a) / step)))
    return [a + (b - a) * i / n for i in range(n + 1)]


# ------------------------------------------------------------------ body probe
class Body:
    def __init__(self, name):
        self.name = name
        bpy.ops.wm.read_factory_settings(use_empty=True)
        _mats.clear()
        bpy.ops.import_scene.gltf(filepath=os.path.join(SRC, name + ".glb"))
        self.ob = [o for o in bpy.context.scene.objects if o.type == "MESH"][0]
        self.me = self.ob.data
        dg = bpy.context.evaluated_depsgraph_get()
        self.bvh = BVHTree.FromObject(self.ob, dg)
        self.mat_names = [m.name.split(".")[0] if m else "" for m in self.me.materials]
        vs = [self.ob.matrix_world @ v.co for v in self.me.vertices]
        self.min = Vector((min(v.x for v in vs), min(v.y for v in vs), min(v.z for v in vs)))
        self.max = Vector((max(v.x for v in vs), max(v.y for v in vs), max(v.z for v in vs)))
        d = DIMS[name]
        self.W = self.max.x - self.min.x
        self.axles = d["axles"]  # [front y, rear y]
        self.wr = d["wheel_r"]
        self.ride = d["ride"]
        self.poly_mat = [p.material_index for p in self.me.polygons]

    def ray(self, o, d, maxd=20.0):
        loc, n, idx, dist = self.bvh.ray_cast(Vector(o), Vector(d).normalized(), maxd)
        if loc is None:
            return None, None, ""
        return loc, n, self.mat_names[self.poly_mat[idx]]

    def side(self, y, z, s):
        """Ray from outside the side (s=+1 right/+x, -1 left) at (y, z)."""
        return self.ray((s * 4.0, y, z), (-s, 0, 0))

    def near_wheel(self, y, z, pad):
        for ay in self.axles:
            if (y - ay) ** 2 + (z - self.wr) ** 2 < (self.wr + pad) ** 2:
                return True
        return False

    def belt(self, y, s=1):
        """Lowest side-glass z at y (the window line), or None."""
        for z in frange(self.min.z + 0.4, self.max.z, 0.02):
            loc, n, mname = self.side(y, z, s)
            if loc is not None and mname.startswith("glass"):
                return z
        return None

    def front_y(self, x, z):
        loc, n, mname = self.ray((x, 20.0, z), (0, -1, 0))
        return loc.y if loc is not None else None

    def rear_y(self, x, z):
        loc, n, mname = self.ray((x, -20.0, z), (0, 1, 0))
        return loc.y if loc is not None else None

    def mat_bounds(self, prefix):
        idx = {i for i, n in enumerate(self.mat_names) if n.startswith(prefix)}
        ps = [self.ob.matrix_world @ self.me.vertices[v].co for p in self.me.polygons if p.material_index in idx for v in p.vertices]
        if not ps:
            return None
        return (Vector((min(p.x for p in ps), min(p.y for p in ps), min(p.z for p in ps))),
                Vector((max(p.x for p in ps), max(p.y for p in ps), max(p.z for p in ps))))


# ------------------------------------------------------------------ side armour
def side_plates(B, s, tier, m):
    """One side's armour for a plating tier, as panels with gaps and bolts."""
    b = Builder(("plate_l_" if s < 0 else "plate_rt_") + str(tier))
    fy, ry = B.axles
    belt = B.belt(0.0, s) or (B.min.z + (B.max.z - B.min.z) * 0.55)
    sill = B.ride + 0.1
    if tier == 1:
        y0, y1 = ry + B.wr + 0.16, fy - B.wr - 0.16
        z0, z1 = sill + (belt - sill) * 0.22, sill + (belt - sill) * 0.72
        cuts = 2
    elif tier == 2:
        y0, y1 = ry + B.wr + 0.1, fy - B.wr - 0.1
        z0, z1 = sill + 0.02, belt - 0.07
        cuts = 3
    else:
        # Juggernaut: nose to tail, wrapped round the arches.
        y0, y1 = B.min.y + 0.32, B.max.y - 0.36
        z0, z1 = sill + 0.02, belt - 0.05
        cuts = 4
    step = 0.04
    ys = frange(y0, y1, step)
    zs = frange(z0, z1, step)
    xs = [[None] * len(zs) for _ in ys]
    for i, y in enumerate(ys):
        for j, z in enumerate(zs):
            if tier == 3 and B.near_wheel(y, z, 0.11):
                continue
            loc, n, mname = B.side(y, z, s)
            if loc is None or mname not in SOLID or abs(loc.x) < B.W * 0.3:
                continue
            xs[i][j] = abs(loc.x)
    # Bridge side intakes and scoops: a gap with plate on both sides (along
    # the car or up the side) is plated over, not left as a ragged hole.
    xs = fill_holes(xs, 10)
    # Clear door handles / creases: local max, then smooth into a panel.
    xs = dilate(xs, 2, max)
    xs = blur(xs, None, passes=3, k=2)
    off = 0.022
    grid = [[Vector((s * ((xs[i][j] or 0.0) + off), y, z)) for j, z in enumerate(zs)] for i, y in enumerate(ys)]
    has = [[xs[i][j] is not None for j in range(len(zs))] for i in range(len(ys))]
    seg = [int((ys[i] - y0) / max(y1 - y0, 0.01) * cuts * 0.9999) for i in range(len(ys))]
    valid = [[False] * (len(zs) - 1) for _ in range(len(ys) - 1)]
    for i in range(len(ys) - 1):
        for j in range(len(zs) - 1):
            ok = has[i][j] and has[i + 1][j] and has[i][j + 1] and has[i + 1][j + 1]
            # A gap between panels (one cell where the segment changes).
            ok = ok and seg[i] == seg[i + 1]
            valid[i][j] = ok
    shell(b, grid, valid, lambda p: Vector((s, 0, 0)), 0.016, m["steel"])
    # Bolts round each panel's edge (first/last valid row of each column).
    for k in range(cuts):
        cols = [i for i in range(len(ys) - 1) if seg[i] == k and any(valid[i])]
        if not cols:
            continue
        for i in (cols[0], cols[-1]):
            js = [j for j in range(len(zs) - 1) if valid[i][j]]
            if not js:
                continue
            for j in (js[0], js[-1]):
                p = grid[i + (1 if i == cols[0] else 0)][j + (1 if j == js[0] else 0)]
                b.bolt(p + Vector((s * 0.002, 0, 0)) + Vector((0, 0.03 if i == cols[0] else -0.03, 0.03 if j == js[0] else -0.03)), (s, 0, 0), m["bolt"])
        # Mid-edge bolts along the top and bottom on longer panels.
        if len(cols) > 8:
            mid = cols[len(cols) // 2]
            js = [j for j in range(len(zs) - 1) if valid[mid][j]]
            if js:
                for j in (js[0], js[-1]):
                    p = grid[mid][j + (1 if j == js[0] else 0)]
                    b.bolt(p + Vector((0, 0, 0.03 if j == js[0] else -0.03)), (s, 0, 0), m["bolt"])
    if tier >= 2:
        # A sill rail: square tube along the bottom edge.
        rail = []
        for i in range(0, len(ys), 2):
            col = [j for j in range(len(zs)) if has[i][j]]
            if col and not (tier == 3 and B.near_wheel(ys[i], zs[col[0]], 0.13)):
                rail.append(grid[i][col[0]] + Vector((s * 0.02, 0, -0.01)))
            elif len(rail) > 1:
                b.tube(rail, 0.024, m["frame"], segs=6)
                rail = []
        if len(rail) > 1:
            b.tube(rail, 0.024, m["frame"], segs=6)
    if tier == 3:
        # Arch guards: a heavy lip round each wheel opening.
        for ay in B.axles:
            arc = []
            for a in frange(0.15, math.pi - 0.15, 0.12):
                y = ay + math.cos(a) * (B.wr + 0.12)
                z = B.wr + math.sin(a) * (B.wr + 0.12)
                loc, n, mname = B.side(y, z, s)
                if loc is not None and mname in SOLID:
                    arc.append(Vector((s * (abs(loc.x) + 0.035), y, z)))
                elif len(arc) > 1:
                    b.tube(arc, 0.028, m["frame"], segs=6)
                    arc = []
            if len(arc) > 1:
                b.tube(arc, 0.028, m["frame"], segs=6)
    return b


def bonnet_plate(B, tier, m):
    b = Builder("plate_f_" + str(tier))
    # Where the bonnet is: centre line, front to the windscreen.
    hits = []
    for y in frange(B.max.y - 0.05, 0.0, 0.03):
        loc, n, mname = B.ray((0, y, 6.0), (0, 0, -1))
        if loc is None:
            continue
        if mname.startswith("glass"):
            break
        hits.append((y, loc.z, mname))
    if len(hits) < 5:
        return None
    ws_y = hits[-1][0]
    top = max(h[1] for h in hits)
    flat = [h for h in hits if h[1] > top - 0.16 and h[2] in SOLID]
    if not flat:
        return None
    y1 = ws_y + 0.12   # toward the front from the windscreen base
    y0 = max(h[0] for h in flat) - 0.1
    if y0 - y1 < 0.35:
        return None  # no real bonnet (cab-over)
    hw = B.W * (0.3 if tier == 1 else 0.36 if tier == 2 else 0.4)
    xs_ = frange(-hw, hw, 0.04)
    ys = frange(y1, y0, 0.04)
    zf = [[None] * len(ys) for _ in xs_]
    for i, x in enumerate(xs_):
        for j, y in enumerate(ys):
            loc, n, mname = B.ray((x, y, 6.0), (0, 0, -1))
            if loc is None or mname not in SOLID or loc.z < top - 0.3:
                continue
            zf[i][j] = loc.z
    zf = dilate(zf, 2, max)
    zf = blur(zf, None, passes=3, k=2)
    off = 0.02
    grid = [[Vector((x, y, (zf[i][j] or 0.0) + off)) for j, y in enumerate(ys)] for i, x in enumerate(xs_)]
    has = [[zf[i][j] is not None for j in range(len(ys))] for i in range(len(xs_))]
    valid = [[has[i][j] and has[i + 1][j] and has[i][j + 1] and has[i + 1][j + 1] for j in range(len(ys) - 1)] for i in range(len(xs_) - 1)]
    # Two panels with a centre gap.
    mid = (len(xs_) - 1) // 2
    for j in range(len(ys) - 1):
        valid[mid][j] = False
    shell(b, grid, valid, lambda p: Vector((0, 0, 1)), 0.014, m["steel"])
    for i in (0, mid - 1, mid + 1, len(xs_) - 2):
        for j in (0, len(ys) - 2):
            if 0 <= i < len(xs_) - 1 and valid[i][j]:
                p = grid[i + (1 if i in (0, mid + 1) else 0)][j + (1 if j == 0 else 0)]
                b.bolt(p + Vector((0.03 if i in (0, mid + 1) else -0.03, 0.03 if j == 0 else -0.03, 0.002)), (0, 0, 1), m["bolt"])
    if tier >= 2:
        # Raised ribs along each panel.
        for xi in (mid // 2, mid + (len(xs_) - mid) // 2):
            pts = [grid[xi][j] + Vector((0, 0, 0.012)) for j in range(1, len(ys) - 1) if has[xi][j]]
            if len(pts) > 2:
                b.tube(pts, 0.012, m["steel"], segs=6)
    if tier == 3:
        # Louvred intake over the centre gap.
        cy = (y0 + y1) * 0.5
        loc, n, mname = B.ray((0, cy, 6.0), (0, 0, -1))
        if loc is not None:
            b.bevel_box((0.34, 0.3, 0.06), (0, cy, loc.z + 0.05), m["frame"], r=0.012)
            for k in range(5):
                b.box((0.3, 0.012, 0.03), (0, cy - 0.11 + k * 0.055, loc.z + 0.085), m["steel"])
    return b


def rear_plate(B, tier, m):
    b = Builder("plate_r_" + str(tier))
    lamps = [B.mat_bounds(p) for p in ("lamp_tail", "lens_red", "lamp_rev")]
    lamps = [l for l in lamps if l]
    plate = B.mat_bounds("plate_rear")
    lamp_z = min([l[0].z for l in lamps if l[0].y < 0] + [B.max.z])
    z0 = B.ride + 0.12
    z1 = min(lamp_z - 0.04, z0 + (0.3 if tier == 1 else 0.42 if tier == 2 else 0.55))
    if z1 - z0 < 0.12:
        z1 = z0 + 0.2
    hw = B.W * (0.36 if tier == 1 else 0.42 if tier == 2 else 0.45)
    xs_ = frange(-hw, hw, 0.04)
    zs = frange(z0, z1, 0.035)
    yf = [[None] * len(zs) for _ in xs_]
    for i, x in enumerate(xs_):
        for j, z in enumerate(zs):
            loc, n, mname = B.ray((x, -20.0, z), (0, 1, 0))
            if loc is None or mname not in SOLID or loc.y > B.min.y + 0.6:
                continue
            yf[i][j] = loc.y
    yf = dilate(yf, 2, min)
    yf = blur(yf, None, passes=3, k=2)
    off = 0.024
    grid = [[Vector((x, (yf[i][j] or 0.0) - off, z)) for j, z in enumerate(zs)] for i, x in enumerate(xs_)]
    has = [[yf[i][j] is not None for j in range(len(zs))] for i in range(len(xs_))]

    def clear(x, z):
        # Keep the number plate (and its light) readable: a clean window.
        if plate and plate[0].y < 0 and plate[0].x - 0.05 < x < plate[1].x + 0.05 and plate[0].z - 0.05 < z < plate[1].z + 0.05:
            return False
        return True

    valid = [[has[i][j] and has[i + 1][j] and has[i][j + 1] and has[i + 1][j + 1]
              and clear((xs_[i] + xs_[i + 1]) / 2, (zs[j] + zs[j + 1]) / 2) for j in range(len(zs) - 1)] for i in range(len(xs_) - 1)]
    shell(b, grid, valid, lambda p: Vector((0, -1, 0)), 0.016, m["steel"])
    # Bolts along top and bottom edges.
    for i in range(1, len(xs_) - 1, max(2, (len(xs_) - 1) // 6)):
        js = [j for j in range(len(zs) - 1) if valid[i][j]]
        if js:
            for j in (js[0], js[-1]):
                p = grid[i][j + (1 if j == js[-1] else 0)]
                b.bolt(p + Vector((0, -0.002, 0.025 if j == js[0] else -0.025)), (0, -1, 0), m["bolt"])
    if tier >= 2:
        # A tow bar / step tube across the bottom.
        row = [grid[i][0] + Vector((0, -0.04, -0.02)) for i in range(len(xs_)) if has[i][0]]
        if len(row) > 2:
            b.tube(row, 0.026, m["frame"], segs=8)
    return b


def cage(B, m):
    b = Builder("cage_3")
    r = 0.013
    for s in (-1, 1):
        # Side glass outline in side view.
        cols = {}
        for y in frange(B.min.y + 0.4, B.max.y - 0.4, 0.04):
            zs = []
            for z in frange(B.min.z + 0.4, B.max.z, 0.025):
                loc, n, mname = B.side(y, z, s)
                if loc is not None and mname.startswith("glass"):
                    zs.append((z, abs(loc.x)))
            if len(zs) > 3:
                cols[y] = zs
        if not cols:
            continue
        ys = sorted(cols)
        # Split into windows by gaps in y.
        groups = [[ys[0]]]
        for y in ys[1:]:
            (groups[-1].append(y) if y - groups[-1][-1] < 0.09 else groups.append([y]))
        for g in groups:
            if g[-1] - g[0] < 0.25:
                continue
            nbars = max(2, int((g[-1] - g[0]) / 0.16))
            for k in range(nbars):
                y = g[0] + (g[-1] - g[0]) * (k + 0.5) / nbars
                yy = min(g, key=lambda q: abs(q - y))
                pts = [Vector((s * (x + 0.035), yy, z)) for z, x in cols[yy][1:-1]]
                if len(pts) > 1:
                    b.tube(pts, r, m["frame"], segs=6)
            for t in (0.3, 0.7):
                pts = []
                for y in g[1:-1]:
                    zs = cols[y]
                    z, x = zs[int(len(zs) * t)]
                    pts.append(Vector((s * (x + 0.035), y, z)))
                if len(pts) > 1:
                    b.tube(pts, r, m["frame"], segs=6)
            # Frame round the opening.
            top = [Vector((s * (cols[y][-2][1] + 0.035), y, cols[y][-2][0])) for y in g[1:-1]]
            bot = [Vector((s * (cols[y][1][1] + 0.035), y, cols[y][1][0])) for y in g[1:-1]]
            for line in (top, bot):
                if len(line) > 1:
                    b.tube(line, r * 1.5, m["frame"], segs=6)
    # Windscreen guard: bars down the screen's slope.
    for x in frange(-B.W * 0.3, B.W * 0.3, B.W * 0.15):
        pts = []
        for y in frange(B.max.y - 0.2, -0.2, 0.04):
            loc, n, mname = B.ray((x, y, 6.0), (0, 0, -1))
            if loc is not None and mname.startswith("glass"):
                pts.append(loc + n * 0.05)
            elif pts:
                break
        if len(pts) > 2:
            b.tube(pts[1:-1] if len(pts) > 4 else pts, r * 1.2, m["frame"], segs=6)
    return b


# ------------------------------------------------------------------ rams
def front_line(B, z, hw, ahead):
    xs = frange(-hw, hw, 0.05)
    ys = []
    for x in xs:
        y = B.front_y(x, z)
        ys.append(y if y is not None and y > B.max.y - 0.8 else None)
    good = [y for y in ys if y is not None]
    if not good:
        return []
    fb = min(good)
    ys = [y if y is not None else fb for y in ys]
    # Envelope: the bar clears everything ahead of it, then smooth.
    env = [max(ys[max(0, i - 2):i + 3]) for i in range(len(ys))]
    for _ in range(3):
        env = [sum(env[max(0, i - 2):i + 3]) / len(env[max(0, i - 2):i + 3]) for i in range(len(env))]
    return [Vector((x, y + ahead, z)) for x, y in zip(xs, env)]


def push_bar(B, m):
    b = Builder("ram_1")
    hl = B.mat_bounds("lamp_head")
    zb = B.ride + B.wr * 0.75
    zt = zb + 0.24
    if hl:
        zt = min(zt, hl[0].z - 0.02)
    hw = B.W * 0.42
    low = front_line(B, zb, hw, 0.13)
    high = front_line(B, zt, B.W * 0.3, 0.12)
    if not low:
        return None
    # Main bar, ends swept back.
    lo = [p.copy() for p in low]
    for p in lo:
        k = abs(p.x) / hw
        p.y -= 0.1 * k ** 4
    b.tube(lo, 0.034, m["frame"], segs=12)
    if high:
        # Top hoop: down to the main bar at each end.
        hp = [p.copy() for p in high]
        yf = max(p.y for p in hp)
        for p in hp:
            p.y = max(p.y, yf - 0.03)
        left = [Vector((hp[0].x - 0.02, hp[0].y, zb + (zt - zb) * t)) for t in (0.0, 0.35, 0.7)]
        right = [Vector((hp[-1].x + 0.02, hp[-1].y, zb + (zt - zb) * t)) for t in (0.7, 0.35, 0.0)]
        b.tube(left + hp + right, 0.028, m["frame"], segs=10)
        # Uprights and lamps.
        for sx in (-1, 1):
            x = sx * B.W * 0.13
            p_top = min(hp, key=lambda q: abs(q.x - x))
            b.tube([Vector((x, p_top.y + 0.01, zb - 0.12)), Vector((x, p_top.y + 0.01, zt))], 0.026, m["frame"], segs=10)
            # Spot lamp on the top hoop.
            lx = sx * B.W * 0.22
            p_l = min(hp, key=lambda q: abs(q.x - lx))
            c = Vector((lx, p_l.y + 0.02, zt + 0.075))
            b.cyl(c + Vector((0, -0.07, 0)), c + Vector((0, 0.03, 0)), 0.06, m["frame"], segs=16)
            b.cyl(c + Vector((0, 0.03, 0)), c + Vector((0, 0.04, 0)), 0.052, m["lamp"], segs=16)
            b.box((0.03, 0.03, 0.07), (lx, p_l.y, zt + 0.03), m["frame"])
    # Skid plate under the uprights, and brackets back into the bumper.
    if high:
        yy = max(p.y for p in low) - 0.02
        b.bevel_box((B.W * 0.3, 0.012, 0.12), (0, yy - 0.02, zb - 0.08), m["steel"],
                    Matrix.Rotation(math.radians(-25), 3, "X"), r=0.004)
    for sx in (-1, 1):
        x = sx * B.W * 0.3
        fy = B.front_y(x, zb) or (B.max.y - 0.2)
        p = min(low, key=lambda q: abs(q.x - x))
        L = max(p.y - fy + 0.12, 0.08)
        b.bevel_box((0.05, L, 0.07), (x, p.y - L * 0.5, zb), m["frame"], r=0.006)
        b.bolt(Vector((x + sx * 0.026, p.y - L * 0.6, zb)), (sx, 0, 0), m["bolt"], r=0.01)
    return b


def plough(B, m):
    b = Builder("ram_2")
    hl = B.mat_bounds("lamp_head")
    z0 = B.ride + 0.04
    z1 = B.ride + B.wr * 1.55
    if hl:
        z1 = min(z1, hl[0].z - 0.03)
    hw = B.W * 0.53
    ref = front_line(B, (z0 + z1) * 0.5, B.W * 0.45, 0.0)
    if not ref:
        return None
    y_nose = max(p.y for p in ref)
    xs = frange(-hw, hw, 0.05)
    vs = frange(0.0, 1.0, 0.1)
    grid = []
    for x in xs:
        col = []
        k = abs(x) / hw
        for v in vs:
            # V in plan, concave face, top raked forward.
            y = y_nose + 0.26 - 0.32 * k ** 1.6 - 0.07 * math.sin(math.pi * v) + 0.06 * v
            z = z0 + (z1 - z0) * v
            col.append(Vector((x, y, z)))
        grid.append(col)
    valid = [[True] * (len(vs) - 1) for _ in range(len(xs) - 1)]

    def nrm(p):
        k = p.x / hw
        n = Vector((0.45 * k, 1.0, 0.1))
        return n.normalized()

    shell(b, grid, valid, nrm, 0.03, m["steel"])
    # Hazard chevron lip along the top edge (the stripes are a shader).
    top = [col[-1] + Vector((0, 0.005, 0.0)) for col in grid]
    lip = [[p + Vector((0, 0.0, -0.08)), p + Vector((0, 0.0, 0.0))] for p in top]
    shell(b, [[q + Vector((0, 0.012, 0)) for q in pair] for pair in lip], [[True] for _ in range(len(lip) - 1)],
          lambda p: Vector((0, 1, 0)), 0.01, m["hazard"])
    # Reinforced bottom edge and teeth.
    bot = [col[0] + Vector((0, 0.0, 0.0)) for col in grid]
    b.tube(bot, 0.028, m["frame"], segs=8)
    n_teeth = 9
    for k in range(n_teeth):
        t = (k + 0.5) / n_teeth
        i = int(t * (len(xs) - 1))
        p = grid[i][1]
        d = (nrm(p) + Vector((0, 0, -0.25))).normalized()
        b.spike(p + d * 0.01, d, 0.045, 0.3 if k % 2 == 0 else 0.22, m["bolt"], sides=4)
    # Gussets and arms back into the chassis.
    for sx in (-1, 1):
        x = sx * B.W * 0.27
        i = min(range(len(xs)), key=lambda q: abs(xs[q] - x))
        p_mid = grid[i][len(vs) // 2]
        fy = B.front_y(x, (z0 + z1) * 0.5) or (B.max.y - 0.2)
        L = max(p_mid.y - fy + 0.15, 0.1)
        b.bevel_box((0.06, L, 0.09), (x, p_mid.y - L * 0.5 - 0.02, p_mid.z), m["frame"], r=0.008)
        b.bevel_box((0.03, 0.2, z1 - z0 - 0.06), (x, p_mid.y - 0.12, p_mid.z), m["frame"], r=0.006)
        b.cyl(Vector((x - 0.06, p_mid.y - 0.16, p_mid.z)), Vector((x + 0.06, p_mid.y - 0.16, p_mid.z)), 0.03, m["bolt"], segs=8)
    # Bolt heads across the face.
    for i in range(2, len(xs) - 2, 4):
        for vi in (2, len(vs) - 3):
            p = grid[i][vi]
            b.bolt(p + nrm(p) * 0.001, nrm(p), m["bolt"], r=0.013)
    return b


# ------------------------------------------------------------------ rear droppers
def dropper(B, kind, m):
    b = Builder("dropper_" + kind)
    z = B.ride + 0.2
    ry = B.rear_y(0.0, z + 0.05)
    if ry is None or ry > B.min.y + 0.8:
        ry = B.min.y + 0.1
    w = min(B.W * 0.42, 0.8)
    y = ry - 0.13
    # Hopper body with a sloped chute.
    b.bevel_box((w, 0.22, 0.15), (0, y, z), m["frame"], r=0.015)
    b.bevel_box((w * 0.86, 0.1, 0.05), (0, y - 0.11, z - 0.075), m["steel"],
                Matrix.Rotation(math.radians(30), 3, "X"), r=0.008)
    # Hazard band and brackets.
    b.box((w + 0.004, 0.226, 0.035), (0, y, z + 0.035), m["hazard"])
    for sx in (-1, 1):
        b.bevel_box((0.04, 0.2, 0.04), (sx * w * 0.4, y + 0.12, z + 0.04), m["frame"], r=0.005)
        # Warning lamps on the corners.
        lc = Vector((sx * (w * 0.5 - 0.04), y - 0.112, z + 0.04))
        b.cyl(lc, lc + Vector((0, -0.02, 0)), 0.022, m["amber" if kind == "caltrops" else "red"], segs=10)
    if kind == "mines":
        # A rack of mines on top of the hopper, visible behind the car.
        for k in range(3):
            c = Vector((-w * 0.3 + k * w * 0.3, y - 0.02, z + 0.1))
            b.cyl(c, c + Vector((0, 0, 0.045)), 0.075, m["steel"], segs=14)
            b.cyl(c + Vector((0, 0, 0.045)), c + Vector((0, 0, 0.06)), 0.03, m["red"], segs=8)
    else:
        # Slot grille on the hopper face.
        for k in range(4):
            b.box((w * 0.7, 0.006, 0.012), (0, y - 0.112, z - 0.03 + k * 0.022), m["steel"])
    return b


# ------------------------------------------------------------------ exhausts
def exhausts(B):
    """Exhaust tips (Godot coords) for NOS flames: chrome/trim islands low at the rear."""
    idx = {i for i, n in enumerate(B.mat_names) if n in ("chrome", "trim", "carbon")}
    ymin = B.min.y
    pts = []
    for p in B.me.polygons:
        if p.material_index not in idx:
            continue
        c = B.ob.matrix_world @ p.center
        if c.y < ymin + 0.3 and c.z < 0.62 and abs(p.normal.y) < 0.5:
            pts.append(c)
    tips = []
    if pts:
        pts.sort(key=lambda q: q.x)
        groups = [[pts[0]]]
        for q in pts[1:]:
            (groups[-1].append(q) if q.x - groups[-1][-1].x < 0.08 else groups.append([q]))
        for g in groups:
            if len(g) < 6:
                continue
            c = sum(g, Vector()) / len(g)
            tips.append(Vector((c.x, min(q.y for q in g), c.z)))
    tips = [t for t in tips if abs(t.x) < B.W * 0.36][:4]
    if not tips:
        ry = B.rear_y(B.W * 0.3, B.ride + 0.18) or B.min.y
        tips = [Vector((B.W * 0.3, ry - 0.02, B.ride + 0.18))]
    # Blender (x, y, z) -> Godot (x, z, -y)
    return [[round(t.x, 3), round(t.z, 3), round(-t.y, 3)] for t in tips]


# ------------------------------------------------------------------ export
def export(path, objs):
    bpy.ops.object.select_all(action="DESELECT")
    for o in objs:
        o.select_set(True)
    bpy.ops.export_scene.gltf(filepath=path, export_format="GLB", use_selection=True, export_apply=True,
                              export_yup=True, export_materials="EXPORT", export_normals=True, export_texcoords=True)


def shade(ob, angle=35):
    me = ob.data
    for p in me.polygons:
        p.use_smooth = True
    try:
        me.set_sharp_from_angle(angle=math.radians(angle))
    except AttributeError:
        pass


def build_body(name):
    B = Body(name)
    m = M()
    coll = bpy.data.collections.new("kit")
    bpy.context.scene.collection.children.link(coll)
    out = []
    for bld in [push_bar(B, m), plough(B, m)]:
        if bld:
            out.append(bld.to_object(coll))
    for t in (1, 2, 3):
        for s in (-1, 1):
            out.append(side_plates(B, s, t, m).to_object(coll))
        bp = bonnet_plate(B, t, m)
        if bp:
            out.append(bp.to_object(coll))
        out.append(rear_plate(B, t, m).to_object(coll))
    out.append(cage(B, m).to_object(coll))
    for kind in ("caltrops", "mines"):
        out.append(dropper(B, kind, m).to_object(coll))
    for o in out:
        shade(o)
    tips = exhausts(B)
    export(os.path.join(OUT, name + ".glb"), out)
    print("KIT", name, [o.name for o in out], "tris", sum(len(o.data.polygons) for o in out), "exhaust", tips)
    return {"exhaust": tips}


def build_shared():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    _mats.clear()
    m = M()
    coll = bpy.data.collections.new("kit")
    bpy.context.scene.collection.children.link(coll)
    # Spike hub: unit wheel radius, hub face at x=0, pointing +x.
    b = Builder("spike_hub")
    b.cyl((0, 0, 0), (0.05, 0, 0), 0.42, m["frame"], segs=24)
    b.cyl((0.05, 0, 0), (0.09, 0, 0), 0.3, m["steel"], segs=24, r2=0.22)
    for k in range(8):
        a = 2 * math.pi * k / 8
        p = Vector((0.06, math.cos(a) * 0.3, math.sin(a) * 0.3))
        b.bolt(p, (1, 0, 0), m["bolt"], r=0.03)
    for k in range(5):
        a = 2 * math.pi * k / 5 + 0.3
        base = Vector((0.07, math.cos(a) * 0.2, math.sin(a) * 0.2))
        d = Vector((1.0, math.cos(a) * 0.35, math.sin(a) * 0.35))
        b.spike(base, d, 0.07, 0.42, m["bolt"], sides=4)
    b.cyl((0.09, 0, 0), (0.18, 0, 0), 0.12, m["frame"], segs=16)
    b.spike((0.18, 0, 0), (1, 0, 0), 0.1, 0.5, m["bolt"], sides=6)
    objs = [b.to_object(coll)]
    # Caltrop: four spikes at tetrahedral angles (one always points up).
    c = Builder("caltrop")
    dirs = [Vector((0, 0, 1)), Vector((0.943, 0, -0.333)), Vector((-0.471, 0.816, -0.333)), Vector((-0.471, -0.816, -0.333))]
    for d in dirs:
        c.spike(Vector((0, 0, 0)) - d * 0.01, d, 0.018, 0.11, m["bolt"], sides=4)
    c.cyl((0, 0, -0.012), (0, 0, 0.012), 0.022, m["steel"], segs=8)
    ob = c.to_object(coll)
    ob.location.z = 0.037  # resting on three points
    objs.append(ob)
    # Mine: ribbed disc, domed sensor, lamp separate.
    mn = Builder("mine")
    mn.cyl((0, 0, 0), (0, 0, 0.05), 0.4, m["frame"], segs=24, r2=0.38)
    mn.cyl((0, 0, 0.05), (0, 0, 0.11), 0.38, m["steel"], segs=24, r2=0.3)
    for k in range(12):
        a = 2 * math.pi * k / 12
        mn.box((0.07, 0.025, 0.04), (math.cos(a) * 0.36, math.sin(a) * 0.36, 0.08), m["frame"],
               Matrix.Rotation(a, 3, "Z"))
    mn.cyl((0, 0, 0.11), (0, 0, 0.15), 0.16, m["frame"], segs=16, r2=0.12)
    mn.box((0.5, 0.06, 0.012), (0, 0, 0.058), m["hazard"])
    mn.box((0.06, 0.5, 0.012), (0, 0, 0.058), m["hazard"])
    objs.append(mn.to_object(coll))
    lamp = Builder("mine_lamp")
    lamp.cyl((0, 0, 0.15), (0, 0, 0.19), 0.06, m["red"], segs=12, r2=0.035)
    objs.append(lamp.to_object(coll))
    for o in objs:
        shade(o)
    for o in objs:
        bpy.ops.object.select_all(action="DESELECT")
    export(os.path.join(OUT, "spike_hub.glb"), objs[:1])
    export(os.path.join(OUT, "caltrop.glb"), objs[1:2])
    export(os.path.join(OUT, "mine.glb"), objs[2:4])
    print("KIT shared done")


def main():
    meta_path = os.path.join(OUT, "kit.json")
    meta = json.load(open(meta_path)) if os.path.exists(meta_path) else {}
    for name in BODIES:
        if ONLY and name not in ONLY:
            continue
        meta[name] = build_body(name)
    if not ONLY or "shared" in ONLY:
        build_shared()
    json.dump(meta, open(meta_path, "w"), indent=1, sort_keys=True)


main()
