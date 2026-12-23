import Foundation
import GokeCore
import GokeShared
#if canImport(UserNotifications)
    import UserNotifications
#endif

/// Outcome of a single post-exam automatic grade check attempt.
public enum JxfwGradeCheckOutcome: Sendable, Equatable {
    case skippedDisabled
    case skippedUnsupported
    case skippedNotLoggedIn
    case skippedThrottled
    case skippedNoPendingExams
    case skippedInFlight
    case completedNoNewGrades
    case completedNewGrades(count: Int)
    case failed
}

/// 考后自动查成绩调度器（Swift 6 并发安全 `actor`）：
///
/// - 仅当「考后自动查成绩开启 && 教务已保存凭据 && 距离上次查分 ≥ 12 小时 && 存在考完 ≥ 7 天且 ≤ 90 天仍未出分的非缓考科目」时才发起网络请求；
///   否则零网络、零 CAS 登录直接返回。
/// - 发现新出分科目时发送 `.timeSensitive` 高优先级本地通知，点击后通过 `goke://grades` 直达成绩与绩点页。
/// - 遇滑块验证码 / 短信验证 / 凭据失效等后台不可交互错误时静默结束，绝不触发重试风暴。
public actor JxfwGradeCheckScheduler {
    public static let shared = JxfwGradeCheckScheduler()

    public static let minCheckIntervalMillis: Int64 = 12 * 60 * 60 * 1000
    public static let notificationIdentifier = "goke.jxfw.grade.new"
    public static let deepLinkURL = "goke://grades"

    private let appGroup: AppGroupContainer
    private let keychain: KeychainStore
    private let errorLog: GokeErrorLog
    private var isChecking: Bool = false

    public init(
        appGroup: AppGroupContainer = .shared,
        keychain: KeychainStore = .shared,
        errorLog: GokeErrorLog = .shared
    ) {
        self.appGroup = appGroup
        self.keychain = keychain
        self.errorLog = errorLog
    }

    /// Returns whether automatic post-exam grade check has active demand
    /// (enabled, supported, credentials saved, and at least one pending post-exam course).
    public func hasEligiblePendingExams(
        snapshot: AppSnapshot,
        settings: AppSettings,
        jxfwClient: any JxfwAdapterClient,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) async -> Bool {
        guard settings.autoGradeCheckEnabled else { return false }
        guard jxfwClient.isSupported else { return false }

        let rawAccount =
            ((try? await keychain.get(.jxfwAccount)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawPassword = ((try? await keychain.get(.jxfwPassword)) ?? nil) ?? ""
        guard !rawAccount.isEmpty, !rawPassword.isEmpty else {
            return false
        }

        let cachedGrades = loadCachedGrades(from: appGroup.userDefaults)
        let localNow = LocalDateTime.fromDate(now, in: timeZone)
        let pending = JxfwGradeCheck.pendingExamsForGradeCheck(
            snapshot: snapshot,
            now: localNow,
            grades: cachedGrades,
            manualDeferredKeys: settings.deferredExamKeys,
            dismissedAutoDeferredKeys: settings.dismissedAutoDeferredExamKeys
        )
        return !pending.isEmpty
    }

    /// Runs an eligible post-exam grade check if due, returning the structured outcome.
    @discardableResult
    public func checkIfDue(
        snapshot: AppSnapshot,
        settings: AppSettings,
        jxfwClient: any JxfwAdapterClient,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        force: Bool = false
    ) async -> JxfwGradeCheckOutcome {
        guard settings.autoGradeCheckEnabled else { return .skippedDisabled }
        guard jxfwClient.isSupported else { return .skippedUnsupported }
        guard !isChecking else { return .skippedInFlight }

        let defaults = appGroup.userDefaults
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        let lastGradesUpdatedAt = defaults.object(forKey: CampusStorageKeys.gradesUpdatedAt) as? Int64
        let lastCheckAt = AppSettingsStore.gradeCheckLastCheckAtMillis(in: defaults)
        let latestTouchMillis = max(lastGradesUpdatedAt ?? 0, lastCheckAt ?? 0)
        if !force, latestTouchMillis > 0, (nowMillis - latestTouchMillis) < Self.minCheckIntervalMillis {
            return .skippedThrottled
        }
        let failureRetryAfter = AppSettingsStore.gradeCheckFailureRetryAfterMillis(in: defaults)
        if JxfwGradeCheck.isInFailureBackoff(nowMillis: nowMillis, retryAfterMillis: failureRetryAfter, force: force) {
            return .skippedThrottled
        }

        let rawAccount =
            ((try? await keychain.get(.jxfwAccount)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawPassword = ((try? await keychain.get(.jxfwPassword)) ?? nil) ?? ""
        guard !rawAccount.isEmpty, !rawPassword.isEmpty else {
            return .skippedNotLoggedIn
        }

        let cachedGrades = loadCachedGrades(from: defaults)
        let localNow = LocalDateTime.fromDate(now, in: timeZone)
        let pending = JxfwGradeCheck.pendingExamsForGradeCheck(
            snapshot: snapshot,
            now: localNow,
            grades: cachedGrades,
            manualDeferredKeys: settings.deferredExamKeys,
            dismissedAutoDeferredKeys: settings.dismissedAutoDeferredExamKeys
        )
        guard !pending.isEmpty else {
            return .skippedNoPendingExams
        }

        isChecking = true
        defer { isChecking = false }

        do {
            if !(await jxfwClient.isAuthenticated) {
                try await jxfwClient.login(username: rawAccount, password: rawPassword)
            }
            let fetched: [JxfwGrade]
            do {
                fetched = try await jxfwClient.fetchGrades(termCode: "")
            } catch let err as JxfwError where err.kind == .session {
                try await jxfwClient.login(username: rawAccount, password: rawPassword)
                fetched = try await jxfwClient.fetchGrades(termCode: "")
            }

            let merged = JxfwParse.carryOverHidden(fresh: fetched, existing: cachedGrades)
            persistGradesCache(merged, atMillis: nowMillis, in: defaults)
            ExamAutoDeferralSync.sync(
                snapshot: snapshot,
                settings: settings,
                grades: merged,
                source: .background,
                container: appGroup
            )

            let hadBaseline =
                (lastGradesUpdatedAt != nil)
                || AppSettingsStore.gradeCheckHasBaseline(in: defaults)
            let previouslyKnownKeys = AppSettingsStore.gradeCheckKnownEffectiveKeys(in: defaults)

            let diffed = JxfwGradeCheck.diffNewlyReleasedGrades(
                before: cachedGrades,
                after: merged,
                hadBaseline: hadBaseline
            )
            let newlyReleased =
                hadBaseline
                ? diffed.filter { !previouslyKnownKeys.contains($0.filterKey) }
                : []

            let allEffectiveKeys = previouslyKnownKeys.union(
                merged.filter(JxfwGradeCheck.isEffectiveGrade).map(\.filterKey)
            )
            AppSettingsStore.setGradeCheckLastCheckAtMillis(nowMillis, in: defaults)
            AppSettingsStore.setGradeCheckHasBaseline(true, in: defaults)
            AppSettingsStore.setGradeCheckKnownEffectiveKeys(allEffectiveKeys, in: defaults)
            AppSettingsStore.clearGradeCheckFailureBackoff(in: defaults)

            await MainActor.run {
                NotificationCenter.default.post(name: .gokeCampusGradesCacheDidChange, object: nil)
            }

            if !newlyReleased.isEmpty {
                await postNewGradesNotification(newlyReleased)
                return .completedNewGrades(count: newlyReleased.count)
            }
            return .completedNoNewGrades
        } catch let err as JxfwError {
            // 滑块验证码 / 短信验证 / 风控拦截 / 凭据失效等后台无法交互，静默结束避免重试风暴。
            switch err.kind {
            case .captcha, .sms, .blocked, .credentials, .session, .unsupported:
                AppSettingsStore.setGradeCheckLastCheckAtMillis(nowMillis, in: defaults)
                AppSettingsStore.clearGradeCheckFailureBackoff(in: defaults)
            case .network, .protocolError, .other:
                recordFailureBackoff(nowMillis: nowMillis, in: defaults)
                await errorLog.record(source: "JxfwGradeCheckScheduler.checkIfDue", error: err)
            }
            return .failed
        } catch {
            recordFailureBackoff(nowMillis: nowMillis, in: defaults)
            await errorLog.record(source: "JxfwGradeCheckScheduler.checkIfDue", error: error)
            return .failed
        }
    }

    // MARK: - Persistence & Notifications

    private func recordFailureBackoff(nowMillis: Int64, in defaults: UserDefaults) {
        let nextFailures = AppSettingsStore.gradeCheckConsecutiveFailures(in: defaults) + 1
        let retryAfterMillis = JxfwGradeCheck.nextFailureRetryAtMillis(
            nowMillis: nowMillis,
            consecutiveFailures: nextFailures
        )
        AppSettingsStore.setGradeCheckConsecutiveFailures(nextFailures, in: defaults)
        AppSettingsStore.setGradeCheckFailureRetryAfterMillis(retryAfterMillis, in: defaults)
    }

    private func loadCachedGrades(from defaults: UserDefaults) -> [JxfwGrade] {
        guard let data = defaults.data(forKey: CampusStorageKeys.gradesCache),
            let decoded = try? MintJSON.makeDecoder().decode([JxfwGrade].self, from: data)
        else {
            return []
        }
        return decoded
    }

    private func persistGradesCache(_ grades: [JxfwGrade], atMillis nowMillis: Int64, in defaults: UserDefaults) {
        if let data = try? MintJSON.makeEncoder().encode(grades) {
            defaults.set(data, forKey: CampusStorageKeys.gradesCache)
        }
        defaults.set(nowMillis, forKey: CampusStorageKeys.gradesUpdatedAt)
    }

    private func postNewGradesNotification(_ newGrades: [JxfwGrade]) async {
        #if canImport(UserNotifications)
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                break
            default:
                return
            }

            let lines = newGrades.map { g -> String in
                let scorePart = g.score.trimmingCharacters(in: .whitespacesAndNewlines)
                return scorePart.isEmpty ? g.name : "\(g.name) \(scorePart)"
            }
            guard let firstLine = lines.first else { return }

            let content = UNMutableNotificationContent()
            content.title = "新成绩已发布"
            if lines.count == 1 {
                content.body = firstLine
            } else {
                let summary = "\(firstLine) · 另有 \(lines.count - 1) 门新成绩"
                let extraLines = lines.dropFirst().prefix(4)
                content.body = ([summary] + extraLines).joined(separator: "\n")
            }
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            // Route tap directly to `goke://grades` via `ReminderNotificationDelegate`.
            content.categoryIdentifier = ReminderCategory.dailyDigest.rawValue
            content.userInfo = [
                "deepLink": Self.deepLinkURL,
                "category": ReminderCategory.dailyDigest.rawValue,
                "timeSensitive": true,
            ]

            let request = UNNotificationRequest(
                identifier: Self.notificationIdentifier,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        #endif
    }
}
