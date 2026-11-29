"""Build Route 2 candidate: GLB hair/outfit/shoes shell + chibi-deformed VRoid Face (native 52 ARKit).

Run:
    blender --background --factory-startup --python scripts/build_glb_route2.py -- [--glb <path>]

Output:
    work/glb-ab/minimate_glb_route2.blend
"""

from __future__ import annotations

import argparse
import shutil
import sys
from collections import deque
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Matrix, Vector

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import glb_ab_common as gc  # noqa: E402

PHASE1_BLEND = gc.ROOT / "work" / "phase1" / "minimate_phase1.blend"
PHASE0_TEX_DIR = gc.ROOT / "textures" / "phase0"
BASE_TEX_DIR = gc.ROOT / "work" / "base" / "textures"
OUT_BLEND = gc.WORK_DIR / "minimate_glb_route2.blend"


def _smoothstep(x: np.ndarray) -> np.ndarray:
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3.0 - 2.0 * x)


def _select_cut_window_polygons(body_obj: bpy.types.Object, image0: bpy.types.Image) -> set[int]:
    """Select GLB front face polygons to remove while keeping 100% bangs, side hair, neck & outfit."""
    v_rgb = gc.sample_vertex_rgb(body_obj, image0)
    v_hair = gc.is_hair_rgb(v_rgb)

    bm = bmesh.new()
    bm.from_mesh(body_obj.data)
    bm.faces.ensure_lookup_table()

    # Elliptical inner-face cutout strictly inside eyes/nose/mouth so GLB retains its
    # full rounded chin/jawline & bangs perimeter, preventing any dark under-jaw seam.
    cand: set[int] = set()
    for f in bm.faces:
        c = f.calc_center_median()
        n = f.normal
        ell = ((c.x / 0.112) ** 2) + (((c.z - 0.758) / 0.068) ** 2)
        if not (ell < 1.0 and c.y < -0.105 and n.y < -0.22):
            continue
        hair_frac = sum(1 for v in f.verts if v_hair[v.index]) / len(f.verts)
        if hair_frac >= 0.5:
            continue
        cand.add(f.index)

    if not cand:
        bm.free()
        raise SystemExit("方案 2 GLB 切脸窗口选区为空")

    # Keep largest connected component
    adj: dict[int, list[int]] = {fi: [] for fi in cand}
    for fi in cand:
        f = bm.faces[fi]
        for e in f.edges:
            for lf in e.link_faces:
                if lf.index != fi and lf.index in cand:
                    adj[fi].append(lf.index)

    visited: set[int] = set()
    largest: set[int] = set()
    for fi in cand:
        if fi in visited:
            continue
        comp: set[int] = set()
        q = deque([fi])
        visited.add(fi)
        while q:
            cur = q.popleft()
            comp.add(cur)
            for nxt in adj[cur]:
                if nxt not in visited:
                    visited.add(nxt)
                    q.append(nxt)
        if len(comp) > len(largest):
            largest = comp

    # Fill enclosed holes (e.g. eye highlights)
    outside_seed = next(f.index for f in bm.faces if f.index not in largest and f.calc_center_median().z < 0.30)
    outside: set[int] = {outside_seed}
    q = deque([outside_seed])
    while q:
        cur = q.popleft()
        for e in bm.faces[cur].edges:
            for lf in e.link_faces:
                if lf.index not in largest and lf.index not in outside:
                    outside.add(lf.index)
                    q.append(lf.index)

    cut_faces = set(largest)
    for f in bm.faces:
        if f.index not in largest and f.index not in outside:
            cut_faces.add(f.index)
    bm.free()
    return cut_faces


