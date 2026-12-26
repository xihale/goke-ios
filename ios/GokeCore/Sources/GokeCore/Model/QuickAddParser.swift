import Foundation
import GokeCoreModel

public enum QuickTokenKind: String, Sendable, Hashable, Codable {
    case date
    case time
    case priority
    case list
    case tag
    case course
    case remind
    case `repeat`
}

public struct QuickToken: Sendable, Hashable, Codable {
    public var text: String
    public var kind: QuickTokenKind

    public init(text: String, kind: QuickTokenKind) {
        self.text = text
        self.kind = kind
    }
}

/// Non-overlapping matched span of a recognized `QuickToken` in the raw input text.
public struct QuickTokenSpan: Sendable, Hashable {
    public var token: QuickToken
    public var range: Range<String.Index>
    /// UTF-16 code unit range (`NSRange(location: utf16Range.lowerBound, length: utf16Range.count)`).
    public var utf16Range: Range<Int>

    public init(token: QuickToken, range: Range<String.Index>, utf16Range: Range<Int>) {
        self.token = token
        self.range = range
        self.utf16Range = utf16Range
    }
}

/// Output of `QuickAddParser.rewriteQuickField`, containing rewritten text and end cursor offset in UTF-16 units.
public struct QuickFieldRewrite: Sendable, Hashable {
    public var text: String
    public var cursorUTF16: Int

    public init(text: String, cursorUTF16: Int? = nil) {
        self.text = text
        self.cursorUTF16 = cursorUTF16 ?? text.utf16.count
    }
}

public struct QuickAddResult: Sendable, Hashable {
    public var title: String
    public var due: LocalDateTime?
    public var dueHasTime: Bool
    public var priority: Int
    public var listName: String?
    public var tags: [String]
    /// `/课程名` — course linkage resolved by caller.
    public var courseName: String?
    /// Recognized raw substrings stripped from the title.
    public var tokens: [QuickToken]
    /// Normalized ascending reminder lead offsets in minutes; empty when no reminder syntax was present.
    public var remindMinutesList: [Int]
    /// Whether persistent reminder is enabled (only true when `remindMinutesList` is non-empty).
    public var remindPersistent: Bool
    /// Parsed recurrence rule; `nil` when no recurrence phrase was recognized.
    public var repeatRule: Recurrence?
    /// Parsed calendar time-block start when a start-to-end time range was recognized; `nil` otherwise.
    public var blockStart: LocalDateTime?
    /// Parsed calendar time-block duration in positive minutes when a time range was recognized; `nil` otherwise.
    public var blockMinutes: Int?
    /// `true` only when non-whitespace body text remains after stripping parsed tokens,
    /// preventing token-only input like `"明天 !高"` from being submitted as a task title.
    public var hasBodyText: Bool

    public init(
        title: String,
        due: LocalDateTime? = nil,
        dueHasTime: Bool = false,
        priority: Int = 0,
        listName: String? = nil,
        tags: [String] = [],
        courseName: String? = nil,
        tokens: [QuickToken] = [],
        remindMinutesList: [Int] = [],
        remindPersistent: Bool = false,
        repeatRule: Recurrence? = nil,
        blockStart: LocalDateTime? = nil,
        blockMinutes: Int? = nil,
        hasBodyText: Bool? = nil
    ) {
        self.title = title
        self.due = due
        self.dueHasTime = dueHasTime
        self.priority = priority
        self.listName = listName
        self.tags = tags
        self.courseName = courseName
        self.tokens = tokens
        self.remindMinutesList = remindMinutesList
        self.remindPersistent = remindPersistent
        self.repeatRule = repeatRule
        self.blockStart = blockStart
        self.blockMinutes = blockMinutes
        self.hasBodyText = hasBodyText ?? !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Android-compatible predicate verifying that non-token body text exists in `rawInput`.
    public func hasBodyText(in rawInput: String) -> Bool {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return hasBodyText && !(!tokens.isEmpty && title == trimmed)
    }
}

public struct QuickBatchItem: Sendable, Hashable {
    public var result: QuickAddResult
    public var parentIndex: Int?

    public init(result: QuickAddResult, parentIndex: Int?) {
        self.result = result
        self.parentIndex = parentIndex
    }
}

/// Natural-language single-line and multi-line quick-add parser matching Android `QuickAdd.kt`.
public enum QuickAddParser {
    private static let cnDigits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]

