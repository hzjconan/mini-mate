"""Deterministic hard-gate validation for Route 1 and Route 2 GLB A/B candidates.

Run:
    blender --background --factory-startup --python scripts/validate_glb_ab.py -- [--route route1|route2|all]

Output:
    reports/validation-glb-ab.md
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import zipfile
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import avatar_common as ac  # noqa: E402
import glb_ab_common as gc  # noqa: E402

PHASE1_USDZ = gc.OUT_DIR / "minimate_phase1.usdz"


def _phase1_head_neck_axes() -> dict[str, np.ndarray]:
    """Read Head/Neck bindTransform rotation columns from Phase 1 USDZ as reference."""
    from pxr import Usd, UsdSkel

    stage = Usd.Stage.Open(str(PHASE1_USDZ))
    axes: dict[str, np.ndarray] = {}
    for prim in stage.Traverse():
        if prim.GetTypeName() != "Skeleton":
            continue
        skel = UsdSkel.Skeleton(prim)
        joints = list(skel.GetJointsAttr().Get() or [])
        binds = list(skel.GetBindTransformsAttr().Get() or [])
        for jname, mat in zip(joints, binds):
            for suffix in ("Head", "Neck"):
                if jname.endswith(suffix) and suffix not in axes:
                    rot = np.array(
                        [[mat[r][c] for c in range(3)] for r in range(3)],
                        dtype=np.float64,
                    )
                    # Normalize rows
                    norms = np.maximum(np.linalg.norm(rot, axis=1, keepdims=True), 1e-8)
                    axes[suffix] = rot / norms
    return axes


def _evaluate_action_clearances(armature: bpy.types.Object) -> dict[str, float]:
    """Evaluate depsgraph at 25/50/75% keyframes for shyCover, heart, and wave clearance checks."""
    depsgraph = bpy.context.evaluated_depsgraph_get()
    body = bpy.data.objects.get("Body")
    face = bpy.data.objects.get("Face")
    if body is None or face is None:
        return {}

    def world_verts(obj: bpy.types.Object) -> np.ndarray:
        ev = obj.evaluated_get(depsgraph)
        me = ev.to_mesh()
        try:
            n = len(me.vertices)
            co = np.empty(n * 3, dtype=np.float64)
            me.vertices.foreach_get("co", co)
            co = co.reshape((n, 3))
            mat = np.array(ev.matrix_world, dtype=np.float64)
            ones = np.ones((n, 1), dtype=np.float64)
            return (np.hstack([co, ones]) @ mat.T)[:, :3]
        finally:
            ev.to_mesh_clear()

    def hand_mask(obj: bpy.types.Object, bone_names: str | tuple[str, ...]) -> np.ndarray:
        names = (bone_names,) if isinstance(bone_names, str) else tuple(bone_names)
        idxs = {obj.vertex_groups[n].index for n in names if n in obj.vertex_groups}
        if not idxs:
            return np.zeros(len(obj.data.vertices), dtype=bool)
        mask = np.zeros(len(obj.data.vertices), dtype=bool)
        for v in obj.data.vertices:
            w_sum = sum(g.weight for g in v.groups if g.group in idxs)
            if w_sum >= 0.45:
                mask[v.index] = True
        return mask

    r_hand_m = hand_mask(body, gc.RIGHT_HAND_BONES)
    r_index_m = hand_mask(body, "J_Bip_R_Index")
    l_hand_m = hand_mask(body, "J_Bip_L_Hand")

    def min_dist(a: np.ndarray, b: np.ndarray) -> float:
        if len(a) == 0 or len(b) == 0:
            return -1.0
        # Subsample evenly if large for fast deterministic distance check
        if len(a) > 400:
            a = a[:: max(1, len(a) // 400)]
        if len(b) > 600:
            b = b[:: max(1, len(b) // 600)]
        diff = a[:, None, :] - b[None, :, :]
        return float(np.sqrt(np.min(np.sum(diff * diff, axis=2))))

    # Base coordinates of Body for hem pull-up regression check
    n_body = len(body.data.vertices)
    base_body = np.empty(n_body * 3, dtype=np.float64)
    body.data.vertices.foreach_get("co", base_body)
    base_body = base_body.reshape((n_body, 3))
    head_body_mask = base_body[:, 2] >= 0.640
    right_hem_mask = (
        (base_body[:, 0] >= -0.175)
        & (base_body[:, 0] <= -0.080)
        & (base_body[:, 2] >= 0.240)
        & (base_body[:, 2] <= 0.340)
    )

    results: dict[str, float] = {}
    for tag in ("shyCover", "heart", "wave", "thinking"):
        action = bpy.data.actions.get(tag)
        if action is None:
            results[tag] = -1.0
            continue
        armature.animation_data_create()
        armature.animation_data.action = action
        f0, f1 = int(round(action.frame_range[0])), int(round(action.frame_range[1]))
        fracs = (0.25, 0.40, 0.50, 0.60, 0.75) if tag == "thinking" else (0.25, 0.50, 0.75)
        frames = [int(round(f0 + (f1 - f0) * p)) for p in fracs]
        peak_fr = int(round(f0 + (f1 - f0) * 0.50))
        worst = 999.0
        max_hem_lift = 0.0
        for fr in frames:
            bpy.context.scene.frame_set(fr)
            depsgraph.update()
            b_pts = world_verts(body)
            f_pts = world_verts(face)
            if tag == "heart":
                d = min_dist(b_pts[l_hand_m], b_pts[r_hand_m])
            elif tag == "wave":
                head_pts = np.vstack([f_pts, b_pts[head_body_mask]]) if np.any(head_body_mask) else f_pts
                d = min_dist(b_pts[r_hand_m], head_pts)
                if np.any(right_hem_mask):
                    lift = float(np.max(b_pts[right_hem_mask, 2] - base_body[right_hem_mask, 2]))
                    max_hem_lift = max(max_hem_lift, lift)
            elif tag == "thinking":
                d = min_dist(b_pts[r_hand_m], f_pts)
                if np.any(right_hem_mask):
                    lift = float(np.max(b_pts[right_hem_mask, 2] - base_body[right_hem_mask, 2]))
                    max_hem_lift = max(max_hem_lift, lift)
                if fr == peak_fr:
                    chin_pts = f_pts[f_pts[:, 2] < 0.70]
                    results["thinking_chin_reach"] = min_dist(b_pts[r_index_m], chin_pts) if len(chin_pts) > 0 else -1.0
                    pb_f = armature.pose.bones.get("J_Bip_R_Fingers")
                    pb_i = armature.pose.bones.get("J_Bip_R_Index")
                    results["thinking_fingers_deg"] = (
                        math.degrees(2.0 * math.acos(min(1.0, abs(float(pb_f.rotation_quaternion.w)))))
                        if pb_f is not None
                        else -1.0
                    )
                    results["thinking_index_deg"] = (
                        math.degrees(2.0 * math.acos(min(1.0, abs(float(pb_i.rotation_quaternion.w)))))
                        if pb_i is not None
                        else 999.0
                    )
            else:
                d = min_dist(b_pts[r_hand_m], f_pts)
            worst = min(worst, d)
        results[tag] = worst
        if tag == "wave":
            results["wave_hem_lift"] = max_hem_lift
        elif tag == "thinking":
            results["thinking_hem_lift"] = max_hem_lift

    # Reset pose
    armature.animation_data.action = None
    for pb in armature.pose.bones:
        pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
    return results


def _evaluate_route1_mouth_transitions(face: bpy.types.Object) -> tuple[bool, str]:
    """Deterministic BVH geometry gate for Route 1 continuous mouth open/close transitions."""
    mesh = face.data
    mat_slots = {m.name: idx for idx, m in enumerate(mesh.materials) if m is not None}
    for req_mat in ("FaceMaterial_R1", "MouthCavity", "MouthTongue", "MouthLine"):
        if req_mat not in mat_slots:
            return False, f"missing_material={req_mat}"

    slot_skin = mat_slots["FaceMaterial_R1"]
    slot_cav = mat_slots["MouthCavity"]
    slot_tongue = mat_slots["MouthTongue"]
    slot_line = mat_slots["MouthLine"]

    skin_tris: list[tuple[int, int, int]] = []
    cav_counts: dict[int, int] = {}
    tongue_set: set[int] = set()
    line_polys: list[list[int]] = []

    for p in mesh.polygons:
        vs = [int(v) for v in p.vertices]
        mi = p.material_index
        if mi == slot_skin:
            for i in range(1, len(vs) - 1):
                skin_tris.append((vs[0], vs[i], vs[i + 1]))
        elif mi == slot_cav:
            for vi in vs:
                cav_counts[vi] = cav_counts.get(vi, 0) + 1
        elif mi == slot_tongue:
            tongue_set.update(vs)
        elif mi == slot_line:
            line_polys.append(vs)

    center_cands = [vi for vi, cnt in cav_counts.items() if cnt == 18]
    disc_center = center_cands[0] if len(center_cands) == 1 else None
    disc_inner_set = {vi for vi in cav_counts if vi != disc_center}

    disc_outer_set: set[int] = set()
    omega_set: set[int] = set()
    for vs in line_polys:
        if any(vi in disc_inner_set for vi in vs):
            for vi in vs:
                if vi not in disc_inner_set:
                    disc_outer_set.add(vi)
        else:
            omega_set.update(vs)

    omega_verts = sorted(omega_set)
    disc_inner = sorted(disc_inner_set)
    disc_outer = sorted(disc_outer_set)
    disc_tongue = sorted(tongue_set)
    disc_all = ([disc_center] if disc_center is not None else []) + disc_inner + disc_outer + disc_tongue
    disc_all_unique = sorted(set(disc_all))

    if (
        disc_center is None
        or not skin_tris
        or len(omega_verts) != 50
        or len(disc_inner) != 18
        or len(disc_outer) != 18
        or len(disc_tongue) != 12
        or len(disc_all_unique) != 49
    ):
        return (
            False,
            f"topology_mismatch skin_tris={len(skin_tris)} center={disc_center} "
            f"omega={len(omega_verts)} inner={len(disc_inner)} outer={len(disc_outer)} "
            f"tongue={len(disc_tongue)} disc_all={len(disc_all_unique)}",
        )

    n_v = len(mesh.vertices)
    basis = np.empty(n_v * 3, dtype=np.float64)
    mesh.shape_keys.key_blocks["Basis"].data.foreach_get("co", basis)
    basis = basis.reshape((n_v, 3))

    deltas: dict[str, np.ndarray] = {}
    for kb in mesh.shape_keys.key_blocks:
        if kb.name == "Basis":
            continue
        co = np.empty(n_v * 3, dtype=np.float64)
        kb.data.foreach_get("co", co)
        deltas[kb.name] = co.reshape((n_v, 3)) - basis

    # Group omega_verts into 25 (top, bot) pairs sorted by Basis x ascending (center index = 12)
    omega_sorted = sorted(omega_verts, key=lambda vi: (round(float(basis[vi, 0]), 6), -float(basis[vi, 2])))
    omega_pairs = [(omega_sorted[2 * i], omega_sorted[2 * i + 1]) for i in range(25)]
    outer_wing_pairs = [i for i in range(25) if abs(-1.0 + 2.0 * i / 24.0) >= 0.25]

    # Sort disc_inner / disc_outer 1-to-1 by polar angle around disc_center
    cx, cz = float(basis[disc_center, 0]), float(basis[disc_center, 2])
    disc_inner.sort(key=lambda vi: math.atan2(float(basis[vi, 2]) - cz, float(basis[vi, 0]) - cx))
    disc_outer.sort(key=lambda vi: math.atan2(float(basis[vi, 2]) - cz, float(basis[vi, 0]) - cx))

    disc_cav = [disc_center] + disc_inner
    ray_dir = Vector((0.0, 1.0, 0.0))
    check_verts = omega_verts + disc_all_unique

    def eval_frame(weights: dict[str, float]) -> tuple[dict[int, float], int]:
        pts = basis.copy()
        for k, val in weights.items():
            if val != 0.0 and k in deltas:
                pts += val * deltas[k]
        bvh_verts = [Vector((float(p[0]), float(p[1]), float(p[2]))) for p in pts]
        bvh = BVHTree.FromPolygons(bvh_verts, skin_tris)
        clr: dict[int, float] = {}
        misses = 0
        for vi in check_verts:
            p = pts[vi]
            loc, _n, _idx, _d = bvh.ray_cast(Vector((float(p[0]), -0.5, float(p[2]))), ray_dir, 1.0)
            if loc is None:
                misses += 1
                clr[vi] = 0.0
            else:
                clr[vi] = float(p[1] - loc.y)
        return clr, misses

    presets = gc.load_expression_presets()
    pout_weights = {"mouthPucker": 0.85, "cheekPuff": 0.35}

    # Build deterministic trajectories and standalone keyframes
    trajectories: list[tuple[str, list[dict[str, float]]]] = []
    speak_jaws = sorted(
        {round((i * 0.02) * 0.80, 6) for i in range(51)}
        | {round(k * 0.004, 4) for k in range(31)}
    )
    # 1) 8 emotions speaking sweeps + cross-emotion midpoint speaking sweep
    for emo, base_w in presets.items():
        clean_w = {k: v for k, v in base_w.items() if k not in ("jawOpen", "mouthFunnel", "mouthClose")}
        frames = []
        for jaw in speak_jaws:
            w = dict(clean_w)
            w["jawOpen"] = jaw
            w["mouthFunnel"] = jaw * 0.35 / 0.80
            frames.append(w)
        trajectories.append((f"speak:{emo}", frames))

    mid_base = {"mouthSmileLeft": 0.4, "mouthSmileRight": 0.4, "mouthFrownLeft": 0.3, "mouthFrownRight": 0.3}
    trajectories.append(
        (
            "speak:happy_sad_mid",
            [{**mid_base, "jawOpen": jaw, "mouthFunnel": jaw * 0.35 / 0.80} for jaw in speak_jaws],
        )
    )

    # 1b) 8 emotions pure jawOpen transition sweeps (no mouthFunnel)
    pure_jaws = [round(k * 0.004, 4) for k in range(31)]
    for emo, base_w in presets.items():
        clean_w = {k: v for k, v in base_w.items() if k not in ("jawOpen", "mouthFunnel", "mouthClose")}
        trajectories.append(
            (f"purejaw:{emo}", [{**clean_w, "jawOpen": jaw} for jaw in pure_jaws])
        )

    # 2) 8 emotions fade-in ramps + fine pout fade-in ramp (step 0.01)
    for emo, base_w in presets.items():
        trajectories.append(
            (f"fade:{emo}", [{k: v * (i * 0.04) for k, v in base_w.items()} for i in range(26)])
        )
    trajectories.append(
        ("fade:pout", [{k: v * (i * 0.01) for k, v in pout_weights.items()} for i in range(101)])
    )

    # 3) Static, paused, and base-emotion/low-jaw regression keyframes
    static_frames: list[tuple[str, dict[str, float]]] = [(f"static:{emo}", dict(w)) for emo, w in presets.items()]
    static_frames.append(("static:pout", dict(pout_weights)))
    for emo in ("happy", "playful"):
        static_frames.append(
            (
                f"paused:{emo}",
                {k: v for k, v in presets[emo].items() if k not in ("jawOpen", "mouthFunnel", "mouthClose")},
            )
        )
    static_frames.extend(
        [
            ("base:happy_0.3", {k: v * 0.3 for k, v in presets["happy"].items()}),
            ("base:happy_0.45", {k: v * 0.45 for k, v in presets["happy"].items()}),
            ("base:playful_0.3", {k: v * 0.3 for k, v in presets["playful"].items()}),
            ("base:playful_0.45", {k: v * 0.45 for k, v in presets["playful"].items()}),
            ("base:surprised_0.3", {k: v * 0.3 for k, v in presets["surprised"].items()}),
            (
                "base:concerned_0.3_jaw006",
                {**{k: v * 0.3 for k, v in presets["concerned"].items()}, "jawOpen": 0.06},
            ),
        ]
    )

    whiskers = 0
    covis_outer = 0
    rim_only = 0
    closed_disc_leak = 0
    ray_misses = 0
    max_float_mm = 0.0
    max_dead_frames = 0
    max_body_dead_frames = 0
    total_frames = 0

    def inspect_frame(w: dict[str, float]) -> tuple[int, int, int, dict[int, float]]:
        nonlocal whiskers, covis_outer, rim_only, closed_disc_leak, ray_misses, max_float_mm, total_frames
        total_frames += 1
        clr, misses = eval_frame(w)
        ray_misses += misses

        # Omega visibility per pair (0..24, center=12)
        pair_vis = [clr[t] < 0.0 or clr[b] < 0.0 for t, b in omega_pairs]
        vis_idx = [i for i, v in enumerate(pair_vis) if v]
        omega_vis_cnt = sum(1 for vi in omega_verts if clr[vi] < 0.0)
        disc_vis_cnt = sum(1 for vi in disc_all_unique if clr[vi] < 0.0)
        cav_vis_cnt = sum(1 for vi in disc_cav if clr[vi] < 0.0)

        # 1) whiskers == 0: if any omega pair is visible, must include center 12 and be contiguous
        if vis_idx:
            if 12 not in vis_idx or vis_idx != list(range(vis_idx[0], vis_idx[-1] + 1)):
                whiskers += 1

        # 2) covis_outer == 0: if any disc vertex is visible, omega outer wings |u| >= 0.25 must be hidden
        if disc_vis_cnt > 0:
            if any(clr[omega_pairs[i][0]] < 0.0 or clr[omega_pairs[i][1]] < 0.0 for i in outer_wing_pairs):
                covis_outer += 1

        # 3) rim_only == 0: outer rim never visible while paired inner cavity is hidden
        if any(clr[disc_outer[k]] < 0.0 and clr[disc_inner[k]] >= 0.0 for k in range(18)):
            rim_only += 1

        # 4) closed_disc_leak == 0: when jawOpen == 0 and mouthPucker == 0
        if w.get("jawOpen", 0.0) == 0.0 and w.get("mouthPucker", 0.0) == 0.0:
            disc_min_clr = min(clr[vi] for vi in disc_all_unique)
            omega_max_clr = max(clr[vi] for vi in omega_verts)
            if disc_vis_cnt != 0 or disc_min_clr < 0.00040 or omega_vis_cnt != 50 or omega_max_clr > -0.00025:
                closed_disc_leak += 1

        # 6a) max forward float of open_mouth_disc
        frame_float_mm = -min(clr[vi] for vi in disc_all_unique) * 1000.0
        if frame_float_mm > max_float_mm:
            max_float_mm = frame_float_mm

        return omega_vis_cnt, disc_vis_cnt, cav_vis_cnt, clr

    for _traj_name, frames in trajectories:
        dead_in_traj = 0
        body_dead_in_traj = 0
        for w in frames:
            o_vis, d_vis, cav_vis, _clr = inspect_frame(w)
            if o_vis == 0 and d_vis == 0:
                dead_in_traj += 1
            if o_vis == 0 and cav_vis == 0:
                body_dead_in_traj += 1
        if dead_in_traj > max_dead_frames:
            max_dead_frames = dead_in_traj
        if body_dead_in_traj > max_body_dead_frames:
            max_body_dead_frames = body_dead_in_traj

    open_static_ok = True
    open_static_bad: list[str] = []
    open_static_names = {"static:happy", "static:playful", "static:surprised", "static:pout"}
    static_dead = 0
    static_body_dead = 0
    for label, w in static_frames:
        o_vis, d_vis, cav_vis, clr = inspect_frame(w)
        if o_vis == 0 and d_vis == 0:
            static_dead += 1
        if o_vis == 0 and cav_vis == 0:
            static_body_dead += 1
        if label in open_static_names:
            omega_min_clr = min(clr[vi] for vi in omega_verts)
            disc_max_clr = max(clr[vi] for vi in disc_all_unique)
            if o_vis != 0 or omega_min_clr < 0.0010 or d_vis != 49 or disc_max_clr > -0.00035:
                open_static_ok = False
                open_static_bad.append(
                    f"{label}(o={o_vis},o_min={omega_min_clr*1000:.2f}mm,d={d_vis},d_max={disc_max_clr*1000:.2f}mm)"
                )
    if static_dead > max_dead_frames:
        max_dead_frames = static_dead
    if static_body_dead > max_body_dead_frames:
        max_body_dead_frames = static_body_dead

    ok = (
        ray_misses == 0
        and whiskers == 0
        and covis_outer == 0
        and rim_only == 0
        and closed_disc_leak == 0
        and open_static_ok
        and max_float_mm <= 9.0
        and max_dead_frames == 0
        and max_body_dead_frames == 0
    )
    detail = (
        f"frames={total_frames}, whiskers={whiskers}, covis_outer={covis_outer}, rim_only={rim_only}, "
        f"closed_leak={closed_disc_leak}, open_static_ok={open_static_ok}"
        + (f"[{','.join(open_static_bad)}]" if open_static_bad else "")
        + f", max_float={max_float_mm:.2f}mm, max_dead={max_dead_frames}, max_body_dead={max_body_dead_frames}, ray_miss={ray_misses}"
    )
    return ok, detail


def validate_route(
    route: str,
    blend_override: Path | None = None,
    usdz_override: Path | None = None,
) -> dict:
    from pxr import Sdf, Usd, UsdSkel

    blend_path = blend_override or (gc.WORK_DIR / f"minimate_glb_{route}.blend")
    usdz_path = usdz_override or (gc.OUT_DIR / f"minimate_glb_{route}.usdz")
    manifest_path = usdz_path.with_name(usdz_path.stem + ".actions.json")

    checks: list[tuple[str, bool, str]] = []
    metrics: dict[str, str | int | float] = {"route": route}

    def rec(name: str, ok: bool, detail: str) -> None:
        checks.append((name, ok, detail))
        status = "PASS" if ok else "FAIL"
        print(f"[{route}] {status} {name}: {detail}")

    if not blend_path.is_file():
        raise SystemExit(f"找不到待校验的 blend 文件：{blend_path}")
    if not usdz_path.is_file():
        raise SystemExit(f"找不到待校验的 usdz 文件：{usdz_path}")
    if not manifest_path.is_file():
        raise SystemExit(f"找不到待校验的 actions.json 文件：{manifest_path}")

    arkit_names = gc.load_arkit_names()
    bpy.ops.wm.open_mainfile(filepath=str(blend_path))

    # --- Blend checks ---
    meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    armatures = [o for o in bpy.context.scene.objects if o.type == "ARMATURE"]
    face = bpy.data.objects.get("Face")
    body = bpy.data.objects.get("Body")

    total_tris = sum(sum(len(p.vertices) - 2 for p in o.data.polygons) for o in meshes)
    metrics["total_tris"] = total_tris
    rec("G-4 面数预算 (<50,000)", total_tris < 50000, f"total_tris={total_tris}")

    has_face = face is not None and face.data.shape_keys is not None
    kb_names = [kb.name for kb in face.data.shape_keys.key_blocks] if has_face else []
    missing_arkit = [n for n in arkit_names if n not in kb_names]
    metrics["shape_keys"] = max(0, len(kb_names) - 1)
    rec("G-1 Blend ARKit 52 名称", has_face and len(missing_arkit) == 0, f"missing={len(missing_arkit)}, total_targets={max(0, len(kb_names)-1)}")

    action_names = set(bpy.data.actions.keys())
    missing_actions = [a for a in gc.GLB_ACTION_NAMES if a not in action_names]
    rec("G-2 Blend 9 动作齐全", len(missing_actions) == 0, f"missing={missing_actions}")

    arm = armatures[0] if armatures else None
    bone_names = [b.name for b in arm.data.bones] if arm else []
    has_head = any(b.endswith("Head") for b in bone_names)
    has_neck = any(b.endswith("Neck") for b in bone_names)
    rec("G-3 Head/Neck 骨骼存在", has_head and has_neck, f"bones={len(bone_names)}")

    # Textures <= 2048
    oversized = []
    for img in bpy.data.images:
        if img.size[0] > 2048 or img.size[1] > 2048:
            oversized.append(f"{img.name}({img.size[0]}x{img.size[1]})")
    rec("G-5 贴图尺寸 <= 2048²", len(oversized) == 0, f"oversized={oversized}")

    # Skinning integrity on all meshes
    unweighted_total = 0
    max_inf_all = 0
    max_sum_err = 0.0
    head_below_059 = 0
    cross_leg_below_021 = 0
    for obj in meshes:
        g_map = {g.index: g.name for g in obj.vertex_groups}
        for v in obj.data.vertices:
            ws = [(g_map.get(g.group, ""), g.weight) for g in v.groups if g.weight > 1e-6]
            if not ws:
                unweighted_total += 1
                continue
            max_inf_all = max(max_inf_all, len(ws))
            wsum = sum(w for _, w in ws)
            max_sum_err = max(max_sum_err, abs(wsum - 1.0))
            if v.co.z < 0.59 and any(name.endswith("Head") for name, _ in ws):
                head_below_059 += 1
            if v.co.z < 0.21:
                if v.co.x >= 0.0 and any("_R_" in name and ("Leg" in name or "Foot" in name or "Toe" in name) for name, _ in ws):
                    cross_leg_below_021 += 1
                if v.co.x < 0.0 and any("_L_" in name and ("Leg" in name or "Foot" in name or "Toe" in name) for name, _ in ws):
                    cross_leg_below_021 += 1
    rec(
        "蒙皮权重完整性",
        unweighted_total == 0 and max_inf_all <= 4 and max_sum_err < 1e-4 and head_below_059 == 0 and cross_leg_below_021 == 0,
        f"unweighted={unweighted_total}, max_inf={max_inf_all}, sum_err={max_sum_err:.1e}, head<0.59={head_below_059}, cross_leg={cross_leg_below_021}",
    )

    # Hoodie hem arm-weight leak regression check (prevents bat-wing sleeve distortion)
    hem_max_arm_w = 0.0
    if body is not None:
        g_map = {g.index: g.name for g in body.vertex_groups}
        for v in body.data.vertices:
            if 0.10 <= abs(v.co.x) <= 0.175 and 0.24 <= v.co.z <= 0.38:
                arm_w = sum(
                    g.weight
                    for g in v.groups
                    if any(
                        tok in g_map.get(g.group, "")
                        for tok in ("Shoulder", "UpperArm", "LowerArm", "Hand", "Thumb", "Index", "Fingers")
                    )
                )
                hem_max_arm_w = max(hem_max_arm_w, arm_w)
    rec("卫衣下摆零手臂权重泄漏 (<=0.05)", body is not None and hem_max_arm_w <= 0.05, f"max_hem_arm_w={hem_max_arm_w:.4f}")

    # Cat-ear bones and headband ellipsoid zero-leak check
    ear_bones_ok = False
    l_ear_verts = 0
    r_ear_verts = 0
    headband_max_ear_w = 0.0
    if arm is not None and body is not None:
        l_bone = arm.data.bones.get("J_Opt_L_CatEar")
        r_bone = arm.data.bones.get("J_Opt_R_CatEar")
        ear_bones_ok = (
            l_bone is not None
            and r_bone is not None
            and l_bone.parent is not None
            and l_bone.parent.name == "J_Bip_C_Head"
            and r_bone.parent is not None
            and r_bone.parent.name == "J_Bip_C_Head"
        )
        g_map = {g.index: g.name for g in body.vertex_groups}
        for v in body.data.vertices:
            lw = 0.0
            rw = 0.0
            for g in v.groups:
                gname = g_map.get(g.group, "")
                if gname == "J_Opt_L_CatEar":
                    lw = max(lw, g.weight)
                elif gname == "J_Opt_R_CatEar":
                    rw = max(rw, g.weight)
            if lw > 1e-6:
                l_ear_verts += 1
            if rw > 1e-6:
                r_ear_verts += 1
            ellip = math.sqrt(
                ((v.co.x - 0.0) / 0.198) ** 2
                + ((v.co.y - 0.005) / 0.195) ** 2
                + ((v.co.z - 0.815) / 0.205) ** 2
            )
            if ellip <= 0.99:
                headband_max_ear_w = max(headband_max_ear_w, lw, rw)
    rec(
        "猫耳骨骼与发箍零泄漏",
        ear_bones_ok and l_ear_verts >= 100 and r_ear_verts >= 100 and headband_max_ear_w == 0.0,
        f"bones_ok={ear_bones_ok}, L_verts={l_ear_verts}, R_verts={r_ear_verts}, headband_max_w={headband_max_ear_w:.4f}",
    )

    # Route-specific blend checks
    if route == "route1" and has_face:
        rec("方案 1 总面数预算 [48000, 50000)", 48000 <= total_tris < 50000, f"total_tris={total_tris}")
        bm = bmesh.new()
        bm.from_mesh(face.data)
        bm.verts.ensure_lookup_table()
        # Only check split boundary vertices on the skin shell (exclude interior 2D mouth/eyelid overlay mats)
        overlay_slots = {
            i for i, m in enumerate(face.data.materials) if m and m.name.startswith(("Mouth", "Eyelid"))
        }
        b_idx = [
            v.index
            for v in bm.verts
            if any(len(e.link_faces) == 1 for e in v.link_edges)
            and any(f.material_index not in overlay_slots for f in v.link_faces)
        ]
        tris_idx = np.array([[v.index for v in f.verts] for f in bm.faces if len(f.verts) == 3], dtype=np.int32)
        bm.free()

        n_v = len(face.data.vertices)
        basis = np.empty(n_v * 3, dtype=np.float64)
        face.data.shape_keys.key_blocks["Basis"].data.foreach_get("co", basis)
        basis = basis.reshape((n_v, 3))
        base_n = np.cross(basis[tris_idx[:, 1]] - basis[tris_idx[:, 0]], basis[tris_idx[:, 2]] - basis[tris_idx[:, 0]])

        max_b_disp = 0.0
        dead_keys = []
        flipped_keys: dict[str, int] = {}
        disps: dict[str, float] = {}
        for name in arkit_names:
            kb = face.data.shape_keys.key_blocks[name]
            co = np.empty(n_v * 3, dtype=np.float64)
            kb.data.foreach_get("co", co)
            pts = co.reshape((n_v, 3))
            diff = np.linalg.norm(pts - basis, axis=1)
            md = float(np.max(diff))
            disps[name] = md
            if md <= 1e-6:
                dead_keys.append(name)
            if b_idx:
                max_b_disp = max(max_b_disp, float(np.max(diff[b_idx])))
            kn = np.cross(pts[tris_idx[:, 1]] - pts[tris_idx[:, 0]], pts[tris_idx[:, 2]] - pts[tris_idx[:, 0]])
            flips = int(np.sum(np.sum(base_n * kn, axis=1) <= 0.0))
            if flips > 0:
                flipped_keys[name] = flips

        rec(
            "方案 1 拆分边界 52 键零位移 (<1e-5 m)",
            len(b_idx) > 0 and max_b_disp < 1e-5,
            f"boundary_verts={len(b_idx)}, max_boundary_disp={max_b_disp:.2e}m",
        )
        rec("方案 1 52 键零三角面翻转自交", len(flipped_keys) == 0, f"flipped={flipped_keys}")
        core_ok = (
            len(dead_keys) == 0
            and disps["eyeBlinkLeft"] >= 0.015
            and disps["eyeBlinkRight"] >= 0.015
            and disps["jawOpen"] >= 0.012
            and disps["mouthSmileLeft"] >= 0.008
            and disps["mouthSmileRight"] >= 0.008
            and disps["browInnerUp"] >= 0.008
            and disps["cheekPuff"] >= 0.008
        )
        rec(
            "方案 1 52 键无死键且核心位移达标",
            core_ok,
            f"dead={len(dead_keys)}, blinkL={disps['eyeBlinkLeft']*1000:.1f}mm, jaw={disps['jawOpen']*1000:.1f}mm, smile={disps['mouthSmileLeft']*1000:.1f}mm",
        )
        mt_ok, mt_detail = _evaluate_route1_mouth_transitions(face)
        rec("方案 1 嘴部开合连续过渡无嘴角黑线与漏盘", mt_ok, mt_detail)

    elif route == "route2" and has_face and body is not None:
        f_verts = len(face.data.vertices)
        f_tris = sum(len(p.vertices) - 2 for p in face.data.polygons)
        f_keys = len(face.data.shape_keys.key_blocks)
        rec(
            "方案 2 I-1 Face 拓扑不变性",
            f_verts == 4709 and f_tris == 8280 and f_keys == 125,
            f"verts={f_verts}, tris={f_tris}, keys={f_keys}",
        )
        rec("方案 2 总面数区间 [44000, 50000)", 44000 <= total_tris < 50000, f"total_tris={total_tris}")

        # Check finite coords across ALL 125 shape keys & back-head tuck inside GLB hair shell
        finite_ok = True
        for kb in face.data.shape_keys.key_blocks:
            kco = np.empty(f_verts * 3, dtype=np.float64)
            kb.data.foreach_get("co", kco)
            if not np.all(np.isfinite(kco)):
                finite_ok = False
                break

        b_co = np.empty(f_verts * 3, dtype=np.float64)
        face.data.shape_keys.key_blocks["Basis"].data.foreach_get("co", b_co)
        f_pts = b_co.reshape((f_verts, 3))
        back_poke = int(np.sum(f_pts[:, 1] > 0.04))
        rec("方案 2 全 125 键坐标有限且后脑/耳零突出", finite_ok and back_poke == 0, f"finite_125={finite_ok}, back_y>0.04={back_poke}")

        # EyeBlink closure check restricted strictly to iris (x, z) projection envelope
        iris_slot = next((i for i, m in enumerate(face.data.materials) if m and "EyeIris" in m.name), None)
        skin_slot = next((i for i, m in enumerate(face.data.materials) if m and "Face_00_SKIN" in m.name), None)
        blink_ok = iris_slot is not None and skin_slot is not None
        blink_details = []
        if blink_ok:
            iris_v = sorted({vi for p in face.data.polygons if p.material_index == iris_slot for vi in p.vertices})
            skin_v = sorted({vi for p in face.data.polygons if p.material_index == skin_slot for vi in p.vertices})
            for side_name, x_sign in (("eyeBlinkLeft", 1.0), ("eyeBlinkRight", -1.0)):
                kb = face.data.shape_keys.key_blocks[side_name]
                co = np.empty(f_verts * 3, dtype=np.float64)
                kb.data.foreach_get("co", co)
                pts = co.reshape((f_verts, 3))

                ip = pts[iris_v]
                ip = ip[ip[:, 0] * x_sign > 0.02]
                if len(ip) == 0:
                    blink_ok = False
                    blink_details.append(f"{side_name}:empty_iris")
                    continue
                ix0, ix1 = float(np.min(ip[:, 0])), float(np.max(ip[:, 0]))
                iz0, iz1 = float(np.min(ip[:, 2])), float(np.max(ip[:, 2]))

                # Eyelid skin vertices inside iris X/Z envelope and front face
                sp_mask = (
                    (pts[skin_v, 0] >= ix0)
                    & (pts[skin_v, 0] <= ix1)
                    & (pts[skin_v, 2] >= iz0)
                    & (pts[skin_v, 2] <= iz1)
                    & (pts[skin_v, 1] < -0.10)
                )
                sp = pts[skin_v][sp_mask]
                sp_base = f_pts[skin_v][sp_mask]
                if len(sp) < 3:
                    blink_ok = False
                    blink_details.append(f"{side_name}:empty_lid")
                    continue
                lid_drop = float(np.max(sp_base[:, 2] - sp[:, 2]))
                # Front-most eyelid surface over iris must not sit behind iris front by > 6 mm
                gap = float(np.min(sp[:, 1]) - np.min(ip[:, 1]))
                blink_details.append(f"{side_name}:drop={lid_drop*1000:.1f}mm,gap={gap*1000:.1f}mm")
                if lid_drop < 0.008 or gap > 0.006:
                    blink_ok = False
        else:
            blink_details.append("missing_iris_or_skin_slot")
        rec("方案 2 闭眼上睑覆盖且无虹膜穿透", blink_ok, "; ".join(blink_details))

    # Action multi-frame clearance + hoodie hem pull-up regression check
    if arm is None:
        rec("9 动作多帧防穿模与下摆稳定", False, "missing Armature")
    else:
        clearances = _evaluate_action_clearances(arm)
        c_shy = clearances.get("shyCover", -1.0)
        c_heart = clearances.get("heart", -1.0)
        c_wave = clearances.get("wave", -1.0)
        hem_lift = clearances.get("wave_hem_lift", 999.0)
        clear_ok = c_shy >= 0.002 and c_heart >= 0.015 and c_wave >= 0.005 and hem_lift < 0.025
        rec(
            "9 动作多帧防穿模与下摆稳定",
            clear_ok,
            f"shyCover={c_shy*1000:.1f}mm(>=2), heart={c_heart*1000:.1f}mm(>=15), wave={c_wave*1000:.1f}mm(>=5), hemLift={hem_lift*1000:.1f}mm(<25)",
        )
        c_think = clearances.get("thinking", -1.0)
        c_chin = clearances.get("thinking_chin_reach", -1.0)
        f_deg = clearances.get("thinking_fingers_deg", -1.0)
        i_deg = clearances.get("thinking_index_deg", 999.0)
        t_hem = clearances.get("thinking_hem_lift", 999.0)
        rec(
            "thinking 多帧防穿模与下摆稳定",
            c_think >= 0.002 and t_hem < 0.025,
            f"hand_face={c_think*1000:.1f}mm(>=2), hemLift={t_hem*1000:.1f}mm(<25)",
        )
        rec(
            "thinking 食指轻点下巴距离与手型辨识度",
            0.0 <= c_chin <= 0.018 and f_deg >= 75.0 and i_deg <= 30.0,
            f"index_chin={c_chin*1000:.1f}mm(<=18), fingers={f_deg:.1f}deg(>=75), index={i_deg:.1f}deg(<=30)",
        )

    # --- USDZ + manifest checks ---
    usdz_mb = usdz_path.stat().st_size / (1024 * 1024)
    metrics["usdz_mb"] = round(usdz_mb, 2)
    if route == "route1":
        rec("方案 1 USDZ 体积 <= 10 MB", usdz_mb <= 10.0, f"{usdz_mb:.2f} MB")

    stage = Usd.Stage.Open(str(usdz_path))
    rec("G-6 USDZ pxr 可打开", stage is not None, str(usdz_path.name))

    up_axis = stage.GetMetadata("upAxis")
    mpu = float(stage.GetMetadata("metersPerUnit") or 0.0)
    rec("USD 坐标系 (Y-up, 1.0 m)", up_axis == "Y" and abs(mpu - 1.0) < 1e-4, f"upAxis={up_axis}, mpu={mpu}")

    skels = [p for p in stage.Traverse() if p.GetTypeName() == "Skeleton"]
    anims = [p for p in stage.Traverse() if p.GetTypeName() == "SkelAnimation"]
    anim_ok = len(skels) == 1 and len(anims) == 1 and anims[0].GetName() == ac.TIMELINE_NAME
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    total_frames = int(manifest.get("totalFrames", 0))
    if anim_ok:
        targets = skels[0].GetRelationship("skel:animationSource").GetTargets()
        rots = anims[0].GetAttribute("rotations")
        times = [int(round(t)) for t in (rots.GetTimeSamples() if rots else [])]
        bw = anims[0].GetAttribute("blendShapeWeights")
        has_bw = bw is not None and bool(bw.GetTimeSamples())
        clips_ok = set(manifest.get("clips", {}).keys()) == set(gc.GLB_ACTION_NAMES)
        anim_ok = (
            targets == [anims[0].GetPath()]
            and times == list(range(1, total_frames + 1))
            and not has_bw
            and clips_ok
        )
    rec("G-2/G-6 USDZ 单时间线 actions 与清单一致", anim_ok, f"frames=1..{total_frames}, clips={len(manifest.get('clips', {}))}")

    # USDZ ARKit 52 names
    usd_bs: set[str] = set()
    for prim in stage.Traverse():
        if prim.GetTypeName() == "Mesh":
            attr = prim.GetAttribute("skel:blendShapes")
            if attr and attr.Get():
                usd_bs.update(str(x) for x in attr.Get())
    usd_missing = [n for n in arkit_names if n not in usd_bs]
    rec("G-1/G-6 USDZ ARKit 52 名称完整", len(usd_missing) == 0, f"found={len(usd_bs)}, missing={len(usd_missing)}")

    # USDZ zip internal texture integrity
    with zipfile.ZipFile(usdz_path, "r") as zf:
        z_entries = {info.filename: info.file_size for info in zf.infolist()}
    ref_assets: list[str] = []
    missing_assets: list[str] = []
    for prim in stage.Traverse():
        for attr in prim.GetAttributes():
            if attr.GetTypeName() != Sdf.ValueTypeNames.Asset:
                continue
            asset = attr.Get()
            if not asset or not asset.path:
                continue
            norm = asset.path.lstrip("./")
            ref_assets.append(norm)
            if norm not in z_entries or z_entries[norm] <= 0:
                missing_assets.append(norm)
    rec(
        "USDZ Zip 内部贴图 100% 完整",
        len(ref_assets) > 0 and len(missing_assets) == 0,
        f"referenced={len(set(ref_assets))}, missing={missing_assets}",
    )

    # Head/Neck bindTransform axis alignment vs Phase 1
    ref_axes = _phase1_head_neck_axes()
    axis_ok = True
    axis_dots = {}
    if skels and ref_axes:
        skel = UsdSkel.Skeleton(skels[0])
        joints = list(skel.GetJointsAttr().Get() or [])
        binds = list(skel.GetBindTransformsAttr().Get() or [])
        for jname, mat in zip(joints, binds):
            for suffix in ("Head", "Neck"):
                if jname.endswith(suffix) and suffix in ref_axes:
                    rot = np.array([[mat[r][c] for c in range(3)] for r in range(3)], dtype=np.float64)
                    rot /= np.maximum(np.linalg.norm(rot, axis=1, keepdims=True), 1e-8)
                    dot = float(np.min(np.sum(rot * ref_axes[suffix], axis=1)))
                    axis_dots[suffix] = round(dot, 4)
                    if dot <= 0.99:
                        axis_ok = False
    rec("Head/Neck 骨骼轴向与 Phase 1 对齐 (>0.99)", axis_ok and len(axis_dots) == 2, f"min_axis_dot={axis_dots}")

    # USDZ cat-ear joint hierarchy check
    usd_has_l_ear = False
    usd_has_r_ear = False
    if skels:
        skel = UsdSkel.Skeleton(skels[0])
        joints = [str(j) for j in (skel.GetJointsAttr().Get() or [])]
        usd_has_l_ear = any(j.endswith("/J_Bip_C_Head/J_Opt_L_CatEar") for j in joints)
        usd_has_r_ear = any(j.endswith("/J_Bip_C_Head/J_Opt_R_CatEar") for j in joints)
    rec(
        "USDZ 猫耳骨骼层次完整",
        usd_has_l_ear and usd_has_r_ear,
        f"L={usd_has_l_ear}, R={usd_has_r_ear}",
    )

    passed = all(ok for _, ok, _ in checks)
    return {"route": route, "passed": passed, "checks": checks, "metrics": metrics}


def _parse_existing_report(path: Path) -> tuple[dict[str, str], dict[str, list[str]]]:
    """Parse existing route summary rows and per-route detail sections so single-route runs preserve history."""
    if not path.is_file():
        return {}, {}
    text = path.read_text(encoding="utf-8")
    summary_rows: dict[str, str] = {}
    detail_sections: dict[str, list[str]] = {}
    current_route: str | None = None
    for line in text.splitlines():
        if line.startswith("| `") and " |" in line:
            route_name = line.split("`", 2)[1]
            summary_rows[route_name] = line
            continue
        if line.startswith("## ") and line.endswith(" 逐项检查"):
            current_route = line[len("## ") : -len(" 逐项检查")].strip()
            detail_sections[current_route] = [line]
            continue
        if current_route is not None:
            if line.startswith("## "):
                current_route = None
            else:
                detail_sections[current_route].append(line)
    for k in list(detail_sections.keys()):
        while detail_sections[k] and detail_sections[k][-1] == "":
            detail_sections[k].pop()
    return summary_rows, detail_sections


def _write_report(results: list[dict]) -> None:
    prev_summary, prev_details = _parse_existing_report(gc.REPORT_PATH)
    for r in results:
        m = r["metrics"]
        badge = "✅ PASS" if r["passed"] else "❌ FAIL"
        prev_summary[r["route"]] = (
            f"| `{r['route']}` | {m.get('total_tris', '-')} | {m.get('shape_keys', '-')} | "
            f"{m.get('usdz_mb', '-')} MB | {badge} |"
        )
        sec = [f"## {r['route']} 逐项检查", "", "| 检查项 | 结果 | 详情 |", "| :--- | :---: | :--- |"]
        for name, ok, detail in r["checks"]:
            sec.append(f"| {name} | {'✅' if ok else '❌'} | `{detail}` |")
        prev_details[r["route"]] = sec

    ordered_routes = [r for r in ("route1", "route2") if r in prev_summary or r in prev_details]
    for r in prev_summary:
        if r not in ordered_routes:
            ordered_routes.append(r)

    lines = [
        "# GLB A/B 候选模型硬门禁验证报告",
        "",
        "## 定量指标对比",
        "",
        "| 路线 | 总三角面 (<50k) | 形态键目标数 | USDZ 体积 | 门禁结果 |",
        "| :--- | ---: | ---: | ---: | :---: |",
    ]
    for rname in ordered_routes:
        if rname in prev_summary:
            lines.append(prev_summary[rname])

    for rname in ordered_routes:
        if rname in prev_details:
            lines.append("")
            lines.extend(prev_details[rname])

    gc.REPORT_PATH.parent.mkdir(parents=True, exist_ok=True)
    gc.REPORT_PATH.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"REPORT_WRITTEN {gc.REPORT_PATH}")


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="Validate GLB A/B routes")
    parser.add_argument("--route", choices=("route1", "route2", "all"), default="all")
    parser.add_argument("--blend", type=str, default=None)
    parser.add_argument("--usdz", type=str, default=None)
    args = parser.parse_args(argv)

    routes = ("route1", "route2") if args.route == "all" else (args.route,)
    blend_ov = Path(args.blend) if args.blend else None
    usdz_ov = Path(args.usdz) if args.usdz else None
    if (blend_ov or usdz_ov) and len(routes) > 1:
        routes = ("route1",)

    results = [validate_route(r, blend_ov, usdz_ov) for r in routes]
    if args.blend is None and args.usdz is None:
        _write_report(results)

    if not all(r["passed"] for r in results):
        raise SystemExit(1)
    print("GLB_AB_VALIDATION_OK")


if __name__ == "__main__":
    main()
