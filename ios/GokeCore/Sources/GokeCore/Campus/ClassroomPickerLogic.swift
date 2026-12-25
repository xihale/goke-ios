import Foundation

public enum BuildingCategory: Int, Sendable, CaseIterable, Comparable {
    case teaching = 0
    case engineering = 1
    case lab = 2
    case other = 3

    public static func < (lhs: BuildingCategory, rhs: BuildingCategory) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .teaching: "教学楼"
        case .engineering: "工学馆"
        case .lab: "实验楼"
        case .other: "其他楼栋"
        }
    }
}

public enum ClassroomStatus: String, Sendable, Equatable, Hashable {
    case fullFree
    case partialFree
    case fullOccupied
    case unknown

    public var badgeLabel: String {
        badgeLabel(isPeriodScoped: false)
    }

    public func badgeLabel(isPeriodScoped: Bool) -> String {
        switch self {
        case .fullFree: isPeriodScoped ? "所选空闲" : "全天空闲"
        case .partialFree: "部分空闲"
        case .fullOccupied: isPeriodScoped ? "所选满" : "全天满"
        case .unknown: "未知"
        }
    }
}

public enum ClassroomPickerLogic {
    private static let chineseDigits: [Character: Int] = [
        "一": 1,
        "二": 2,
        "三": 3,
        "四": 4,
        "五": 5,
        "六": 6,
        "七": 7,
        "八": 8,
        "九": 9,
    ]

    public static func campusOrder(campusCode: String, campusName: String) -> Int {
        let code = campusCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if code == "1" || campusName.contains("大学城") { return 0 }
        if code == "2" || campusName.contains("龙洞") { return 1 }
        if code == "3" || campusName.contains("东风路") { return 2 }
        if code == "4" || campusName.contains("番禺") { return 3 }
        if code == "108291461" || campusName.contains("揭阳") { return 4 }
        return 5
    }