    private static let remindLB = "(^|[\\s,，。.;；:：、(\\[【（])"
    private static let remindBang = "([!！](?!(?:高|中|低|[123])(?![0-9])))?"
    private static let remindRB = "(?=$|[\\s,，。.;；:：、)\\]】）#@/]|[!！](?:高|中|低|[123])(?![0-9]))"
    private static let durNum = "(\\d{1,4}|[一二两三四五六七八九十]{1,3})"
    private static let durUnit = "(分钟|分|小时|时|天|min|m|h|d)"
    private static let regexMetacharacters: Set<Character> = Set(#"\.+*?()[]{}^$|/#-"#)

    private static let pmPeriods: Set<String> = ["下午", "午后", "傍晚", "晚上", "晚间", "夜间", "夜里"]
    private static let nightTwelvePeriods: Set<String> = ["晚上", "夜间", "夜里"]
    private static let earlyMorningPeriods: Set<String> = ["凌晨", "半夜", "深夜"]
    private static let lateNightPeriods: Set<String> = ["半夜", "深夜"]
    private static let noonPeriods: Set<String> = ["中午", "午间"]
    private static let workdaySet: Set<Int> = [1, 2, 3, 4, 5]
    private static let enWeekdays: [String: Int] = [
        "monday": 1, "mon": 1,
        "tuesday": 2, "tue": 2, "tues": 2,
        "wednesday": 3, "wed": 3,
        "thursday": 4, "thu": 4, "thur": 4, "thurs": 4,
        "friday": 5, "fri": 5,
        "saturday": 6, "sat": 6,
        "sunday": 7, "sun": 7,
    ]

    private static var priorityRegex: Regex<(Substring, Substring, Substring)> {
        /(?:^|[^!！])([!！](高|中|低|[123]))(?![0-9])/
    }
    private static var listRegex: Regex<(Substring, Substring)> {
        /#([^\s#@!！，,。.？?]+)[，,。.？?]*/
    }
    private static var tagRegex: Regex<(Substring, Substring)> {
        /@([^\s#@!！，,。.？?]+)[，,。.？?]*/
    }
    private static var courseRegex: Regex<(Substring, Substring)> {
        #/(?:^|\s)/([^\s#@!！/，,。.？?]+)/#
    }
    private static var monthlyRepeatRegex: Regex<(Substring, Substring)> {
        /每月(\d{1,2})[号日]/.asciiOnlyDigits()
    }
    private static var weeklyRepeatRegex: Regex<(Substring, Substring)> {
        /每(?:周|星期|礼拜)([一二三四五六日天1-7])/
    }
    private static var workdayRepeatRegex: Regex<(Substring, Substring, Substring)> {
        #/(^|[\s,，。.;；:：、(\[【（])((?:每个?|每)?工作日)(?=$|[\s,，。.;；:：、)\]】）#@/]|[!！](?:高|中|低|[123])(?![0-9]))/#
    }
    private static var dailyRepeatRegex: Regex<(Substring, Substring)> {
        /(每天|每日)/
    }
    private static var enWeeklyRepeatRegex: Regex<(Substring, Substring, Substring)> {
        /(?:^|[^A-Za-z0-9_])(every\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|tues|wed|thu|thur|thurs|fri|sat|sun))(?![A-Za-z0-9_])/
            .ignoresCase()
    }
    private static var enWeekdayRepeatRegex: Regex<(Substring, Substring)> {
        /(?:^|[^A-Za-z0-9_])(every\s+weekday)(?![A-Za-z0-9_])/.ignoresCase()
    }
    private static var enDailyRepeatRegex: Regex<(Substring, Substring)> {
        /(?:^|[^A-Za-z0-9_])(every\s+day)(?![A-Za-z0-9_])/.ignoresCase()
    }
    private static var weekendDateRegex: Regex<(Substring, Substring?)> {
        /(下下|下|这|本)?周末/
    }
    private static var weekdayDateRegex: Regex<(Substring, Substring?, Substring, Substring)> {
        /(下下|下|这|本)?(周|星期|礼拜)([一二三四五六日天1-7])/
    }
    private static var relativeDateRegex: Regex<(Substring, Substring)> {
        /(大后天|后天|明天|明早|明晚|今天|今晚|今早|今日|明日)/
    }
    private static var bareNextWeekRegex: Regex<(Substring, Substring)> {
        /(下下|下)周(?!\s*[一二三四五六日天])/
    }
    private static var daysAfterDateRegex: Regex<(Substring, Substring)> {
        /(\d{1,3}|[一二两三四五六七八九十]{1,3})天后/.asciiOnlyDigits()
    }
    private static var monthEndDateRegex: Regex<(Substring, Substring?)> {
        /(这|本)?月底/
    }
    private static var cnMonthDayRegex: Regex<(Substring, Substring, Substring)> {
        /(\d{1,2})月(\d{1,2})[日号]?/.asciiOnlyDigits()
    }
    private static var isoDateRegex: Regex<(Substring, Substring, Substring, Substring)> {
        /(\d{4})-(\d{1,2})-(\d{1,2})/.asciiOnlyDigits()
    }
    private static var slashDashDateRegex: Regex<(Substring, Substring, Substring, Substring)> {
        #/(?:^|[^0-9:：])((\d{1,2})[/-](\d{1,2}))(?![0-9:：])/#.asciiOnlyDigits()
    }
    private static var dayOfMonthRegex: Regex<(Substring, Substring)> {
        /(\d{1,2})\s*号/.asciiOnlyDigits()
    }
    private static var diffTimeRegex: Regex<(Substring, Substring?, Substring, Substring?, Substring)> {
        /(清晨|早晨|早间|早上|上午|中午|午间|午后|下午|傍晚|晚间|晚上|夜间|夜里|半夜|深夜|凌晨)?\s*差\s*(一刻|半|\d{1,2}|[零〇一二两三四五六七八九十]{1,3})\s*(?:分钟|分)?\s*(?:到)?\s*(清晨|早晨|早间|早上|上午|中午|午间|午后|下午|傍晚|晚间|晚上|夜间|夜里|半夜|深夜|凌晨)?\s*(\d{1,2}|[一二两三四五六七八九十]{1,3})\s*(?:点钟?|时)/
            .asciiOnlyDigits()
    }
    private static var stdTimeRegex: Regex<(Substring, Substring?, Substring, Substring?, Substring?)> {
        /(清晨|早晨|早间|早上|上午|中午|午间|午后|下午|傍晚|晚间|晚上|夜间|夜里|半夜|深夜|凌晨)?\s*(\d{1,2}|[一二两三四五六七八九十]{1,3})\s*(?:(?:点|时)\s*(?:过\s*)?(?:(半|一刻|两刻|二刻|三刻|\d{1,2}(?![A-Za-z])|(?:[零〇][一二三四五六七八九]|[一二三四五]?十[一二三四五六七八九]?|[一二三四五六七八九](?=分)))\s*(?:分钟|分)?|整|钟)?|(?:[:：])\s*(\d{1,2}(?![A-Za-z]))\s*(?:分钟|分)?)/
            .asciiOnlyDigits()
    }
    private static var timeRangeSepRegex: Regex<Substring> {
        /\s*[-–~～至到]\s*/
    }
    private static var dashLineRegex: Regex<Substring> {
        /^\s*[-*]\s+/
    }

    private static func synthesizeAnchorDate(repeatRule: Recurrence, startDay: LocalDate) -> LocalDate {
        switch repeatRule.freq {
        case .DAILY, .YEARLY:
            return startDay
        case .WEEKLY:
            guard !repeatRule.byDays.isEmpty else { return startDay }
            for offset in 0...6 {
                let candidate = startDay.addingDays(offset)
                if repeatRule.byDays.contains(candidate.dayOfWeek) {
                    return candidate
                }
            }
            return startDay
        case .MONTHLY:
            let targets = repeatRule.byDays.filter { (1...31).contains($0) }.sorted()
            guard !targets.isEmpty else { return startDay }
            let baseFirst = LocalDate(year: startDay.year, month: startDay.month, day: 1)
            for monthOffset in 0...12 {
                let ym = baseFirst.addingMonths(monthOffset)
                let maxDay = ym.lengthOfMonth
                for day in targets where day <= maxDay {
                    let candidate = LocalDate(year: ym.year, month: ym.month, day: day)
                    if candidate >= startDay {
                        return candidate
                    }
                }
            }
            return startDay
        }
    }

    public static func cnNumber(_ s: String) -> Int? {
        if let n = Int(s) { return n }
        guard !s.isEmpty else { return nil }
        let cleaned = String(s.drop(while: { $0 == "零" || $0 == "〇" }))
        if cleaned.isEmpty { return 0 }
        if cleaned == "十" { return 10 }
        let chars = Array(cleaned)
        if chars.first == "十" {
            if chars.count == 2, let b = cnDigits[chars[1]] {
                return 10 + b
            }
            return nil
        }
        if let tenIdx = chars.firstIndex(of: "十"), tenIdx > 0 {
            guard tenIdx == 1, let a = cnDigits[chars[0]] else { return nil }
            if tenIdx + 1 == chars.count {
                return a * 10
            } else if tenIdx + 2 == chars.count, let b = cnDigits[chars[tenIdx + 1]] {
                return a * 10 + b
            } else {
                return nil
            }
        }
        return chars.count == 1 ? cnDigits[chars[0]] : nil
    }

    private static func parseDurationMinutes(numStr: String, unit: String) -> Int? {
        guard let n = cnNumber(numStr) else { return nil }
        let mins: Int
        switch unit.lowercased() {
        case "分钟", "分", "min", "m":
            mins = n
        case "小时", "时", "h":
            mins = n * 60
        case "天", "d":
            mins = n * 1440
        default:
            return nil
        }
        return (0...10080).contains(mins) ? mins : nil
    }

    private static func adjustHour(period: String, rawHour: Int, impliedPm: Bool) -> Int? {
        guard (0...24).contains(rawHour) else { return nil }
        var h = rawHour
        if pmPeriods.contains(period) {
            if nightTwelvePeriods.contains(period) && h == 12 {
                h = 0
            } else if (1...11).contains(h) {
                h += 12
            }
        } else if earlyMorningPeriods.contains(period) {
            if h == 12 {
                h = 0
            } else if lateNightPeriods.contains(period) && (10...11).contains(h) {
                h += 12
            }
        } else if noonPeriods.contains(period) {
            if (1...10).contains(h) {
                h += 12
            }
        } else if period.isEmpty && impliedPm && (1...11).contains(h) {
            h += 12
        }
        if h == 24 { h = 0 }
        return (0...23).contains(h) ? h : nil
    }

    private static func parseStdTime(
        period: String,
        hourStr: String,
        min1: String,
        min2: String,
        impliedPm: Bool
    ) -> LocalTime? {
        guard let hour = cnNumber(hourStr).flatMap({ adjustHour(period: period, rawHour: $0, impliedPm: impliedPm) })
        else {
            return nil
        }
        let minStr = min1.isEmpty ? min2 : min1
        let mm: Int?
        switch minStr {
        case "半", "两刻", "二刻": mm = 30
        case "一刻": mm = 15
        case "三刻": mm = 45
        case "": mm = 0
        default:
            if let n = cnNumber(minStr), (0...59).contains(n) {
                mm = n
            } else {
                mm = nil
            }
        }
        guard let mm else { return nil }
        return LocalTime(hour: hour, minute: mm)
    }

    private static func escapeRegexPattern(_ literal: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(literal.count)
        for ch in literal {
            if regexMetacharacters.contains(ch) {
                escaped.append("\\")
            }
            escaped.append(ch)
        }
        return escaped
    }

    private static func captureString(_ match: Regex<AnyRegexOutput>.Match, _ index: Int) -> String {
        guard index < match.output.count, let sub = match.output[index].substring else { return "" }
        return String(sub)
    }

    private static func blankToken(
        at scanRange: Range<String.Index>,
        in scan: inout String,
        text: inout String,
        alsoInText: Bool
    ) {
        let startOffset = scan.distance(from: scan.startIndex, to: scanRange.lowerBound)
        let charCount = scan.distance(from: scanRange.lowerBound, to: scanRange.upperBound)
        let blank = String(repeating: " ", count: charCount)
        scan.replaceSubrange(scanRange, with: blank)
        if alsoInText {
            let textStart = text.index(text.startIndex, offsetBy: startOffset)
            let textEnd = text.index(textStart, offsetBy: charCount)
            text.replaceSubrange(textStart..<textEnd, with: blank)
        }
    }

    private static func consumeToken(
        _ scanRange: Range<String.Index>,
        kind: QuickTokenKind,
        scan: inout String,
        text: inout String,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken]
    ) -> Bool {
        let raw = String(scan[scanRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tok = QuickToken(text: raw, kind: kind)
        if ignoredTokens.contains(tok) {
            blankToken(at: scanRange, in: &scan, text: &text, alsoInText: false)
            return false
        }
        tokens.append(tok)
        blankToken(at: scanRange, in: &scan, text: &text, alsoInText: true)
        return true
    }

    private struct ReminderRegexSet: @unchecked Sendable {
        let prefix: Regex<AnyRegexOutput>?
        let suffix: Regex<AnyRegexOutput>?
        let standalone: Regex<AnyRegexOutput>?
    }

    private final class ReminderRegexCache: @unchecked Sendable {
        static let shared = ReminderRegexCache()
        static let maxCustomEntries = 32

        private let defaultEntry: ReminderRegexSet
        private let lock = NSLock()
        private var customEntries: [String: ReminderRegexSet] = [:]
        private var customCompileCount = 0

        init() {
            self.defaultEntry = QuickAddParser.buildReminderRegexSet(for: QuickAddConfig.defaultRemindKeyword)
        }

        func regexSet(for normalizedKeyword: String) -> ReminderRegexSet {
            if normalizedKeyword == QuickAddConfig.defaultRemindKeyword {
                return defaultEntry
            }

            lock.lock()
            defer { lock.unlock() }

            if let cached = customEntries[normalizedKeyword] {
                return cached
            }
            if customEntries.count >= Self.maxCustomEntries {
                customEntries.removeAll(keepingCapacity: true)
            }
            let compiled = QuickAddParser.buildReminderRegexSet(for: normalizedKeyword)
            customEntries[normalizedKeyword] = compiled
            customCompileCount += 1
            return compiled
        }

        var stats: (defaultCompiles: Int, customCompiles: Int, customCacheCount: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (1, customCompileCount, customEntries.count)
        }
    }

    private static func buildReminderRegexSet(for normalizedKeyword: String) -> ReminderRegexSet {
        let escKw = escapeRegexPattern(normalizedKeyword)
        let kwPattern = "(?:重要提醒|持续提醒|\(escKw))"
        let prefixPattern =
            "\(remindLB)(提前\\s*(?:(半)\\s*(?:小时|时)|\(durNum)\\s*\(durUnit))\\s*\(kwPattern)\(remindBang))\(remindRB)"
        let suffixPattern =
            "\(remindLB)(\(kwPattern)\\s*(?:(半)\\s*(?:小时|时)|\(durNum)\\s*\(durUnit))\(remindBang))\(remindRB)"
        let standalonePattern = "\(remindLB)(\(kwPattern)\(remindBang))\(remindRB)"
        return ReminderRegexSet(
            prefix: try? Regex(prefixPattern).ignoresCase().asciiOnlyDigits(),
            suffix: try? Regex(suffixPattern).ignoresCase().asciiOnlyDigits(),
            standalone: try? Regex(standalonePattern)
        )
    }

    private static func parseReminders(
        text: inout String,
        config: QuickAddConfig,
        tokens: inout [QuickToken],
        remindOffsets: inout [Int],
        remindPersistent: inout Bool,
        reminderRegexCache: ReminderRegexCache = .shared
    ) {
        let kw = config.normalizedKeyword
        guard !kw.isEmpty else { return }

        let regexSet = reminderRegexCache.regexSet(for: kw)
        func isPersistentAlias(_ tokenText: String) -> Bool {
            tokenText.contains("重要提醒") || tokenText.contains("持续提醒")
        }
        func eatRange(_ range: Range<String.Index>) {
            let raw = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            tokens.append(QuickToken(text: raw, kind: .remind))
            text.replaceSubrange(range, with: " ")
        }

        func consumeOffsetPattern(_ regex: Regex<AnyRegexOutput>?) {
            guard let regex else { return }
            var searchStart = text.startIndex
            while searchStart <= text.endIndex {
                guard let m = text[searchStart...].firstMatch(of: regex) else {
                    break
                }
                if m.output[1].range?.isEmpty == true && m.range.lowerBound != text.startIndex {
                    searchStart = text.index(after: m.range.lowerBound)
                    continue
                }
                guard let tokenRange = m.output[2].range else {
                    break
                }
                let halfStr = captureString(m, 3)
                let mins: Int? =
                    if halfStr == "半" {
                        30
                    } else {
                        parseDurationMinutes(numStr: captureString(m, 4), unit: captureString(m, 5))
                    }
                guard let validMins = mins else {
                    searchStart = tokenRange.upperBound
                    continue
                }
                remindOffsets.append(validMins)
                let hasBang = !captureString(m, 6).isEmpty || isPersistentAlias(captureString(m, 2))
                if hasBang && config.bangPersistent {
                    remindPersistent = true
                }
                eatRange(tokenRange)
                searchStart = text.startIndex
            }
        }

        consumeOffsetPattern(regexSet.prefix)
        consumeOffsetPattern(regexSet.suffix)

        if let standaloneRegex = regexSet.standalone {
            while let m = text.firstMatch(of: standaloneRegex), let tokenRange = m.output[2].range {
                let hasBang = !captureString(m, 3).isEmpty || isPersistentAlias(captureString(m, 2))
                if hasBang {
                    remindOffsets.append(contentsOf: config.effectivePersistentRemindMinutes)
                    if config.bangPersistent {
                        remindPersistent = true
                    }
                } else {
                    remindOffsets.append(contentsOf: config.effectiveRemindMinutes)
                }
                eatRange(tokenRange)
            }
        }
    }

    private static func findRepeatToken<Output>(
        _ regex: Regex<Output>,
        repeatRule: inout Recurrence?,
        scan: inout String,
        text: inout String,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken],
        targetRange: ((Regex<Output>.Match) -> Range<String.Index>)? = nil,
        onMatch: (Regex<Output>.Match) -> Recurrence?
    ) {
        if repeatRule != nil { return }
        while let m = scan.firstMatch(of: regex) {
            let range = targetRange?(m) ?? m.range
            if consumeToken(
                range, kind: .repeat, scan: &scan, text: &text,
                ignoredTokens: ignoredTokens, tokens: &tokens)
            {
                repeatRule = onMatch(m)
                break
            }
        }
    }

    private static func findDateToken<Output>(
        _ regex: Regex<Output>,
        scan: inout String,
        text: inout String,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken],
        targetRange: ((Regex<Output>.Match) -> Range<String.Index>)? = nil,
        onMatch: (Regex<Output>.Match) -> Void
    ) {
        var matchedText: String?
        while let m = scan.firstMatch(of: regex) {
            let range = targetRange?(m) ?? m.range
            if let matchedText {
                let raw = String(scan[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if raw == matchedText {
                    blankToken(at: range, in: &scan, text: &text, alsoInText: true)
                    continue
                }
                break
            }
            if consumeToken(
                range, kind: .date, scan: &scan, text: &text,
                ignoredTokens: ignoredTokens, tokens: &tokens)
            {
                onMatch(m)
                matchedText = tokens.last?.text
            }
        }
    }

    private static func parseRecurrence(
        scan: inout String,
        text: inout String,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken]
    ) -> Recurrence? {
        var repeatRule: Recurrence?

        do {
            var searchStart = scan.startIndex
            while repeatRule == nil, searchStart <= scan.endIndex {
                guard let m = scan[searchStart...].firstMatch(of: monthlyRepeatRegex) else {
                    break
                }
                let nextOffset = scan.distance(from: scan.startIndex, to: m.range.upperBound)
                guard let validDay = Int(m.output.1), (1...31).contains(validDay) else {
                    searchStart = scan.index(scan.startIndex, offsetBy: nextOffset)
                    continue
                }
                if consumeToken(
                    m.range, kind: .repeat, scan: &scan, text: &text,
                    ignoredTokens: ignoredTokens, tokens: &tokens)
                {
                    repeatRule = Recurrence(freq: .MONTHLY, byDays: [validDay])
                    break
                }
                searchStart = scan.index(scan.startIndex, offsetBy: nextOffset)
            }
        }

        findRepeatToken(
            weeklyRepeatRegex, repeatRule: &repeatRule, scan: &scan, text: &text,
            ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            let dow: Int
            switch m.output.1 {
            case "一", "1": dow = 1
            case "二", "2": dow = 2
            case "三", "3": dow = 3
            case "四", "4": dow = 4
            case "五", "5": dow = 5
            case "六", "6": dow = 6
            default: dow = 7
            }
            return Recurrence(freq: .WEEKLY, byDays: [dow])
        }

        findRepeatToken(
            workdayRepeatRegex, repeatRule: &repeatRule, scan: &scan, text: &text,
            ignoredTokens: ignoredTokens, tokens: &tokens,
            targetRange: { $0.output.2.startIndex..<$0.output.2.endIndex }
        ) { _ in
            Recurrence(freq: .WEEKLY, byDays: workdaySet)
        }

        findRepeatToken(
            dailyRepeatRegex, repeatRule: &repeatRule, scan: &scan, text: &text,
            ignoredTokens: ignoredTokens, tokens: &tokens
        ) { _ in
            Recurrence(freq: .DAILY)
        }

        findRepeatToken(
            enWeeklyRepeatRegex, repeatRule: &repeatRule, scan: &scan, text: &text,
            ignoredTokens: ignoredTokens, tokens: &tokens,
            targetRange: { $0.output.1.startIndex..<$0.output.1.endIndex }
        ) { m in
            enWeekdays[m.output.2.lowercased()].map { Recurrence(freq: .WEEKLY, byDays: [$0]) }
        }

        findRepeatToken(
            enWeekdayRepeatRegex, repeatRule: &repeatRule, scan: &scan, text: &text,
            ignoredTokens: ignoredTokens, tokens: &tokens,
            targetRange: { $0.output.1.startIndex..<$0.output.1.endIndex }
        ) { _ in
            Recurrence(freq: .WEEKLY, byDays: workdaySet)
        }

        findRepeatToken(
            enDailyRepeatRegex, repeatRule: &repeatRule, scan: &scan, text: &text,
            ignoredTokens: ignoredTokens, tokens: &tokens,
            targetRange: { $0.output.1.startIndex..<$0.output.1.endIndex }
        ) { _ in
            Recurrence(freq: .DAILY)
        }

        return repeatRule
    }

    private static func parseDate(
        scan: inout String,
        text: inout String,
        today: LocalDate,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken],
        time: inout LocalTime?,
        impliedPm: inout Bool
    ) -> LocalDate? {
        var date: LocalDate?

        // 「周末」 before 「周X」
        findDateToken(
            weekendDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            var d = today.startOfWeekMonday.addingDays(5)  // Saturday
            if d < today { d = d.addingWeeks(1) }
            let mod = m.output.1.map(String.init) ?? ""
            let offsetWeeks = mod == "下" ? 1 : (mod == "下下" ? 2 : 0)
            date = d.addingWeeks(offsetWeeks)
        }

        findDateToken(
            weekdayDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            let dow: Int
            switch m.output.3 {
            case "一", "1": dow = 1
            case "二", "2": dow = 2
            case "三", "3": dow = 3
            case "四", "4": dow = 4
            case "五", "5": dow = 5
            case "六", "6": dow = 6
            default: dow = 7
            }
            let mod = m.output.1.map(String.init) ?? ""
            let weekOffset = mod == "下" ? 1 : (mod == "下下" ? 2 : 0)
            var d = today.startOfWeekMonday.addingWeeks(weekOffset).addingDays(dow - 1)
            if weekOffset == 0 && d < today { d = d.addingWeeks(1) }
            date = d
        }

        findDateToken(
            relativeDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            let val = String(m.output.0)
            switch val {
            case "大后天": date = today.addingDays(3)
            case "后天": date = today.addingDays(2)
            case "明天", "明日", "明早", "明晚": date = today.addingDays(1)
            default: date = today
            }
            if val.hasSuffix("晚") {
                time = LocalTime(hour: 20, minute: 0)
                impliedPm = true
            } else if val.hasSuffix("早") {
                time = LocalTime(hour: 8, minute: 0)
            }
        }

        // Bare 「下周」 / 「下下周」
        findDateToken(
            bareNextWeekRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            date = today.startOfWeekMonday.addingWeeks(m.output.1 == "下下" ? 2 : 1)
        }

        findDateToken(
            daysAfterDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            if let days = cnNumber(String(m.output.1)) {
                date = today.addingDays(days)
            }
        }

        findDateToken(
            monthEndDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { _ in
            date = today.withDayOfMonth(today.lengthOfMonth)
        }

        findDateToken(
            cnMonthDayRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            if let mo = Int(m.output.1),
                let da = Int(m.output.2),
                var d = LocalDate(validatingYear: today.year, month: mo, day: da)
            {
                if d < today { d = d.addingYears(1) }
                date = d
            }
        }

        findDateToken(
            isoDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens
        ) { m in
            if let y = Int(m.output.1),
                let mo = Int(m.output.2),
                let da = Int(m.output.3),
                let d = LocalDate(validatingYear: y, month: mo, day: da)
            {
                date = d
            }
        }

        // M/D or M-D (after ISO YYYY-MM-DD)
        findDateToken(
            slashDashDateRegex, scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens,
            targetRange: { $0.output.1.startIndex..<$0.output.1.endIndex }
        ) { m in
            if let mo = Int(m.output.2),
                let da = Int(m.output.3),
                var d = LocalDate(validatingYear: today.year, month: mo, day: da)
            {
                if d < today { d = d.addingYears(1) }
                date = d
            }
        }

        // 「N号」
        do {
            var searchStart = scan.startIndex
            while searchStart <= scan.endIndex {
                guard let m = scan[searchStart...].firstMatch(of: dayOfMonthRegex) else {
                    break
                }
                let nextOffset = scan.distance(from: scan.startIndex, to: m.range.upperBound)
                guard let da = Int(m.output.1),
                    var d = LocalDate(validatingYear: today.year, month: today.month, day: da)
                else {
                    searchStart = scan.index(scan.startIndex, offsetBy: nextOffset)
                    continue
                }
                if d <= today { d = d.addingMonths(1) }
                if consumeToken(
                    m.range, kind: .date, scan: &scan, text: &text,
                    ignoredTokens: ignoredTokens, tokens: &tokens)
                {
                    date = d
                    break
                }
                searchStart = scan.index(scan.startIndex, offsetBy: nextOffset)
            }
        }

        return date
    }

    private static func parseTimeRange(
        scan: inout String,
        text: inout String,
        impliedPm: Bool,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken]
    ) -> (start: LocalTime, minutes: Int)? {
        var searchStart = scan.startIndex
        while searchStart < scan.endIndex {
            guard let startMatch = scan[searchStart...].firstMatch(of: stdTimeRegex) else {
                break
            }
            let afterStartOffset = scan.distance(from: scan.startIndex, to: startMatch.range.upperBound)
            if let sepMatch = scan[startMatch.range.upperBound...].prefixMatch(of: timeRangeSepRegex),
                let endMatch = scan[sepMatch.range.upperBound...].prefixMatch(of: stdTimeRegex)
            {
                let startPeriod = startMatch.output.1.map(String.init) ?? ""
                let startTime = parseStdTime(
                    period: startPeriod,
                    hourStr: String(startMatch.output.2),
                    min1: startMatch.output.3.map(String.init) ?? "",
                    min2: startMatch.output.4.map(String.init) ?? "",
                    impliedPm: impliedPm
                )
                let endPeriodRaw = endMatch.output.1.map(String.init) ?? ""
                let endPeriod = endPeriodRaw.isEmpty ? startPeriod : endPeriodRaw
                let endTime = parseStdTime(
                    period: endPeriod,
                    hourStr: String(endMatch.output.2),
                    min1: endMatch.output.3.map(String.init) ?? "",
                    min2: endMatch.output.4.map(String.init) ?? "",
                    impliedPm: impliedPm
                )
                if let startTime, let endTime {
                    let dur = (endTime.hour * 60 + endTime.minute) - (startTime.hour * 60 + startTime.minute)
                    if dur > 0 {
                        let fullRange = startMatch.range.lowerBound..<endMatch.range.upperBound
                        let fullEndOffset = scan.distance(from: scan.startIndex, to: fullRange.upperBound)
                        if consumeToken(
                            fullRange, kind: .time, scan: &scan, text: &text,
                            ignoredTokens: ignoredTokens, tokens: &tokens)
                        {
                            return (startTime, dur)
                        }
                        searchStart = scan.index(scan.startIndex, offsetBy: fullEndOffset)
                        continue
                    }
                }
            }
            searchStart = scan.index(scan.startIndex, offsetBy: afterStartOffset)
        }
        return nil
    }

    private static func parseTime(
        scan: inout String,
        text: inout String,
        impliedPm: Bool,
        ignoredTokens: Set<QuickToken>,
        tokens: inout [QuickToken]
    ) -> LocalTime? {
        // First 「差X分Y点」
        do {
            var searchStart = scan.startIndex
            while searchStart <= scan.endIndex {
                guard let m = scan[searchStart...].firstMatch(of: diffTimeRegex) else {
                    break
                }
                let nextOffset = scan.distance(from: scan.startIndex, to: m.range.upperBound)
                let p1 = m.output.1.map(String.init) ?? ""
                let p3 = m.output.3.map(String.init) ?? ""
                let period = p1.isEmpty ? p3 : p1
                let subStr = String(m.output.2)
                let subMin: Int? =
                    switch subStr {
                    case "一刻": 15
                    case "半": 30
                    default: cnNumber(subStr)
                    }
                let targetHour = cnNumber(String(m.output.4)).flatMap {
                    adjustHour(period: period, rawHour: $0, impliedPm: impliedPm)
                }
                if let subMin, (1...59).contains(subMin), let targetHour {
                    if consumeToken(
                        m.range, kind: .time, scan: &scan, text: &text,
                        ignoredTokens: ignoredTokens, tokens: &tokens)
                    {
                        let total = ((targetHour * 60 - subMin) % 1440 + 1440) % 1440
                        return LocalTime(hour: total / 60, minute: total % 60)
                    }
                }
                searchStart = scan.index(scan.startIndex, offsetBy: nextOffset)
            }
        }

        // Then Chinese/mixed/colon time
        var searchStart = scan.startIndex
        while searchStart <= scan.endIndex {
            guard let m = scan[searchStart...].firstMatch(of: stdTimeRegex) else {
                break
            }
            let nextOffset = scan.distance(from: scan.startIndex, to: m.range.upperBound)
            if let parsedTime = parseStdTime(
                period: m.output.1.map(String.init) ?? "",
                hourStr: String(m.output.2),
                min1: m.output.3.map(String.init) ?? "",
                min2: m.output.4.map(String.init) ?? "",
                impliedPm: impliedPm
            ) {
                if consumeToken(
                    m.range, kind: .time, scan: &scan, text: &text,
                    ignoredTokens: ignoredTokens, tokens: &tokens)
                {
                    return parsedTime
                }
            }
            searchStart = scan.index(scan.startIndex, offsetBy: nextOffset)
        }
        return nil
    }

    public static func parse(
        _ input: String,
        now: LocalDateTime,
        config: QuickAddConfig = .default,
        ignoredTokens: Set<QuickToken> = []
    ) -> QuickAddResult {
        parseImpl(
            input,
            now: now,
            config: config,
            ignoredTokens: ignoredTokens,
            reminderRegexCache: .shared
        )
    }

    internal static func reminderRegexCompileStepsForTesting(
        parsing inputs: [(text: String, config: QuickAddConfig)],
        now: LocalDateTime
    ) -> [(result: QuickAddResult, defaultCompiles: Int, customCompiles: Int, customCacheCount: Int)] {
        let cache = ReminderRegexCache()
        return inputs.map { item in
            let result = parseImpl(
                item.text,
                now: now,
                config: item.config,
                ignoredTokens: [],
                reminderRegexCache: cache
            )
            let stats = cache.stats
            return (result, stats.defaultCompiles, stats.customCompiles, stats.customCacheCount)
        }
    }

    private static func parseImpl(
        _ input: String,
        now: LocalDateTime,
        config: QuickAddConfig,
        ignoredTokens: Set<QuickToken>,
        reminderRegexCache: ReminderRegexCache
    ) -> QuickAddResult {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var priority = 0
        var listName: String?
        var tags: [String] = []
        var tokens: [QuickToken] = []
        var courseName: String?
        var remindOffsets: [Int] = []
        var remindPersistent = false

        func eat(_ value: String, kind: QuickTokenKind) {
            tokens.append(QuickToken(text: value.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind))
            text = text.replacingOccurrences(of: value, with: " ")
        }

        // 1. Configurable reminder shorthands
        parseReminders(
            text: &text,
            config: config,
            tokens: &tokens,
            remindOffsets: &remindOffsets,
            remindPersistent: &remindPersistent,
            reminderRegexCache: reminderRegexCache
        )

        // 2. Priority
        if let m = text.firstMatch(of: priorityRegex) {
            switch m.output.2 {
            case "高", "3": priority = 3
            case "中", "2": priority = 2
            default: priority = 1
            }
            let range = m.output.1.startIndex..<m.output.1.endIndex
            let raw = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            tokens.append(QuickToken(text: raw, kind: .priority))
            text.replaceSubrange(range, with: " ")
        }

        // 3. List (#list)
        if let m = text.firstMatch(of: listRegex) {
            listName = String(m.output.1)
            eat(String(m.output.0), kind: .list)
        }

        // 4. Tags (@tag)
        let tagValues: [(full: String, name: String)] = text.matches(of: tagRegex).map {
            (String($0.output.0), String($0.output.1))
        }
        for pair in tagValues {
            tags.append(pair.name)
            eat(pair.full, kind: .tag)
        }

        // 5. Course (/courseName) — start or after whitespace, avoiding 10/26 dates
        if let m = text.firstMatch(of: courseRegex) {
            courseName = String(m.output.1)
            eat(String(m.output.0), kind: .course)
        }

        var time: LocalTime?
        var impliedPm = false
        let today = now.date
        var scan = text

        // 5b. Recurrence (before dates so partial phrases like 「周五」/「15号」 are never consumed as one-time dates)
        let repeatRule = parseRecurrence(
            scan: &scan, text: &text, ignoredTokens: ignoredTokens, tokens: &tokens)

        // 6. Dates
        let date = parseDate(
            scan: &scan,
            text: &text,
            today: today,
            ignoredTokens: ignoredTokens,
            tokens: &tokens,
            time: &time,
            impliedPm: &impliedPm
        )

        // 7. Times (time ranges first, then single-time expressions)
        var parsedBlockMinutes: Int?
        if let range = parseTimeRange(
            scan: &scan,
            text: &text,
            impliedPm: impliedPm,
            ignoredTokens: ignoredTokens,
            tokens: &tokens
        ) {
            time = range.start
            parsedBlockMinutes = range.minutes
        } else if let explicitTime = parseTime(
            scan: &scan,
            text: &text,
            impliedPm: impliedPm,
            ignoredTokens: ignoredTokens,
            tokens: &tokens
        ) {
            time = explicitTime
        }

        let hasTime = time != nil
        var due: LocalDateTime?
        var blockStart: LocalDateTime?
        var blockMinutes: Int?
        if date != nil || time != nil || repeatRule != nil {
            let baseTime = time ?? .midnight
            let d: LocalDate
            if let explicitDate = date {
                d = explicitDate
            } else if let rule = repeatRule {
                var startDay = today
                if let t = time, LocalDateTime(date: startDay, time: t) < now {
                    startDay = startDay.addingDays(1)
                }
                d = synthesizeAnchorDate(repeatRule: rule, startDay: startDay)
            } else {
                var fallbackDay = today
                if let t = time, LocalDateTime(date: fallbackDay, time: t) < now {
                    fallbackDay = fallbackDay.addingDays(1)
                }
                d = fallbackDay
            }
            if let startTime = time, let dur = parsedBlockMinutes, dur > 0 {
                let startDt = LocalDateTime(date: d, time: startTime)
                blockStart = startDt
                blockMinutes = dur
                due = startDt.addingMinutes(dur)
            } else {
                due = LocalDateTime(date: d, time: baseTime)
            }
        }

        let finalRemind = Reminders.normalize(remindOffsets)
        let finalPersistent = remindPersistent && !finalRemind.isEmpty
        let collapsed =
            text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = collapsed.isEmpty ? input.trimmingCharacters(in: .whitespacesAndNewlines) : collapsed

        return QuickAddResult(
            title: title,
            due: due,
            dueHasTime: hasTime,
            priority: priority,
            listName: listName,
            tags: tags,
            courseName: courseName,
            tokens: tokens,
            remindMinutesList: finalRemind,
            remindPersistent: finalPersistent,
            repeatRule: repeatRule,
            blockStart: blockStart,
            blockMinutes: blockMinutes,
            hasBodyText: !collapsed.isEmpty
        )
    }

    // MARK: - Token Spans & Single-Source Field Rewriting (Android QuickAddBar.kt Parity)

    private static let remindLeftDelims: Set<Character> = Set(",，。.;；:：、([【（")
    private static let remindRightDelims: Set<Character> = Set(",，。.;；:：、)]】）#@/!！")

    private static func isRemindBoundaryMatch(chars: [Character], start: Int, end: Int) -> Bool {
        let leftOk =
            start == 0
            || chars[start - 1].isWhitespace
            || remindLeftDelims.contains(chars[start - 1])
        let rightOk =
            end == chars.count
            || chars[end].isWhitespace
            || remindRightDelims.contains(chars[end])
        return leftOk && rightOk
    }

    private static func isAsciiWordChar(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39)
            || (v >= 0x41 && v <= 0x5A)
            || (v >= 0x61 && v <= 0x7A)
            || v == 0x5F
    }