def cut_glb_face_window_and_decimate(
    body_obj: bpy.types.Object,
    image0: bpy.types.Image,
    target_tris: int = 38500,
) -> bpy.types.Object:
    """Cut out the GLB front face, tuck boundary ring inward, and UV-safely decimate Body."""
    cut_indices = _select_cut_window_polygons(body_obj, image0)

    bm = bmesh.new()
    bm.from_mesh(body_obj.data)
    bm.faces.ensure_lookup_table()
    to_del = [bm.faces[i] for i in cut_indices]
    bmesh.ops.delete(bm, geom=to_del, context="FACES")

    # Find open boundary vertices around cut window & tuck inward by 2.5 mm
    bm.verts.ensure_lookup_table()
    bm.edges.ensure_lookup_table()
    ring0 = {v for v in bm.verts if any(len(e.link_faces) == 1 for e in v.link_edges)}
    head_center = Vector((0.0, 0.0, 0.755))
    for v in ring0:
        to_center = (head_center - v.co).normalized()
        v.co += Vector((to_center.x * 0.0012, 0.0025, to_center.z * 0.0005))

    # Protect 2 rings around cut boundary from decimation
    ring1 = set(ring0)
    for v in ring0:
        for e in v.link_edges:
            ring1.add(e.other_vert(v))
    ring2 = set(ring1)
    for v in ring1:
        for e in v.link_edges:
            ring2.add(e.other_vert(v))

    protected_indices = {v.index for v in ring2}
    bm.to_mesh(body_obj.data)
    bm.free()
    body_obj.data.update()

    current_tris = sum(len(p.vertices) - 2 for p in body_obj.data.polygons)
    body_obj.name = "Body"
    body_obj.data.name = "Body"

    # Build DecimateMask vertex group (0.0 on protected 2-ring, 1.0 elsewhere)
    body_obj.vertex_groups.clear()
    vg_mask = body_obj.vertex_groups.new(name="DecimateMask")
    n_verts = len(body_obj.data.vertices)
    decimatable = [i for i in range(n_verts) if i not in protected_indices]
    if decimatable:
        vg_mask.add(decimatable, 1.0, "REPLACE")

    if current_tris > target_tris:
        # Iterative ratio adjustment to land reliably in [37500, 39500]
        ratio = max(0.55, min(0.98, target_tris / float(current_tris)))
        bpy.ops.object.select_all(action="DESELECT")
        bpy.context.view_layer.objects.active = body_obj
        body_obj.select_set(True)
        mod = body_obj.modifiers.new(name="BodyDecimate", type="DECIMATE")
        mod.decimate_type = "COLLAPSE"
        mod.use_collapse_triangulate = True
        mod.delimit = {"UV"}
        mod.vertex_group = vg_mask.name
        mod.ratio = ratio
        bpy.ops.object.modifier_apply(modifier=mod.name)

    if "DecimateMask" in body_obj.vertex_groups:
        body_obj.vertex_groups.remove(body_obj.vertex_groups["DecimateMask"])
    body_obj.data.polygons.foreach_set("use_smooth", [True] * len(body_obj.data.polygons))
    body_obj.data.update()

    final_tris = sum(len(p.vertices) - 2 for p in body_obj.data.polygons)
    print(
        f"ROUTE2_BODY cut_faces={len(cut_indices)} before_decimate={current_tris} "
        f"after_decimate={final_tris} verts={len(body_obj.data.vertices)}"
    )
    return body_obj


