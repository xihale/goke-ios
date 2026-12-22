import Foundation
import GokeCoreModel

/// 从演出提醒短信/通知中解析出的结构化信息。
public struct ShowInfo: Sendable, Hashable, Codable {
    public let title: String
    public let start: LocalDateTime
    public let platform: String
    public let venue: String
    public let ticketUrl: String
    public let raw: String

    public init(
        title: String,
        start: LocalDateTime,
        platform: String,
        venue: String,
        ticketUrl: String,
        raw: String
    ) {
        self.title = title
        self.start = start
        self.platform = platform
        self.venue = venue
        self.ticketUrl = ticketUrl
        self.raw = raw
    }

    /// 用于查重的稳定键：平台 + 开演时间 + 票夹链接或标题。
    public var dedupKey: String {
        let trimmedPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ticketUrl.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : ticketUrl
        return "\(trimmedPlatform)|\(start)|\(suffix)"
    }
}

/// 演出短信/通知本地解析器（纯本地规则，不上传）。
/// 覆盖秀动、大麦、猫眼、票星球、摩天轮、纷玩岛、保利票务、正在现场等常见演出开演提醒。
public enum ShowParser: Sendable {
    /// 演出默认日程时长（分钟）：2 小时，符合课表网格 ≤3h 专注块规范。
    public static let defaultDurationMinutes: Int = 120

    /// 演出默认提前提醒（分钟）：提前 1.5 小时、提前 3 小时、提前 1 天。
    public static let defaultRemindMinutes: [Int] = [90, 180, 1440]

    /// 噪声词：命中则一律忽略（验证码、抢票/开票/预售营销、退票/取消通知）。
    private static let rejectWords: [String] = [
        "验证码",
        "动态码",
        "校验码",
        "开抢",
        "抢票",
        "预售",
        "开售",
        "开票",
        "退票",
        "退款",
        "已取消",
        "会员",
        "续费",
        "回复R",
    ]

    private static let knownPlatforms: Set<String> = [
        "秀动",
        "秀动ShowStart",
        "大麦",
        "大麦网",
        "猫眼",
        "猫眼演出",
        "猫眼电影",
        "摩天轮",
        "摩天轮票务",
        "票星球",
        "纷玩岛",
        "保利票务",
        "永乐票务",
        "聚橙",
        "聚橙网",
        "正在现场",
        "会员购",
        "哔哩哔哩会员购",
        "网易云演出",
        "大眼睛票务",
    ]

    private static let genericBracketTitles: Set<String> = [
        "温馨提示",
        "演出提醒",
        "购票提醒",
        "入场提醒",
        "系统通知",
    ]

    private static let bracketTagRegex = try! NSRegularExpression(pattern: "【([^】]{1,24})】")
    private static let bookTitleRegex = try! NSRegularExpression(pattern: "《([^》]{2,60})》")
    private static let cornerTitleRegex = try! NSRegularExpression(pattern: "「([^」]{2,60})」")
    private static let urlRegex = try! NSRegularExpression(pattern: "https?://[^\\s，,。！!；;）》」]+")

    /// 明确的开演/演出提醒触发词。
    private static let strongShowRegex = try! NSRegularExpression(
        pattern: "开演|演出开始|演出将于|演唱会将于|音乐节将于|音乐会将于|话剧将于|脱口秀将于|现场将于|检票入场|准时上演|将于[^。！？\\n]{1,36}上演"
    )

    /// 搭配已知票务平台签名时的演出上下文词。
    private static let platformContextRegex = try! NSRegularExpression(
        pattern: "演出|开演|门票|票夹|入场|检票|演唱会|音乐节|音乐会|话剧|脱口秀|Livehouse|livehouse|剧场|剧院|体育馆|体育场"
    )

    /// 匹配日期 + 时刻：
    /// - 2026-12-25 20:30 / 2026/12/25 20:30 / 2026.12.25 20:30
    /// - 2026年12月25日 20:30
    /// - 12-25 20:30 / 12/25 20:30 / 12月25日 20:30（可含「周五」「(周五)」「星期五」）
    private static let dateTimeRegex = try! NSRegularExpression(
        pattern: "(?:(20\\d{2})\\s*[-/.年]\\s*)?"
            + "(1[0-2]|0?[1-9])\\s*(?:[-/.]|月)\\s*"
            + "(3[01]|[12]\\d|0?[1-9])(?:日|号)?"
            + "(?:\\s*[（(]?(?:周|星期)[一二三四五六日天][）)]?)?"
            + "\\s*([01]?\\d|2[0-3])[:：]([0-5]\\d)"
    )

    /// 场馆/地点抽取：「在XXX开演/上演/举行」或「场馆/地点：XXX」。
    private static let venueInRegex = try! NSRegularExpression(
        pattern: "在([^\\s，,。！!；;（(]{2,40}?)(?:开演|上演|举行|准时|入场|检票|演出)"
    )
    private static let venueLabelRegex = try! NSRegularExpression(
        pattern: "(?:演出地点|演出场馆|地点|场馆)[：:]\\s*([^\\n，,。！!；;]{2,40})"
    )

    private static let phoneRegex = try! NSRegularExpression(pattern: "1[3-9]\\d{9}")
    private static let longDigitsRegex = try! NSRegularExpression(pattern: "\\d{10,}")

