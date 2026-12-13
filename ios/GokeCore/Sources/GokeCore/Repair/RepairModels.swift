import Foundation
import GokeCoreModel

// MARK: - General Affairs Repair (`Repair`) Domain Models (matches `core/repair/RepairModels.kt`)

/// General Affairs Repair page loading/submission phase.
public enum RepairPhase: String, Sendable, Hashable, Codable {
    case idle
    case loading
    case submitting
    case error
}

/// Categorized errors for General Affairs Repair (`Repair`) adapter operations.
public enum RepairErrorKind: String, Sendable, Hashable, Codable {
    case network
    case credentials
    case session
    case validation
    case protocolError
    case unsupported
    case other
}

public struct RepairError: Error, Sendable, Hashable, LocalizedError {
    public let message: String
    public let kind: RepairErrorKind

    public init(_ message: String, kind: RepairErrorKind = .other) {
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? { message }
}

/// Business constants for General Affairs Repair forms.
public enum RepairConstants {
    /// Dormitory AC fault subtype ID: requires selecting `ktBrand` when chosen.
    public static let acFaultTypeId: String = "lbs323"

    /// Official AC brand options.
    public static let acBrands: [String] = ["美的", "格力", "小天鹅", "TCL", "其他"]

    public static let maxPhotos: Int = 6
    public static let maxContentLength: Int = 300
    public static let maxAddressLength: Int = 60
    public static let maxPhoneLength: Int = 30
    public static let maxRatingMemoLength: Int = 300
    public static let autoCompleteDays: Int = 14
}

/// Campus / area dictionary item (`getschool.php`).
public struct RepairSchool: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Building dictionary item (`getbuilding.php`).
public struct RepairBuilding: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Fault subtype (`getwxtype.php`).
public struct RepairFaultType: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var largeName: String
    public var requiresAcBrand: Bool

    public init(
        id: String,
        name: String,
        largeName: String,
        requiresAcBrand: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.largeName = largeName
        self.requiresAcBrand = requiresAcBrand ?? (id == RepairConstants.acFaultTypeId)
    }
}

/// Fault category group (`getwxtype.php`).
public struct RepairCategoryGroup: Sendable, Hashable, Codable {
    public var largeName: String
    public var items: [RepairFaultType]

    public init(largeName: String, items: [RepairFaultType]) {
        self.largeName = largeName
        self.items = items
    }
}

/// My repair order list item (`getwybx.php`, 17 fields).
public struct RepairOrder: Sendable, Hashable, Codable, Identifiable {
    public static let autoCompleteDays: Int = RepairConstants.autoCompleteDays
    private static let terminalStatuses: Set<String> = ["已取消", "已完工", "已完成", "已评价"]

    public var id: Int
    public var num: Int
    public var dateCreated: String
    public var onTime: String
    public var schoolName: String
    public var buildingName: String
    public var address: String
    public var smallName: String
    public var content: String
    public var username: String
    public var userName: String
    public var phone: String
    public var statusName: String
    public var workerName: String
    public var workerPhone: String
    public var cancelTag: String
    public var valueTag: String

    public init(
        id: Int,
        num: Int = 0,
        dateCreated: String = "",
        onTime: String = "",
        schoolName: String = "",
        buildingName: String = "",
        address: String = "",
        smallName: String = "",
        content: String = "",
        username: String = "",
        userName: String = "",
        phone: String = "",
        statusName: String = "",
        workerName: String = "",
        workerPhone: String = "",
        cancelTag: String = "",
        valueTag: String = ""
    ) {
        self.id = id
        self.num = num
        self.dateCreated = dateCreated
        self.onTime = onTime
        self.schoolName = schoolName
        self.buildingName = buildingName
        self.address = address
        self.smallName = smallName
        self.content = content
        self.username = username
        self.userName = userName
        self.phone = phone
        self.statusName = statusName
        self.workerName = workerName
        self.workerPhone = workerPhone
        self.cancelTag = cancelTag
        self.valueTag = valueTag
    }

    public var canCancel: Bool {
        !cancelTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var canRate: Bool {
        !valueTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isActive: Bool {
        let trimmed = statusName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !Self.terminalStatuses.contains(trimmed)
    }

    /// Returns `true` when the server still reports an active status, but the order was created
    /// at least `autoCompleteDays` (14) days ago and should be locally auto-archived as completed.
    public func isAutoCompletedByAge(now: LocalDateTime = .now()) -> Bool {
        guard isActive, let created = Self.parseCreatedDateTime(dateCreated) else {
            return false
        }
        let cutoff = now.addingDays(-Self.autoCompleteDays)
        return created <= cutoff
    }

    /// Combines server status, user's locally-marked completed IDs, and the 14-day auto-complete rule.
    public func isEffectivelyActive(
        locallyCompletedIds: Set<String> = [],
        now: LocalDateTime = .now()
    ) -> Bool {
        guard isActive else { return false }
        if locallyCompletedIds.contains(String(id)) { return false }
        if isAutoCompletedByAge(now: now) { return false }
        return true
    }

    /// Parses `yyyy-MM-dd HH:mm:ss`, `yyyy-MM-dd HH:mm`, or `yyyy-MM-dd` timestamps returned by `hqgl`.
    public static func parseCreatedDateTime(_ raw: String) -> LocalDateTime? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let datePart = parts.first,
              let date = LocalDate.parse(String(datePart))
        else {
            return nil
        }
        if parts.count == 1 {
            return date.atTime(.midnight)
        }
        let timeStr = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let time = LocalTime.parse(timeStr) else {
            return nil
        }
        return date.atTime(time)
    }
}

/// Key-value field inside a repair order timeline node.
public struct RepairTimelineField: Sendable, Hashable, Codable {
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Single progress node in the repair timeline (`wybxdetail.php` `.repair-speed`).
public struct RepairTimelineNode: Sendable, Hashable, Codable {
    public var title: String
    public var time: String
    public var details: [RepairTimelineField]

