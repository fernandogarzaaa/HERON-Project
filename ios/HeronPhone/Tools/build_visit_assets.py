#!/usr/bin/env python3
"""Build bundled visit-stage USDZ assets and tonemap the CC0 HDRI.

Furniture comes from Poly Haven glTF (CC0). The heron, accessories, shelf, sofa,
and architectural maps are high-detail authored meshes with 1024 PBR textures.
"""
from __future__ import annotations

import json
import math
import os
import shutil
import zipfile
from pathlib import Path

import numpy as np
import trimesh
from PIL import Image
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdUtils, Vt

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Sources/HeronPhone/Resources/Assets3D"
PH = Path("/tmp/ph")
WORK = Path("/tmp/heron-usdz")
TEX = 1024


def save_rgb(path: Path, arr: np.ndarray, quality: int = 72) -> None:
    img = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "RGB")
    img.save(path.with_suffix(".jpg"), quality=quality, optimize=True)


def save_gray(path: Path, arr: np.ndarray) -> None:
    Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "L").convert("RGB").save(path.with_suffix(".jpg"), quality=70, optimize=True)


def noise(h: int, w: int, scale: float, seed: int) -> np.ndarray:
    rng = np.random.default_rng(seed)
    gh, gw = max(2, int(h / scale)), max(2, int(w / scale))
    grid = rng.random((gh, gw))
    ys = np.linspace(0, gh - 1, h)
    xs = np.linspace(0, gw - 1, w)
    y0 = np.floor(ys).astype(int)
    x0 = np.floor(xs).astype(int)
    y1 = np.clip(y0 + 1, 0, gh - 1)
    x1 = np.clip(x0 + 1, 0, gw - 1)
    fy = (ys - y0)[:, None]
    fx = (xs - x0)[None, :]
    n00 = grid[y0][:, x0]
    n10 = grid[y0][:, x1]
    n01 = grid[y1][:, x0]
    n11 = grid[y1][:, x1]
    return (n00 * (1 - fx) + n10 * fx) * (1 - fy) + (n01 * (1 - fx) + n11 * fx) * fy


def normal_from_height(height: np.ndarray, strength: float = 4.0) -> np.ndarray:
    dy, dx = np.gradient(height.astype(np.float32))
    nx, ny, nz = -dx * strength, -dy * strength, np.ones_like(height)
    n = np.stack([nx, ny, nz], axis=-1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True) + 1e-8
    return ((n * 0.5 + 0.5) * 255).astype(np.uint8)


def feather_maps(prefix: Path, base: tuple[int, int, int], seed: int) -> dict[str, str]:
    h = noise(TEX, TEX, 18, seed)
    fine = noise(TEX, TEX, 4, seed + 3)
    albedo = np.zeros((TEX, TEX, 3), np.float32)
    for i, c in enumerate(base):
        albedo[..., i] = c * (0.78 + 0.28 * h) + 10 * (fine - 0.5)
    rough = 140 + 70 * (1 - h) + 20 * fine
    metal = np.full((TEX, TEX), 8)
    ao = 180 + 60 * h
    emis = np.zeros((TEX, TEX, 3), np.float32)
    nrm = normal_from_height(0.55 * h + 0.45 * fine, 6.5)
    save_rgb(prefix.with_name(prefix.name + "_albedo.jpg"), albedo)
    save_rgb(prefix.with_name(prefix.name + "_normal.jpg"), nrm)
    save_gray(prefix.with_name(prefix.name + "_roughness.jpg"), rough)
    save_gray(prefix.with_name(prefix.name + "_metallic.jpg"), metal)
    save_gray(prefix.with_name(prefix.name + "_ao.jpg"), ao)
    save_rgb(prefix.with_name(prefix.name + "_emissive.jpg"), emis)
    return {k: prefix.name + f"_{k}.jpg" for k in ["albedo", "normal", "roughness", "metallic", "ao", "emissive"]}


