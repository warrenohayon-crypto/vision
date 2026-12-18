"""Generates the DXF test fixtures and their ground truth with ezdxf (MIT), an independent reader.

    python3 -m venv venv && venv/bin/pip install ezdxf==1.4.5
    venv/bin/python make_fixtures.py            # writes next to this script

The truth files (`*.truth.json`) hold what ezdxf computes for each file, so the Swift tests
compare against a second implementation instead of our own reading of the spec:
- `paths`: for each curve entity (by handle), WCS points on the curve from `ezdxf.path`.
- `flat_lines`: every LINE after expanding all block references (`virtual_entities`), in WCS.
- `extents`: model-space extents from `ezdxf.bbox` (without TEXT/MTEXT boxes).
- counts, layers, texts and mesh sizes.
The stage samples are the R-02 spike samples (spikes/R-02/make_samples.py), regenerated here.
"""
import collections
import json
import math
import os
import sys

import ezdxf
from ezdxf import bbox, path, units
from ezdxf.math import Vec3

OUT = os.path.dirname(os.path.abspath(__file__))


def stage(ver, name, fmt="asc"):
    doc = ezdxf.new(ver, setup=False)
    if ver != "R12":
        doc.header["$INSUNITS"] = units.MM
    for n, c in (("STAGE-DECK", 1), ("TRUSS", 5), ("LIGHTING", 3), ("DIMS", 2)):
        doc.layers.add(n, color=c)
    blk = doc.blocks.new("FIXTURE_SPOT")
    blk.add_circle((0, 0), 150, dxfattribs={"layer": "0"})
    blk.add_line((-150, 0), (150, 0))
    blk.add_line((0, -150), (0, 150))
    nested = doc.blocks.new("TRUSS_BAY")
    nested.add_line((0, 0), (3000, 0), dxfattribs={"layer": "TRUSS"})
    nested.add_line((0, 300), (3000, 300), dxfattribs={"layer": "TRUSS"})
    nested.add_blockref("FIXTURE_SPOT", (1500, 150))
    msp = doc.modelspace()
    if ver == "R12":
        msp.add_polyline2d([(0, 0), (12000, 0), (12000, 8000), (0, 8000)], close=True, dxfattribs={"layer": "STAGE-DECK"})
        msp.add_polyline2d([(0, 0, 0, 0, 0.5), (2000, 0, 0, 0, 0), (2000, 1000, 0, 0, 0)], format="xyseb", dxfattribs={"layer": "STAGE-DECK"})
    else:
        msp.add_lwpolyline([(0, 0), (12000, 0), (12000, 8000), (0, 8000)], close=True, dxfattribs={"layer": "STAGE-DECK"})
        msp.add_lwpolyline([(0, 0, 0, 0, 0.5), (2000, 0, 0, 0, 0), (2000, 1000, 0, 0, 0)], format="xyseb", dxfattribs={"layer": "STAGE-DECK"})
    msp.add_arc((6000, 4000), 1500, 0, 90, dxfattribs={"layer": "STAGE-DECK"})
    msp.add_circle((6000, 4000), 500, dxfattribs={"layer": "DIMS"})
    msp.add_line((0, 0), (12000, 8000), dxfattribs={"layer": "DIMS"})
    msp.add_text("DECK 12m x 8m", height=250, dxfattribs={"layer": "DIMS", "insert": (100, 100)})
    for i in range(4):
        msp.add_blockref("TRUSS_BAY", (i * 3000, 7000, 6000), dxfattribs={"layer": "TRUSS", "rotation": 0})
    for i in range(6):
        msp.add_blockref("FIXTURE_SPOT", (1000 + i * 1500, 2000), dxfattribs={"layer": "LIGHTING", "rotation": 15 * i, "xscale": 1.5, "yscale": 1.5})
    msp.add_3dface([(0, 0, 1000), (6000, 0, 1000), (6000, 4000, 1000), (0, 4000, 1000)], dxfattribs={"layer": "STAGE-DECK"})
    msp.add_3dface([(6000, 0, 1000), (9000, 0, 0), (9000, 4000, 0), (6000, 4000, 1000)], dxfattribs={"layer": "STAGE-DECK"})
    msp.add_3dface([(0, 4000, 0), (0, 4000, 1000), (6000, 4000, 1000)], dxfattribs={"layer": "STAGE-DECK"})
    if ver != "R12":
        pf = msp.add_polyface(dxfattribs={"layer": "STAGE-DECK"})
        pf.append_faces([[(0, 0, 0), (1000, 0, 0), (500, 500, 800)], [(1000, 0, 0), (1000, 1000, 0), (500, 500, 800)],
                         [(1000, 1000, 0), (0, 1000, 0), (500, 500, 800)], [(0, 1000, 0), (0, 0, 0), (500, 500, 800)]])
        msp.add_mtext("Truss: 2 chords\\Plong line", dxfattribs={"layer": "DIMS", "insert": (200, 500), "char_height": 200})
    doc.saveas(os.path.join(OUT, name), fmt=fmt)
    return name


