"""Build Route 1 candidate: preserve full GLB appearance with lossless Face split,
clean mouth-inpainted skin + 2D-style cartoon 3D mouth overlay rig & procedural 52 ARKit keys.

Run:
    blender --background --factory-startup --python scripts/build_glb_route1.py -- [--glb <path>]

Output:
    work/glb-ab/minimate_glb_route1.blend
"""

from __future__ import annotations

import argparse
import math
import sys
from collections import deque
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import glb_ab_common as gc  # noqa: E402

OUT_BLEND = gc.WORK_DIR / "minimate_glb_route1.blend"


def _smoothstep(x: np.ndarray) -> np.ndarray:
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3.0 - 2.0 * x)


def _select_face_polygons(mesh_obj: bpy.types.Object, image0: bpy.types.Image) -> set[int]:
    """Select front face polygons (skin/eyes/brows/mouth), excluding white/blue bangs & side hair."""
    mesh = mesh_obj.data
    v_rgb = gc.sample_vertex_rgb(mesh_obj, image0)
    v_hair = gc.is_hair_rgb(v_rgb)

    bm = bmesh.new()
    bm.from_mesh(mesh)
    bm.faces.ensure_lookup_table()
    bm.verts.ensure_lookup_table()

    cand: set[int] = set()
    for f in bm.faces:
        c = f.calc_center_median()
        n = f.normal
        if not (abs(c.x) < 0.148 and c.y < -0.075 and 0.635 < c.z < 0.860 and n.y < -0.12):
            continue
        hair_frac = sum(1 for v in f.verts if v_hair[v.index]) / len(f.verts)
        if hair_frac >= 0.5:
            continue
        cand.add(f.index)

    if not cand:
        bm.free()
        raise SystemExit("方案 1 前脸选区为空，请检查 GLB 坐标或贴图")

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

    outside_seed = next(f.index for f in bm.faces if f.index not in largest and f.calc_center_median().z < 0.30)
    outside: set[int] = {outside_seed}
    q = deque([outside_seed])
    while q:
        cur = q.popleft()
        f = bm.faces[cur]
        for e in f.edges:
            for lf in e.link_faces:
                idx = lf.index
                if idx not in largest and idx not in outside:
                    outside.add(idx)
                    q.append(lf.index)

    filled = set(largest)
    for f in bm.faces:
        if f.index not in largest and f.index not in outside:
            filled.add(f.index)

    bm.free()
    return filled


def split_glb_face_shell(
    mesh_obj: bpy.types.Object,
    image0: bpy.types.Image,
) -> tuple[bpy.types.Object, bpy.types.Object, np.ndarray]:
    """Losslessly split front face into independent Face object with DataTransfer smooth normals."""
    normal_src_mesh = mesh_obj.data.copy()
    normal_src = bpy.data.objects.new("NormalSource", normal_src_mesh)
    bpy.context.scene.collection.objects.link(normal_src)

    face_poly_indices = _select_face_polygons(mesh_obj, image0)

    bpy.ops.object.select_all(action="DESELECT")
    bpy.context.view_layer.objects.active = mesh_obj
    mesh_obj.select_set(True)

    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_mode(type="FACE")
    bpy.ops.mesh.select_all(action="DESELECT")
    bpy.ops.object.mode_set(mode="OBJECT")

    for poly in mesh_obj.data.polygons:
        poly.select = poly.index in face_poly_indices

    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.separate(type="SELECTED")
    bpy.ops.object.mode_set(mode="OBJECT")

    split_objs = [o for o in bpy.context.scene.objects if o.type == "MESH" and o is not normal_src]
    if len(split_objs) != 2:
        raise SystemExit(f"前脸拆分后期望 2 个网格，实际 {len(split_objs)} 个")

    split_objs.sort(key=lambda o: len(o.data.polygons))
    face_obj, body_obj = split_objs[0], split_objs[1]
    face_obj.name = "Face"
    face_obj.data.name = "Face"
    body_obj.name = "Body"
    body_obj.data.name = "Body"

    for target in (face_obj, body_obj):
        bpy.ops.object.select_all(action="DESELECT")
        bpy.context.view_layer.objects.active = target
        target.select_set(True)
        mod = target.modifiers.new(name="NormTransfer", type="DATA_TRANSFER")
        mod.object = normal_src
        mod.use_loop_data = True
        mod.data_types_loops = {"CUSTOM_NORMAL"}
        mod.loop_mapping = "POLYINTERP_NEAREST"
        bpy.ops.object.modifier_apply(modifier=mod.name)

    bpy.data.objects.remove(normal_src, do_unlink=True)
    bpy.data.meshes.remove(normal_src_mesh, do_unlink=True)

    bm = bmesh.new()
    bm.from_mesh(face_obj.data)
    bm.verts.ensure_lookup_table()
    bm.edges.ensure_lookup_table()
    boundary_coords = np.array(
        [list(v.co) for v in bm.verts if any(len(e.link_faces) == 1 for e in v.link_edges)],
        dtype=np.float64,
    )
    all_coords = np.array([list(v.co) for v in bm.verts], dtype=np.float64)
    bm.free()

    if len(boundary_coords) == 0:
        raise SystemExit("Face 拆分片未检测到开放边界")

    diff = all_coords[:, None, :] - boundary_coords[None, :, :]
    d_boundary = np.sqrt(np.min(np.sum(diff * diff, axis=2), axis=1))
    edge_fade = _smoothstep((d_boundary - 0.008) / 0.015)

    f_tris = sum(len(p.vertices) - 2 for p in face_obj.data.polygons)
    b_tris = sum(len(p.vertices) - 2 for p in body_obj.data.polygons)
    print(
        f"ROUTE1_SPLIT Face(verts={len(face_obj.data.vertices)}, tris={f_tris}), "
        f"Body(verts={len(body_obj.data.vertices)}, tris={b_tris}), total_tris={f_tris + b_tris}"
    )
    return face_obj, body_obj, edge_fade


def decimate_body_back_margin(body_obj: bpy.types.Object, trim_tris: int = 450) -> None:
    """Lightly trim ~450 triangles on hidden back hoodie area to keep total_tris < 50k with mouth rig."""
    mesh = body_obj.data
    cur_tris = sum(len(p.vertices) - 2 for p in mesh.polygons)
    back_verts = [
        v.index
        for v in mesh.vertices
        if v.co.y > 0.06 and 0.28 < v.co.z < 0.54 and abs(v.co.x) < 0.16
    ]
    if not back_verts:
        return
    vg = body_obj.vertex_groups.new(name="BackTrimMask")
    vg.add(back_verts, 1.0, "REPLACE")

    # Blender DECIMATE(COLLAPSE).ratio is relative to the WHOLE mesh triangle count (cur_tris),
    # NOT the vertex-group subset (back_tris); compute against cur_tris so only ~trim_tris are collapsed.
    back_set = set(back_verts)
    back_tris = sum(1 for p in mesh.polygons if all(vi in back_set for vi in p.vertices))
    if back_tris > trim_tris + 100 and cur_tris > trim_tris:
        ratio = max(0.55, 1.0 - (trim_tris / float(cur_tris)))
        bpy.ops.object.select_all(action="DESELECT")
        bpy.context.view_layer.objects.active = body_obj
        body_obj.select_set(True)
        mod = body_obj.modifiers.new(name="BackTrim", type="DECIMATE")
        mod.decimate_type = "COLLAPSE"
        mod.use_collapse_triangulate = True
        mod.delimit = {"UV"}
        mod.vertex_group = vg.name
        mod.ratio = ratio
        bpy.ops.object.modifier_apply(modifier=mod.name)

    if "BackTrimMask" in body_obj.vertex_groups:
        body_obj.vertex_groups.remove(body_obj.vertex_groups["BackTrimMask"])
    after_tris = sum(len(p.vertices) - 2 for p in body_obj.data.polygons)
    print(f"ROUTE1_BODY_TRIM before={cur_tris} after={after_tris} trimmed={cur_tris - after_tris}")


