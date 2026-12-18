#!/usr/bin/env python3
"""Writes the I-06 test fixtures (own work, no third-party assets; adapted from spikes/R-03).

Every file holds the same scene in a different format, unit and up-axis: two 1 m cubes,
"BoxA" (red) centred 0.5 m above the origin and "BoxB" (blue) 2 m along +X, both resting on
the floor. Imported correctly, the scene's model-space (metres, Z up) bounds are
    min (-0.5, -0.5, 0)  max (2.5, 0.5, 1)        i.e. 3 x 1 x 1 m, on the floor.
The file name states how each file is authored (cm = centimetres, mm = millimetres, zup = Z up;
otherwise metres and Y up).

usage: make-fixtures.py <out-dir>
  Optional steps (skipped when missing, so committed fixtures stay as they are):
  - ASSIMP_CLI=<path to an untrimmed `assimp` command-line tool>: writes the FBX and 3DS files.
  - the `pxr` module (`pip install usd-core`): writes the binary USD files.
"""
import base64, json, os, shutil, struct, subprocess, sys, tempfile, zipfile

out = os.path.abspath(sys.argv[1])
os.makedirs(out, exist_ok=True)

V = [(-.5, -.5, -.5), (.5, -.5, -.5), (.5, .5, -.5), (-.5, .5, -.5), (-.5, -.5, .5), (.5, -.5, .5), (.5, .5, .5), (-.5, .5, .5)]
QUADS = [(0, 3, 2, 1), (4, 5, 6, 7), (0, 1, 5, 4), (2, 3, 7, 6), (1, 2, 6, 5), (3, 0, 4, 7)]  # outward CCW
BOXES = [("BoxA", (0, .5, 0), (0.9, 0.1, 0.1)), ("BoxB", (2, .5, 0), (0.1, 0.2, 0.9))]   # centres, metres, Y up


def zup(p):
    """Y-up (x, y, z) -> the same point in Z-up axes (x, -z, y)."""
    return (p[0], -p[2], p[1])


def w(name, data):
    with open(os.path.join(out, name), "wb" if isinstance(data, bytes) else "w") as f:
        f.write(data)


def tris():
    return [(q[0], q[1], q[2]) for q in QUADS] + [(q[0], q[2], q[3]) for q in QUADS]


def box_points(centre, scale=1.0, z_up=False):
    pts = [tuple((v[k] + centre[k]) for k in range(3)) for v in V]
    if z_up:
        pts = [zup(p) for p in pts]
    return [tuple(c * scale for c in p) for p in pts]


# ---- OBJ + MTL: metres, Y up (and a Z-up copy for the up-axis override test)
def write_obj(name, scale, z_up, mtl=True):
    lines = ["mtllib cubes.mtl"] if mtl else []
    base = 1
    for n, c, _ in BOXES:
        lines.append(f"o {n}")
        lines += ["v %g %g %g" % p for p in box_points(c, scale, z_up)]
        if mtl:
            lines.append(f"usemtl {n}_mat")
        lines += ["f " + " ".join(str(i + base) for i in q) for q in QUADS]
        base += 8
    w(name, "\n".join(lines) + "\n")


write_obj("cubes.obj", 1, False)
write_obj("cubes_zup.obj", 1, True)
w("cubes.mtl", "".join(f"newmtl {n}_mat\nKd {c[0]} {c[1]} {c[2]}\nKa 0 0 0\n\n" for n, _, c in BOXES))

# ---- binary STL: millimetres, Z up (the CAD / 3D-printing convention)
facets = []
for n, c, _ in BOXES:
    P = box_points(c, 1000, True)
    for t in tris():
        facets.append([P[i] for i in t])
stl = b"VisionStage I-06 fixture".ljust(80, b" ") + struct.pack("<I", len(facets))
for a, b, cc in facets:
    stl += struct.pack("<3f", 0, 0, 0) + struct.pack("<9f", *a, *b, *cc) + b"\0\0"
w("cubes_mm_zup.stl", stl)

# ---- PLY ascii with per-vertex colour: metres, Y up
verts, faces = [], []
for k, (n, c, col) in enumerate(BOXES):
    verts += [(*p, *[int(255 * t) for t in col]) for p in box_points(c)]
    faces += [tuple(i + 8 * k for i in q) for q in QUADS]
ply = ["ply", "format ascii 1.0", "comment VisionStage I-06 fixture", f"element vertex {len(verts)}",
       "property float x", "property float y", "property float z", "property uchar red", "property uchar green", "property uchar blue",
       f"element face {len(faces)}", "property list uchar int vertex_indices", "end_header"]
ply += ["%g %g %g %d %d %d" % v for v in verts] + ["4 %d %d %d %d" % f for f in faces]
w("cubes.ply", "\n".join(ply) + "\n")