def solid_maps(prefix: Path, color: tuple[int, int, int], rough: int, metal: int, emit: tuple[int, int, int] = (0, 0, 0), seed: int = 1) -> dict[str, str]:
    grain = noise(TEX, TEX, 10, seed)
    albedo = np.zeros((TEX, TEX, 3), np.float32)
    for i, c in enumerate(color):
        albedo[..., i] = c * (0.88 + 0.18 * grain)
    nrm = normal_from_height(grain, 2.4)
    save_rgb(prefix.with_name(prefix.name + "_albedo.jpg"), albedo)
    save_rgb(prefix.with_name(prefix.name + "_normal.jpg"), nrm)
    save_gray(prefix.with_name(prefix.name + "_roughness.jpg"), np.full((TEX, TEX), rough) + 18 * grain)
    save_gray(prefix.with_name(prefix.name + "_metallic.jpg"), np.full((TEX, TEX), metal))
    save_gray(prefix.with_name(prefix.name + "_ao.jpg"), 200 + 40 * grain)
    emis = np.zeros((TEX, TEX, 3), np.float32)
    emis[:] = emit
    save_rgb(prefix.with_name(prefix.name + "_emissive.jpg"), emis)
    return {k: prefix.name + f"_{k}.jpg" for k in ["albedo", "normal", "roughness", "metallic", "ao", "emissive"]}


def sphere(radius: float, stacks: int, slices: int, scale=(1, 1, 1), center=(0, 0, 0), displace=None):
    verts, norms, uvs, faces = [], [], [], []
    for i in range(stacks + 1):
        v = i / stacks
        phi = v * math.pi
        for j in range(slices + 1):
            u = j / slices
            th = u * math.tau
            x = math.sin(phi) * math.cos(th)
            y = math.cos(phi)
            z = math.sin(phi) * math.sin(th)
            p = np.array([x, y, z], np.float32)
            if displace:
                p = p * (1.0 + displace(u, v, p))
            p = p * np.array([radius * scale[0], radius * scale[1], radius * scale[2]]) + np.array(center)
            n = p - np.array(center)
            n = n / (np.linalg.norm(n) + 1e-8)
            verts.append(p)
            norms.append(n)
            uvs.append((u, 1 - v))
    for i in range(stacks):
        for j in range(slices):
            a = i * (slices + 1) + j
            b = a + slices + 1
            faces += [(a, a + 1, b), (a + 1, b + 1, b)]
    return np.array(verts), np.array(norms), np.array(uvs), faces


def tube(path, radii, slices=28):
    """Rings around a path of points. Each ring stands square to the path, however it runs."""
    points = np.array(path, np.float64)
    ways = np.gradient(points, axis=0) if len(points) > 1 else np.array([[0.0, 1.0, 0.0]])
    verts, norms, uvs, faces = [], [], [], []
    rings = len(points)
    way, side = np.array([0.0, 1.0, 0.0]), np.array([1.0, 0.0, 0.0])
    for i, (p, r) in enumerate(zip(points, radii)):
        length = np.linalg.norm(ways[i])
        if length > 1e-9:
            way = ways[i] / length
        # The next ring takes over the direction of the last one, so the tube never twists.
        flat = side - way * np.dot(side, way)
        if np.linalg.norm(flat) < 1e-3:
            axis = np.eye(3)[np.argmin(np.abs(way))]
            flat = axis - way * np.dot(axis, way)
        side = flat / np.linalg.norm(flat)
        across = np.cross(side, way)
        t = i / max(1, rings - 1)
        for j in range(slices + 1):
            u = j / slices
            a = u * math.tau
            n = side * math.cos(a) + across * math.sin(a)
            verts.append(p + n * r)
            norms.append(n)
            uvs.append((u, t))
    for i in range(rings - 1):
        for j in range(slices):
            a = i * (slices + 1) + j
            b = a + slices + 1
            faces += [(a, b, a + 1), (a + 1, b, b + 1)]
    return np.array(verts), np.array(norms), np.array(uvs), faces


