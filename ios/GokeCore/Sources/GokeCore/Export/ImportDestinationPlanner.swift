import Foundation

/// Parsed target reference from a Goke share link, share code, or `goke://share` deep link.
public struct ParsedShareReference: Sendable, Hashable {
    public let code: String
    public let serverURL: String?

    public init(code: String, serverURL: String?) {
        self.code = code
        self.serverURL = serverURL
    }
}

/// Pure parser for Goke share codes, HTTP(S) share URLs, and `goke://share` deep links.
public enum TimetableShareLinkParser {
    private static let maxParseDepth = 2

    public static func isValidShareCode(_ code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...32).contains(trimmed.count) else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57)  // 0-9
                || (v >= 65 && v <= 90)  // A-Z
                || (v >= 97 && v <= 122)  // a-z
                || v == 45  // -
                || v == 95  // _
        }
    }

    public static func parseShareInput(_ rawInput: String) -> ParsedShareReference? {
        parseShareInput(rawInput, depth: 0)
    }

    private static func parseShareInput(_ rawInput: String, depth: Int) -> ParsedShareReference? {
        guard depth <= maxParseDepth else { return nil }
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if isValidShareCode(trimmed) {
            return ParsedShareReference(code: trimmed, serverURL: nil)
        }

        if let urlString = extractFirstURL(from: trimmed),
            let parsed = parseShareURL(urlString, depth: depth)
        {
            return parsed
        }

        if let parsed = parseShareURL(trimmed, depth: depth) {
            return parsed
        }

        return nil
    }

    private static func extractFirstURL(from text: String) -> String? {
        let pattern = "(?:https?|goke)://[A-Za-z0-9._~:/?#\\[\\]@!$&'*+,;=%-]+"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
            let swiftRange = Range(match.range, in: text)
        else {
            return nil
        }
        var found = String(text[swiftRange])
        while let last = found.last, ".,;:!?)]}>".contains(last) {
            found.removeLast()
        }
        return found
    }

    public static func parseShareURL(_ rawURL: String, depth: Int = 0) -> ParsedShareReference? {
        guard depth <= maxParseDepth,
            let comps = URLComponents(string: rawURL),
            let scheme = comps.scheme?.lowercased()
        else {
            return nil
        }

        func queryValue(_ name: String) -> String? {
            comps.queryItems?
                .first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let segments = comps.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        if scheme == "goke" {
            let host = (comps.host ?? "").lowercased()
            guard host == "share" else { return nil }
            if let embedded = queryValue("url"), !embedded.isEmpty {
                guard depth < maxParseDepth else { return nil }
                return parseShareInput(embedded, depth: depth + 1)
            }
            let server = queryValue("server")
            if let code = queryValue("code"), isValidShareCode(code) {
                return ParsedShareReference(code: code, serverURL: server)
            }
            if let seg = segments.first, isValidShareCode(seg) {
                return ParsedShareReference(code: seg, serverURL: server)
            }
            return nil
        }

        guard scheme == "http" || scheme == "https",
            let host = comps.host, !host.isEmpty
        else {
            return nil
        }

        let origin: String
        if let port = comps.port {
            origin = "\(scheme)://\(host):\(port)"
        } else {
            origin = "\(scheme)://\(host)"
        }

        if let code = queryValue("code"), isValidShareCode(code) {
            return ParsedShareReference(code: code, serverURL: origin)
        }

        if segments.count >= 2 && segments[0].lowercased() == "s" && isValidShareCode(segments[1]) {
            return ParsedShareReference(code: segments[1], serverURL: origin)
        }
        if segments.count >= 4
            && segments[0].lowercased() == "api"
            && segments[1].lowercased() == "v1"
            && segments[2].lowercased() == "share"
            && isValidShareCode(segments[3])
        {
            return ParsedShareReference(code: segments[3], serverURL: origin)
        }
        if segments.count >= 2 && segments[0].lowercased() == "share" && isValidShareCode(segments[1]) {
            return ParsedShareReference(code: segments[1], serverURL: origin)
        }
        return nil
    }
}

/// Destination mode for timetable file and share-link imports.
public enum ImportTargetMode: String, CaseIterable, Identifiable, Sendable {
    case newReference
    case existingSemester
    case autoPrimary

    public var id: String { rawValue }
}

