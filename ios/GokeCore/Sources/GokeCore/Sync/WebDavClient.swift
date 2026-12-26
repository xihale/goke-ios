import Foundation
import GokeCoreModel

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public struct WebDavConfig: Sendable, Hashable {
    public static let defaultRemotePath = "/goke-sync"
    public static let defaultBackupKeep = 5

    public var serverUrl: String
    public var username: String
    public var password: String
    public var remotePath: String
    public var passphrase: String?
    public var allowInsecureHttp: Bool
    public var remoteBackupKeep: Int

    public init(
        serverUrl: String,
        username: String,
        password: String,
        remotePath: String = Self.defaultRemotePath,
        passphrase: String? = nil,
        allowInsecureHttp: Bool = false,
        remoteBackupKeep: Int = Self.defaultBackupKeep
    ) {
        self.serverUrl = serverUrl
        self.username = username
        self.password = password
        self.remotePath = remotePath
        self.passphrase = passphrase
        self.allowInsecureHttp = allowInsecureHttp
        self.remoteBackupKeep = remoteBackupKeep
    }
}

public enum WebDavError: Error, Sendable, Equatable, LocalizedError {
    case invalidUrl
    case insecureHttpNotAllowed
    case authFailed
    case forbidden
    case notFound
    case conflictPreconditionFailed
    case rateLimited
    case serverError(Int)
    case networkError(String)
    case cryptoError(SyncCryptoError)

    public var errorDescription: String? {
        switch self {
        case .invalidUrl:
            "WebDAV 服务器地址格式无效，请检查链接"
        case .insecureHttpNotAllowed:
            "默认仅允许 HTTPS 连接；若为局域网服务请先开启「允许局域网明文 HTTP」"
        case .authFailed:
            "WebDAV 账号或密码验证失败（401），请检查应用专用密码"
        case .forbidden:
            "WebDAV 目录无读写权限（403），请检查目录路径与权限"
        case .notFound:
            "远端目录或文件不存在（404），请检查服务器地址与路径"
        case .conflictPreconditionFailed:
            "多设备并发写入冲突（412），请点击重试重新合并"
        case .rateLimited:
            "WebDAV 服务器请求过于频繁（429），请稍后重试"
        case .serverError(let code):
            "WebDAV 服务器返回错误（HTTP \(code)），请稍后重试"
        case .networkError:
            "网络连接失败，请检查网络或服务器地址后重试"
        case .cryptoError(let err):
            err.localizedDescription
        }
    }
}

public enum WebDavRollbackError: Error, Sendable, Equatable, LocalizedError {
    case preRestoreSnapshotFailed(String)

    public var errorDescription: String? {
        switch self {
        case .preRestoreSnapshotFailed:
            "未能保存本地恢复前快照，已中止回滚以保护当前数据。请清理设备存储空间后重试。"
        }
    }
}

public struct WebDavRollbackOutcome: Sendable, Equatable {
    public let snapshot: AppSnapshot
    public let restoredRecordCount: Int
    public let pushedEtag: String?
    public let preRestoreSnapshotURL: URL
    public let restoredAt: Int64

    public init(
        snapshot: AppSnapshot,
        restoredRecordCount: Int,
        pushedEtag: String?,
        preRestoreSnapshotURL: URL,
        restoredAt: Int64
    ) {
        self.snapshot = snapshot
        self.restoredRecordCount = restoredRecordCount
        self.pushedEtag = pushedEtag
        self.preRestoreSnapshotURL = preRestoreSnapshotURL
        self.restoredAt = restoredAt
    }
}

public struct WebDavHttpRequest: Sendable, Equatable {
    public var method: String
    public var url: String
    public var headers: [String: String]
    public var body: Data?
    public var maxResponseBytes: Int?

    public init(
        method: String,
        url: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        maxResponseBytes: Int? = nil
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.maxResponseBytes = maxResponseBytes
    }
}

public struct WebDavHttpResponse: Sendable, Equatable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
    }
}

public protocol WebDavTransport: Sendable {
    func execute(_ request: WebDavHttpRequest) async throws -> WebDavHttpResponse
}

public struct RemoteBackupInfo: Sendable, Hashable, Identifiable {
    public var id: String { fileName }
    public let fileName: String
    public let url: String

    public init(fileName: String, url: String) {
        self.fileName = fileName
        self.url = url
    }
}

public struct AttachmentSyncSummary: Sendable, Equatable {
    public let uploaded: Int
    public let downloaded: Int
    public let deletedRemote: Int
    public let skippedOversized: Int

    public init(
        uploaded: Int = 0,
        downloaded: Int = 0,
        deletedRemote: Int = 0,
        skippedOversized: Int = 0
    ) {
        self.uploaded = uploaded
        self.downloaded = downloaded
        self.deletedRemote = deletedRemote
        self.skippedOversized = skippedOversized
    }
}