def wing(side: float):
    verts, norms, uvs, faces = [], [], [], []
    rows, cols = 18, 28
    for i in range(rows + 1):
        v = i / rows
        for j in range(cols + 1):
            u = j / cols
            x = side * (0.16 + u * 0.34)
            y = 0.78 - v * 0.42 + math.sin(u * math.pi) * 0.04
            z = (v - 0.5) * 0.22 * (0.4 + 0.6 * u)
            # feather ridges
            z += 0.008 * math.sin(u * 28 + v * 6)
            verts.append((x, y, z))
            norms.append((side * 0.2, 0.3, 0.9 if side > 0 else -0.9))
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


def prepare_stage(stage) -> None:
    """Meter units and Y-up. USD defaults metersPerUnit to 0.01, and RealityKit honors that."""
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
    UsdGeom.SetStageMetersPerUnit(stage, 1.0)


def write_mesh(stage, path, verts, norms, uvs, faces, material):
    mesh = UsdGeom.Mesh.Define(stage, path)
    points = [Gf.Vec3f(*map(float, v)) for v in verts]
    mesh.CreatePointsAttr(points)
    mesh.CreateFaceVertexCountsAttr([3] * len(faces))
    mesh.CreateFaceVertexIndicesAttr([i for f in faces for i in f])
    mesh.CreateNormalsAttr([Gf.Vec3f(*map(float, n)) for n in norms])
    mesh.SetNormalsInterpolation("vertex")
    pv = UsdGeom.PrimvarsAPI(mesh).CreatePrimvar("st", Sdf.ValueTypeNames.TexCoord2fArray, UsdGeom.Tokens.vertex)
    pv.Set([Gf.Vec2f(float(u), float(v)) for u, v in uvs])
    mesh.CreateSubdivisionSchemeAttr("none")
    mesh.CreateDoubleSidedAttr(True)
    if points:
        xs, ys, zs = zip(*[(p[0], p[1], p[2]) for p in points])
        mesh.CreateExtentAttr([Gf.Vec3f(min(xs), min(ys), min(zs)), Gf.Vec3f(max(xs), max(ys), max(zs))])
    UsdShade.MaterialBindingAPI(mesh).Bind(material)
    return mesh


def make_material(stage, name, maps, folder: Path):
    mat = UsdShade.Material.Define(stage, f"/Looks/{name}")
    shader = UsdShade.Shader.Define(stage, f"/Looks/{name}/Preview")
    shader.CreateIdAttr("UsdPreviewSurface")
    st = UsdShade.Shader.Define(stage, f"/Looks/{name}/st")
    st.CreateIdAttr("UsdPrimvarReader_float2")
    st.CreateInput("varname", Sdf.ValueTypeNames.Token).Set("st")
    st.CreateOutput("result", Sdf.ValueTypeNames.Float2)

    def tex(slot, file, channels="rgb"):
        t = UsdShade.Shader.Define(stage, f"/Looks/{name}/{slot}")
        t.CreateIdAttr("UsdUVTexture")
        t.CreateInput("file", Sdf.ValueTypeNames.Asset).Set(file)
        t.CreateInput("st", Sdf.ValueTypeNames.Float2).ConnectToSource(st.ConnectableAPI(), "result")
        t.CreateInput("wrapS", Sdf.ValueTypeNames.Token).Set("repeat")
        t.CreateInput("wrapT", Sdf.ValueTypeNames.Token).Set("repeat")
        t.CreateOutput(channels, Sdf.ValueTypeNames.Float3 if channels == "rgb" else Sdf.ValueTypeNames.Float)
        return t

    albedo = tex("albedo", maps["albedo"])
    nrm = tex("normal", maps["normal"])
    nrm.CreateInput("scale", Sdf.ValueTypeNames.Float4).Set(Gf.Vec4f(2, 2, 2, 1))
    nrm.CreateInput("bias", Sdf.ValueTypeNames.Float4).Set(Gf.Vec4f(-1, -1, -1, 0))
    rough = tex("rough", maps["roughness"], "r")
    metal = tex("metal", maps["metallic"], "r")
    ao = tex("ao", maps["ao"], "r")
    emis = tex("emis", maps["emissive"])
    shader.CreateInput("diffuseColor", Sdf.ValueTypeNames.Color3f).ConnectToSource(albedo.ConnectableAPI(), "rgb")
    shader.CreateInput("normal", Sdf.ValueTypeNames.Normal3f).ConnectToSource(nrm.ConnectableAPI(), "rgb")
    shader.CreateInput("roughness", Sdf.ValueTypeNames.Float).ConnectToSource(rough.ConnectableAPI(), "r")
    shader.CreateInput("metallic", Sdf.ValueTypeNames.Float).ConnectToSource(metal.ConnectableAPI(), "r")
    shader.CreateInput("occlusion", Sdf.ValueTypeNames.Float).ConnectToSource(ao.ConnectableAPI(), "r")
    shader.CreateInput("emissiveColor", Sdf.ValueTypeNames.Color3f).ConnectToSource(emis.ConnectableAPI(), "rgb")
    mat.CreateSurfaceOutput().ConnectToSource(shader.ConnectableAPI(), "surface")
    return mat


