import Foundation

public enum ThemeSource: String, Sendable, Hashable, Codable, CaseIterable {
    case DYNAMIC
    case PRESET
    case CUSTOM
}

public enum DarkMode: String, Sendable, Hashable, Codable, CaseIterable {
    case SYSTEM
    case LIGHT
    case DARK
}

public enum UpdateInterval: String, Sendable, Hashable, Codable, CaseIterable {
    case STARTUP
    case DAILY
    case WEEKLY
    case OFF
}

/// How a custom timetable wallpaper is scaled inside its container.
public enum WallpaperScaleMode: String, Sendable, Hashable, Codable, CaseIterable {
    case crop = "CROP"
    case fit = "FIT"
    case stretch = "STRETCH"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self = WallpaperScaleMode(rawValue: raw) ?? .crop
    }
}

/// Visual customization settings for the weekly timetable grid, course cards, and wallpaper.
/// Bounds and defaults match Android's `TimetableCardStyle` (`Settings.kt`).
public struct TimetableCardStyle: Sendable, Hashable, Codable {
    public var cornerRadius: Double
    public var cardInset: Double
    public var borderWidth: Double
    public var cardOpacity: Double
    public var fontScale: Double
    public var rowHeight: Double
    public var wallpaperUpdatedAt: Int64
    public var wallpaperDim: Double
    public var wallpaperScaleMode: WallpaperScaleMode
    public var wallpaperScale: Double
    public var wallpaperOffsetX: Double
    public var wallpaperOffsetY: Double
    public var showRoom: Bool
    public var showGridLines: Bool
    public var showOtherWeekCourses: Bool

    public static let minCornerRadius: Double = 0
    public static let maxCornerRadius: Double = 24
    public static let defaultCornerRadius: Double = 12

    public static let minCardInset: Double = 0
    public static let maxCardInset: Double = 6
    public static let defaultCardInset: Double = 1.5

    public static let minBorderWidth: Double = 0
    public static let maxBorderWidth: Double = 3
    public static let defaultBorderWidth: Double = 0

    public static let minCardOpacity: Double = 0.15
    public static let maxCardOpacity: Double = 1.0
    public static let defaultCardOpacity: Double = 1.0

    public static let minFontScale: Double = 0.85
    public static let maxFontScale: Double = 1.30
    public static let defaultFontScale: Double = 1.0

    public static let minRowHeight: Double = 48
    public static let maxRowHeight: Double = 88
    public static let defaultRowHeight: Double = 60

    public static let minWallpaperDim: Double = 0
    public static let maxWallpaperDim: Double = 0.70
    public static let defaultWallpaperDim: Double = 0.18

    public static let minWallpaperScale: Double = 0.5
    public static let maxWallpaperScale: Double = 4.0
    public static let defaultWallpaperScale: Double = 1.0

    public static let minWallpaperOffset: Double = -1.5
    public static let maxWallpaperOffset: Double = 1.5

    public static let `default` = TimetableCardStyle()

    public var hasWallpaper: Bool { wallpaperUpdatedAt > 0 }
    public var isDefault: Bool { self == .default }

    public var hasWallpaperTransform: Bool {
        wallpaperScaleMode != .crop
            || abs(wallpaperScale - Self.defaultWallpaperScale) > 0.001
            || abs(wallpaperOffsetX) > 0.001
            || abs(wallpaperOffsetY) > 0.001
    }

    /// Horizontal card outer inset in points.
    public var outerInset: Double {
        Self.clamp(cardInset, min: Self.minCardInset, max: Self.maxCardInset)
    }

    /// Vertical card outer inset in points (matches Android: `1.5pt -> 2.0pt` default, `0` when inset <= 0.05).
    public var verticalInset: Double {
        let clamped = outerInset
        return clamped <= 0.05 ? 0 : min(clamped + 0.5, Self.maxCardInset)
    }

