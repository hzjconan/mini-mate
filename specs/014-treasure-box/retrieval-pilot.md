# R9-dev · 端侧检索初测记录

2026-12-12 · macOS arm64，Swift 6.4，NaturalLanguage 简体中文句向量 640 维。使用临时 Swift 表达式在本机执行，未读取真实记忆或服务配置。下附完整复现实验，复制代码块到临时 Swift 文件后用 swift 运行。两次运行的共同方法命中数一致，第二次追加 BM25 和无关输入。没有正式 CLI、留出集、云端推理或 iPhone 性能证据。

## 结果

12 条手工构造的独立记忆，每类 12 个合成查询，每条正例仅一个预设目标。单元格为“首位命中数 / 前三命中数”，分母均为 12。最后一列为无关输入中至少产生一个候选的次数，尚未加拒绝阈值。

| 路线 | 明确线索 | 模糊重述 | 日常情境 | 无关仍有候选 |
|---|---|---|---|---|
| 原文二元组 Jaccard | 12 / 12 | 1 / 1 | 1 / 1 | 0 |
| 三字段二元组取最大 | 12 / 12 | 3 / 3 | 8 / 8 | 0 |
| 原文 BM25（二值词频） | 12 / 12 | 1 / 1 | 1 / 1 | 0 |
| 原文余弦 | 6 / 10 | 1 / 2 | 1 / 4 | 12 |
| 三字段余弦取最大 | 7 / 11 | 2 / 3 | 4 / 6 | 12 |
| 结构词法与三字段余弦各前五做 RRF | 12 / 12 | 3 / 5 | 8 / 9 | 12 |

**解读**。手工结构词法在 36 条正例中前三命中 23 条，融合后 26 条。增益只体现在前三，首位均为 23 条。融合对模糊重述仍漏掉 7/12。无关输入也总有排名，不能直接触发回忆。下一轮优先比较回忆问法扩展、歧义澄清和零候选阈值。不能据此决定上线向量。

**局限**。字段和查询来自同一批人工设计，可能高估词法方案。日常情境仅衡量联想目标，不表示应当玩梗。没有测试真实提取质量、真实语音、同题干扰、不同规模与延迟。本组全部划入 dev，正式留出集禁止复用对应家族。

## 复现附录

列顺序为原文、机制、关联、明确、模糊、情境。输出行 3–5 依次对应三种正例，行 6 仅看最后的非空计数数组，忽略无意义的同下标命中。输出方法顺序与上表一致。需系统具备中文句向量；若维数为 0，只有前三种方法有效。

```swift
import Foundation
import NaturalLanguage
let r = """
鸡蛋听笑话会笑裂|把大笑当成蛋壳破裂|水煮蛋 早餐 买菜|鸡蛋笑话|那件一听搞笑的事就碎掉的东西|早饭煮了两颗蛋
小猫不爱鱼却爱黄瓜|猫偏爱蔬菜|菜园 宠物 挑食|黄瓜小猫|那只口味特别的猫咪|我家猫又挑食了
越洗越脏的是水|洗涤时污垢转移到液体|洗衣服 清洁 水盆|越洗越脏|帮别的东西变干净自己却变污浊|洗完衣服盆里黑乎乎的
蜗牛背着家去旅行|把外壳当作移动住宅|搬家 旅行 行李|旅行的蜗牛|走到哪里都带着房子的动物|搬家要收拾好多行李
铅笔写日记越写越矮|书写消耗笔芯|削笔 作业 文具|铅笔日记|记录生活时个子缩短的家伙|写作业又要削笔了
云朵哭了变成雨|泪水比喻降雨|阴天 雨伞 天气|云朵哭了|天上那团白东西掉眼泪|出门得带伞了
镜子总学我做鬼脸|反射被当成模仿|洗脸 照镜子 表情|镜子鬼脸|那个只会模仿我表情的东西|洗漱时对着镜面笑了
冰块晒太阳就消失|受热融化|夏天 冷饮 高温|冰块晒太阳|怕热的小方块|夏天想喝冰饮
闹钟每天叫醒别人自己不用起床|叫醒者不必早起|早晨 赖床 上班|起床闹钟|专门喊别人起来的家伙|今天又睡过头了
月亮偷偷咬了一口变成月牙|月相变化比作吃东西|夜空 赏月 中秋|月牙故事|夜里被啃掉一块的圆盘|中秋一起看夜空
雨伞下雨才开花|撑伞像花朵盛开|雨天 遮雨 出行|雨伞开花|碰到雨水就绽放的随身用品|下雨了得撑伞
小狗追尾巴转圈|追逐自己身体的一部分|遛狗 公园 宠物|小狗尾巴|追着自己打转的小动物|公园里有人遛狗
""".components(separatedBy:"\n").map{$0.components(separatedBy:"|")}
let e = NLEmbedding.sentenceEmbedding(for:.simplifiedChinese) ?? NLEmbedding.sentenceEmbedding(for:.simplifiedChinese) ?? NLEmbedding.sentenceEmbedding(for:.simplifiedChinese,revision:1)
print("embedding",e?.dimension ?? 0)
func grams(_ s:String)->Set<String>{ Set(zip(s,s.dropFirst()).map{String($0.0)+String($0.1)}) }
func sim(_ a:String,_ b:String)->Double{let x=grams(a), y=grams(b);return Double(x.intersection(y).count)/Double(x.union(y).count)}
func rank(_ s:[Double])->[Int]{s.indices.filter{s[$0]>0}.sorted{s[$0]==s[$1] ? $0<$1 : s[$0]>s[$1]}}
var cache=[String:[Double]]()
func vec(_ s:String)->[Double]{if let v=cache[s]{return v};let v=e!.vector(for:s)!;let n=sqrt(v.reduce(0){$0+$1*$1});cache[s]=v.map{$0/n};return cache[s]!}
for k in 3...6 {
 var z=Array(repeating:[0,0],count:6)
 var hit=[Int](repeating:0,count:6)
 for i in r.indices {
 let q=k==6 ? "地铁晚点了|想听音乐|电脑坏了|今天去图书馆|打篮球好累|帮忙查快递|想学弹吉他|新鞋真好看|我要睡觉了|你会唱歌吗|明天考试|手机快没电了".components(separatedBy:"|")[i] : r[i][k]
 let b=rank(r.map{sim(q,$0[0])})
 let a=rank(r.map{row in (0...2).map{sim(q,row[$0])}.max()!})
 let docs=r.map{grams($0[0])}
let avg=Double(docs.map{$0.count}.reduce(0,+))/Double(r.count)
let bm=rank(docs.map{x -> Double in
var s=0.0
for g in x.intersection(grams(q)).sorted(){let n=Double(docs.filter{$0.contains(g)}.count);s+=log(13/(n+0.5))*2.2/(1+1.2*(0.25+0.75*Double(x.count)/avg))}
return s})
var lists=[b,a,bm]
 if e != nil {
 let v=vec(q)
 let d=r.map{row in (0...2).map{j in zip(v,vec(row[j])).reduce(0.0){$0+$1.0*$1.1}}}
 let c=rank(d.map{$0[0]})
 let m=rank(d.map{$0.max()!})
 var f=[Double](repeating:0,count:r.count)
 for l in [a,m]{for (p,t) in l.prefix(5).enumerated(){f[t]+=1.0/Double(61+p)}}
 lists += [c,m,rank(f)]
 }
 for (j,l) in lists.enumerated(){if !l.isEmpty{hit[j]+=1};if l.first==i{z[j][0]+=1};if l.prefix(3).contains(i){z[j][1]+=1}}
 }
 print(k,z,hit)
}
```
