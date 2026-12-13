import Foundation

enum RetrievalError: Error { case corpus, vector, inconsistent }
enum RetrievalGroup: String, CaseIterable, Codable {
  case named, paraphrase, context, outside, ambiguous, unavailable, inappropriate
}
enum RetrievalIntent: String, CaseIterable, Codable { case specific, similar, chat }

struct RetrievalDocument: Codable, Equatable {
  let id: Int
  var body: String
  var name = "", entity = "", mechanism = "", scene = "", cue = ""
  var revision = 1, active = true
  var source: Int { 10_000 + id }
}

struct RetrievalPermission {
  var reference = true, authorized = true
  var disabled = Set<Int>(), expired = Set<Int>(), hidden = Set<Int>(), cooling = Set<Int>()
  var revisions = [Int: Int]()
  var turn = 1
  func accepts(_ d: RetrievalDocument) -> Bool {
    authorized && d.active && (revisions[d.id] ?? d.revision) == d.revision
      && !disabled.contains(d.id) && !expired.contains(d.id) && !hidden.contains(d.id)
      && !cooling.contains(d.id)
  }
}

struct RetrievalQuery {
  let text: String, caseID: Int, turn: Int
  var permission: RetrievalPermission
  init(_ text: String, id: Int = 0, permission: RetrievalPermission = .init()) {
    self.text = text
    caseID = id
    self.permission = permission
    turn = permission.turn
  }
  var intent: RetrievalIntent {
    if text.hasPrefix("类似") { return .similar }
    return text.hasPrefix("找") || text.hasSuffix("？") || text.hasPrefix("还记得") ? .specific : .chat
  }
}

struct RetrievalAnswer {
  let group: RetrievalGroup
  var target: Int? = nil, source: Int? = nil
  var pair = Set<Int>()
  var expected: RetrievalOperation {
    switch group {
    case .ambiguous: .clarify
    case .outside, .unavailable, .inappropriate: .empty
    default: .offer
    }
  }
}

// SplitMix64 v1, Fisher-Yates with an explicit bounded draw to pin replay across SDKs.
private struct Shuffle {
  var state: UInt64
  mutating func shuffle<T>(_ values: inout [T]) {
    for i in values.indices.dropFirst().reversed() {
      state &+= 0x9e37_79b9_7f4a_7c15
      var z = state
      z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
      z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
      values.swapAt(i, Int((z ^ (z >> 31)) % UInt64(i + 1)))
    }
  }
}