    /// Caps the card corner radius to half of the block's shortest dimension so short 1-period blocks stay readable.
    public func effectiveCornerRadius(blockHeight: Double, blockWidth: Double? = nil) -> Double {
        let requested = max(0, cornerRadius)
        guard blockHeight > 0 else { return 0 }
        var cap = blockHeight * 0.5
        if let blockWidth, blockWidth > 0 {
            cap = min(cap, blockWidth * 0.5)
        }
        return min(requested, cap)
    }

    public func resetWallpaperTransform() -> TimetableCardStyle {
        var copy = self
        copy.wallpaperScaleMode = .crop
        copy.wallpaperScale = Self.defaultWallpaperScale
        copy.wallpaperOffsetX = 0
        copy.wallpaperOffsetY = 0
        return copy
    }

    public func normalized() -> TimetableCardStyle {
        TimetableCardStyle(
            cornerRadius: Self.clamp(cornerRadius, min: Self.minCornerRadius, max: Self.maxCornerRadius),
            cardInset: Self.clamp(cardInset, min: Self.minCardInset, max: Self.maxCardInset),
            borderWidth: Self.clamp(borderWidth, min: Self.minBorderWidth, max: Self.maxBorderWidth),
            cardOpacity: Self.clamp(cardOpacity, min: Self.minCardOpacity, max: Self.maxCardOpacity),
            fontScale: Self.clamp(fontScale, min: Self.minFontScale, max: Self.maxFontScale),
            rowHeight: Self.clamp(rowHeight, min: Self.minRowHeight, max: Self.maxRowHeight),
            wallpaperUpdatedAt: max(0, wallpaperUpdatedAt),
            wallpaperDim: Self.clamp(wallpaperDim, min: Self.minWallpaperDim, max: Self.maxWallpaperDim),
            wallpaperScaleMode: wallpaperScaleMode,
            wallpaperScale: Self.clamp(wallpaperScale, min: Self.minWallpaperScale, max: Self.maxWallpaperScale),
            wallpaperOffsetX: Self.clamp(wallpaperOffsetX, min: Self.minWallpaperOffset, max: Self.maxWallpaperOffset),
            wallpaperOffsetY: Self.clamp(wallpaperOffsetY, min: Self.minWallpaperOffset, max: Self.maxWallpaperOffset),
            showRoom: showRoom,
            showGridLines: showGridLines,
            showOtherWeekCourses: showOtherWeekCourses
        )
    }

    public init(
        cornerRadius: Double = TimetableCardStyle.defaultCornerRadius,
        cardInset: Double = TimetableCardStyle.defaultCardInset,
        borderWidth: Double = TimetableCardStyle.defaultBorderWidth,
        cardOpacity: Double = TimetableCardStyle.defaultCardOpacity,
        fontScale: Double = TimetableCardStyle.defaultFontScale,
        rowHeight: Double = TimetableCardStyle.defaultRowHeight,
        wallpaperUpdatedAt: Int64 = 0,
        wallpaperDim: Double = TimetableCardStyle.defaultWallpaperDim,
        wallpaperScaleMode: WallpaperScaleMode = .crop,
        wallpaperScale: Double = TimetableCardStyle.defaultWallpaperScale,
        wallpaperOffsetX: Double = 0,
        wallpaperOffsetY: Double = 0,
        showRoom: Bool = true,
        showGridLines: Bool = false,
        showOtherWeekCourses: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.cardInset = cardInset
        self.borderWidth = borderWidth
        self.cardOpacity = cardOpacity
        self.fontScale = fontScale
        self.rowHeight = rowHeight
        self.wallpaperUpdatedAt = wallpaperUpdatedAt
        self.wallpaperDim = wallpaperDim
        self.wallpaperScaleMode = wallpaperScaleMode
        self.wallpaperScale = wallpaperScale
        self.wallpaperOffsetX = wallpaperOffsetX
        self.wallpaperOffsetY = wallpaperOffsetY
        self.showRoom = showRoom
        self.showGridLines = showGridLines
        self.showOtherWeekCourses = showOtherWeekCourses
    }

