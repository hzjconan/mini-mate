"""Cycles CPU A/B comparison renderer and unified review.html generator for Route 1 vs Route 2.

Run:
    blender --background --factory-startup --python scripts/render_glb_ab.py -- [--quick] [--route route1|route2|all] [--use-usdrecord]

Output:
    renders/glb-ab/route1/*
    renders/glb-ab/route2/*
    renders/glb-ab/review.html
"""

from __future__ import annotations

import argparse
import html
import json
import math
import subprocess
import sys
from pathlib import Path

import bpy
from mathutils import Vector

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import avatar_common as ac  # noqa: E402
import glb_ab_common as gc  # noqa: E402

ARKIT_SMOKE_CASES: list[tuple[str, str, dict[str, float]]] = [
    ("eyeBlinkLeft", "单眼眨眼 (eyeBlinkLeft)", {"eyeBlinkLeft": 1.0}),
    ("eyeBlinkBoth", "双眼闭眼 (eyeBlink L+R)", {"eyeBlinkLeft": 1.0, "eyeBlinkRight": 1.0}),
    ("jawOpen", "张嘴 (jawOpen)", {"jawOpen": 0.9}),
    ("mouthSmileBoth", "微笑 (mouthSmile L+R)", {"mouthSmileLeft": 0.95, "mouthSmileRight": 0.95}),
    ("mouthFrownBoth", "撇嘴 (mouthFrown L+R)", {"mouthFrownLeft": 0.95, "mouthFrownRight": 0.95}),
    ("mouthPucker", "嘟嘴 (mouthPucker)", {"mouthPucker": 0.95}),
    ("gazeLeft", "左看 (eyeLookOutL + InR)", {"eyeLookOutLeft": 0.9, "eyeLookInRight": 0.9}),
    ("browInnerUp", "内眉上扬 (browInnerUp)", {"browInnerUp": 0.95}),
    ("cheekPuff", "鼓腮 (cheekPuff)", {"cheekPuff": 0.95}),
]

QUICK_EMOTIONS = ("happy", "sad", "surprised", "playful")


def _ensure_camera(name: str = "ABCamera") -> bpy.types.Object:
    cam = bpy.data.objects.get(name)
    if cam is None:
        cdata = bpy.data.cameras.new(name)
        cam = bpy.data.objects.new(name, cdata)
        bpy.context.scene.collection.objects.link(cam)
    bpy.context.scene.camera = cam
    return cam


def _render_ortho(
    cam: bpy.types.Object,
    target: tuple[float, float, float],
    offset: tuple[float, float, float],
    ortho_scale: float,
    res_x: int,
    res_y: int,
    out_path: Path,
) -> None:
    scene = bpy.context.scene
    cam.data.type = "ORTHO"
    cam.data.ortho_scale = ortho_scale
    cam.data.clip_start = 0.05
    cam.data.clip_end = 50.0
    t = Vector(target)
    cam.location = t + Vector(offset)
    cam.rotation_euler = (t - cam.location).normalized().to_track_quat("-Z", "Y").to_euler()
    scene.render.resolution_x = res_x
    scene.render.resolution_y = res_y
    out_path.parent.mkdir(parents=True, exist_ok=True)
    scene.render.filepath = str(out_path.resolve())
    bpy.ops.render.render(write_still=True)


def _reset_face_and_pose(armature: bpy.types.Object | None, face: bpy.types.Object | None) -> None:
    if armature is not None:
        if armature.animation_data:
            armature.animation_data.action = None
        for pb in armature.pose.bones:
            pb.rotation_mode = "QUATERNION"
            pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
            pb.location = (0.0, 0.0, 0.0)
            pb.scale = (1.0, 1.0, 1.0)
    if face is not None and face.data.shape_keys:
        for kb in face.data.shape_keys.key_blocks:
            kb.value = 0.0


