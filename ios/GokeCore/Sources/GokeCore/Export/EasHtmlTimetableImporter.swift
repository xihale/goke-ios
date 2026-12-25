import Foundation
import GokeCoreModel

#if canImport(CoreFoundation)
    import CoreFoundation
#endif
#if os(Linux)
    import Glibc
#endif

/// Offline Chinese EAS HTML timetable parser supporting UTF-8 and GBK/GB18030 encodings
/// and common Zhengfang, Qiangzhi, URP, and GDUT JXFW table structures.
public enum EasHtmlTimetableImporter {
    private static var metaCharsetRegex: Regex<(Substring, Substring)> {
        /charset\s*=\s*["']?\s*([A-Za-z0-9_\-]+)/.ignoresCase()
    }
    private static var commentRegex: Regex<Substring> { /<!--[\s\S]*?-->/ }
    private static var scriptRegex: Regex<Substring> { /<script\b[^>]*>[\s\S]*?<\/script>/.ignoresCase() }
    private static var styleRegex: Regex<Substring> { /<style\b[^>]*>[\s\S]*?<\/style>/.ignoresCase() }
    private static var tableRegex: Regex<Substring> { /<table\b[^>]*>[\s\S]*?<\/table>/.ignoresCase() }
    private static var trRegex: Regex<(Substring, Substring)> { /<tr\b[^>]*>([\s\S]*?)<\/tr>/.ignoresCase() }
    private static var cellRegex: Regex<(Substring, Substring, Substring, Substring)> {
        /<(td|th)\b([^>]*)>([\s\S]*?)<\/\1>/.ignoresCase()
    }
    private static var rowspanRegex: Regex<(Substring, Substring)> {
        /rowspan\s*=\s*["']?(\d+)/.ignoresCase().asciiOnlyDigits()
    }
    private static var colspanRegex: Regex<(Substring, Substring)> {
        /colspan\s*=\s*["']?(\d+)/.ignoresCase().asciiOnlyDigits()
    }
    private static var kbcontentRegex: Regex<(Substring, Substring)> {
        /<div\b[^>]*class\s*=\s*["'][^"']*\bkbcontent\b[^"']*["'][^>]*>([\s\S]*?)<\/div>/.ignoresCase()
    }
    private static var timetableConRegex: Regex<(Substring, Substring)> {
        /<div\b[^>]*class\s*=\s*["'][^"']*\btimetable_con\b[^"']*["'][^>]*>([\s\S]*?)<\/div>/.ignoresCase()
    }
    private static var fontTitleRegex: Regex<(Substring, Substring, Substring)> {
        /<font\b[^>]*title\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)<\/font>/.ignoresCase()
    }
    private static var blockBreakRegex: Regex<Substring> {
        /<(?:br\s*\/?|\/p|\/div|\/li|\/tr|\/h[1-6])\b[^>]*>/.ignoresCase()
    }
    private static var doubleBrRegex: Regex<Substring> {
        /(?:<br\s*\/?>\s*){2,}/.ignoresCase()
    }
    private static var tagRegex: Regex<Substring> { /<[^>]+>/ }
    private static var numEntityRegex: Regex<(Substring, Substring)> { /&#(\d+);/.asciiOnlyDigits() }
    private static var hexEntityRegex: Regex<(Substring, Substring)> { /&#x([0-9a-fA-F]+);/ }
    private static var dayHeaderRegex: Regex<(Substring, Substring)> { /(?:星期|周)([一二三四五六日天])/ }
    private static var periodRangeRegex: Regex<(Substring, Substring, Substring)> {
        /(?:第\s*)?(\d{1,2})\s*[-~～—–至到,，、]\s*(\d{1,2})\s*节/.asciiOnlyDigits()
    }
    private static var periodSingleRegex: Regex<(Substring, Substring)> {
        /第?\s*(\d{1,2})\s*节/.asciiOnlyDigits()
    }
    private static var cnPeriodRegex: Regex<(Substring, Substring)> { /第?([一二三四五六七八九十]{1,3})大?节/ }
    private static var barePeriodRegex: Regex<(Substring, Substring, Substring?)> {
        /^0?(\d{1,2})(?:\s*[-~～—–]\s*0?(\d{1,2}))?$/.asciiOnlyDigits()
    }
    private static var bracketPeriodRegex: Regex<(Substring, Substring, Substring?)> {
        /[\[(（]\s*0?(\d{1,2})(?:\s*[-~～—–,，]\s*0?(\d{1,2}))?\s*节?\s*[\])）]/.asciiOnlyDigits()
    }
    private static var braceWeekRegex: Regex<(Substring, Substring)> { /\{([^}]*周[^}]*)\}/ }
    private static var hasWeekTokenRegex: Regex<Substring> {
        /(?:\d{1,2}\s*[-~～—–至到]\s*\d{1,2}|\d{1,2})\s*(?:\(\s*周\s*\)|周|\|\s*[单双]周)/.asciiOnlyDigits()
    }
    private static var parenWeekLabelRegex: Regex<Substring> { /\(\s*周\s*\)/ }
    private static var weekExprRegex: Regex<Substring> {
        /(?:第\s*)?\d{1,2}(?:\s*[-~～—–至到]\s*\d{1,2})?(?:\s*[,，、]\s*\d{1,2}(?:\s*[-~～—–至到]\s*\d{1,2})?)*\s*(?:周)?\s*(?:\(\s*[单双]周?\s*\)|[单双]周?)?/
            .asciiOnlyDigits()
    }
    private static var dividerLineRegex: Regex<Substring> { /^[-─—=]{4,}$/ }
    private static var qiangzhiSplitRegex: Regex<Substring> { /-{4,}/ }
    private static var jxfwJsonArrayRegex: Regex<Substring> { /\[\s*\{[\s\S]*?"kcmc"[\s\S]*?\}\s*\]/ }
    private static var roomHintRegex: Regex<Substring> {
        /(?:[教实楼室馆厅场区号栋幢座]|[A-Za-z]\d{2,4}|\d{3,4})/.asciiOnlyDigits()
    }
    private static var firstIntRegex: Regex<(Substring, Substring)> { /(\d{1,2})/.asciiOnlyDigits() }
    private static var leadingMarkerRegex: Regex<Substring> { /^[★☆●•·\s]+/ }

    private static let dayCharMap: [String: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7,
    ]
    private static let cnNumMap: [String: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6,
        "七": 7, "八": 8, "九": 9, "十": 10, "十一": 11, "十二": 12,
    ]

    private struct GridCell {
        let rawHtml: String
        let rowSpan: Int
        let colSpan: Int
        let isOrigin: Bool
    }

    private struct ParsedCourseItem {
        let name: String
        let dayOfWeek: Int
        let startPeriod: Int
        let endPeriod: Int
        let teacher: String
        let room: String
        let weeks: Set<Int>
    }

    private struct CourseKey: Hashable {
        let name: String
        let room: String
        let teacher: String
        let dayOfWeek: Int
        let startPeriod: Int
        let endPeriod: Int
    }

    /// Detects UTF-8 (with or without BOM) vs GBK/GB2312/GB18030 and decodes `data` into a `String`.
    public static func decodeHtmlData(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if data.count >= 3,
            data[data.startIndex] == 0xEF,
            data[data.startIndex + 1] == 0xBB,
            data[data.startIndex + 2] == 0xBF
        {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }

        let headData = data.prefix(4096)
        let asciiHead = String(data: headData, encoding: .isoLatin1) ?? ""
        let declaredCharset = asciiHead.firstMatch(of: metaCharsetRegex).map { String($0.output.1).lowercased() }

        if let declaredCharset, declaredCharset.hasPrefix("gb") || declaredCharset == "cp936" {
            if let gbk = decodeGB18030(data) {
                return gbk
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let gbk = decodeGB18030(data) {
            return gbk
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// General text decoding (strict UTF-8 first, falling back to GB18030 for GBK-saved CSVs).
    public static func decodeTextData(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if data.count >= 3,
            data[data.startIndex] == 0xEF,
            data[data.startIndex + 1] == 0xBB,
            data[data.startIndex + 2] == 0xBF
        {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let gbk = decodeGB18030(data) {
            return gbk
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeGB18030(_ data: Data) -> String? {
        #if canImport(CoreFoundation)
            let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
            return String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
        #elseif os(Linux)
            return decodeWithIconv(data, from: "GB18030") ?? decodeWithIconv(data, from: "GBK")
        #else
            return nil
        #endif
    }

    #if os(Linux)
        private static func decodeWithIconv(_ data: Data, from encoding: String) -> String? {
            let cd = iconv_open("UTF-8", encoding)
            guard cd != iconv_t(bitPattern: -1) else { return nil }
            defer { iconv_close(cd) }

            let inputBytes = Array(data)
            let outCapacity = max(64, inputBytes.count * 4)
            var outBuffer = [UInt8](repeating: 0, count: outCapacity)
            var result: String?

            inputBytes.withUnsafeBufferPointer { inBuf in
                outBuffer.withUnsafeMutableBufferPointer { outBuf in
                    let rawIn = UnsafeRawPointer(inBuf.baseAddress)?.assumingMemoryBound(to: CChar.self)
                    var inPtr = UnsafeMutablePointer<CChar>(mutating: rawIn)
                    var inBytesLeft = inBuf.count
                    var outPtr = UnsafeMutableRawPointer(outBuf.baseAddress)?.assumingMemoryBound(to: CChar.self)
                    var outBytesLeft = outBuf.count

                    let converted = iconv(cd, &inPtr, &inBytesLeft, &outPtr, &outBytesLeft)
                    if converted != UInt.max, inBytesLeft == 0 {
                        let written = outBuf.count - outBytesLeft
                        result = String(decoding: outBuf[0..<written], as: UTF8.self)
                    }
                }
            }
            return result
        }
    #endif

    /// Detects whether a filename or text snippet represents an HTML timetable file.
    public static func looksLikeHtml(filename: String, text: String) -> Bool {
        let lowerName = filename.lowercased()
        if lowerName.hasSuffix(".html") || lowerName.hasSuffix(".htm") {
            return true
        }
        let bomAndSpace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        let trimmed = text.trimmingCharacters(in: bomAndSpace)
        let head = String(trimmed.prefix(512)).lowercased()
        if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") {
            return true
        }
        let lower = trimmed.lowercased()
        return lower.contains("<table") && lower.contains("</table>") && lower.contains("<tr") && lower.contains("<td")
    }

    /// Detects whether a filename or raw bytes represent an HTML file (works on GBK bytes).
    public static func looksLikeHtmlData(filename: String, data: Data) -> Bool {
        let lowerName = filename.lowercased()
        if lowerName.hasSuffix(".html") || lowerName.hasSuffix(".htm") {
            return true
        }
        let probe = String(data: data.prefix(8192), encoding: .isoLatin1) ?? ""
        return looksLikeHtml(filename: filename, text: probe)
    }

    /// Parses raw HTML bytes (auto-detecting UTF-8 / GBK) into a `TimetableImport`.
    public static func `import`(
        data: Data,
        semester: Semester,
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        idGenerator: () -> String = { UUID().uuidString }
    ) -> ImportResult<TimetableImport> {
        guard !data.isEmpty else { return .failure("empty_html") }
        let html = decodeHtmlData(data)
        return importHtml(html, semester: semester, now: now, idGenerator: idGenerator)
    }

    /// Parses decoded HTML text into a `TimetableImport`.
    public static func importHtml(
        _ html: String,
        semester: Semester,
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        idGenerator: () -> String = { UUID().uuidString }
    ) -> ImportResult<TimetableImport> {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("empty_html")
        }

        var warnings: [String] = []
        var skipped: [String] = []
        var items: [ParsedCourseItem] = []

        // 1. Check for embedded GDUT JXFW JSON payload (`var kbxx = [...]`)
        items.append(contentsOf: parseEmbeddedJxfwJson(html))

        // 2. Strip scripts/styles/comments and parse <table> structures
        if items.isEmpty {
            let cleaned =
                html
                .replacing(commentRegex, with: "")
                .replacing(scriptRegex, with: "")
                .replacing(styleRegex, with: "")

            for tableMatch in cleaned.matches(of: tableRegex) {
                let tableHtml = String(tableMatch.output)
                let matrix = parseTableMatrix(tableHtml)
                guard matrix.count >= 2 else { continue }

                let gridResult = parseGridTable(matrix, warnings: &warnings, skipped: &skipped)
                if !gridResult.isEmpty {
                    items.append(contentsOf: gridResult)
                    continue
                }

                let listResult = parseListTable(matrix, warnings: &warnings, skipped: &skipped)
                if !listResult.isEmpty {
                    items.append(contentsOf: listResult)
                }
            }
        }

        guard !items.isEmpty else {
            return .failure("no_courses", warnings: warnings)
        }

        let imported = buildTimetableImport(
            items: items,
            semester: semester,
            now: now,
            idGenerator: idGenerator,
            skipped: skipped
        )
        return ImportResult(value: imported, warnings: warnings)
    }

    private static func parseEmbeddedJxfwJson(_ html: String) -> [ParsedCourseItem] {
        guard html.contains("\"kcmc\""),
            let match = html.firstMatch(of: jxfwJsonArrayRegex),
            let data = String(match.output).data(using: .utf8),
            let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else {
            return []
        }

        var out: [ParsedCourseItem] = []
        for obj in array {
            let name = (obj["kcmc"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let xqRaw = stringValue(obj["xq"])
            guard let dow = CourseCsvImporter.parseDayOfWeek(xqRaw) else { continue }
            let jcdm = stringValue(obj["jcdm2"]).isEmpty ? stringValue(obj["jcdm"]) : stringValue(obj["jcdm2"])
            guard let periods = parseJxfwPeriods(jcdm) else { continue }
            let zcs = stringValue(obj["zcs"]).isEmpty ? stringValue(obj["zc"]) : stringValue(obj["zcs"])
            let weeks = CourseCsvImporter.parseWeeks(zcs)
            guard !weeks.isEmpty else { continue }
            let teacher = stringValue(obj["teaxms"])
            let room = stringValue(obj["jxcdmc"])
            out.append(
                ParsedCourseItem(
                    name: name,
                    dayOfWeek: dow,
                    startPeriod: periods.0,
                    endPeriod: periods.1,
                    teacher: teacher,
                    room: room,
                    weeks: weeks
                )
            )
        }
        return out
    }

    private static func stringValue(_ value: Any?) -> String {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func parseJxfwPeriods(_ raw: String) -> (Int, Int)? {
        let nums =
            raw
            .components(separatedBy: CharacterSet(charactersIn: ",，-~ "))
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { (1...20).contains($0) }
        guard let minP = nums.min(), let maxP = nums.max() else { return nil }
        return (minP, maxP)
    }

    private static func parseTableMatrix(_ tableHtml: String) -> [[GridCell?]] {
        let trMatches = tableHtml.matches(of: trRegex)
        guard !trMatches.isEmpty else { return [] }

        var grid: [[GridCell?]] = []
        for (rowIdx, tr) in trMatches.enumerated() {
            while grid.count <= rowIdx { grid.append([]) }
            let rowHtml = String(tr.output.1)
            var colIdx = 0
            for cellMatch in rowHtml.matches(of: cellRegex) {
                let attrs = String(cellMatch.output.2)
                let body = String(cellMatch.output.3)
                let rowSpan = min(20, max(1, attrs.firstMatch(of: rowspanRegex).flatMap { Int($0.output.1) } ?? 1))
                let colSpan = min(14, max(1, attrs.firstMatch(of: colspanRegex).flatMap { Int($0.output.1) } ?? 1))

                while colIdx < grid[rowIdx].count && grid[rowIdx][colIdx] != nil {
                    colIdx += 1
                }
                for dr in 0..<rowSpan {
                    let targetRow = rowIdx + dr
                    while grid.count <= targetRow { grid.append([]) }
                    while grid[targetRow].count < colIdx + colSpan { grid[targetRow].append(nil) }
                    for dc in 0..<colSpan where grid[targetRow][colIdx + dc] == nil {
                        grid[targetRow][colIdx + dc] = GridCell(
                            rawHtml: body,
                            rowSpan: rowSpan,
                            colSpan: colSpan,
                            isOrigin: dr == 0 && dc == 0
                        )
                    }
                }
                colIdx += colSpan
            }
        }
        return grid
    }

    private static func parseGridTable(
        _ matrix: [[GridCell?]],
        warnings: inout [String],
        skipped: inout [String]
    ) -> [ParsedCourseItem] {
        var headerRowIdx = -1
        var dayCols: [Int: Int] = [:]

        for r in 0..<min(matrix.count, 5) {
            var found: [Int: Int] = [:]
            var usedDays: Set<Int> = []
            for (c, cell) in matrix[r].enumerated() {
                guard let cell, cell.isOrigin else { continue }
                let text = htmlToPlainText(cell.rawHtml).trimmingCharacters(in: .whitespacesAndNewlines)
                if let match = text.firstMatch(of: dayHeaderRegex),
                    let dow = dayCharMap[String(match.output.1)],
                    !usedDays.contains(dow)
                {
                    found[c] = dow
                    usedDays.insert(dow)
                }
            }
            if found.count >= 5 {
                headerRowIdx = r
                dayCols = found
                break
            }
        }
        guard headerRowIdx >= 0, let firstDayCol = dayCols.keys.min() else { return [] }

        var rowPeriods: [Int: ClosedRange<Int>] = [:]
        var fallbackPeriod = 1
        for r in (headerRowIdx + 1)..<matrix.count {
            if let detected = detectRowPeriodRange(row: matrix[r], firstDayCol: firstDayCol) {
                rowPeriods[r] = detected
                fallbackPeriod = detected.upperBound + 1
            } else {
                rowPeriods[r] = fallbackPeriod...fallbackPeriod
                fallbackPeriod += 1
            }
        }

        let sortedDayCols = dayCols.sorted { $0.key < $1.key }
        var items: [ParsedCourseItem] = []
        for r in (headerRowIdx + 1)..<matrix.count {
            let row = matrix[r]
            for (col, dow) in sortedDayCols {
                guard col < row.count, let cell = row[col], cell.isOrigin, let baseRange = rowPeriods[r] else {
                    continue
                }
                let endRowRange = rowPeriods[r + cell.rowSpan - 1]
                let cellPeriodRange: ClosedRange<Int>
                if cell.rowSpan > 1, let endRowRange, endRowRange.upperBound >= baseRange.lowerBound {
                    cellPeriodRange = baseRange.lowerBound...endRowRange.upperBound
                } else if cell.rowSpan > 1 && baseRange.lowerBound == baseRange.upperBound {
                    cellPeriodRange = baseRange.lowerBound...min(20, baseRange.lowerBound + cell.rowSpan - 1)
                } else {
                    cellPeriodRange = baseRange
                }

                items.append(
                    contentsOf: parseGridCell(
                        rawHtml: cell.rawHtml,
                        defaultDow: dow,
                        defaultPeriods: cellPeriodRange,
                        warnings: &warnings,
                        skipped: &skipped
                    )
                )
            }
        }
        return items
    }

    private static func detectRowPeriodRange(row: [GridCell?], firstDayCol: Int) -> ClosedRange<Int>? {
        let startCol = max(0, firstDayCol - 1)
        for c in stride(from: startCol, through: 0, by: -1) {
            guard c < row.count, let cell = row[c] else { continue }
            let text =
                htmlToPlainText(cell.rawHtml)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            if let m = text.firstMatch(of: periodRangeRegex),
                let a = Int(m.output.1), let b = Int(m.output.2),
                a >= 1, b >= a, b <= 20
            {
                return a...b
            }
            if let m = text.firstMatch(of: periodSingleRegex),
                let p = Int(m.output.1), (1...20).contains(p)
            {
                return p...p
            }
            if let m = text.firstMatch(of: cnPeriodRegex),
                let p = cnNumMap[String(m.output.1)], (1...20).contains(p)
            {
                if text.contains("大节") {
                    return ((p - 1) * 2 + 1)...(p * 2)
                }
                return p...p
            }
            if let m = text.wholeMatch(of: barePeriodRegex),
                let a = Int(m.output.1)
            {
                let b = m.output.2.flatMap { Int($0) } ?? a
                if a >= 1, b >= a, b <= 20 {
                    return a...b
                }
            }
        }
        return nil
    }

    private static func parseGridCell(
        rawHtml: String,
        defaultDow: Int,
        defaultPeriods: ClosedRange<Int>,
        warnings: inout [String],
        skipped: inout [String]
    ) -> [ParsedCourseItem] {
        let kbMatches = rawHtml.matches(of: kbcontentRegex)
        if !kbMatches.isEmpty {
            return kbMatches.flatMap {
                parseQiangzhiContent(
                    String($0.output.1),
                    defaultDow: defaultDow,
                    defaultPeriods: defaultPeriods,
                    warnings: &warnings,
                    skipped: &skipped
                )
            }
        }

        let conMatches = rawHtml.matches(of: timetableConRegex)
        if !conMatches.isEmpty {
            return conMatches.compactMap {
                parseGenericBlock(
                    lines: htmlToLines(String($0.output.1)),
                    defaultDow: defaultDow,
                    defaultPeriods: defaultPeriods,
                    warnings: &warnings,
                    skipped: &skipped
                )
            }
        }

        return splitIntoCourseBlocks(rawHtml).compactMap {
            parseGenericBlock(
                lines: $0,
                defaultDow: defaultDow,
                defaultPeriods: defaultPeriods,
                warnings: &warnings,
                skipped: &skipped
            )
        }
    }

    private static func parseQiangzhiContent(
        _ contentHtml: String,
        defaultDow: Int,
        defaultPeriods: ClosedRange<Int>,
        warnings: inout [String],
        skipped: inout [String]
    ) -> [ParsedCourseItem] {
        let rawBlocks = contentHtml.split(separator: qiangzhiSplitRegex).map(String.init)
        var out: [ParsedCourseItem] = []

        for blockHtml in rawBlocks {
            let plainLines = htmlToLines(blockHtml)
            guard !plainLines.isEmpty else { continue }

            var teacher = ""
            var room = ""
            var weekPeriodRaw = ""
            for m in blockHtml.matches(of: fontTitleRegex) {
                let title = decodeEntities(String(m.output.1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = htmlToPlainText(String(m.output.2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if (title.contains("老师") || title.contains("教师")) && teacher.isEmpty {
                    teacher = value
                } else if (title.contains("教室") || title.contains("地点")) && room.isEmpty {
                    room = value
                } else if (title.contains("周次") || title.contains("节次")) && weekPeriodRaw.isEmpty {
                    weekPeriodRaw = value
                }
            }

            guard
                let name = plainLines.first(where: {
                    !isNoiseLine($0) && $0 != teacher && $0 != room && $0 != weekPeriodRaw
                }),
                !name.isEmpty
            else { continue }

            let joined = plainLines.joined(separator: " ")
            let periods =
                extractPeriods(weekPeriodRaw)
                ?? extractPeriods(joined)
                ?? (defaultPeriods.lowerBound, defaultPeriods.upperBound)
            var weeks = extractWeeks(weekPeriodRaw)
            if weeks.isEmpty {
                weeks = extractWeeks(joined)
            }
            if weeks.isEmpty {
                warnings.append("未能解析周次：\(name)")
                skipped.append(name)
                continue
            }
            out.append(
                ParsedCourseItem(
                    name: name,
                    dayOfWeek: defaultDow,
                    startPeriod: periods.0,
                    endPeriod: periods.1,
                    teacher: teacher,
                    room: room,
                    weeks: weeks
                )
            )
        }
        return out
    }

    private static func splitIntoCourseBlocks(_ rawHtml: String) -> [[String]] {
        let normalized = rawHtml.replacing(doubleBrRegex, with: "\n---COURSE_SPLIT---\n")
        let lines = htmlToLines(normalized)
        guard !lines.isEmpty else { return [] }

        var blocks: [[String]] = []
        var current: [String] = []
        for line in lines {
            if line == "---COURSE_SPLIT---" || line.wholeMatch(of: dividerLineRegex) != nil {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current) }
        return blocks
    }

    private static func parseGenericBlock(
        lines: [String],
        defaultDow: Int,
        defaultPeriods: ClosedRange<Int>,
        warnings: inout [String],
        skipped: inout [String]
    ) -> ParsedCourseItem? {
        let cleaned = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !isNoiseLine($0) }
        guard !cleaned.isEmpty else { return nil }

        let joined = cleaned.joined(separator: " ")
        let weeks = extractWeeks(joined)
        if weeks.isEmpty {
            if cleaned.count >= 2 {
                warnings.append("未能解析周次：\(cleaned[0])")
                skipped.append(cleaned[0])
            }
            return nil
        }

        let name = cleanCourseName(cleaned[0])
        guard !name.isEmpty else { return nil }

        var dow = defaultDow
        var periods = (defaultPeriods.lowerBound, defaultPeriods.upperBound)
        var teacher = ""
        var room = ""
        var remaining: [String] = []

        for line in cleaned.dropFirst() {
            if let m = line.firstMatch(of: dayHeaderRegex), let d = dayCharMap[String(m.output.1)] {
                dow = d
            }
            if let p = extractPeriods(line) {
                periods = p
            }

            if let value = valueAfterPrefix(line, prefixes: ["教师：", "教师:", "老师：", "老师:"]) {
                teacher = value
            } else if let value = valueAfterPrefix(line, prefixes: ["教室：", "教室:", "地点：", "地点:", "上课地点：", "上课地点:"]) {
                room = value
            } else if valueAfterPrefix(line, prefixes: ["周次：", "周次:", "节次：", "节次:"]) != nil {
                continue
            } else if line.firstMatch(of: hasWeekTokenRegex) != nil
                || line.contains("{第")
                || line.firstMatch(of: periodRangeRegex) != nil
            {
                continue
            } else {
                remaining.append(line)
            }
        }

        if teacher.isEmpty && room.isEmpty && remaining.count >= 2 {
            let firstLooksRoom =
                remaining[0].firstMatch(of: roomHintRegex) != nil && remaining[1].firstMatch(of: roomHintRegex) == nil
            if firstLooksRoom {
                room = remaining[0]
                teacher = remaining[1]
            } else {
                teacher = remaining[0]
                room = remaining[1]
            }
        } else if remaining.count == 1 {
            let only = remaining[0]
            if room.isEmpty && only.firstMatch(of: roomHintRegex) != nil {
                room = only
            } else if teacher.isEmpty {
                teacher = only
            } else if room.isEmpty {
                room = only
            }
        }

        return ParsedCourseItem(
            name: name,
            dayOfWeek: dow,
            startPeriod: periods.0,
            endPeriod: periods.1,
            teacher: teacher,
            room: room,
            weeks: weeks
        )
    }

    private static func valueAfterPrefix(_ line: String, prefixes: [String]) -> String? {
        for prefix in prefixes where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func parseListTable(
        _ matrix: [[GridCell?]],
        warnings: inout [String],
        skipped: inout [String]
    ) -> [ParsedCourseItem] {
        var headerRowIdx = -1
        var nameCol: Int?
        var dayCol: Int?
        var periodCol: Int?
        var countCol: Int?
        var weeksCol: Int?
        var teacherCol: Int?
        var roomCol: Int?
        var buildingCol: Int?

        for r in 0..<min(matrix.count, 4) {
            var nC: Int?
            var dC: Int?
            var pC: Int?
            var cC: Int?
            var wC: Int?
            var tC: Int?
            var rC: Int?
            var bC: Int?

            for (c, cell) in matrix[r].enumerated() {
                guard let cell, cell.isOrigin else { continue }
                let h = htmlToPlainText(cell.rawHtml).filter { !$0.isWhitespace }
                if nC == nil && (h.contains("课程名") || h == "课程") {
                    nC = c
                } else if dC == nil && (h == "星期" || h == "周几" || h == "星期几") {
                    dC = c
                } else if pC == nil && (h == "节次" || h == "开始节次" || h == "起始节") {
                    pC = c
                } else if cC == nil && (h == "节数" || h == "持续节数") {
                    cC = c
                } else if wC == nil && (h.contains("周次") || h.contains("周数")) {
                    wC = c
                } else if tC == nil && (h.contains("教师") || h.contains("老师")) {
                    tC = c
                } else if bC == nil && h.contains("教学楼") {
                    bC = c
                } else if rC == nil && (h.contains("教室") || h.contains("地点")) {
                    rC = c
                }
            }
            if nC != nil && dC != nil && pC != nil && wC != nil {
                headerRowIdx = r
                nameCol = nC
                dayCol = dC
                periodCol = pC
                countCol = cC
                weeksCol = wC
                teacherCol = tC
                roomCol = rC
                buildingCol = bC
                break
            }
        }
        guard headerRowIdx >= 0, let nameCol, let dayCol, let periodCol, let weeksCol else {
            return []
        }

        var out: [ParsedCourseItem] = []
        for r in (headerRowIdx + 1)..<matrix.count {
            let row = matrix[r]
            let name = cellText(row, at: nameCol)
            guard !name.isEmpty else { continue }

            let dayRaw = cellText(row, at: dayCol)
            guard let dow = CourseCsvImporter.parseDayOfWeek(dayRaw) else {
                warnings.append("未能解析星期：\(name)")
                skipped.append(name)
                continue
            }

            let periodRaw = cellText(row, at: periodCol)
            let countRaw = countCol.map { cellText(row, at: $0) } ?? ""
            guard let periods = parseListPeriods(periodRaw: periodRaw, countRaw: countRaw) else {
                warnings.append("未能解析节次：\(name)")
                skipped.append(name)
                continue
            }

            let weeksRaw = cellText(row, at: weeksCol)
            var weeks = extractWeeks(weeksRaw)
            if weeks.isEmpty {
                weeks = CourseCsvImporter.parseWeeks(weeksRaw)
            }
            guard !weeks.isEmpty else {
                warnings.append("未能解析周次：\(name)")
                skipped.append(name)
                continue
            }

            let teacher = teacherCol.map { cellText(row, at: $0) } ?? ""
            let building = buildingCol.map { cellText(row, at: $0) } ?? ""
            let roomOnly = roomCol.map { cellText(row, at: $0) } ?? ""
            let room: String
            if !building.isEmpty && !roomOnly.isEmpty && !roomOnly.hasPrefix(building) {
                room = "\(building) \(roomOnly)"
            } else if !roomOnly.isEmpty {
                room = roomOnly
            } else {
                room = building
            }

            out.append(
                ParsedCourseItem(
                    name: cleanCourseName(name),
                    dayOfWeek: dow,
                    startPeriod: periods.0,
                    endPeriod: periods.1,
                    teacher: teacher,
                    room: room,
                    weeks: weeks
                )
            )
        }
        return out
    }

    private static func cellText(_ row: [GridCell?], at col: Int) -> String {
        guard col >= 0 && col < row.count, let cell = row[col] else { return "" }
        return htmlToPlainText(cell.rawHtml).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseListPeriods(periodRaw: String, countRaw: String) -> (Int, Int)? {
        if let p = extractPeriods(periodRaw) { return p }
        guard let m = periodRaw.firstMatch(of: firstIntRegex),
            let start = Int(m.output.1), (1...20).contains(start)
        else { return nil }
        let count = countRaw.firstMatch(of: firstIntRegex).flatMap { Int($0.output.1) } ?? 1
        let end = min(20, max(start, start + count - 1))
        return (start, end)
    }

    private static func extractPeriods(_ text: String) -> (Int, Int)? {
        if let m = text.firstMatch(of: periodRangeRegex),
            let a = Int(m.output.1), let b = Int(m.output.2),
            a >= 1, b >= a, b <= 20
        {
            return (a, b)
        }
        if let m = text.firstMatch(of: bracketPeriodRegex),
            let a = Int(m.output.1)
        {
            let b = m.output.2.flatMap { Int($0) } ?? a
            if a >= 1, b >= a, b <= 20 {
                return (a, b)
            }
        }
        return nil
    }

    private static func extractWeeks(_ text: String) -> Set<Int> {
        var out: Set<Int> = []
        for m in text.matches(of: braceWeekRegex) {
            let inner = String(m.output.1).replacingOccurrences(of: "|", with: "")
            out.formUnion(CourseCsvImporter.parseWeeks(inner))
        }
        if !out.isEmpty { return out }

        let strippedPeriods =
            text
            .replacing(bracketPeriodRegex, with: " ")
            .replacing(periodRangeRegex, with: " ")
            .replacing(periodSingleRegex, with: " ")

        if strippedPeriods.firstMatch(of: hasWeekTokenRegex) != nil || strippedPeriods.contains("周") {
            let cleaned =
                strippedPeriods
                .replacing(dayHeaderRegex, with: " ")
                .replacing(parenWeekLabelRegex, with: "周")
            for m in cleaned.matches(of: weekExprRegex) {
                let candidate = String(m.output).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.contains("周") || candidate.contains("单") || candidate.contains("双") {
                    out.formUnion(CourseCsvImporter.parseWeeks(candidate))
                }
            }
        }
        return out
    }

    private static func cleanCourseName(_ raw: String) -> String {
        raw.replacing(leadingMarkerRegex, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isNoiseLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "&nbsp;" || t == "\u{00A0}" || t.wholeMatch(of: dividerLineRegex) != nil
    }

    private static func htmlToLines(_ html: String) -> [String] {
        let withBreaks = html.replacing(blockBreakRegex, with: "\n")
        let noTags = withBreaks.replacing(tagRegex, with: "")
        let decoded = decodeEntities(noTags)
        return
            decoded
            .split(separator: "\n")
            .map { $0.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func htmlToPlainText(_ html: String) -> String {
        htmlToLines(html).joined(separator: "\n")
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out =
            text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")

        out = out.replacing(numEntityRegex) { m in
            if let code = UInt32(m.output.1), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return String(m.output.0)
        }
        out = out.replacing(hexEntityRegex) { m in
            if let code = UInt32(m.output.1, radix: 16), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return String(m.output.0)
        }
        return out
    }

    private static func buildTimetableImport(
        items: [ParsedCourseItem],
        semester: Semester,
        now: Int64,
        idGenerator: () -> String,
        skipped: [String]
    ) -> TimetableImport {
        var byKey: [CourseKey: Set<Int>] = [:]
        var keyOrder: [CourseKey] = []
        for item in items {
            let key = CourseKey(
                name: item.name,
                room: item.room,
                teacher: item.teacher,
                dayOfWeek: item.dayOfWeek,
                startPeriod: item.startPeriod,
                endPeriod: item.endPeriod
            )
            if byKey[key] == nil {
                keyOrder.append(key)
            }
            byKey[key, default: []].formUnion(item.weeks)
        }

        let colors = Palette.assign(names: keyOrder.map(\.name))
        let courses: [Course] = keyOrder.map { k in
            Course(
                id: idGenerator(),
                semesterId: semester.id,
                name: k.name,
                teacher: k.teacher,
                room: k.room,
                dayOfWeek: k.dayOfWeek,
                startPeriod: k.startPeriod,
                endPeriod: k.endPeriod,
                weeks: byKey[k] ?? [],
                colorIndex: colors[k.name] ?? 0,
                source: .IMPORT,
                updatedAt: now
            )
        }
        let maxWeek = courses.flatMap(\.weeks).max() ?? 0
        return TimetableImport(courses: courses, maxWeek: maxWeek, skipped: skipped)
    }
}