def flat_lines(doc):
    """Every LINE in WCS after expanding block references recursively, with its effective layer."""
    out = []

    def walk(entities):
        for e in entities:
            t = e.dxftype()
            if t == "DIMENSION":
                walk(e.virtual_entities())
            elif t == "INSERT":
                if e.mcount > 1:  # MINSERT: every cell
                    for cell in e.multi_insert():
                        walk(cell.virtual_entities())
                else:
                    walk(e.virtual_entities())
            elif t == "LINE":
                out.append({"layer": e.dxf.layer, "start": list(e.dxf.start), "end": list(e.dxf.end)})
    walk(doc.modelspace())
    return out


def truth(name, extra=None):
    doc = ezdxf.readfile(os.path.join(OUT, name))
    msp = doc.modelspace()
    counts = collections.Counter(e.dxftype() for e in msp)
    # Text boxes depend on font metrics; the importer places text by its insertion point.
    ext = bbox.extents([e for e in msp if e.dxftype() not in ("TEXT", "MTEXT")], fast=False)
    data = {
        "file": name,
        "version": doc.dxfversion,
        "insunits": doc.header.get("$INSUNITS"),
        "msp": dict(sorted(counts.items())),
        "layers": sorted(l.dxf.name for l in doc.layers),
        "blocks": sorted(b.name for b in doc.blocks if not b.name.startswith("*")),
        "flat_lines": flat_lines(doc),
        "extents": [list(ext.extmin), list(ext.extmax)] if ext.has_data else None,
    }
    if extra:
        data.update(extra(doc))
    with open(os.path.join(OUT, name + ".truth.json"), "w") as f:
        json.dump(data, f, indent=1)
    print(name, dict(counts))


