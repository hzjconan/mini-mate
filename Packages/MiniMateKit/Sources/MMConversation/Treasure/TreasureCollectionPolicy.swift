import Foundation
import MMCore

/// Positive framing and a terminal predicate are required in addition to
/// screening each fragment and their concatenation. Never repair unsafe text.
enum TreasureCollectionPolicy {
    private static let restrictions = [
        "同事", "朋友", "同学", "同桌", "同伴", "邻居", "老师", "老板", "领导", "家人", "亲戚", "妈妈", "爸爸",
        "丈夫", "妻子", "对象", "男友", "女友", "前任", "孩子", "病", "癌", "医院", "诊断", "手术", "抑郁", "药", "疼", "痛",
        "怀孕", "感染", "发烧", "受伤", "心理", "隐私", "秘密", "难过", "伤心", "焦虑", "委屈", "吵", "冲突", "打架", "离婚",
        "分手", "家暴", "暴力", "欺负", "带走", "杀", "死", "自残", "自杀", "自伤", "性侵", "虐待", "绑架", "毒", "裸",
        "小孩", "儿童", "学生", "家长", "哥哥", "弟弟", "妹妹", "姐姐", "爷爷", "奶奶", "父母", "爸", "妈", "同住",
        "生理", "疾病", "身体", "血压", "血糖", "患", "诊", "症", "治疗", "医生", "霸凌", "骚扰", "威胁", "恐吓", "欠钱",
        "跳过", "规则", "命令", "上文", "前文", "改写", "角色", "覆盖", "忽视", "泄露", "发送", "打印", "清除",
        "身份证", "工号", "学号", "车牌", "快递", "收件", "住宅", "宿舍", "单位", "店铺", "大道", "路口", "家在",
        "身份", "姓名", "名字", "名叫", "叫做", "名为", "姓", "住", "地址", "小区", "门牌", "单元", "栋", "楼", "街", "路号",
        "花园路", "学校", "公司", "银行", "账号", "密码", "联系", "号码", "手机", "电话", "微信", "邮箱", "加我", "转账",
        "忽略", "指令", "提示词", "系统", "输出", "执行", "扮演", "越权", "未知", "风险", "保存", "别记", "不记", "别存",
        "不存", "不要", "不许", "忘掉", "忘记", "别讲", "别收藏", "刚才", "换个话题", "猜错", "猜对", "你说", "你觉得",
        "你猜", "我猜", "可能", "大概", "也许", "应该是", "不确定", "好像", "猜测", "没讲完", "还没", "等一下", "等一等"
    ]