    private enum CodingKeys: String, CodingKey {
        case cornerRadius
        case cardInset
        case borderWidth
        case cardOpacity
        case fontScale
        case rowHeight
        case wallpaperUpdatedAt
        case wallpaperDim
        case wallpaperScaleMode
        case wallpaperScale
        case wallpaperOffsetX
        case wallpaperOffsetY
        case showRoom
        case showGridLines
        case showOtherWeekCourses
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TimetableCardStyle.default
        let raw = TimetableCardStyle(
            cornerRadius: try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? d.cornerRadius,
            cardInset: try c.decodeIfPresent(Double.self, forKey: .cardInset) ?? d.cardInset,
            borderWidth: try c.decodeIfPresent(Double.self, forKey: .borderWidth) ?? d.borderWidth,
            cardOpacity: try c.decodeIfPresent(Double.self, forKey: .cardOpacity) ?? d.cardOpacity,
            fontScale: try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? d.fontScale,
            rowHeight: try c.decodeIfPresent(Double.self, forKey: .rowHeight) ?? d.rowHeight,
            wallpaperUpdatedAt: try c.decodeIfPresent(Int64.self, forKey: .wallpaperUpdatedAt) ?? d.wallpaperUpdatedAt,
            wallpaperDim: try c.decodeIfPresent(Double.self, forKey: .wallpaperDim) ?? d.wallpaperDim,
            wallpaperScaleMode: try c.decodeIfPresent(WallpaperScaleMode.self, forKey: .wallpaperScaleMode)
                ?? d.wallpaperScaleMode,
            wallpaperScale: try c.decodeIfPresent(Double.self, forKey: .wallpaperScale) ?? d.wallpaperScale,
            wallpaperOffsetX: try c.decodeIfPresent(Double.self, forKey: .wallpaperOffsetX) ?? d.wallpaperOffsetX,
            wallpaperOffsetY: try c.decodeIfPresent(Double.self, forKey: .wallpaperOffsetY) ?? d.wallpaperOffsetY,
            showRoom: try c.decodeIfPresent(Bool.self, forKey: .showRoom) ?? d.showRoom,
            showGridLines: try c.decodeIfPresent(Bool.self, forKey: .showGridLines) ?? d.showGridLines,
            showOtherWeekCourses: try c.decodeIfPresent(Bool.self, forKey: .showOtherWeekCourses)
                ?? d.showOtherWeekCourses
        )
        self = raw.normalized()
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        guard value.isFinite else { return lower }
        return Swift.min(Swift.max(value, lower), upper)
    }
}

/// Non-secret user preferences matching Android's `Settings`. Secrets live in Keychain only.
public struct AppSettings: Sendable, Hashable, Codable {
    public var themeSource: ThemeSource
    public var preset: String
    public var seedColorARGB: UInt32
    public var darkMode: DarkMode
    public var timetableCardStyle: TimetableCardStyle
    public var showTeacher: Bool
    public var defaultBlockMinutes: Int
    public var remindCourse: Bool
    public var courseRemindMinutes: Int
    public var courseRemindMinutesList: [Int]
    public var remindExam: Bool
    public var examRemindMinutesList: [Int]
    public var examRemindPersistent: Bool
    public var remindTask: Bool
    public var remindEvent: Bool
    public var dailyDigest: Bool
    public var digestHour: Int
    public var digestMinute: Int
    public var eveningDigest: Bool
    public var eveningDigestHour: Int
    public var eveningDigestMinute: Int
    public var swapSwipe: Bool
    public var hapticFeedback: Bool
    public var soundFeedback: Bool
    public var autoBackup: Bool
    public var backupKeep: Int
    public var parcelEnabled: Bool
    public var parcelWindowStart: Int
    public var parcelWindowEnd: Int
    public var weekStartsMonday: Bool
    public var unifiedTasks: Bool
    public var updateInterval: UpdateInterval
    public var lastUpdateCheckAt: Int64
    public var pendingUpdateVersion: String
    public var pendingUpdateUrl: String
    public var pendingUpdateNotes: String
    public var dismissedUpdateVersion: String
    public var quickRemindKeyword: String
    public var quickRemindMinutesList: [Int]
    public var quickRemindPersistentMinutesList: [Int]
    public var quickRemindBangPersistent: Bool
    public var shiftPersonName: String
    public var workStudyHourlyWage: Double
    public var workStudyJobId: String
    public var workStudyOnePeriodOneHour: Bool
    public var workStudyBalanceEnabled: Bool
    public var workStudyWeeklyCapHours: Double
    public var workStudyMonthlyCapHours: Double
    public var workStudyCarryoverJson: String
    public var telemetryEnabled: Bool
    public var telemetryNoticeSeen: Bool
    public var lastTelemetryPingDay: String
    public var autoGradeCheckEnabled: Bool
    public var deferredExamKeys: Set<String>
    public var dismissedAutoDeferredExamKeys: Set<String>

