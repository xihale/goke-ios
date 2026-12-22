import Foundation

// MARK: - Second Classroom (`Erke`) Domain Models (matches `core/erke/ErkeModels.kt`)

/// Second Classroom data loading phase.
public enum ErkePhase: String, Sendable, Hashable, Codable {
    case idle
    case loading
    case error
}

/// Categorized errors for Second Classroom (`Erke`) adapter operations.
public enum ErkeErrorKind: String, Sendable, Hashable, Codable {
    case network
    case credentials
    case session
    case protocolError
    case unsupported
    case other
}

public struct ErkeError: Error, Sendable, Hashable, LocalizedError {
    public let message: String
    public let kind: ErkeErrorKind

    public init(_ message: String, kind: ErkeErrorKind = .other) {
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? { message }
}

/// Personal overview and accumulated periods (`/api/student/dashboard/index`).
public struct ErkeOverview: Sendable, Hashable, Codable {
    public var studentName: String
    public var campusId: Int?
    public var entryYear: Int?
    public var status: String
    public var collegeName: String
    public var majorName: String
    public var yearLimit: Int?
    public var totalPeriods: Double
    public var activitiesCount: Int
    public var labourPeriods: Double
    public var canUseLabour: Bool

    public init(
        studentName: String = "",
        campusId: Int? = nil,
        entryYear: Int? = nil,
        status: String = "",
        collegeName: String = "",
        majorName: String = "",
        yearLimit: Int? = nil,
        totalPeriods: Double = 0.0,
        activitiesCount: Int = 0,
        labourPeriods: Double = 0.0,
        canUseLabour: Bool = false
    ) {
        self.studentName = studentName
        self.campusId = campusId
        self.entryYear = entryYear
        self.status = status
        self.collegeName = collegeName
        self.majorName = majorName
        self.yearLimit = yearLimit
        self.totalPeriods = totalPeriods
        self.activitiesCount = activitiesCount
        self.labourPeriods = labourPeriods
        self.canUseLabour = canUseLabour
    }
}

/// Single period credit entry (`/api/student/dashboard/course` and `/api/student/dashboard/period`).
public struct ErkePeriodRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: Int64
    public var periods: Double
    public var topGroupId: Int
    public var groupId: Int
    public var termId: Int?
    public var schoolYear: Int?
    public var termLabel: String
    public var activityId: Int64?
    public var activityName: String
    public var sourceType: String
    public var createdAtText: String

    public init(
        id: Int64,
        periods: Double,
        topGroupId: Int = 0,
        groupId: Int = 0,
        termId: Int? = nil,
        schoolYear: Int? = nil,
        termLabel: String = "",
        activityId: Int64? = nil,
        activityName: String = "",
        sourceType: String = "",
        createdAtText: String = ""
    ) {
        self.id = id
        self.periods = periods
        self.topGroupId = topGroupId
        self.groupId = groupId
        self.termId = termId
        self.schoolYear = schoolYear
        self.termLabel = termLabel
        self.activityId = activityId
        self.activityName = activityName
        self.sourceType = sourceType
        self.createdAtText = createdAtText
    }
}

/// Progress of one of the 5 Second Classroom modules (`/api/student/dashboard/course`).
public struct ErkeModuleProgress: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var name: String
    public var minPeriods: Double
    public var maxPeriods: Double
    public var ratio: Double
    public var maxCredit: Double
    public var earnedPeriods: Double
    public var records: [ErkePeriodRecord]

    public init(
        id: Int,
        name: String,
        minPeriods: Double = 0.0,
        maxPeriods: Double = 0.0,
        ratio: Double = 0.0,
        maxCredit: Double = 0.0,
        earnedPeriods: Double = 0.0,
        records: [ErkePeriodRecord] = []
    ) {
        self.id = id
        self.name = name
        self.minPeriods = minPeriods
        self.maxPeriods = maxPeriods
        self.ratio = ratio
        self.maxCredit = maxCredit
        self.earnedPeriods = earnedPeriods
        self.records = records
    }
}