    public static func parse(
        _ text: String,
        now: LocalDateTime = .now()
    ) -> ShowInfo? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if rejectWords.contains(where: { raw.contains($0) }) {
            return nil
        }

        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        let bracketMatches = bracketTagRegex.matches(in: raw, range: nsRange)
        let platform =
            bracketMatches.first
            .flatMap { captureGroup(1, in: $0, text: raw) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isKnownPlatform =
            knownPlatforms.contains(platform)
            || knownPlatforms.contains(where: { platform.contains($0) })

        let hasStrongTrigger = strongShowRegex.firstMatch(in: raw, range: nsRange) != nil
        let hasPlatformTrigger =
            isKnownPlatform
            && platformContextRegex.firstMatch(in: raw, range: nsRange) != nil
        guard hasStrongTrigger || hasPlatformTrigger else { return nil }

        guard let dtMatch = dateTimeRegex.firstMatch(in: raw, range: nsRange),
            let start = parseDateTime(dtMatch, in: raw, now: now)
        else {
            return nil
        }

        let title = extractTitle(raw: raw, brackets: bracketMatches, platform: platform)
        let venue = extractVenue(raw: raw, range: nsRange)
        let ticketUrl =
            urlRegex.firstMatch(in: raw, range: nsRange)
            .flatMap { captureGroup(0, in: $0, text: raw) } ?? ""

        return ShowInfo(
            title: title,
            start: start,
            platform: platform,
            venue: venue,
            ticketUrl: ticketUrl,
            raw: raw
        )
    }

    /// 脱敏：手机号、10 位以上长数字串。
    public static func redact(_ text: String) -> String {
        let step1 = phoneRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text),
            withTemplate: "[手机号]"
        )
        return longDigitsRegex.stringByReplacingMatches(
            in: step1,
            range: NSRange(step1.startIndex..<step1.endIndex, in: step1),
            withTemplate: "[长数字]"
        )
    }

    /// 将解析出的演出信息构建为带默认重要提醒（1.5h / 3h / 1d）的 `GokeTask`。
    public static func buildTask(
        from info: ShowInfo,
        id: String = UUID().uuidString.lowercased(),
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> GokeTask {
        var extra: [String: String] = [
            "kind": "SHOW",
            "important": "true",
            "showKey": info.dedupKey,
        ]
        if !info.platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            extra["platform"] = info.platform
        }
        if !info.venue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            extra["location"] = info.venue
        }
        if !info.ticketUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            extra["ticketUrl"] = info.ticketUrl
        }
        return GokeTask(
            id: id,
            title: info.title,
            note: redact(info.raw),
            tags: ["演出"],
            priority: 3,
            due: info.start.addingMinutes(defaultDurationMinutes),
            dueHasTime: true,
            remindMinutes: defaultRemindMinutes.first,
            remindPersistent: true,
            blockStart: info.start,
            blockMinutes: defaultDurationMinutes,
            source: .IMPORT,
            extra: extra,
            updatedAt: nowMillis,
            remindMinutesList: defaultRemindMinutes,
            important: true
        )
    }

    private static func parseDateTime(
        _ match: NSTextCheckingResult,
        in raw: String,
        now: LocalDateTime
    ) -> LocalDateTime? {
        guard let monthStr = captureGroup(2, in: match, text: raw),
            let dayStr = captureGroup(3, in: match, text: raw),
            let hourStr = captureGroup(4, in: match, text: raw),
            let minuteStr = captureGroup(5, in: match, text: raw),
            let month = Int(monthStr),
            let day = Int(dayStr),
            let hour = Int(hourStr),
            let minute = Int(minuteStr),
            let time = LocalTime(validatingHour: hour, minute: minute)
        else {
            return nil
        }

        if let yearStr = captureGroup(1, in: match, text: raw), !yearStr.isEmpty {
            guard let year = Int(yearStr),
                let date = LocalDate(validatingYear: year, month: month, day: day)
            else {
                return nil
            }
            return LocalDateTime(date: date, time: time)
        }

        // 未写年份：若日期已早于昨天（例如年底收到次年 1 月演出），顺延到下一年
        let candidateYear = now.year
        let yesterday = now.date.addingDays(-1)
        let thisYearDate = LocalDate(validatingYear: candidateYear, month: month, day: day)
        if let thisYearDate, thisYearDate >= yesterday {
            return LocalDateTime(date: thisYearDate, time: time)
        }
        let nextYearDate = LocalDate(validatingYear: candidateYear + 1, month: month, day: day)
        guard let resolved = nextYearDate ?? thisYearDate else { return nil }
        return LocalDateTime(date: resolved, time: time)
    }

    private static func extractTitle(
        raw: String,
        brackets: [NSTextCheckingResult],
        platform: String
    ) -> String {
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)

        if let m = bookTitleRegex.firstMatch(in: raw, range: nsRange),
            let s = captureGroup(1, in: m, text: raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !s.isEmpty
        {
            return s
        }

        if let m = cornerTitleRegex.firstMatch(in: raw, range: nsRange),
            let s = captureGroup(1, in: m, text: raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !s.isEmpty
        {
            return s
        }

        for m in brackets.dropFirst() {
            if let s = captureGroup(1, in: m, text: raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
                s.count >= 2,
                !genericBracketTitles.contains(s),
                s != platform
            {
                return s
            }
        }

        return platform.isEmpty ? "演出" : "\(platform)演出"
    }

    private static func extractVenue(raw: String, range: NSRange) -> String {
        if let m = venueLabelRegex.firstMatch(in: raw, range: range),
            let s = captureGroup(1, in: m, text: raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !s.isEmpty
        {
            return s
        }

        if let m = venueInRegex.firstMatch(in: raw, range: range),
            let s = captureGroup(1, in: m, text: raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !s.isEmpty,
            !s.hasPrefix("票夹")
        {
            return s
        }

        return ""
    }

    private static func captureGroup(
        _ index: Int,
        in match: NSTextCheckingResult,
        text: String
    ) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let r = match.range(at: index)
        guard r.location != NSNotFound, let range = Range(r, in: text) else { return nil }
        return String(text[range])
    }
}
