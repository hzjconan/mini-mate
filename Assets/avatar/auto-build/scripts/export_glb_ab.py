"""Export Route 1 and Route 2 GLB A/B blends to self-contained USDZ + actions.json.

Run:
    blender --background --factory-startup --python scripts/export_glb_ab.py -- [--route route1|route2|all]

Outputs (isolated in temporary staging, zero touch to out/textures/ or out/minimate_phase1.*):
    out/minimate_glb_route1.usdz
    out/minimate_glb_route1.actions.json
    out/minimate_glb_route2.usdz
    out/minimate_glb_route2.actions.json
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import bpy

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import avatar_common as ac  # noqa: E402
import glb_ab_common as gc  # noqa: E402

OPAQUE_MAT_TOKENS = (
    "Material_0",
    "FaceMaterial_R1",
    "MouthLine",
    "MouthCavity",
    "MouthTongue",
    "EyelidLash",
    "Face_00_SKIN",
    "MouthInner",
    "FaceMouth",
)


def _find_armature() -> bpy.types.Object:
    armatures = [o for o in bpy.context.scene.objects if o.type == "ARMATURE"]
    if len(armatures) != 1:
        raise SystemExit(f"期望恰好 1 个 Armature，实际 {len(armatures)} 个")
    return armatures[0]


def _reset_pose_and_shapekeys(armature: bpy.types.Object) -> None:
    for pb in armature.pose.bones:
        pb.rotation_mode = "QUATERNION"
        pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
        pb.location = (0.0, 0.0, 0.0)
        pb.scale = (1.0, 1.0, 1.0)
    for obj in bpy.context.scene.objects:
        if obj.type == "MESH" and obj.data.shape_keys:
            for kb in obj.data.shape_keys.key_blocks:
                kb.value = 0.0


def _collect_and_relativize_textures(stage_path: Path, search_roots: list[Path]) -> list[Path]:
    """Resolve both absolute and relative Sdf.AssetPath textures into stage_dir/textures/."""
    from pxr import Sdf, Usd

    stage = Usd.Stage.Open(str(stage_path))
    tex_dir = stage_path.parent / "textures"
    tex_dir.mkdir(parents=True, exist_ok=True)

    copied: dict[str, Path] = {}
    for prim in stage.Traverse():
        for attr in prim.GetAttributes():
            if attr.GetTypeName() != Sdf.ValueTypeNames.Asset:
                continue
            asset = attr.Get()
            if not asset or not asset.path:
                continue
            raw_path = asset.path
            # Ignore non-texture asset references if any
            ext = Path(raw_path).suffix.lower()
            if ext not in (".png", ".jpg", ".jpeg", ".webp", ".tga"):
                continue

            src: Path | None = None
            if os.path.isabs(raw_path) and Path(raw_path).is_file():
                src = Path(raw_path)
            else:
                # Search relative to stage dir and each temp action export dir
                for root in search_roots:
                    cand = (root / raw_path).resolve()
                    if cand.is_file():
                        src = cand
                        break
                    cand_base = (root / "textures" / Path(raw_path).name).resolve()
                    if cand_base.is_file():
                        src = cand_base
                        break
                if src is None:
                    cand_glb = gc.TEXTURE_DIR / Path(raw_path).name
                    if cand_glb.is_file():
                        src = cand_glb

            if src is None or not src.is_file():
                raise SystemExit(f"USD 贴图解析失败，找不到源文件：{raw_path}")

            fname = src.name
            dst = tex_dir / fname
            if fname not in copied:
                shutil.copyfile(src, dst)
                copied[fname] = dst
            attr.Set(Sdf.AssetPath(f"textures/{fname}"))

    stage.GetRootLayer().Save()
    return sorted(copied.values())


def _fix_usd_materials_and_cleanup(stage_path: Path) -> None:
    """Force opaque whitelist materials to opacity=1.0 and remove stray cameras/lights."""
    from pxr import Sdf, Usd

    stage = Usd.Stage.Open(str(stage_path))
    to_remove = []
    for prim in stage.Traverse():
        if prim.GetTypeName() in ("Camera", "DistantLight", "RectLight", "SphereLight", "DomeLight"):
            to_remove.append(prim.GetPath())
            continue
        if prim.GetTypeName() == "Shader":
            shader_id = prim.GetAttribute("info:id")
            if shader_id and shader_id.Get() == "UsdPreviewSurface":
                mat_path = str(prim.GetPath())
                if any(tok in mat_path for tok in OPAQUE_MAT_TOKENS):
                    op = prim.GetAttribute("inputs:opacity")
                    if op:
                        op.ClearConnections()
                        op.Set(1.0)
                    else:
                        prim.CreateAttribute("inputs:opacity", Sdf.ValueTypeNames.Float).Set(1.0)
                    ot = prim.GetAttribute("inputs:opacityThreshold")
                    if ot:
                        ot.Set(0.0)

    for path in to_remove:
        stage.RemovePrim(path)
    stage.GetRootLayer().Save()


def export_route(route: str) -> tuple[Path, Path]:
    blend_path = gc.WORK_DIR / f"minimate_glb_{route}.blend"
    if not blend_path.is_file():
        raise SystemExit(f"找不到上游构建文件：{blend_path}")

    bpy.ops.wm.open_mainfile(filepath=str(blend_path))

    # Remove any stray cameras or lights before export
    for obj in list(bpy.context.scene.objects):
        if obj.type in ("CAMERA", "LIGHT"):
            bpy.data.objects.remove(obj, do_unlink=True)

    armature = _find_armature()
    missing_actions = [tag for tag in gc.GLB_ACTION_NAMES if bpy.data.actions.get(tag) is None]
    if missing_actions:
        raise SystemExit(f"{blend_path.name} 缺少动作：{missing_actions}")

    with tempfile.TemporaryDirectory(prefix=f"glb-ab-{route}-") as tmp_str:
        tmp_dir = Path(tmp_str)
        actions_dir = tmp_dir / "actions"
        stage_dir = tmp_dir / "stage"
        actions_dir.mkdir(parents=True, exist_ok=True)
        stage_dir.mkdir(parents=True, exist_ok=True)

        exports: dict[str, str] = {}
        search_roots: list[Path] = [stage_dir, actions_dir, gc.TEXTURE_DIR]

        for tag in gc.GLB_ACTION_NAMES:
            action = bpy.data.actions[tag]
            _reset_pose_and_shapekeys(armature)
            armature.animation_data_create()
            armature.animation_data.action = action
            start_f = max(1, int(round(action.frame_range[0])))
            end_f = max(start_f + 1, int(round(action.frame_range[1])))
            bpy.context.scene.frame_start = start_f
            bpy.context.scene.frame_end = end_f
            bpy.context.scene.frame_set(start_f)

            act_subdir = actions_dir / tag
            act_subdir.mkdir(parents=True, exist_ok=True)
            search_roots.append(act_subdir)
            out_usdc = act_subdir / f"{tag}.usdc"
            ac.export_usd(str(out_usdc), animated=True)
            exports[tag] = str(out_usdc)

        stem = f"minimate_glb_{route}"
        merged_usdc = stage_dir / f"{stem}.usdc"
        ac.build_animation_timeline(exports, str(merged_usdc), action_names=gc.GLB_ACTION_NAMES)

        tex_files = _collect_and_relativize_textures(merged_usdc, search_roots)
        if not tex_files:
            raise SystemExit(f"{route} 导出后未收集到任何贴图")
        _fix_usd_materials_and_cleanup(merged_usdc)

        # Pack with usdzip inside stage_dir so relative paths stay clean
        staged_usdz = stage_dir / f"{stem}.usdz"
        tex_rel = sorted(
            f"textures/{p.name}"
            for p in (stage_dir / "textures").iterdir()
            if p.suffix.lower() in (".png", ".jpg", ".jpeg")
        )
        if not tex_rel:
            raise SystemExit(f"{route} stage/textures 目录为空")

        cmd = ["/usr/bin/usdzip", "-r", staged_usdz.name, merged_usdc.name, *tex_rel]
        res = subprocess.run(cmd, cwd=str(stage_dir), capture_output=True, text=True)
        if res.returncode != 0 or not staged_usdz.is_file():
            raise SystemExit(f"usdzip 打包失败 ({route})：{res.stderr or res.stdout}")

        staged_manifest = stage_dir / f"{stem}.actions.json"
        if not staged_manifest.is_file():
            raise SystemExit(f"缺少动作清单：{staged_manifest}")

        gc.OUT_DIR.mkdir(parents=True, exist_ok=True)
        final_usdz = gc.OUT_DIR / f"{stem}.usdz"
        final_manifest = gc.OUT_DIR / f"{stem}.actions.json"

        # Atomic copy into out/
        tmp_usdz = gc.OUT_DIR / f".{stem}.usdz.tmp"
        tmp_json = gc.OUT_DIR / f".{stem}.actions.json.tmp"
        shutil.copyfile(staged_usdz, tmp_usdz)
        shutil.copyfile(staged_manifest, tmp_json)
        tmp_usdz.replace(final_usdz)
        tmp_json.replace(final_manifest)

    size_mb = final_usdz.stat().st_size / (1024 * 1024)
    print(f"EXPORT_OK route={route} usdz={final_usdz.name} ({size_mb:.2f} MB) textures={len(tex_files)}")
    return final_usdz, final_manifest


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    parser = argparse.ArgumentParser(description="Export GLB A/B routes to USDZ")
    parser.add_argument("--route", choices=("route1", "route2", "all"), default="all")
    args = parser.parse_args(argv)

    routes = ("route1", "route2") if args.route == "all" else (args.route,)
    for r in routes:
        export_route(r)


if __name__ == "__main__":
    main()