    public init(
        title: String,
        time: String = "",
        details: [RepairTimelineField] = []
    ) {
        self.title = title
        self.time = time
        self.details = details
    }
}

/// Repair order detail (`wybxdetail.php`).
public struct RepairOrderDetail: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var repairMan: String
    public var repairTime: String
    public var repairProject: String
    public var repairAddress: String
    public var repairPhone: String
    public var repairContent: String
    public var photoUrls: [String]
    public var timeline: [RepairTimelineNode]

    public init(
        id: Int,
        repairMan: String = "",
        repairTime: String = "",
        repairProject: String = "",
        repairAddress: String = "",
        repairPhone: String = "",
        repairContent: String = "",
        photoUrls: [String] = [],
        timeline: [RepairTimelineNode] = []
    ) {
        self.id = id
        self.repairMan = repairMan
        self.repairTime = repairTime
        self.repairProject = repairProject
        self.repairAddress = repairAddress
        self.repairPhone = repairPhone
        self.repairContent = repairContent
        self.photoUrls = photoUrls
        self.timeline = timeline
    }
}

/// Payload for submitting a new repair order (`wybxsubmit.php`).
public struct RepairSubmitRequest: Sendable, Hashable, Codable {
    public var schoolId: String
    public var buildingId: String
    public var wxType: String
    public var address: String
    public var phone: String
    public var content: String
    public var ktBrand: String
    public var onTime: String

    public init(
        schoolId: String,
        buildingId: String,
        wxType: String,
        address: String,
        phone: String,
        content: String,
        ktBrand: String = "",
        onTime: String = ""
    ) {
        self.schoolId = schoolId
        self.buildingId = buildingId
        self.wxType = wxType
        self.address = address
        self.phone = phone
        self.content = content
        self.ktBrand = ktBrand
        self.onTime = onTime
    }
}

/// Service rating record for a completed repair order (`getvalue.php`).
public struct RepairRating: Sendable, Hashable, Codable {
    public var stars: Int
    public var dateCreated: String
    public var content: String

    public init(
        stars: Int,
        dateCreated: String = "",
        content: String = ""
    ) {
        self.stars = stars
        self.dateCreated = dateCreated
        self.content = content
    }
}

/// Locally saved frequent repair location preset (stored on-device only).
public struct RepairLocationPreset: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var label: String
    public var schoolId: String
    public var schoolName: String
    public var buildingId: String
    public var buildingName: String
    public var address: String
    public var defaultAcBrand: String
    public var lastUsedAt: Int64

    public init(
        id: String,
        label: String,
        schoolId: String,
        schoolName: String,
        buildingId: String,
        buildingName: String,
        address: String,
        defaultAcBrand: String = "",
        lastUsedAt: Int64 = 0
    ) {
        self.id = id
        self.label = label
        self.schoolId = schoolId
        self.schoolName = schoolName
        self.buildingId = buildingId
        self.buildingName = buildingName
        self.address = address
        self.defaultAcBrand = defaultAcBrand
        self.lastUsedAt = lastUsedAt
    }
}

/// Local quick-draft preferences for the repair form.
public struct RepairQuickDraftPrefs: Sendable, Hashable, Codable {
    public var presets: [RepairLocationPreset]
    public var activePresetId: String?
    public var recentFaultIds: [String]
    public var locallyCompletedOrderIds: Set<String>

    public init(
        presets: [RepairLocationPreset] = [],
        activePresetId: String? = nil,
        recentFaultIds: [String] = [],
        locallyCompletedOrderIds: Set<String> = []
    ) {
        self.presets = presets
        self.activePresetId = activePresetId
        self.recentFaultIds = recentFaultIds
        self.locallyCompletedOrderIds = locallyCompletedOrderIds
    }
}

/// Immutable state snapshot observed by General Affairs Repair UI.
public struct RepairState: Sendable, Hashable, Codable {
    public var orders: [RepairOrder]
    public var schools: [RepairSchool]
    public var buildingsBySchool: [String: [RepairBuilding]]
    public var faultCategories: [RepairCategoryGroup]
    public var phase: RepairPhase
    public var message: String?
    public var lastSyncAt: Int64?

    public init(
        orders: [RepairOrder] = [],
        schools: [RepairSchool] = [],
        buildingsBySchool: [String: [RepairBuilding]] = [:],
        faultCategories: [RepairCategoryGroup] = [],
        phase: RepairPhase = .idle,
        message: String? = nil,
        lastSyncAt: Int64? = nil
    ) {
        self.orders = orders
        self.schools = schools
        self.buildingsBySchool = buildingsBySchool
        self.faultCategories = faultCategories
        self.phase = phase
        self.message = message
        self.lastSyncAt = lastSyncAt
    }
}