/// Second Classroom activity list item (`/api/student/activity` and `/api/student/activity/my`).
public struct ErkeActivity: Sendable, Hashable, Codable, Identifiable {
    public var id: Int64
    public var name: String
    public var host: String
    public var campusId: Int?
    public var topGroupId: Int
    public var groupId: Int
    public var groupName: String
    public var isLabour: Bool
    public var periods: Double
    public var address: String
    public var startedAtIso: String
    public var endedAtIso: String
    public var startedAtText: String
    public var endedAtText: String
    public var startedAtMillis: Int64?
    public var endedAtMillis: Int64?
    public var applyStartedAtText: String
    public var applyEndedAtText: String
    public var applyType: String
    public var applyLimit: Int
    public var enrolledCount: Int
    public var applyStatus: String
    public var activityStatus: String
    public var coverUrl: String
    public var isApplyNeedAudit: Bool

    public init(
        id: Int64,
        name: String,
        host: String = "",
        campusId: Int? = nil,
        topGroupId: Int = 0,
        groupId: Int = 0,
        groupName: String = "",
        isLabour: Bool = false,
        periods: Double = 0.0,
        address: String = "",
        startedAtIso: String = "",
        endedAtIso: String = "",
        startedAtText: String = "",
        endedAtText: String = "",
        startedAtMillis: Int64? = nil,
        endedAtMillis: Int64? = nil,
        applyStartedAtText: String = "",
        applyEndedAtText: String = "",
        applyType: String = "",
        applyLimit: Int = 0,
        enrolledCount: Int = 0,
        applyStatus: String = "",
        activityStatus: String = "",
        coverUrl: String = "",
        isApplyNeedAudit: Bool = false
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.campusId = campusId
        self.topGroupId = topGroupId
        self.groupId = groupId
        self.groupName = groupName
        self.isLabour = isLabour
        self.periods = periods
        self.address = address
        self.startedAtIso = startedAtIso
        self.endedAtIso = endedAtIso
        self.startedAtText = startedAtText
        self.endedAtText = endedAtText
        self.startedAtMillis = startedAtMillis
        self.endedAtMillis = endedAtMillis
        self.applyStartedAtText = applyStartedAtText
        self.applyEndedAtText = applyEndedAtText
        self.applyType = applyType
        self.applyLimit = applyLimit
        self.enrolledCount = enrolledCount
        self.applyStatus = applyStatus
        self.activityStatus = activityStatus
        self.coverUrl = coverUrl
        self.isApplyNeedAudit = isApplyNeedAudit
    }
}

/// Activity participation/rating record (`/api/student/activity/participate/record`).
public struct ErkeParticipateRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: Int64
    public var startedAtText: String
    public var endedAtText: String
    public var periods: Double
    public var ratedAtText: String
    public var remark: String

    public init(
        id: Int64,
        startedAtText: String = "",
        endedAtText: String = "",
        periods: Double = 0.0,
        ratedAtText: String = "",
        remark: String = ""
    ) {
        self.id = id
        self.startedAtText = startedAtText
        self.endedAtText = endedAtText
        self.periods = periods
        self.ratedAtText = ratedAtText
        self.remark = remark
    }
}

/// Full activity detail (`/api/student/activity/{id}` + participation records).
public struct ErkeActivityDetail: Sendable, Hashable, Codable {
    public var activity: ErkeActivity
    public var content: String
    public var departmentName: String
    public var stuOrgName: String
    public var colleges: [String]
    public var participateWay: String
    public var participateType: String
    public var isLocationLimit: Bool
    public var isApplied: Bool
    public var participateRecords: [ErkeParticipateRecord]

    public init(
        activity: ErkeActivity,
        content: String = "",
        departmentName: String = "",
        stuOrgName: String = "",
        colleges: [String] = [],
        participateWay: String = "",
        participateType: String = "",
        isLocationLimit: Bool = false,
        isApplied: Bool = false,
        participateRecords: [ErkeParticipateRecord] = []
    ) {
        self.activity = activity
        self.content = content
        self.departmentName = departmentName
        self.stuOrgName = stuOrgName
        self.colleges = colleges
        self.participateWay = participateWay
        self.participateType = participateType
        self.isLocationLimit = isLocationLimit
        self.isApplied = isApplied
        self.participateRecords = participateRecords
    }
}

