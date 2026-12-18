#!/usr/bin/env python3
"""Audits the DXF files DXFExporter writes (I-05) with ezdxf (MIT), an independent implementation.

    python3 -m venv venv && venv/bin/pip install ezdxf==1.4.5
    venv/bin/python Scripts/audit_dxf_export.py --run       # runs the export tests, then audits their files
    venv/bin/python Scripts/audit_dxf_export.py DIR_OR_FILES  # audits existing files

`--run` calls `swift test --filter DXFExport` with VISIONSTAGE_DXF_EXPORT_DIR set to a temporary
folder; the tests write every exported file there (the demo rig, re-exported I-04 fixtures and the
geometry cases).

For each file:
- `ezdxf.readfile` (strict: not `recover`) must load it, and `doc.audit()` must report no errors
  and no fixes.
- If `<file>.expect.json` exists (written by the Swift tests), its world-space expectations are
  checked against ezdxf's own geometry: points on curves (`ezdxf.path`), text insertion points,
  INSERT matrices and polyface vertices, all in WCS. These are computed in Swift from the
  document's world transforms, not from the exporter's OCS code, so a wrong OCS cannot cancel out.

Exit status 0 when every file passes.
"""
import json
import math
import os
import subprocess
import sys
import tempfile

import ezdxf
import ezdxf.math
from ezdxf import path as ezpath
from ezdxf.math import Vec3

PACKAGE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def dist_point_segment(p, a, b):
    ab = b - a
    t = 0.0 if ab.magnitude_square == 0 else max(0.0, min(1.0, (p - a).dot(ab) / ab.magnitude_square))
    return (a + ab * t - p).magnitude


def dist_point_arc(q, center, radius, start=None, end=None):
    """Distance from an OCS point to a circle or a counter-clockwise arc (degrees) in its plane."""
    d = math.hypot(q.x - center.x, q.y - center.y)
    dz = q.z - center.z
    on_arc = True
    if start is not None:
        sweep = (end - start) % 360 or 360
        a = (math.degrees(math.atan2(q.y - center.y, q.x - center.x)) - start) % 360
        on_arc = a <= sweep + 1e-9
    if on_arc:
        return math.hypot(d - radius, dz)
    ends = [center + Vec3(math.cos(math.radians(t)), math.sin(math.radians(t))) * radius for t in (start, end)]
    return min((q - e).magnitude for e in ends)


def distance_to_entity(entity, p, tol):
    """Exact for LINE, ARC, CIRCLE and LWPOLYLINE (bulges as true arcs); other types through
    ezdxf.path, which is exact for splines (Béziers) and straight edges."""
    t = entity.dxftype()
    if t in ("ARC", "CIRCLE"):
        q = entity.ocs().from_wcs(p)
        c = Vec3(entity.dxf.center)
        if t == "CIRCLE":
            return dist_point_arc(q, c, entity.dxf.radius)
        return dist_point_arc(q, c, entity.dxf.radius, entity.dxf.start_angle, entity.dxf.end_angle)
    if t == "LWPOLYLINE":
        q = entity.ocs().from_wcs(p)
        z = entity.dxf.elevation
        pts = [(Vec3(x, y, z), b) for x, y, _, _, b in entity.get_points("xyseb")]
        n = len(pts) if entity.closed else len(pts) - 1
        best = math.inf
        for i in range(n):
            (a, bulge), (b, _) = pts[i], pts[(i + 1) % len(pts)]
            if bulge == 0:
                best = min(best, dist_point_segment(q, a, b))
            else:
                center, start, end, radius = ezdxf.math.bulge_to_arc(a.vec2, b.vec2, bulge)
                best = min(best, dist_point_arc(q, Vec3(center.x, center.y, z), radius,
                                                math.degrees(start), math.degrees(end)))
        return best
    path_ = ezpath.make_path(entity)
    pts = list(path_.flattening(distance=tol / 10))
    if len(pts) < 2:
        pts = pts * 2
    return min(dist_point_segment(p, pts[i], pts[i + 1]) for i in range(len(pts) - 1))