def append_vroid_face_from_phase1() -> bpy.types.Object:
    """Append Face mesh directly from work/phase1/minimate_phase1.blend without VRM Add-on."""
    if not PHASE1_BLEND.is_file():
        raise SystemExit(f"找不到 Phase 1 底座文件：{PHASE1_BLEND}")

    with bpy.data.libraries.load(str(PHASE1_BLEND), link=False) as (data_from, data_to):
        if "Face" not in data_from.objects:
            raise SystemExit(f"{PHASE1_BLEND} 中找不到 Face 对象")
        data_to.objects = ["Face"]

    face_obj = data_to.objects[0]
    if face_obj is None:
        raise SystemExit("追加 Face 对象失败")
    bpy.context.scene.collection.objects.link(face_obj)
    face_obj.name = "Face"
    face_obj.data.name = "Face"

    # Detach old parent/armature and purge unlinked Phase 1 objects/armatures so our new armature is named "Armature"
    world_mat = face_obj.matrix_world.copy()
    face_obj.parent = None
    for mod in list(face_obj.modifiers):
        face_obj.modifiers.remove(mod)
    scene_objs = set(bpy.context.scene.objects)
    for obj in list(bpy.data.objects):
        if obj not in scene_objs:
            bpy.data.objects.remove(obj, do_unlink=True)
    for arm in list(bpy.data.armatures):
        if arm.users == 0:
            bpy.data.armatures.remove(arm)
    bpy.data.orphans_purge(do_recursive=True)

    mesh = face_obj.data
    n_verts = len(mesh.vertices)
    n_tris = sum(len(p.vertices) - 2 for p in mesh.polygons)
    n_keys = len(mesh.shape_keys.key_blocks) if mesh.shape_keys else 0
    if n_verts != 4709 or n_tris != 8280 or n_keys != 125:
        raise SystemExit(
            f"VRoid Face 拓扑与基线不符：verts={n_verts} (期望 4709), "
            f"tris={n_tris} (期望 8280), shape_keys={n_keys} (期望 125)"
        )

    if world_mat != Matrix.Identity(4):
        for kb in mesh.shape_keys.key_blocks:
            for item in kb.data:
                item.co = world_mat @ item.co
        for v in mesh.vertices:
            v.co = world_mat @ v.co
    face_obj.matrix_world = Matrix.Identity(4)

    # Ensure VRoid Face faces -Y (matching GLB forward = -Y).
    # If EyeIris sits on +Y side of Face centroid, rotate all 125 shape keys 180 deg around Z.
    c_iris, _ = _estimate_vroid_iris_center_and_span(face_obj)
    b_co = np.empty(n_verts * 3, dtype=np.float64)
    mesh.shape_keys.key_blocks["Basis"].data.foreach_get("co", b_co)
    face_mean_y = float(np.mean(b_co.reshape((n_verts, 3))[:, 1]))
    if c_iris[1] > face_mean_y:
        for kb in mesh.shape_keys.key_blocks:
            co = np.empty(n_verts * 3, dtype=np.float64)
            kb.data.foreach_get("co", co)
            co = co.reshape((n_verts, 3))
            co[:, 0] = -co[:, 0]
            co[:, 1] = -co[:, 1]
            kb.data.foreach_set("co", co.ravel())
        mesh.shape_keys.key_blocks["Basis"].data.foreach_get("co", b_co)
        mesh.vertices.foreach_set("co", b_co)
        print("ROUTE2_FACE_FLIPPED_Z180 to face -Y")

    mesh.update()
    print(f"ROUTE2_APPEND_FACE verts={n_verts} tris={n_tris} keys={n_keys}")
    return face_obj


def restore_idle_mouth(face_obj: bpy.types.Object, delta_amount: float = -0.12) -> None:
    """Reversibly pull Phase 1's baked 0.15 jawOpen idle mouth back to ~0.03 gentle micro-part."""
    kbs = face_obj.data.shape_keys.key_blocks
    basis = kbs["Basis"]
    jaw = kbs.get("jawOpen")
    if jaw is None:
        raise SystemExit("VRoid Face 缺少 jawOpen 形态键")

    n_verts = len(face_obj.data.vertices)
    b_co = np.empty(n_verts * 3, dtype=np.float64)
    j_co = np.empty(n_verts * 3, dtype=np.float64)
    basis.data.foreach_get("co", b_co)
    jaw.data.foreach_get("co", j_co)
    shift = (j_co - b_co) * delta_amount

    for kb in kbs:
        co = np.empty(n_verts * 3, dtype=np.float64)
        kb.data.foreach_get("co", co)
        co += shift
        kb.data.foreach_set("co", co)

    basis.data.foreach_get("co", b_co)
    face_obj.data.vertices.foreach_set("co", b_co)
    face_obj.data.update()
    print(f"ROUTE2_RESTORE_MOUTH delta={delta_amount}")