# ---- USDA: hierarchy Root/BoxA/BoxA_mesh, in centimetres Y up, and in metres Z up
def usda(scale, z_up, meters_per_unit, up):
    def mesh(n, centre, col):
        t = zup(centre) if z_up else centre
        pts = ", ".join("(%g, %g, %g)" % tuple(k * scale for k in (zup(v) if z_up else v)) for v in V)
        cnt = ", ".join("4" for _ in QUADS)
        idx = ", ".join(str(i) for q in QUADS for i in q)
        return f'''    def Xform "{n}"
    {{
        double3 xformOp:translate = ({t[0] * scale:g}, {t[1] * scale:g}, {t[2] * scale:g})
        uniform token[] xformOpOrder = ["xformOp:translate"]
        def Mesh "{n}_mesh"
        {{
            int[] faceVertexCounts = [{cnt}]
            int[] faceVertexIndices = [{idx}]
            point3f[] points = [{pts}]
            color3f[] primvars:displayColor = [({col[0]}, {col[1]}, {col[2]})]
            uniform token subdivisionScheme = "none"
        }}
    }}
'''
    head = f'#usda 1.0\n(\n    defaultPrim = "Root"\n    doc = "VisionStage I-06 fixture (with a ) in a string)"\n'
    head += f"    metersPerUnit = {meters_per_unit}\n    upAxis = \"{up}\"\n)\n\n"
    return head + 'def Xform "Root"\n{\n' + "".join(mesh(n, c, col) for n, c, col in BOXES) + "}\n"


usda_cm = usda(100, False, 0.01, "Y")
w("cubes_cm.usda", usda_cm)
w("cubes_m_zup.usda", usda(1, True, 1, "Z"))


def write_usdz(path, name, data):
    """A USDZ: an uncompressed ZIP whose entries start on 64-byte boundaries."""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        zi = zipfile.ZipInfo(name)
        zi.compress_type = zipfile.ZIP_STORED
        hdr = 30 + len(name.encode())
        pad = (-hdr) % 64
        if 0 < pad < 4:
            pad += 64
        zi.extra = (b"\x00\x00" + struct.pack("<H", pad - 4) + b"\0" * (pad - 4)) if pad else b""
        z.writestr(zi, data)


write_usdz(os.path.join(out, "cubes_cm.usdz"), "cubes_cm.usda", usda_cm.encode())

# ---- USDC (binary crate) and a USDZ holding it, via OpenUSD's Python module if installed
try:
    from pxr import Usd, UsdUtils
    tmp = tempfile.mkdtemp()
    src = os.path.join(tmp, "src.usda")
    with open(src, "w") as f:
        f.write(usda(100, True, 0.01, "Z"))
    Usd.Stage.Open(src).Export(os.path.join(out, "cubes_cm_zup.usdc"))
    shutil.copy(os.path.join(out, "cubes_cm_zup.usdc"), os.path.join(tmp, "cubes_cm_zup.usdc"))
    UsdUtils.CreateNewUsdzPackage(os.path.join(tmp, "cubes_cm_zup.usdc"), os.path.join(out, "cubes_crate_cm_zup.usdz"))
except ImportError:
    print("pxr not installed: USDC fixtures skipped")

# ---- glTF 2.0 (embedded buffer) and GLB: metres, Y up, one shared mesh under two nodes
pos, nrm, idx = [], [], []
FACE_N = [(0, 0, -1), (0, 0, 1), (0, -1, 0), (0, 1, 0), (1, 0, 0), (-1, 0, 0)]
for q, nv in zip(QUADS, FACE_N):
    b = len(pos)
    for i in q:
        pos.append(V[i]); nrm.append(nv)
    idx += [b, b + 1, b + 2, b, b + 2, b + 3]
pb = b"".join(struct.pack("<3f", *p) for p in pos)
nb = b"".join(struct.pack("<3f", *p) for p in nrm)
ib = b"".join(struct.pack("<H", i) for i in idx)
buf = pb + nb + ib


def gltf(uri):
    return {"asset": {"version": "2.0", "generator": "VisionStage I-06 fixture"}, "scene": 0,
            "scenes": [{"nodes": [0]}],
            "nodes": [{"name": "Cubes", "children": [1, 2]}] + [{"name": n, "mesh": 0, "translation": list(p)} for n, p, _ in BOXES],
            "meshes": [{"name": "Cube", "primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1}, "indices": 2, "material": 0}]}],
            "materials": [{"name": "red", "pbrMetallicRoughness": {"baseColorFactor": [.9, .1, .1, 1], "metallicFactor": 0, "roughnessFactor": .6}}],
            "buffers": [{"byteLength": len(buf), **({"uri": uri} if uri else {})}],
            "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": len(pb), "target": 34962},
                            {"buffer": 0, "byteOffset": len(pb), "byteLength": len(nb), "target": 34962},
                            {"buffer": 0, "byteOffset": len(pb) + len(nb), "byteLength": len(ib), "target": 34963}],
            "accessors": [{"bufferView": 0, "componentType": 5126, "count": len(pos), "type": "VEC3", "min": [-.5] * 3, "max": [.5] * 3},
                          {"bufferView": 1, "componentType": 5126, "count": len(nrm), "type": "VEC3"},
                          {"bufferView": 2, "componentType": 5123, "count": len(idx), "type": "SCALAR"}]}


