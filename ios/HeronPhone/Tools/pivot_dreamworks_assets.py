#!/usr/bin/env python3
"""Pivot visit assets from the cyberpunk set to warm sunlit DreamWorks assets."""
from __future__ import annotations

import math
import shutil
from pathlib import Path

import numpy as np
from PIL import Image

import build_visit_assets as base

OUT = base.OUT
WORK = base.WORK


def lakeside_window() -> None:
    w, h = 2048, 1024
    img = np.zeros((h, w, 3), np.float32)
    for y in range(h):
        t = y / h
        if t < 0.38:
            img[y, :, 0] = 168 + 50 * (t / 0.38)
            img[y, :, 1] = 196 + 28 * (t / 0.38)
            img[y, :, 2] = 214 - 10 * (t / 0.38)
        elif t < 0.56:
            u = (t - 0.38) / 0.18
            img[y, :, 0] = 62 + 28 * u
            img[y, :, 1] = 108 - 8 * u
            img[y, :, 2] = 72 + 8 * u
        else:
            u = (t - 0.56) / 0.44
            img[y, :, 0] = 38 + 24 * u
            img[y, :, 1] = 112 + 16 * u
            img[y, :, 2] = 158 - 16 * u
    # pine silhouettes along the far shore
    rng_pines = np.random.default_rng(9)
    for x in range(40, w - 40, 46):
        height = int(rng_pines.integers(70, 150))
        base_y = int(h * 0.56)
        for dy in range(height):
            half = max(2, int((height - dy) * 0.22))
            img[base_y - dy, max(0, x - half) : min(w, x + half)] = (34, 78, 52)
    # soft clouds
    rng = np.random.default_rng(4)
    for _ in range(18):
        cx, cy = int(rng.integers(0, w)), int(rng.integers(40, 280))
        rx, ry = int(rng.integers(70, 180)), int(rng.integers(18, 40))
        yy, xx = np.ogrid[:h, :w]
        mask = ((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2 < 1
        img[mask] = img[mask] * 0.35 + np.array([245, 248, 252]) * 0.65
    # warm golden-hour wash and a low sun over the lake
    img[..., 0] = np.clip(img[..., 0] * 1.08 + 18, 0, 255)
    img[..., 1] = np.clip(img[..., 1] * 0.98 + 8, 0, 255)
    img[..., 2] = np.clip(img[..., 2] * 0.82, 0, 255)
    sun = ((np.arange(w)[None, :] - 1580) ** 2 + (np.arange(h)[:, None] - 150) ** 2) < 70 ** 2
    img[sun] = (255, 228, 150)
    glow = np.clip(1 - np.sqrt((np.arange(w)[None, :] - 1580) ** 2 + (np.arange(h)[:, None] - 150) ** 2) / 280, 0, 1)
    img = img * (1 - glow[..., None] * 0.35) + np.array([255, 214, 140]) * (glow[..., None] * 0.35)
    for i in range(9):
        x0 = 1500 + i * 18
        for y in range(180, h):
            x = int(x0 + (y - 180) * 0.18)
            if 0 <= x < w:
                img[y, max(0, x - 6) : min(w, x + 6)] = img[y, max(0, x - 6) : min(w, x + 6)] * 0.82 + np.array([255, 220, 140]) * 0.18
    Image.fromarray(np.clip(img, 0, 255).astype(np.uint8), "RGB").save(OUT / "lakeside_window.jpg", quality=82, optimize=True)


def warm_maps() -> None:
    plaster = base.noise(base.TEX, base.TEX, 20, 101)
    albedo = np.stack([214 + 18 * plaster, 196 + 14 * plaster, 168 + 10 * plaster], axis=-1)
    base.save_rgb(OUT / "wall_plaster_albedo.jpg", albedo)
    base.save_rgb(OUT / "wall_plaster_normal.jpg", base.normal_from_height(plaster, 2.2))
    base.save_gray(OUT / "wall_plaster_roughness.jpg", 170 + 30 * plaster)
    stone = base.noise(base.TEX, base.TEX, 14, 102)
    salbedo = np.stack([176 + 22 * stone, 158 + 16 * stone, 132 + 12 * stone], axis=-1)
    base.save_rgb(OUT / "floor_flagstone_albedo.jpg", salbedo)
    base.save_rgb(OUT / "floor_flagstone_normal.jpg", base.normal_from_height(stone, 4.0))
    base.save_gray(OUT / "floor_flagstone_roughness.jpg", 120 + 40 * stone)
    weave = base.noise(base.TEX, base.TEX, 6, 103)
    walbedo = np.stack([168 + 20 * weave, 92 + 12 * weave, 72 + 8 * weave], axis=-1)
    base.save_rgb(OUT / "rug_weave_albedo.jpg", walbedo)
    base.save_rgb(OUT / "rug_weave_normal.jpg", base.normal_from_height(weave, 5.5))
    base.save_gray(OUT / "rug_weave_roughness.jpg", 190 + 20 * weave)


def tonemap(hdr_name: str, png_name: str) -> None:
    path = OUT / hdr_name
    data = path.read_bytes()
    idx = data.find(b"\n\n")
    rest = data[idx + 2 :]
    nl = rest.find(b"\n")
    parts = rest[:nl].decode().split()
    height, width = int(parts[1]), int(parts[3])
    raw = rest[nl + 1 :]
    rgbe = np.zeros((height, width, 4), np.uint8)
    i = 0
    for y in range(height):
        if i + 4 <= len(raw) and raw[i] == 2 and raw[i + 1] == 2 and ((raw[i + 2] << 8) | raw[i + 3]) == width:
            i += 4
            for c in range(4):
                x = 0
                while x < width:
                    count = raw[i]
                    i += 1
                    if count > 128:
                        run = count - 128
                        rgbe[y, x : x + run, c] = raw[i]
                        i += 1
                        x += run
                    else:
                        rgbe[y, x : x + count, c] = np.frombuffer(raw[i : i + count], np.uint8)
                        i += count
                        x += count
        else:
            rgbe[y] = np.frombuffer(raw[i : i + width * 4], np.uint8).reshape(width, 4)
            i += width * 4
    rgb = rgbe[..., :3].astype(np.float32)
    exp = rgbe[..., 3].astype(np.int32)
    scale = np.where(exp == 0, 0.0, np.ldexp(1.0, exp - 136))
    hdr = rgb * scale[..., None]
    mapped = np.clip(hdr / (hdr + 1.0), 0, 1) ** (1 / 2.2)
    Image.fromarray((mapped * 255).astype(np.uint8), "RGB").save(OUT / png_name, optimize=True)


def build_heron() -> None:
    work = WORK / "heron_dreamworks"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    maps = {
        "body": base.feather_maps(work / "body", (92, 128, 164), 11),
        "belly": base.feather_maps(work / "belly", (242, 226, 198), 19),
        "beak": base.solid_maps(work / "beak", (232, 168, 62), 62, 4, seed=4),
        "eye": base.solid_maps(work / "eye", (28, 148, 92), 10, 4, seed=5),
        "glint": base.solid_maps(work / "glint", (255, 255, 255), 6, 0, emit=(255, 255, 255), seed=15),
        "leg": base.solid_maps(work / "leg", (232, 186, 64), 70, 8, seed=6),
        "scarf": base.solid_maps(work / "scarf", (46, 132, 128), 176, 2, seed=7),
        "crest": base.feather_maps(work / "crest", (72, 112, 156), 23),
        "brow": base.feather_maps(work / "brow", (42, 52, 64), 29),
        "blush": base.solid_maps(work / "blush", (232, 142, 138), 120, 0, seed=33),
        "strap": base.solid_maps(work / "strap", (168, 122, 74), 110, 6, seed=34),
        "buckle": base.solid_maps(work / "buckle", (212, 168, 72), 28, 180, seed=35),
    }
    stage = base.Usd.Stage.CreateNew(str(work / "heron_dreamworks.usda"))
    base.prepare_stage(stage)
    base.UsdGeom.Xform.Define(stage, "/Root")
    stage.SetDefaultPrim(stage.GetPrimAtPath("/Root"))
    looks = {k: base.make_material(stage, k, v, work) for k, v in maps.items()}

    def feather(u, v, p):
        return 0.04 * math.sin(u * 52) * math.sin(v * 30) + 0.018 * math.sin(v * 70)

    # Plump pear body, short neck, big head: a small fluffy mascot, not a tall bird.
    base.write_mesh(stage, "/Root/body", *base.sphere(0.30, 56, 72, (1.08, 1.22, 1.02), (0, 0.52, 0.02), feather), looks["body"])
    base.write_mesh(stage, "/Root/belly", *base.sphere(0.22, 40, 52, (1.02, 1.12, 0.72), (0, 0.46, 0.14), feather), looks["belly"])
    neck_path = [(0, 0.78 + i * 0.012, 0.04 + i * 0.003) for i in range(12)]
    neck_r = [0.09 - i * 0.0015 for i in range(12)]
    base.write_mesh(stage, "/Root/neck", *base.tube(neck_path, neck_r, 32), looks["body"])
    base.write_mesh(stage, "/Root/head", *base.sphere(0.20, 48, 64, (1.08, 1.0, 1.04), (0, 1.02, 0.08), feather), looks["body"])
    base.write_mesh(stage, "/Root/blushL", *base.sphere(0.045, 14, 18, (1.1, 0.7, 0.35), (-0.11, 0.98, 0.20)), looks["blush"])
    base.write_mesh(stage, "/Root/blushR", *base.sphere(0.045, 14, 18, (1.1, 0.7, 0.35), (0.11, 0.98, 0.20)), looks["blush"])
    base.write_mesh(stage, "/Root/browL", *base.sphere(0.034, 12, 16, (1.7, 0.32, 0.5), (-0.07, 1.12, 0.20)), looks["brow"])
    base.write_mesh(stage, "/Root/browR", *base.sphere(0.034, 12, 16, (1.7, 0.32, 0.5), (0.07, 1.12, 0.20)), looks["brow"])
    base.UsdGeom.Xform.Define(stage, "/Root/crest")
    for i, x in enumerate((-0.05, -0.015, 0.02, 0.055)):
        lift = 0.16 + (i % 2) * 0.04
        path = [(x, 1.16 + t * lift, 0.0 - t * (0.10 + i * 0.02)) for t in np.linspace(0, 1, 14)]
        radii = [0.024 * (1 - t * 0.7) for t in np.linspace(0, 1, 14)]
        base.write_mesh(stage, f"/Root/crest/plume_{i}", *base.tube(path, radii, 16), looks["crest"])
    upper = [(0, 1.00, 0.22 + t * 0.12) for t in np.linspace(0, 1, 14)]
    lower = [(0, 0.965, 0.22 + t * 0.11) for t in np.linspace(0, 1, 14)]
    base.write_mesh(stage, "/Root/beakUpper", *base.tube(upper, [0.048 * (1 - t * 0.55) for t in np.linspace(0, 1, 14)], 22), looks["beak"])
    base.write_mesh(stage, "/Root/beakLower", *base.tube(lower, [0.040 * (1 - t * 0.5) for t in np.linspace(0, 1, 14)], 22), looks["beak"])
    smile = [(-0.03 + t * 0.06, 0.955 - 0.012 * math.sin(t * math.pi), 0.30) for t in np.linspace(0, 1, 10)]
    base.write_mesh(stage, "/Root/smile", *base.tube(smile, [0.006] * 10, 8), looks["beak"])
    base.write_mesh(stage, "/Root/eyeL", *base.sphere(0.062, 24, 32, (1, 1.12, 0.9), (-0.075, 1.04, 0.22)), looks["eye"])
    base.write_mesh(stage, "/Root/eyeR", *base.sphere(0.062, 24, 32, (1, 1.12, 0.9), (0.075, 1.04, 0.22)), looks["eye"])
    base.write_mesh(stage, "/Root/glintL", *base.sphere(0.016, 10, 12, center=(-0.058, 1.062, 0.268)), looks["glint"])
    base.write_mesh(stage, "/Root/glintR", *base.sphere(0.016, 10, 12, center=(0.092, 1.062, 0.268)), looks["glint"])
    def low_wing(side):
        verts, norms, uvs, faces = base.wing(side)
        verts = verts.copy()
        verts[:, 1] -= 0.26
        return verts, norms, uvs, faces

    base.write_mesh(stage, "/Root/wingL", *low_wing(-1), looks["body"])
    base.write_mesh(stage, "/Root/wingR", *low_wing(1), looks["body"])
    for side, tag in ((-1, "L"), (1, "R")):
        path = [(side * 0.10, 0.04 + t * 0.16, 0.02) for t in np.linspace(0, 1, 10)]
        base.write_mesh(stage, f"/Root/leg{tag}", *base.tube(path, [0.028] * 10, 16), looks["leg"])
        base.write_mesh(stage, f"/Root/foot{tag}", *base.sphere(0.05, 12, 16, (1.15, 0.32, 1.45), (side * 0.10, 0.025, 0.06)), looks["leg"])
    band, radii = [], []
    for i in range(36):
        a = i / 36 * math.tau
        band.append((math.cos(a) * 0.16, 0.80, 0.05 + math.sin(a) * 0.12))
        radii.append(0.042)
    band.append(band[0])
    radii.append(radii[0])
    base.write_mesh(stage, "/Root/scarf", *base.tube(band, radii, 18), looks["scarf"])
    tail = [(0.06, 0.76 - t * 0.28, 0.16) for t in np.linspace(0, 1, 14)]
    base.write_mesh(stage, "/Root/scarfTail", *base.tube(tail, [0.036 - t * 0.01 for t in np.linspace(0, 1, 14)], 16), looks["scarf"])
    for i, x in enumerate((-0.02, 0.02, 0.06)):
        fringe = [(x, 0.50 - t * 0.08, 0.17) for t in np.linspace(0, 1, 8)]
        base.write_mesh(stage, f"/Root/scarfTail/fringe_{i}", *base.tube(fringe, [0.009] * 8, 8), looks["scarf"])
    strap = [(-0.16 + t * 0.34, 0.70 - t * 0.28, 0.16) for t in np.linspace(0, 1, 16)]
    base.write_mesh(stage, "/Root/strap", *base.tube(strap, [0.018] * 16, 12), looks["strap"])
    base.write_mesh(stage, "/Root/buckle", *base.sphere(0.028, 10, 14, (1.2, 0.8, 0.35), (0.02, 0.56, 0.20)), looks["buckle"])
    stage.GetRootLayer().Save()
    base.package_usdz(work / "heron_dreamworks.usda", OUT / "heron_dreamworks.usdz")


def rug_builder(work: Path):
    maps = {"weave": base.solid_maps(work / "weave", (168, 92, 72), 190, 2, seed=81)}
    meshes = [("rug", base.sphere(0.9, 8, 28, (1.4, 0.03, 1.0), (0, 0.02, 0)), "weave")]
    return {"maps": maps, "meshes": meshes}


def mug_builder(work: Path):
    maps = {"ceramic": base.solid_maps(work / "ceramic", (232, 214, 196), 48, 2, seed=82)}
    path = [(0, 0.02 + t * 0.11, 0) for t in np.linspace(0, 1, 12)]
    handle = [(0.05 + 0.03 * math.sin(t * math.pi), 0.04 + t * 0.07, 0) for t in np.linspace(0, 1, 10)]
    meshes = [
        ("mug", base.tube(path, [0.048] * 12, 22), "ceramic"),
        ("handle", base.tube(handle, [0.01] * 10, 10), "ceramic"),
    ]
    return {"maps": maps, "meshes": meshes}


def airplane_builder(work: Path):
    maps = {"gold": base.solid_maps(work / "gold", (236, 196, 84), 36, 40, emit=(80, 50, 10), seed=83)}
    meshes = [
        ("body", base.sphere(0.04, 10, 14, (0.5, 0.35, 2.2), (0, 0, 0)), "gold"),
        ("wing", base.sphere(0.03, 8, 12, (3.2, 0.12, 0.8), (0, 0, 0)), "gold"),
    ]
    return {"maps": maps, "meshes": meshes}


def build_macbook() -> None:
    """Ultra-thin brushed aluminum notebook. Origin sits on the desk surface."""
    work = WORK / "macbook"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    maps = {
        "aluminum": base.solid_maps(work / "aluminum", (198, 202, 208), 42, 180, seed=91),
        "bezel": base.solid_maps(work / "bezel", (28, 30, 34), 36, 40, seed=92),
        "screen": base.solid_maps(work / "screen", (255, 214, 160), 18, 8, emit=(255, 196, 120), seed=93),
        "keys": base.solid_maps(work / "keys", (46, 48, 52), 70, 20, seed=94),
    }
    stage = base.Usd.Stage.CreateNew(str(work / "macbook.usda"))
    base.prepare_stage(stage)
    base.UsdGeom.Xform.Define(stage, "/Root")
    stage.SetDefaultPrim(stage.GetPrimAtPath("/Root"))
    looks = {k: base.make_material(stage, k, v, work) for k, v in maps.items()}

    def slab(size, center):
        mesh = base.trimesh.creation.box(extents=size)
        mesh.apply_translation(center)
        verts = mesh.vertices.astype(np.float32)
        norms = mesh.vertex_normals.astype(np.float32)
        uvs = np.zeros((len(verts), 2), np.float32)
        faces = [tuple(map(int, f)) for f in mesh.faces]
        return verts, norms, uvs, faces

    base.write_mesh(stage, "/Root/base", *slab((0.304, 0.011, 0.212), (0, 0.0055, 0.01)), looks["aluminum"])
    base.write_mesh(stage, "/Root/keys", *slab((0.26, 0.002, 0.10), (0, 0.012, 0.03)), looks["keys"])
    lid = slab((0.304, 0.196, 0.007), (0, 0.104, -0.092))
    verts, norms, uvs, faces = lid
    # Tip the lid back about 18 degrees around the hinge.
    angle = math.radians(-18)
    c, s = math.cos(angle), math.sin(angle)
    hinge = np.array([0.0, 0.011, -0.096], np.float32)
    spun = []
    spun_n = []
    for p, n in zip(verts, norms):
        q = p - hinge
        spun.append((q[0], q[1] * c - q[2] * s, q[1] * s + q[2] * c) + hinge)
        spun_n.append((n[0], n[1] * c - n[2] * s, n[1] * s + n[2] * c))
    base.write_mesh(stage, "/Root/lid", np.array(spun, np.float32), np.array(spun_n, np.float32), uvs, faces, looks["bezel"])
    panel = slab((0.276, 0.168, 0.002), (0, 0.108, -0.086))
    verts, norms, uvs, faces = panel
    spun, spun_n = [], []
    for p, n in zip(verts, norms):
        q = p - hinge
        spun.append((q[0], q[1] * c - q[2] * s, q[1] * s + q[2] * c) + hinge)
        spun_n.append((n[0], n[1] * c - n[2] * s, n[1] * s + n[2] * c))
    base.write_mesh(stage, "/Root/screen", np.array(spun, np.float32), np.array(spun_n, np.float32), uvs, faces, looks["screen"])
    stage.GetRootLayer().Save()
    base.package_usdz(work / "macbook.usda", OUT / "macbook.usdz")


def pillow_builder(work: Path):
    maps = {"teal": base.solid_maps(work / "teal", (46, 132, 128), 170, 2, seed=84)}
    meshes = [("pillow", base.sphere(0.16, 16, 22, (1.3, 0.7, 0.9), (0, 0, 0)), "teal")]
    return {"maps": maps, "meshes": meshes}


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    WORK.mkdir(parents=True, exist_ok=True)
    base.convert_gltf("SchoolDesk_01", "walnut_desk")
    base.convert_gltf("modern_arm_chair_01", "oak_chair")
    build_macbook()
    base.convert_gltf("desk_lamp_arm_01", "desk_lamp", emissive_mesh="light")
    base.convert_gltf("potted_plant_04", "indoor_plant")
    build_heron()
    base.build_simple("linen_sofa", base.sofa_builder)
    base.build_simple("oak_shelf", base.shelf_builder)
    base.build_simple("woven_rug", rug_builder)
    base.build_simple("coffee_mug", mug_builder)
    base.build_simple("paper_airplane", airplane_builder)
    base.build_simple("teal_pillow", pillow_builder)
    base.build_simple("wear_hat", base.hat_builder)
    base.build_simple("wear_glasses", base.glasses_builder)
    base.build_simple("wear_cape", base.wear_builder)
    lakeside_window()
    warm_maps()
    tonemap("kloofendal_48d_partly_cloudy_puresky_1k.hdr", "kloofendal_48d_partly_cloudy_puresky_1k.png")
    for stale in [
        "heron_cyber.usdz", "cyber_desk.usdz", "cyber_chair.usdz", "cyber_monitor.usdz", "cyber_lamp.usdz",
        "cyber_plant.usdz", "cyber_sofa.usdz", "cyber_shelf.usdz", "shanghai_bund_1k.hdr", "shanghai_bund_1k.png",
        "skyline_night.jpg", "wall_concrete_albedo.jpg", "wall_concrete_normal.jpg", "wall_concrete_roughness.jpg",
        "oak_desk.usdz", "pencil_cup.usdz",
    ]:
        p = OUT / stale
        if p.exists():
            p.unlink()
    print("assets:")
    total = 0
    for p in sorted(OUT.iterdir()):
        print(f"  {p.name:48} {p.stat().st_size/1024:8.1f} KB")
        total += p.stat().st_size
    print(f"total {total/1024/1024:.2f} MB")


if __name__ == "__main__":
    main()