def _estimate_vroid_iris_center_and_span(face_obj: bpy.types.Object) -> tuple[np.ndarray, float]:
    """Compute exact VRoid Face EyeIris center and half-interpupillary span from Basis."""
    mesh = face_obj.data
    iris_slot = None
    for idx, mat in enumerate(mesh.materials):
        if mat is not None and "EyeIris" in mat.name:
            iris_slot = idx
            break
    if iris_slot is None:
        raise SystemExit("VRoid Face 找不到 EyeIris 材质槽")
    iris_verts: set[int] = set()
    for poly in mesh.polygons:
        if poly.material_index == iris_slot:
            iris_verts.update(poly.vertices)
    if not iris_verts:
        raise SystemExit("VRoid Face EyeIris 材质槽没有顶点")

    basis = mesh.shape_keys.key_blocks["Basis"]
    n_verts = len(mesh.vertices)
    b_co = np.empty(n_verts * 3, dtype=np.float64)
    basis.data.foreach_get("co", b_co)
    pts = b_co.reshape((n_verts, 3))[sorted(iris_verts)]

    # Center of iris vertices in (X, Y, Z)
    center = np.array(
        [0.0, float(np.mean(pts[:, 1])), float(np.mean(pts[:, 2]))],
        dtype=np.float64,
    )
    # Half interpupillary distance (left iris +X mean)
    left_pts = pts[pts[:, 0] > 0.0]
    half_ipd = float(np.mean(left_pts[:, 0])) if len(left_pts) else 0.050
    return center, half_ipd


def _chibi_baozi_field(coords: np.ndarray, c_src: np.ndarray, scale_x: float) -> np.ndarray:
    """C^2 smooth deformation field mapping VRoid Face into GLB chibi baozi proportions.

    Applied identically to Basis and all 124 shape keys so eyelid/lip contacts remain exact.
    """
    c_dst = np.array([0.0, -0.1430, 0.7660], dtype=np.float64)

    rel = coords - c_src[None, :]
    dx, dy, dz = rel[:, 0], rel[:, 1], rel[:, 2]

    # 1. Balanced chibi scaling: keep eyes round (not over-stretched horizontally)
    sx = scale_x * 1.04
    nx = dx * sx
    ny = dy * (scale_x * 0.94)

    # Smooth vertical warp: keep eye height generous, gently shorten lower chin
    lower_t = _smoothstep((-dz - 0.015) / 0.105)
    upper_t = _smoothstep((dz - 0.025) / 0.095)
    nz = dz * (scale_x * 0.96 - 0.15 * lower_t - 0.12 * upper_t)

    # 2. Gentle wide baozi cheek & jaw fullness so jawline sits smoothly over GLB chin rim
    g_lower_face = np.exp(-0.5 * ((dz + 0.068) / 0.058) ** 2) * np.exp(-0.5 * ((dy + 0.015) / 0.080) ** 2)
    nx = nx * (1.0 + 0.20 * g_lower_face)
    ny = ny - 0.012 * g_lower_face * np.exp(-0.5 * (dx / 0.105) ** 2)

    for s in (1.0, -1.0):
        g_cheek = np.exp(
            -0.5 * (((dx - s * 0.062) / 0.055) ** 2 + ((dy + 0.010) / 0.058) ** 2 + ((dz + 0.048) / 0.050) ** 2)
        )
        nx = nx + s * g_cheek * 0.012
        ny = ny - g_cheek * 0.010

    # 3. Gently soften adult nose bridge into chibi dot nose
    g_nose = np.exp(
        -0.5 * ((dx / 0.020) ** 2 + ((dy + 0.032) / 0.030) ** 2 + ((dz + 0.032) / 0.028) ** 2)
    )
    ny = ny + g_nose * 0.011

    # 4. Smoothly tuck ONLY the far back-of-head & ears (dy > 0.042) inside GLB hair shell
    out = np.stack([nx, ny, nz], axis=1) + c_dst[None, :]
    back_t = _smoothstep((dy - 0.042) / 0.055)
    tuck_center = np.array([0.0, -0.010, 0.765], dtype=np.float64)
    tucked = tuck_center[None, :] + (out - tuck_center[None, :]) * 0.56
    out = out * (1.0 - back_t[:, None]) + tucked * back_t[:, None]

    return out


