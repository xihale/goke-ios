import Foundation
import GokeCoreModel

// MARK: - Campus Adapter Error Types

/// Shared localized message when open-source builds invoke unavailable private campus adapters.
public enum CampusAdapterErrorMessages {
    public static let unsupported = "当前版本暂不支持校园在线同步，请使用官方安装包"
}

/// Categorized errors for academic portal (`Jxfw` / `Jwcwx` / notices) adapters.
public enum JxfwErrorKind: String, Sendable, Hashable, Codable {
    case network
    case credentials
    case captcha
    case sms
    case session
    /// 当前网络/IP 触发学校安全防护或风控拦截（非客户端故障）
    case blocked
    case protocolError
    case unsupported
    case other
}

public struct JxfwError: Error, Sendable, Hashable, LocalizedError {
    public let message: String
    public let kind: JxfwErrorKind

    public init(_ message: String, kind: JxfwErrorKind = .other) {
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? { message }
}

// MARK: - Academic Portal (`Jxfw`) Adapter Contract

/// Academic portal client contract (timetable, exams, grades, and course selection).
public protocol JxfwAdapterClient: Sendable {
    var isSupported: Bool { get }
    var portalHost: String { get }
    var isAuthenticated: Bool { get async }

    func login(username: String, password: String) async throws
    func resetSession() async

    func fetchAllLessons(term: String) async throws -> [JxfwLesson]
    func fetchWeek(term: String, week: Int) async throws -> (instances: [JxfwInstance], days: [JxfwDay])
    func fetchExams(term: String) async throws -> [JxfwExam]
    func fetchGrades(termCode: String) async throws -> [JxfwGrade]

    /// 本机缓存的当前专业培养方案；从未抓到或解析失败返回 nil。
    func cachedStudyPlan() -> JxfwStudyPlan?

    /// 走门户「成绩单申请」补齐被未评教隐藏的成绩。
    /// 每次调用都会在教务生成一条申请实例（只发起、不提交），因此只能在用户明确点击时调用。
    /// 返回的 JxfwGrade 已按教务学期代码口径归一化（`term` 是 6 位数字代码）。
    func fetchGradesViaTranscript(username: String, password: String) async throws -> [JxfwGrade]

    /// 准备登录会话并按需返回滑块拼图验证码挑战。
    /// 服务端判定当前账号无需验证码时返回 nil，调用方可直接 login；
    /// 返回挑战时须先 verifyLoginCaptcha 通过，再调用 login（会复用这里准备好的会话）。
    func prepareLoginCaptcha(username: String) async throws -> JxfwSliderChallenge?

    /// 提交滑块拖动轨迹完成校验；canvasLength / moveLength / tracks 口径同官方脚本。
    func verifyLoginCaptcha(canvasLength: Int, moveLength: Int, tracks: [JxfwSliderTrack]) async throws -> Bool

    /// 拉取待评/已评教师课程列表（对应 `xswjxx!getTeaDataList.action`）。
    func loadEvaluations() async throws -> [EvalItem]

    /// 拉取单门课程的评教问卷。
    func loadEvaluationForm(item: EvalItem) async throws -> EvalForm

    /// 提交单门课程评教。
    func submitEvaluation(form: EvalForm, submission: EvalSubmission) async throws

    /// 一键批量评教（按档位预设答题并提交）。
    func submitAllEvaluations(preset: EvalPreset, comment: String) async throws -> EvalBatchResult