def smooth_face_mouth_groove(face_obj: bpy.types.Object) -> None:
    """Smooth out the sculpted omega groove on the GLB skin shell so 2D mouth overlays sit cleanly."""
    mesh = face_obj.data
    n_verts = len(mesh.vertices)
    coords = np.empty(n_verts * 3, dtype=np.float64)
    mesh.vertices.foreach_get("co", coords)
    coords = coords.reshape((n_verts, 3))

    # Build adjacency
    adj: list[list[int]] = [[] for _ in range(n_verts)]
    for e in mesh.edges:
        a, b = e.vertices[0], e.vertices[1]
        adj[a].append(b)
        adj[b].append(a)

    # Smooth mask strictly inside the mouth region (below nose dot z=0.730)
    dx = coords[:, 0] / 0.032
    dz = (coords[:, 2] - 0.703) / 0.013
    r2 = dx * dx + dz * dz
    w_mask = np.where(coords[:, 1] < -0.155, np.exp(-0.5 * r2), 0.0)
    w_mask = np.where(w_mask > 0.05, w_mask, 0.0)
    active = np.where(w_mask > 0.0)[0]

    for _ in range(8):
        nxt = coords.copy()
        for vi in active:
            nb = adj[vi]
            if not nb:
                continue
            mean_co = np.mean(coords[nb], axis=0)
            a = 0.65 * w_mask[vi]
            nxt[vi] = coords[vi] * (1.0 - a) + mean_co * a
        coords = nxt

    mesh.vertices.foreach_set("co", coords.ravel())
    mesh.update()
    print(f"ROUTE1_MOUTH_GROOVE_SMOOTHED verts={len(active)}")


def inpaint_face_mouth_texture(face_obj: bpy.types.Object, image0: bpy.types.Image) -> Path:
    """Clone Face material and cleanly inpaint ONLY the exact UV triangles covering the omega mouth
    on BOTH BaseColor (Image_0) and Normal (Image_2) so zero ghost omega line or shadow remains."""
    mesh = face_obj.data
    uv_layer = mesh.uv_layers.active
    if uv_layer is None:
        raise SystemExit("Face 缺少 UV 层")

    w, h = int(image0.size[0]), int(image0.size[1])
    buf = np.empty(w * h * 4, dtype=np.float32)
    image0.pixels.foreach_get(buf)
    rgba = buf.reshape((h, w, 4)).copy()

    # Sample clean cheek/chin peach skin reference right below mouth (|x|<0.025, 0.675<z<0.688)
    skin_samples = []
    for poly in mesh.polygons:
        c = poly.center
        if abs(c.x) < 0.025 and c.y < -0.155 and 0.676 < c.z < 0.689:
            for li in poly.loop_indices:
                uv = uv_layer.data[li].uv
                px = int(np.clip(round(float(uv[0]) * (w - 1)), 0, w - 1))
                py = int(np.clip(round(float(uv[1]) * (h - 1)), 0, h - 1))
                skin_samples.append(rgba[py, px, :3])
    if not skin_samples:
        skin_ref = np.array([0.960, 0.855, 0.830], dtype=np.float32)
    else:
        skin_ref = np.median(np.array(skin_samples, dtype=np.float32), axis=0)

    # Rasterize per-triangle UV mask strictly for polygons inside the mouth box
    mask = np.zeros((h, w), dtype=np.float32)
    mouth_tri_count = 0
    for poly in mesh.polygons:
        c = poly.center
        if not (abs(c.x) < 0.032 and c.y < -0.155 and 0.692 < c.z < 0.715):
            continue
        if len(poly.loop_indices) < 3:
            continue
        pts_uv = [uv_layer.data[li].uv for li in poly.loop_indices]
        for k in range(1, len(pts_uv) - 1):
            p0 = (float(pts_uv[0][0]) * (w - 1), float(pts_uv[0][1]) * (h - 1))
            p1 = (float(pts_uv[k][0]) * (w - 1), float(pts_uv[k][1]) * (h - 1))
            p2 = (float(pts_uv[k + 1][0]) * (w - 1), float(pts_uv[k + 1][1]) * (h - 1))
            bx0 = max(0, int(math.floor(min(p0[0], p1[0], p2[0]))) - 4)
            bx1 = min(w - 1, int(math.ceil(max(p0[0], p1[0], p2[0]))) + 4)
            by0 = max(0, int(math.floor(min(p0[1], p1[1], p2[1]))) - 4)
            by1 = min(h - 1, int(math.ceil(max(p0[1], p1[1], p2[1]))) + 4)
            if (bx1 - bx0) > 180 or (by1 - by0) > 180:
                continue
            ys, xs = np.mgrid[by0 : by1 + 1, bx0 : bx1 + 1]
            v0x, v0y = p2[0] - p0[0], p2[1] - p0[1]
            v1x, v1y = p1[0] - p0[0], p1[1] - p0[1]
            v2x, v2y = xs - p0[0], ys - p0[1]
            dot00 = v0x * v0x + v0y * v0y
            dot01 = v0x * v1x + v0y * v1y
            dot11 = v1x * v1x + v1y * v1y
            denom = dot00 * dot11 - dot01 * dot01
            if abs(denom) < 1e-6:
                continue
            inv = 1.0 / denom
            u_b = (dot11 * (v0x * v2x + v0y * v2y) - dot01 * (v1x * v2x + v1y * v2y)) * inv
            v_b = (dot00 * (v1x * v2x + v1y * v2y) - dot01 * (v0x * v2x + v0y * v2y)) * inv
            inside = (u_b >= -0.10) & (v_b >= -0.10) & ((u_b + v_b) <= 1.10)
            mask[by0 : by1 + 1, bx0 : bx1 + 1] = np.maximum(
                mask[by0 : by1 + 1, bx0 : bx1 + 1], inside.astype(np.float32)
            )
            mouth_tri_count += 1

    if mouth_tri_count == 0:
        raise SystemExit("未能定位 Face 嘴部 UV 三角形")

    for _ in range(4):
        padded = np.pad(mask, 1, mode="edge")
        mask = (
            padded[:-2, :-2] + padded[:-2, 1:-1] + padded[:-2, 2:]
            + padded[1:-1, :-2] + padded[1:-1, 1:-1] + padded[1:-1, 2:]
            + padded[2:, :-2] + padded[2:, 1:-1] + padded[2:, 2:]
        ) / 9.0
    mask = np.clip(mask * 1.5, 0.0, 1.0)

    rgba[:, :, :3] = rgba[:, :, :3] * (1.0 - mask[:, :, None]) + skin_ref[None, None, :] * mask[:, :, None]

    out_path = (gc.TEXTURE_DIR / "route1_face_clean.jpg").resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    bpy.context.scene.render.image_settings.quality = 94
    clean_img = bpy.data.images.new("route1_face_clean", width=w, height=h, alpha=False)
    clean_img.pixels.foreach_set(rgba.ravel())
    clean_img.filepath_raw = str(out_path)
    clean_img.file_format = "JPEG"
    clean_img.save()
    bpy.data.images.remove(clean_img)

    reloaded = bpy.data.images.load(str(out_path), check_existing=False)
    reloaded.colorspace_settings.name = "sRGB"

    # Also flatten Normal map (Image_2) over the exact same UV mouth mask so zero omega groove shadow remains
    reloaded_nml = None
    image2 = bpy.data.images.get("Image_2")
    if image2 is not None and int(image2.size[0]) == w and int(image2.size[1]) == h:
        nbuf = np.empty(w * h * 4, dtype=np.float32)
        image2.pixels.foreach_get(nbuf)
        nrgba = nbuf.reshape((h, w, 4)).copy()
        flat_n = np.array([0.5, 0.5, 1.0], dtype=np.float32)
        nrgba[:, :, :3] = nrgba[:, :, :3] * (1.0 - mask[:, :, None]) + flat_n[None, None, :] * mask[:, :, None]
        nml_path = (gc.TEXTURE_DIR / "route1_face_clean_nml.jpg").resolve()
        nml_img = bpy.data.images.new("route1_face_clean_nml", width=w, height=h, alpha=False)
        nml_img.pixels.foreach_set(nrgba.ravel())
        nml_img.filepath_raw = str(nml_path)
        nml_img.file_format = "JPEG"
        nml_img.save()
        bpy.data.images.remove(nml_img)
        reloaded_nml = bpy.data.images.load(str(nml_path), check_existing=False)
        reloaded_nml.colorspace_settings.name = "Non-Color"

    if not face_obj.data.materials:
        raise SystemExit("Face 缺少基础材质")
    face_mat = face_obj.data.materials[0].copy()
    face_mat.name = "FaceMaterial_R1"
    face_obj.data.materials[0] = face_mat
    for node in face_mat.node_tree.nodes:
        if node.type == "TEX_IMAGE" and node.image is not None:
            if "Image_0" in node.image.name:
                node.image = reloaded
            elif reloaded_nml is not None and "Image_2" in node.image.name:
                node.image = reloaded_nml

    painted_px = int(np.sum(mask > 0.1))
    print(f"ROUTE1_MOUTH_INPAINT tris={mouth_tri_count} painted_px={painted_px} skin_ref={tuple(round(float(x),3) for x in skin_ref)}")
    return out_path