    public static func sortedCampuses(_ buildings: [ClassroomBuilding]) -> [String] {
        let grouped = Dictionary(
            grouping: buildings.filter { !$0.campusName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            by: { $0.campusName }
        )
        return
            grouped
            .sorted { lhs, rhs in
                let leftFirst = lhs.value.first
                let rightFirst = rhs.value.first
                let leftOrder = campusOrder(
                    campusCode: leftFirst?.campusCode ?? "",
                    campusName: leftFirst?.campusName ?? lhs.key
                )
                let rightOrder = campusOrder(
                    campusCode: rightFirst?.campusCode ?? "",
                    campusName: rightFirst?.campusName ?? rhs.key
                )
                if leftOrder != rightOrder { return leftOrder < rightOrder }
                return compareNatural(lhs.key, rhs.key) < 0
            }
            .map(\.key)
    }

    public static func classifyBuilding(_ name: String) -> BuildingCategory {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("教学") || hasPrefixDigit(trimmed, prefix: "教") {
            return .teaching
        }
        if trimmed.contains("工学") || hasPrefixDigit(trimmed, prefix: "工") {
            return .engineering
        }
        if trimmed.contains("实验") || hasPrefixDigit(trimmed, prefix: "实") {
            return .lab
        }
        return .other
    }

    public static func categoriesForCampus(
        _ buildings: [ClassroomBuilding],
        campusName: String?
    ) -> [(category: BuildingCategory, buildings: [ClassroomBuilding])] {
        let scoped: [ClassroomBuilding]
        if let campusName {
            scoped = buildings.filter { $0.campusName == campusName }
        } else {
            scoped = buildings
        }
        return Dictionary(grouping: scoped, by: { classifyBuilding($0.name) })
            .sorted { $0.key < $1.key }
            .map { (category: $0.key, buildings: sortBuildings($0.value)) }
    }

    public static func sortBuildings(_ buildings: [ClassroomBuilding]) -> [ClassroomBuilding] {
        buildings.sorted { a, b in
            let catA = classifyBuilding(a.name)
            let catB = classifyBuilding(b.name)
            if catA != catB { return catA < catB }

            let numA = extractBuildingNumber(a.name)
            let numB = extractBuildingNumber(b.name)
            if let numA, let numB, numA != numB { return numA < numB }
            if (numA != nil) != (numB != nil) { return numA != nil }

            let nameCmp = compareNatural(a.name, b.name)
            if nameCmp != 0 { return nameCmp < 0 }

            let keyA = a.number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? a.code : a.number
            let keyB = b.number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? b.code : b.number
            return compareNatural(keyA, keyB) < 0
        }
    }

    public static func sortRooms(_ rooms: [ClassroomRoom]) -> [ClassroomRoom] {
        rooms.sorted { a, b in
            let cmp = compareNatural(a.name, b.name)
            if cmp != 0 { return cmp < 0 }
            return compareNatural(a.code, b.code) < 0
        }
    }

    public static func extractBuildingNumber(_ name: String) -> Int? {
        var digits = ""
        for ch in name {
            if ch.isASCII && ch.isNumber {
                digits.append(ch)
            } else if !digits.isEmpty {
                break
            }
        }
        if !digits.isEmpty, let value = Int(digits) {
            return value
        }

        var chinese = ""
        for ch in name {
            if chineseDigits[ch] != nil || ch == "十" {
                chinese.append(ch)
            } else if !chinese.isEmpty {
                break
            }
        }
        guard !chinese.isEmpty else { return nil }
        return parseChineseNumber(chinese)
    }

    public static func parseChineseNumber(_ raw: String) -> Int? {
        guard !raw.isEmpty else { return nil }
        let chars = Array(raw)
        guard let tenIndex = chars.firstIndex(of: "十") else {
            return chars.count == 1 ? chineseDigits[chars[0]] : nil
        }

        let tens: Int
        if tenIndex == 0 {
            tens = 1
        } else if let value = chineseDigits[chars[tenIndex - 1]] {
            tens = value
        } else {
            return nil
        }

        let ones: Int
        if tenIndex == chars.count - 1 {
            ones = 0
        } else if let value = chineseDigits[chars[tenIndex + 1]] {
            ones = value
        } else {
            return nil
        }

        return tens * 10 + ones
    }

    public static func compareNatural(_ a: String, _ b: String) -> Int {
        let tokensA = naturalTokens(a.trimmingCharacters(in: .whitespacesAndNewlines))
        let tokensB = naturalTokens(b.trimmingCharacters(in: .whitespacesAndNewlines))
        let limit = min(tokensA.count, tokensB.count)
        for idx in 0..<limit {
            let ta = tokensA[idx]
            let tb = tokensB[idx]
            let cmp: Int
            if let na = Int(ta), let nb = Int(tb), ta.allSatisfy({ $0.isASCII && $0.isNumber }),
                tb.allSatisfy({ $0.isASCII && $0.isNumber })
            {
                cmp = na < nb ? -1 : (na > nb ? 1 : 0)
            } else {
                let result = ta.caseInsensitiveCompare(tb)
                cmp = result == .orderedAscending ? -1 : (result == .orderedDescending ? 1 : 0)
            }
            if cmp != 0 { return cmp }
        }
        if tokensA.count == tokensB.count { return 0 }
        return tokensA.count < tokensB.count ? -1 : 1
    }

    private static func scopedPeriods(for targetPeriods: Set<Int>) -> [Int] {
        if targetPeriods.isEmpty {
            return Array(1...12)
        }
        return targetPeriods.filter { (1...12).contains($0) }.sorted()
    }

    /// Returns whether a room is free for all `targetPeriods` (or has at least one free period
    /// across 1...12 when `targetPeriods` is empty).
    public static func isRoomFree(occupiedPeriods: Set<Int>, targetPeriods: Set<Int>) -> Bool {
        if targetPeriods.isEmpty {
            return (1...12).contains { !occupiedPeriods.contains($0) }
        }
        let scope = scopedPeriods(for: targetPeriods)
        return scope.allSatisfy { !occupiedPeriods.contains($0) }
    }

    /// Computes a room's status badge over `targetPeriods` when non-empty, or full-day 1...12 otherwise.
    public static func roomStatus(
        occupiedPeriods: Set<Int>,
        targetPeriods: Set<Int> = [],
        hasOccupancyData: Bool = true
    ) -> ClassroomStatus {
        guard hasOccupancyData else { return .unknown }
        let scope = scopedPeriods(for: targetPeriods)
        guard !scope.isEmpty else { return .fullFree }
        let occupiedCount = scope.filter { occupiedPeriods.contains($0) }.count
        switch occupiedCount {
        case 0: return .fullFree
        case scope.count: return .fullOccupied
        default: return .partialFree
        }
    }

    public static func roomStatus(
        occupancies: [ClassroomOccupancy],
        roomCode: String,
        roomName: String = "",
        targetPeriods: Set<Int> = [],
        hasOccupancyData: Bool = true
    ) -> ClassroomStatus {
        guard hasOccupancyData else { return .unknown }
        var occupied = Set<Int>()
        for occ in occupancies where occ.roomCode == roomCode || (!roomName.isEmpty && occ.roomName == roomName) {
            occupied.formUnion(occ.periods)
        }
        return roomStatus(occupiedPeriods: occupied, targetPeriods: targetPeriods, hasOccupancyData: true)
    }

    public static func freeCount(
        occupiedPeriods: Set<Int>,
        targetPeriods: Set<Int> = [],
        hasOccupancyData: Bool = true
    ) -> Int {
        guard hasOccupancyData else { return 0 }
        let scope = scopedPeriods(for: targetPeriods)
        return scope.filter { !occupiedPeriods.contains($0) }.count
    }

    public static func freeRatio(
        occupiedPeriods: Set<Int>,
        targetPeriods: Set<Int> = [],
        hasOccupancyData: Bool = true
    ) -> Double {
        guard hasOccupancyData else { return 0 }
        let scope = scopedPeriods(for: targetPeriods)
        guard !scope.isEmpty else { return 1.0 }
        return Double(freeCount(occupiedPeriods: occupiedPeriods, targetPeriods: targetPeriods, hasOccupancyData: true))
            / Double(scope.count)
    }

    /// Maps a horizontal touch X inside the 12-period grouped strip (1–4 | 5–9 | 10–12) to period 1...12.
    public static func periodIndexAtX(_ x: Double, width: Double, gap: Double, groupGap: Double) -> Int {
        guard width > 0 else { return 1 }
        let pillW = max(1.0, (width - 9.0 * gap - 2.0 * groupGap) / 12.0)
        var cursor = 0.0
        for p in 1...12 {
            let end = cursor + pillW
            let nextGap: Double
            if p == 4 || p == 9 {
                nextGap = groupGap
            } else if p < 12 {
                nextGap = gap
            } else {
                nextGap = 0.0
            }
            if x < end + nextGap * 0.5 || p == 12 {
                return p
            }
            cursor = end + nextGap
        }
        return 12
    }

    public static func applyPeriodDrag(
        baseSelected: Set<Int>,
        anchorPeriod: Int,
        currentPeriod: Int,
        selectMode: Bool
    ) -> Set<Int> {
        let lo = min(12, max(1, min(anchorPeriod, currentPeriod)))
        let hi = min(12, max(1, max(anchorPeriod, currentPeriod)))
        let range = Set(lo...hi)
        return selectMode ? baseSelected.union(range) : baseSelected.subtracting(range)
    }

    public static func formatPeriodSpans(_ periods: Set<Int>) -> String {
        let sorted = periods.filter { (1...12).contains($0) }.sorted()
        guard let first = sorted.first else { return "" }
        var spans: [String] = []
        var start = first
        var prev = first
        for cur in sorted.dropFirst() {
            if cur != prev + 1 {
                spans.append(start == prev ? "\(start)" : "\(start)–\(prev)")
                start = cur
            }
            prev = cur
        }
        spans.append(start == prev ? "\(start)" : "\(start)–\(prev)")
        return spans.joined(separator: "、")
    }

    private static func hasPrefixDigit(_ string: String, prefix: Character) -> Bool {
        var iterator = string.makeIterator()
        guard let first = iterator.next(), first == prefix, let second = iterator.next() else {
            return false
        }
        return second.isASCII && second.isNumber
    }

    private static func naturalTokens(_ input: String) -> [String] {
        guard !input.isEmpty else { return [] }
        var tokens: [String] = []
        var current = ""
        var currentIsDigit = false

        for ch in input {
            let isDigit = ch.isASCII && ch.isNumber
            if current.isEmpty {
                current.append(ch)
                currentIsDigit = isDigit
            } else if isDigit == currentIsDigit {
                current.append(ch)
            } else {
                tokens.append(current)
                current = String(ch)
                currentIsDigit = isDigit
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