def check_expectations(doc, expectations):
    problems = []
    db = doc.entitydb
    for e in expectations:
        handle = e["handle"]
        entity = db.get(handle)
        tol = e.get("tol", 1e-6)
        if entity is None:
            problems.append(f"{handle}: entity not found")
            continue
        kind = e["kind"]
        if kind == "points":
            for q in e["points"]:
                d = distance_to_entity(entity, Vec3(q), tol)
                if d > tol:
                    problems.append(f"{handle} {entity.dxftype()}: point {q} is {d:.3g} from the curve")
                    break
            if entity.dxftype() == "LINE":
                # The reverse direction: a LINE that overshoots still contains every sample.
                samples = [Vec3(q) for q in e["points"]]
                for end in (Vec3(entity.dxf.start), Vec3(entity.dxf.end)):
                    if min((end - q).magnitude for q in samples) > tol:
                        problems.append(f"{handle} LINE: endpoint {tuple(end)} is not an expected point")
        elif kind == "insert":
            if entity.dxftype() == "MTEXT":
                got = Vec3(entity.dxf.insert)
            else:
                got = entity.ocs().to_wcs(entity.dxf.insert)
            if (got - Vec3(e["point"])).magnitude > tol:
                problems.append(f"{handle} {entity.dxftype()}: insertion {tuple(got)} != {e['point']}")
        elif kind == "matrix":
            m = entity.matrix44()
            got = [m[c, r] for c in range(4) for r in range(4)]  # row-major rows = column vectors in ezdxf
            want = e["matrix"]
            if max(abs(a - b) for a, b in zip(got, want)) > tol:
                problems.append(f"{handle} INSERT: matrix {got} != {want}")
        elif kind == "vertices":
            verts = [Vec3(v.dxf.location) for v in entity.vertices if v.is_poly_face_mesh_vertex]
            for q in e["points"]:
                v = Vec3(q)
                if min((v - w).magnitude for w in verts) > tol:
                    problems.append(f"{handle} POLYFACE: no vertex at {q}")
                    break
        else:
            problems.append(f"{handle}: unknown expectation {kind}")
    return problems


def audit(path):
    try:
        doc = ezdxf.readfile(path)
    except Exception as exc:  # noqa: BLE001 - report any reader failure
        return [f"readfile failed: {exc}"], {}
    auditor = doc.audit()
    problems = [f"audit error: {err.message}" for err in auditor.errors]
    problems += [f"audit fix: {fix.message}" for fix in auditor.fixes]
    expect = path + ".expect.json"
    checks = 0
    if os.path.exists(expect):
        with open(expect) as f:
            expectations = json.load(f)
        checks = len(expectations)
        problems += check_expectations(doc, expectations)
    counts = {}
    for e in doc.modelspace():
        counts[e.dxftype()] = counts.get(e.dxftype(), 0) + 1
    info = {
        "version": doc.dxfversion,
        "units": doc.header.get("$INSUNITS"),
        "layers": len(doc.layers),
        "blocks": len([b for b in doc.blocks if not b.name.startswith("*")]),
        "entities": counts,
        "geometry_checks": checks,
    }
    return problems, info


def main(argv):
    targets = [a for a in argv if not a.startswith("--")]
    if "--run" in argv:
        out = tempfile.mkdtemp(prefix="dxf-export-audit-")
        env = dict(os.environ, VISIONSTAGE_DXF_EXPORT_DIR=out)
        print(f"Running the export tests, writing to {out}")
        subprocess.run(["swift", "test", "--filter", "DXFExport"], cwd=PACKAGE, env=env, check=True,
                       stdout=subprocess.DEVNULL)
        targets.append(out)
    files = []
    for t in targets:
        if os.path.isdir(t):
            files += sorted(os.path.join(t, f) for f in os.listdir(t) if f.lower().endswith(".dxf"))
        else:
            files.append(t)
    if not files:
        print("No DXF files to audit.")
        return 1
    failed = 0
    for f in files:
        problems, info = audit(f)
        status = "OK  " if not problems else "FAIL"
        print(f"{status} {os.path.basename(f)}  {json.dumps(info, sort_keys=True)}")
        for p in problems[:20]:
            print(f"     {p}")
        failed += bool(problems)
    print(f"{len(files) - failed}/{len(files)} files passed (ezdxf {ezdxf.__version__}).")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