def _create_solid_pbr_material(name: str, rgb_u8: tuple[int, int, int], roughness: float = 0.85) -> bpy.types.Material:
    """Create a matte opaque Principled BSDF material backed by a 16x16 PNG for reliable USDZ export."""
    tex_path = (gc.TEXTURE_DIR / f"route1_{name.lower()}.png").resolve()
    arr = np.full((16, 16, 3), rgb_u8, dtype=np.uint8)
    gc.write_rgb_png(tex_path, arr)

    mat = bpy.data.materials.new(name=name)
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()
    out_n = nt.nodes.new("ShaderNodeOutputMaterial")
    bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
    bsdf.inputs["Metallic"].default_value = 0.0
    bsdf.inputs["Roughness"].default_value = roughness
    if "Specular IOR Level" in bsdf.inputs:
        bsdf.inputs["Specular IOR Level"].default_value = 0.15
    tex_n = nt.nodes.new("ShaderNodeTexImage")
    img = bpy.data.images.load(str(tex_path), check_existing=False)
    img.colorspace_settings.name = "sRGB"
    tex_n.image = img
    nt.links.new(tex_n.outputs["Color"], bsdf.inputs["Base Color"])
    nt.links.new(bsdf.outputs["BSDF"], out_n.inputs["Surface"])
    mat.blend_method = "OPAQUE"
    return mat


def _surface_y_sampler(face_coords: np.ndarray):
    """Smooth local surface Y(x, z) estimator for the front face (mouth & eyes)."""
    m = (np.abs(face_coords[:, 0]) < 0.165) & (face_coords[:, 1] < -0.095) & (face_coords[:, 2] > 0.660) & (face_coords[:, 2] < 0.840)
    pts = face_coords[m]
    if len(pts) < 10:
        return lambda x, z: -0.172

    def sample(x: float, z: float) -> float:
        d2 = (pts[:, 0] - x) ** 2 + (pts[:, 2] - z) ** 2
        w = np.exp(-d2 / (2.0 * 0.008 * 0.008))
        return float(np.sum(pts[:, 1] * w) / max(float(np.sum(w)), 1e-12))

    return sample


def _make_exact_skin_y_sampler(
    skin_coords: np.ndarray,
    skin_tris: list[tuple[int, int, int]],
    fallback_sampler,
):
    """Exact triangle-mesh BVH ray-cast Y(x, z) sampler for front-face skin surface."""
    verts = [Vector((float(p[0]), float(p[1]), float(p[2]))) for p in skin_coords]
    bvh = BVHTree.FromPolygons(verts, skin_tris)
    ray_dir = Vector((0.0, 1.0, 0.0))

    def sample(x: float, z: float) -> float:
        loc, _norm, _idx, _dist = bvh.ray_cast(Vector((float(x), -0.5, float(z))), ray_dir, 1.0)
        if loc is not None:
            return float(loc.y)
        return float(fallback_sampler(x, z))

    return sample