public struct WebDavSyncOutcome: Sendable, Equatable {
    public let mergeResult: MergeResult
    public let etag: String?
    public let syncedAt: Int64
    public let remoteBackupCreated: Bool

    public init(
        mergeResult: MergeResult,
        etag: String?,
        syncedAt: Int64,
        remoteBackupCreated: Bool
    ) {
        self.mergeResult = mergeResult
        self.etag = etag
        self.syncedAt = syncedAt
        self.remoteBackupCreated = remoteBackupCreated
    }
}

private final class WebDavSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class TaskState {
        var continuation: CheckedContinuation<WebDavHttpResponse, Error>?
        var response: HTTPURLResponse?
        var data = Data()
        var overrideError: WebDavError?
        let maxResponseBytes: Int

        init(
            continuation: CheckedContinuation<WebDavHttpResponse, Error>,
            maxResponseBytes: Int
        ) {
            self.continuation = continuation
            self.maxResponseBytes = maxResponseBytes
        }
    }

    private let lock = NSLock()
    private var states: [Int: TaskState] = [:]

    func register(
        taskIdentifier: Int,
        continuation: CheckedContinuation<WebDavHttpResponse, Error>,
        maxResponseBytes: Int
    ) {
        lock.lock()
        states[taskIdentifier] = TaskState(continuation: continuation, maxResponseBytes: maxResponseBytes)
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        if let state = states[task.taskIdentifier], state.response == nil {
            state.response = response
        }
        lock.unlock()
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        var shouldCancel = false
        lock.lock()
        if let state = states[dataTask.taskIdentifier] {
            if let http = response as? HTTPURLResponse {
                state.response = http
                if http.expectedContentLength > Int64(state.maxResponseBytes) {
                    state.overrideError = WebDavError.networkError(
                        "WebDAV response exceeds maximum allowed size (\(state.maxResponseBytes) bytes)"
                    )
                    shouldCancel = true
                }
            } else {
                state.overrideError = WebDavError.networkError("Non-HTTP response")
                shouldCancel = true
            }
        }
        lock.unlock()
        completionHandler(shouldCancel ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var shouldCancel = false
        lock.lock()
        if let state = states[dataTask.taskIdentifier], state.overrideError == nil {
            if state.data.count + data.count > state.maxResponseBytes {
                state.overrideError = WebDavError.networkError(
                    "WebDAV response exceeds maximum allowed size (\(state.maxResponseBytes) bytes)"
                )
                state.data.removeAll(keepingCapacity: false)
                shouldCancel = true
            } else {
                state.data.append(data)
            }
        }
        lock.unlock()
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let state = states.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        guard let state, let continuation = state.continuation else { return }
        state.continuation = nil

        if let overrideError = state.overrideError {
            continuation.resume(throwing: overrideError)
            return
        }
        if let error {
            continuation.resume(throwing: WebDavError.networkError(error.localizedDescription))
            return
        }
        guard let http = state.response ?? (task.response as? HTTPURLResponse) else {
            continuation.resume(throwing: WebDavError.networkError("Non-HTTP response"))
            return
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let key = k as? String, let val = v as? String {
                headers[key] = val
            }
        }
        continuation.resume(
            returning: WebDavHttpResponse(statusCode: http.statusCode, headers: headers, body: state.data)
        )
    }
}

/// Standard `URLSession` WebDAV transport that blocks HTTP redirects and enforces a response body size cap.
public final class URLSessionWebDavTransport: WebDavTransport, @unchecked Sendable {
    public static let defaultMaxResponseBytes: Int = 16 * 1024 * 1024
    public static let attachmentMaxResponseBytes: Int = 32 * 1024 * 1024
    public static let defaultRequestTimeoutSeconds: TimeInterval = 30
    public static let defaultResourceTimeoutSeconds: TimeInterval = 60
    public static let backgroundRequestTimeoutSeconds: TimeInterval = 15
    public static let backgroundResourceTimeoutSeconds: TimeInterval = 30

    private let session: URLSession
    private let delegate: WebDavSessionDelegate
    private let maxResponseBytes: Int
    private let lifecycleLock = NSLock()
    private var invalidated = false

    public let requestTimeoutSeconds: TimeInterval
    public let resourceTimeoutSeconds: TimeInterval
    public let allowsConstrainedNetworkAccess: Bool

    internal var debugDelegate: AnyObject { delegate }