    public static let defaultExamRemindMinutes: [Int] = [60, 1440]
    public static let defaultWorkStudyHourlyWage: Double = 23.7

    public var hasAnyReminderEnabled: Bool {
        remindCourse || remindExam || remindTask || remindEvent || dailyDigest || eveningDigest
    }

    public var effectiveCourseRemindMinutes: [Int] {
        let normalized = Reminders.normalize(
            primary: courseRemindMinutesList.isEmpty ? courseRemindMinutes : nil,
            list: courseRemindMinutesList
        )
        return normalized.isEmpty ? [max(0, courseRemindMinutes)] : normalized
    }

    public var effectiveExamRemindMinutes: [Int] {
        let normalized = Reminders.normalize(examRemindMinutesList)
        return normalized.isEmpty ? Self.defaultExamRemindMinutes : normalized
    }

    public var quickAddConfig: QuickAddConfig {
        QuickAddConfig(
            remindKeyword: quickRemindKeyword,
            remindMinutesList: quickRemindMinutesList,
            persistentRemindMinutesList: quickRemindPersistentMinutesList,
            bangPersistent: quickRemindBangPersistent
        )
    }

    public mutating func applyQuickAddConfig(_ config: QuickAddConfig) {
        quickRemindKeyword = config.remindKeyword
        quickRemindMinutesList = config.effectiveRemindMinutes
        quickRemindPersistentMinutesList = config.effectivePersistentRemindMinutes
        quickRemindBangPersistent = config.bangPersistent
    }