def append_2d_mouth_rig_to_face(face_obj: bpy.types.Object) -> dict:
    """Append ultra-light 2D-style cartoon 3D mouth overlays directly into Face mesh.

    Parts:
      1) omega_ribbon: resting brown 'ω' line sitting 0.6–0.8mm in front of exact skin; morphs into
         wide smile curve or sad downward arc (︵), and tucks corners-first behind skin on jawOpen.
      2) open_mouth_disc: coral-pink mouth cavity + dark brown rim + soft pink tongue patch;
         conforms 0.60–0.78mm behind exact skin at rest (0.22x scale), emerges cleanly on jawOpen
         into a cute 'o' (surprised/speaking) or wide crescent laugh (happy/playful).
    """
    mesh = face_obj.data
    orig_n = len(mesh.vertices)
    orig_co = np.empty(orig_n * 3, dtype=np.float64)
    mesh.vertices.foreach_get("co", orig_co)
    orig_co = orig_co.reshape((orig_n, 3))

    # Fan-triangulate original skin shell polygons BEFORE appending any mouth/eyelid overlays
    skin_tris: list[tuple[int, int, int]] = []
    for p in mesh.polygons:
        vs = list(p.vertices)
        for i in range(1, len(vs) - 1):
            skin_tris.append((int(vs[0]), int(vs[i]), int(vs[i + 1])))
    if not skin_tris:
        raise SystemExit("Face 皮肤三角面列表为空")

    surf_y = _surface_y_sampler(orig_co)
    exact_skin_y = _make_exact_skin_y_sampler(orig_co, skin_tris, surf_y)

    mat_line = _create_solid_pbr_material("MouthLine", (107, 61, 50), roughness=0.88)
    mat_cavity = _create_solid_pbr_material("MouthCavity", (201, 102, 104), roughness=0.88)
    mat_tongue = _create_solid_pbr_material("MouthTongue", (242, 165, 168), roughness=0.88)
    mat_eyelid_lash = _create_solid_pbr_material("EyelidLash", (92, 52, 42), roughness=0.86)

    slot_line = len(mesh.materials)
    mesh.materials.append(mat_line)
    slot_cavity = len(mesh.materials)
    mesh.materials.append(mat_cavity)
    slot_tongue = len(mesh.materials)
    mesh.materials.append(mat_tongue)
    slot_eyelid_lash = len(mesh.materials)
    mesh.materials.append(mat_eyelid_lash)

    bm = bmesh.new()
    bm.from_mesh(mesh)
    uv_layer = bm.loops.layers.uv.verify()

    def make_tri(v0, v1, v2, mat_idx: int):
        f = bm.faces.new((v0, v1, v2))
        f.material_index = mat_idx
        f.smooth = True
        for loop in f.loops:
            loop[uv_layer].uv = (0.5, 0.5)
        return f

    # --- Part 1: omega_ribbon (24 segments, 2 rows = 48 tris) ---
    n_seg = 24
    omega_meta: list[dict] = []
    top_row = []
    bot_row = []
    for i in range(n_seg + 1):
        u = -1.0 + 2.0 * i / n_seg  # -1..+1
        x = u * 0.0225
        # Exact chibi omega wave: center peak at u=0, two rounded troughs at |u|=0.52, tips lifted
        au = abs(u)
        z_center = 0.7036 + 0.0020 * math.cos(au * 2.0 * math.pi) - 0.0016 * (1.0 - (1.0 - au) ** 2)
        # Taper ribbon thickness smoothly at both outer tips
        half_w = 0.00125 * (0.35 + 0.65 * math.sin(math.pi * (i / n_seg)) ** 0.55)
        rest_clear = 0.00096 - 0.00034 * (u * u)
        z_t = z_center + half_w
        z_b = z_center - half_w
        ys_t = exact_skin_y(x, z_t)
        ys_b = exact_skin_y(x, z_b)
        vt = bm.verts.new((x, ys_t - rest_clear, z_t))
        vb = bm.verts.new((x, ys_b - rest_clear, z_b))
        top_row.append(vt)
        bot_row.append(vb)
        omega_meta.append({"u": u, "row": 1, "x": x, "y_surf": ys_t, "z": z_t, "half_w": half_w, "rest_clear": rest_clear})
        omega_meta.append({"u": u, "row": -1, "x": x, "y_surf": ys_b, "z": z_b, "half_w": half_w, "rest_clear": rest_clear})

    # Re-order indices map cleanly after bm.verts.ensure_lookup_table()
    for i in range(n_seg):
        # Front-facing toward -Y (counter-clockwise when viewed from -Y)
        make_tri(top_row[i], bot_row[i], bot_row[i + 1], slot_line)
        make_tri(top_row[i], bot_row[i + 1], top_row[i + 1], slot_line)

    # --- Part 2: open_mouth_disc (coral cavity + brown outline rim + lower tongue crescent) ---
    # Conforms strictly behind exact skin at Basis (0.22x scale), layered by part depth so
    # tongue/cavity never poke at rest and brown outer rim never emerges ahead of coral cavity.
    cx, cz = 0.0, 0.7015
    cy_surf = exact_skin_y(cx, cz)
    rest_scale = 0.22
    rest_depth_map = {
        "tongue": 0.00058,
        "tongue_c": 0.00058,
        "center": 0.00062,
        "inner": 0.00064,
        "outer": 0.00070,
    }
    rest_y = cy_surf + rest_depth_map["center"]

    n_rad = 18
    disc_meta: list[dict] = []

    rd_c = rest_depth_map["center"]
    v_center = bm.verts.new((cx, exact_skin_y(cx, cz) + rd_c, cz))
    disc_meta.append({"kind": "center", "ang": 0.0, "ring": 0, "rx": 0.0, "rz": 0.0, "rest_depth": rd_c})

    inner_ring = []
    outer_ring = []
    rd_in = rest_depth_map["inner"]
    rd_out = rest_depth_map["outer"]
    for i in range(n_rad):
        ang = 2.0 * math.pi * i / n_rad
        ca, sa = math.cos(ang), math.sin(ang)
        ix, iz = ca * 0.0115, sa * 0.0125
        ox, oz = ca * 0.0132, sa * 0.0142
        xi_v, zi_v = cx + ix * rest_scale, cz + iz * rest_scale
        xo_v, zo_v = cx + ox * rest_scale, cz + oz * rest_scale
        vi = bm.verts.new((xi_v, exact_skin_y(xi_v, zi_v) + rd_in, zi_v))
        vo = bm.verts.new((xo_v, exact_skin_y(xo_v, zo_v) + rd_out, zo_v))
        inner_ring.append(vi)
        outer_ring.append(vo)
        disc_meta.append({"kind": "inner", "ang": ang, "ring": 1, "rx": ix, "rz": iz, "rest_depth": rd_in})
        disc_meta.append({"kind": "outer", "ang": ang, "ring": 2, "rx": ox, "rz": oz, "rest_depth": rd_out})

    for i in range(n_rad):
        j = (i + 1) % n_rad
        make_tri(v_center, inner_ring[i], inner_ring[j], slot_cavity)
        make_tri(inner_ring[i], outer_ring[i], outer_ring[j], slot_line)
        make_tri(inner_ring[i], outer_ring[j], inner_ring[j], slot_line)

    # Soft pink tongue patch on lower half of cavity
    rd_tc = rest_depth_map["tongue_c"]
    xtc_v, ztc_v = cx, cz - 0.0064 * rest_scale
    t_center = bm.verts.new((xtc_v, exact_skin_y(xtc_v, ztc_v) + rd_tc, ztc_v))
    disc_meta.append({"kind": "tongue_c", "ang": -math.pi * 0.5, "ring": 3, "rx": 0.0, "rz": -0.0064, "rest_depth": rd_tc})
    t_ring = []
    n_t = 10
    rd_t = rest_depth_map["tongue"]
    for i in range(n_t + 1):
        ang = -0.92 * math.pi + (0.84 * math.pi) * i / n_t
        tx = math.cos(ang) * 0.0092
        tz = -0.0036 + math.sin(ang) * 0.0074
        xt_v, zt_v = cx + tx * rest_scale, cz + tz * rest_scale
        vt = bm.verts.new((xt_v, exact_skin_y(xt_v, zt_v) + rd_t, zt_v))
        t_ring.append(vt)
        disc_meta.append({"kind": "tongue", "ang": ang, "ring": 3, "rx": tx, "rz": tz, "rest_depth": rd_t})
    for i in range(n_t):
        make_tri(t_center, t_ring[i], t_ring[i + 1], slot_tongue)

    # --- Part 3: Thin closed-eyelash seal ribbon per eye (NO skin sticker patch!) ---
    # Closed eyelid skin comes 100% from draping the real Face upper-eyelid mesh downward
    # (zero color/gradient mismatch, zero oval shadow). This thin warm-brown lash ribbon stays
    # hidden behind the eye at Basis and emerges along the lifted meeting seam (z ~ 0.750) at
    # eyeBlink >= 0.80 to cleanly seal the compressed iris sliver even in playful (eyeBlinkLeft=0.9).
    eyelid_verts: dict[str, list] = {"Left": [], "Right": []}
    eyelid_meta: dict[str, list[dict]] = {"Left": [], "Right": []}
    n_lash = 16
    for side_name, s in (("Left", 1.0), ("Right", -1.0)):
        cx_e = s * 0.0870
        l_top, l_bot = [], []
        for i in range(n_lash + 1):
            ux = -1.0 + 2.0 * i / n_lash
            u_anat = s * ux  # -1 = inner corner, +1 = outer corner
            # Sleeker (-10%) horizontal width & thinner curved anime lash sitting +5mm higher
            xl = cx_e + ux * 0.0375
            zl = 0.7525 + 0.0032 * math.cos(ux * math.pi * 0.5) + 0.0020 * max(0.0, u_anat - 0.35) ** 2
            hw = 0.0038 * (0.35 + 0.65 * math.sin(math.pi * (i / n_lash)) ** 0.55)
            ys = surf_y(xl, zl)
            y_rest = ys + 0.0050
            # Clears convex eyeball bulge cleanly even at playful (eyeBlinkLeft=0.90) while hidden at rest
            y_closed = ys - 0.0105
            vt = bm.verts.new((xl, y_rest, zl + hw))
            vb = bm.verts.new((xl, y_rest, zl - hw))
            l_top.append(vt)
            l_bot.append(vb)
            eyelid_verts[side_name].extend((vt, vb))
            eyelid_meta[side_name].append({"y_rest": y_rest, "y_closed": y_closed})
            eyelid_meta[side_name].append({"y_rest": y_rest, "y_closed": y_closed})
        for i in range(n_lash):
            make_tri(l_top[i], l_bot[i], l_bot[i + 1], slot_eyelid_lash)
            make_tri(l_top[i], l_bot[i + 1], l_top[i + 1], slot_eyelid_lash)

    bm.verts.index_update()
    bm.verts.ensure_lookup_table()
    # Map vertex indices deterministically
    omega_indices = []
    for i in range(n_seg + 1):
        omega_indices.append(top_row[i].index)
        omega_indices.append(bot_row[i].index)
    disc_indices = [v_center.index]
    for i in range(n_rad):
        disc_indices.append(inner_ring[i].index)
        disc_indices.append(outer_ring[i].index)
    disc_indices.append(t_center.index)
    for vt in t_ring:
        disc_indices.append(vt.index)
    eyelid_indices = {
        "Left": [v.index for v in eyelid_verts["Left"]],
        "Right": [v.index for v in eyelid_verts["Right"]],
    }

    bm.to_mesh(mesh)
    bm.free()
    mesh.update()

    new_tris = sum(len(p.vertices) - 2 for p in mesh.polygons)
    print(
        f"ROUTE1_MOUTH_RIG orig_verts={orig_n} new_verts={len(mesh.vertices)} "
        f"omega_verts={len(omega_indices)} disc_verts={len(disc_indices)} "
        f"eyelid_verts={len(eyelid_indices['Left'])+len(eyelid_indices['Right'])} face_tris={new_tris}"
    )
    return {
        "orig_n": orig_n,
        "omega_indices": omega_indices,
        "omega_meta": omega_meta,
        "disc_indices": disc_indices,
        "disc_meta": disc_meta,
        "eyelid_indices": eyelid_indices,
        "eyelid_meta": eyelid_meta,
        "cx": cx,
        "cz": cz,
        "cy_surf": cy_surf,
        "rest_scale": rest_scale,
        "rest_y": rest_y,
        "surf_y": surf_y,
        "skin_tris": skin_tris,
    }