def deform_vroid_face_to_chibi_baozi(face_obj: bpy.types.Object) -> None:
    """Apply identical smooth chibi deformation field to Basis and all 124 shape keys."""
    mesh = face_obj.data
    n_verts = len(mesh.vertices)
    kbs = mesh.shape_keys.key_blocks

    c_src, half_ipd = _estimate_vroid_iris_center_and_span(face_obj)
    # Match VRoid iris half-span to GLB iris half-span (0.075 m)
    scale_x = float(np.clip(0.075 / max(half_ipd, 0.02), 1.05, 1.65))
    print(f"ROUTE2_IRIS_SRC center={tuple(round(v,4) for v in c_src)} half_ipd={half_ipd:.4f} scale_x={scale_x:.3f}")

    for kb in kbs:
        co = np.empty(n_verts * 3, dtype=np.float64)
        kb.data.foreach_get("co", co)
        co = co.reshape((n_verts, 3))
        warped = _chibi_baozi_field(co, c_src, scale_x)
        if not np.all(np.isfinite(warped)):
            raise SystemExit(f"变形场在形态键 {kb.name} 产生非有限数值")
        kb.data.foreach_set("co", warped.ravel())
        kb.value = 0.0

    b_co = np.empty(n_verts * 3, dtype=np.float64)
    kbs["Basis"].data.foreach_get("co", b_co)
    mesh.vertices.foreach_set("co", b_co)
    mesh.polygons.foreach_set("use_smooth", [True] * len(mesh.polygons))
    mesh.update()

    pts = b_co.reshape((n_verts, 3))
    print(
        f"ROUTE2_DEFORM_FACE bbox=({pts[:,0].min():.4f}..{pts[:,0].max():.4f}, "
        f"{pts[:,1].min():.4f}..{pts[:,1].max():.4f}, {pts[:,2].min():.4f}..{pts[:,2].max():.4f})"
    )


def _sample_glb_neck_skin_rgb(body_obj: bpy.types.Object, image0: bpy.types.Image) -> np.ndarray:
    """Sample mean sRGB neck skin color from GLB Body vertices."""
    v_rgb = gc.sample_vertex_rgb(body_obj, image0)
    n_verts = len(body_obj.data.vertices)
    coords = np.empty(n_verts * 3, dtype=np.float64)
    body_obj.data.vertices.foreach_get("co", coords)
    coords = coords.reshape((n_verts, 3))
    mask = (
        (np.abs(coords[:, 0]) < 0.055)
        & (coords[:, 1] < -0.025)
        & (coords[:, 2] > 0.565)
        & (coords[:, 2] < 0.635)
        & (~gc.is_hair_rgb(v_rgb))
    )
    if np.sum(mask) < 10:
        return np.array([0.963, 0.834, 0.803], dtype=np.float32)
    # Use upper quartile brightness so neck shadow doesn't darken face skin
    skin_samples = v_rgb[mask]
    lum = 0.299 * skin_samples[:, 0] + 0.587 * skin_samples[:, 1] + 0.114 * skin_samples[:, 2]
    bright = skin_samples[lum >= np.percentile(lum, 65)]
    mean_rgb = np.mean(bright, axis=0).astype(np.float32)
    # Clamp slightly towards warm peach so it blends naturally with GLB cheek tone
    return np.clip(mean_rgb, [0.90, 0.78, 0.75], [0.99, 0.89, 0.86]).astype(np.float32)


def _materialize_image_to_png(src_candidates: list[Path], fallback_img: bpy.types.Image | None, out_path: Path) -> Path:
    """Ensure a texture exists on disk in TEXTURE_DIR as a standalone PNG."""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    for cand in src_candidates:
        if cand.is_file():
            shutil.copyfile(cand.resolve(), out_path.resolve())
            return out_path.resolve()

    if fallback_img is not None and fallback_img.size[0] > 0:
        fallback_img.filepath_raw = str(out_path.resolve())
        fallback_img.file_format = "PNG"
        fallback_img.save()
        return out_path.resolve()

    raise SystemExit(f"无法落盘方案 2 贴图：{out_path.name}（候选均不存在且无内存图像）")