def package_usdz(stage_path: Path, usdz_path: Path) -> None:
    usdc = stage_path.with_suffix(".usdc")
    stage = Usd.Stage.Open(str(stage_path))
    prepare_stage(stage)
    stage.GetRootLayer().Save()
    stage.Export(str(usdc))
    if usdz_path.exists():
        usdz_path.unlink()
    UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath(str(usdc)), str(usdz_path))
    assert_usdz_alignment(usdz_path)


def assert_usdz_alignment(usdz_path: Path) -> None:
    data = usdz_path.read_bytes()
    offset = 0
    while offset + 30 <= len(data) and data[offset : offset + 4] == b"PK\x03\x04":
        method = int.from_bytes(data[offset + 8 : offset + 10], "little")
        flag = int.from_bytes(data[offset + 6 : offset + 8], "little")
        compressed = int.from_bytes(data[offset + 18 : offset + 22], "little")
        name_len = int.from_bytes(data[offset + 26 : offset + 28], "little")
        extra_len = int.from_bytes(data[offset + 28 : offset + 30], "little")
        data_off = offset + 30 + name_len + extra_len
        if method != 0 or data_off % 64 != 0:
            raise RuntimeError(f"{usdz_path.name} entry at {offset} is not 64-byte ZIP_STORED aligned")
        offset = data_off + compressed
        if flag & 0x8:
            offset += 16 if data[offset : offset + 4] == b"PK\x07\x08" else 12


def compress_image(src: Path, dst: Path) -> None:
    img = Image.open(src).convert("RGB")
    img.thumbnail((TEX, TEX), Image.Resampling.LANCZOS)
    if dst.suffix.lower() in {".jpg", ".jpeg"}:
        img.save(dst, quality=74, optimize=True)
    else:
        img.save(dst, optimize=True)