    func fetchXkWindowStatus() async throws -> XkWindowStatus
    func fetchXkOpenPlans(term: String) async throws -> [XkOpenPlan]
    func fetchXkAvailableCourses(
        page: Int,
        rows: Int,
        searchKey: String,
        searchValue: String
    ) async throws -> (total: Int, items: [XkCourseItem])
    func fetchXkEnrolledCourses(page: Int, rows: Int) async throws -> (total: Int, items: [XkCourseItem])
    func fetchXkCreditWallet() async throws -> XkCreditWallet?
    func fetchXkBatchSchedule(kcrwdms: [String]) async throws -> [XkSessionSlot]
    func fetchXkStudentSchedule(term: String) async throws -> [XkOccupiedSlot]
    func fetchXkSyllabus(kcptdm: String) async throws -> (zh: String, en: String)
    func fetchXkTeachingCalendar(kcrwdm: String) async throws -> [XkSessionSlot]
    func fetchXkTaskMetadata(term: String, courseName: String) async throws -> [String: XkExtraMeta]
    func xkEnroll(kcrwdm: String, kcmc: String) async throws -> XkActionResult
    func xkDrop(kcrwdm: String, kcmc: String) async throws -> XkActionResult
}

public extension JxfwAdapterClient {
    func cachedStudyPlan() -> JxfwStudyPlan? {
        nil
    }

    func fetchGrades(termCode: String = "") async throws -> [JxfwGrade] {
        try await fetchGrades(termCode: termCode)
    }

    func fetchXkAvailableCourses(
        page: Int = 1,
        rows: Int = 100,
        searchKey: String = "",
        searchValue: String = ""
    ) async throws -> (total: Int, items: [XkCourseItem]) {
        try await fetchXkAvailableCourses(
            page: page,
            rows: rows,
            searchKey: searchKey,
            searchValue: searchValue
        )
    }

    func fetchXkEnrolledCourses(page: Int = 1, rows: Int = 100) async throws -> (total: Int, items: [XkCourseItem]) {
        try await fetchXkEnrolledCourses(page: page, rows: rows)
    }

    func xkDrop(kcrwdm: String, kcmc: String = "") async throws -> XkActionResult {
        try await xkDrop(kcrwdm: kcrwdm, kcmc: kcmc)
    }

    func submitAllEvaluations(preset: EvalPreset, comment: String = "") async throws -> EvalBatchResult {
        try await submitAllEvaluations(preset: preset, comment: comment)
    }
}

// MARK: - Academic Notices Adapter Contract

/// Dual-source academic notices client contract (public bulletin + authenticated inbox).
public protocol JxfwNoticesAdapterClient: Sendable {
    var isSupported: Bool { get }

    func login(username: String, password: String) async throws
    func fetchPublicNotices(etag: String?, lastModified: String?) async throws -> PublicNoticesFetch
    func fetchInternalNotices() async throws -> [JxfwNotice]
}

public extension JxfwNoticesAdapterClient {
    func fetchPublicNotices(
        etag: String? = nil,
        lastModified: String? = nil
    ) async throws -> PublicNoticesFetch {
        try await fetchPublicNotices(etag: etag, lastModified: lastModified)
    }
}

// MARK: - Empty Classroom (`Jwcwx`) Adapter Contract

/// Campus classroom occupancy client contract.
public protocol JwcwxAdapterClient: Sendable {
    var isSupported: Bool { get }
    var isAuthenticated: Bool { get async }

    func login(username: String, password: String) async throws
    func resetSession() async

    /// 准备登录会话并按需返回滑块拼图验证码挑战。
    /// 服务端判定当前账号无需验证码（或适配器不支持验证码）时返回 nil，调用方可直接 login；
    /// 返回挑战时须先 verifyLoginCaptcha 通过，再调用 login（会复用这里准备好的会话）。
    func prepareLoginCaptcha(username: String) async throws -> JxfwSliderChallenge?

    /// 提交滑块拖动轨迹完成校验；canvasLength / moveLength / tracks 口径同官方脚本。
    func verifyLoginCaptcha(canvasLength: Int, moveLength: Int, tracks: [JxfwSliderTrack]) async throws -> Bool

