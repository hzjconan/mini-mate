# GLB A/B 候选模型硬门禁验证报告

## 定量指标对比

| 路线 | 总三角面 (<50k) | 形态键目标数 | USDZ 体积 | 门禁结果 |
| :--- | ---: | ---: | ---: | :---: |
| `route1` | 49614 | 52 | 5.56 MB | ✅ PASS |
| `route2` | 46780 | 124 | 10.57 MB | ✅ PASS |

## route1 逐项检查

| 检查项 | 结果 | 详情 |
| :--- | :---: | :--- |
| G-4 面数预算 (<50,000) | ✅ | `total_tris=49614` |
| G-1 Blend ARKit 52 名称 | ✅ | `missing=0, total_targets=52` |
| G-2 Blend 9 动作齐全 | ✅ | `missing=[]` |
| G-3 Head/Neck 骨骼存在 | ✅ | `bones=30` |
| G-5 贴图尺寸 <= 2048² | ✅ | `oversized=[]` |
| 蒙皮权重完整性 | ✅ | `unweighted=0, max_inf=4, sum_err=4.7e-08, head<0.59=0, cross_leg=0` |
| 卫衣下摆零手臂权重泄漏 (<=0.05) | ✅ | `max_hem_arm_w=0.0000` |
| 猫耳骨骼与发箍零泄漏 | ✅ | `bones_ok=True, L_verts=664, R_verts=695, headband_max_w=0.0000` |
| 方案 1 总面数预算 [48000, 50000) | ✅ | `total_tris=49614` |
| 方案 1 拆分边界 52 键零位移 (<1e-5 m) | ✅ | `boundary_verts=226, max_boundary_disp=0.00e+00m` |
| 方案 1 52 键零三角面翻转自交 | ✅ | `flipped={}` |
| 方案 1 52 键无死键且核心位移达标 | ✅ | `dead=0, blinkL=35.1mm, jaw=54.2mm, smile=11.9mm` |
| 方案 1 嘴部开合连续过渡无嘴角黑线与漏盘 | ✅ | `frames=1240, whiskers=0, covis_outer=0, rim_only=0, closed_leak=0, open_static_ok=True, max_float=8.82mm, max_dead=0, max_body_dead=0, ray_miss=0` |
| 9 动作多帧防穿模与下摆稳定 | ✅ | `shyCover=3.7mm(>=2), heart=126.2mm(>=15), wave=51.3mm(>=5), hemLift=0.0mm(<25)` |
| thinking 多帧防穿模与下摆稳定 | ✅ | `hand_face=13.9mm(>=2), hemLift=0.0mm(<25)` |
| thinking 食指轻点下巴距离与手型辨识度 | ✅ | `index_chin=10.4mm(<=18), fingers=100.3deg(>=75), index=6.9deg(<=30)` |
| 方案 1 USDZ 体积 <= 10 MB | ✅ | `5.56 MB` |
| G-6 USDZ pxr 可打开 | ✅ | `minimate_glb_route1.usdz` |
| USD 坐标系 (Y-up, 1.0 m) | ✅ | `upAxis=Y, mpu=1.0` |
| G-2/G-6 USDZ 单时间线 actions 与清单一致 | ✅ | `frames=1..388, clips=9` |
| G-1/G-6 USDZ ARKit 52 名称完整 | ✅ | `found=52, missing=0` |
| USDZ Zip 内部贴图 100% 完整 | ✅ | `referenced=9, missing=[]` |
| Head/Neck 骨骼轴向与 Phase 1 对齐 (>0.99) | ✅ | `min_axis_dot={'Neck': 0.9933, 'Head': 0.9991}` |
| USDZ 猫耳骨骼层次完整 | ✅ | `L=True, R=True` |

## route2 逐项检查

| 检查项 | 结果 | 详情 |
| :--- | :---: | :--- |
| G-4 面数预算 (<50,000) | ✅ | `total_tris=46780` |
| G-1 Blend ARKit 52 名称 | ✅ | `missing=0, total_targets=124` |
| G-2 Blend 8 动作齐全 | ✅ | `missing=[]` |
| G-3 Head/Neck 骨骼存在 | ✅ | `bones=25` |
| G-5 贴图尺寸 <= 2048² | ✅ | `oversized=[]` |
| 蒙皮权重完整性 | ✅ | `unweighted=0, max_inf=4, sum_err=4.5e-08, head<0.59=0, cross_leg=0` |
| 卫衣下摆零手臂权重泄漏 (<=0.05) | ✅ | `max_hem_arm_w=0.0000` |
| 方案 2 I-1 Face 拓扑不变性 | ✅ | `verts=4709, tris=8280, keys=125` |
| 方案 2 总面数区间 [44000, 50000) | ✅ | `total_tris=46780` |
| 方案 2 全 125 键坐标有限且后脑/耳零突出 | ✅ | `finite_125=True, back_y>0.04=0` |
| 方案 2 闭眼上睑覆盖且无虹膜穿透 | ✅ | `eyeBlinkLeft:drop=37.3mm,gap=-14.5mm; eyeBlinkRight:drop=37.3mm,gap=-14.6mm` |
| 8 动作多帧防穿模与下摆稳定 | ✅ | `shyCover=78.5mm(>=2), heart=126.2mm(>=15), wave=58.3mm(>=5), hemLift=0.0mm(<25)` |
| G-6 USDZ pxr 可打开 | ✅ | `minimate_glb_route2.usdz` |
| USD 坐标系 (Y-up, 1.0 m) | ✅ | `upAxis=Y, mpu=1.0` |
| G-2/G-6 USDZ 单时间线 actions 与清单一致 | ✅ | `frames=1..326, clips=8` |
| G-1/G-6 USDZ ARKit 52 名称完整 | ✅ | `found=124, missing=0` |
| USDZ Zip 内部贴图 100% 完整 | ✅ | `referenced=11, missing=[]` |
| Head/Neck 骨骼轴向与 Phase 1 对齐 (>0.99) | ✅ | `min_axis_dot={'Neck': 0.9933, 'Head': 0.9991}` |