def _apply_weights(face: bpy.types.Object, weights: dict[str, float]) -> None:
    if not face.data.shape_keys:
        return
    kbs = face.data.shape_keys.key_blocks
    for kb in kbs:
        kb.value = 0.0
    for name, val in weights.items():
        if name in kbs:
            kbs[name].value = float(val)


def _render_usd_preview(route: str, out_dir: Path, samples: int, use_usdrecord: bool) -> None:
    usdz_path = gc.OUT_DIR / f"minimate_glb_{route}.usdz"
    if not usdz_path.is_file():
        raise SystemExit(f"找不到待预览的 USDZ：{usdz_path}")

    if use_usdrecord:
        for suffix in ("front", "back", "face34"):
            out_png = out_dir / f"usd_preview_{suffix}.png"
            cmd = ["/usr/bin/usdrecord", "--imageWidth", "512", str(usdz_path), str(out_png)]
            res = subprocess.run(cmd, capture_output=True, text=True)
            if res.returncode != 0:
                raise SystemExit(f"usdrecord 失败 ({route}/{suffix}): {res.stderr or res.stdout}")
        return

    # Sandbox-safe USDZ PBR round-trip preview via wm.usd_import + Cycles CPU
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.wm.usd_import(filepath=str(usdz_path))
    scene = bpy.context.scene
    gc.setup_cycles_studio(scene, samples=samples, exposure=-0.35)
    cam = _ensure_camera()

    # Compute imported bounding box
    min_z, max_z = 1e9, -1e9
    for obj in scene.objects:
        if obj.type == "MESH":
            for c in obj.bound_box:
                w = obj.matrix_world @ Vector(c)
                min_z = min(min_z, w.z)
                max_z = max(max_z, w.z)
    h = max(0.2, max_z - min_z)
    cz = 0.5 * (min_z + max_z)

    _render_ortho(cam, (0.0, 0.0, cz), (0.0, -3.0, 0.0), h * 1.18, 512, 640, out_dir / "usd_preview_front.png")
    _render_ortho(cam, (0.0, 0.0, cz), (0.0, 3.0, 0.0), h * 1.18, 512, 640, out_dir / "usd_preview_back.png")
    _render_ortho(
        cam,
        (0.0, -0.04, min_z + h * 0.66),
        (1.3, -2.2, 0.15),
        h * 0.44,
        512,
        512,
        out_dir / "usd_preview_face34.png",
    )
    print(f"USD_PREVIEW_OK route={route}")