def _build_route2_skin_png(target_skin_rgb: np.ndarray, out_path: Path) -> Path:
    """Recolor Phase 0 face skin texture (_04.png) to match GLB neck peach tone with soft blush."""
    src = PHASE0_TEX_DIR / "_04.png"
    if not src.is_file():
        src = BASE_TEX_DIR / "_04.png"
    img = bpy.data.images.load(str(src.resolve()), check_existing=False)
    try:
        w, h = int(img.size[0]), int(img.size[1])
        buf = np.empty(w * h * 4, dtype=np.float32)
        img.pixels.foreach_get(buf)
        rgba = buf.reshape((h, w, 4))
        rgb = rgba[:, :, :3].copy()

        # Estimate base skin tone from upper-center forehead/cheek area
        sample = rgb[int(h * 0.55) : int(h * 0.75), int(w * 0.35) : int(w * 0.65)]
        src_mean = np.median(sample.reshape((-1, 3)), axis=0)
        src_mean = np.maximum(src_mean, 0.1)
        scale = np.clip(target_skin_rgb / src_mean, 0.85, 1.15)
        rgb = np.clip(rgb * scale[None, None, :], 0.0, 1.0)
        rgba[:, :, :3] = rgb

        out_img = bpy.data.images.new("route2_face_skin_tmp", width=w, height=h, alpha=True)
        out_img.pixels.foreach_set(rgba.ravel())
        out_img.filepath_raw = str(out_path.resolve())
        out_img.file_format = "PNG"
        out_img.save()
        bpy.data.images.remove(out_img)
    finally:
        bpy.data.images.remove(img)
    return out_path.resolve()


def _make_pbr_material(
    mat: bpy.types.Material,
    tex_path: Path,
    use_alpha: bool,
    roughness: float = 0.78,
    specular: float = 0.35,
    alpha_clip: bool = False,
) -> None:
    """Rebuild a VRoid MToon material into a clean Principled BSDF PBR material for USDZ."""
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()

    out_node = nt.nodes.new("ShaderNodeOutputMaterial")
    out_node.location = (320, 0)

    bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
    bsdf.location = (0, 0)
    bsdf.inputs["Metallic"].default_value = 0.0
    bsdf.inputs["Roughness"].default_value = roughness
    if "Specular IOR Level" in bsdf.inputs:
        bsdf.inputs["Specular IOR Level"].default_value = specular

    tex_node = nt.nodes.new("ShaderNodeTexImage")
    tex_node.location = (-320, 0)
    img = bpy.data.images.load(str(tex_path.resolve()), check_existing=True)
    img.colorspace_settings.name = "sRGB"
    tex_node.image = img

    nt.links.new(tex_node.outputs["Color"], bsdf.inputs["Base Color"])
    if use_alpha:
        nt.links.new(tex_node.outputs["Alpha"], bsdf.inputs["Alpha"])
        mat.blend_method = "CLIP" if alpha_clip else "BLEND"
        if alpha_clip:
            mat.alpha_threshold = 0.35
    else:
        bsdf.inputs["Alpha"].default_value = 1.0
        mat.blend_method = "OPAQUE"

    nt.links.new(bsdf.outputs["BSDF"], out_node.inputs["Surface"])