    func fetchBuildings() async throws -> [ClassroomBuilding]
    func fetchRooms(buildingCode: String) async throws -> [ClassroomRoom]
    func fetchOccupancy(buildingCode: String, date: LocalDate) async throws -> [ClassroomOccupancy]
    func fetchWeekOccupancy(buildingCode: String, weekStart: LocalDate) async throws -> [LocalDate:
        [ClassroomOccupancy]]
}

public extension JwcwxAdapterClient {
    func prepareLoginCaptcha(username: String) async throws -> JxfwSliderChallenge? {
        nil
    }

    func verifyLoginCaptcha(canvasLength: Int, moveLength: Int, tracks: [JxfwSliderTrack]) async throws -> Bool {
        false
    }
}

// MARK: - Physical Fitness (`Tzcs`) Adapter Contract

/// Physical fitness test portal client contract.
public protocol TzcsAdapterClient: Sendable {
    var isSupported: Bool { get }
    var isAuthenticated: Bool { get async }
    var requiresCleartextLogin: Bool { get }

    func fetchCaptchaChallenge() async throws -> Data
    func login(username: String, password: String, vercode: String, allowCleartextLogin: Bool) async throws
    func fetchAllReports() async throws -> [TzcsYearReport]
    func exportCookies(nowMs: Int64) async -> String
    @discardableResult
    func importCookies(_ raw: String, nowMs: Int64) async -> Bool
    func resetSession() async
}

public extension TzcsAdapterClient {
    var requiresCleartextLogin: Bool { false }

    func login(
        username: String,
        password: String,
        vercode: String,
        allowCleartextLogin: Bool = false
    ) async throws {
        try await login(
            username: username,
            password: password,
            vercode: vercode,
            allowCleartextLogin: allowCleartextLogin
        )
    }

    func exportCookies(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) async -> String {
        await exportCookies(nowMs: nowMs)
    }

    @discardableResult
    func importCookies(_ raw: String, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) async -> Bool {
        await importCookies(raw, nowMs: nowMs)
    }
}

// MARK: - Hot Water Adapter Backend Contract

/// Authenticated hot water account credentials returned after login.
public struct HotWaterAccountCredentials: Sendable, Hashable, Codable {
    public var userId: String
    public var phone: String

    public init(userId: String, phone: String) {
        self.userId = userId
        self.phone = phone
    }
}

/// Aggregated account, meter, and balance status returned by the hot water backend.
public struct HotWaterStatusSnapshot: Sendable, Hashable, Codable {
    public var machineSn: String
    public var bluetoothName: String
    public var schoolName: String
    public var houseName: String
    public var dormitoryNo: String
    public var isArrearage: Bool
    public var canUseAmount: Int

    public init(
        machineSn: String = "",
        bluetoothName: String = "",
        schoolName: String = "",
        houseName: String = "",
        dormitoryNo: String = "",
        isArrearage: Bool = false,
        canUseAmount: Int = 0
    ) {
        self.machineSn = machineSn
        self.bluetoothName = bluetoothName
        self.schoolName = schoolName
        self.houseName = houseName
        self.dormitoryNo = dormitoryNo
        self.isArrearage = isArrearage
        self.canUseAmount = canUseAmount
    }
}

/// Protocol-neutral summary of a completed hot water valve session.
public struct HotWaterConsumeSummary: Sendable, Hashable, Codable {
    public var consumeId: Int64
    public var startTime: String
    public var endTime: String
    public var useAmount: Int

    public init(
        consumeId: Int64,
        startTime: String,
        endTime: String,
        useAmount: Int
    ) {
        self.consumeId = consumeId
        self.startTime = startTime
        self.endTime = endTime
        self.useAmount = useAmount
    }
}

/// Combined valve toggle outcome plus optional shower consume summary.
public struct HotWaterToggleResult: Sendable, Hashable, Codable {
    public var opResult: HotWaterOpResult
    public var consumeSummary: HotWaterConsumeSummary?