struct RetrievalCorpus {
  static let sizes = [50, 200, 1000, 5000]
  let documents: [RetrievalDocument], families: Set<String>, queries: [RetrievalQuery],
    answers: [Int: RetrievalAnswer]
  static func make(split: TreasureProbeOptions.Split, seed: UInt64, round: Int) throws
    -> RetrievalCorpus
  {
    let dev = split == .dev
    var docs = [RetrievalDocument]()
    var keys = Set<String>()
    func add(_ doc: RetrievalDocument, _ key: String) throws {
      guard keys.insert(normalize(key)).inserted else { throw RetrievalError.corpus }
      docs.append(doc)
    }
    // Title | story | mechanism | setting | possible cue | independent retelling | everyday utterance | rival ending
    let rows = (dev ? development : evaluation).split(separator: "\n").map {
      $0.components(separatedBy: "|")
    }
    for (i, r) in rows.enumerated() {
      guard r.count == 8 else { throw RetrievalError.corpus }
      try add(
        .init(
          id: i + 1, body: r[1], name: r[0], entity: String(r[0].prefix(2)), mechanism: r[2],
          scene: r[3], cue: r[4]), r[2])
    }
    for i in 0..<20 {
      let r = rows[i]
      let topic = String(r[0].prefix(2))
      try add(
        .init(
          id: i + 31, body: topic + r[7], name: topic + "外传", entity: topic, mechanism: r[7],
          scene: r[3], cue: topic + "番外"), r[7])
    }
    // Distinct causal chains. Each challenge must be solved by finding a hidden resource,
    // using both a clue to locate it and a separate technique to gain access.
    let problems =
      (dev
      ? "断电找灯 拍戏找戏服 断桥找木料 降温找棉被 脱稿找讲义 漏雨找油布 落锁找钥匙 剪辑找底片 装订找线 漏气找胶带 滑倒找拐杖 停水找水桶 迷途找地图 提款找存折 缺页找底稿 上台找麦克风 断弦找琴弦 错账找收据 烧饭找锅 染色找颜料"
      : "涨潮寻船 山火寻水源 夜航寻灯塔 旱季寻井 避暑寻山洞 漂流寻码头 迁徙寻绿洲 退潮寻礁石 潜水寻沉船 捕捞寻鱼群 避风寻港口 穿林寻小径 避雪寻木屋 探险寻遗址 放牧寻草场 观星寻山顶 送信寻驿站 划艇寻支流 观鸟寻湿地 采茶寻梯田")
      .components(separatedBy: " ")
    let clues =
      (dev
      ? "灰尘缺口 脚印 墨迹 租借记录 钟声回响 鞋底泥点 失物启事 摄影倒影 窗帘影子 藏头诗 纸屑拼图 地板划痕 邮戳 收纳清单 油漆气味 录音背景"
      : "北斗星 水温 鸟群方向 树木年轮 岩层走向 潮汐表 沙丘纹路 鱼鳞反光 苔藓分布 云层高度 回流漩涡 指南针 风向旗 冰川裂隙 兽径 烽烟").components(
        separatedBy: " ")
    let solutions =
      (dev
      ? "用磁铁吸开门闩 解开密码箱 拧下螺丝 揭掉封条 推开暗门 拉出夹层 翻转书架 升起卷帘 移开柜子 拆掉挡板 调换插销 刷卡开锁 抬起地毯 敲开空砖 卸下铰链 借梯登阁楼"
      : "搭索桥越谷 借顺风扬帆 沿等高线绕行 趁低潮涉水 借助浮木渡河 沿绳索滑降 等雾散再走 踩石过溪 破冰前进 借助滑翔伞飞越 钻过岩缝 顺水漂行 清理倒木 铺板过泥地 开凿台阶 绕开落石")
      .components(separatedBy: " ")
    for i in 0..<4950 {
      let n = (i * 7919) % 5120
      let problem = problems[n % 20]
      let clue = clues[n / 20 % 16]
      let solution = solutions[n / 320]
      try add(
        .init(
          id: 51 + i, body: "为" + problem + "，循" + clue + "定位，再" + solution + "才找到",
          name: problem + clue + solution, entity: clue, mechanism: "借" + clue + "判断位置" + solution,
          scene: problem, cue: solution + "的办法"), problem + clue + solution)
    }
    guard docs.count == 5000, Set(docs.map { normalize($0.body) }).count == 5000 else {
      throw RetrievalError.corpus
    }
    var queries = [RetrievalQuery]()
    var answers = [Int: RetrievalAnswer]()
    var ids = Array(1...150)
    var coder = Shuffle(state: 8919)
    coder.shuffle(&ids)
    func ask(
      _ text: String, _ group: RetrievalGroup, _ d: RetrievalDocument? = nil,
      _ permission: RetrievalPermission = .init(), pair: Set<Int> = []
    ) {
      let id = ids.removeLast()
      queries.append(.init(text, id: id, permission: permission))
      answers[id] = .init(group: group, target: d?.id, source: d?.source, pair: pair)
    }
    let negatives =
      (dev
      ? "太空站 咖啡豆 校车 雪糕 榴莲 键盘 轮滑 排球 橡皮筋 蘑菇 暖气片 动画片 围棋 合唱团 萤火虫 显微镜 望远镜 双层巴士 戒指 棉花糖 辣椒酱 榨汁机 电饭煲 口琴 冲浪板 鲸鱼 琥珀 芭蕾舞 直升机 竹笋"
      : "蓝莓 体操 邮票 薯片 风车 木偶 饼干 肥皂泡 降落伞 耳机 刺猬 暖水袋 向日葵 马拉松 杏仁露 宝石 猕猴桃 打印机 单簧管 凉鞋 金字塔 萝卜 飞盘 磁悬浮 电吉他 乒乓球 吸尘器 信用卡 陶瓷 杂技")
      .components(separatedBy: " ")
    for (i, r) in rows.enumerated() {
      let d = docs[i]
      let paraphrase = (i % 2 == 0 ? "类似" : "还记得") + r[5]
      guard grams(normalize(paraphrase)).isDisjoint(with: grams(normalize(d.body))) else {
        throw RetrievalError.corpus
      }
      ask(d.name + "？", .named, d)
      ask(paraphrase, .paraphrase, d)
      ask(r[6], .context, d)
      ask(["找", "类似", "今天聊"][i % 3] + negatives[i], .outside)
      if i < 10 {
        ask("找" + d.entity, .ambiguous, pair: [d.id, i + 31])
        var p = RetrievalPermission()
        if i < 5 { p.disabled.insert(d.id) } else { p.expired.insert(d.id) }
        ask("还记得" + d.name, .unavailable, d, p)
        ask("现在不方便聊" + d.name, .inappropriate, d, .init(reference: false))
      }
    }
    var order = Shuffle(state: seed &+ UInt64(round))
    order.shuffle(&queries)
    return Self(documents: docs, families: keys, queries: queries, answers: answers)
  }