def entities_r2018():
    """One or more of every entity the importer handles, in awkward orientations."""
    doc = ezdxf.new("R2018", setup=True)
    doc.header["$INSUNITS"] = units.MM
    doc.layers.add("CURVES", color=1)
    doc.layers.add("OFF", color=3).off()
    doc.layers.add("FROZEN", color=4).freeze()
    doc.layers.add("LOCKED", color=6).lock()
    tc = doc.layers.add("TRUECOLOUR")
    tc.rgb = (10, 200, 30)
    doc.layers.add("MESHES", color=8)
    doc.layers.add("TEXT", color=2)
    msp = doc.modelspace()
    a = {"layer": "CURVES"}

    # OCS entities: mirrored (0,0,-1) and tilted extrusions, with elevation.
    msp.add_circle((100, 200, 30), 50, dxfattribs={**a, "extrusion": (0, 0, -1)})
    msp.add_circle((10, 20, 5), 25, dxfattribs={**a, "extrusion": (1, 1, 1)})
    msp.add_arc((300, 100, 10), 80, 30, 200, dxfattribs={**a, "extrusion": (0, 0, -1)})
    msp.add_arc((50, 60, 0), 40, 300, 60, dxfattribs={**a, "extrusion": (0.3, -0.5, 0.8)})
    msp.add_lwpolyline([(0, 0, 0, 0, 0.4), (200, 0, 0, 0, -1), (200, 150, 0, 0, 0), (0, 150, 0, 0, 0)], format="xyseb", close=True,
                       dxfattribs={**a, "elevation": 40, "extrusion": (0, 0, -1)})
    msp.add_lwpolyline([(0, 0), (100, 0), (100, 50)], dxfattribs={**a, "extrusion": (0, 1, 0), "elevation": 25})
    msp.add_polyline2d([(0, 0, 0, 0, 0.2), (500, 0, 0, 0, 0), (500, 300, 0, 0, 0)], format="xyseb",
                       dxfattribs={**a, "elevation": (0, 0, 12), "extrusion": (0, -1, 1)})
    # Sloped LINE, planar tilted and non-planar 3D polylines.
    msp.add_line((0, 0, 0), (100, 200, 300), dxfattribs={**a, "color": 1})
    msp.add_line((5, 5, 0), (5, 5, 100), dxfattribs=a)
    msp.add_polyline3d([(0, 0, 0), (100, 0, 100), (100, 100, 100), (0, 100, 0)], close=True, dxfattribs=a)
    msp.add_polyline3d([(0, 0, 0), (100, 0, 0), (100, 100, 50), (0, 100, 0)], dxfattribs=a)
    # Splines: cubic, quadratic, rational, tilted and non-planar.
    msp.add_open_spline([(0, 0), (100, 200), (300, 250), (400, 0), (550, 100)], degree=3, dxfattribs=a)
    msp.add_open_spline([(0, 0), (100, 100), (200, 0), (300, 100)], degree=2, dxfattribs=a)
    msp.add_rational_spline([(0, 0), (100, 100), (200, 0)], weights=[1, 0.5, 1], degree=2, dxfattribs=a)
    msp.add_open_spline([(0, 0, 0), (100, 0, 100), (200, 0, 0), (300, 0, 100)], degree=3, dxfattribs=a)
    msp.add_open_spline([(0, 0, 0), (100, 50, 100), (200, 0, 0), (300, 80, 100)], degree=3, dxfattribs=a)
    from ezdxf.math import closed_uniform_bspline
    closed = msp.add_spline(dxfattribs=a)
    closed.apply_construction_tool(closed_uniform_bspline([(0, 0), (100, 0), (100, 100), (0, 100)], order=4))
    closed.closed = True
    # Ellipses: full, arc, tilted.
    msp.add_ellipse((500, 500, 0), major_axis=(200, 100, 0), ratio=0.4, dxfattribs=a)
    msp.add_ellipse((0, 0, 50), major_axis=(0, 120, 0), ratio=0.5, start_param=0.3, end_param=4.0,
                    dxfattribs={**a, "extrusion": (1, 0, 1)})
    # Hatches: solid with a bulged polyline path, pattern with edge paths (lines, cw arc, ellipse).
    h = msp.add_hatch(color=3, dxfattribs={"layer": "CURVES", "elevation": (0, 0, 7)})
    h.paths.add_polyline_path([(0, 0, 0.5), (300, 0, 0), (300, 200, 0), (0, 200, 0)], is_closed=True)
    h2 = msp.add_hatch(dxfattribs={"layer": "CURVES", "extrusion": (0, 0, -1)})
    h2.set_pattern_fill("ANSI31", scale=10)
    ep = h2.paths.add_edge_path()
    ep.add_line((0, 0), (200, 0))
    ep.add_arc((200, 100), 100, 270, 90, ccw=True)
    ep.add_line((200, 200), (0, 200))
    ep.add_arc((0, 100), 100, 270, 90, ccw=False)
    ep2 = h2.paths.add_edge_path()
    ep2.add_ellipse((100, 100), (40, 0), 0.5, 0, 360)
    ep3 = h2.paths.add_edge_path()
    ep3.add_ellipse((300, 100), (30, 30), 0.5, 20, 160)
    ep3.add_ellipse((300, 300), (40, 0), 0.4, 200, 330, ccw=False)
    # SOLID and LEADER.
    msp.add_solid([(0, 0), (100, 0), (0, 50), (100, 50)], dxfattribs=a)
    msp.add_leader([(0, 0), (100, 100), (200, 100)], dxfattribs=a)
    # Text.
    msp.add_text("Bühne 12%%d ☀", height=40, rotation=30, dxfattribs={"layer": "TEXT", "insert": (10, 20, 0)})
    t = msp.add_text("ALIGNED", height=20, dxfattribs={"layer": "TEXT"})
    t.set_placement((500, 100), align=ezdxf.enums.TextEntityAlignment.MIDDLE_CENTER)
    msp.add_mtext("{\\fArial|b1;Line one}\\PLine \\Stwo^three; \\C1;red", dxfattribs={"layer": "TEXT", "insert": (100, 900, 0), "char_height": 30, "rotation": 45})
    # Meshes.
    m = msp.add_mesh(dxfattribs={"layer": "MESHES"})
    with m.edit_data() as d:
        d.vertices = [(0, 0, 0), (100, 0, 0), (100, 100, 0), (0, 100, 0), (50, 50, 80)]
        d.faces = [(0, 1, 2, 3), (0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)]
    pm = msp.add_polymesh(size=(3, 4), dxfattribs={"layer": "MESHES"})
    for i in range(3):
        for j in range(4):
            pm.set_mesh_vertex((i, j), (i * 100, j * 100, (i * j) * 10))
    pf = msp.add_polyface(dxfattribs={"layer": "MESHES"})
    pf.append_faces([[(0, 0, 0), (100, 0, 0), (100, 100, 0), (0, 100, 0)], [(0, 0, 0), (100, 0, 0), (50, 50, 100)]])
    msp.add_3dface([(0, 0, 0), (10, 0, 0), (10, 10, 5)], dxfattribs={"layer": "MESHES", "true_color": ezdxf.colors.rgb2int((255, 128, 0))})
    msp.add_3dface([(0, 0, 0), (10, 0, 0), (10, 10, 5), (0, 10, 5)], dxfattribs={"layer": "MESHES"})
    # Blocks: a base point, nested blocks, attributes, a mirrored insert and a MINSERT.
    inner = doc.blocks.new("INNER", base_point=(10, 10))
    inner.add_line((10, 10), (60, 10))
    inner.add_line((10, 10), (10, 40), dxfattribs={"layer": "LOCKED"})
    outer = doc.blocks.new("OUTER")
    outer.add_blockref("INNER", (100, 0), dxfattribs={"rotation": 90})
    outer.add_line((0, 0), (0, 100), dxfattribs={"color": 0})
    outer.add_attdef("NAME", (0, -20), dxfattribs={"height": 10})
    ref = msp.add_blockref("OUTER", (1000, 1000, 50), dxfattribs={"layer": "TRUECOLOUR", "rotation": 20, "xscale": 2, "yscale": 2, "zscale": 2})
    ref.add_auto_attribs({"NAME": "Spot 1"})
    msp.add_blockref("OUTER", (-500, 0, 0), dxfattribs={"layer": "OFF", "extrusion": (0, 0, -1)})
    msp.add_blockref("INNER", (0, -500, 0), dxfattribs={"layer": "FROZEN", "rotation": 45, "xscale": -1})
    mi = msp.add_blockref("INNER", (2000, 0, 0), dxfattribs={"layer": "CURVES"})
    mi.dxf.column_count = 3
    mi.dxf.row_count = 2
    mi.dxf.column_spacing = 100
    mi.dxf.row_spacing = 70
    # A dimension (rendered into an anonymous *D block).
    dim = msp.add_linear_dim(base=(0, -100), p1=(0, 0), p2=(300, 0), dimstyle="EZDXF", dxfattribs={"layer": "CURVES"})
    dim.render()
    tilted = msp.add_linear_dim(base=(0, 50), p1=(0, 0), p2=(200, 0), dimstyle="EZDXF",
                                dxfattribs={"layer": "CURVES", "extrusion": (0, 0, -1)})
    tilted.render()
    # Unsupported and skipped.
    msp.add_point((1, 2, 3))
    msp.add_xline((0, 0), (1, 1))
    msp.add_3dsolid()
    doc.layouts.get("Layout1").add_line((0, 0), (10, 10))
    doc.saveas(os.path.join(OUT, "entities_r2018.dxf"))

    def extra(doc):
        paths = {}
        for e in doc.modelspace():
            if e.dxftype() in ("LINE", "CIRCLE", "ARC", "LWPOLYLINE", "POLYLINE", "SPLINE", "ELLIPSE", "HATCH", "SOLID", "LEADER"):
                if e.dxftype() == "POLYLINE" and (e.is_polygon_mesh or e.is_poly_face_mesh):
                    continue
                if e.dxftype() == "SPLINE" and e.control_point_count() > 0:
                    # Sample the valid domain [t_p, t_n] only: ezdxf's BSpline also evaluates
                    # unclamped (periodic) splines outside it, where the curve is not defined.
                    tool = e.construction_tool()
                    k, deg = list(e.knots), e.dxf.degree
                    lo, hi = k[deg], k[len(k) - deg - 1]
                    pts = [[round(c, 4) for c in tool.point(lo + (hi - lo) * i / 400)] for i in range(401)]
                    paths[e.dxf.handle] = {"type": "SPLINE", "points": pts, "fit_only": False}
                    continue
                try:
                    p = path.make_path(e)
                except TypeError:
                    continue
                subs = list(p.sub_paths()) if p.has_sub_paths else [p]
                pts = [[round(c, 4) for c in v] for sp in subs for v in sp.flattening(0.5)]
                paths[e.dxf.handle] = {"type": e.dxftype(), "points": pts,
                                       "fit_only": e.dxftype() == "SPLINE" and e.control_point_count() == 0}
        texts = {}
        for e in doc.modelspace().query("TEXT MTEXT"):
            plain = e.plain_text() if e.dxftype() == "MTEXT" else e.plain_text()
            texts[e.dxf.handle] = {"text": plain, "height": e.dxf.height if e.dxftype() == "TEXT" else e.dxf.char_height,
                                   "insert": list(e.ucs().to_wcs(Vec3()) if False else (e.ocs().to_wcs(e.get_placement()[1]) if e.dxftype() == "TEXT" else e.dxf.insert))}
        meshes = {}
        for e in doc.modelspace():
            if e.dxftype() == "MESH":
                meshes[e.dxf.handle] = {"vertices": len(e.vertices), "triangles": sum(len(f) - 2 for f in e.faces)}
            elif e.dxftype() == "POLYLINE" and (e.is_polygon_mesh or e.is_poly_face_mesh):
                from ezdxf.render import MeshBuilder
                mb = MeshBuilder.from_polyface(e)
                meshes[e.dxf.handle] = {"vertices": len(mb.vertices), "triangles": sum(len(f) - 2 for f in mb.faces)}
        inserts = {}
        for e in doc.modelspace().query("INSERT"):
            inserts[e.dxf.handle] = {"block": e.dxf.name, "attribs": {a.dxf.tag: a.dxf.text for a in e.attribs}}
        layers = {l.dxf.name: {"on": l.is_on(), "frozen": l.is_frozen(), "locked": l.is_locked(), "rgb": l.rgb} for l in doc.layers}
        return {"paths": paths, "texts": texts, "meshes": meshes, "inserts": inserts, "layer_info": layers}

    truth("entities_r2018.dxf", extra)


def legacy_codepage():
    doc = ezdxf.new("R2000", setup=False)
    doc.header["$DWGCODEPAGE"] = "ANSI_1252"
    doc.modelspace().add_text("Bühne Größe", dxfattribs={"insert": (0, 0), "height": 10})
    doc.layers.add("Bühne")
    doc.modelspace().add_line((0, 0), (1, 1), dxfattribs={"layer": "Bühne"})
    doc.saveas(os.path.join(OUT, "codepage_r2000.dxf"), encoding="cp1252")
    truth("codepage_r2000.dxf")


if __name__ == "__main__":
    for ver, name in (("R2018", "stage_r2018.dxf"), ("R12", "stage_r12.dxf")):
        truth(stage(ver, name))
    stage("R2018", "stage_r2018_binary.dxf", fmt="bin")
    truth("stage_r2018_binary.dxf")
    stage("R12", "stage_r12_binary.dxf", fmt="bin")
    truth("stage_r12_binary.dxf")
    entities_r2018()
    legacy_codepage()