    public init(
        opResult: HotWaterOpResult,
        consumeSummary: HotWaterConsumeSummary? = nil
    ) {
        self.opResult = opResult
        self.consumeSummary = consumeSummary
    }
}

/// Protocol-neutral hot water HTTPS + BLE backend contract consumed by `HotWaterClient`.
public protocol HotWaterAdapterBackend: Sendable {
    var isSupported: Bool { get }

    func currentBleAuthorizationStatus() -> HotWaterBleAuthStatus
    func sendSmsCode(phone: String) async -> HotWaterApiResult<Void>
    func loginWithPassword(
        phone: String,
        password: String,
        uuid: String
    ) async -> HotWaterApiResult<HotWaterAccountCredentials>
    func loginWithSms(
        phone: String,
        code: String,
        uuid: String
    ) async -> HotWaterApiResult<HotWaterAccountCredentials>
    func fetchAccountStatus(
        userId: String,
        uuid: String,
        currentConfig: HotWaterConfig
    ) async -> HotWaterApiResult<HotWaterStatusSnapshot>
    func fetchOrders(
        userId: String,
        all: Bool,
        pageIndex: Int
    ) async -> HotWaterApiResult<HotWaterOrderPage>
    func queryValveOpen(
        config: HotWaterConfig,
        onPeripheralUUIDResolved: @escaping @Sendable (String) -> Void
    ) async -> Bool?
    func toggleValve(
        userId: String,
        config: HotWaterConfig,
        onPeripheralUUIDResolved: @escaping @Sendable (String) -> Void
    ) async -> HotWaterToggleResult
}

public extension HotWaterAdapterBackend {
    func fetchOrders(
        userId: String,
        all: Bool,
        pageIndex: Int = 1
    ) async -> HotWaterApiResult<HotWaterOrderPage> {
        await fetchOrders(userId: userId, all: all, pageIndex: pageIndex)
    }
}

// MARK: - Work-Study (勤工俭学) Adapter Contract

public enum WorkStudyErrorKind: String, Sendable, Hashable, Codable {
    case network
    case credentials
    case captcha
    case session
    case protocolError
    case unsupported
    case other
}

public struct WorkStudyError: Error, LocalizedError, Sendable, Hashable {
    public let message: String
    public let kind: WorkStudyErrorKind

    public init(_ message: String, kind: WorkStudyErrorKind = .other) {
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? { message }
}

/// Student profile info from `/api/v1/student/base/info`.
public struct WorkStudyStudentInfo: Sendable, Hashable, Codable {
    public var name: String
    public var studentNumber: String

    public init(name: String = "", studentNumber: String = "") {
        self.name = name
        self.studentNumber = studentNumber
    }
}

/// Job application entry from `/api/v1/student/work-study/job/apply`.
public struct WorkStudyJobApplication: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var jobId: String
    public var jobName: String
    public var status: String
    public var isSelfReport: Bool
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        jobId: String = "",
        jobName: String = "",
        status: String = "",
        isSelfReport: Bool = false,
        createdAt: String = "",
        updatedAt: String = ""
    ) {
        self.id = id
        self.jobId = jobId
        self.jobName = jobName
        self.status = status
        self.isSelfReport = isSelfReport
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Single submitted timesheet record on the work-study server.
public struct WorkStudyTimesheetItem: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var jobApplicationId: String
    public var workDate: String
    public var timeSequence: [String]
    public var evaluation: String
    public var workingHours: Double

    public init(
        id: String,
        jobApplicationId: String,
        workDate: String,
        timeSequence: [String],
        evaluation: String,
        workingHours: Double
    ) {
        self.id = id
        self.jobApplicationId = jobApplicationId
        self.workDate = workDate
        self.timeSequence = timeSequence
        self.evaluation = evaluation
        self.workingHours = workingHours
    }
}

/// Monthly timesheet summary returned by the work-study server.
public struct WorkStudyBrief: Sendable, Hashable, Codable {
    public var workDays: Int
    public var hourlyWage: Double
    public var workingHours: Double
    public var wage: Double