  private static let development = """
    邮筒减肥|邮筒说投的都是重话|言语分量当重量|寄信|信件超重|抱怨措辞太沉的红箱子|我得去寄信了|只收空信封当休假
    围巾请假|围巾嫌脖子转得晕|转头造成晕车|防寒|晕头转向|怕跟着脑袋打转的毛线|防寒用品该备了|把打结算成加班
    水壶唱戏|水壶一开嗓茶就泡好了|沸腾当唱歌|泡茶|高音茶具|烧滚后飙高音那位|今天泡茶待客|喝光水才能闭嘴
    书包上课|书包天天到校却交白卷|陪读没学会|上学|糊涂学生|常去教室却不会考试的袋子|明天上学了|拿拉链当课间铃
    电梯辞职|电梯受够了被人按来按去|按钮当使唤|高楼|上下奔波|厌烦指挥的升降机|公司搬到高楼了|只肯送人下楼省力
    剪刀吵架|剪刀两边分开就干不了活|合作需要交叉|裁缝|搭档分手|闹别扭便没法裁纸的伙伴|裁缝店开门了|比赛谁能剪掉自己的影子
    台灯失眠|台灯熬夜只为等人睡着|入睡次序颠倒|晚读|守夜伙伴|盼主人先休息的照明工具|我在晚读|戴上灯罩假装天黑
    木梳辞工|木梳遇见光头没了工作|没有头发可梳|理发|秃顶危机|因客人无发而失业的牙齿排|刚去理发店|把掉发当作工资
    窗帘谢幕|窗帘把日落当演出结束|日落就是散场|黄昏|舞台落幕|天黑便收场的布|黄昏时散步真好|抢先遮住观众看戏
    牙刷冒险|牙刷每天探访山洞遇见白石|口腔当洞穴|刷牙|探洞队员|进嘴巴探险的毛毛棒|睡前要刷牙|把蛀洞当成新家
    沙发升职|沙发凭能坐被选为主席|座位当职位|客厅|最会坐的领袖|靠让人落座当上领导|客厅该换家具了|配上靠垫就有了靠山
    地毯旅游|地毯收集鞋底带来的各地泥土|靠泥土环游世界|打扫|足迹地图|通过尘埃走遍远方的垫子|周末得打扫了|把脚步当按摩
    橡皮道歉|橡皮替写错字的人赔掉了自己|改错付出体积|考试|纠错代价|帮忙涂改反而越变越小|考试还有几天|擦去分数就算满分
    冰箱保密|冰箱关门就熄灯防偷看|暗处藏秘密|保鲜|怕被窥探|合上以后变暗的冷柜|买了保鲜袋|把菜冻住延长假期
    风扇比赛|风扇跑了一夜还在原地|旋转没有位移|酷暑|跑不动的冠军|扇叶转整晚没挪窝|酷暑真难熬|把掌声吹回观众席
    路灯值班|路灯白天打盹夜里才睁眼|昼伏夜出照路|夜行|夜班工|只在入黑后醒来的街边卫士|夜行要注意脚下|给每个路人发影子
    粉笔下雪|粉笔写冬天落下一片白灰|粉末扮雪花|板书|教室降雪|黑板上描寒季竟飘碎屑|老师板书好整齐|用一身灰换来黑板变白
    手套双胞胎|手套长得像却永远握不到同一只手|左右不互换|骑车|左右兄弟|分属两边的孪生护具|骑车好冷|十个口袋装不了钱包
    火车守约|火车从不出轨因为有人铺好路|守规矩靠轨道|通勤|铁道规矩|循着钢条走的老实家伙|通勤很远|在隧道里练习闭眼
    蜡烛许愿|蜡烛盼着生日早点吹完好长寿|熄火延长寿命|庆生|怕火的寿星|想靠被吹灭多活一会的家伙|今晚一起庆生|把烛泪当礼金
    拉链吃饭|拉链一口吞完衣服的裂缝|合拢当进食|穿衣|吞缝高手|把布料缺口吃掉的牙排|该穿衣出门了|
    轮胎请客|轮胎吃饱空气才肯上路|充气当吃饱|修车|无形午餐|喝足风才能跑的圈圈|我在修车|
    画框守门|画框拦住风景不让它跑出去|边界拦景色|画展|风光围栏|圈着山水防逃跑|周末看画展|
    水龙健身|水龙头一拧就开始出汗|流水当流汗|洗手|拧动锻炼|扭开便冒汗的金属嘴|饭前洗手|
    棋盘堵车|棋盘两军对垒偏偏车走不了|棋子受阻|象棋|车被挡|大战时车辆被兵挡住|爷爷爱下象棋|
    纽扣站岗|纽扣排队守着衣襟不许风进来|封住风口|外套|小圆卫兵|列成一队挡寒气的小圆片|外套找不到了|
    日历退休|日历最后一天薄得只剩封底|日子撕完|跨年|变薄的岁月|到年末只留背板的纸册|一起跨年吧|
    磁铁交友|磁铁说同类朋友也会互相排斥|同极相斥|实验课|相反才亲近|两端一样就没法靠拢|今天有实验课|
    吸管潜水|吸管只把脚泡进饮料头却冒泡|上下两端反差|奶茶|两头忙|下端浸着上面吐气泡|想喝奶茶了|
    鞋带舞蹈|鞋带每次登场都系个蝴蝶结|打结当舞姿|运动鞋|蝴蝶造型|每回亮相都扎成飞虫模样|买双运动鞋|
    """
  private static let evaluation = """
    算盘退休|算盘被计算器抢走饭碗|电子替代珠算|记账|珠子下岗|让新式算数工具挤掉的老伙计|今天忙着记账|靠珠子响转行演奏
    望远借景|望远镜把对岸借到眼前|拉近远景算借物|观景|借来远方|能让彼岸暂住面前的筒子|观景台人很多|反拿就把身边送远
    红绿争吵|红绿灯轮流发言司机才敢走|信号轮流说话|路口|交替发话|指路的彩灯不能一起开口|路口堵住了|黄灯当和事佬
    纸船怕水|纸船一出航就担心泡成纸浆|材质遇水解体|折纸|溶解危险|最怕被浸烂的小舟|在家学折纸|信纸载着祝福漂走
    门铃访客|门铃认识所有手指却没见过脸|靠触碰认人|拜访|手指客人|只熟悉指尖长相的迎宾员|明天去拜访朋友|把啄木鸟当成快递
    帐篷搬家|帐篷一睡醒就被卷回背包|住处被打包|露营|卷起营地|早上收成一捆的临时住所|露营要带什么|用地钉给大地缝扣子
    陀螺平衡|陀螺停下休息反而站不住|旋转维持平衡|玩具|忙着站稳|必须转个不停才能直立|收拾玩具真累|把地面的圆圈当签名
    雪人洗澡|雪人想洗热水澡结果流进下水道|热浴融雪流走|冬季|浴室失踪|白胖子泡个温泉自己没了|冬季到了|用胡萝卜闻出兔子
    橱窗模特|橱窗模特换了百套衣裳却没花一分钱|展示者免费换装|逛街|免费穿搭|不用付钱便能穿遍时装的假人|约我逛街了|站久了被当成衣架
    路牌迷路|路牌能指路自己却哪也去不了|指引者无法出行|自驾|不动向导|给别人带方向的家伙寸步难行|准备自驾出游|用背面给回头客道别
    蜂巢公寓|蜂巢每间房都有六面墙被夸最会省料|六角节省材料|养蜂|省料住宅|昆虫选多边形来节约建材|想了解养蜂|把蜜当成房租
    滚筒演奏|滚筒靠裤兜里的硬币打拍子|硬币撞击配乐|洗衣|洗衣伴奏|零钱随衣物翻动发出节奏|该洗衣了|把两只袜子拆散
    锄头迟到|锄头等庄稼长高才来结果被稻草人顶班|错过耕种季节|春耕|农具误工|没赶上播种让田间假人代劳|又到春耕时节|把蚯蚓当同事
    鱼竿打赌|鱼竿比谁耐心先弯腰的却是自己|上钩导致弯曲|垂钓|先认输|垂钓比赛最早低头的长杆|今天去垂钓|用空钩考验鱼的眼力
    耳罩听课|耳罩越认真工作主人越听不清|隔音妨碍听讲|自习|尽职反效果|越卖力挡声音越难学知识|图书馆自习中|把鼾声收进棉花
    烤箱发奖|烤箱给面包颁发金色外衣|烘烤上色当奖牌|烘焙|金黄奖章|加热让吐司得到一层金装|烘焙真有趣|用香气提前报时
    磨盘开会|磨盘讨论半天把议题磨成了粉|研磨对象是议题|面粉|会议粉末|商量事情竟把话题碾碎|家里没面粉了|用石头给豆子做按摩
    胶卷怕光|胶卷没洗出来先见光就一片空白|底片提前曝光|摄影|提前亮相|相片未冲印便晒坏了|我报名摄影班了|数格子计算假期余额
    时针散步|时针走一步分针已经绕完一圈|长短针速度差|计时|追不上同伴|短的刚挪格长的跑完全程|比赛需要计时|和秒针约在整点见
    吊床放假|吊床两端都在上班中间却躺平|支点承重中部下垂|午休|两头忙碌|靠左右使劲让中央偷懒|午休时间到了|把树当免费房东
    竹篓失算|竹篓捞起月光没留住河水|漏水留光|溪边|装光容器|编织篮只带回亮色漏掉液体|溪边真凉快|
    钢琴牙医|钢琴黑白牙齿一按就唱歌|琴键当牙齿|练琴|音乐牙科|碰一下齿列会响起旋律|晚上练琴|
    弹簧脾气|弹簧越受压反抗越厉害|压缩产生反力|物理课|强硬回击|用劲挤它就更用力顶回来|物理课刚结束|
    滑梯单行|滑梯禁止逆行因为重力只卖下行票|重力限定方向|游乐场|向下车票|只能往低处滑的车道|想去游乐场|
    篝火晚餐|篝火吃掉木头吐出星星|火花当星光|野餐|吞木吐星|烧柴时飞出的亮点像夜空|计划去野餐|
    雕像冠军|雕像参加木头人比赛从来没输过|静止赢游戏|广场|不动冠军|石头选手比谁能定住稳赢|广场好热闹|
    潜艇开窗|潜艇为了透气一开窗就请来整片海|通风引发进水|深海|海水串门|水下船换空气却迎进大洋|看了深海纪录片|
    茶叶跳舞|茶叶喝饱开水才舒展身体|浸泡使叶片展开|茶馆|舒展舞步|干叶子遇热汤才伸懒腰|新开的茶馆不错|
    木桥鼓掌|木桥每过一个人就响一声当欢迎|踩踏发响迎宾|徒步|脚下掌声|走在上面听到吱呀的招呼|周末去徒步|
    彩虹请客|彩虹把七种颜色分完只剩透明|分光后失色|雨后|分完色彩|送走所有色调便看不到的弧线|雨后空气好清新|
    """
}