    private static func isRepeatBoundaryMatch(chars: [Character], start: Int, end: Int, tokenText: String) -> Bool {
        if tokenText.hasSuffix("工作日") {
            return isRemindBoundaryMatch(chars: chars, start: start, end: end)
        }
        if let first = tokenText.first, isAsciiWordChar(first) {
            let leftOk = start == 0 || !isAsciiWordChar(chars[start - 1])
            let rightOk = end == chars.count || !isAsciiWordChar(chars[end])
            return leftOk && rightOk
        }
        return true
    }

    /// Matches parsed `tokens` to non-overlapping character spans in `text`, enforcing remind-keyword
    /// delimiter boundaries so substrings like `"提醒"` inside `"不提醒"` are never falsely highlighted or stripped.
    public static func tokenRanges(
        in text: String,
        tokens: [QuickToken]
    ) -> [QuickTokenSpan] {
        guard !text.isEmpty, !tokens.isEmpty else { return [] }
        let chars = Array(text)
        var indices: [String.Index] = []
        indices.reserveCapacity(chars.count + 1)
        var idx = text.startIndex
        while idx < text.endIndex {
            indices.append(idx)
            idx = text.index(after: idx)
        }
        indices.append(text.endIndex)

        var used = Array(repeating: false, count: chars.count)
        var spans: [QuickTokenSpan] = []
        spans.reserveCapacity(tokens.count)

        for token in tokens {
            let tokenChars = Array(token.text)
            guard !tokenChars.isEmpty, tokenChars.count <= chars.count else { continue }
            let limit = chars.count - tokenChars.count
            var from = 0
            while from <= limit {
                if chars[from] == tokenChars[0] {
                    var matched = true
                    if tokenChars.count > 1 {
                        for offset in 1..<tokenChars.count where chars[from + offset] != tokenChars[offset] {
                            matched = false
                            break
                        }
                    }
                    if matched {
                        let end = from + tokenChars.count
                        let overlaps = (from..<end).contains { used[$0] }
                        let boundaryOk: Bool
                        switch token.kind {
                        case .remind:
                            boundaryOk = isRemindBoundaryMatch(chars: chars, start: from, end: end)
                        case .repeat:
                            boundaryOk = isRepeatBoundaryMatch(
                                chars: chars, start: from, end: end, tokenText: token.text)
                        default:
                            boundaryOk = true
                        }
                        if !overlaps && boundaryOk {
                            for k in from..<end {
                                used[k] = true
                            }
                            let range = indices[from]..<indices[end]
                            let utf16Start = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
                            let utf16End = text.utf16.distance(from: text.startIndex, to: range.upperBound)
                            spans.append(QuickTokenSpan(token: token, range: range, utf16Range: utf16Start..<utf16End))
                            break
                        }
                    }
                }
                from += 1
            }
        }
        return spans
    }

