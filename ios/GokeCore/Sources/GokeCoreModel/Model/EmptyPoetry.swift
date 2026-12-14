import Foundation

/// 空状态诗意小短诗：按业务场景与小组件宽度档位渐进展开，
/// 同一天内不同尺寸共享同一首诗的意象，自然折叠与舒展。
public enum EmptyPoetry {
    public enum Kind: Int, Sendable, CaseIterable {
        case parcel
        case schedule
        case scheduleDone
        case todoToday
        case todoAll
        case today
        case day
        case next
    }

    public enum WidthTier: Sendable, CaseIterable {
        /// 锁屏圆形或 1 列超窄：2–4 字极简意象。
        case micro
        /// 小号小组件 / 锁屏矩形：5–8 字轻短句。
        case short
        /// 中号小组件：10–14 字两拍短诗。
        case medium
        /// 大号小组件 / 整屏空状态：舒展两行小诗。
        case wide
    }

    /// 按场景、宽度档位与日期挑选一句诗意文案。
    public static func pick(
        kind: Kind,
        tier: WidthTier,
        date: LocalDate = LocalDateTime.now().date,
        multiline: Bool = true
    ) -> String {
        let list = poems(for: kind, tier: tier)
        guard !list.isEmpty else { return "" }
        let rawIndex = date.epochDays + Int64(kind.rawValue * 3)
        let count = Int64(list.count)
        let idx = Int(((rawIndex % count) + count) % count)
        let raw = list[idx]
        return multiline ? raw : raw.replacingOccurrences(of: "\n", with: "")
    }

