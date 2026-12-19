# VisionStage photoreal still render driver (card X1-01).
#
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (c) 2026 the VisionStage authors.
#
# This script runs inside a user-installed Blender (GPL) in background mode and drives its Cycles
# renderer. It is licensed GPL-2.0-or-later because it uses Blender's Python API (`bpy`); it is a
# separate file that VisionStage only hands to Blender as data and never links or executes itself.
# VisionStage does not include, link or distribute Blender. See docs/RENDER.md.
#
# Usage (what VisionStage runs):
#   Blender -b --factory-startup --python-exit-code 3 --python visionstage_cycles_render.py -- scene.json
#
# scene.json is a RenderSceneDescription (VisionStageRenderJob): model space, metres, Z up. The
# geometry is a GLB next to it; Blender's glTF importer converts glTF's Y up back to Z up.
# Progress goes to stdout as `VSRENDER {json}` lines.

import json
import math
import os
import sys
import time
import traceback

import bpy
from mathutils import Matrix, Vector

SUPPORTED_FORMAT = 1


def emit(**fields):
    print("VSRENDER " + json.dumps(fields), flush=True)


def principled_node(material):
    if not material.use_nodes:
        material.use_nodes = True
    for node in material.node_tree.nodes:
        if node.type == "BSDF_PRINCIPLED":
            return node
    return None


def set_input(node, names, value):
    for name in names:
        socket = node.inputs.get(name)
        if socket is not None:
            socket.default_value = value
            return True
    return False


def apply_materials(job):
    by_name = {m["name"]: m for m in job["materials"]}
    matched = 0
    for material in bpy.data.materials:
        spec = by_name.get(material.name)
        if spec is None:
            continue
        node = principled_node(material)
        if node is None:
            continue
        matched += 1
        r, g, b = spec["baseColor"]
        set_input(node, ["Base Color"], (r, g, b, 1.0))
        set_input(node, ["Metallic"], spec["metallic"])
        set_input(node, ["Roughness"], spec["roughness"])
        set_input(node, ["Alpha"], spec["alpha"])
        emission = spec.get("emissionColor")
        if emission:
            er, eg, eb = emission
            set_input(node, ["Emission Color", "Emission"], (er, eg, eb, 1.0))
            set_input(node, ["Emission Strength"], spec["emissionStrength"])
        else:
            set_input(node, ["Emission Strength"], 0.0)
        material.use_backface_culling = not spec["doubleSided"]
    return matched


def look_rotation(direction):
    # A light shines along its local -Z.
    return Vector(direction).normalized().to_track_quat("-Z", "Y")


def add_lights(job, collection):
    for spec in job["lights"]:
        kind = {"spot": "SPOT", "point": "POINT", "area": "AREA", "sun": "SUN"}[spec["kind"]]
        light = bpy.data.lights.new(spec["name"], kind)
        light.color = tuple(spec["color"])
        light.energy = spec["power"]
        if hasattr(light, "use_shadow"):
            light.use_shadow = spec["castsShadows"]
        if kind == "SPOT":
            light.spot_size = math.radians(min(max(spec.get("spotAngle") or 30.0, 1.0), 179.0))
            light.spot_blend = spec.get("spotBlend") or 0.15
            light.shadow_soft_size = spec["size"]
        elif kind == "POINT":
            light.shadow_soft_size = spec["size"]
        elif kind == "AREA":
            light.shape = "SQUARE"
            light.size = spec["size"]
        obj = bpy.data.objects.new(spec["name"], light)
        obj.location = Vector(spec["position"])
        obj.rotation_mode = "QUATERNION"
        obj.rotation_quaternion = look_rotation(spec["direction"])
        collection.objects.link(obj)


def add_haze(job, collection):
    haze = job.get("haze")
    if not haze:
        return
    lo, hi = Vector(haze["min"]), Vector(haze["max"])
    size = hi - lo
    mesh = bpy.data.meshes.new("Haze")
    corners = [(x, y, z) for x in (0, 1) for y in (0, 1) for z in (0, 1)]
    verts = [(lo.x + c[0] * size.x, lo.y + c[1] * size.y, lo.z + c[2] * size.z) for c in corners]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    mesh.from_pydata(verts, [], faces)
    obj = bpy.data.objects.new("Haze", mesh)
    material = bpy.data.materials.new("Haze")
    material.use_nodes = True
    tree = material.node_tree
    for node in list(tree.nodes):
        if node.type != "OUTPUT_MATERIAL":
            tree.nodes.remove(node)
    volume = tree.nodes.new("ShaderNodeVolumePrincipled")
    volume.inputs["Density"].default_value = haze["density"]
    volume.inputs["Anisotropy"].default_value = haze["anisotropy"]
    output = next(n for n in tree.nodes if n.type == "OUTPUT_MATERIAL")
    tree.links.new(volume.outputs["Volume"], output.inputs["Volume"])
    obj.data.materials.append(material)
    collection.objects.link(obj)