    /// Parses `text` with `now` and `config` and returns non-overlapping `QuickTokenSpan`s.
    public static func tokenRanges(
        for text: String,
        now: LocalDateTime = .now(),
        config: QuickAddConfig = .default,
        ignoredTokens: Set<QuickToken> = []
    ) -> [QuickTokenSpan] {
        let parsed = parse(text, now: now, config: config, ignoredTokens: ignoredTokens)
        return tokenRanges(in: text, tokens: parsed.tokens)
    }

    /// Strips tokens matching `kinds` from `current` and optionally appends `add`, matching Android
    /// `rewriteQuickField`. Prefix prompts (`"#"`, `"@"`, `"/"`) omit trailing spaces and are idempotent.
    public static func rewriteQuickField(
        current: String,
        tokens: [QuickToken],
        kinds: Set<QuickTokenKind>,
        add: String?
    ) -> QuickFieldRewrite {
        let removeSpans = tokenRanges(in: current, tokens: tokens)
            .filter { kinds.contains($0.token.kind) }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }

        var rebuilt = ""
        rebuilt.reserveCapacity(current.count)
        var cursor = current.startIndex
        for span in removeSpans {
            rebuilt.append(contentsOf: current[cursor..<span.range.lowerBound])
            rebuilt.append(" ")
            cursor = span.range.upperBound
        }
        rebuilt.append(contentsOf: current[cursor..<current.endIndex])