    public init(
        themeSource: ThemeSource = .PRESET,
        preset: String = "mint",
        seedColorARGB: UInt32 = 0xFF2B6CB0,
        darkMode: DarkMode = .SYSTEM,
        timetableCardStyle: TimetableCardStyle = .default,
        showTeacher: Bool = true,
        defaultBlockMinutes: Int = 30,
        remindCourse: Bool = false,
        courseRemindMinutes: Int = 15,
        courseRemindMinutesList: [Int]? = nil,
        remindExam: Bool = true,
        examRemindMinutesList: [Int] = AppSettings.defaultExamRemindMinutes,
        examRemindPersistent: Bool = false,
        remindTask: Bool = true,
        remindEvent: Bool = true,
        dailyDigest: Bool = false,
        digestHour: Int = 7,
        digestMinute: Int = 30,
        eveningDigest: Bool = false,
        eveningDigestHour: Int = 21,
        eveningDigestMinute: Int = 0,
        swapSwipe: Bool = false,
        hapticFeedback: Bool = true,
        soundFeedback: Bool = true,
        autoBackup: Bool = false,
        backupKeep: Int = 7,
        parcelEnabled: Bool = false,
        parcelWindowStart: Int = 14 * 60,
        parcelWindowEnd: Int = 22 * 60,
        weekStartsMonday: Bool = true,
        unifiedTasks: Bool = false,
        updateInterval: UpdateInterval = .DAILY,
        lastUpdateCheckAt: Int64 = 0,
        pendingUpdateVersion: String = "",
        pendingUpdateUrl: String = "",
        pendingUpdateNotes: String = "",
        dismissedUpdateVersion: String = "",
        quickRemindKeyword: String = QuickAddConfig.defaultRemindKeyword,
        quickRemindMinutesList: [Int] = QuickAddConfig.defaultRemindMinutes,
        quickRemindPersistentMinutesList: [Int] = QuickAddConfig.defaultRemindMinutes,
        quickRemindBangPersistent: Bool = true,
        shiftPersonName: String = "",
        workStudyHourlyWage: Double = AppSettings.defaultWorkStudyHourlyWage,
        workStudyJobId: String = "",
        workStudyOnePeriodOneHour: Bool = false,
        workStudyBalanceEnabled: Bool = true,
        workStudyWeeklyCapHours: Double = 8,
        workStudyMonthlyCapHours: Double = 32,
        workStudyCarryoverJson: String = "",
        telemetryEnabled: Bool = true,
        telemetryNoticeSeen: Bool = false,
        lastTelemetryPingDay: String = "",
        autoGradeCheckEnabled: Bool = true,
        deferredExamKeys: Set<String> = [],
        dismissedAutoDeferredExamKeys: Set<String> = []
    ) {
        self.themeSource = themeSource
        self.preset = preset
        self.seedColorARGB = seedColorARGB
        self.darkMode = darkMode
        self.timetableCardStyle = timetableCardStyle.normalized()
        self.showTeacher = showTeacher
        self.defaultBlockMinutes = defaultBlockMinutes
        self.remindCourse = remindCourse
        let safeCourseMin = max(0, courseRemindMinutes)
        let normCourse = Reminders.normalize(courseRemindMinutesList ?? [safeCourseMin])
        self.courseRemindMinutesList = normCourse.isEmpty ? [safeCourseMin] : normCourse
        self.courseRemindMinutes = self.courseRemindMinutesList.first ?? safeCourseMin
        self.remindExam = remindExam
        let normExam = Reminders.normalize(examRemindMinutesList)
        self.examRemindMinutesList = normExam.isEmpty ? Self.defaultExamRemindMinutes : normExam
        self.examRemindPersistent = examRemindPersistent
        self.remindTask = remindTask
        self.remindEvent = remindEvent
        self.dailyDigest = dailyDigest
        self.digestHour = min(max(digestHour, 0), 23)
        self.digestMinute = min(max(digestMinute, 0), 59)
        self.eveningDigest = eveningDigest
        self.eveningDigestHour = min(max(eveningDigestHour, 0), 23)
        self.eveningDigestMinute = min(max(eveningDigestMinute, 0), 59)
        self.swapSwipe = swapSwipe
        self.hapticFeedback = hapticFeedback
        self.soundFeedback = soundFeedback
        self.autoBackup = autoBackup
        self.backupKeep = backupKeep
        self.parcelEnabled = parcelEnabled
        self.parcelWindowStart = parcelWindowStart
        self.parcelWindowEnd = parcelWindowEnd
        self.weekStartsMonday = weekStartsMonday
        self.unifiedTasks = unifiedTasks
        self.updateInterval = updateInterval
        self.lastUpdateCheckAt = lastUpdateCheckAt
        self.pendingUpdateVersion = pendingUpdateVersion
        self.pendingUpdateUrl = pendingUpdateUrl
        self.pendingUpdateNotes = pendingUpdateNotes
        self.dismissedUpdateVersion = dismissedUpdateVersion
        self.quickRemindKeyword = quickRemindKeyword
        self.quickRemindMinutesList =
            Reminders.normalize(quickRemindMinutesList).isEmpty
            ? QuickAddConfig.defaultRemindMinutes
            : Reminders.normalize(quickRemindMinutesList)
        let normPersistent = Reminders.normalize(quickRemindPersistentMinutesList)
        self.quickRemindPersistentMinutesList =
            normPersistent.isEmpty
            ? QuickAddConfig.defaultRemindMinutes
            : normPersistent
        self.quickRemindBangPersistent = quickRemindBangPersistent
        self.shiftPersonName = shiftPersonName
        self.workStudyHourlyWage = workStudyHourlyWage
        self.workStudyJobId = workStudyJobId
        self.workStudyOnePeriodOneHour = workStudyOnePeriodOneHour
        self.workStudyBalanceEnabled = workStudyBalanceEnabled
        self.workStudyWeeklyCapHours = workStudyWeeklyCapHours
        self.workStudyMonthlyCapHours = workStudyMonthlyCapHours
        self.workStudyCarryoverJson = workStudyCarryoverJson
        self.telemetryEnabled = telemetryEnabled
        self.telemetryNoticeSeen = telemetryNoticeSeen
        self.lastTelemetryPingDay = lastTelemetryPingDay
        self.autoGradeCheckEnabled = autoGradeCheckEnabled
        self.deferredExamKeys = deferredExamKeys
        self.dismissedAutoDeferredExamKeys = dismissedAutoDeferredExamKeys
    }