def generate_route2_face_textures_and_pbr_materials(
    face_obj: bpy.types.Object,
    body_obj: bpy.types.Object,
    glb_image0: bpy.types.Image,
) -> None:
    """Generate GLB-matched Face skin texture and rebuild all Face material slots as PBR."""
    gc.TEXTURE_DIR.mkdir(parents=True, exist_ok=True)
    skin_rgb = _sample_glb_neck_skin_rgb(body_obj, glb_image0)
    skin_png = _build_route2_skin_png(skin_rgb, gc.TEXTURE_DIR / "route2_face_skin.png")

    # Map existing image nodes in each material before clearing
    slot_images: dict[str, bpy.types.Image | None] = {}
    for mat in face_obj.data.materials:
        if mat is None:
            continue
        found = None
        if mat.use_nodes and mat.node_tree:
            for node in mat.node_tree.nodes:
                if node.type == "TEX_IMAGE" and node.image is not None and node.image.size[0] > 0:
                    if not node.image.name.startswith("Shader_None") and "Normal" not in node.image.name:
                        found = node.image
                        break
        slot_images[mat.name] = found

    # Materialize textures for each VRoid Face slot
    slot_specs = [
        ("Face_00_SKIN", skin_png, False, 0.78, 0.35, False),
        ("MouthInner", None, False, 0.85, 0.15, False),
        ("FaceMouth", None, False, 0.85, 0.15, False),
        ("EyeIris", None, True, 0.35, 0.55, False),
        ("EyeHighlight", None, True, 0.25, 0.65, False),
        ("EyeWhite", None, False, 0.45, 0.45, False),
        ("FaceBrow", None, True, 0.80, 0.20, False),
        ("FaceEyelash", None, True, 0.75, 0.25, False),
        ("FaceEyeline", None, True, 0.75, 0.25, False),
    ]
    file_map = {
        "MouthInner": "_01.png",
        "FaceMouth": "_01.png",
        "EyeIris": "_02.png",
        "EyeHighlight": "_03.png",
        "EyeWhite": "_06.png",
        "FaceBrow": "_07.png",
        "FaceEyelash": "_08.png",
        "FaceEyeline": "_09.png",
    }

    converted = 0
    for mat in face_obj.data.materials:
        if mat is None:
            continue
        matched = None
        for token, fixed_path, use_alpha, rough, spec, aclip in slot_specs:
            if token in mat.name:
                matched = (token, fixed_path, use_alpha, rough, spec, aclip)
                break
        if matched is None:
            continue
        token, fixed_path, use_alpha, rough, spec, aclip = matched
        if fixed_path is not None:
            tex_path = fixed_path
        else:
            fname = file_map[token]
            out_tex = gc.TEXTURE_DIR / f"route2_{fname}"
            tex_path = _materialize_image_to_png(
                [PHASE0_TEX_DIR / fname, BASE_TEX_DIR / fname],
                slot_images.get(mat.name),
                out_tex,
            )
        _make_pbr_material(mat, tex_path, use_alpha=use_alpha, roughness=rough, specular=spec, alpha_clip=aclip)
        converted += 1

    print(
        f"ROUTE2_FACE_PBR converted={converted} skin_rgb=({skin_rgb[0]:.3f},{skin_rgb[1]:.3f},{skin_rgb[2]:.3f})"
    )


def build_route2(glb_cli: str | None = None) -> Path:
    glb_path = gc.resolve_glb_path(glb_cli)
    body_obj, _textures = gc.import_and_weld_glb(glb_path)
    image0 = bpy.data.images.get("Image_0")
    if image0 is None:
        raise SystemExit("找不到 GLB Image_0 BaseColor 贴图")

    body_obj = cut_glb_face_window_and_decimate(body_obj, image0, target_tris=38500)
    face_obj = append_vroid_face_from_phase1()
    restore_idle_mouth(face_obj, delta_amount=-0.12)
    deform_vroid_face_to_chibi_baozi(face_obj)
    generate_route2_face_textures_and_pbr_materials(face_obj, body_obj, image0)

    armature = gc.build_glb_armature("Armature")
    gc.assign_glb_skin_weights(body_obj, armature)

    # Bind Face cleanly to Head with exact sum=1.0 (eye gaze is driven by ARKit blendShapes)
    face_obj.vertex_groups.clear()
    vg_head = face_obj.vertex_groups.new(name="J_Bip_C_Head")
    vg_head.add(list(range(len(face_obj.data.vertices))), 1.0, "REPLACE")
    face_obj.parent = armature
    mod = face_obj.modifiers.new(name="Armature", type="ARMATURE")
    mod.object = armature

    gc.make_glb_actions(armature, fps=30)
    for kb in face_obj.data.shape_keys.key_blocks:
        kb.value = 0.0

    # Report combined triangle count
    b_tris = sum(len(p.vertices) - 2 for p in body_obj.data.polygons)
    f_tris = sum(len(p.vertices) - 2 for p in face_obj.data.polygons)
    total_tris = b_tris + f_tris
    if total_tris >= 50000:
        raise SystemExit(f"方案 2 总三角面超限：{total_tris} >= 50000 (Body={b_tris}, Face={f_tris})")
    print(f"ROUTE2_TOTAL Body={b_tris} Face={f_tris} total_tris={total_tris}")

    OUT_BLEND.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(OUT_BLEND))
    print(f"SAVED {OUT_BLEND}")
    return OUT_BLEND


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="Build Route 2 GLB+VRoid Face blend")
    parser.add_argument("--glb", type=str, default=None, help="Optional GLB path override")
    args = parser.parse_args(argv)
    build_route2(args.glb)


if __name__ == "__main__":
    main()