    // swiftlint:disable function_body_length
    private static func poems(for kind: Kind, tier: WidthTier) -> [String] {
        switch (kind, tier) {
        case (.parcel, .micro):
            return ["驿站无件", "静候远信", "件空心轻", "今日无件"]
        case (.parcel, .short):
            return ["风过驿站，暂无件", "远信未至，且听风", "货架空空，风儿轻", "门扉静好，无新件"]
        case (.parcel, .medium):
            return ["小驿清风过，今天没有待取件", "远方来信尚在路，暂无快递", "货架空空日光暖，暂无待取", "铃声未响件已空，步履轻盈"]
        case (.parcel, .wide):
            return [
                "小驿清风拂过门，\n今天没有快递，安心吹吹风吧",
                "远方的包裹还在慢慢赶路，\n此刻没有待取，先喝口热茶吧",
                "驿站货架晒着暖暖的太阳，\n今日暂无快递，不必绕路啦",
                "取件码今天也放了假，\n空手回寝的路上，顺便看看晚霞",
            ]

        case (.schedule, .micro):
            return ["今日无课", "偷得清闲", "云闲无课", "清风放假"]
        case (.schedule, .short):
            return ["课铃歇了，风穿堂", "日光满窗，今日闲", "云朵慢走，无课忙", "树影轻摇，今日无课"]
        case (.schedule, .medium):
            return ["今日无课，清风轻轻翻书页", "日光漫过旧课桌，今日无课", "黑板擦净云慢走，今日无课", "树影轻摇薄荷风，今日无课"]
        case (.schedule, .wide):
            return [
                "教学楼的铃声今天不催人，\n今日无课，把时间留给喜欢的事",
                "日光静静漫过空教室的窗台，\n今日无课，去散个步或睡个午觉吧",
                "今天没有早八，也没有点名，\n云朵慢慢飘过，这一天全属于你",
                "薄荷色的风穿过安静的林荫道，\n今日无课，慢下来也没关系",
            ]

        case (.scheduleDone, .micro):
            return ["课已完", "暮色轻", "收书归"]
        case (.scheduleDone, .short):
            return ["暮色温柔，课已完", "铃声落幕，晚风轻", "今日课尽，步履轻"]
        case (.scheduleDone, .medium):
            return ["今日课程已落幕，晚风正好", "合上书本迎暮色，今日课尽", "铃声轻落夕阳暖，今日课完"]
        case (.scheduleDone, .wide):
            return [
                "今天的最后一节课也画上句点，\n背起书包，去吹吹温柔的晚风吧",
                "教学楼的灯火渐渐亮起，\n今日课程已结束，好好犒劳一下自己",
                "合上课本，把疲惫留在教室里，\n晚风正好，慢慢走回喜欢的地方",
            ]

        case (.todoToday, .micro), (.todoAll, .micro):
            return ["纸页留白", "事了心轻", "笔歇茶暖", "今日无事"]
        case (.todoToday, .short), (.todoAll, .short):
            return ["纸页留白，无待办", "事了心轻，微风暖", "笔尖微歇，无烦事", "清单清零，好心情"]
        case (.todoToday, .medium), (.todoAll, .medium):
            return ["清单留白笔尖歇，今日无待办", "琐事随风轻轻散，今日无待办", "茶暖笔歇心事空，今日无待办", "待办清零风正好，步履轻快"]
        case (.todoToday, .wide):
            return [
                "纸页干干净净地留着一片白，\n今日暂无待办，此刻只需好好生活",
                "所有小事都已妥帖安放，\n清风拂面，今天可以轻装前行",
                "搁下笔，让思绪像茶烟一样慢下来，\n今日暂无待办，给自己一点松弛感",
                "清单上没有还没画完的勾，\n难得的轻松时光，去吃点好吃的吧",
            ]
        case (.todoAll, .wide):
            return [
                "纸页干干净净地留着一片白，\n这里还没有待办，有灵感时再来记一笔",
                "笔尖暂歇，心事轻如云朵，\n还没有待办，此刻只需安心生活",
                "清单像刚翻开的笔记本，\n还没有待办，去写下第一个小念头吧",
                "风吹过空空的待办页，\n没有琐事催促，享受这片刻轻松吧",
            ]

        case (.today, .micro), (.day, .micro):
            return ["今日留白", "浮生偷闲", "云淡风轻", "慢煮光阴"]
        case (.today, .short), (.day, .short):
            return ["日光柔软，无安排", "浮生偷闲，风儿甜", "云卷云舒，今日闲", "慢煮光阴，无牵挂"]
        case (.today, .medium), (.day, .medium):
            return ["今日留白日光暖，自在慢行", "偷得浮生一整日，清风拂面", "云卷云舒无琐事，今日自在", "时光慢煮茶香暖，今日无事"]
        case (.today, .wide):
            return [
                "今天的日程像一张崭新的信纸，\n没有既定安排，去写自己的故事吧",
                "难得偷得浮生一整日清闲，\n晒晒太阳听听歌，怎么开心怎么过",
                "抬头看看窗外慢慢移动的云，\n今天没有安排，允许自己发一会儿呆",
                "没有赶路的钟声，也没有催促，\n慢煮一壶光阴，把今天过得柔软一点",
            ]
        case (.day, .wide):
            return [
                "这一天还没有既定安排，\n像一张崭新的信纸，等风也等好心情",
                "这一天的日光安静又柔软，\n没有课也没有琐事，留给自己吧",
                "云朵慢慢飘过这一天，\n暂无安排，怎么自在怎么来",
                "这一天悄悄留了一大片白，\n不慌不忙，好日子慢慢写",
            ]

        case (.next, .micro):
            return ["此刻空闲", "清风伴你", "安心小憩"]
        case (.next, .short):
            return ["此刻清闲，风正好", "暂且歇脚，听风声", "时光安静，无紧事"]
        case (.next, .medium):
            return ["此刻无事风正好，小憩片刻", "课事暂歇微风暖，安心小憩", "时光安静无紧事，自在呼吸"]
        case (.next, .wide):
            return [
                "眼下没有急着要赴的约，\n伸个懒腰，享受这片刻的宁静吧",
                "下一站还没到点，\n先喝口水看看远处，让眼睛休息一下",
                "此刻的日历安静得像午后的湖面，\n不慌不忙，慢慢走就好",
            ]
        }
    }
    // swiftlint:enable function_body_length
}