    public init(
        workDays: Int,
        hourlyWage: Double,
        workingHours: Double,
        wage: Double
    ) {
        self.workDays = workDays
        self.hourlyWage = hourlyWage
        self.workingHours = workingHours
        self.wage = wage
    }
}

/// Result of fetching a monthly timesheet.
public struct WorkStudyTimesheetResult: Sendable, Hashable, Codable {
    public var jobApplicationId: String
    public var jobName: String
    public var items: [WorkStudyTimesheetItem]
    public var brief: WorkStudyBrief?

    public var totalHours: Double {
        brief?.workingHours ?? items.reduce(0.0) { $0 + $1.workingHours }
    }

    public init(
        jobApplicationId: String = "",
        jobName: String = "",
        items: [WorkStudyTimesheetItem] = [],
        brief: WorkStudyBrief? = nil
    ) {
        self.jobApplicationId = jobApplicationId
        self.jobName = jobName
        self.items = items
        self.brief = brief
    }
}

/// Result of submitting local shift entries to the work-study server.
public struct WorkStudySubmitResult: Sendable, Hashable, Codable {
    public var submittedCount: Int
    public var timesheet: WorkStudyTimesheetResult

    public init(submittedCount: Int, timesheet: WorkStudyTimesheetResult) {
        self.submittedCount = submittedCount
        self.timesheet = timesheet
    }
}

/// Protocol-neutral Work-Study (勤工俭学) client contract.
public protocol WorkStudyAdapterClient: Sendable {
    var isSupported: Bool { get }

    func login(username: String, password: String) async throws
    func resetSession() async
    func fetchBaseInfo() async throws -> WorkStudyStudentInfo
    func fetchJobs(pageSize: Int) async throws -> [WorkStudyJobApplication]
    func resolveJobApplication() async throws -> WorkStudyJobApplication
    func fetchTimesheet(
        month: String,
        jobApplicationId: String
    ) async throws -> WorkStudyTimesheetResult
    func submitEntries(
        month: String,
        jobApplicationId: String,
        entries: [PlannedTimesheetEntry],
        localTotalHours: Double
    ) async throws -> WorkStudySubmitResult
    func deleteEntry(
        month: String,
        jobApplicationId: String,
        id: String
    ) async throws -> WorkStudyTimesheetResult
}

public extension WorkStudyAdapterClient {
    func fetchJobs() async throws -> [WorkStudyJobApplication] {
        try await fetchJobs(pageSize: 100)
    }

    func fetchTimesheet(month: String) async throws -> WorkStudyTimesheetResult {
        try await fetchTimesheet(month: month, jobApplicationId: "")
    }
}

// MARK: - Second Classroom (`Erke`) Adapter Contract

/// Second Classroom (`erke.gdut.edu.cn`) client contract.
public protocol ErkeAdapter: Sendable {
    var isSupported: Bool { get }

    /// Authenticates via CAS and returns the bearer token for persistence in Keychain.
    func login(username: String, password: String) async throws -> String
    /// Restores a previously persisted bearer token into the active session.
    func restoreToken(_ token: String) async
    func resetSession() async

    func fetchOverview() async throws -> ErkeOverview
    func fetchModules() async throws -> [ErkeModuleProgress]
    func fetchPeriodRecords() async throws -> [ErkePeriodRecord]
    func fetchMyActivities(page: Int, query: String) async throws -> ErkeActivityPage
    func fetchSquareActivities(
        page: Int,
        query: String,
        status: String,
        sortType: Int?,
        pageSize: Int?
    ) async throws -> ErkeActivityPage
    func fetchActivityDetail(activityId: Int64) async throws -> ErkeActivityDetail
    func applyActivity(activityId: Int64) async throws -> String
}

public typealias ErkeAdapterClient = ErkeAdapter

public extension ErkeAdapter {
    func fetchMyActivities(page: Int = 1, query: String = "") async throws -> ErkeActivityPage {
        try await fetchMyActivities(page: page, query: query)
    }