/// Paginated list of Second Classroom activities.
public struct ErkeActivityPage: Sendable, Hashable, Codable {
    public var items: [ErkeActivity]
    public var currentPage: Int
    public var lastPage: Int
    public var total: Int

    public var hasMore: Bool {
        currentPage < lastPage
    }

    public init(
        items: [ErkeActivity] = [],
        currentPage: Int = 1,
        lastPage: Int = 1,
        total: Int = 0
    ) {
        self.items = items
        self.currentPage = currentPage
        self.lastPage = lastPage
        self.total = total
    }
}

/// Immutable state snapshot observed by Second Classroom UI.
public struct ErkeState: Sendable, Hashable, Codable {
    public var overview: ErkeOverview?
    public var modules: [ErkeModuleProgress]
    public var periodRecords: [ErkePeriodRecord]
    public var myActivities: [ErkeActivity]
    public var myActivitiesTotal: Int
    public var myActivitiesPage: Int
    public var myActivitiesLastPage: Int
    public var phase: ErkePhase
    public var message: String?
    public var lastSyncAt: Int64?

    public init(
        overview: ErkeOverview? = nil,
        modules: [ErkeModuleProgress] = [],
        periodRecords: [ErkePeriodRecord] = [],
        myActivities: [ErkeActivity] = [],
        myActivitiesTotal: Int = 0,
        myActivitiesPage: Int = 1,
        myActivitiesLastPage: Int = 1,
        phase: ErkePhase = .idle,
        message: String? = nil,
        lastSyncAt: Int64? = nil
    ) {
        self.overview = overview
        self.modules = modules
        self.periodRecords = periodRecords
        self.myActivities = myActivities
        self.myActivitiesTotal = myActivitiesTotal
        self.myActivitiesPage = myActivitiesPage
        self.myActivitiesLastPage = myActivitiesLastPage
        self.phase = phase
        self.message = message
        self.lastSyncAt = lastSyncAt
    }
}

/// Visual emphasis state for a Second Classroom activity card.
public enum ErkeActivityVisualState: Sendable, Hashable {
    case ongoing
    case upcoming
    case ended

    public static func resolve(for activity: ErkeActivity) -> ErkeActivityVisualState {
        let actStatus = activity.activityStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let appStatus = activity.applyStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if actStatus == "ongoing" || actStatus == "in_progress" || actStatus == "active" || actStatus.contains("进行中") {
            return .ongoing
        }
        if actStatus == "ended" || actStatus == "finished" || actStatus == "closed" || actStatus.contains("已结束") {
            return .ended
        }
        if appStatus == "ongoing" || appStatus == "in_progress" || appStatus == "active" || appStatus.contains("报名中") {
            return .ongoing
        }
        if actStatus == "not_started" || actStatus == "waiting" || actStatus.contains("未开始") {
            return .upcoming
        }
        if appStatus == "ended" || appStatus == "finished" || appStatus == "closed" || appStatus.contains("已结束")
            || appStatus.contains("截止")
        {
            return .ended
        }
        return .upcoming
    }
}

/// Pure campus filtering helpers for the Second Classroom activity square.
public enum ErkeCampusFilter: Sendable {
    public static let knownCampusIds: [Int] = [1, 2, 3, 4, 5]

    public static func buildCampusFilterIds(
        userCampusId: Int?,
        activities: [ErkeActivity] = []
    ) -> [Int?] {
        var result: [Int?] = []
        if let userCampusId {
            result.append(userCampusId)
        }
        result.append(nil)
        for id in knownCampusIds where !result.contains(id) {
            result.append(id)
        }
        for activity in activities {
            guard let id = activity.campusId, !result.contains(id) else { continue }
            result.append(id)
        }
        return result
    }

    public static func filterActivities(
        _ activities: [ErkeActivity],
        campusId: Int?
    ) -> [ErkeActivity] {
        guard let campusId else { return activities }
        return activities.filter { $0.campusId == campusId }
    }

    public static func label(for campusId: Int?) -> String {
        switch campusId {
        case nil: "全部校区"
        case 1: "大学城"
        case 2: "东风路"
        case 3: "番禺"
        case 4: "龙洞"
        case 5: "揭阳"
        case let other?: "校区 \(other)"
        }
    }
}
