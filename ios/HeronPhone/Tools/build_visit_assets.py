"""The parts that pivot_dreamworks_assets.py builds the visit-stage USDZ assets with.

Furniture comes from Poly Haven glTF (CC0). The authored meshes get
1024 PBR textures.
"""
from __future__ import annotations

import json
import math
import os
import shutil
import zipfile
import zlib
from pathlib import Path

import numpy as np
import trimesh
from PIL import Image
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdUtils, Vt

OUT = Path(__file__).resolve().parents[3] / "shared/HeronVisit/Sources/HeronVisit/Assets3D"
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
                maps.update(solid_maps(work / mat_name, (90, 96, 104), 90, 40, seed=zlib.crc32(mat_name.encode()) % 1000))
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