    public init(
        timeoutSeconds: TimeInterval = URLSessionWebDavTransport.defaultRequestTimeoutSeconds,
        resourceTimeoutSeconds: TimeInterval? = nil,
        allowsConstrainedNetworkAccess: Bool = true,
        maxResponseBytes: Int = URLSessionWebDavTransport.defaultMaxResponseBytes
    ) {
        precondition(maxResponseBytes > 0, "maxResponseBytes must be positive")
        let resolvedResourceTimeout = resourceTimeoutSeconds ?? (timeoutSeconds * 2)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = resolvedResourceTimeout
        #if !os(Linux)
            config.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        #endif
        let sessionDelegate = WebDavSessionDelegate()
        self.delegate = sessionDelegate
        self.maxResponseBytes = maxResponseBytes
        self.requestTimeoutSeconds = timeoutSeconds
        self.resourceTimeoutSeconds = resolvedResourceTimeout
        self.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        self.session = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
    }

    /// Creates a transport tuned for automatic background sync with shorter timeouts
    /// and `allowsConstrainedNetworkAccess = false`.
    public static func background(
        requestTimeoutSeconds: TimeInterval = URLSessionWebDavTransport.backgroundRequestTimeoutSeconds,
        resourceTimeoutSeconds: TimeInterval = URLSessionWebDavTransport.backgroundResourceTimeoutSeconds
    ) -> URLSessionWebDavTransport {
        URLSessionWebDavTransport(
            timeoutSeconds: requestTimeoutSeconds,
            resourceTimeoutSeconds: resourceTimeoutSeconds,
            allowsConstrainedNetworkAccess: false
        )
    }

    deinit {
        invalidate()
    }

    /// Finishes in-flight tasks and invalidates the underlying `URLSession`.
    public func invalidate() {
        lifecycleLock.lock()
        let shouldInvalidate = !invalidated
        invalidated = true
        lifecycleLock.unlock()

        guard shouldInvalidate else { return }
        session.finishTasksAndInvalidate()
    }

    /// Closes the transport by finishing in-flight tasks and invalidating the underlying `URLSession`.
    public func close() {
        invalidate()
    }