def convert_gltf(name: str, dest_name: str, emissive_mesh: str | None = None) -> None:
    src = PH / name
    gltf = next(src.glob("*.gltf"))
    scene = trimesh.load(gltf, force="scene")
    work = WORK / dest_name
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    stage = Usd.Stage.CreateNew(str(work / f"{dest_name}.usda"))
    prepare_stage(stage)
    UsdGeom.Xform.Define(stage, "/Root")
    stage.SetDefaultPrim(stage.GetPrimAtPath("/Root"))
    mats = {}
    nodes = list(scene.graph.nodes_geometry)
    for node_name in nodes:
        transform, geom_name = scene.graph.get(node_name)
        geom = scene.geometry[geom_name]
        visual = geom.visual
        material = getattr(visual, "material", None)
        mat_name = (getattr(material, "name", None) or geom_name).replace(".", "_")
        if mat_name not in mats:
            maps = {}
            albedo = getattr(material, "baseColorTexture", None) or getattr(material, "image", None)
            if albedo is not None:
                p = work / f"{mat_name}_albedo.jpg"
                albedo.convert("RGB").resize((TEX, TEX), Image.Resampling.LANCZOS).save(p, quality=74, optimize=True)
                maps["albedo"] = p.name
            else:
                maps.update(solid_maps(work / mat_name, (90, 96, 104), 90, 40, seed=hash(mat_name) % 1000))
            ntex = getattr(material, "normalTexture", None)
            if ntex is not None:
                p = work / f"{mat_name}_normal.jpg"
                ntex.convert("RGB").resize((TEX, TEX), Image.Resampling.LANCZOS).save(p, quality=78, optimize=True)
                maps["normal"] = p.name
            mr = getattr(material, "metallicRoughnessTexture", None)
            if mr is not None:
                arr = np.array(mr.convert("RGB").resize((TEX, TEX), Image.Resampling.LANCZOS))
                save_gray(work / f"{mat_name}_ao.jpg", arr[..., 0])
                save_gray(work / f"{mat_name}_roughness.jpg", arr[..., 1])
                save_gray(work / f"{mat_name}_metallic.jpg", arr[..., 2])
                maps["ao"] = f"{mat_name}_ao.jpg"
                maps["roughness"] = f"{mat_name}_roughness.jpg"
                maps["metallic"] = f"{mat_name}_metallic.jpg"
            emit = (40, 220, 255) if emissive_mesh and emissive_mesh in geom_name else (0, 0, 0)
            if "emissive" not in maps:
                save_rgb(work / f"{mat_name}_emissive.jpg", np.full((TEX, TEX, 3), emit, np.uint8))
                maps["emissive"] = f"{mat_name}_emissive.jpg"
            for key, fallback in [("normal", None), ("roughness", 140), ("metallic", 20), ("ao", 220)]:
                if key not in maps:
                    if key == "normal":
                        save_rgb(work / f"{mat_name}_normal.jpg", np.full((TEX, TEX, 3), (128, 128, 255), np.uint8))
                    else:
                        save_gray(work / f"{mat_name}_{key}.jpg", np.full((TEX, TEX), fallback))
                    maps[key] = f"{mat_name}_{key}.jpg"
            mats[mat_name] = make_material(stage, mat_name, maps, work)
        mesh = geom.copy()
        mesh.apply_transform(transform)
        verts = mesh.vertices.astype(np.float32)
        norms = mesh.vertex_normals.astype(np.float32)
        uvs = getattr(mesh.visual, "uv", None)
        if uvs is None:
            uvs = np.zeros((len(verts), 2), np.float32)
        faces = [tuple(map(int, f)) for f in mesh.faces]
        write_mesh(stage, f"/Root/{node_name.replace('.', '_')}", verts, norms, uvs, faces, mats[mat_name])
    stage.GetRootLayer().Save()
    package_usdz(work / f"{dest_name}.usda", OUT / f"{dest_name}.usdz")


