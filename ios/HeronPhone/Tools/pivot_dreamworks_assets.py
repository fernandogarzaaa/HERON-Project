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
        if t < 0.34:
            u = t / 0.34
            img[y, :, 0] = 118 + 90 * u
            img[y, :, 1] = 168 + 40 * u
            img[y, :, 2] = 214 - 40 * u
        elif t < 0.50:
            u = (t - 0.34) / 0.16
            img[y, :, 0] = 92 + 28 * u
            img[y, :, 1] = 118 - 10 * u
            img[y, :, 2] = 132 - 18 * u
        else:
            u = (t - 0.50) / 0.50
            img[y, :, 0] = 28 + 18 * u
            img[y, :, 1] = 148 + 12 * u
            img[y, :, 2] = 176 - 8 * u
    # distant mountains
    peaks = [(180, 0.46, 220), (520, 0.42, 280), (980, 0.44, 250), (1480, 0.41, 300), (1860, 0.47, 210)]
    xs = np.arange(w)
    for cx, top, width in peaks:
        ridge = top * h + (np.abs(xs - cx) / width) * 90
        for x in range(w):
            y0 = int(ridge[x])
            if 0 <= y0 < int(h * 0.52):
                img[y0 : int(h * 0.52), x] = img[y0 : int(h * 0.52), x] * 0.35 + np.array([118, 108, 96]) * 0.65
    # pine silhouettes along the far shore
    rng_pines = np.random.default_rng(9)
    for x in range(40, w - 40, 46):
        height = int(rng_pines.integers(70, 150))
        base_y = int(h * 0.52)
        for dy in range(height):
            half = max(2, int((height - dy) * 0.22))
            img[base_y - dy, max(0, x - half) : min(w, x + half)] = (28, 62, 42)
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
    lake = img[int(h * 0.52) :]
    img[int(h * 0.52) :] = lake * 0.35 + np.array([36, 155, 176]) * 0.65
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
    limestone = base.noise(base.TEX, base.TEX, 10, 112)
    lalbedo = np.stack([168 + 16 * limestone, 164 + 14 * limestone, 154 + 12 * limestone], axis=-1)
    base.save_rgb(OUT / "limestone_albedo.jpg", lalbedo)
    base.save_rgb(OUT / "limestone_normal.jpg", base.normal_from_height(limestone, 3.4))
    base.save_gray(OUT / "limestone_roughness.jpg", 130 + 30 * limestone)
    timber = np.zeros((base.TEX, base.TEX, 3), np.float32)
    grain = base.noise(base.TEX, base.TEX, 7, 113)
    plank_h = 64
    for y in range(base.TEX):
        plank = (y // plank_h) % 2
        seam = 1.0 if y % plank_h < 3 else 0.0
        tone = 0.92 + 0.08 * plank
        timber[y, :, 0] = (168 + 28 * grain[y]) * tone * (1 - 0.28 * seam)
        timber[y, :, 1] = (118 + 18 * grain[y]) * tone * (1 - 0.28 * seam)
        timber[y, :, 2] = (72 + 12 * grain[y]) * tone * (1 - 0.30 * seam)
    base.save_rgb(OUT / "wall_timber_albedo.jpg", timber)
    height = grain * 0.35
    for y in range(base.TEX):
        if y % plank_h < 3:
            height[y, :] = 0.05
    base.save_rgb(OUT / "wall_timber_normal.jpg", base.normal_from_height(height, 5.5))
    base.save_gray(OUT / "wall_timber_roughness.jpg", 90 + 40 * grain)
    sky_h, sky_w = 1024, 2048
    sky = np.zeros((sky_h, sky_w, 3), np.float32)
    for y in range(sky_h):
        t = y / sky_h
        if t < 0.55:
            u = t / 0.55
            sky[y, :, 0] = 92 + 70 * u
            sky[y, :, 1] = 148 + 40 * u
            sky[y, :, 2] = 214 - 30 * u
        else:
            u = (t - 0.55) / 0.45
            sky[y, :, 0] = 162 + 80 * u
            sky[y, :, 1] = 188 - 20 * u
            sky[y, :, 2] = 184 - 90 * u
    sun = ((np.arange(sky_w)[None, :] - 1500) ** 2 + (np.arange(sky_h)[:, None] - 620) ** 2) < 54 ** 2
    sky[sun] = (255, 226, 150)
    glow = np.clip(1 - np.sqrt((np.arange(sky_w)[None, :] - 1500) ** 2 + (np.arange(sky_h)[:, None] - 620) ** 2) / 260, 0, 1)
    sky = sky * (1 - glow[..., None] * 0.4) + np.array([255, 206, 120]) * (glow[..., None] * 0.4)
    Image.fromarray(np.clip(sky, 0, 255).astype(np.uint8), "RGB").save(OUT / "golden_hour_sky.jpg", quality=84, optimize=True)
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


def heron_png_maps(work: Path, maps: dict) -> dict:
    """Write 1024 PNG albedo, normal, and roughness maps and point the USD materials at them."""
    specs = {
        "body": ((91, 113, 136), 0.90, "feather"),
        "belly": ((245, 241, 232), 0.92, "feather"),
        "crest": ((91, 113, 136), 0.90, "feather"),
        "brow": ((62, 78, 96), 0.88, "feather"),
        "scarf": ((46, 116, 138), 0.95, "knit"),
        "strap": ((139, 98, 59), 0.78, "leather"),
        "iris": ((30, 122, 76), 0.22, "iris"),
    }
    out = {}
    for name, files in maps.items():
        if name not in specs:
            out[name] = files
            continue
        color, rough, kind = specs[name]
        albedo, height = heron_pattern(kind, color, seed=sum(ord(c) for c in name))
        Image.fromarray(np.clip(albedo, 0, 255).astype(np.uint8), "RGB").save(work / f"{name}_albedo.png")
        Image.fromarray(base.normal_from_height(height, 4.5 if kind != "knit" else 8.0), "RGB").save(work / f"{name}_normal.png")
        Image.fromarray(np.full((1024, 1024), int(rough * 255), np.uint8), "L").save(work / f"{name}_roughness.png")
        rewritten = dict(files)
        rewritten["albedo"] = f"{name}_albedo.png"
        rewritten["normal"] = f"{name}_normal.png"
        rewritten["roughness"] = f"{name}_roughness.png"
        out[name] = rewritten
    return out


def heron_pattern(kind: str, color: tuple[int, int, int], seed: int):
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[:1024, :1024]
    if kind == "knit":
        height = 0.5 + 0.5 * np.sin(xx * 0.38) * np.sin(yy * 0.19)
    elif kind == "leather":
        height = base.noise(1024, 1024, 6, seed)
    elif kind == "iris":
        cy = cx = 512
        radius = np.sqrt((xx - cx) ** 2 + (yy - cy) ** 2) / 512
        height = np.clip(1 - radius, 0, 1)
    else:
        height = base.noise(1024, 1024, 7, seed)
        for _ in range(700):
            x, y = int(rng.integers(0, 1024)), int(rng.integers(0, 1024))
            height[y : min(1024, y + 2), x : min(1024, x + int(rng.integers(8, 20)))] += 0.25
        height = np.clip(height, 0, 1)
    albedo = np.zeros((1024, 1024, 3), np.float32)
    for i, channel in enumerate(color):
        albedo[..., i] = channel * (0.78 + 0.28 * height)
    return albedo, height.astype(np.float32)


def scarf_torus(major_x, major_z, minor_xz, minor_y, center, slices=48, sides=20):
    """Chunky knit collar: an oval cross-section, taller than it is deep."""
    verts, norms, uvs, faces = [], [], [], []
    for i in range(slices):
        u = i / slices * math.tau
        cu, su = math.cos(u), math.sin(u)
        for j in range(sides):
            v = j / sides * math.tau
            cv, sv = math.cos(v), math.sin(v)
            x = center[0] + (major_x + minor_xz * cv) * cu
            y = center[1] + minor_y * sv
            z = center[2] + (major_z + minor_xz * cv) * su
            verts.append((x, y, z))
            norms.append((cv * cu, sv, cv * su))
            uvs.append((i / slices, j / sides))
    for i in range(slices):
        for j in range(sides):
            a = i * sides + j
            b = ((i + 1) % slices) * sides + j
            c = i * sides + (j + 1) % sides
            d = ((i + 1) % slices) * sides + (j + 1) % sides
            faces += [(a, b, c), (b, d, c)]
    n = np.array(norms, np.float32)
    n /= np.linalg.norm(n, axis=1, keepdims=True) + 1e-8
    return np.array(verts, np.float32), n, np.array(uvs, np.float32), faces


def build_heron() -> None:
    """Smooth DreamWorks heron. Face parts sit in front of the head so they never clip."""
    work = WORK / "heron_dreamworks"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    maps = {
        "body": base.feather_maps(work / "body", (91, 113, 136), 11),
        "belly": base.feather_maps(work / "belly", (245, 241, 232), 19),
        "beak": base.solid_maps(work / "beak", (229, 164, 53), 48, 4, seed=4),
        "eyeWhite": base.solid_maps(work / "eyeWhite", (255, 255, 255), 22, 0, seed=5),
        "iris": base.solid_maps(work / "iris", (30, 122, 76), 18, 0, seed=16),
        "pupil": base.solid_maps(work / "pupil", (12, 12, 14), 8, 0, seed=17),
        "glint": base.solid_maps(work / "glint", (255, 255, 255), 6, 0, emit=(255, 255, 255), seed=15),
        "lid": base.solid_maps(work / "lid", (72, 92, 112), 70, 0, seed=18),
        "leg": base.solid_maps(work / "leg", (229, 164, 53), 48, 4, seed=6),
        "scarf": base.solid_maps(work / "scarf", (46, 116, 138), 94, 0, seed=7),
        "crest": base.feather_maps(work / "crest", (91, 113, 136), 23),
        "brow": base.feather_maps(work / "brow", (62, 78, 96), 29),
        "blush": base.solid_maps(work / "blush", (232, 146, 140), 92, 0, seed=33),
        "strap": base.solid_maps(work / "strap", (139, 98, 59), 78, 2, seed=34),
        "buckle": base.solid_maps(work / "buckle", (200, 157, 74), 32, 180, seed=35),
    }
    maps = heron_png_maps(work, maps)
    stage = base.Usd.Stage.CreateNew(str(work / "heron_dreamworks.usda"))
    base.prepare_stage(stage)
    base.UsdGeom.Xform.Define(stage, "/Root")
    stage.SetDefaultPrim(stage.GetPrimAtPath("/Root"))
    looks = {k: base.make_material(stage, k, v, work) for k, v in maps.items()}

    def down(u, v, p):
        return 0.012 * math.sin(u * 28) * math.sin(v * 18)

    # Smooth pear body and a clean head. No vertex spikes on the face.
    base.write_mesh(stage, "/Root/body", *base.sphere(0.30, 48, 64, (1.10, 1.18, 1.02), (0, 0.50, 0.02), down), looks["body"])
    # Belly front must clear the torso front (about z=0.33) so the cream chest stays visible.
    base.write_mesh(stage, "/Root/belly", *base.sphere(0.24, 36, 48, (1.08, 1.18, 0.78), (0, 0.46, 0.28)), looks["belly"])
    neck = base.UsdGeom.Xform.Define(stage, "/Root/neck")
    neck_path = [(0, 0.76 + i * 0.014, 0.03) for i in range(10)]
    base.write_mesh(stage, "/Root/neck/mesh", *base.tube(neck_path, [0.085] * 10, 28), looks["body"])
    head = base.UsdGeom.Xform.Define(stage, "/Root/head")
    head.AddTranslateOp().Set(base.Gf.Vec3d(0, 1.04, 0.04))
    base.write_mesh(stage, "/Root/head/mesh", *base.sphere(0.195, 48, 64, (1.04, 0.98, 0.90), (0, 0, 0)), looks["body"])
    # The head is 0.195 * 0.90 deep: its front is z=0.175 on the middle line, 0.163 at the eyes and 0.134 at the
    # cheeks. Every face part is seated in that surface, so nothing floats in front of it from the side.
    base.write_mesh(stage, "/Root/head/blushL", *base.sphere(0.038, 16, 20, (1.15, 0.72, 0.28), (-0.12, -0.05, 0.136)), looks["blush"])
    base.write_mesh(stage, "/Root/head/blushR", *base.sphere(0.038, 16, 20, (1.15, 0.72, 0.28), (0.12, -0.05, 0.136)), looks["blush"])
    base.write_mesh(stage, "/Root/head/browL", *base.sphere(0.028, 12, 16, (1.5, 0.26, 0.32), (-0.068, 0.088, 0.142)), looks["brow"])
    base.write_mesh(stage, "/Root/head/browR", *base.sphere(0.028, 12, 16, (1.5, 0.26, 0.32), (0.068, 0.088, 0.142)), looks["brow"])
    for side, tag in ((-1, "L"), (1, "R")):
        eye = base.UsdGeom.Xform.Define(stage, f"/Root/head/eye{tag}")
        eye.AddTranslateOp().Set(base.Gf.Vec3d(side * 0.072, 0.02, 0.150))
        base.write_mesh(stage, f"/Root/head/eye{tag}/eyeWhite", *base.sphere(0.058, 28, 36, (1, 1.08, 0.72), (0, 0, 0)), looks["eyeWhite"])
        base.write_mesh(stage, f"/Root/head/eye{tag}/iris", *base.sphere(0.034, 22, 28, (1, 1.05, 0.45), (0, 0, 0.028)), looks["iris"])
        base.write_mesh(stage, f"/Root/head/eye{tag}/pupil", *base.sphere(0.018, 16, 20, (1, 1.05, 0.4), (0, 0, 0.040)), looks["pupil"])
        base.write_mesh(stage, f"/Root/head/eye{tag}/catchlight", *base.sphere(0.012, 12, 14, center=(-side * 0.012, 0.016, 0.050)), looks["glint"])
        base.write_mesh(stage, f"/Root/head/eye{tag}/catchlightB", *base.sphere(0.006, 10, 12, center=(side * 0.010, -0.008, 0.048)), looks["glint"])
        base.write_mesh(stage, f"/Root/head/eye{tag}/lid", *base.sphere(0.060, 16, 20, (1.02, 0.28, 0.55), (0, 0.042, 0.01)), looks["lid"])
    # A short round beak. Each half starts inside the head and closes to a point, so it has no open end.
    def beak_half(y, start, tip, radius):
        steps = np.linspace(0, 1, 18)
        path = [(0, y - 0.012 * t * t, start + (tip - start) * t) for t in steps]
        radii = [max(radius * math.sqrt(1 - t ** 2.4), 0.0004) for t in steps]
        verts, norms, uvs, faces = base.tube(path, radii, 24)
        # tube() gives normals straight out from the path. Where the beak narrows they lean to the tip,
        # so the rounded end takes the light as a round end does.
        lean = -np.gradient(np.array(radii)) / np.gradient(np.linalg.norm(np.array(path) - np.array(path[0]), axis=1))
        norms = np.array(norms, np.float32).reshape(len(steps), -1, 3)
        norms[:, :, 2] += np.clip(lean, 0, 6)[:, None]
        norms /= np.linalg.norm(norms, axis=2, keepdims=True)
        return verts, norms.reshape(-1, 3), uvs, faces

    base.write_mesh(stage, "/Root/head/beakUpper", *beak_half(-0.028, 0.10, 0.266, 0.046), looks["beak"])
    base.write_mesh(stage, "/Root/head/beakLower", *beak_half(-0.060, 0.10, 0.246, 0.034), looks["beak"])
    crest = base.UsdGeom.Xform.Define(stage, "/Root/head/crest")
    crest.AddTranslateOp().Set(base.Gf.Vec3d(0, 0.16, -0.02))
    for i, x in enumerate((-0.046, -0.014, 0.018, 0.050)):
        sweep = -0.05 + i * 0.03
        path = []
        radii = []
        for t in np.linspace(0, 1, 16):
            path.append((x + sweep * t * t, 0.02 + 0.07 * math.sin(t * math.pi * 0.85) + 0.04 * t, -0.01 - 0.16 * t - 0.03 * t * t))
            radii.append(0.022 * (1 - 0.72 * t))
        base.write_mesh(stage, f"/Root/head/crest/plume_{i}", *base.tube(path, radii, 14), looks["crest"])

    def rounded_wing(side, lift):
        verts, norms, uvs, faces = [], [], [], []
        rows, cols = 16, 22
        for i in range(rows + 1):
            v = i / rows
            for j in range(cols + 1):
                u = j / cols
                x = side * (0.34 + u * 0.26)
                y = 0.50 + lift - v * 0.28 + math.sin(u * math.pi) * 0.05
                z = 0.02 + math.sin(v * math.pi) * 0.08 * (1 - u * 0.3)
                verts.append((x, y, z))
                norms.append((side * 0.55, 0.15, 0.82))
                uvs.append((u, 1 - v))
        for i in range(rows):
            for j in range(cols):
                a = i * (cols + 1) + j
                b = a + cols + 1
                if side > 0:
                    faces += [(a, a + 1, b), (a + 1, b + 1, b)]
                else:
                    faces += [(a, b, a + 1), (a + 1, b, b + 1)]
        n = np.array(norms, np.float32)
        n /= np.linalg.norm(n, axis=1, keepdims=True) + 1e-8
        return np.array(verts, np.float32), n, np.array(uvs, np.float32), faces

    base.write_mesh(stage, "/Root/wingL", *rounded_wing(-1, 0.0), looks["body"])
    base.write_mesh(stage, "/Root/wingR", *rounded_wing(1, 0.08), looks["body"])
    for side, tag in ((-1, "L"), (1, "R")):
        path = [(side * 0.10, 0.04 + t * 0.15, 0.02) for t in np.linspace(0, 1, 10)]
        base.write_mesh(stage, f"/Root/leg{tag}", *base.tube(path, [0.026] * 10, 14), looks["leg"])
        base.write_mesh(stage, f"/Root/foot{tag}", *base.sphere(0.048, 12, 16, (1.15, 0.28, 1.15), (side * 0.10, 0.022, 0.05)), looks["leg"])
        for toe, dx in enumerate((-0.028, 0.0, 0.028)):
            base.write_mesh(stage, f"/Root/toe{tag}{toe}", *base.sphere(0.016, 8, 10, (1.0, 0.45, 1.6), (side * 0.10 + dx, 0.016, 0.11)), looks["leg"])
    # tube() is round across. This ring is taller than it is deep, as a thick knit is.
    base.write_mesh(stage, "/Root/scarf", *scarf_torus(0.143, 0.118, 0.058, 0.095, (0, 0.80, 0.03)), looks["scarf"])
    scarf_tail = base.UsdGeom.Xform.Define(stage, "/Root/scarfTail")
    scarf_tail.AddTranslateOp().Set(base.Gf.Vec3d(-0.06, 0.76, 0.52))
    local_tail = [(0.01 * math.sin(t * math.pi), -t * 0.30, 0.01 + 0.02 * t) for t in np.linspace(0, 1, 14)]
    base.write_mesh(stage, "/Root/scarfTail/mesh", *base.tube(local_tail, [0.048 - t * 0.012 for t in np.linspace(0, 1, 14)], 16), looks["scarf"])
    for i, x in enumerate((-0.025, 0.0, 0.025)):
        fringe = [(x, -0.28 - t * 0.07, 0.03) for t in np.linspace(0, 1, 8)]
        base.write_mesh(stage, f"/Root/scarfTail/fringe_{i}", *base.tube(fringe, [0.008] * 8, 8), looks["scarf"])
    strap = [(-0.16 + t * 0.34, 0.70 - t * 0.26, 0.46 + 0.06 * math.sin(t * math.pi)) for t in np.linspace(0, 1, 16)]
    base.write_mesh(stage, "/Root/strap", *base.tube(strap, [0.018] * 16, 12), looks["strap"])
    base.write_mesh(stage, "/Root/buckle", *base.sphere(0.028, 12, 16, (1.15, 0.75, 0.32), (0.02, 0.56, 0.52)), looks["buckle"])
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
        ("body", base.sphere(0.055, 10, 14, (0.5, 0.35, 2.4), (0, 0, 0)), "gold"),
        ("wing", base.sphere(0.04, 8, 12, (3.6, 0.12, 0.9), (0, 0, 0)), "gold"),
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
