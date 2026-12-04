"""Shared utilities for the GLB A/B avatar comparison pipeline (Route 1 & Route 2).

Provides:
  - GLB path resolution and welded manifold loading (with unpacked PNG textures)
  - Dynamic parsing of the 52 ARKit names and 8 App expression presets
  - UV-based per-vertex sRGB sampling
  - 30-bone chibi armature matching GLB anatomy (vertical center bones, roll=0; +3 right-hand finger bones; +2 cat-ear bones)
  - Anatomical capsule + Laplacian-smoothed Top-4 skin weighting
  - 9 chibi-adapted procedural actions matching ActionTag.rawValue
  - Cycles CPU studio lighting and pure-NumPy PNG/image grid helpers

Run self-test:
    blender --background --factory-startup --python scripts/glb_ab_common.py -- --self-test
"""

from __future__ import annotations

import argparse
import json
import math
import re
import struct
import sys
import zlib
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Quaternion, Vector

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import avatar_common as ac  # noqa: E402

ROOT = SCRIPT_DIR.parent
REPO_ROOT = ROOT.parent.parent.parent
WORK_DIR = ROOT / "work" / "glb-ab"
TEXTURE_DIR = ROOT / "textures" / "glb_ab"
OUT_DIR = ROOT / "out"
RENDER_DIR = ROOT / "renders" / "glb-ab"
REPORT_PATH = ROOT / "reports" / "validation-glb-ab.md"

BLENDSHAPE_INDEX_SWIFT = (
    REPO_ROOT / "Packages" / "MiniMateKit" / "Sources" / "MMAvatar" / "BlendShapeIndex.swift"
)
EXPRESSION_PRESETS_JSON = (
    REPO_ROOT
    / "Packages"
    / "MiniMateKit"
    / "Sources"
    / "MMEmotion"
    / "Resources"
    / "expression-presets.json"
)


# ---------------------------------------------------------------------------
# Path & contract source loaders
# ---------------------------------------------------------------------------