    /// Whether `invalidate()` or `close()` has already been called.
    public var isInvalidated: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return invalidated
    }

    public func execute(_ request: WebDavHttpRequest) async throws -> WebDavHttpResponse {
        guard !isInvalidated else {
            throw WebDavError.networkError("WebDAV transport has been invalidated")
        }
        guard let url = URL(string: request.url) else {
            throw WebDavError.invalidUrl
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        final class TaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var task: URLSessionDataTask?
            private var cancelled = false

            func store(_ task: URLSessionDataTask) {
                lock.lock()
                let shouldCancel = cancelled
                self.task = task
                lock.unlock()
                if shouldCancel {
                    task.cancel()
                }
            }
            func cancel() {
                lock.lock()
                cancelled = true
                let current = task
                lock.unlock()
                current?.cancel()
            }
        }

        let box = TaskBox()
        let session = self.session
        let delegate = self.delegate
        let maxBytes = request.maxResponseBytes ?? self.maxResponseBytes

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: urlRequest)
                delegate.register(
                    taskIdentifier: task.taskIdentifier,
                    continuation: continuation,
                    maxResponseBytes: maxBytes
                )
                box.store(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Stateless WebDAV snapshot sync client matching Android `WebDavClient.kt`.
public final class WebDavClient: Sendable {
    public static let syncFileName = "goke-sync.json"
    public static let backupsDirName = "backups"
    public static let attachmentsDirName = "attachments"
    public static let attachmentBlobSuffix = ".enc"
    public static let maxConflictRetries = 3
    private static let probeFileName = ".goke-probe"

    private let transport: any WebDavTransport
    private let clock: @Sendable () -> Int64

    public init(
        transport: any WebDavTransport = URLSessionWebDavTransport(),
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.transport = transport
        self.clock = clock
    }

    public func resolveFolderUrl(_ config: WebDavConfig) throws -> String {
        let rawBase = config.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard let comps = URLComponents(string: rawBase),
            let scheme = comps.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            let host = comps.host,
            !host.isEmpty
        else {
            throw WebDavError.invalidUrl
        }
        if scheme == "http" && !config.allowInsecureHttp {
            throw WebDavError.insecureHttpNotAllowed
        }
        let cleanPath = config.remotePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanPath.isEmpty {
            return "\(rawBase)/"
        }
        return "\(rawBase)/\(cleanPath)/"
    }

    public func testConnection(_ config: WebDavConfig) async throws {
        let folderUrl = try resolveFolderUrl(config)
        try await ensureCollection(config, collectionUrl: folderUrl)
        let probeUrl = "\(folderUrl)\(Self.probeFileName)"
        var headers = authHeaders(config)
        headers["Content-Type"] = "text/plain; charset=utf-8"
        let putResp = try await transport.execute(
            WebDavHttpRequest(
                method: "PUT",
                url: probeUrl,
                headers: headers,
                body: Data("goke-probe".utf8)
            )
        )
        try checkWriteStatus(putResp)
        _ = try? await transport.execute(
            WebDavHttpRequest(
                method: "DELETE",
                url: probeUrl,
                headers: authHeaders(config)
            )
        )
    }

    public func sync(
        config: WebDavConfig,
        localProvider: @Sendable () async throws -> (AppSnapshot, [Record]),
        onApplyRemote: @Sendable (MergeResult) async throws -> Void,
        shouldWriteRemoteBackup: Bool = false,
        maxConflictRetries: Int = WebDavClient.maxConflictRetries,
        knownEtag: String? = nil,
        localHasChanges: Bool = true
    ) async throws -> WebDavSyncOutcome {
        let folderUrl = try resolveFolderUrl(config)
        var conditionalEtag = Self.normalizedEtag(knownEtag)
        var collectionEnsured = false
        if conditionalEtag == nil {
            try await ensureCollection(config, collectionUrl: folderUrl)
            collectionEnsured = true
        }
        let syncFileUrl = "\(folderUrl)\(Self.syncFileName)"

        var attempt = 0
        while true {
            attempt += 1
            var getHeaders = authHeaders(config)
            if let conditionalEtag {
                getHeaders["If-None-Match"] = conditionalEtag
            }
            let getResp = try await transport.execute(
                WebDavHttpRequest(
                    method: "GET",
                    url: syncFileUrl,
                    headers: getHeaders
                )
            )

            let remoteBundle: ExportBundle?
            let remoteEtag: String?
            let remoteUnchanged: Bool
            switch getResp.statusCode {
            case 304:
                remoteBundle = nil
                remoteEtag = Self.normalizedEtag(getResp.header("ETag")) ?? conditionalEtag
                remoteUnchanged = true
            case 200:
                let responseEtag = Self.normalizedEtag(getResp.header("ETag"))
                if let conditionalEtag, let responseEtag, responseEtag == conditionalEtag {
                    remoteBundle = nil
                    remoteEtag = responseEtag
                    remoteUnchanged = true
                } else {
                    do {
                        remoteBundle = try SyncCrypto.decodeBundle(getResp.body, passphrase: config.passphrase)
                    } catch let cryptoErr as SyncCryptoError {
                        throw WebDavError.cryptoError(cryptoErr)
                    }
                    remoteEtag = responseEtag
                    remoteUnchanged = false
                }
            case 404:
                if !collectionEnsured {
                    try await ensureCollection(config, collectionUrl: folderUrl)
                    collectionEnsured = true
                }
                remoteBundle = nil
                remoteEtag = nil
                remoteUnchanged = false
            default:
                throw mapErrorStatus(getResp.statusCode)
            }

            let (localSnapshot, localPurged) = try await localProvider()
            let now = clock()

            let mergeResult: MergeResult
            if remoteUnchanged {
                if !localHasChanges && localPurged.isEmpty {
                    let noOpMerge = MergeResult(
                        mergedSnapshot: localSnapshot,
                        toApplyLocally: [],
                        pulledCount: 0,
                        pushedCount: 0,
                        conflictCount: 0,
                        remoteNeedsUpdate: false
                    )
                    return WebDavSyncOutcome(
                        mergeResult: noOpMerge,
                        etag: remoteEtag,
                        syncedAt: now,
                        remoteBackupCreated: false
                    )
                }
                mergeResult = SnapshotMerger.merge(
                    local: localSnapshot,
                    remote: nil,
                    localPurged: localPurged
                )
            } else {
                mergeResult = SnapshotMerger.merge(
                    local: localSnapshot,
                    remote: remoteBundle?.snapshot,
                    localPurged: localPurged
                )
            }

            if !mergeResult.remoteNeedsUpdate {
                if !mergeResult.toApplyLocally.isEmpty || mergeResult.discardPristineLocal {
                    try await onApplyRemote(mergeResult)
                }
                return WebDavSyncOutcome(
                    mergeResult: mergeResult,
                    etag: remoteEtag,
                    syncedAt: now,
                    remoteBackupCreated: false
                )
            }

            let outBundle = ExportBundle(exportedAt: now, snapshot: mergeResult.mergedSnapshot)
            let encodedPayload: Data
            do {
                encodedPayload = try SyncCrypto.encodeBundle(outBundle, passphrase: config.passphrase)
            } catch let cryptoErr as SyncCryptoError {
                throw WebDavError.cryptoError(cryptoErr)
            }

            var putHeaders = authHeaders(config)
            putHeaders["Content-Type"] = "application/json; charset=utf-8"
            if let remoteEtag, !remoteEtag.isEmpty {
                putHeaders["If-Match"] = remoteEtag
            } else if !remoteUnchanged && remoteBundle == nil {
                putHeaders["If-None-Match"] = "*"
            }

            let putResp = try await transport.execute(
                WebDavHttpRequest(
                    method: "PUT",
                    url: syncFileUrl,
                    headers: putHeaders,
                    body: encodedPayload
                )
            )

            if putResp.statusCode == 412 || putResp.statusCode == 409 {
                conditionalEtag = nil
                if attempt <= maxConflictRetries {
                    continue
                }
                throw WebDavError.conflictPreconditionFailed
            }
            try checkWriteStatus(putResp)

            if !mergeResult.toApplyLocally.isEmpty || mergeResult.discardPristineLocal {
                try await onApplyRemote(mergeResult)
            }

            var backupCreated = false
            if shouldWriteRemoteBackup && config.remoteBackupKeep > 0 {
                do {
                    try await writeRollingBackup(
                        config: config,
                        folderUrl: folderUrl,
                        encodedPayload: encodedPayload,
                        nowMillis: now
                    )
                    backupCreated = true
                } catch {
                    backupCreated = false
                }
            }

            return WebDavSyncOutcome(
                mergeResult: mergeResult,
                etag: Self.normalizedEtag(putResp.header("ETag")),
                syncedAt: now,
                remoteBackupCreated: backupCreated
            )
        }
    }

    public func listRemoteBackups(_ config: WebDavConfig) async throws -> [RemoteBackupInfo] {
        let folderUrl = try resolveFolderUrl(config)
        let backupsUrl = "\(folderUrl)\(Self.backupsDirName)/"
        var headers = authHeaders(config)
        headers["Depth"] = "1"
        let resp = try await transport.execute(
            WebDavHttpRequest(method: "PROPFIND", url: backupsUrl, headers: headers)
        )
        if resp.statusCode == 404 {
            return []
        }
        guard (200...299).contains(resp.statusCode) else {
            throw mapErrorStatus(resp.statusCode)
        }
        let xml = String(data: resp.body, encoding: .utf8) ?? ""
        let names = Self.extractBackupNames(from: xml)
        return names.map { RemoteBackupInfo(fileName: $0, url: "\(backupsUrl)\($0)") }
    }

    public func fetchRemoteBackup(_ config: WebDavConfig, fileName: String) async throws -> ExportBundle {
        guard Self.isValidBackupFileName(fileName) else {
            throw WebDavError.invalidUrl
        }
        let folderUrl = try resolveFolderUrl(config)
        let url = "\(folderUrl)\(Self.backupsDirName)/\(fileName)"
        let resp = try await transport.execute(
            WebDavHttpRequest(method: "GET", url: url, headers: authHeaders(config))
        )
        guard resp.statusCode == 200 else {
            throw mapErrorStatus(resp.statusCode)
        }
        do {
            return try SyncCrypto.decodeBundle(resp.body, passphrase: config.passphrase)
        } catch let cryptoErr as SyncCryptoError {
            throw WebDavError.cryptoError(cryptoErr)
        }
    }

    public func listRemoteAttachments(_ config: WebDavConfig) async throws -> Set<String> {
        let folderUrl = try resolveFolderUrl(config)
        let attachmentsUrl = "\(folderUrl)\(Self.attachmentsDirName)/"
        var headers = authHeaders(config)
        headers["Depth"] = "1"
        let resp = try await transport.execute(
            WebDavHttpRequest(method: "PROPFIND", url: attachmentsUrl, headers: headers)
        )
        if resp.statusCode == 404 {
            return []
        }
        guard (200...299).contains(resp.statusCode) else {
            throw mapErrorStatus(resp.statusCode)
        }
        let xml = String(data: resp.body, encoding: .utf8) ?? ""
        return Self.extractRemoteAttachmentNames(from: xml)
    }

    public func uploadAttachment(
        _ config: WebDavConfig,
        fileName: String,
        plainData: Data
    ) async throws {
        guard Attachment.isSafeFileName(fileName) else {
            throw WebDavError.invalidUrl
        }
        guard let passphrase = config.passphrase, !passphrase.isEmpty else {
            throw WebDavError.cryptoError(.passphraseRequired)
        }
        let folderUrl = try resolveFolderUrl(config)
        let attachmentsUrl = "\(folderUrl)\(Self.attachmentsDirName)/"
        try await ensureCollection(config, collectionUrl: folderUrl)
        try await ensureCollection(config, collectionUrl: attachmentsUrl)
        let encryptedPayload: Data
        do {
            encryptedPayload = try SyncCrypto.encodeAttachmentBlob(plainData, passphrase: passphrase)
        } catch let cryptoErr as SyncCryptoError {
            throw WebDavError.cryptoError(cryptoErr)
        }
        let encodedName = Self.encodePathSegment("\(fileName)\(Self.attachmentBlobSuffix)")
        var headers = authHeaders(config)
        headers["Content-Type"] = "application/json; charset=utf-8"
        let putResp = try await transport.execute(
            WebDavHttpRequest(
                method: "PUT",
                url: "\(attachmentsUrl)\(encodedName)",
                headers: headers,
                body: encryptedPayload
            )
        )
        try checkWriteStatus(putResp)
    }

    public func downloadAttachment(
        _ config: WebDavConfig,
        fileName: String
    ) async throws -> Data? {
        guard Attachment.isSafeFileName(fileName) else {
            throw WebDavError.invalidUrl
        }
        guard let passphrase = config.passphrase, !passphrase.isEmpty else {
            throw WebDavError.cryptoError(.passphraseRequired)
        }
        let folderUrl = try resolveFolderUrl(config)
        let encodedName = Self.encodePathSegment("\(fileName)\(Self.attachmentBlobSuffix)")
        let url = "\(folderUrl)\(Self.attachmentsDirName)/\(encodedName)"
        let resp = try await transport.execute(
            WebDavHttpRequest(
                method: "GET",
                url: url,
                headers: authHeaders(config),
                maxResponseBytes: URLSessionWebDavTransport.attachmentMaxResponseBytes
            )
        )
        if resp.statusCode == 404 {
            return nil
        }
        guard resp.statusCode == 200 else {
            throw mapErrorStatus(resp.statusCode)
        }
        do {
            return try SyncCrypto.decodeAttachmentBlob(resp.body, passphrase: passphrase)
        } catch let cryptoErr as SyncCryptoError {
            throw WebDavError.cryptoError(cryptoErr)
        }
    }

    public func deleteRemoteAttachment(
        _ config: WebDavConfig,
        fileName: String
    ) async throws {
        guard Attachment.isSafeFileName(fileName) else {
            throw WebDavError.invalidUrl
        }
        let folderUrl = try resolveFolderUrl(config)
        let encodedName = Self.encodePathSegment("\(fileName)\(Self.attachmentBlobSuffix)")
        let url = "\(folderUrl)\(Self.attachmentsDirName)/\(encodedName)"
        let resp = try await transport.execute(
            WebDavHttpRequest(method: "DELETE", url: url, headers: authHeaders(config))
        )
        if resp.statusCode == 404 {
            return
        }
        guard (200...299).contains(resp.statusCode) else {
            throw mapErrorStatus(resp.statusCode)
        }
    }

    /// Synchronizes encrypted attachment binaries referenced by active courses and tasks:
    /// - Skips cleanly when no encryption passphrase is configured (never uploads plaintext student files).
    /// - Uploads local files missing on WebDAV (capped at `Attachment.maxAttachmentBytes`).
    /// - Downloads remote files missing locally.
    /// - Removes remote orphan blobs only when unreferenced by all `Course` and `GokeTask` records.
    public func syncAttachments(
        _ config: WebDavConfig,
        snapshot: AppSnapshot,
        hasLocal: @Sendable (String) -> Bool,
        readLocal: @Sendable (String) -> Data?,
        writeLocal: @Sendable (String, Data) -> Bool,
        deleteRemoteOrphans: Bool = true
    ) async throws -> AttachmentSyncSummary {
        guard let passphrase = config.passphrase, !passphrase.isEmpty else {
            return AttachmentSyncSummary()
        }
        let referenced = AttachmentRefs.referencedFileNames(in: snapshot, includeDeleted: false)
        let remoteFiles = try await listRemoteAttachments(config)
        let folderUrl = try resolveFolderUrl(config)
        let attachmentsUrl = "\(folderUrl)\(Self.attachmentsDirName)/"
        var collectionEnsured = !remoteFiles.isEmpty

        var uploaded = 0
        var downloaded = 0
        var deletedRemote = 0
        var skippedOversized = 0

        for fileName in referenced.sorted() {
            if remoteFiles.contains(fileName) { continue }
            guard hasLocal(fileName), let plain = readLocal(fileName), !plain.isEmpty else { continue }
            if plain.count > Attachment.maxAttachmentBytes {
                skippedOversized += 1
                continue
            }
            if !collectionEnsured {
                try await ensureCollection(config, collectionUrl: folderUrl)
                try await ensureCollection(config, collectionUrl: attachmentsUrl)
                collectionEnsured = true
            }
            guard let encryptedPayload = try? SyncCrypto.encodeAttachmentBlob(plain, passphrase: passphrase) else {
                continue
            }
            let encodedName = Self.encodePathSegment("\(fileName)\(Self.attachmentBlobSuffix)")
            var headers = authHeaders(config)
            headers["Content-Type"] = "application/json; charset=utf-8"
            let putResp = try await transport.execute(
                WebDavHttpRequest(
                    method: "PUT",
                    url: "\(attachmentsUrl)\(encodedName)",
                    headers: headers,
                    body: encryptedPayload
                )
            )
            if (200...299).contains(putResp.statusCode) {
                uploaded += 1
            }
        }

        for fileName in referenced.sorted() {
            if hasLocal(fileName) || !remoteFiles.contains(fileName) { continue }
            guard let plain = try? await downloadAttachment(config, fileName: fileName), !plain.isEmpty else {
                continue
            }
            if writeLocal(fileName, plain) {
                downloaded += 1
            }
        }

        if deleteRemoteOrphans && !remoteFiles.isEmpty {
            let orphans = AttachmentRefs.orphanFileNames(
                storedFiles: remoteFiles,
                snapshot: snapshot,
                includeDeleted: false
            )
            for orphan in orphans {
                do {
                    try await deleteRemoteAttachment(config, fileName: orphan)
                    deletedRemote += 1
                } catch {
                    // Best-effort orphan cleanup; ignore individual deletion failures.
                }
            }
        }

        return AttachmentSyncSummary(
            uploaded: uploaded,
            downloaded: downloaded,
            deletedRemote: deletedRemote,
            skippedOversized: skippedOversized
        )
    }

    private static func extractRemoteAttachmentNames(from xml: String) -> Set<String> {
        guard
            let regex = try? NSRegularExpression(
                pattern: #"<(?:[a-zA-Z0-9_-]+:)?href[^>]*>([^<]+)</(?:[a-zA-Z0-9_-]+:)?href>"#,
                options: [.caseInsensitive]
            )
        else {
            return []
        }
        let nsXml = xml as NSString
        let matches = regex.matches(in: xml, range: NSRange(location: 0, length: nsXml.length))
        var result = Set<String>()
        for match in matches where match.numberOfRanges >= 2 {
            let rawHref = nsXml.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = rawHref.hasSuffix("/") ? String(rawHref.dropLast()) : rawHref
            let lastSegment = trimmed.split(separator: "/").last.map(String.init) ?? ""
            guard !lastSegment.isEmpty else { continue }
            let decoded = lastSegment.removingPercentEncoding ?? lastSegment
            guard decoded.hasSuffix(attachmentBlobSuffix) else { continue }
            let baseName = String(decoded.dropLast(attachmentBlobSuffix.count))
            if Attachment.isSafeFileName(baseName) {
                result.insert(baseName)
            }
        }
        return result
    }

    private static func encodePathSegment(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    public func pushSnapshotDirect(_ config: WebDavConfig, snapshot: AppSnapshot) async throws -> String? {
        let folderUrl = try resolveFolderUrl(config)
        try await ensureCollection(config, collectionUrl: folderUrl)
        let syncFileUrl = "\(folderUrl)\(Self.syncFileName)"
        let now = clock()
        let payload: Data
        do {
            payload = try SyncCrypto.encodeBundle(
                ExportBundle(exportedAt: now, snapshot: snapshot),
                passphrase: config.passphrase
            )
        } catch let cryptoErr as SyncCryptoError {
            throw WebDavError.cryptoError(cryptoErr)
        }
        var headers = authHeaders(config)
        headers["Content-Type"] = "application/json; charset=utf-8"
        let resp = try await transport.execute(
            WebDavHttpRequest(method: "PUT", url: syncFileUrl, headers: headers, body: payload)
        )
        try checkWriteStatus(resp)
        return Self.normalizedEtag(resp.header("ETag"))
    }

    /// Rolls back both remote and local state to a historical remote backup safely.
    ///
    /// Order of operations:
    /// 1. Fetch and decode the remote backup without mutating local or remote state.
    /// 2. Write a local `pre-restore-` safety snapshot into `backupsDirectory`.
    /// 3. Push the decoded backup snapshot to remote `goke-sync.json` directly.
    /// 4. Replace local SQLite records atomically via `RepositoryActor.replaceAll`.
    public func restoreRemoteBackup(
        _ config: WebDavConfig,
        fileName: String,
        repository: RepositoryActor,
        backupsDirectory: URL,
        preRestoreStamp: String? = nil,
        preRestoreKeep: Int = DataExportFileService.defaultPreRestoreKeep,
        onReplacingLocal: (@Sendable (@Sendable () async throws -> Void) async throws -> Void)? = nil
    ) async throws -> WebDavRollbackOutcome {
        let bundle = try await fetchRemoteBackup(config, fileName: fileName)
        let currentSnapshot = await repository.snapshot
        let now = clock()
        let stamp = preRestoreStamp ?? Self.formatBackupStamp(millis: now)

        let preRestoreURL: URL
        do {
            preRestoreURL = try DataExportFileService.createPreRestoreSnapshot(
                snapshot: currentSnapshot,
                nowMillis: now,
                stamp: stamp,
                directory: backupsDirectory,
                keep: preRestoreKeep
            )
        } catch {
            throw WebDavRollbackError.preRestoreSnapshotFailed(String(describing: error))
        }

        let pushedEtag = try await pushSnapshotDirect(config, snapshot: bundle.snapshot)

        let replaceLocal: @Sendable () async throws -> Void = {
            try await repository.replaceAll(with: bundle.snapshot)
        }
        if let onReplacingLocal {
            try await onReplacingLocal(replaceLocal)
        } else {
            try await replaceLocal()
        }

        let updated = await repository.snapshot
        return WebDavRollbackOutcome(
            snapshot: updated,
            restoredRecordCount: bundle.snapshot.allRecords().count,
            pushedEtag: pushedEtag,
            preRestoreSnapshotURL: preRestoreURL,
            restoredAt: now
        )
    }

    private func writeRollingBackup(
        config: WebDavConfig,
        folderUrl: String,
        encodedPayload: Data,
        nowMillis: Int64
    ) async throws {
        let backupsUrl = "\(folderUrl)\(Self.backupsDirName)/"
        try await ensureCollection(config, collectionUrl: backupsUrl)
        let stamp = Self.formatBackupStamp(millis: nowMillis)
        let fileName = "backup-\(stamp).json"
        var headers = authHeaders(config)
        headers["Content-Type"] = "application/json; charset=utf-8"
        let putResp = try await transport.execute(
            WebDavHttpRequest(
                method: "PUT",
                url: "\(backupsUrl)\(fileName)",
                headers: headers,
                body: encodedPayload
            )
        )
        try checkWriteStatus(putResp)

        if let existing = try? await listRemoteBackups(config), existing.count > config.remoteBackupKeep {
            for stale in existing.dropFirst(config.remoteBackupKeep) {
                _ = try? await transport.execute(
                    WebDavHttpRequest(method: "DELETE", url: stale.url, headers: authHeaders(config))
                )
            }
        }
    }

    private func ensureCollection(_ config: WebDavConfig, collectionUrl: String) async throws {
        var propHeaders = authHeaders(config)
        propHeaders["Depth"] = "0"
        let propResp = try await transport.execute(
            WebDavHttpRequest(method: "PROPFIND", url: collectionUrl, headers: propHeaders)
        )
        switch propResp.statusCode {
        case 200...299:
            return
        case 404:
            let mkcolResp = try await transport.execute(
                WebDavHttpRequest(method: "MKCOL", url: collectionUrl, headers: authHeaders(config))
            )
            if !(200...299).contains(mkcolResp.statusCode) && mkcolResp.statusCode != 405 {
                throw mapErrorStatus(mkcolResp.statusCode)
            }
        default:
            throw mapErrorStatus(propResp.statusCode)
        }
    }

    private func authHeaders(_ config: WebDavConfig) -> [String: String] {
        if config.username.isEmpty && config.password.isEmpty {
            return [:]
        }
        let token = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
        return ["Authorization": "Basic \(token)"]
    }

    private func checkWriteStatus(_ resp: WebDavHttpResponse) throws {
        guard (200...299).contains(resp.statusCode) else {
            throw mapErrorStatus(resp.statusCode)
        }
    }

    private func mapErrorStatus(_ code: Int) -> WebDavError {
        switch code {
        case 401: .authFailed
        case 403: .forbidden
        case 404: .notFound
        case 409, 412: .conflictPreconditionFailed
        case 429: .rateLimited
        case 500...599: .serverError(code)
        default: .networkError("HTTP \(code)")
        }
    }

    private static func formatBackupStamp(millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            c.year ?? 1970,
            c.month ?? 1,
            c.day ?? 1,
            c.hour ?? 0,
            c.minute ?? 0,
            c.second ?? 0
        )
    }

    private static var backupNameRegex: Regex<Substring> {
        #/backup-[0-9]{8}-[0-9]{6}\.json/#
    }

    private static func extractBackupNames(from xml: String) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for match in xml.matches(of: backupNameRegex) {
            let name = String(match.output)
            if seen.insert(name).inserted {
                names.append(name)
            }
        }
        return names.sorted(by: >)
    }

    private static func isValidBackupFileName(_ name: String) -> Bool {
        let pattern = #"^backup-[0-9]{8}-[0-9]{6}\.json$"#
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    private static func normalizedEtag(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