def render_route(route: str, quick: bool, use_usdrecord: bool) -> None:
    blend_path = gc.WORK_DIR / f"minimate_glb_{route}.blend"
    if not blend_path.is_file():
        raise SystemExit(f"找不到待渲染的 blend 文件：{blend_path}")

    out_dir = gc.RENDER_DIR / route
    out_dir.mkdir(parents=True, exist_ok=True)
    samples = 12 if quick else 20

    bpy.ops.wm.open_mainfile(filepath=str(blend_path))
    scene = bpy.context.scene
    gc.setup_cycles_studio(scene, samples=samples, exposure=-0.35)
    cam = _ensure_camera()

    armature = next((o for o in scene.objects if o.type == "ARMATURE"), None)
    face = bpy.data.objects.get("Face")
    _reset_face_and_pose(armature, face)

    # 1. Three views
    _render_ortho(cam, (0.0, 0.0, 0.585), (0.0, -3.0, 0.0), 1.32, 512, 640, out_dir / "model_front.png")
    _render_ortho(cam, (0.0, 0.0, 0.585), (3.0, 0.0, 0.0), 1.32, 512, 640, out_dir / "model_side.png")
    _render_ortho(cam, (0.0, 0.0, 0.585), (0.0, 3.0, 0.0), 1.32, 512, 640, out_dir / "model_back.png")

    # 2. Closeups (front face, head+ears+ahoge, 3/4 seam check)
    _render_ortho(cam, (0.0, -0.06, 0.76), (0.0, -2.5, 0.0), 0.42, 640, 640, out_dir / "face_closeup.png")
    _render_ortho(cam, (0.0, -0.02, 0.86), (0.0, -2.8, 0.0), 0.72, 640, 640, out_dir / "head_closeup.png")
    _render_ortho(cam, (0.0, -0.04, 0.76), (1.4, -2.1, 0.12), 0.46, 640, 640, out_dir / "face_three_quarter.png")

    # 3. App 8 Expression Presets (from expression-presets.json)
    presets = gc.load_expression_presets()
    emo_names = list(QUICK_EMOTIONS) if quick else list(presets.keys())
    emo_imgs = []
    for emo in emo_names:
        _reset_face_and_pose(armature, face)
        if face is not None:
            _apply_weights(face, presets[emo])
        p = out_dir / "expressions" / f"{emo}.png"
        _render_ortho(cam, (0.0, -0.06, 0.755), (0.0, -2.5, 0.0), 0.40, 384, 384, p)
        emo_imgs.append(gc.read_image_rgb_u8(p))
    gc.write_rgb_png(out_dir / "expression_grid.png", gc.compose_grid(emo_imgs, cols=4))

    if not quick:
        # 4. 9 ARKit Smoke Sliders
        smoke_imgs = []
        for key, _label, weights in ARKIT_SMOKE_CASES:
            _reset_face_and_pose(armature, face)
            if face is not None:
                _apply_weights(face, weights)
            p = out_dir / "arkit_smoke" / f"{key}.png"
            _render_ortho(cam, (0.0, -0.06, 0.755), (0.0, -2.5, 0.0), 0.40, 384, 384, p)
            smoke_imgs.append(gc.read_image_rgb_u8(p))
        gc.write_rgb_png(out_dir / "arkit_smoke_grid.png", gc.compose_grid(smoke_imgs, cols=3))

        # 5. 9 Actions Contact Sheet (start / peak / return = 3 frames per action)
        act_imgs = []
        if armature is not None:
            armature.animation_data_create()
            for tag in gc.GLB_ACTION_NAMES:
                action = bpy.data.actions.get(tag)
                if action is None:
                    continue
                _reset_face_and_pose(armature, face)
                armature.animation_data.action = action
                f0, f1 = int(round(action.frame_range[0])), int(round(action.frame_range[1]))
                kf = [f0, int(round(0.5 * (f0 + f1))), int(round(f0 + 0.75 * (f1 - f0)))]
                for idx, fr in enumerate(kf):
                    scene.frame_set(fr)
                    p = out_dir / "actions" / f"{tag}_{idx}.png"
                    _render_ortho(cam, (0.0, 0.0, 0.585), (0.35, -3.0, 0.15), 1.36, 320, 384, p)
                    act_imgs.append(gc.read_image_rgb_u8(p))

            # Dedicated high-res thinking closeups (resting ω mouth, peak frame 30)
            think_act = bpy.data.actions.get("thinking")
            if think_act is not None:
                _reset_face_and_pose(armature, face)
                armature.animation_data.action = think_act
                f0, f1 = int(round(think_act.frame_range[0])), int(round(think_act.frame_range[1]))
                peak_fr = min(max(30, f0), f1)
                scene.frame_set(peak_fr)
                _render_ortho(cam, (0.0, -0.04, 0.68), (0.0, -2.6, 0.0), 0.68, 640, 640, out_dir / "thinking_closeup_front.png")
                _render_ortho(cam, (-0.02, -0.04, 0.68), (-1.2, -2.2, 0.12), 0.68, 640, 640, out_dir / "thinking_closeup_34.png")
        if act_imgs:
            gc.write_rgb_png(out_dir / "actions_contact_sheet.png", gc.compose_grid(act_imgs, cols=3))

        # 5b. Route 1 mouth open/close continuous transition closeup grid (4 emotions × 6 audio levels)
        if route == "route1":
            mt_rows = (
                ("neutral", {}),
                ("gentle", {"mouthSmileLeft": 0.5, "mouthSmileRight": 0.5}),
                ("happy", {"mouthSmileLeft": 0.8, "mouthSmileRight": 0.8, "cheekSquintLeft": 0.4, "cheekSquintRight": 0.4}),
                ("sad", {"mouthFrownLeft": 0.6, "mouthFrownRight": 0.6}),
            )
            mt_levels = (0.00, 0.04, 0.08, 0.12, 0.25, 0.60)
            mt_imgs = []
            prev_samples = scene.cycles.samples
            try:
                scene.cycles.samples = 12
                for emo_tag, base_w in mt_rows:
                    for lvl in mt_levels:
                        _reset_face_and_pose(armature, face)
                        if face is not None:
                            w = dict(base_w)
                            w["jawOpen"] = lvl * 0.80
                            w["mouthFunnel"] = lvl * 0.35
                            _apply_weights(face, w)
                        p = out_dir / "mouth_transition" / f"{emo_tag}_{int(round(lvl * 100)):03d}.png"
                        _render_ortho(cam, (0.0, -0.06, 0.725), (0.0, -2.5, 0.0), 0.22, 256, 256, p)
                        mt_imgs.append(gc.read_image_rgb_u8(p))
            finally:
                scene.cycles.samples = prev_samples
            gc.write_rgb_png(out_dir / "mouth_transition_grid.png", gc.compose_grid(mt_imgs, cols=6))

    # 6. USDZ PBR round-trip preview
    _render_usd_preview(route, out_dir, samples=samples, use_usdrecord=use_usdrecord)
    print(f"RENDER_ROUTE_OK route={route} quick={quick}")