def build_heron() -> None:
    work = WORK / "heron_cyber"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    maps = {
        "body": feather_maps(work / "body", (92, 118, 138), 11),
        "belly": feather_maps(work / "belly", (214, 196, 168), 19),
        "beak": solid_maps(work / "beak", (214, 122, 58), 70, 8, seed=4),
        "eye": solid_maps(work / "eye", (18, 20, 24), 18, 10, seed=5),
        "leg": solid_maps(work / "leg", (196, 112, 62), 90, 6, seed=6),
        "scarf": solid_maps(work / "scarf", (196, 92, 64), 150, 4, seed=7),
        "visor": solid_maps(work / "visor", (20, 28, 36), 22, 180, emit=(20, 210, 230), seed=8),
        "crest": feather_maps(work / "crest", (70, 92, 112), 23),
    }
    stage = Usd.Stage.CreateNew(str(work / "heron_cyber.usda"))
    prepare_stage(stage)
    UsdGeom.Xform.Define(stage, "/Root")
    stage.SetDefaultPrim(stage.GetPrimAtPath("/Root"))
    looks = {k: make_material(stage, k, v, work) for k, v in maps.items()}

    def feather(u, v, p):
        return 0.035 * math.sin(u * 46) * math.sin(v * 28) + 0.02 * math.sin(v * 60)

    write_mesh(stage, "/Root/body", *sphere(0.23, 48, 64, (1.05, 1.22, 0.95), (0, 0.78, 0.02), feather), looks["body"])
    write_mesh(stage, "/Root/belly", *sphere(0.15, 36, 48, (0.95, 1.1, 0.55), (0, 0.74, 0.13), feather), looks["belly"])
    neck_path = [(0, 0.98 + i * 0.018, 0.04 + i * 0.004) for i in range(22)]
    neck_r = [0.062 - i * 0.0007 for i in range(22)]
    write_mesh(stage, "/Root/neck", *tube(neck_path, neck_r, 32), looks["body"])
    write_mesh(stage, "/Root/head", *sphere(0.145, 40, 56, (1.02, 0.96, 1.08), (0, 1.40, 0.08), feather), looks["body"])
    write_mesh(stage, "/Root/crown", *sphere(0.08, 24, 32, (1.35, 0.42, 0.75), (0, 1.52, 0.02), feather), looks["crest"])
    for i, x in enumerate((-0.04, 0.0, 0.04)):
        path = [(x, 1.54 + t * 0.16, -0.02 - t * 0.10) for t in np.linspace(0, 1, 12)]
        radii = [0.018 * (1 - t * 0.7) for t in np.linspace(0, 1, 12)]
        write_mesh(stage, f"/Root/plume_{i}", *tube(path, radii, 16), looks["crest"])
    beak_path = [(0, 1.35, 0.18 + t * 0.28) for t in np.linspace(0, 1, 16)]
    beak_r = [0.038 * (1 - t * 0.82) for t in np.linspace(0, 1, 16)]
    write_mesh(stage, "/Root/beak", *tube(beak_path, beak_r, 24), looks["beak"])
    write_mesh(stage, "/Root/eye_l", *sphere(0.032, 20, 28, (1, 1.05, 0.85), (-0.055, 1.41, 0.19)), looks["eye"])
    write_mesh(stage, "/Root/eye_r", *sphere(0.032, 20, 28, (1, 1.05, 0.85), (0.055, 1.41, 0.19)), looks["eye"])
    write_mesh(stage, "/Root/glint_l", *sphere(0.009, 10, 12, center=(-0.046, 1.422, 0.214)), looks["eye"])
    write_mesh(stage, "/Root/glint_r", *sphere(0.009, 10, 12, center=(0.064, 1.422, 0.214)), looks["eye"])
    write_mesh(stage, "/Root/wing_l", *wing(-1), looks["body"])
    write_mesh(stage, "/Root/wing_r", *wing(1), looks["body"])
    for side, tag in ((-1, "l"), (1, "r")):
        path = [(side * 0.09, 0.08 + t * 0.42, 0.01) for t in np.linspace(0, 1, 14)]
        write_mesh(stage, f"/Root/leg_{tag}", *tube(path, [0.02] * 14, 16), looks["leg"])
        write_mesh(stage, f"/Root/foot_{tag}", *sphere(0.045, 12, 16, (1.1, 0.28, 1.6), (side * 0.09, 0.03, 0.05)), looks["leg"])
    scarf_path = [(math.sin(t * 3) * 0.02, 1.05, 0.12) for t in [0]]
    # woven scarf as a thick torus-like band plus hanging tail
    band = []
    radii = []
    for i in range(36):
        a = i / 36 * math.tau
        band.append((math.cos(a) * 0.13, 1.05, 0.04 + math.sin(a) * 0.10))
        radii.append(0.028)
    band.append(band[0])
    radii.append(radii[0])
    write_mesh(stage, "/Root/scarf", *tube(band, radii, 18), looks["scarf"])
    tail = [(0.04, 1.02 - t * 0.28, 0.14) for t in np.linspace(0, 1, 12)]
    write_mesh(stage, "/Root/scarf_tail", *tube(tail, [0.03 - t * 0.008 for t in np.linspace(0, 1, 12)], 16), looks["scarf"])
    write_mesh(stage, "/Root/visor", *sphere(0.16, 16, 28, (1.05, 0.28, 0.55), (0, 1.41, 0.16)), looks["visor"])
    stage.GetRootLayer().Save()
    package_usdz(work / "heron_cyber.usda", OUT / "heron_cyber.usdz")