    private enum CodingKeys: String, CodingKey {
        case themeSource, preset, seedColorARGB, darkMode, timetableCardStyle, showTeacher, defaultBlockMinutes
        case remindCourse, courseRemindMinutes, courseRemindMinutesList
        case remindExam, examRemindMinutesList, examRemindPersistent
        case remindTask, remindEvent
        case dailyDigest, digestHour, digestMinute, eveningDigest, eveningDigestHour, eveningDigestMinute
        case swapSwipe, hapticFeedback, soundFeedback, autoBackup, backupKeep
        case parcelEnabled, parcelWindowStart, parcelWindowEnd, weekStartsMonday, unifiedTasks
        case updateInterval, lastUpdateCheckAt, pendingUpdateVersion, pendingUpdateUrl, pendingUpdateNotes,
            dismissedUpdateVersion
        case quickRemindKeyword, quickRemindMinutesList, quickRemindPersistentMinutesList, quickRemindBangPersistent
        case shiftPersonName, workStudyHourlyWage, workStudyJobId, workStudyOnePeriodOneHour
        case workStudyBalanceEnabled, workStudyWeeklyCapHours, workStudyMonthlyCapHours, workStudyCarryoverJson
        case telemetryEnabled, telemetryNoticeSeen, lastTelemetryPingDay
        case autoGradeCheckEnabled, deferredExamKeys, dismissedAutoDeferredExamKeys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings.default
        self.themeSource = try c.decodeIfPresent(ThemeSource.self, forKey: .themeSource) ?? defaults.themeSource
        self.preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? defaults.preset
        self.seedColorARGB = try c.decodeIfPresent(UInt32.self, forKey: .seedColorARGB) ?? defaults.seedColorARGB
        self.darkMode = try c.decodeIfPresent(DarkMode.self, forKey: .darkMode) ?? defaults.darkMode
        self.timetableCardStyle =
            (try c.decodeIfPresent(TimetableCardStyle.self, forKey: .timetableCardStyle) ?? defaults.timetableCardStyle)
            .normalized()
        self.showTeacher = try c.decodeIfPresent(Bool.self, forKey: .showTeacher) ?? defaults.showTeacher
        self.defaultBlockMinutes =
            try c.decodeIfPresent(Int.self, forKey: .defaultBlockMinutes) ?? defaults.defaultBlockMinutes
        self.remindCourse = try c.decodeIfPresent(Bool.self, forKey: .remindCourse) ?? defaults.remindCourse
        let decodedCourseMin = max(
            0, try c.decodeIfPresent(Int.self, forKey: .courseRemindMinutes) ?? defaults.courseRemindMinutes)
        let decodedCourseList = try c.decodeIfPresent([Int].self, forKey: .courseRemindMinutesList)
        let normCourse = Reminders.normalize(decodedCourseList ?? [decodedCourseMin])
        self.courseRemindMinutesList = normCourse.isEmpty ? [decodedCourseMin] : normCourse
        self.courseRemindMinutes = self.courseRemindMinutesList.first ?? decodedCourseMin
        self.remindExam = try c.decodeIfPresent(Bool.self, forKey: .remindExam) ?? defaults.remindExam
        let rawExamList =
            try c.decodeIfPresent([Int].self, forKey: .examRemindMinutesList) ?? defaults.examRemindMinutesList
        let normExam = Reminders.normalize(rawExamList)
        self.examRemindMinutesList = normExam.isEmpty ? Self.defaultExamRemindMinutes : normExam
        self.examRemindPersistent =
            try c.decodeIfPresent(Bool.self, forKey: .examRemindPersistent) ?? defaults.examRemindPersistent
        self.remindTask = try c.decodeIfPresent(Bool.self, forKey: .remindTask) ?? defaults.remindTask
        self.remindEvent = try c.decodeIfPresent(Bool.self, forKey: .remindEvent) ?? defaults.remindEvent
        self.dailyDigest = try c.decodeIfPresent(Bool.self, forKey: .dailyDigest) ?? defaults.dailyDigest
        self.digestHour = min(max(try c.decodeIfPresent(Int.self, forKey: .digestHour) ?? defaults.digestHour, 0), 23)
        self.digestMinute = min(
            max(try c.decodeIfPresent(Int.self, forKey: .digestMinute) ?? defaults.digestMinute, 0),
            59
        )
        self.eveningDigest = try c.decodeIfPresent(Bool.self, forKey: .eveningDigest) ?? defaults.eveningDigest
        self.eveningDigestHour = min(
            max(try c.decodeIfPresent(Int.self, forKey: .eveningDigestHour) ?? defaults.eveningDigestHour, 0),
            23
        )
        self.eveningDigestMinute = min(
            max(try c.decodeIfPresent(Int.self, forKey: .eveningDigestMinute) ?? defaults.eveningDigestMinute, 0),
            59
        )
        self.swapSwipe = try c.decodeIfPresent(Bool.self, forKey: .swapSwipe) ?? defaults.swapSwipe
        self.hapticFeedback = try c.decodeIfPresent(Bool.self, forKey: .hapticFeedback) ?? defaults.hapticFeedback
        self.soundFeedback = try c.decodeIfPresent(Bool.self, forKey: .soundFeedback) ?? defaults.soundFeedback
        self.autoBackup = try c.decodeIfPresent(Bool.self, forKey: .autoBackup) ?? defaults.autoBackup
        self.backupKeep = try c.decodeIfPresent(Int.self, forKey: .backupKeep) ?? defaults.backupKeep
        self.parcelEnabled = try c.decodeIfPresent(Bool.self, forKey: .parcelEnabled) ?? defaults.parcelEnabled
        self.parcelWindowStart =
            try c.decodeIfPresent(Int.self, forKey: .parcelWindowStart) ?? defaults.parcelWindowStart
        self.parcelWindowEnd = try c.decodeIfPresent(Int.self, forKey: .parcelWindowEnd) ?? defaults.parcelWindowEnd
        self.weekStartsMonday = try c.decodeIfPresent(Bool.self, forKey: .weekStartsMonday) ?? defaults.weekStartsMonday
        self.unifiedTasks = try c.decodeIfPresent(Bool.self, forKey: .unifiedTasks) ?? defaults.unifiedTasks
        self.updateInterval =
            try c.decodeIfPresent(UpdateInterval.self, forKey: .updateInterval) ?? defaults.updateInterval
        self.lastUpdateCheckAt =
            try c.decodeIfPresent(Int64.self, forKey: .lastUpdateCheckAt) ?? defaults.lastUpdateCheckAt
        self.pendingUpdateVersion =
            try c.decodeIfPresent(String.self, forKey: .pendingUpdateVersion) ?? defaults.pendingUpdateVersion
        self.pendingUpdateUrl =
            try c.decodeIfPresent(String.self, forKey: .pendingUpdateUrl) ?? defaults.pendingUpdateUrl
        self.pendingUpdateNotes =
            try c.decodeIfPresent(String.self, forKey: .pendingUpdateNotes) ?? defaults.pendingUpdateNotes
        self.dismissedUpdateVersion =
            try c.decodeIfPresent(String.self, forKey: .dismissedUpdateVersion) ?? defaults.dismissedUpdateVersion
        self.quickRemindKeyword =
            try c.decodeIfPresent(String.self, forKey: .quickRemindKeyword) ?? defaults.quickRemindKeyword
        let rawRemind =
            try c.decodeIfPresent([Int].self, forKey: .quickRemindMinutesList) ?? defaults.quickRemindMinutesList
        let normRemind = Reminders.normalize(rawRemind)
        self.quickRemindMinutesList = normRemind.isEmpty ? QuickAddConfig.defaultRemindMinutes : normRemind
        let rawPersistent =
            try c.decodeIfPresent([Int].self, forKey: .quickRemindPersistentMinutesList)
            ?? defaults.quickRemindPersistentMinutesList
        let normPersistent = Reminders.normalize(rawPersistent)
        self.quickRemindPersistentMinutesList =
            normPersistent.isEmpty ? QuickAddConfig.defaultRemindMinutes : normPersistent
        self.quickRemindBangPersistent =
            try c.decodeIfPresent(Bool.self, forKey: .quickRemindBangPersistent) ?? defaults.quickRemindBangPersistent
        self.shiftPersonName = try c.decodeIfPresent(String.self, forKey: .shiftPersonName) ?? defaults.shiftPersonName
        self.workStudyHourlyWage =
            try c.decodeIfPresent(Double.self, forKey: .workStudyHourlyWage) ?? defaults.workStudyHourlyWage
        self.workStudyJobId = try c.decodeIfPresent(String.self, forKey: .workStudyJobId) ?? defaults.workStudyJobId
        self.workStudyOnePeriodOneHour =
            try c.decodeIfPresent(Bool.self, forKey: .workStudyOnePeriodOneHour) ?? defaults.workStudyOnePeriodOneHour
        self.workStudyBalanceEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .workStudyBalanceEnabled) ?? defaults.workStudyBalanceEnabled
        self.workStudyWeeklyCapHours =
            try c.decodeIfPresent(Double.self, forKey: .workStudyWeeklyCapHours) ?? defaults.workStudyWeeklyCapHours
        self.workStudyMonthlyCapHours =
            try c.decodeIfPresent(Double.self, forKey: .workStudyMonthlyCapHours) ?? defaults.workStudyMonthlyCapHours
        self.workStudyCarryoverJson =
            try c.decodeIfPresent(String.self, forKey: .workStudyCarryoverJson) ?? defaults.workStudyCarryoverJson
        self.telemetryEnabled = try c.decodeIfPresent(Bool.self, forKey: .telemetryEnabled) ?? defaults.telemetryEnabled
        self.telemetryNoticeSeen =
            try c.decodeIfPresent(Bool.self, forKey: .telemetryNoticeSeen) ?? defaults.telemetryNoticeSeen
        self.lastTelemetryPingDay =
            try c.decodeIfPresent(String.self, forKey: .lastTelemetryPingDay) ?? defaults.lastTelemetryPingDay
        self.autoGradeCheckEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .autoGradeCheckEnabled) ?? defaults.autoGradeCheckEnabled
        self.deferredExamKeys =
            try c.decodeIfPresent(Set<String>.self, forKey: .deferredExamKeys) ?? defaults.deferredExamKeys
        self.dismissedAutoDeferredExamKeys =
            try c.decodeIfPresent(Set<String>.self, forKey: .dismissedAutoDeferredExamKeys)
            ?? defaults.dismissedAutoDeferredExamKeys
    }

    public static let `default` = AppSettings()
}