def _read_usdz_size_mb(path: Path) -> str:
    return f"{path.stat().st_size / (1024 * 1024):.2f} MB" if path.is_file() else "-"


def _parse_report_metrics() -> dict[str, dict[str, str]]:
    """Dynamically parse triangle counts, shape keys, and gate badges from validation reports."""
    import re

    info: dict[str, dict[str, str]] = {
        "phase1": {"tris": "-", "keys": "124（含 52 ARKit）", "mb": _read_usdz_size_mb(gc.OUT_DIR / "minimate_phase1.usdz"), "gate": "PASS"},
        "route1": {"tris": "-", "keys": "-", "mb": _read_usdz_size_mb(gc.OUT_DIR / "minimate_glb_route1.usdz"), "gate": "-"},
        "route2": {"tris": "-", "keys": "-", "mb": _read_usdz_size_mb(gc.OUT_DIR / "minimate_glb_route2.usdz"), "gate": "-"},
    }
    p1_rep = gc.ROOT / "reports" / "validation-phase1.md"
    if p1_rep.is_file():
        m = re.search(r"triangles\s*=\s*([0-9,]+)", p1_rep.read_text(encoding="utf-8"))
        if not m:
            raise SystemExit(f"无法从 {p1_rep} 解析 Phase 1 三角面数")
        info["phase1"]["tris"] = f"{int(m.group(1).replace(',', '')):,}"
    if gc.REPORT_PATH.is_file():
        text = gc.REPORT_PATH.read_text(encoding="utf-8")
        for r in ("route1", "route2"):
            m = re.search(rf"\|\s*`{r}`\s*\|\s*([^|]+)\|\s*([^|]+)\|\s*([^|]+)\|\s*([^|]+)\|", text)
            if m:
                info[r]["tris"] = f"{int(m.group(1).strip()):,}"
                info[r]["keys"] = m.group(2).strip()
                info[r]["mb"] = m.group(3).strip()
                info[r]["gate"] = m.group(4).strip()
    return info