        let trimmed =
            rebuilt
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let isPrefixPrompt = add == "#" || add == "@" || add == "/"
        let next: String
        if let add {
            if isPrefixPrompt && (trimmed == add || trimmed.hasSuffix(" \(add)")) {
                next = trimmed
            } else if trimmed.isEmpty {
                next = isPrefixPrompt ? add : "\(add) "
            } else if isPrefixPrompt {
                next = "\(trimmed) \(add)"
            } else {
                next = "\(trimmed) \(add) "
            }
        } else {
            next = trimmed
        }
        return QuickFieldRewrite(text: next, cursorUTF16: next.utf16.count)
    }

    /// Convenience overload of `rewriteQuickField` that parses `current` first.
    public static func rewriteQuickField(
        current: String,
        kinds: Set<QuickTokenKind>,
        add: String?,
        now: LocalDateTime = .now(),
        config: QuickAddConfig = .default
    ) -> QuickFieldRewrite {
        let parsed = parse(current, now: now, config: config)
        return rewriteQuickField(current: current, tokens: parsed.tokens, kinds: kinds, add: add)
    }

    /// Toggles a single `@tag` in `current`: removes the matching `@tag` span if already present,
    /// otherwise appends `@tag` via `rewriteQuickField`.
    public static func toggleTag(
        current: String,
        tokens: [QuickToken],
        tag: String
    ) -> QuickFieldRewrite {
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^@+", with: "", options: .regularExpression)
        guard !cleanTag.isEmpty else {
            return QuickFieldRewrite(text: current)
        }
        let matchingSpans = tokenRanges(in: current, tokens: tokens)
            .filter { span in
                span.token.kind == .tag
                    && String(span.token.text.dropFirst())
                        .localizedCaseInsensitiveCompare(cleanTag) == .orderedSame
            }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }

        if !matchingSpans.isEmpty {
            var rebuilt = ""
            rebuilt.reserveCapacity(current.count)
            var cursor = current.startIndex
            for span in matchingSpans {
                rebuilt.append(contentsOf: current[cursor..<span.range.lowerBound])
                rebuilt.append(" ")
                cursor = span.range.upperBound
            }
            rebuilt.append(contentsOf: current[cursor..<current.endIndex])
            let cleaned =
                rebuilt
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return QuickFieldRewrite(text: cleaned, cursorUTF16: cleaned.utf16.count)
        }
        return rewriteQuickField(current: current, tokens: tokens, kinds: [], add: "@\(cleanTag)")
    }

    /// Multi-line paste parser: indented or `- `/`+`/`* ` lines attach as subtasks of the previous top-level item.
    public static func parseLines(
        _ input: String,
        now: LocalDateTime,
        config: QuickAddConfig = .default,
        ignoredTokens: Set<QuickToken> = []
    ) -> [QuickBatchItem] {
        var out: [QuickBatchItem] = []
        var lastTop: Int?
        for raw in input.components(separatedBy: .newlines) {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let indented = raw.hasPrefix(" ") || raw.hasPrefix("\t") || raw.hasPrefix("\u{3000}")
            let dash = raw.firstMatch(of: dashLineRegex) != nil
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let body =
                trimmed
                .replacingOccurrences(
                    of: "^([-*•·]|\\d{1,2}[.、)）])\\s*",
                    with: "",
                    options: .regularExpression
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { continue }
            let parent = (indented || dash) ? lastTop : nil
            out.append(
                QuickBatchItem(
                    result: parse(body, now: now, config: config, ignoredTokens: ignoredTokens), parentIndex: parent))
            if parent == nil {
                lastTop = out.count - 1
            }
        }
        return out
    }
}