def resolve_glb_path(cli_path: str | None = None) -> Path:
    """Resolve the source mini-mate-avatar-lite.glb path without silent fallback on explicit arg."""
    if cli_path is not None:
        p = Path(cli_path).expanduser().resolve()
        if not p.is_file():
            raise SystemExit(f"指定的 GLB 文件不存在：{p}")
        return p

    candidates = [
        WORK_DIR / "mini-mate-avatar-lite.glb",
        Path("/tmp/mini-mate-avatar-lite.glb"),
        Path.home() / "Downloads" / "mini-mate-avatar-lite.glb",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate.resolve()
    searched = "\n  - ".join(str(c) for c in candidates)
    raise SystemExit(f"找不到 mini-mate-avatar-lite.glb，已尝试：\n  - {searched}")


def load_arkit_names() -> list[str]:
    """Parse the canonical 52 ARKit blendShape names from BlendShapeIndex.swift."""
    if not BLENDSHAPE_INDEX_SWIFT.is_file():
        raise SystemExit(f"找不到 ARKit 契约源文件：{BLENDSHAPE_INDEX_SWIFT}")
    text = BLENDSHAPE_INDEX_SWIFT.read_text(encoding="utf-8")
    match = re.search(r"public static let arkitNames\s*:\s*\[String\]\s*=\s*\[(.*?)\]", text, re.S)
    if not match:
        raise SystemExit(f"无法从 {BLENDSHAPE_INDEX_SWIFT} 解析 arkitNames 数组")
    names = re.findall(r'"([A-Za-z0-9_]+)"', match.group(1))
    if len(names) != 52 or len(set(names)) != 52:
        raise SystemExit(f"期望 52 个唯一 ARKit 名称，实际解析到 {len(names)} 个（唯一 {len(set(names))} 个）")
    return names


def load_expression_presets() -> dict[str, dict[str, float]]:
    """Load the 8 App expression presets from expression-presets.json."""
    if not EXPRESSION_PRESETS_JSON.is_file():
        raise SystemExit(f"找不到表情预设源文件：{EXPRESSION_PRESETS_JSON}")
    entries = json.loads(EXPRESSION_PRESETS_JSON.read_text(encoding="utf-8"))
    presets: dict[str, dict[str, float]] = {}
    for entry in entries:
        emo = entry.get("emotion")
        weights = entry.get("weights", {})
        if not emo:
            raise SystemExit("expression-presets.json 存在缺少 emotion 字段的条目")
        presets[str(emo)] = {str(k): float(v) for k, v in weights.items()}
    if len(presets) != 8:
        raise SystemExit(f"期望 8 种情绪预设，实际读取 {len(presets)} 种：{list(presets)}")
    return presets


# ---------------------------------------------------------------------------
# GLB import, welding & texture unpacking
# ---------------------------------------------------------------------------


def _mesh_manifold_stats(mesh: bpy.types.Mesh) -> tuple[int, int, int, int]:
    bm = bmesh.new()
    bm.from_mesh(mesh)
    bm.edges.ensure_lookup_table()
    verts = len(bm.verts)
    tris = sum(len(f.verts) - 2 for f in bm.faces)
    boundary = sum(1 for e in bm.edges if len(e.link_faces) == 1)
    non_manifold = sum(1 for e in bm.edges if len(e.link_faces) > 2)
    bm.free()
    return verts, tris, boundary, non_manifold


def _unpack_glb_textures() -> dict[str, Path]:
    """Write packed GLB images to TEXTURE_DIR and rebind absolute disk paths.

    GLB images are opaque RGB JPEG sources; saving as quality-92 JPEG preserves original
    fidelity while keeping USDZ bundles compact (~3-4 MB instead of >10 MB PNG bloat).
    """
    TEXTURE_DIR.mkdir(parents=True, exist_ok=True)
    saved: dict[str, Path] = {}
    bpy.context.scene.render.image_settings.quality = 92
    for img in list(bpy.data.images):
        if img.size[0] <= 0 or img.size[1] <= 0:
            continue
        colorspace = img.colorspace_settings.name
        safe_name = re.sub(r"[^A-Za-z0-9_.-]+", "_", img.name)
        if not safe_name.startswith("glb_"):
            safe_name = f"glb_{safe_name}"
        out_path = (TEXTURE_DIR / f"{Path(safe_name).stem}.jpg").resolve()
        img.filepath_raw = str(out_path)
        img.file_format = "JPEG"
        img.save()
        if img.packed_file is not None:
            img.unpack(method="REMOVE")
        img.filepath = str(out_path)
        img.reload()
        img.colorspace_settings.name = colorspace
        saved[img.name] = out_path
    return saved


def import_and_weld_glb(
    glb_path: Path,
    weld_dist: float = 1e-5,
) -> tuple[bpy.types.Object, dict[str, Path]]:
    """Reset scene, import GLB, weld UV-split seam vertices into a single manifold, unpack textures."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=str(glb_path))

    meshes = [obj for obj in bpy.context.scene.objects if obj.type == "MESH"]
    if len(meshes) != 1:
        raise SystemExit(f"期望 GLB 中恰好 1 个网格对象，实际 {len(meshes)} 个")
    obj = meshes[0]

    # Bake object transform into mesh so world coords == local coords
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)

    mesh = obj.data
    if len(mesh.uv_layers) < 1:
        raise SystemExit("GLB 网格缺少 UV 层")

    bm = bmesh.new()
    bm.from_mesh(mesh)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=weld_dist)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(mesh)
    bm.free()
    mesh.update()

    # Smooth shading across welded manifold
    mesh.polygons.foreach_set("use_smooth", [True] * len(mesh.polygons))
    mesh.update()

    verts, tris, boundary, non_manifold = _mesh_manifold_stats(mesh)
    if boundary != 0 or non_manifold != 0:
        raise SystemExit(
            f"GLB 焊接后不是闭合流形：verts={verts}, tris={tris}, "
            f"boundary={boundary}, non_manifold={non_manifold}"
        )

    textures = _unpack_glb_textures()
    print(
        f"GLB_WELDED {obj.name}: verts={verts}, tris={tris}, "
        f"boundary={boundary}, non_manifold={non_manifold}, textures={list(textures)}"
    )
    return obj, textures


def sample_vertex_rgb(obj: bpy.types.Object, image: bpy.types.Image) -> np.ndarray:
    """Sample mean sRGB [0, 1] color per vertex from active UV layer and given image."""
    mesh = obj.data
    n_verts = len(mesh.vertices)
    uv_layer = mesh.uv_layers.active
    if uv_layer is None:
        raise SystemExit(f"{obj.name} 缺少活动 UV 层")

    width, height = int(image.size[0]), int(image.size[1])
    if width <= 0 or height <= 0:
        raise SystemExit(f"贴图 {image.name} 尺寸异常：{image.size}")

    pixels = np.empty(width * height * 4, dtype=np.float32)
    image.pixels.foreach_get(pixels)
    pixels = pixels.reshape((height, width, 4))[:, :, :3]

    n_loops = len(mesh.loops)
    loop_verts = np.empty(n_loops, dtype=np.int32)
    mesh.loops.foreach_get("vertex_index", loop_verts)
    uvs = np.empty(n_loops * 2, dtype=np.float32)
    uv_layer.data.foreach_get("uv", uvs)
    uvs = uvs.reshape((n_loops, 2))

    xs = np.clip((uvs[:, 0] % 1.0) * (width - 1), 0, width - 1).astype(np.int32)
    ys = np.clip((uvs[:, 1] % 1.0) * (height - 1), 0, height - 1).astype(np.int32)
    loop_rgb = pixels[ys, xs]

    accum = np.zeros((n_verts, 3), dtype=np.float64)
    counts = np.zeros(n_verts, dtype=np.int32)
    np.add.at(accum, loop_verts, loop_rgb)
    np.add.at(counts, loop_verts, 1)
    counts = np.maximum(counts, 1)
    return (accum / counts[:, None]).astype(np.float32)


def is_hair_rgb(rgb: np.ndarray) -> np.ndarray:
    """Detect cool white / light-blue hair & hoodie pixels vs warm skin/iris/mouth."""
    r, g, b = rgb[:, 0], rgb[:, 1], rgb[:, 2]
    lum = 0.299 * r + 0.587 * g + 0.114 * b
    return (b >= r - 0.015) & (lum > 0.72)


# ---------------------------------------------------------------------------
# 30-bone chibi armature (strictly vertical center bones with roll = 0.0)
# ---------------------------------------------------------------------------

GLB_ACTION_NAMES: tuple[str, ...] = (*ac.ACTION_NAMES, "thinking")
RIGHT_HAND_BONES: tuple[str, ...] = (
    "J_Bip_R_Hand",
    "J_Bip_R_Thumb",
    "J_Bip_R_Index",
    "J_Bip_R_Fingers",
)

BONE_SPECS: list[tuple[str, str | None, tuple[float, float, float], tuple[float, float, float], bool]] = [
    # Center chain (vertical +Z, roll = 0.0 for RealityKit gaze alignment)
    ("Root", None, (0.0, 0.0, 0.0), (0.0, 0.0, 0.28), False),
    ("J_Bip_C_Hips", "Root", (0.0, 0.0, 0.28), (0.0, 0.0, 0.36), True),
    ("J_Bip_C_Spine", "J_Bip_C_Hips", (0.0, 0.0, 0.36), (0.0, 0.0, 0.44), True),
    ("J_Bip_C_Chest", "J_Bip_C_Spine", (0.0, 0.0, 0.44), (0.0, 0.0, 0.51), True),
    ("J_Bip_C_UpperChest", "J_Bip_C_Chest", (0.0, 0.0, 0.51), (0.0, 0.0, 0.575), True),
    ("J_Bip_C_Neck", "J_Bip_C_UpperChest", (0.0, -0.005, 0.575), (0.0, -0.005, 0.635), True),
    ("J_Bip_C_Head", "J_Bip_C_Neck", (0.0, -0.005, 0.635), (0.0, -0.005, 0.860), True),
    # Eye attachment bones (non-deform; keeps VRoid Face vertex groups valid)
    ("J_Adj_L_FaceEye", "J_Bip_C_Head", (0.075, -0.095, 0.768), (0.075, -0.150, 0.768), False),
    ("J_Adj_R_FaceEye", "J_Bip_C_Head", (-0.075, -0.095, 0.768), (-0.075, -0.150, 0.768), False),
    # Cat ear bones (deform; child of Head for sustained mute ear-droop)
    ("J_Opt_L_CatEar", "J_Bip_C_Head", (0.145, -0.012, 0.945), (0.195, -0.012, 1.035), True),
    ("J_Opt_R_CatEar", "J_Bip_C_Head", (-0.145, -0.012, 0.945), (-0.195, -0.012, 1.035), True),
    # Left arm (+X)
    ("J_Bip_L_Shoulder", "J_Bip_C_UpperChest", (0.030, 0.005, 0.525), (0.130, 0.008, 0.515), True),
    ("J_Bip_L_UpperArm", "J_Bip_L_Shoulder", (0.130, 0.008, 0.515), (0.195, 0.009, 0.420), True),
    ("J_Bip_L_LowerArm", "J_Bip_L_UpperArm", (0.195, 0.009, 0.420), (0.245, 0.008, 0.345), True),
    ("J_Bip_L_Hand", "J_Bip_L_LowerArm", (0.245, 0.008, 0.345), (0.292, 0.008, 0.265), True),
    # Right arm (-X) + 3 right-hand finger deform bones for thinking pose
    ("J_Bip_R_Shoulder", "J_Bip_C_UpperChest", (-0.030, 0.005, 0.525), (-0.130, 0.008, 0.515), True),
    ("J_Bip_R_UpperArm", "J_Bip_R_Shoulder", (-0.130, 0.008, 0.515), (-0.195, 0.009, 0.420), True),
    ("J_Bip_R_LowerArm", "J_Bip_R_UpperArm", (-0.195, 0.009, 0.420), (-0.245, 0.008, 0.345), True),
    ("J_Bip_R_Hand", "J_Bip_R_LowerArm", (-0.245, 0.008, 0.345), (-0.292, 0.008, 0.265), True),
    ("J_Bip_R_Thumb", "J_Bip_R_Hand", (-0.263, -0.016, 0.314), (-0.244, -0.036, 0.273), True),
    ("J_Bip_R_Index", "J_Bip_R_Hand", (-0.278, -0.013, 0.282), (-0.285, -0.016, 0.257), True),
    ("J_Bip_R_Fingers", "J_Bip_R_Hand", (-0.277, 0.015, 0.283), (-0.290, 0.018, 0.253), True),
    # Left leg (+X)
    ("J_Bip_L_UpperLeg", "J_Bip_C_Hips", (0.073, -0.006, 0.255), (0.073, -0.006, 0.175), True),
    ("J_Bip_L_LowerLeg", "J_Bip_L_UpperLeg", (0.073, -0.006, 0.175), (0.073, -0.006, 0.095), True),
    ("J_Bip_L_Foot", "J_Bip_L_LowerLeg", (0.073, -0.006, 0.095), (0.073, -0.055, 0.030), True),
    ("J_Bip_L_ToeBase", "J_Bip_L_Foot", (0.073, -0.055, 0.030), (0.073, -0.090, 0.015), True),
    # Right leg (-X)
    ("J_Bip_R_UpperLeg", "J_Bip_C_Hips", (-0.073, -0.006, 0.255), (-0.073, -0.006, 0.175), True),
    ("J_Bip_R_LowerLeg", "J_Bip_R_UpperLeg", (-0.073, -0.006, 0.175), (-0.073, -0.006, 0.095), True),
    ("J_Bip_R_Foot", "J_Bip_R_LowerLeg", (-0.073, -0.006, 0.095), (-0.073, -0.055, 0.030), True),
    ("J_Bip_R_ToeBase", "J_Bip_R_Foot", (-0.073, -0.055, 0.030), (-0.073, -0.090, 0.015), True),
]


def build_glb_armature(name: str = "Armature") -> bpy.types.Object:
    """Create the 30-bone chibi armature aligned to mini-mate-avatar-lite.glb."""
    arm_data = bpy.data.armatures.new(name)
    arm_obj = bpy.data.objects.new(name, arm_data)
    bpy.context.scene.collection.objects.link(arm_obj)
    bpy.context.view_layer.objects.active = arm_obj
    arm_obj.select_set(True)

    bpy.ops.object.mode_set(mode="EDIT")
    edit_bones: dict[str, bpy.types.EditBone] = {}
    for bname, parent_name, head, tail, use_deform in BONE_SPECS:
        eb = arm_data.edit_bones.new(bname)
        eb.head = Vector(head)
        eb.tail = Vector(tail)
        eb.roll = 0.0
        eb.use_deform = use_deform
        if parent_name is not None:
            eb.parent = edit_bones[parent_name]
            eb.use_connect = False
        edit_bones[bname] = eb
    bpy.ops.object.mode_set(mode="OBJECT")

    for pb in arm_obj.pose.bones:
        pb.rotation_mode = "QUATERNION"
    return arm_obj


# ---------------------------------------------------------------------------
# Anatomical capsule + Laplacian-diffused Top-4 skin weighting
# ---------------------------------------------------------------------------


def _smoothstep(x: np.ndarray | float) -> np.ndarray | float:
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3.0 - 2.0 * x)


def _point_to_segment_dist2(pts: np.ndarray, a: np.ndarray, b: np.ndarray) -> np.ndarray:
    ab = b - a
    denom = float(np.dot(ab, ab))
    if denom < 1e-12:
        diff = pts - a
        return np.sum(diff * diff, axis=1)
    t = np.clip(np.dot(pts - a, ab) / denom, 0.0, 1.0)
    proj = a[None, :] + t[:, None] * ab[None, :]
    diff = pts - proj
    return np.sum(diff * diff, axis=1)


def assign_glb_skin_weights(
    mesh_obj: bpy.types.Object,
    armature: bpy.types.Object,
    smooth_iters: int = 10,
    max_influences: int = 4,
) -> dict[str, int]:
    """Assign deterministic anatomical capsule weights + graph Laplacian smoothing + Top-4 norm."""
    mesh = mesh_obj.data
    n_verts = len(mesh.vertices)
    coords = np.empty(n_verts * 3, dtype=np.float64)
    mesh.vertices.foreach_get("co", coords)
    coords = coords.reshape((n_verts, 3))
    x, y, z = coords[:, 0], coords[:, 1], coords[:, 2]

    deform_bones = [b.name for b in armature.data.bones if b.use_deform]
    bone_idx = {name: i for i, name in enumerate(deform_bones)}
    n_bones = len(deform_bones)
    W = np.zeros((n_verts, n_bones), dtype=np.float64)

    bone_segs = {
        b.name: (np.array(b.head_local, dtype=np.float64), np.array(b.tail_local, dtype=np.float64))
        for b in armature.data.bones
        if b.use_deform
    }

    # 1. Rigid head region (face + upper hair + cat ears + ahoge)
    head_rigid = (z >= 0.665) | ((y < -0.05) & (z >= 0.635))
    W[head_rigid, bone_idx["J_Bip_C_Head"]] = 1.0

    # 2. Neck column & back hair/hood crease transition band
    neck_r = np.hypot(x, y + 0.01)
    neck_band = (~head_rigid) & (
        ((neck_r < 0.068) & (z >= 0.575) & (z < 0.635))
        | ((y > 0.04) & (z >= 0.610) & (z < 0.665))
        | ((z >= 0.610) & (z < 0.665))
    )
    if np.any(neck_band):
        zb = z[neck_band]
        # Smooth blend UpperChest -> Neck -> Head across [0.575, 0.665]
        t_head = _smoothstep((zb - 0.620) / 0.045)
        t_neck = _smoothstep((zb - 0.575) / 0.045) * (1.0 - t_head)
        t_upper = np.maximum(0.0, 1.0 - t_head - t_neck)
        # Strictly forbid Head weight below z = 0.605
        t_head = np.where(zb < 0.605, 0.0, t_head)
        total = np.maximum(t_head + t_neck + t_upper, 1e-8)
        W[neck_band, bone_idx["J_Bip_C_Head"]] = t_head / total
        W[neck_band, bone_idx["J_Bip_C_Neck"]] = t_neck / total
        W[neck_band, bone_idx["J_Bip_C_UpperChest"]] = t_upper / total

    # 3. Torso + arms (z in [0.24, 0.61] and not assigned above)
    # Anatomical hoodie-hem vs angled-sleeve separator:
    # Wide boxy chibi hoodie spans |x| <= 0.205 at hem (z=0.24) tapering to armpit |x| <= 0.165 at z=0.46.
    arm_sep_x = np.clip(0.205 - 0.18 * (z - 0.24), 0.145, 0.205)
    torso_core_lock = (z >= 0.235) & (z < 0.465) & (np.abs(x) < arm_sep_x)
    arm_bone_indices = [
        bone_idx[f"J_Bip_{side}_{part}"]
        for side in ("L", "R")
        for part in ("Shoulder", "UpperArm", "LowerArm", "Hand")
    ] + [
        bone_idx[bname]
        for bname in ("J_Bip_R_Thumb", "J_Bip_R_Index", "J_Bip_R_Fingers")
        if bname in bone_idx
    ]

    torso_arm = (~head_rigid) & (~neck_band) & (z >= 0.240)
    if np.any(torso_arm):
        pts = coords[torso_arm]
        tx, tz = pts[:, 0], pts[:, 2]
        abs_x = np.abs(tx)
        sep_local = np.clip(0.205 - 0.18 * (tz - 0.24), 0.145, 0.205)
        w_sub = np.zeros((pts.shape[0], n_bones), dtype=np.float64)

        spine_names = ("J_Bip_C_Hips", "J_Bip_C_Spine", "J_Bip_C_Chest", "J_Bip_C_UpperChest")
        for sname in spine_names:
            a, b = bone_segs[sname]
            d2 = _point_to_segment_dist2(pts, a, b)
            # Attenuate spine influence only past the sleeve separator
            arm_atten = 1.0 - _smoothstep((abs_x - (sep_local + 0.015)) / 0.055)
            w_sub[:, bone_idx[sname]] = np.exp(-d2 / (2.0 * 0.060 * 0.060)) * (0.08 + 0.92 * arm_atten)

        for side, sign in (("L", 1.0), ("R", -1.0)):
            side_mask = (tx * sign) > 0.0
            if not np.any(side_mask):
                continue
            spts = pts[side_mask]
            sax = np.abs(spts[:, 0])
            saz = spts[:, 2]
            ssep = sep_local[side_mask]
            # Strictly gate arm weights outside the hoodie torso boundary
            arm_gate = _smoothstep((sax - ssep) / 0.032)
            # Keep shoulder transition smoothly active in upper chest z >= 0.465
            upper_shoulder_gate = _smoothstep((saz - 0.455) / 0.045) * _smoothstep((sax - 0.105) / 0.045)
            eff_gate = np.maximum(arm_gate, upper_shoulder_gate)
            for part, sigma in (
                ("Shoulder", 0.045),
                ("UpperArm", 0.046),
                ("LowerArm", 0.044),
                ("Hand", 0.042),
            ):
                bname = f"J_Bip_{side}_{part}"
                a, b = bone_segs[bname]
                d2 = _point_to_segment_dist2(spts, a, b)
                val = np.exp(-d2 / (2.0 * sigma * sigma)) * eff_gate
                if part == "Shoulder":
                    val *= 0.65
                w_sub[side_mask, bone_idx[bname]] = val

            # Far forearm/hand vertices belong strictly to LowerArm/Hand
            far_hand = (sax >= 0.235) & (saz < 0.365)
            if np.any(far_hand):
                fh_indices = np.where(side_mask)[0][far_hand]
                fh_pts = pts[fh_indices]
                w_sub[fh_indices, :] = 0.0
                for part, sigma in (("LowerArm", 0.045), ("Hand", 0.045)):
                    bname = f"J_Bip_{side}_{part}"
                    a, b = bone_segs[bname]
                    d2 = _point_to_segment_dist2(fh_pts, a, b)
                    w_sub[fh_indices, bone_idx[bname]] = np.exp(-d2 / (2.0 * sigma * sigma))

        # Enforce zero arm weights inside locked hoodie torso core
        core_local = (tz < 0.465) & (abs_x < sep_local)
        if np.any(core_local):
            for bi in arm_bone_indices:
                w_sub[core_local, bi] = 0.0

        row_sum = np.sum(w_sub, axis=1, keepdims=True)
        fallback = row_sum[:, 0] < 1e-12
        if np.any(fallback):
            w_sub[fallback, bone_idx["J_Bip_C_Spine"]] = 1.0
            row_sum = np.sum(w_sub, axis=1, keepdims=True)
        W[torso_arm] = w_sub / row_sum

    # 4. Legs (z < 0.240), strictly isolated by sign(x)
    legs_mask = (~head_rigid) & (~neck_band) & (~torso_arm)
    if np.any(legs_mask):
        pts = coords[legs_mask]
        lx, lz = pts[:, 0], pts[:, 2]
        w_sub = np.zeros((pts.shape[0], n_bones), dtype=np.float64)
        for side, sign in (("L", 1.0), ("R", -1.0)):
            smask = (lx >= 0.0) if sign > 0 else (lx < 0.0)
            if not np.any(smask):
                continue
            spts = pts[smask]
            for part, sigma in (
                ("UpperLeg", 0.055),
                ("LowerLeg", 0.052),
                ("Foot", 0.050),
                ("ToeBase", 0.045),
            ):
                bname = f"J_Bip_{side}_{part}"
                a, b = bone_segs[bname]
                d2 = _point_to_segment_dist2(spts, a, b)
                w_sub[smask, bone_idx[bname]] = np.exp(-d2 / (2.0 * sigma * sigma))
            # Mild hip blend only near upper thigh z in [0.215, 0.240]
            hip_t = _smoothstep((spts[:, 2] - 0.215) / 0.025) * 0.35
            w_sub[smask, bone_idx["J_Bip_C_Hips"]] = hip_t
        row_sum = np.maximum(np.sum(w_sub, axis=1, keepdims=True), 1e-12)
        W[legs_mask] = w_sub / row_sum

    # 5. Graph Laplacian diffusion with hard locks (head rigid, no head leak < 0.59, no cross-leg < 0.21)
    n_edges = len(mesh.edges)
    edge_verts = np.empty(n_edges * 2, dtype=np.int32)
    mesh.edges.foreach_get("vertices", edge_verts)
    edge_verts = edge_verts.reshape((n_edges, 2))
    u = edge_verts[:, 0]
    v = edge_verts[:, 1]

    # Disallow diffusion across left/right leg split below z = 0.22
    cross_leg = ((x[u] * x[v]) < 0.0) & ((z[u] < 0.22) | (z[v] < 0.22))
    # Disallow diffusion from head into body across z = 0.595
    cross_head_floor = ((z[u] < 0.595) & (z[v] >= 0.605)) | ((z[v] < 0.595) & (z[u] >= 0.605))
    # Disallow diffusion from sleeve into locked hoodie torso hem
    cross_torso_arm = (torso_core_lock[u] != torso_core_lock[v]) & ((z[u] < 0.45) | (z[v] < 0.45))
    valid_edge = ~(cross_leg | cross_head_floor | cross_torso_arm)
    u = u[valid_edge]
    v = v[valid_edge]

    deg = np.zeros(n_verts, dtype=np.float64)
    np.add.at(deg, u, 1.0)
    np.add.at(deg, v, 1.0)
    deg = np.maximum(deg, 1.0)

    alpha = 0.35
    left_leg_bones = [bone_idx[f"J_Bip_L_{p}"] for p in ("UpperLeg", "LowerLeg", "Foot", "ToeBase")]
    right_leg_bones = [bone_idx[f"J_Bip_R_{p}"] for p in ("UpperLeg", "LowerLeg", "Foot", "ToeBase")]
    head_i = bone_idx["J_Bip_C_Head"]
    l_mask = (z < 0.215) & (x >= 0.0)
    r_mask = (z < 0.215) & (x < 0.0)

    for _ in range(smooth_iters):
        neigh = np.zeros_like(W)
        np.add.at(neigh, u, W[v])
        np.add.at(neigh, v, W[u])
        neigh /= deg[:, None]
        W_next = (1.0 - alpha) * W + alpha * neigh
        # Re-enforce locks
        W_next[head_rigid, :] = 0.0
        W_next[head_rigid, head_i] = 1.0
        W_next[z < 0.595, head_i] = 0.0
        for bi in arm_bone_indices:
            W_next[torso_core_lock, bi] = 0.0
        for bi in right_leg_bones:
            W_next[l_mask, bi] = 0.0
        for bi in left_leg_bones:
            W_next[r_mask, bi] = 0.0
        W = W_next

    # 5.5 Right-hand finger weight partition (before Step 6 Top-4 truncation so max_inf <= 4 holds)
    if all(b in bone_idx for b in ("J_Bip_R_Hand", "J_Bip_R_Thumb", "J_Bip_R_Index", "J_Bip_R_Fingers")):
        r_hand_i = bone_idx["J_Bip_R_Hand"]
        r_thumb_i = bone_idx["J_Bip_R_Thumb"]
        r_index_i = bone_idx["J_Bip_R_Index"]
        r_fingers_i = bone_idx["J_Bip_R_Fingers"]
        r_hand_a, r_hand_b = bone_segs["J_Bip_R_Hand"]
        e_along = r_hand_b - r_hand_a
        e_along = e_along / np.linalg.norm(e_along)
        e_front = np.array([0.0, -1.0, 0.0], dtype=np.float64)

        r_distal = (x < -0.225) & (z < 0.345) & (W[:, r_hand_i] > 1e-6)
        if np.any(r_distal):
            dpts = coords[r_distal] - r_hand_a
            ru = dpts @ e_along
            rv = dpts @ e_front
            w_index = (
                _smoothstep((ru - 0.062) / 0.012)
                * _smoothstep((rv - 0.0095) / 0.004)
                * (1.0 - _smoothstep((rv - 0.030) / 0.006))
            )
            w_fingers = _smoothstep((ru - 0.058) / 0.014) * _smoothstep((0.0130 - rv) / 0.004)
            w_thumb = (
                _smoothstep((rv - 0.022) / 0.008)
                * _smoothstep((ru - 0.025) / 0.012)
                * (1.0 - _smoothstep((ru - 0.068) / 0.008))
            )
            tot = w_index + w_fingers + w_thumb
            scale = np.where(tot > 1.0, 1.0 / np.maximum(tot, 1e-8), 1.0)
            w_index *= scale
            w_fingers *= scale
            w_thumb *= scale
            tot = w_index + w_fingers + w_thumb

            base_hand = W[r_distal, r_hand_i].copy()
            W[r_distal, r_hand_i] = base_hand * np.maximum(0.0, 1.0 - tot)
            W[r_distal, r_index_i] = base_hand * w_index
            W[r_distal, r_fingers_i] = base_hand * w_fingers
            W[r_distal, r_thumb_i] = base_hand * w_thumb

    # 5.6 Cat-ear weight partition strictly outside headband ellipsoid (zero headband distortion)
    if all(b in bone_idx for b in ("J_Bip_C_Head", "J_Opt_L_CatEar", "J_Opt_R_CatEar")):
        head_i = bone_idx["J_Bip_C_Head"]
        l_ear_i = bone_idx["J_Opt_L_CatEar"]
        r_ear_i = bone_idx["J_Opt_R_CatEar"]
        ellip = np.sqrt(
            ((x - 0.0) / 0.198) ** 2
            + ((y - 0.005) / 0.195) ** 2
            + ((z - 0.815) / 0.205) ** 2
        )
        t_ellip = _smoothstep((ellip - 1.00) / 0.10)
        t_side = _smoothstep((np.abs(x) - 0.100) / 0.020)
        t_z = _smoothstep((z - 0.915) / 0.025)
        t_y = 1.0 - _smoothstep((np.abs(y - 0.010) - 0.048) / 0.020)
        w_ear = t_ellip * t_side * t_z * t_y

        for ear_bi, side_mask in ((l_ear_i, x > 0.0), (r_ear_i, x < 0.0)):
            em = side_mask & (W[:, head_i] > 1e-6) & (w_ear > 1e-4)
            if np.any(em):
                base_h = W[em, head_i].copy()
                we = w_ear[em]
                W[em, head_i] = base_h * (1.0 - we)
                W[em, ear_bi] = base_h * we

    # 6. Top-4 truncation & normalization
    if max_influences < n_bones:
        part_idx = np.argpartition(W, -max_influences, axis=1)[:, :-max_influences]
        rows = np.arange(n_verts)[:, None]
        W[rows, part_idx] = 0.0

    # Zero tiny noise weights
    W[W < 1e-4] = 0.0
    row_sum = np.sum(W, axis=1, keepdims=True)
    zero_rows = row_sum[:, 0] < 1e-8
    if np.any(zero_rows):
        W[zero_rows, bone_idx["J_Bip_C_Spine"]] = 1.0
        row_sum = np.sum(W, axis=1, keepdims=True)
    W /= row_sum

    # Write vertex groups cleanly
    mesh_obj.vertex_groups.clear()
    vgroups = [mesh_obj.vertex_groups.new(name=bname) for bname in deform_bones]
    for bi, vg in enumerate(vgroups):
        col = W[:, bi]
        nz = np.where(col > 0.0)[0]
        for vi in nz:
            vg.add([int(vi)], float(col[vi]), "REPLACE")

    # Parent and add Armature modifier
    mesh_obj.parent = armature
    for mod in list(mesh_obj.modifiers):
        if mod.type == "ARMATURE":
            mesh_obj.modifiers.remove(mod)
    mod = mesh_obj.modifiers.new(name="Armature", type="ARMATURE")
    mod.object = armature

    influences = np.sum(W > 0.0, axis=1)
    stats = {
        "verts": n_verts,
        "unweighted": int(np.sum(influences == 0)),
        "max_influences": int(np.max(influences)),
        "head_below_059": int(np.sum((z < 0.59) & (W[:, head_i] > 1e-6))),
    }
    print(f"SKIN_WEIGHTS {mesh_obj.name}: {stats}")
    return stats


# ---------------------------------------------------------------------------
# 9 chibi-adapted procedural actions matching ActionTag.rawValue
# ---------------------------------------------------------------------------


def make_glb_actions(armature: bpy.types.Object, fps: int = 30) -> dict[str, int]:
    """Create the 9 required actions tuned for the 1.17m chibi GLB proportions."""
    ac._remove_generated_actions(armature, GLB_ACTION_NAMES)
    armature.animation_data_create()

    root = "Root"
    spine = "J_Bip_C_Spine"
    chest = "J_Bip_C_Chest"
    upper_chest = "J_Bip_C_UpperChest"
    neck = "J_Bip_C_Neck"
    head = "J_Bip_C_Head"

    l_sh, l_ua, l_la, l_ha = (
        "J_Bip_L_Shoulder",
        "J_Bip_L_UpperArm",
        "J_Bip_L_LowerArm",
        "J_Bip_L_Hand",
    )
    r_sh, r_ua, r_la, r_ha = (
        "J_Bip_R_Shoulder",
        "J_Bip_R_UpperArm",
        "J_Bip_R_LowerArm",
        "J_Bip_R_Hand",
    )
    r_thumb, r_index, r_fingers = (
        "J_Bip_R_Thumb",
        "J_Bip_R_Index",
        "J_Bip_R_Fingers",
    )

    def reset_pose() -> None:
        for pb in armature.pose.bones:
            pb.rotation_mode = "QUATERNION"
            pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
            pb.location = (0.0, 0.0, 0.0)
            pb.scale = (1.0, 1.0, 1.0)

    def key(
        bone_name: str,
        frame: int,
        world_euler: tuple[float, float, float],
        local_y_roll: float = 0.0,
    ) -> None:
        pb = armature.pose.bones[bone_name]
        pb.rotation_mode = "QUATERNION"
        q = ac._local_basis_for_world_euler(armature, bone_name, world_euler)
        if abs(local_y_roll) > 1e-9:
            q = q @ Quaternion((0.0, 1.0, 0.0), local_y_roll)
        pb.rotation_quaternion = q
        pb.keyframe_insert(data_path="rotation_quaternion", frame=frame)

    def build_action(tag: str, frames: int, writer) -> None:
        reset_pose()
        action = bpy.data.actions.new(name=tag)
        action.use_fake_user = True
        armature.animation_data.action = action
        writer()
        action.frame_range = (1, frames)

    durations: dict[str, int] = {}

    # 1. nod (1.0 s = 30 frames)
    def write_nod() -> None:
        for f, h_x, n_x in (
            (1, 0.0, 0.0),
            (7, 0.26, 0.07),
            (13, -0.04, -0.01),
            (20, 0.24, 0.06),
            (30, 0.0, 0.0),
        ):
            key(head, f, (h_x, 0.0, 0.0))
            key(neck, f, (n_x, 0.0, 0.0))

    build_action("nod", 30, write_nod)
    durations["nod"] = 30

    # 2. wave (1.4 s = 42 frames) — bent elbow raised upright forearm with palm facing camera (-Y)
    def write_wave() -> None:
        for f, sh, ua, la, ha, hd in (
            (1, (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0)),
            (10, (0, 0.14, 0.08), (-0.34, 0.78, 0.12), (-0.20, 1.38, -0.62), (-0.08, 0.12, -0.68), (0, -0.07, 0.04)),
            (17, (0, 0.15, 0.08), (-0.34, 0.82, 0.12), (-0.20, 1.02, -0.56), (-0.08, -0.14, -0.68), (0, -0.08, 0.05)),
            (24, (0, 0.15, 0.08), (-0.34, 0.78, 0.12), (-0.20, 1.48, -0.64), (-0.08, 0.18, -0.68), (0, -0.07, 0.04)),
            (31, (0, 0.14, 0.08), (-0.34, 0.80, 0.12), (-0.20, 1.06, -0.56), (-0.08, -0.12, -0.68), (0, -0.07, 0.04)),
            (42, (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0)),
        ):
            key(r_sh, f, sh)
            key(r_ua, f, ua)
            key(r_la, f, la)
            key(r_ha, f, ha)
            key(head, f, hd)

    build_action("wave", 42, write_wave)
    durations["wave"] = 42

    # 3. spin (1.6 s = 48 frames) — full 360 around vertical Z axis
    def write_spin() -> None:
        steps = [
            (1, 0.0, 0.0, 0.0),
            (6, -0.20, 0.08, 0.18),
            (16, math.pi * 0.5, -0.06, 0.24),
            (25, math.pi, -0.05, 0.24),
            (34, math.pi * 1.5, -0.04, 0.22),
            (43, math.pi * 2.0 + 0.08, 0.04, 0.10),
            (48, math.pi * 2.0, 0.0, 0.0),
        ]
        for f, rz, cz, arm_y in steps:
            key(root, f, (0.0, 0.0, rz))
            key(chest, f, (0.0, 0.0, cz))
            key(l_ua, f, (0.0, -arm_y, 0.0))
            key(r_ua, f, (0.0, arm_y, 0.0))

    build_action("spin", 48, write_spin)
    durations["spin"] = 48

    # 4. heart (1.4 s = 42 frames) — symmetric cupped hands in front of hoodie with safe gap
    def write_heart() -> None:
        for f, k in ((1, 0.0), (12, 1.0), (30, 1.0), (42, 0.0)):
            key(l_sh, f, (0.0, 0.0, -0.14 * k))
            key(r_sh, f, (0.0, 0.0, 0.14 * k))
            key(l_ua, f, (-0.72 * k, 0.10 * k, -0.42 * k))
            key(r_ua, f, (-0.72 * k, -0.10 * k, 0.42 * k))
            key(l_la, f, (-0.42 * k, 0.0, -0.32 * k))
            key(r_la, f, (-0.42 * k, 0.0, 0.32 * k))
            key(l_ha, f, (-0.15 * k, 0.12 * k, -0.10 * k))
            key(r_ha, f, (-0.15 * k, -0.12 * k, 0.10 * k))
            key(head, f, (0.06 * k, 0.04 * k, 0.0))

    build_action("heart", 42, write_heart)
    durations["heart"] = 42

    # 5. shyCover (1.4 s = 42 frames) — right hand raised in front of mouth with palm inward and safe clearance
    def write_shy() -> None:
        for f, k in ((1, 0.0), (13, 1.0), (29, 1.0), (42, 0.0)):
            key(r_sh, f, (-0.15 * k, 0.28 * k, 0.40 * k))
            key(r_ua, f, (-1.15 * k, 0.35 * k, 0.15 * k))
            key(r_la, f, (-0.82 * k, 0.15 * k, 0.72 * k), local_y_roll=0.55 * k)
            key(r_ha, f, (-0.10 * k, 0.12 * k, 0.10 * k), local_y_roll=0.90 * k)
            key(neck, f, (0.04 * k, 0.0, 0.0))
            key(head, f, (0.08 * k, -0.05 * k, 0.03 * k))

    build_action("shyCover", 42, write_shy)
    durations["shyCover"] = 42

    # 6. leanBack (1.33 s = 40 frames)
    def write_lean_back() -> None:
        for f, s_x, c_x, h_x, arm_x in (
            (1, 0.0, 0.0, 0.0, 0.0),
            (6, 0.04, 0.03, -0.03, 0.06),
            (18, -0.15, -0.10, 0.16, -0.18),
            (28, -0.14, -0.09, 0.15, -0.16),
            (40, 0.0, 0.0, 0.0, 0.0),
        ):
            key(spine, f, (s_x, 0.0, 0.0))
            key(chest, f, (c_x, 0.0, 0.0))
            key(upper_chest, f, (c_x * 0.4, 0.0, 0.0))
            key(neck, f, (h_x * 0.35, 0.0, 0.0))
            key(head, f, (h_x, 0.0, 0.0))
            key(l_ua, f, (arm_x, -0.08 * abs(arm_x), 0.0))
            key(r_ua, f, (arm_x, 0.08 * abs(arm_x), 0.0))

    build_action("leanBack", 40, write_lean_back)
    durations["leanBack"] = 40

    # 7. lookAround (1.47 s = 44 frames)
    def write_look_around() -> None:
        for f, cz, nz, hz in (
            (1, 0.0, 0.0, 0.0),
            (10, 0.03, 0.10, 0.24),
            (16, 0.03, 0.10, 0.24),
            (28, -0.03, -0.10, -0.24),
            (34, -0.03, -0.10, -0.24),
            (44, 0.0, 0.0, 0.0),
        ):
            key(chest, f, (0.0, 0.0, cz))
            key(neck, f, (0.0, 0.0, nz))
            key(head, f, (0.0, 0.0, hz))

    build_action("lookAround", 44, write_look_around)
    durations["lookAround"] = 44

    # 8. notice (0.80 s = 24 frames)
    def write_notice() -> None:
        for f, n_e, h_e in (
            (1, (0.0, 0.0, 0.0), (0.0, 0.0, 0.0)),
            (7, (-0.02, 0.0, 0.09), (-0.06, 0.03, 0.19)),
            (14, (-0.02, 0.0, 0.08), (-0.05, 0.03, 0.17)),
            (24, (0.0, 0.0, 0.0), (0.0, 0.0, 0.0)),
        ):
            key(neck, f, n_e)
            key(head, f, h_e)

    build_action("notice", 24, write_notice)
    durations["notice"] = 24

    # 9. thinking (2.0 s = 60 frames) — right index finger lightly touching lower-right chin + head tilt
    def write_thinking() -> None:
        frames_spec = (
            (1, 0.0, 0.0),
            (12, 1.0, 0.0),
            (30, 1.0, 1.0),
            (45, 1.0, 0.0),
            (60, 0.0, 0.0),
        )
        for f, k, b in frames_spec:
            key(r_sh, f, (0.0, 0.26 * k, 0.22 * k))
            key(r_ua, f, (-0.95 * k, 0.48 * k, 0.40 * k))
            key(r_la, f, (-1.25 * k, 0.32 * k, 0.40 * k))
            key(r_ha, f, ((-0.15 + 0.015 * b) * k, 0.15 * k, 0.10 * k))
            key(r_fingers, f, (0.0, -1.75 * k, 0.0))
            key(r_thumb, f, (-0.25 * k, -0.65 * k, 0.15 * k))
            key(r_index, f, (0.0, 0.12 * k, 0.0))
            key(neck, f, (-0.02 * k, (-0.04 - 0.005 * b) * k, 0.02 * k))
            key(head, f, ((-0.05 - 0.012 * b) * k, (-0.14 - 0.015 * b) * k, 0.04 * k))

    build_action("thinking", 60, write_thinking)
    durations["thinking"] = 60

    reset_pose()
    armature.animation_data.action = None
    bpy.context.scene.render.fps = fps
    print(f"GLB_ACTIONS created={len(durations)} {durations}")
    return durations


# ---------------------------------------------------------------------------
# Cycles CPU studio lighting & pure-NumPy PNG helpers
# ---------------------------------------------------------------------------


def setup_cycles_studio(
    scene: bpy.types.Scene,
    samples: int = 20,
    exposure: float = -0.35,
) -> None:
    """Configure sandbox-safe Cycles CPU rendering with balanced pastel studio lighting."""
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = samples
    scene.cycles.use_denoising = False
    scene.cycles.max_bounces = 4
    scene.cycles.diffuse_bounces = 2
    scene.cycles.glossy_bounces = 2
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGB"

    scene.view_settings.view_transform = "Standard"
    scene.view_settings.look = "None"
    scene.view_settings.exposure = exposure

    world = bpy.data.worlds.get("StudioWorld") or bpy.data.worlds.new("StudioWorld")
    scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes.get("Background")
    if bg:
        bg.inputs[0].default_value = (0.86, 0.87, 0.91, 1.0)
        bg.inputs[1].default_value = 0.45

    for obj in list(scene.objects):
        if obj.type == "LIGHT":
            bpy.data.objects.remove(obj, do_unlink=True)

    def add_area(name: str, loc, target, energy: float, size: float, color=(1.0, 1.0, 1.0)):
        ldata = bpy.data.lights.new(name, type="AREA")
        ldata.energy = energy
        ldata.size = size
        ldata.color = color
        lobj = bpy.data.objects.new(name, ldata)
        scene.collection.objects.link(lobj)
        lobj.location = Vector(loc)
        direction = (Vector(target) - lobj.location).normalized()
        lobj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()

    add_area("KeyLight", (1.6, -2.4, 2.2), (0.0, 0.0, 0.62), energy=75.0, size=1.8, color=(1.0, 0.99, 0.97))
    add_area("FillLight", (-1.8, -1.9, 1.4), (0.0, 0.0, 0.60), energy=35.0, size=2.2, color=(0.95, 0.97, 1.0))
    add_area("RimLight", (0.2, 2.4, 2.0), (0.0, 0.0, 0.68), energy=50.0, size=1.8, color=(0.98, 0.99, 1.0))


def write_rgb_png(path: Path, rgb_u8: np.ndarray) -> None:
    """Write an (H, W, 3) uint8 RGB image to PNG using stdlib zlib (no Pillow)."""
    h, w, c = rgb_u8.shape
    if c != 3:
        raise ValueError(f"Expected 3 channels, got {c}")
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        raw.extend(rgb_u8[y].tobytes())

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 6))
        + chunk(b"IEND", b"")
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(png)


def read_image_rgb_u8(path: Path) -> np.ndarray:
    """Load any PNG/JPG via Blender Image API into top-to-bottom (H, W, 3) uint8 RGB."""
    img = bpy.data.images.load(str(path.resolve()), check_existing=False)
    try:
        w, h = int(img.size[0]), int(img.size[1])
        buf = np.empty(w * h * 4, dtype=np.float32)
        img.pixels.foreach_get(buf)
        arr = buf.reshape((h, w, 4))[::-1, :, :3]
        return np.clip(np.round(arr * 255.0), 0, 255).astype(np.uint8)
    finally:
        bpy.data.images.remove(img)


def resize_rgb_u8(arr: np.ndarray, out_h: int, out_w: int) -> np.ndarray:
    """Nearest/bilinear-fast NumPy resize for contact sheets."""
    in_h, in_w = arr.shape[:2]
    if in_h == out_h and in_w == out_w:
        return arr
    ys = np.linspace(0, in_h - 1, out_h)
    xs = np.linspace(0, in_w - 1, out_w)
    y0 = np.floor(ys).astype(np.int32)
    x0 = np.floor(xs).astype(np.int32)
    y1 = np.minimum(y0 + 1, in_h - 1)
    x1 = np.minimum(x0 + 1, in_w - 1)
    wy = (ys - y0)[:, None, None]
    wx = (xs - x0)[None, :, None]
    top = arr[y0][:, x0] * (1.0 - wx) + arr[y0][:, x1] * wx
    bot = arr[y1][:, x0] * (1.0 - wx) + arr[y1][:, x1] * wx
    out = top * (1.0 - wy) + bot * wy
    return np.clip(np.round(out), 0, 255).astype(np.uint8)


def compose_grid(images: list[np.ndarray], cols: int, pad: int = 8, bg: int = 242) -> np.ndarray:
    """Compose same-sized RGB images into a grid."""
    if not images:
        raise ValueError("compose_grid received empty list")
    h, w = images[0].shape[:2]
    rows = math.ceil(len(images) / cols)
    canvas = np.full((rows * h + (rows + 1) * pad, cols * w + (cols + 1) * pad, 3), bg, dtype=np.uint8)
    for idx, im in enumerate(images):
        r = idx // cols
        c = idx % cols
        y0 = pad + r * (h + pad)
        x0 = pad + c * (w + pad)
        if im.shape[:2] != (h, w):
            im = resize_rgb_u8(im, h, w)
        canvas[y0 : y0 + h, x0 : x0 + w] = im
    return canvas


# ---------------------------------------------------------------------------
# Self-test CLI
# ---------------------------------------------------------------------------


def _run_self_test(glb_cli: str | None) -> None:
    glb_path = resolve_glb_path(glb_cli)
    arkit = load_arkit_names()
    presets = load_expression_presets()
    obj, textures = import_and_weld_glb(glb_path)
    verts, tris, boundary, non_manifold = _mesh_manifold_stats(obj.data)
    assert verts == 24908, f"Expected 24908 welded verts, got {verts}"
    assert tris == 49888, f"Expected 49888 welded tris, got {tris}"
    assert boundary == 0 and non_manifold == 0
    assert len(arkit) == 52 and len(presets) == 8

    armature = build_glb_armature()
    assert len(armature.data.bones) == len(BONE_SPECS)
    stats = assign_glb_skin_weights(obj, armature)
    assert stats["unweighted"] == 0
    assert stats["max_influences"] <= 4
    assert stats["head_below_059"] == 0

    durations = make_glb_actions(armature, fps=30)
    assert set(durations.keys()) == set(GLB_ACTION_NAMES)
    print(
        f"SELF_TEST_OK verts={verts} tris={tris} bones={len(armature.data.bones)} "
        f"textures={len(textures)} actions={len(durations)} arkit={len(arkit)} presets={len(presets)}"
    )


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="GLB A/B common module self-test")
    parser.add_argument("--self-test", action="store_true", help="Run smoke self-test")
    parser.add_argument("--glb", type=str, default=None, help="Optional GLB path override")
    args = parser.parse_args(argv)
    if args.self_test:
        _run_self_test(args.glb)


if __name__ == "__main__":
    main()