/// Unified destination resolver and `ChangeSet` planner for share-link, WakeUp, XLSX, and ICS timetable imports.
public enum ImportDestinationPlanner {
    public static func sortedActiveSemesters(from snapshot: AppSnapshot) -> [Semester] {
        snapshot.semesters
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
                if lhs.isReference != rhs.isReference { return !lhs.isReference }
                return lhs.week1Monday > rhs.week1Monday
            }
    }

    public static func defaultTargetMode(
        activeSemesters: [Semester],
        isShareImport: Bool,
        targetSemesterId: String? = nil
    ) -> ImportTargetMode {
        if let targetId = targetSemesterId, activeSemesters.contains(where: { $0.id == targetId }) {
            return .existingSemester
        }
        if activeSemesters.isEmpty {
            return .autoPrimary
        }
        return isShareImport ? .newReference : .existingSemester
    }

    public static func initialSelectedSemesterId(
        activeSemesters: [Semester],
        currentSemester: Semester?,
        targetSemesterId: String? = nil
    ) -> String? {
        if let targetId = targetSemesterId, activeSemesters.contains(where: { $0.id == targetId }) {
            return targetId
        }
        return currentSemester?.id ?? activeSemesters.first?.id
    }

    public static func resolveTargetSemester(
        mode: ImportTargetMode,
        existingSemester: Semester?,
        baseFallbackSemester: Semester?,
        newSemesterId: String = UUID().uuidString.lowercased(),
        referenceName: String,
        autoPrimaryName: String,
        fallbackWeek1Monday: LocalDate,
        now: Int64,
        applyMetadata: Bool = false,
        suggestedWeek1Monday: LocalDate? = nil,
        suggestedTotalWeeks: Int? = nil,
        suggestedPeriods: [PeriodTime] = [],
        maxWeek: Int = 0
    ) -> Semester {
        let fallbackMonday = (baseFallbackSemester?.week1Monday ?? fallbackWeek1Monday).startOfWeekMonday
        let fallbackWeeks = baseFallbackSemester?.totalWeeks ?? 20
        let fallbackPeriods =
            (baseFallbackSemester?.periods.isEmpty == false ? baseFallbackSemester?.periods : nil)
            ?? GdutPeriods.default

        switch mode {
        case .newReference:
            let monday = (applyMetadata ? suggestedWeek1Monday : nil) ?? fallbackMonday
            let baseWeeks = (applyMetadata ? suggestedTotalWeeks : nil) ?? fallbackWeeks
            let periods =
                (applyMetadata && !suggestedPeriods.isEmpty ? suggestedPeriods : nil) ?? fallbackPeriods
            return Semester(
                id: newSemesterId,
                name: referenceName,
                week1Monday: monday.startOfWeekMonday,
                totalWeeks: max(baseWeeks, maxWeek),
                periods: periods,
                isCurrent: false,
                isReference: true,
                updatedAt: now
            )

        case .autoPrimary:
            let monday = suggestedWeek1Monday ?? fallbackWeek1Monday
            let baseWeeks = suggestedTotalWeeks ?? 20
            let periods = suggestedPeriods.isEmpty ? GdutPeriods.default : suggestedPeriods
            return Semester(
                id: newSemesterId,
                name: autoPrimaryName,
                week1Monday: monday.startOfWeekMonday,
                totalWeeks: max(baseWeeks, maxWeek),
                periods: periods,
                isCurrent: true,
                isReference: false,
                updatedAt: now
            )

        case .existingSemester:
            guard var target = existingSemester else {
                return Semester.autoCreatedForImport(
                    name: autoPrimaryName,
                    week1Monday: suggestedWeek1Monday ?? fallbackWeek1Monday,
                    maxWeek: maxWeek,
                    now: now,
                    id: newSemesterId
                )
            }
            if applyMetadata {
                if let monday = suggestedWeek1Monday {
                    target.week1Monday = monday.startOfWeekMonday
                }
                if let tw = suggestedTotalWeeks {
                    target.totalWeeks = tw
                }
                if !suggestedPeriods.isEmpty {
                    target.periods = suggestedPeriods
                }
                target.updatedAt = now
            }
            return target
        }
    }

    public static func planShareImport(
        snapshot: AppSnapshot,
        mode: ImportTargetMode,
        existingSemester: Semester?,
        baseFallbackSemester: Semester?,
        imported: SharedTimetableImport,
        now: Int64,
        description: String? = nil,
        newSemesterId: String = UUID().uuidString.lowercased(),
        referenceName: String,
        autoPrimaryName: String = "默认学期",
        fallbackWeek1Monday: LocalDate = LocalDate.today().startOfWeekMonday,
        applySemesterMetadata: Bool = false,
        replaceImported: Bool = false
    ) -> ChangeSet {
        let isNewSemester = mode == .newReference || mode == .autoPrimary || existingSemester == nil
        let targetSemester = resolveTargetSemester(
            mode: mode,
            existingSemester: existingSemester,
            baseFallbackSemester: baseFallbackSemester,
            newSemesterId: newSemesterId,
            referenceName: referenceName,
            autoPrimaryName: autoPrimaryName,
            fallbackWeek1Monday: fallbackWeek1Monday,
            now: now,
            applyMetadata: isNewSemester ? true : applySemesterMetadata,
            suggestedWeek1Monday: imported.week1Monday,
            suggestedTotalWeeks: imported.totalWeeks,
            suggestedPeriods: imported.periods,
            maxWeek: imported.maxWeek
        )

        let basePlan = SharedTimetable.planImport(
            snapshot: snapshot,
            semester: isNewSemester ? targetSemester : existingSemester!,
            imported: imported,
            now: now,
            description: description,
            applySemesterMetadata: isNewSemester ? false : applySemesterMetadata,
            replaceImported: isNewSemester ? false : replaceImported
        )

        guard isNewSemester, !basePlan.isEmpty else {
            return basePlan
        }
        return ChangeSet(
            id: basePlan.id,
            description: basePlan.description,
            source: basePlan.source,
            createdAt: basePlan.createdAt,
            changes: [.add(after: .semester(targetSemester))] + basePlan.changes
        )
    }

    public static func planWakeUpImport(
        snapshot: AppSnapshot,
        mode: ImportTargetMode,
        existingSemester: Semester?,
        baseFallbackSemester: Semester?,
        imported: WakeUpImport,
        now: Int64,
        description: String? = nil,
        newSemesterId: String = UUID().uuidString.lowercased(),
        referenceName: String,
        autoPrimaryName: String = "默认学期",
        fallbackWeek1Monday: LocalDate = LocalDate.today().startOfWeekMonday,
        applySemesterMetadata: Bool = false,
        replaceImported: Bool = false
    ) -> ChangeSet {
        let desc = description ?? "导入 WakeUp 课表（\(imported.timetable.courses.count) 门）"
        return planTimetableCoursesImport(
            snapshot: snapshot,
            mode: mode,
            existingSemester: existingSemester,
            baseFallbackSemester: baseFallbackSemester,
            courses: imported.timetable.courses,
            maxWeek: imported.timetable.maxWeek,
            now: now,
            description: desc,
            newSemesterId: newSemesterId,
            referenceName: referenceName,
            autoPrimaryName: autoPrimaryName,
            fallbackWeek1Monday: fallbackWeek1Monday,
            applyMetadata: mode == .autoPrimary ? true : applySemesterMetadata,
            suggestedWeek1Monday: imported.week1Monday,
            suggestedTotalWeeks: imported.totalWeeks,
            suggestedPeriods: imported.periods,
            replaceImported: replaceImported
        )
    }

    public static func planTimetableCoursesImport(
        snapshot: AppSnapshot,
        mode: ImportTargetMode,
        existingSemester: Semester?,
        baseFallbackSemester: Semester?,
        courses: [Course],
        maxWeek: Int,
        now: Int64,
        description: String,
        newSemesterId: String = UUID().uuidString.lowercased(),
        referenceName: String,
        autoPrimaryName: String = "默认学期",
        fallbackWeek1Monday: LocalDate = LocalDate.today().startOfWeekMonday,
        applyMetadata: Bool = false,
        suggestedWeek1Monday: LocalDate? = nil,
        suggestedTotalWeeks: Int? = nil,
        suggestedPeriods: [PeriodTime] = [],
        replaceImported: Bool = false
    ) -> ChangeSet {
        let isNewSemester = mode == .newReference || mode == .autoPrimary || existingSemester == nil
        let targetSemester = resolveTargetSemester(
            mode: mode,
            existingSemester: existingSemester,
            baseFallbackSemester: baseFallbackSemester,
            newSemesterId: newSemesterId,
            referenceName: referenceName,
            autoPrimaryName: autoPrimaryName,
            fallbackWeek1Monday: fallbackWeek1Monday,
            now: now,
            applyMetadata: isNewSemester && mode == .autoPrimary ? true : applyMetadata,
            suggestedWeek1Monday: suggestedWeek1Monday,
            suggestedTotalWeeks: suggestedTotalWeeks,
            suggestedPeriods: suggestedPeriods,
            maxWeek: maxWeek
        )

        let coursePlan = ImportPlanner.planCourses(
            snapshot: snapshot,
            semester: targetSemester,
            imported: courses,
            now: now,
            description: description,
            replaceImported: isNewSemester ? false : replaceImported
        )

        var changes: [Change] = []
        if isNewSemester {
            if !coursePlan.isEmpty {
                changes.append(.add(after: .semester(targetSemester)))
            }
        } else if let before = existingSemester,
            before.week1Monday != targetSemester.week1Monday
                || before.totalWeeks != targetSemester.totalWeeks
                || before.periods != targetSemester.periods
        {
            changes.append(.modify(before: .semester(before), after: .semester(targetSemester)))
        }
        changes.append(contentsOf: coursePlan.changes)

        return ChangeSet(
            description: description,
            source: .IMPORT,
            createdAt: now,
            changes: changes
        )
    }
}