def generate_review_html(quick: bool) -> Path:
    presets = gc.load_expression_presets()
    emo_names = list(QUICK_EMOTIONS) if quick else list(presets.keys())
    m = _parse_report_metrics()

    emo_rows = []
    for emo in emo_names:
        w_desc = ", ".join(f"{k}:{v:g}" for k, v in presets[emo].items()) or "neutral (0)"
        emo_rows.append(
            f"""<div class="pair-card">
  <div class="pair-title"><b>{html.escape(emo)}</b> <span>{html.escape(w_desc)}</span></div>
  <div class="pair-grid">
    <figure><img src="route1/expressions/{emo}.png" alt="r1 {emo}"><figcaption>方案 1（原装脸）</figcaption></figure>
    <figure><img src="route2/expressions/{emo}.png" alt="r2 {emo}"><figcaption>方案 2（VRoid 变形脸）</figcaption></figure>
  </div>
</div>"""
        )

    mouth_transition_figure = ""
    if not quick:
        mouth_transition_figure = """
<figure style="margin-top:14px"><img src="route1/mouth_transition_grid.png" alt="r1 mouth transition"><figcaption>方案 1：口型开合连续过渡特写（行：neutral / gentle / happy / sad；列：level 0.00 / 0.04 / 0.08 / 0.12 / 0.25 / 0.60）</figcaption></figure>"""

    smoke_section = ""
    if not quick:
        smoke_cards = []
        for key, label, _w in ARKIT_SMOKE_CASES:
            smoke_cards.append(
                f"""<div class="pair-card">
  <div class="pair-title"><b>{html.escape(label)}</b></div>
  <div class="pair-grid">
    <figure><img src="route1/arkit_smoke/{key}.png" alt="r1 {key}"><figcaption>方案 1</figcaption></figure>
    <figure><img src="route2/arkit_smoke/{key}.png" alt="r2 {key}"><figcaption>方案 2</figcaption></figure>
  </div>
</div>"""
            )
        smoke_section = f"""
<section>
<h2>5. 9 个关键 ARKit 滑杆极限对比（眨眼 / 张嘴 / 微笑 / 眼神 / 眉毛 / 鼓腮）</h2>
<div class="pairs-2col">
{''.join(smoke_cards)}
</div>
</section>"""

    actions_section = ""
    if not quick:
        actions_section = """
<section>
<h2>6. 9 动作抽帧对比（起 / 峰 / 回）与 thinking 特写</h2>
<div class="grid-2" style="margin-bottom:12px">
  <figure><img src="route1/thinking_closeup_front.png" alt="r1 thinking front"><figcaption>方案 1：thinking 正面特写（静息 ω 嘴形 + 食指点下巴）</figcaption></figure>
  <figure><img src="route1/thinking_closeup_34.png" alt="r1 thinking 3/4"><figcaption>方案 1：thinking 3/4 侧特写（指尖间隙与握拳手型）</figcaption></figure>
</div>
<div class="grid-2">
  <figure><img src="route1/actions_contact_sheet.png" alt="r1 actions"><figcaption>方案 1：9 动作抽帧总览</figcaption></figure>
  <figure><img src="route2/actions_contact_sheet.png" alt="r2 actions"><figcaption>方案 2：8 动作抽帧总览（006 基线）</figcaption></figure>
</div>
</section>"""

    page = f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>小瓜 GLB A/B 双方案对比审核 · 方案 1 vs 方案 2</title>