def _gauss3(coords: np.ndarray, center: tuple[float, float, float], sigma: tuple[float, float, float]) -> np.ndarray:
    cx, cy, cz = center
    sx, sy, sz = sigma
    dx = (coords[:, 0] - cx) / sx
    dy = (coords[:, 1] - cy) / sy
    dz = (coords[:, 2] - cz) / sz
    return np.exp(-0.5 * (dx * dx + dy * dy + dz * dz))


def build_procedural_arkit_52(face_obj: bpy.types.Object, skin_edge_fade: np.ndarray, mouth_rig: dict) -> None:
    """Create all 52 ARKit shape keys on Face (skin + 2D-style cartoon mouth overlays)."""
    arkit_names = gc.load_arkit_names()
    mesh = face_obj.data
    n_verts = len(mesh.vertices)
    orig_n = mouth_rig["orig_n"]

    # Pad edge_fade: skin uses boundary falloff; mouth rig vertices are completely interior (fade=1.0)
    edge_fade = np.ones(n_verts, dtype=np.float64)
    edge_fade[:orig_n] = skin_edge_fade

    skin_mask = np.zeros(n_verts, dtype=bool)
    skin_mask[:orig_n] = True

    base = np.empty(n_verts * 3, dtype=np.float64)
    mesh.vertices.foreach_get("co", base)
    base = base.reshape((n_verts, 3))
    x, y, z = base[:, 0], base[:, 1], base[:, 2]

    if face_obj.data.shape_keys:
        face_obj.shape_key_clear()
    face_obj.shape_key_add(name="Basis", from_mix=False)

    eye_y, eye_z, eye_x = -0.145, 0.768, 0.075

    def brow_in_g(s: float) -> np.ndarray:
        return _gauss3(base, (s * 0.048, -0.162, 0.818), (0.024, 0.032, 0.018))

    def brow_out_g(s: float) -> np.ndarray:
        return _gauss3(base, (s * 0.092, -0.148, 0.816), (0.026, 0.032, 0.018))

    def mouth_center_g(sx: float = 0.030, sy: float = 0.030, sz: float = 0.020, dz: float = 0.0) -> np.ndarray:
        return _gauss3(base, (0.0, -0.172, 0.703 + dz), (sx, sy, sz))

    def mouth_corner_g(s: float, sx: float = 0.024, sz: float = 0.018, cx_abs: float = 0.024) -> np.ndarray:
        return _gauss3(base, (s * cx_abs, -0.170, 0.703), (sx, 0.030, sz))

    def cheek_g(s: float, dz: float = 0.0) -> np.ndarray:
        return _gauss3(base, (s * 0.085, -0.155, 0.688 + dz), (0.036, 0.036, 0.028))

    def nose_g(s: float = 0.0) -> np.ndarray:
        return _gauss3(base, (s * 0.018, -0.179, 0.730), (0.022, 0.026, 0.018))

    omega_indices = mouth_rig["omega_indices"]
    omega_meta = mouth_rig["omega_meta"]
    disc_indices = mouth_rig["disc_indices"]
    disc_meta = mouth_rig["disc_meta"]
    eyelid_indices = mouth_rig["eyelid_indices"]
    eyelid_meta = mouth_rig["eyelid_meta"]
    cx, cz, cy_surf = mouth_rig["cx"], mouth_rig["cz"], mouth_rig["cy_surf"]
    rest_scale = mouth_rig["rest_scale"]
    surf_y = mouth_rig["surf_y"]
    skin_tris = mouth_rig["skin_tris"]

    # Precompute symmetric smile & frown raw skin deltas (pre-edge_fade) and exact deformed skin BVH samplers
    d_sk_smile_raw: dict[float, np.ndarray] = {}
    for _s in (1.0, -1.0):
        _arr = np.zeros_like(base)
        _g_sk = mouth_corner_g(_s, 0.024, 0.018, cx_abs=0.036) * skin_mask
        _arr[:, 2] = _g_sk * 0.0055
        _arr[:, 0] = _s * _g_sk * 0.0040
        d_sk_smile_raw[_s] = _arr
    skin_smile_both = (
        base[:orig_n]
        + (d_sk_smile_raw[1.0][:orig_n] + d_sk_smile_raw[-1.0][:orig_n]) * edge_fade[:orig_n, None]
    )
    y_skin_smile_both = _make_exact_skin_y_sampler(skin_smile_both, skin_tris, surf_y)

    d_sk_frown_raw: dict[float, np.ndarray] = {}
    for _s in (1.0, -1.0):
        _arr = np.zeros_like(base)
        _g_sk = mouth_corner_g(_s, 0.022, 0.018, cx_abs=0.034) * skin_mask
        _arr[:, 2] = -_g_sk * 0.0045
        d_sk_frown_raw[_s] = _arr
    skin_frown_both = (
        base[:orig_n]
        + (d_sk_frown_raw[1.0][:orig_n] + d_sk_frown_raw[-1.0][:orig_n]) * edge_fade[:orig_n, None]
    )
    y_skin_frown_both = _make_exact_skin_y_sampler(skin_frown_both, skin_tris, surf_y)

    def compute_delta(name: str) -> np.ndarray:
        d = np.zeros_like(base)

        # --- Eyes: Blink / Squint / Wide / Look ---
        if name in ("eyeBlinkLeft", "eyeBlinkRight"):
            side = "Left" if name.endswith("Left") else "Right"
            s = 1.0 if side == "Left" else -1.0
            cx_e = s * 0.087
            # Smooth Gaussian horizontal envelope (slightly narrower for natural closed-eye width)
            ux = (x - cx_e) / 0.044
            wx = np.exp(-0.5 * (ux * ux))
            wy = np.clip((-0.105 - y) / 0.024, 0.0, 1.0)
            wz_lo = np.clip((z - 0.704) / 0.018, 0.0, 1.0)
            wz_hi = np.clip((0.822 - z) / 0.012, 0.0, 1.0)
            wz = wz_lo * wz_hi
            wz = wz * wz * (3.0 - 2.0 * wz)
            w = wx * wy * wz * skin_mask

            # Strictly monotonic vertical remap:
            # - Under-eye cheek lifts smoothly (+16mm) so closed eye sits ~5px higher (z ~ 0.752..0.758)
            # - Iris compresses tightly into a 5mm band sealed by the thin warm-brown EyelidLash
            # - Upper lash + both eyes' double-eyelid creases (up to 0.806) glide cleanly down together
            z_knots_in = np.array([0.700, 0.706, 0.736, 0.784, 0.806, 0.822, 0.840])
            z_knots_out = np.array([0.700, 0.706, 0.749, 0.758, 0.765, 0.822, 0.840])
            z_mapped = np.interp(z, z_knots_in, z_knots_out)

            arch = 0.0032 * np.exp(-0.5 * ((x - cx_e) / 0.032) ** 2) * np.exp(-0.5 * ((z - 0.778) / 0.028) ** 2)
            d[:, 2] = (z_mapped - z + arch) * w
            d[:, 1] = 0.0

            # Emerge thin warm-brown lash seal along lifted meeting seam (seals iris by eyeBlink >= 0.80)
            for vi, meta in zip(eyelid_indices[side], eyelid_meta[side]):
                d[vi, 1] = meta["y_closed"] - meta["y_rest"]

        elif name in ("eyeSquintLeft", "eyeSquintRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g_lo = _gauss3(base, (s * eye_x, eye_y, 0.738), (0.040, 0.036, 0.020)) * skin_mask
            g_up = _gauss3(base, (s * eye_x, eye_y, 0.784), (0.038, 0.036, 0.018)) * skin_mask
            d[:, 2] += g_lo * 0.010 - g_up * 0.005

        elif name in ("eyeWideLeft", "eyeWideRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g_up = _gauss3(base, (s * eye_x, eye_y, 0.784), (0.040, 0.036, 0.020)) * skin_mask
            g_lo = _gauss3(base, (s * eye_x, eye_y, 0.740), (0.036, 0.034, 0.016)) * skin_mask
            d[:, 2] += g_up * 0.011 - g_lo * 0.006

        elif name.startswith("eyeLook"):
            s = 1.0 if name.endswith("Left") else -1.0
            iris = _gauss3(base, (s * eye_x, eye_y - 0.006, eye_z - 0.002), (0.022, 0.028, 0.017)) * skin_mask
            if "Up" in name:
                d[:, 2] += iris * 0.009
            elif "Down" in name:
                d[:, 2] -= iris * 0.009
            elif "In" in name:
                d[:, 0] += -s * iris * 0.009
            elif "Out" in name:
                d[:, 0] += s * iris * 0.009

        # --- Brows (skin only) ---
        elif name == "browInnerUp":
            g = (brow_in_g(1.0) + brow_in_g(-1.0)) * skin_mask
            d[:, 2] += g * 0.013

        elif name in ("browDownLeft", "browDownRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = (brow_in_g(s) + 0.75 * brow_out_g(s)) * skin_mask
            d[:, 2] -= g * 0.012
            d[:, 0] -= s * brow_in_g(s) * skin_mask * 0.004

        elif name in ("browOuterUpLeft", "browOuterUpRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            d[:, 2] += brow_out_g(s) * skin_mask * 0.013

        # --- Cheeks & Nose (skin only) ---
        elif name == "cheekPuff":
            g_l, g_r = cheek_g(1.0, 0.010) * skin_mask, cheek_g(-1.0, 0.010) * skin_mask
            d[:, 0] += (g_l - g_r) * 0.014
            d[:, 1] -= (g_l + g_r) * 0.011

        elif name in ("cheekSquintLeft", "cheekSquintRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = cheek_g(s, 0.024) * skin_mask
            d[:, 2] += g * 0.009
            d[:, 1] -= g * 0.004
            # Gently lift upper eyelid arch so happy (cheekSquint=0.4) has brighter, rounder eyes
            # while staying mild enough not to fight eyeBlinkLeft=0.9 in playful
            g_eye_up = _gauss3(base, (s * eye_x, eye_y, 0.786), (0.036, 0.036, 0.018)) * skin_mask
            d[:, 2] += g_eye_up * 0.0050

        elif name in ("noseSneerLeft", "noseSneerRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = nose_g(s) * skin_mask
            d[:, 2] += g * 0.006
            d[:, 1] -= g * 0.003

        # --- Jaw (2D-style coral open mouth emergence + gentle chin drop, ZERO face dent) ---
        elif name == "jawOpen":
            # Gentle lower chin drop on skin only (no +Y dimple/dent!)
            g_chin = _gauss3(base, (0.0, -0.164, 0.672), (0.044, 0.040, 0.026)) * skin_mask
            d[:, 2] -= g_chin * 0.013
            y_skin_jaw = _make_exact_skin_y_sampler(
                base[:orig_n] + d[:orig_n] * edge_fade[:orig_n, None], skin_tris, surf_y
            )

            # Z4b zero-deadzone tuck on omega_ribbon: slow center + steep Gaussian wings + monotonic quadratic tail
            for vi, meta in zip(omega_indices, omega_meta):
                au = abs(meta["u"])
                wing = 1.0 - math.exp(-((au / 0.24) ** 2))
                d[vi, 0] = -meta["x"] * 0.62
                d[vi, 1] = 0.0124 + 0.0180 * wing + 0.0220 * (au * au)

            # Emerge open_mouth_disc uniformly in front of exact deformed skin (3/4 anti-float)
            for vi, meta in zip(disc_indices, disc_meta):
                rx, rz = meta["rx"], meta["rz"]
                target_x = cx + rx * 1.12
                target_z = cz + rz * 1.24 - 0.0020
                local_surf = y_skin_jaw(target_x, target_z)
                if meta["kind"] in ("tongue", "tongue_c"):
                    y_off = -0.0109
                elif meta["kind"] == "outer":
                    y_off = -0.0105
                else:
                    y_off = -0.0107
                target_y = local_surf + y_off
                d[vi, 0] = target_x - base[vi, 0]
                d[vi, 1] = target_y - base[vi, 1]
                d[vi, 2] = target_z - base[vi, 2]

        elif name == "jawForward":
            g = _gauss3(base, (0.0, -0.165, 0.678), (0.042, 0.040, 0.026)) * skin_mask
            d[:, 1] -= g * 0.007

        elif name in ("jawLeft", "jawRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = _gauss3(base, (0.0, -0.165, 0.678), (0.042, 0.040, 0.026)) * skin_mask
            d[:, 0] += s * g * 0.007

        # --- Mouth Smile (wide crescent smile on omega_ribbon + wide laugh crescent on open_mouth_disc) ---
        elif name in ("mouthSmileLeft", "mouthSmileRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            # Subtle cheek lift on skin (raw delta; edge_fade applied once at return)
            d[:orig_n] = d_sk_smile_raw[s][:orig_n]

            # Widen & lift corresponding half of omega_ribbon into sweet crescent smile,
            # conforming strictly to exact symmetric deformed skin surface
            for vi, meta in zip(omega_indices, omega_meta):
                u = meta["u"]
                au = abs(u)
                sw_l = float(_smoothstep(np.array((u + 0.15) / 0.85)))
                sw_r = float(_smoothstep(np.array((-u + 0.15) / 0.85)))
                side_w = sw_l if s > 0 else sw_r
                dx = s * side_w * 0.0095
                dz = side_w * (0.0072 * au * au) - (1.0 - au) * 0.0008
                tx_both = meta["x"] + (sw_l - sw_r) * 0.0095
                tz_both = meta["z"] + (sw_l + sw_r) * (0.0072 * au * au) - 2.0 * (1.0 - au) * 0.0008
                ty_both = y_skin_smile_both(tx_both, tz_both) - meta["rest_clear"]
                d[vi, 0] = dx
                d[vi, 1] = (ty_both - base[vi, 1]) * (side_w / max(sw_l + sw_r, 1e-9))
                d[vi, 2] = dz

            # Keep 'D'-shaped laugh geometry while staying 100% hidden behind skin when jawOpen == 0
            for vi, meta in zip(disc_indices, disc_meta):
                rx, rz = meta["rx"], meta["rz"]
                dx_side = rx * 0.52
                dz_side = (-rz * 0.08) if rz > 0.0 else (rz * 0.28)
                tx_both = base[vi, 0] + 2.0 * dx_side
                tz_both = base[vi, 2] + 2.0 * dz_side
                ty_both = y_skin_smile_both(tx_both, tz_both) + meta["rest_depth"]
                d[vi, 0] = dx_side
                d[vi, 1] = 0.5 * (ty_both - base[vi, 1])
                d[vi, 2] = dz_side

        # --- Mouth Frown (inverts omega_ribbon cleanly into sad downward arc ︵!) ---
        elif name in ("mouthFrownLeft", "mouthFrownRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            d[:orig_n] = d_sk_frown_raw[s][:orig_n]

            for vi, meta in zip(omega_indices, omega_meta):
                u = meta["u"]
                # Target sad downward arc: z_sad(u) = 0.7042 - 0.0052 * u^2 (inverted cute ︵)
                z_sad = 0.7042 - 0.0052 * (u * u) + meta["row"] * meta["half_w"]
                x_sad = meta["x"] * 0.62
                sw_l = 0.5 + 0.45 * float(np.clip(u, -1.0, 1.0))
                sw_r = 0.5 + 0.45 * float(np.clip(-u, -1.0, 1.0))
                side_w = sw_l if s > 0 else sw_r
                tx_both = meta["x"] + (x_sad - meta["x"]) * 0.65 * (sw_l + sw_r)
                tz_both = meta["z"] + (z_sad - meta["z"]) * 1.00 * (sw_l + sw_r)
                ty_both = y_skin_frown_both(tx_both, tz_both) - meta["rest_clear"]
                d[vi, 0] = (x_sad - meta["x"]) * 0.65 * side_w
                d[vi, 1] = (ty_both - base[vi, 1]) * (side_w / max(sw_l + sw_r, 1e-9))
                d[vi, 2] = (z_sad - meta["z"]) * 1.00 * side_w

            # Track frown skin forward shift so open_mouth_disc never suffers a speaking dead-zone
            for vi, meta in zip(disc_indices, disc_meta):
                ty_both = y_skin_frown_both(base[vi, 0], base[vi, 2]) + meta["rest_depth"]
                d[vi, 1] = 0.5 * (ty_both - base[vi, 1])

        elif name == "mouthFunnel":
            g = mouth_center_g(0.030, 0.030, 0.020) * skin_mask
            d[:, 1] -= g * 0.0015
            d[:, 0] -= x * g * 0.14
            y_skin_fun = _make_exact_skin_y_sampler(
                base[:orig_n] + d[:orig_n] * edge_fade[:orig_n, None], skin_tris, surf_y
            )
            for vi, meta in zip(omega_indices, omega_meta):
                tx = meta["x"] * 0.75
                tz = meta["z"]
                d[vi, 0] = tx - base[vi, 0]
                d[vi, 1] = (y_skin_fun(tx, tz) - meta["rest_clear"]) - base[vi, 1]
            for vi, meta in zip(disc_indices, disc_meta):
                tx = base[vi, 0] - meta["rx"] * 0.12
                tz = base[vi, 2]
                d[vi, 0] = tx - base[vi, 0]
                d[vi, 1] = (y_skin_fun(tx, tz) + meta["rest_depth"]) - base[vi, 1]

        elif name == "mouthPucker":
            g = mouth_center_g(0.028, 0.028, 0.018) * skin_mask
            d[:, 1] -= g * 0.0035
            d[:, 0] -= x * g * 0.16
            y_skin_puck = _make_exact_skin_y_sampler(
                base[:orig_n] + d[:orig_n] * edge_fade[:orig_n, None], skin_tris, surf_y
            )
            # Z4b zero-deadzone tuck on omega_ribbon and emerge tiny pursed 'o' mouth
            for vi, meta in zip(omega_indices, omega_meta):
                au = abs(meta["u"])
                wing = 1.0 - math.exp(-((au / 0.24) ** 2))
                d[vi, 0] = -meta["x"] * 0.62
                d[vi, 1] = 0.0060 + 0.0170 * wing + 0.0180 * (au * au)
            for vi, meta in zip(disc_indices, disc_meta):
                rx, rz = meta["rx"], meta["rz"]
                target_x = cx + rx * 0.44
                target_z = cz + rz * 0.48 + 0.0005
                local_surf = y_skin_puck(target_x, target_z)
                if meta["kind"] in ("tongue", "tongue_c"):
                    y_off = -0.0076
                elif meta["kind"] == "outer":
                    y_off = -0.0072
                else:
                    y_off = -0.0074
                target_y = local_surf + y_off
                d[vi, 0] = target_x - base[vi, 0]
                d[vi, 1] = target_y - base[vi, 1]
                d[vi, 2] = target_z - base[vi, 2]

        elif name == "mouthClose":
            g_lo = mouth_center_g(0.026, 0.026, 0.014, dz=-0.008) * skin_mask
            g_up = mouth_center_g(0.026, 0.026, 0.014, dz=0.008) * skin_mask
            d[:, 2] += g_lo * 0.005 - g_up * 0.003

        elif name in ("mouthDimpleLeft", "mouthDimpleRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.022, 0.016) * skin_mask
            d[:, 0] += s * g * 0.005
            d[:, 1] += g * 0.004

        elif name in ("mouthLeft", "mouthRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_center_g(0.032, 0.030, 0.020) * skin_mask
            d[:, 0] += s * g * 0.006
            for vi in omega_indices:
                d[vi, 0] = s * 0.005

        elif name in ("mouthLowerDownLeft", "mouthLowerDownRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = _gauss3(base, (s * 0.014, -0.170, 0.694), (0.020, 0.026, 0.014)) * skin_mask
            d[:, 2] -= g * 0.006

        elif name in ("mouthUpperUpLeft", "mouthUpperUpRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = _gauss3(base, (s * 0.014, -0.171, 0.711), (0.020, 0.026, 0.014)) * skin_mask
            d[:, 2] += g * 0.006

        elif name in ("mouthPressLeft", "mouthPressRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.022, 0.014) * skin_mask
            d[:, 1] += g * 0.004
            d[:, 2] += g * 0.003

        elif name == "mouthRollLower":
            g = mouth_center_g(0.026, 0.026, 0.014, dz=-0.008) * skin_mask
            d[:, 1] += g * 0.005
            d[:, 2] += g * 0.003

        elif name == "mouthRollUpper":
            g = mouth_center_g(0.026, 0.026, 0.014, dz=0.008) * skin_mask
            d[:, 1] += g * 0.005
            d[:, 2] -= g * 0.003

        elif name == "mouthShrugLower":
            g = mouth_center_g(0.028, 0.028, 0.016, dz=-0.010) * skin_mask
            d[:, 2] += g * 0.006
            d[:, 1] -= g * 0.003

        elif name == "mouthShrugUpper":
            g = mouth_center_g(0.028, 0.028, 0.016, dz=0.008) * skin_mask
            d[:, 2] += g * 0.005
            d[:, 1] -= g * 0.003

        elif name in ("mouthStretchLeft", "mouthStretchRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.026, 0.018) * skin_mask
            d[:, 0] += s * g * 0.006
            d[:, 2] -= g * 0.003

        elif name == "tongueOut":
            # Push tongue patch slightly forward and down when combined with jawOpen
            g = mouth_center_g(0.018, 0.024, 0.012, dz=-0.007) * skin_mask
            d[:, 1] -= g * 0.004
            for vi, meta in zip(disc_indices, disc_meta):
                if meta["kind"] in ("tongue", "tongue_c"):
                    d[vi, 1] = -0.0020
                    d[vi, 2] = -0.0025

        else:
            raise SystemExit(f"未处理的 ARKit 形态键名：{name}")

        return d * edge_fade[:, None]

    tris_idx = np.array(
        [[p.vertices[0], p.vertices[1], p.vertices[2]] for p in mesh.polygons if len(p.vertices) == 3],
        dtype=np.int32,
    )
    base_n = np.cross(base[tris_idx[:, 1]] - base[tris_idx[:, 0]], base[tris_idx[:, 2]] - base[tris_idx[:, 0]])

    max_disps: dict[str, float] = {}
    for name in arkit_names:
        kb = face_obj.shape_key_add(name=name, from_mix=False)
        delta = compute_delta(name)
        if name in ("eyeBlinkLeft", "eyeBlinkRight"):
            # Gentle per-vertex Z relaxation strictly on any edge-sliver triangle that would invert
            for _ in range(40):
                pts = base + delta
                kn = np.cross(pts[tris_idx[:, 1]] - pts[tris_idx[:, 0]], pts[tris_idx[:, 2]] - pts[tris_idx[:, 0]])
                bad = np.where(np.sum(base_n * kn, axis=1) <= 0.0)[0]
                if len(bad) == 0:
                    break
                bad_v = np.unique(tris_idx[bad])
                bad_skin = bad_v[skin_mask[bad_v]]
                delta[bad_skin, 2] *= 0.92
        co = base + delta
        kb.data.foreach_set("co", co.ravel())
        kb.value = 0.0
        max_disps[name] = float(np.max(np.linalg.norm(delta, axis=1)))

    dead = [k for k, v in max_disps.items() if v <= 1e-6]
    if dead:
        raise SystemExit(f"方案 1 存在零位移形态键：{dead}")
    print(
        f"ROUTE1_ARKIT52 built={len(arkit_names)} "
        f"blinkL={max_disps['eyeBlinkLeft']*1000:.1f}mm "
        f"jawOpen={max_disps['jawOpen']*1000:.1f}mm "
        f"smileL={max_disps['mouthSmileLeft']*1000:.1f}mm "
        f"frownL={max_disps['mouthFrownLeft']*1000:.1f}mm "
        f"browUp={max_disps['browInnerUp']*1000:.1f}mm"
    )


def build_route1(glb_cli: str | None = None) -> Path:
    glb_path = gc.resolve_glb_path(glb_cli)
    mesh_obj, _textures = gc.import_and_weld_glb(glb_path)
    image0 = bpy.data.images.get("Image_0")
    if image0 is None:
        raise SystemExit("找不到 GLB Image_0 BaseColor 贴图")

    face_obj, body_obj, skin_edge_fade = split_glb_face_shell(mesh_obj, image0)
    decimate_body_back_margin(body_obj, trim_tris=450)
    smooth_face_mouth_groove(face_obj)
    inpaint_face_mouth_texture(face_obj, image0)
    mouth_rig = append_2d_mouth_rig_to_face(face_obj)

    armature = gc.build_glb_armature("Armature")
    gc.assign_glb_skin_weights(body_obj, armature)

    face_obj.vertex_groups.clear()
    vg_head = face_obj.vertex_groups.new(name="J_Bip_C_Head")
    vg_head.add(list(range(len(face_obj.data.vertices))), 1.0, "REPLACE")
    face_obj.parent = armature
    mod = face_obj.modifiers.new(name="Armature", type="ARMATURE")
    mod.object = armature

    build_procedural_arkit_52(face_obj, skin_edge_fade, mouth_rig)
    gc.make_glb_actions(armature, fps=30)

    for kb in face_obj.data.shape_keys.key_blocks:
        kb.value = 0.0

    OUT_BLEND.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(OUT_BLEND))
    print(f"SAVED {OUT_BLEND}")
    return OUT_BLEND


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="Build Route 1 GLB avatar blend")
    parser.add_argument("--glb", type=str, default=None, help="Optional GLB path override")
    args = parser.parse_args(argv)
    build_route1(args.glb)


if __name__ == "__main__":
    main()