w("cubes.gltf", json.dumps(gltf("data:application/octet-stream;base64," + base64.b64encode(buf).decode())))
js = json.dumps(gltf(None)).encode()
js += b" " * ((-len(js)) % 4)
bb = buf + b"\0" * ((-len(buf)) % 4)
w("cubes.glb", struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bb)) + struct.pack("<II", len(js), 0x4E4F534A) + js
  + struct.pack("<II", len(bb), 0x004E4942) + bb)


# ---- COLLADA: centimetres, Z up (Assimp applies both itself)
def dae_geom(n):
    pts = " ".join("%g %g %g" % tuple(k * 100 for k in v) for v in V)
    p = " ".join(str(i) for q in QUADS for i in q)
    vc = " ".join("4" for _ in QUADS)
    return (f'<geometry id="{n}-geom" name="{n}"><mesh><source id="{n}-pos"><float_array id="{n}-pos-a" count="24">{pts}</float_array>'
            f'<technique_common><accessor source="#{n}-pos-a" count="8" stride="3"><param name="X" type="float"/><param name="Y" type="float"/>'
            f'<param name="Z" type="float"/></accessor></technique_common></source><vertices id="{n}-vtx"><input semantic="POSITION" source="#{n}-pos"/>'
            f'</vertices><polylist count="6" material="m"><input semantic="VERTEX" source="#{n}-vtx" offset="0"/><vcount>{vc}</vcount><p>{p}</p>'
            f'</polylist></mesh></geometry>')


dae = ('<?xml version="1.0" encoding="utf-8"?>\n<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">'
       '<asset><unit name="centimeter" meter="0.01"/><up_axis>Z_UP</up_axis></asset>')
dae += "<library_geometries>" + "".join(dae_geom(n) for n, _, _ in BOXES) + '</library_geometries><library_visual_scenes><visual_scene id="S">'
for n, c, _ in BOXES:
    t = zup(c)
    dae += f'<node id="{n}" name="{n}"><translate>{t[0] * 100:g} {t[1] * 100:g} {t[2] * 100:g}</translate><instance_geometry url="#{n}-geom"/></node>'
dae += '</visual_scene></library_visual_scenes><scene><instance_visual_scene url="#S"/></scene></COLLADA>\n'
w("cubes_cm_zup.dae", dae)

# ---- FBX and 3DS through Assimp's exporters (from temporary OBJ files)
cli = os.environ.get("ASSIMP_CLI")
if cli:
    tmp = tempfile.mkdtemp()
    cwd = os.getcwd()
    os.chdir(tmp)
    try:
        def export(src_name, scale, z_up, dst, fmt):
            write_obj_to = os.path.join(tmp, src_name)
            lines = []
            base = 1
            for n, c, _ in BOXES:
                lines.append(f"o {n}")
                lines += ["v %g %g %g" % p for p in box_points(c, scale, z_up)]
                lines += ["f " + " ".join(str(i + base) for i in q) for q in QUADS]
                base += 8
            with open(write_obj_to, "w") as f:
                f.write("\n".join(lines) + "\n")
            subprocess.run([cli, "export", write_obj_to, os.path.join(out, dst), "-f" + fmt], check=True, stdout=subprocess.DEVNULL)

        # FBX binary, centimetres (UnitScaleFactor 1), Y up: as Assimp writes it.
        export("cm.obj", 100, False, "cubes_cm.fbx", "fbx")
        # FBX ASCII, metres (UnitScaleFactor 100), Z up (UpAxis 2): Assimp's output with the settings edited.
        export("m_zup.obj", 1, True, "cubes_m_zup.fbx", "fbxa")
        path = os.path.join(out, "cubes_m_zup.fbx")
        text = open(path).read()
        for key, old, new in [("UpAxis", "1", "2"), ("FrontAxis", "2", "1"), ("FrontAxisSign", "1", "-1"),
                              ("UnitScaleFactor", "1", "100"), ("OriginalUnitScaleFactor", "1", "100")]:
            kind = "double\", \"Number" if "Unit" in key else "int\", \"Integer"
            text = text.replace(f'P: "{key}", "{kind}", "", {old}\n', f'P: "{key}", "{kind}", "", {new}\n')
        # Pin the export time stamp so regenerating gives the same bytes.
        import re
        for field, value in [("Year", 2026), ("Month", 1), ("Day", 1), ("Hour", 0), ("Minute", 0), ("Second", 0), ("Millisecond", 0)]:
            text = re.sub(rf"(\n\s*{field}: )\d+", rf"\g<1>{value}", text, count=1)
        open(path, "w").write(text)
        # 3DS: millimetres, Z up (as in MVR).
        export("mm_zup.obj", 1000, True, "cubes_mm_zup.3ds", "3ds")
    finally:
        os.chdir(cwd)
else:
    print("ASSIMP_CLI not set: FBX and 3DS fixtures skipped")
print("wrote fixtures to", out)