def build_simple(name: str, builder) -> None:
    work = WORK / name
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    maps = builder(work)
    stage = Usd.Stage.CreateNew(str(work / f"{name}.usda"))
    prepare_stage(stage)
    UsdGeom.Xform.Define(stage, "/Root")
    stage.SetDefaultPrim(stage.GetPrimAtPath("/Root"))
    looks = {k: make_material(stage, k, v, work) for k, v in maps["maps"].items()}
    for mesh_name, data, mat in maps["meshes"]:
        write_mesh(stage, f"/Root/{mesh_name}", *data, looks[mat])
    stage.GetRootLayer().Save()
    package_usdz(work / f"{name}.usda", OUT / f"{name}.usdz")


def sofa_builder(work: Path):
    maps = {
        "cloth": solid_maps(work / "cloth", (48, 54, 62), 160, 6, seed=31),
        "metal": solid_maps(work / "metal", (70, 76, 84), 50, 210, seed=32),
    }
    meshes = [
        ("seat", sphere(0.42, 24, 32, (1.7, 0.28, 0.85), (0, 0.38, 0)), "cloth"),
        ("back", sphere(0.38, 24, 32, (1.7, 0.7, 0.22), (0, 0.72, -0.28)), "cloth"),
        ("arm_l", sphere(0.16, 16, 20, (0.35, 0.7, 0.9), (-0.72, 0.52, 0)), "cloth"),
        ("arm_r", sphere(0.16, 16, 20, (0.35, 0.7, 0.9), (0.72, 0.52, 0)), "cloth"),
    ]
    for x in (-0.55, 0.55):
        meshes.append((f"leg_{'l' if x < 0 else 'r'}", tube([(x, 0.02, 0.22), (x, 0.28, 0.22)], [0.025, 0.025], 12), "metal"))
    return {"maps": maps, "meshes": meshes}


def shelf_builder(work: Path):
    maps = {
        "wood": solid_maps(work / "wood", (62, 42, 30), 120, 8, seed=41),
        "metal": solid_maps(work / "metal", (80, 86, 94), 40, 220, seed=42),
    }
    meshes = []
    for i, y in enumerate((0.12, 0.52, 0.92, 1.32)):
        meshes.append((f"board_{i}", sphere(0.04, 8, 12, (18, 0.4, 4.2), (0, y, 0)), "wood"))
    for x in (-0.72, 0.72):
        meshes.append((f"post_{'l' if x < 0 else 'r'}", tube([(x, 0.02, 0), (x, 1.4, 0)], [0.03, 0.03], 12), "metal"))
    return {"maps": maps, "meshes": meshes}


def hat_builder(work: Path):
    maps = {"cloth": solid_maps(work / "cloth", (70, 78, 92), 140, 10, seed=51)}
    meshes = [
        ("crown", sphere(0.14, 20, 28, (1, 0.78, 1), (0, 0.10, 0)), "cloth"),
        ("brim", sphere(0.19, 12, 28, (1, 0.14, 1), (0, 0.02, 0.02)), "cloth"),
    ]
    return {"maps": maps, "meshes": meshes}


def glasses_builder(work: Path):
    maps = {
        "frame": solid_maps(work / "frame", (24, 28, 34), 30, 200, seed=61),
        "lens": solid_maps(work / "lens", (40, 80, 90), 12, 40, emit=(10, 40, 50), seed=62),
    }
    meshes = [
        ("lens_l", sphere(0.045, 12, 18, (1, 0.8, 0.2), (-0.055, 0, 0)), "lens"),
        ("lens_r", sphere(0.045, 12, 18, (1, 0.8, 0.2), (0.055, 0, 0)), "lens"),
        ("bridge", tube([(-0.02, 0, 0), (0.02, 0, 0)], [0.008, 0.008], 10), "frame"),
    ]
    return {"maps": maps, "meshes": meshes}