def add_camera(job, scene, collection):
    spec = job["camera"]
    camera = bpy.data.cameras.new("VisionStage camera")
    camera.sensor_fit = "VERTICAL"
    camera.angle_y = math.radians(spec["verticalFieldOfView"])
    camera.clip_start = 0.05
    camera.clip_end = 5000
    obj = bpy.data.objects.new("VisionStage camera", camera)
    m = spec["matrix"]  # column-major
    obj.matrix_world = Matrix([[m[c * 4 + r] for c in range(4)] for r in range(4)])
    collection.objects.link(obj)
    scene.camera = obj


def configure_cycles(job, scene):
    settings = job["settings"]
    scene.render.engine = "CYCLES"
    device = "CPU"
    try:
        prefs = bpy.context.preferences.addons["cycles"].preferences
        prefs.compute_device_type = "METAL"
        prefs.refresh_devices()
        gpus = [d for d in prefs.devices if d.type == "METAL"]
        for d in prefs.devices:
            d.use = d.type == "METAL"
        if gpus:
            device = "GPU"
    except Exception:  # no Metal backend: render on the CPU
        pass
    cycles = scene.cycles
    cycles.device = device
    cycles.samples = settings["samples"]
    cycles.use_adaptive_sampling = True
    cycles.use_denoising = settings["denoise"]
    if settings["denoise"]:
        cycles.denoiser = "OPENIMAGEDENOISE"
        if hasattr(cycles, "denoising_use_gpu"):
            cycles.denoising_use_gpu = device == "GPU"
    cycles.max_bounces = 6
    cycles.volume_bounces = 0
    cycles.volume_max_steps = 256
    scene.render.resolution_x = settings["width"]
    scene.render.resolution_y = settings["height"]
    scene.render.resolution_percentage = 100
    scene.render.film_transparent = False
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGB"
    scene.render.image_settings.color_depth = "8"
    scene.view_settings.exposure = settings["exposure"]
    return device


def configure_world(job, scene):
    world = bpy.data.worlds.new("VisionStage world")
    world.use_nodes = True
    background = world.node_tree.nodes.get("Background")
    r, g, b = job["background"]
    background.inputs["Color"].default_value = (r, g, b, 1.0)
    background.inputs["Strength"].default_value = job["backgroundStrength"]
    scene.world = world


def on_stats(*args):
    text = args[0] if args else ""
    if isinstance(text, str) and text:
        emit(event="stats", text=text)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    if not argv:
        raise RuntimeError("usage: ... -- scene.json")
    job_path = argv[0]
    with open(job_path) as f:
        job = json.load(f)
    if job.get("formatVersion") != SUPPORTED_FORMAT:
        raise RuntimeError("unsupported scene format %r" % job.get("formatVersion"))
    base = os.path.dirname(os.path.abspath(job_path))
    started = time.time()

    emit(event="phase", phase="scene", message="Loading scene")
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    collection = scene.collection

    emit(event="phase", phase="import", message="Importing geometry")
    if not hasattr(bpy.ops.import_scene, "gltf"):
        import addon_utils
        addon_utils.enable("io_scene_gltf2", default_set=True)
    bpy.ops.import_scene.gltf(filepath=os.path.join(base, job["geometryFile"]))
    matched = apply_materials(job)
    add_lights(job, collection)
    add_haze(job, collection)
    add_camera(job, scene, collection)
    configure_world(job, scene)
    device = configure_cycles(job, scene)
    emit(event="phase", phase="render", message="Preparing renderer",
         device=device, materials=matched, lights=len(job["lights"]),
         blender=bpy.app.version_string)

    bpy.app.handlers.render_stats.append(on_stats)
    output = job["outputFile"]
    if not os.path.isabs(output):
        output = os.path.join(base, output)
    scene.render.filepath = output
    bpy.ops.render.render(write_still=True)
    emit(event="phase", phase="save", message="Saving")
    if not os.path.exists(output):
        raise RuntimeError("Cycles finished but wrote no image")
    emit(event="done", path=output, seconds=round(time.time() - started, 2))


try:
    main()
except Exception as error:  # report, then exit non-zero (--python-exit-code)
    emit(event="error", message="%s: %s" % (type(error).__name__, error))
    traceback.print_exc()
    sys.stdout.flush()
    raise
