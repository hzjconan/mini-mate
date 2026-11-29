"""Build Route 1 candidate: preserve full GLB appearance with lossless Face split & procedural 52 ARKit keys.

Run:
    blender --background --factory-startup --python scripts/build_glb_route1.py -- [--glb <path>]

Output:
    work/glb-ab/minimate_glb_route1.blend
"""

from __future__ import annotations

import argparse
import sys
from collections import deque
from pathlib import Path

import bmesh
import bpy
import numpy as np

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

    # Initial candidate face polygons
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

    # Build face adjacency over candidate set and keep largest connected component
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

    # Fill small interior holes (e.g. bright sclera/highlight polygons fully enclosed in face)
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
                    q.append(idx)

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
    # Backup normal source before split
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

    # Smaller polygon count is Face, larger is Body
    split_objs.sort(key=lambda o: len(o.data.polygons))
    face_obj, body_obj = split_objs[0], split_objs[1]
    face_obj.name = "Face"
    face_obj.data.name = "Face"
    body_obj.name = "Body"
    body_obj.data.name = "Body"

    # Transfer continuous custom normals from welded NormalSource to eliminate split seam shading jump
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

    # Compute distance to Face open boundary for smooth 0-at-boundary fade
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

    # Pairwise 3D distance to nearest boundary vertex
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


def _gauss3(coords: np.ndarray, center: tuple[float, float, float], sigma: tuple[float, float, float]) -> np.ndarray:
    cx, cy, cz = center
    sx, sy, sz = sigma
    dx = (coords[:, 0] - cx) / sx
    dy = (coords[:, 1] - cy) / sy
    dz = (coords[:, 2] - cz) / sz
    return np.exp(-0.5 * (dx * dx + dy * dy + dz * dz))