<style>
  :root {{ color-scheme: light; --ink: #1f2430; --muted: #5b6475; --line: #d9dee8; --bg: #f6f8fc; --card: #ffffff; --accent: #3d56b2; }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; font: 14px/1.55 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; color: var(--ink); background: var(--bg); }}
  main {{ max-width: 1360px; margin: 0 auto; padding: 28px 20px 80px; }}
  h1 {{ font-size: 24px; margin: 0 0 8px; }}
  h2 {{ font-size: 18px; margin: 30px 0 12px; padding-bottom: 6px; border-bottom: 1px solid var(--line); }}
  p {{ color: var(--muted); margin: 6px 0 12px; }}
  table {{ width: 100%; border-collapse: collapse; background: var(--card); border: 1px solid var(--line); border-radius: 10px; overflow: hidden; }}
  th, td {{ padding: 9px 12px; border-bottom: 1px solid var(--line); text-align: left; font-size: 13px; }}
  th {{ background: #eef2fa; font-weight: 600; }}
  .grid-4 {{ display: grid; grid-template-columns: repeat(4, 1fr); gap: 12px; }}
  .grid-3 {{ display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; }}
  .grid-2 {{ display: grid; grid-template-columns: repeat(2, 1fr); gap: 12px; }}
  .pairs-2col {{ display: grid; grid-template-columns: repeat(2, 1fr); gap: 14px; }}
  figure {{ margin: 0; background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 8px; }}
  figure img {{ width: 100%; display: block; border-radius: 6px; background: #eceff5; }}
  figcaption {{ color: var(--muted); font-size: 12px; padding-top: 6px; text-align: center; }}
  .pair-card {{ background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 10px; }}
  .pair-title {{ font-size: 13px; margin-bottom: 8px; display: flex; justify-content: space-between; gap: 8px; flex-wrap: wrap; }}
  .pair-title span {{ color: var(--muted); font-size: 11px; }}
  .pair-grid {{ display: grid; grid-template-columns: 1fr 1fr; gap: 8px; }}
  .note {{ background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 14px 16px; }}
  code {{ background: #edf1f8; padding: 2px 6px; border-radius: 4px; font-size: 12px; }}
  .checklist {{ display: grid; grid-template-columns: repeat(2, 1fr); gap: 8px 16px; list-style: none; padding: 0; }}
  .checklist li {{ background: var(--card); border: 1px solid var(--line); border-radius: 8px; padding: 8px 10px; }}
</style>
</head>
<body>
<main>
<h1>小瓜 GLB A/B 双方案对比审核 · 方案 1（整模原装脸）vs 方案 2（保脸换件）</h1>
<p>基于 <code>mini-mate-avatar-lite.glb</code> 并行产出两套均通过 M1 全部硬门禁（52 ARKit / 8 动作 / &lt;50k 面 / ≤2048² 贴图 / Head&amp;Neck 轴向对齐）的候选 USDZ。所有渲染均为 Cycles CPU 统一中性棚拍灯光。</p>

<section>
<h2>1. 定量指标与路线特征总表</h2>
<table>
  <thead>
    <tr><th>维度</th><th>Phase 1 旧版（VRoid 改造）</th><th>方案 1（GLB 整模原装脸）</th><th>方案 2（GLB 外壳 + VRoid 变形脸）</th></tr>
  </thead>
  <tbody>
    <tr><td>总三角面（门禁 &lt;50,000）</td><td>{m['phase1']['tris']}</td><td><b>{m['route1']['tris']}</b>（无损拆前脸）</td><td><b>{m['route2']['tris']}</b>（Body + Face 8,280）</td></tr>
    <tr><td>形态键目标数（门禁 52 ARKit）</td><td>{m['phase1']['keys']}</td><td><b>{m['route1']['keys']}</b>（程序化网格形变）</td><td><b>{m['route2']['keys']}</b>（原生 VRoid 完整 52 ARKit）</td></tr>
    <tr><td>候选 USDZ 体积</td><td>{m['phase1']['mb']}</td><td><b>{m['route1']['mb']}</b></td><td><b>{m['route2']['mb']}</b></td></tr>
    <tr><td>硬门禁结果</td><td>{m['phase1']['gate']}</td><td><b>{m['route1']['gate']}</b></td><td><b>{m['route2']['gate']}</b></td></tr>
    <tr><td>核心优势</td><td>原管线已真机验证</td><td>外观 95% 原画级、零接缝、最像手办</td><td>真实眼皮眨眼/独立虹膜/立体口腔张嘴</td></tr>
    <tr><td>主要取舍</td><td>脸型/刘海/鞋型偏成人</td><td>无独立口腔与舌头，张嘴为脸皮凹陷拉伸</td><td>脸部笔触偏 3D 模型感，需审检 3/4 接缝</td></tr>
  </tbody>
</table>
</section>

<section>
<h2>2. 三视图四列并排对比（原画参考 | Phase 1 旧版 | 方案 1 | 方案 2）</h2>
<div class="grid-4">
  <figure><img src="../../../reference/three-view.jpg" alt="ref front"><figcaption>原画参考 three-view.jpg（正面）</figcaption></figure>
  <figure><img src="../phase1/model_front.png" alt="p1 front"><figcaption>Phase 1 旧版 · 正面</figcaption></figure>
  <figure><img src="route1/model_front.png" alt="r1 front"><figcaption>方案 1 · 正面</figcaption></figure>
  <figure><img src="route2/model_front.png" alt="r2 front"><figcaption>方案 2 · 正面</figcaption></figure>
</div>
<div class="grid-4" style="margin-top:12px">
  <figure><img src="../../../reference/three-view.jpg" alt="ref side"><figcaption>原画参考 three-view.jpg（侧面）</figcaption></figure>
  <figure><img src="../phase1/model_side.png" alt="p1 side"><figcaption>Phase 1 旧版 · 侧面</figcaption></figure>
  <figure><img src="route1/model_side.png" alt="r1 side"><figcaption>方案 1 · 侧面</figcaption></figure>
  <figure><img src="route2/model_side.png" alt="r2 side"><figcaption>方案 2 · 侧面</figcaption></figure>
</div>
<div class="grid-4" style="margin-top:12px">
  <figure><img src="../../../reference/three-view.jpg" alt="ref back"><figcaption>原画参考 three-view.jpg（背面）</figcaption></figure>
  <figure><img src="../phase1/model_back.png" alt="p1 back"><figcaption>Phase 1 旧版 · 背面</figcaption></figure>
  <figure><img src="route1/model_back.png" alt="r1 back"><figcaption>方案 1 · 背面</figcaption></figure>
  <figure><img src="route2/model_back.png" alt="r2 back"><figcaption>方案 2 · 背面</figcaption></figure>
</div>
</section>

<section>
<h2>3. 脸部特写与 3/4 接缝审核</h2>
<div class="grid-3">
  <figure><img src="route1/face_closeup.png" alt="r1 face"><figcaption>方案 1 · 正面脸特写</figcaption></figure>
  <figure><img src="route1/head_closeup.png" alt="r1 head"><figcaption>方案 1 · 头部与猫耳/呆毛</figcaption></figure>
  <figure><img src="route1/face_three_quarter.png" alt="r1 3/4"><figcaption>方案 1 · 3/4 视角</figcaption></figure>
</div>
<div class="grid-3" style="margin-top:12px">
  <figure><img src="route2/face_closeup.png" alt="r2 face"><figcaption>方案 2 · 正面脸特写</figcaption></figure>
  <figure><img src="route2/head_closeup.png" alt="r2 head"><figcaption>方案 2 · 头部与猫耳/呆毛</figcaption></figure>
  <figure><img src="route2/face_three_quarter.png" alt="r2 3/4"><figcaption>方案 2 · 3/4 视角（重点看颊/刘海/下巴接缝）</figcaption></figure>
</div>
</section>

<section>
<h2>4. App 真实 8 情绪预设并排对比（直读 expression-presets.json）</h2>
<figure style="margin-bottom:14px"><img src="../../../reference/expression-sheet.jpg" alt="ref expr"><figcaption>原画表情参考 expression-sheet.jpg</figcaption></figure>
<div class="pairs-2col">
{''.join(emo_rows)}
</div>{mouth_transition_figure}
</section>
{smoke_section}
{actions_section}

<section>
<h2>7. USDZ PBR 回读预览与 Quick Look 命令</h2>
<div class="grid-3">
  <figure><img src="route1/usd_preview_front.png" alt="r1 usd front"><figcaption>方案 1 USDZ 正面</figcaption></figure>
  <figure><img src="route1/usd_preview_back.png" alt="r1 usd back"><figcaption>方案 1 USDZ 背面</figcaption></figure>
  <figure><img src="route1/usd_preview_face34.png" alt="r1 usd 3/4"><figcaption>方案 1 USDZ 脸部 3/4</figcaption></figure>
</div>
<div class="grid-3" style="margin-top:12px">
  <figure><img src="route2/usd_preview_front.png" alt="r2 usd front"><figcaption>方案 2 USDZ 正面</figcaption></figure>
  <figure><img src="route2/usd_preview_back.png" alt="r2 usd back"><figcaption>方案 2 USDZ 背面</figcaption></figure>
  <figure><img src="route2/usd_preview_face34.png" alt="r2 usd 3/4"><figcaption>方案 2 USDZ 脸部 3/4</figcaption></figure>
</div>
<div class="note" style="margin-top:12px">
  <p>在终端中按需 360° 旋转查看成品 USDZ（Quick Look 只看静态外形，不驱动表情与动作）：</p>
  <p><code>qlmanage -p Assets/avatar/auto-build/out/minimate_glb_route1.usdz</code></p>
  <p><code>qlmanage -p Assets/avatar/auto-build/out/minimate_glb_route2.usdz</code></p>
  <p>硬门禁详细报告：<a href="../../reports/validation-glb-ab.md">reports/validation-glb-ab.md</a></p>
</div>
</section>

<section>
<h2>8. 本地评审记录（仅保存在浏览器）</h2>
<ul class="checklist">
  <li><label><input type="checkbox" id="c1"> 方案 1 静置颜值与原画一致度满意</label></li>
  <li><label><input type="checkbox" id="c2"> 方案 1 眨眼 / 微笑 / 张嘴表现可接受</label></li>
  <li><label><input type="checkbox" id="c3"> 方案 2 脸型 / 肤色 / 刘海接缝自然</label></li>
  <li><label><input type="checkbox" id="c4"> 方案 2 表情与眼神表现力显著更优</label></li>
  <li><label><input type="checkbox" id="c5"> 8 动作无明显穿模或拉扯</label></li>
  <li><label><input type="checkbox" id="c6"> 已确定下一阶段接入 App 的胜出路线</label></li>
</ul>
</section>
</main>
<script>
document.querySelectorAll('input[type=checkbox]').forEach(el => {{
  const k = 'minimate_glb_ab_' + el.id;
  el.checked = localStorage.getItem(k) === '1';
  el.addEventListener('change', () => localStorage.setItem(k, el.checked ? '1' : '0'));
}});
</script>
</body>
</html>
"""
    out_html = gc.RENDER_DIR / "review.html"
    out_html.parent.mkdir(parents=True, exist_ok=True)
    out_html.write_text(page, encoding="utf-8")
    print(f"REVIEW_HTML_WRITTEN {out_html}")
    return out_html


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="Render GLB A/B comparison & review.html")
    parser.add_argument("--quick", action="store_true", help="Fast preview pass (fewer samples & emotions)")
    parser.add_argument("--route", choices=("route1", "route2", "all"), default="all")
    parser.add_argument("--use-usdrecord", action="store_true", help="Use macOS usdrecord instead of Cycles USD import")
    args = parser.parse_args(argv)

    routes = ("route1", "route2") if args.route == "all" else (args.route,)
    for r in routes:
        render_route(r, quick=args.quick, use_usdrecord=args.use_usdrecord)
    generate_review_html(quick=args.quick)


if __name__ == "__main__":
    main()