    func fetchSquareActivities(
        page: Int = 1,
        query: String = "",
        status: String = "",
        sortType: Int? = nil,
        pageSize: Int? = nil
    ) async throws -> ErkeActivityPage {
        try await fetchSquareActivities(
            page: page,
            query: query,
            status: status,
            sortType: sortType,
            pageSize: pageSize
        )
    }
}

// MARK: - General Affairs Repair (`Repair`) Adapter Contract

/// General Affairs Repair (`hqgl.gdut.edu.cn/wechat/`) foreground-only client contract.
public protocol RepairAdapter: Sendable {
    var isSupported: Bool { get }

    func login(username: String, password: String, allowCleartextLogin: Bool) async throws
    func resetSession() async

    func fetchOrders() async throws -> [RepairOrder]
    func fetchSchools(forceRefresh: Bool) async throws -> [RepairSchool]
    func fetchBuildings(schoolId: String, forceRefresh: Bool) async throws -> [RepairBuilding]
    func fetchFaultTypes(forceRefresh: Bool) async throws -> [RepairCategoryGroup]
    func fetchOrderDetail(orderId: Int) async throws -> RepairOrderDetail
    func uploadPhoto(jpegData: Data, fileName: String) async throws -> Int
    func deletePhoto(index: Int) async throws
    func resetPendingPhotos() async
    func submitRepair(_ request: RepairSubmitRequest) async throws -> String
    func cancelOrder(orderId: Int) async throws
    func fetchRatings(orderId: Int) async throws -> [RepairRating]
    func submitRating(orderId: Int, num: Int, stars: Int, memo: String) async throws -> String
}

public typealias RepairAdapterClient = RepairAdapter

public extension RepairAdapter {
    func login(username: String, password: String, allowCleartextLogin: Bool = false) async throws {
        try await login(username: username, password: password, allowCleartextLogin: allowCleartextLogin)
    }

    func fetchSchools(forceRefresh: Bool = false) async throws -> [RepairSchool] {
        try await fetchSchools(forceRefresh: forceRefresh)
    }

    func fetchBuildings(schoolId: String, forceRefresh: Bool = false) async throws -> [RepairBuilding] {
        try await fetchBuildings(schoolId: schoolId, forceRefresh: forceRefresh)
    }

    func fetchFaultTypes(forceRefresh: Bool = false) async throws -> [RepairCategoryGroup] {
        try await fetchFaultTypes(forceRefresh: forceRefresh)
    }

    func uploadPhoto(jpegData: Data, fileName: String = "photo.jpg") async throws -> Int {
        try await uploadPhoto(jpegData: jpegData, fileName: fileName)
    }
}

// MARK: - Campus Adapter Factory Contract

/// Root factory contract: implemented by private `GokeAdapters` when present,
/// or falls back to `UnavailableCampusAdapterFactory` in open-source builds.
public protocol CampusAdapterFactory: Sendable {
    var isSupported: Bool { get }

    func makeJxfwClient() -> any JxfwAdapterClient
    func makeJxfwNoticesClient() -> any JxfwNoticesAdapterClient
    func makeJwcwxClient() -> any JwcwxAdapterClient
    func makeTzcsClient() -> any TzcsAdapterClient
    func makeHotWaterBackend() -> any HotWaterAdapterBackend
    func makeWorkStudyClient() -> any WorkStudyAdapterClient
    func makeErkeClient() -> any ErkeAdapter
    func makeRepairClient() -> any RepairAdapter
}

public extension CampusAdapterFactory {
    func makeWorkStudyClient() -> any WorkStudyAdapterClient {
        UnavailableWorkStudyAdapterClient()
    }

    func makeErkeClient() -> any ErkeAdapter {
        UnavailableErkeAdapter()
    }

    func makeRepairClient() -> any RepairAdapter {
        UnavailableRepairAdapter()
    }
}