def wear_builder(work: Path):
    maps = {"cloth": solid_maps(work / "cloth", (180, 86, 64), 150, 4, seed=71)}
    meshes = [("cape", sphere(0.22, 16, 24, (1.1, 1.3, 0.12), (0, 0, 0)), "cloth")]
    return {"maps": maps, "meshes": meshes}


def architectural_maps() -> None:
    # walnut floor, concrete wall, neon skyline
    grain = noise(TEX, TEX, 8, 90)
    boards = np.linspace(0, 18, TEX)
    plank = (np.sin(boards)[:, None] * 0.5 + 0.5)
    albedo = np.zeros((TEX, TEX, 3), np.float32)
    albedo[..., 0] = 62 + 28 * grain + 10 * plank
    albedo[..., 1] = 40 + 16 * grain + 6 * plank
    albedo[..., 2] = 28 + 10 * grain
    save_rgb(OUT / "floor_walnut_albedo.jpg", albedo)
    save_rgb(OUT / "floor_walnut_normal.jpg", normal_from_height(0.6 * grain + 0.4 * plank, 5))
    save_gray(OUT / "floor_walnut_roughness.jpg", 70 + 40 * (1 - grain))
    wall = noise(TEX, TEX, 22, 91)
    walbedo = np.stack([38 + 18 * wall, 40 + 16 * wall, 46 + 18 * wall], axis=-1)
    save_rgb(OUT / "wall_concrete_albedo.jpg", walbedo)
    save_rgb(OUT / "wall_concrete_normal.jpg", normal_from_height(wall, 3.2))
    save_gray(OUT / "wall_concrete_roughness.jpg", 150 + 40 * wall)
    # skyline
    w, h = 2048, 1024
    sky = np.zeros((h, w, 3), np.float32)
    for y in range(h):
        t = y / h
        sky[y, :, 0] = 8 + 18 * t
        sky[y, :, 1] = 10 + 22 * t
        sky[y, :, 2] = 22 + 40 * t
    rng = np.random.default_rng(7)
    x = 0
    while x < w:
        bw = int(rng.integers(40, 140))
        bh = int(rng.integers(180, 620))
        color = rng.integers(12, 28, size=3)
        sky[h - bh : h, x : min(w, x + bw)] = color
        for wy in range(h - bh + 8, h - 8, 14):
            for wx in range(x + 6, min(w, x + bw) - 6, 12):
                if rng.random() > 0.35:
                    neon = rng.choice([(40, 220, 255), (255, 60, 180), (255, 180, 60), (180, 255, 220)])
                    sky[wy : wy + 6, wx : wx + 6] = neon
        x += bw + int(rng.integers(4, 16))
    save_rgb(OUT / "skyline_night.jpg", sky, quality=80)


def tonemap_hdri() -> None:
    path = OUT / "shanghai_bund_1k.hdr"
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
    Image.fromarray((mapped * 255).astype(np.uint8), "RGB").save(OUT / "shanghai_bund_1k.png", optimize=True)


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    WORK.mkdir(parents=True, exist_ok=True)
    convert_gltf("metal_office_desk", "cyber_desk")
    convert_gltf("modern_arm_chair_01", "cyber_chair")
    convert_gltf("classic_laptop", "cyber_monitor", emissive_mesh="screen")
    convert_gltf("desk_lamp_arm_01", "cyber_lamp", emissive_mesh="light")
    convert_gltf("potted_plant_04", "cyber_plant")
    build_heron()
    build_simple("cyber_sofa", sofa_builder)
    build_simple("cyber_shelf", shelf_builder)
    build_simple("wear_hat", hat_builder)
    build_simple("wear_glasses", glasses_builder)
    build_simple("wear_cape", wear_builder)
    architectural_maps()
    tonemap_hdri()
    print("assets:")
    total = 0
    for p in sorted(OUT.iterdir()):
        print(f"  {p.name:28} {p.stat().st_size/1024:8.1f} KB")
        total += p.stat().st_size
    print(f"total {total/1024/1024:.2f} MB")


if __name__ == "__main__":
    main()
