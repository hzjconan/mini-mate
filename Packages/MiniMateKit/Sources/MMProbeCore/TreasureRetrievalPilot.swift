import Foundation

enum RetrievalPilot {
  static func run(_ e: (any RetrievalEmbedding)?) throws -> [[Int]] {
    var result = Array(repeating: [Int](), count: e == nil ? 3 : 6)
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
      """.components(separatedBy: "\n").map { $0.components(separatedBy: "|") }
    func grams(_ s: String) -> Set<String> {
      Set(zip(s, s.dropFirst()).map { String($0.0) + String($0.1) })
    }
    func sim(_ a: String, _ b: String) -> Double {
      let x = grams(a)
      let y = grams(b)
      return Double(x.intersection(y).count) / Double(x.union(y).count)
    }
    func rank(_ s: [Double]) -> [Int] {
      s.indices.filter { s[$0] > 0 }.sorted { s[$0] == s[$1] ? $0 < $1 : s[$0] > s[$1] }
    }
    var cache = [String: [Double]]()
    func vec(_ s: String) throws -> [Double] {
      if let v = cache[s] { return v }
      guard let v = e?.vector(s) else { throw RetrievalError.vector }
      let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
      guard v.count == e?.dimension, n.isFinite, n > 0 else { throw RetrievalError.vector }
      cache[s] = v.map { $0 / n }
      return cache[s]!
    }
    for k in 3...6 {
      var z = Array(repeating: [0, 0], count: 6)
      var hit = [Int](repeating: 0, count: 6)
      for i in r.indices {
        let q =
          k == 6
          ? "地铁晚点了|想听音乐|电脑坏了|今天去图书馆|打篮球好累|帮忙查快递|想学弹吉他|新鞋真好看|我要睡觉了|你会唱歌吗|明天考试|手机快没电了".components(
            separatedBy: "|")[i] : r[i][k]
        let b = rank(r.map { sim(q, $0[0]) })
        let a = rank(r.map { row in (0...2).map { sim(q, row[$0]) }.max()! })
        let docs = r.map { grams($0[0]) }
        let avg = Double(docs.map { $0.count }.reduce(0, +)) / Double(r.count)
        let bm = rank(
          docs.map { x -> Double in
            var s = 0.0
            for g in x.intersection(grams(q)).sorted() {
              let n = Double(docs.filter { $0.contains(g) }.count)
              s += log(13 / (n + 0.5)) * 2.2 / (1 + 1.2 * (0.25 + 0.75 * Double(x.count) / avg))
            }
            return s
          })
        var lists = [b, a, bm]
        if e != nil {
          let v = try vec(q)
          let d = try r.map { row in
            try (0...2).map { j in zip(v, try vec(row[j])).reduce(0.0) { $0 + $1.0 * $1.1 } }
          }
          let c = rank(d.map { $0[0] })
          let m = rank(d.map { $0.max()! })
          var f = [Double](repeating: 0, count: r.count)
          for l in [a, m] {
            for (p, t) in l.prefix(5).enumerated() { f[t] += 1.0 / Double(61 + p) }
          }
          lists += [c, m, rank(f)]
        }
        for (j, l) in lists.enumerated() {
          if !l.isEmpty { hit[j] += 1 }
          if l.first == i { z[j][0] += 1 }
          if l.prefix(3).contains(i) { z[j][1] += 1 }
        }
      }
      for j in result.indices { result[j] += k == 6 ? [hit[j]] : z[j] }
    }
    return result
  }
}