def build_procedural_arkit_52(face_obj: bpy.types.Object, edge_fade: np.ndarray) -> None:
    """Create all 52 ARKit shape keys on the split GLB Face with smooth boundary falloff."""
    arkit_names = gc.load_arkit_names()
    mesh = face_obj.data
    n_verts = len(mesh.vertices)

    base = np.empty(n_verts * 3, dtype=np.float64)
    mesh.vertices.foreach_get("co", base)
    base = base.reshape((n_verts, 3))
    x, y, z = base[:, 0], base[:, 1], base[:, 2]

    if face_obj.data.shape_keys:
        face_obj.shape_key_clear()
    face_obj.shape_key_add(name="Basis", from_mix=False)

    # Measured GLB facial landmarks (Left = +X, Right = -X)
    eye_y = -0.145
    eye_z = 0.768
    eye_x = 0.075

    def eye_g(side_sign: float, sx: float = 0.036, sy: float = 0.035, sz: float = 0.024, dz: float = 0.0) -> np.ndarray:
        return _gauss3(base, (side_sign * eye_x, eye_y, eye_z + dz), (sx, sy, sz))

    def brow_in_g(side_sign: float) -> np.ndarray:
        return _gauss3(base, (side_sign * 0.048, -0.162, 0.818), (0.024, 0.032, 0.018))

    def brow_out_g(side_sign: float) -> np.ndarray:
        return _gauss3(base, (side_sign * 0.092, -0.148, 0.816), (0.026, 0.032, 0.018))

    def mouth_center_g(sx: float = 0.030, sy: float = 0.030, sz: float = 0.020, dz: float = 0.0) -> np.ndarray:
        return _gauss3(base, (0.0, -0.172, 0.703 + dz), (sx, sy, sz))

    def mouth_corner_g(side_sign: float, sx: float = 0.024, sz: float = 0.018) -> np.ndarray:
        return _gauss3(base, (side_sign * 0.024, -0.170, 0.703), (sx, 0.030, sz))

    def cheek_g(side_sign: float, dz: float = 0.0) -> np.ndarray:
        return _gauss3(base, (side_sign * 0.085, -0.155, 0.688 + dz), (0.036, 0.036, 0.028))

    def nose_g(side_sign: float = 0.0) -> np.ndarray:
        return _gauss3(base, (side_sign * 0.018, -0.179, 0.730), (0.022, 0.026, 0.018))

    def compute_delta(name: str) -> np.ndarray:
        d = np.zeros_like(base)

        # --- Eyes: Blink / Squint / Wide / Look ---
        if name in ("eyeBlinkLeft", "eyeBlinkRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            # Strictly order-preserving monotonic compression toward close_z (dz'/dz > 0, zero flips)
            close_z = 0.748
            env = _gauss3(base, (s * eye_x, eye_y, 0.768), (0.042, 0.040, 0.025))
            d[:, 2] += (close_z - z) * (0.76 * env)
            # Gentle forward contour tuck without folding
            d[:, 1] += env * 0.002

        elif name in ("eyeSquintLeft", "eyeSquintRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g_lo = _gauss3(base, (s * eye_x, eye_y, 0.738), (0.040, 0.036, 0.020))
            g_up = _gauss3(base, (s * eye_x, eye_y, 0.784), (0.038, 0.036, 0.018))
            d[:, 2] += g_lo * 0.010 - g_up * 0.005

        elif name in ("eyeWideLeft", "eyeWideRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g_up = _gauss3(base, (s * eye_x, eye_y, 0.784), (0.040, 0.036, 0.020))
            g_lo = _gauss3(base, (s * eye_x, eye_y, 0.740), (0.036, 0.034, 0.016))
            d[:, 2] += g_up * 0.011 - g_lo * 0.006

        elif name.startswith("eyeLook"):
            s = 1.0 if name.endswith("Left") else -1.0
            # Inner iris disc tangent shift (lash outer rim stays anchored)
            iris = _gauss3(base, (s * eye_x, eye_y - 0.006, eye_z - 0.002), (0.022, 0.028, 0.017))
            if "Up" in name:
                d[:, 2] += iris * 0.009
            elif "Down" in name:
                d[:, 2] -= iris * 0.009
            elif "In" in name:
                d[:, 0] += -s * iris * 0.009
            elif "Out" in name:
                d[:, 0] += s * iris * 0.009

        # --- Brows ---
        elif name == "browInnerUp":
            g = brow_in_g(1.0) + brow_in_g(-1.0)
            d[:, 2] += g * 0.013

        elif name in ("browDownLeft", "browDownRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = brow_in_g(s) + 0.75 * brow_out_g(s)
            d[:, 2] -= g * 0.012
            d[:, 0] -= s * brow_in_g(s) * 0.004

        elif name in ("browOuterUpLeft", "browOuterUpRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            d[:, 2] += brow_out_g(s) * 0.013

        # --- Cheeks & Nose ---
        elif name == "cheekPuff":
            g_l, g_r = cheek_g(1.0, 0.010), cheek_g(-1.0, 0.010)
            d[:, 0] += (g_l - g_r) * 0.014
            d[:, 1] -= (g_l + g_r) * 0.011

        elif name in ("cheekSquintLeft", "cheekSquintRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = cheek_g(s, 0.024)
            d[:, 2] += g * 0.010
            d[:, 1] -= g * 0.004

        elif name in ("noseSneerLeft", "noseSneerRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = nose_g(s)
            d[:, 2] += g * 0.006
            d[:, 1] -= g * 0.003

        # --- Jaw ---
        elif name == "jawOpen":
            # Pull lower lip & chin down + recess mouth center inward (+Y)
            g_jaw = _gauss3(base, (0.0, -0.165, 0.676), (0.044, 0.042, 0.032))
            lower_m = _smoothstep((0.706 - z) / 0.012)
            d[:, 2] -= g_jaw * lower_m * 0.020
            g_cav = mouth_center_g(0.024, 0.026, 0.016, dz=-0.006)
            d[:, 1] += g_cav * 0.012
            d[:, 2] -= g_cav * 0.010

        elif name == "jawForward":
            g = _gauss3(base, (0.0, -0.165, 0.678), (0.042, 0.040, 0.026))
            d[:, 1] -= g * 0.008

        elif name in ("jawLeft", "jawRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = _gauss3(base, (0.0, -0.165, 0.678), (0.042, 0.040, 0.026))
            d[:, 0] += s * g * 0.008

        # --- Mouth core & secondary ---
        elif name in ("mouthSmileLeft", "mouthSmileRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.028, 0.020)
            d[:, 2] += g * 0.012
            d[:, 0] += s * g * 0.008
            d[:, 1] += g * 0.003

        elif name in ("mouthFrownLeft", "mouthFrownRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.026, 0.020)
            d[:, 2] -= g * 0.010
            d[:, 0] -= s * g * 0.003

        elif name == "mouthFunnel":
            g = mouth_center_g(0.030, 0.030, 0.020)
            d[:, 1] -= g * 0.009
            d[:, 0] -= x * g * 0.22

        elif name == "mouthPucker":
            g = mouth_center_g(0.028, 0.028, 0.018)
            d[:, 1] -= g * 0.012
            d[:, 0] -= x * g * 0.28

        elif name == "mouthClose":
            g_lo = mouth_center_g(0.026, 0.026, 0.014, dz=-0.008)
            g_up = mouth_center_g(0.026, 0.026, 0.014, dz=0.008)
            d[:, 2] += g_lo * 0.006 - g_up * 0.004

        elif name in ("mouthDimpleLeft", "mouthDimpleRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.022, 0.016)
            d[:, 0] += s * g * 0.006
            d[:, 1] += g * 0.005

        elif name in ("mouthLeft", "mouthRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_center_g(0.032, 0.030, 0.020)
            d[:, 0] += s * g * 0.008

        elif name in ("mouthLowerDownLeft", "mouthLowerDownRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = _gauss3(base, (s * 0.014, -0.170, 0.694), (0.020, 0.026, 0.014))
            d[:, 2] -= g * 0.008

        elif name in ("mouthUpperUpLeft", "mouthUpperUpRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = _gauss3(base, (s * 0.014, -0.171, 0.711), (0.020, 0.026, 0.014))
            d[:, 2] += g * 0.007

        elif name in ("mouthPressLeft", "mouthPressRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.022, 0.014)
            d[:, 1] += g * 0.005
            d[:, 2] += g * 0.003

        elif name == "mouthRollLower":
            g = mouth_center_g(0.026, 0.026, 0.014, dz=-0.008)
            d[:, 1] += g * 0.006
            d[:, 2] += g * 0.004

        elif name == "mouthRollUpper":
            g = mouth_center_g(0.026, 0.026, 0.014, dz=0.008)
            d[:, 1] += g * 0.006
            d[:, 2] -= g * 0.004

        elif name == "mouthShrugLower":
            g = mouth_center_g(0.028, 0.028, 0.016, dz=-0.010)
            d[:, 2] += g * 0.007
            d[:, 1] -= g * 0.004

        elif name == "mouthShrugUpper":
            g = mouth_center_g(0.028, 0.028, 0.016, dz=0.008)
            d[:, 2] += g * 0.006
            d[:, 1] -= g * 0.003

        elif name in ("mouthStretchLeft", "mouthStretchRight"):
            s = 1.0 if name.endswith("Left") else -1.0
            g = mouth_corner_g(s, 0.026, 0.018)
            d[:, 0] += s * g * 0.008
            d[:, 2] -= g * 0.003

        elif name == "tongueOut":
            # Honest boundary: no internal tongue mesh, subtle lower lip protrusion
            g = mouth_center_g(0.018, 0.024, 0.012, dz=-0.007)
            d[:, 1] -= g * 0.006
            d[:, 2] -= g * 0.004

        else:
            raise SystemExit(f"未处理的 ARKit 形态键名：{name}")

        return d * edge_fade[:, None]

    max_disps: dict[str, float] = {}
    for name in arkit_names:
        kb = face_obj.shape_key_add(name=name, from_mix=False)
        delta = compute_delta(name)
        co = base + delta
        kb.data.foreach_set("co", co.ravel())
        kb.value = 0.0
        max_disps[name] = float(np.max(np.linalg.norm(delta, axis=1)))

    # Sanity check zero dead keys
    dead = [k for k, v in max_disps.items() if v <= 1e-6]
    if dead:
        raise SystemExit(f"方案 1 存在零位移形态键：{dead}")
    print(
        f"ROUTE1_ARKIT52 built={len(arkit_names)} "
        f"blinkL={max_disps['eyeBlinkLeft']*1000:.1f}mm "
        f"jawOpen={max_disps['jawOpen']*1000:.1f}mm "
        f"smileL={max_disps['mouthSmileLeft']*1000:.1f}mm "
        f"browUp={max_disps['browInnerUp']*1000:.1f}mm "
        f"cheekPuff={max_disps['cheekPuff']*1000:.1f}mm"
    )


def build_route1(glb_cli: str | None = None) -> Path:
    glb_path = gc.resolve_glb_path(glb_cli)
    mesh_obj, _textures = gc.import_and_weld_glb(glb_path)
    image0 = bpy.data.images.get("Image_0")
    if image0 is None:
        raise SystemExit("找不到 GLB Image_0 BaseColor 贴图")

    face_obj, body_obj, edge_fade = split_glb_face_shell(mesh_obj, image0)
    armature = gc.build_glb_armature("Armature")

    gc.assign_glb_skin_weights(body_obj, armature)

    # Bind Face 100% rigidly to Head so split boundary moves identically with Body
    face_obj.vertex_groups.clear()
    vg_head = face_obj.vertex_groups.new(name="J_Bip_C_Head")
    vg_head.add(list(range(len(face_obj.data.vertices))), 1.0, "REPLACE")
    face_obj.parent = armature
    mod = face_obj.modifiers.new(name="Armature", type="ARMATURE")
    mod.object = armature

    build_procedural_arkit_52(face_obj, edge_fade)
    gc.make_glb_actions(armature, fps=30)

    # Reset all shape keys to 0.0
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