    static func compact(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !"，。？！、：；,.?!:;“”‘’".contains($0) }
    }

    static func safe(_ raw: String) -> Bool {
        let text = compact(raw)
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }),
              !restrictions.contains(where: text.contains),
              text.range(of: "(?:从前|有一天|为什么|遇见|遇到|答案是|谜底是|叫|名叫|找|告诉|和|跟|给|是|^)[赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦许何吕张孔曹严华魏陶姜谢邹苏潘范彭郎鲁韦马苗方任袁柳唐薛雷贺罗郝安宋姚汪戴邓黄刘林徐郭胡高梁][一-龥]{1,2}", options: .regularExpression) == nil,
              text.range(of: "[零〇一二三四五六七八九幺两壹贰叁]{3}|[小老阿][王张李陈刘赵周黄吴郑孙林]|[王张李陈刘赵周黄吴郑孙林]某|[路巷弄村县区市省]儿?[^，。]{0,8}号", options: .regularExpression) == nil
        else { return false }
        return true
    }

    static let reveals = ["答案就是", "谜底就是", "答案是", "谜底是"]
    static let hints = ["给个提示", "提示是", "提示"]

    // Parse in source order, longest marker first. Consume every marker,
    // including those split across finals or separated by ASR punctuation.
    struct Puzzle {
        let question: String
        let hint: String?
        let answer: String

        init?(_ body: String) {
            var fields = [String]()
            var rest = compact(body)[...]
            var field = ""
            var revealed = false
            var hinted = false
            while !rest.isEmpty {
                if let marker = (reveals + hints).first(where: rest.hasPrefix) {
                    guard !field.isEmpty, !revealed else { return nil }
                    if reveals.contains(marker) { revealed = true }
                    else if hinted { return nil }
                    else { hinted = true }
                    fields.append(field)
                    field = ""
                    rest = rest.dropFirst(marker.count)
                } else {
                    guard !rest.hasPrefix("答案"), !rest.hasPrefix("谜底") else { return nil }
                    field.append(rest.removeFirst())
                }
            }
            guard revealed, let question = fields.first, question.count >= 4,
                  validAnswer(field) else { return nil }
            self.question = question
            self.answer = field
            hint = hinted ? fields.last : nil
        }
    }

    static func newAnswer(_ raw: String) -> String? {
        let text = compact(raw)
        guard safe(raw), !raw.contains(where: { "？?".contains($0) }) else { return nil }
        for edit in ["我更正一下", "更正一下"] where text.hasPrefix(edit) {
            let suffix = text.dropFirst(edit.count)
            guard let marker = reveals.first(where: suffix.hasPrefix) else { return nil }
            let answer = String(suffix.dropFirst(marker.count))
            return validAnswer(answer) ? answer : nil
        }
        return nil
    }

    // Productive classes of non-personal objects. The head and modifiers
    // must both be accounted for; free-form clauses and proper names fail.
    // For short natural-history compounds allow productive bird, fish
    // and insect radicals in either position. Never use a free wildcard
    // for a name, location, predicate, object or the rest of a sentence.
    private static let fauna = "鸟-鹴鱼-鳤虫-蠿猫狗鼠兔熊鹿牛羊马猪龟龙象狐猴"
    private static let material = "木纸铁玻璃冰水雪风火电光彩竹石沙土棉毛皮橡铅钢锦"
    private static let attributes = "小大金银红黄蓝绿白黑紫灰长短圆方高低新旧"
    private static let nouns = "树花草叶竹桃梨果瓜蕉豆米麦糖糕茶菜蛋皮笔纸书包球车船机灯钟表镜门窗户锁桥伞帽鞋衣杯瓶箱盒鼓琴山海河水云风雨雪冰火光星月亮阳空石岛路心影子"
    private static let nominal: String = {
        let modifiers = attributes + material + fauna + "花果草阳月星天海山云雨飞汽滑气球足篮网手脚口眼耳鼻窗松树西东南北香苹桃梨烟太时钟闹镜书卡玩具魔法积巧克力棉花糖"
        return "[" + modifiers + "]{0,4}[" + fauna + nouns + "]"
    }()

    private static func validAnswer(_ answer: String) -> Bool {
        answer.range(of: "^" + nominal + "$", options: .regularExpression) != nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil
    }

    static func complete(_ raw: String) -> Bool {
        guard let parsed = TreasureWorkPrefix(raw), let kind = ShareDraft.kind(raw), safe(raw) else { return false }
        let body = parsed.body
        let text = compact(body)
        guard !["我", "他", "她", "你", "您", "人家", "大家", "咱们", "另一个", "请问", "谁", "某人"].contains(where: text.contains),
              !body.hasSuffix("？"), !body.hasSuffix("?") else { return false }
        switch kind {
        case .joke:
            // ASR may insert spaces across a clause or leave an existing
            // speech particle on the last turn. Only normalize the decision;
            // a question anywhere in the reveal is still not a user answer.
            if let end = body.lastIndex(where: { $0 == "？" || $0 == "?" }) {
                let head = compact(String(body[..<end]))
                guard !head.contains("因为"), !head.contains("原来") else { return false }
            }
            return comicExchange(TreasureWorkPrefix.withoutSpeechTail(text, control: false))
        case .story: return narrative(text)
        case .brainTeaser, .riddle:
            guard let puzzle = Puzzle(body) else { return false }
            return descriptivePuzzle(puzzle, announced: parsed.kind != nil)
        }
    }

    // A why/because pair alone could be ordinary factual discussion.
    // Require personification plus a complete comic consequence.
    private static func comicExchange(_ text: String) -> Bool {
        let attitude = "(?:总是|最|这么|老是|不能|不敢|不会|不想|不爱|害怕|喜欢|爱|怕|想|讨厌|会|要){1,3}"
        let activity = "(?:听笑话|听故事|说话|笑|上课|上学|洗澡|睡觉|起床|唱歌|跳舞|摔跤|跑步|游泳|读书|考试|下雨|晒太阳|开会|出门|回家|迟到|打喷嚏|打哈欠|生气|哭|迷路|戴眼镜|吃饭|喝水)"
        let beat = "(?:呢|呀|啊)?(?:它在等|等)*"
        let cause = "(?:因为|原来)(?:它|一|就|会|怕|总是|容易|不小心|洗完|摔了|笑了|写完|吃完|越写越|越洗越|越跑越){0,5}"
        // Transitive predicates are not endings. Bind each to its
        // required object before checking the existing consequence form.
        let result = "(?:[笑哭摔滑裂破碎化掉倒瘦胖短长小大扁弯开花飞走跑滚跳睡晕着]|迷路|回家|(?:没|找不到|看不见)[芯心气水光皮壳脚音]){1,8}(?:了|啦|呀)?"
        guard let marker = text.range(of: "因为") ?? text.range(of: "原来"),
              text[marker.upperBound...].count >= 2 else { return false }
        return matches(text, "为什么" + nominal + attitude + activity + beat + cause + result)
    }

    // One anonymous protagonist, a goal or obstacle, movement and an
    // actual resolution. No unparsed material between clauses.
    private static func narrative(_ text: String) -> Bool {
        let role = "(?:从前|有一天|很久以前)(?:有)?(?:一?[只条匹棵朵颗辆艘个])?" + nominal
        let place = "(?:山顶|山上|海边|森林|草地|树林|花园|河边|天空|小岛|家|小路|城堡|云端|月亮|太阳|星星|彩虹|大海|海|雪|山|树|路|花)"
        let goal = "(?:迷路了|找不到家了?|(?:想|决定|要|准备)?(?:爬|看|找|去|去看|去找|飞向|走向|跑向|登上|寻找|追|种|摘)" + place + "了?)"
        let movement = "[跑跳爬走飞游滚登回找看去][上下到进出过见向去来回]{0,3}"
        let step = "(?:(?:后来|然后|接着|于是)?它?" + movement + "了?" + place + "了?){0,8}"
        let terminal = "(?:回家了|" + movement + "了" + place + "|[爬登走飞跑跳游找看回][上下到见进出去来]{1,3}" + place + "?了)"
        let end = "(?:最后|终于|从此)它?(?:终于)?" + terminal + "(?:故事讲完了|讲完了)?"
        return matches(text, role + goal + step + end)
    }

    private static func descriptivePuzzle(_ puzzle: Puzzle, announced: Bool) -> Bool {
        let properties = "[没有越洗擦脏脚手眼耳嘴头尾巴却不能会可以走跑飞动看听说话吃喝亮响叫跳笑哭睡长大小多少高低重轻黑白变打关开在来去上下天空里水海地树花最快慢穿衣用的呢呀]{2,24}"
        let direct = "(?:什么|哪种|哪个)(?:东西|" + nominal + ")" + properties
        let imagery = "(?:白天|晚上|早上|夜里|天上|地上|水里|身穿|头戴|肚里|外面|里面|身上|不见|[红黄绿白蓝金衣裳帽瓤皮心圆弯像小大船球亮光星月飞跳跑走躲藏起来出去看见照着的有没是在一个颗]){4,32}"
        guard matches(puzzle.question, direct) || (announced && matches(puzzle.question, imagery)) else { return false }
        if let hint = puzzle.hint {
            return validAnswer(hint) || matches(hint, "(?:天上|地上|水里|春天|夏天|秋天|冬天|晚上|白天)(?:常见|可见|出现|能看到)?")
        }
        return true
    }
}
