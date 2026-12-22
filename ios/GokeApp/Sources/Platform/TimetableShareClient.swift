import Foundation
import GokeCore
#if canImport(CoreImage)
    import CoreImage
    import CoreImage.CIFilterBuiltins
#endif
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - Quick Share Error & Wire Models (`goke.xeed.ink`)

public struct TimetableShareError: Error, Sendable, Equatable, LocalizedError {
    public let message: String
    public let status: Int

    public init(_ message: String, status: Int = 0) {
        self.message = message
        self.status = status
    }

    public var errorDescription: String? { message }
}

public struct SharedTimetableBody: Sendable, Hashable, Codable {
    public let semester: SharedSemester
    public let courses: [SharedCourse]
    public let exceptions: [SharedCourseException]

    public init(
        semester: SharedSemester,
        courses: [SharedCourse],
        exceptions: [SharedCourseException] = []
    ) {
        self.semester = semester
        self.courses = courses
        self.exceptions = exceptions
    }
}

public struct PutShareRequest: Sendable, Hashable, Codable {
    public let studentId: String
    public let manageToken: String?
    public let name: String
    public let expiresAt: Int64
    public let timetable: SharedTimetableBody

    public init(
        studentId: String,
        manageToken: String? = nil,
        name: String,
        expiresAt: Int64,
        timetable: SharedTimetableBody
    ) {
        self.studentId = studentId
        self.manageToken = manageToken
        self.name = name
        self.expiresAt = expiresAt
        self.timetable = timetable
    }
}

public struct PutShareResponse: Sendable, Hashable, Codable {
    public let code: String
    public let shareUrl: String
    public let manageToken: String?
    public let name: String
    public let updatedAt: Int64
    public let expiresAt: Int64
    public let experimental: Bool

    private enum CodingKeys: String, CodingKey {
        case code, shareUrl, manageToken, name, updatedAt, expiresAt, experimental
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try c.decode(String.self, forKey: .code)
        self.shareUrl = try c.decode(String.self, forKey: .shareUrl)
        self.manageToken = try c.decodeIfPresent(String.self, forKey: .manageToken)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        self.expiresAt = try c.decodeIfPresent(Int64.self, forKey: .expiresAt) ?? 0
        self.experimental = try c.decodeIfPresent(Bool.self, forKey: .experimental) ?? true
    }
}

public struct ShareStatusRequest: Sendable, Hashable, Codable {
    public let studentId: String
    public let manageToken: String

    public init(studentId: String, manageToken: String) {
        self.studentId = studentId
        self.manageToken = manageToken
    }
}

public struct ShareStatusResponse: Sendable, Hashable, Codable {
    public let exists: Bool
    public let code: String?
    public let shareUrl: String?
    public let name: String?
    public let semesterName: String?
    public let updatedAt: Int64?
    public let expiresAt: Int64?

    private enum CodingKeys: String, CodingKey {
        case exists, code, shareUrl, name, semesterName, updatedAt, expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.exists = try c.decodeIfPresent(Bool.self, forKey: .exists) ?? false
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.shareUrl = try c.decodeIfPresent(String.self, forKey: .shareUrl)
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.semesterName = try c.decodeIfPresent(String.self, forKey: .semesterName)
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt)
        self.expiresAt = try c.decodeIfPresent(Int64.self, forKey: .expiresAt)
    }
}

public struct DeleteShareRequest: Sendable, Hashable, Codable {
    public let studentId: String
    public let manageToken: String

    public init(studentId: String, manageToken: String) {
        self.studentId = studentId
        self.manageToken = manageToken
    }
}

public struct DeleteShareResponse: Sendable, Hashable, Codable {
    public let deleted: Bool

    private enum CodingKeys: String, CodingKey {
        case deleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

private struct ShareErrorBody: Decodable {
    let error: String?
    let message: String?
}

public struct ParsedShareReference: Sendable, Hashable {
    public let code: String
    public let serverURL: String?

    public init(code: String, serverURL: String? = nil) {
        self.code = code
        self.serverURL = serverURL
    }
}

// MARK: - HTTP Client (`goke.xeed.ink` `/api/v1/share`)

public struct TimetableShareClient: Sendable {
    public static let defaultServerURL = "https://goke.xeed.ink"

    private let baseURL: String
    private let session: URLSession

    public init(baseURL: String = TimetableShareClient.defaultServerURL, session: URLSession = .shared) throws {
        guard let normalized = Self.normalizeServerURL(baseURL) else {
            let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("http://") {
                throw TimetableShareError("服务器地址仅支持 HTTPS")
            }
            throw TimetableShareError("服务器地址不正确")
        }
        self.baseURL = normalized
        self.session = session
    }

    public static func normalizeServerURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "https://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let comps = URLComponents(string: trimmed),
            let scheme = comps.scheme?.lowercased(),
            scheme == "https",
            let host = comps.host, !host.isEmpty
        else {
            return nil
        }
        return trimmed
    }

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

    /// Parses a Goke share code, share URL (`https://goke.xeed.ink/s/<code>`, `/s/view?code=<code>`,
    /// `/api/v1/share/<code>`), `goke://share/...` deep link, or pasted share text containing a URL.
    public static func parseShareInput(_ rawInput: String) -> ParsedShareReference? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Direct share code
        if isValidShareCode(trimmed) {
            return ParsedShareReference(code: trimmed, serverURL: nil)
        }

        // Extract first http(s):// or goke:// URL using ASCII URL characters so trailing CJK text is not absorbed
        if let urlString = extractFirstURL(from: trimmed),
            let parsed = parseShareURL(urlString)
        {
            return parsed
        }

        // Fallback: try treating the whole input as a URL
        if let parsed = parseShareURL(trimmed) {
            return parsed
        }

        return nil
    }

    /// Resolves the allowed share server URL for a parsed reference.
    /// Security constraint: only the default `https://goke.xeed.ink` or a user-configured custom server
    /// validated by `normalizeServerURL` may be contacted. Returns `nil` if the link points to an untrusted host.
    public static func resolveAllowedServer(
        parsedServerURL: String?,
        configuredServerURL: String? = nil
    ) -> String? {
        let normalizedConfigured = configuredServerURL.flatMap { normalizeServerURL($0) }
        let fallback = normalizedConfigured ?? defaultServerURL

        guard let parsedServerURL, !parsedServerURL.isEmpty else {
            return fallback
        }
        guard let normalizedParsed = normalizeServerURL(parsedServerURL) else {
            return nil
        }

        let allowedOrigins = Set(
            [defaultServerURL, normalizedConfigured]
                .compactMap { $0 }
                .compactMap { normalizedOrigin($0) }
        )
        guard let parsedOrigin = normalizedOrigin(normalizedParsed),
            allowedOrigins.contains(parsedOrigin)
        else {
            return nil
        }
        return normalizedParsed
    }

    public func putShare(_ request: PutShareRequest) async throws -> PutShareResponse {
        try await send(method: "PUT", path: "/share", body: request)
    }

    public func getShare(code: String) async throws -> SharedTimetablePayload {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidShareCode(trimmed) else {
            throw TimetableShareError("分享码格式不正确")
        }
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
            let url = URL(string: "\(baseURL)/api/v1/share/\(encoded)")
        else {
            throw TimetableShareError("服务器地址不正确")
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = 30
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw TimetableShareError("无法连接到服务器：\(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw TimetableShareError("服务器返回了无效响应")
        }
        if http.statusCode == 404 || http.statusCode == 410 {
            throw TimetableShareError("分享链接不存在或已过期，请向对方重新获取。", status: http.statusCode)
        }
        guard (200...299).contains(http.statusCode) else {
            let errBody = try? JSONDecoder().decode(ShareErrorBody.self, from: data)
            let msg = errBody?.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TimetableShareError(
                (msg?.isEmpty == false ? msg! : "服务器返回 \(http.statusCode)"),
                status: http.statusCode
            )
        }
        guard !data.isEmpty else {
            throw TimetableShareError("服务器返回了空响应", status: http.statusCode)
        }
        do {
            return try JSONDecoder().decode(SharedTimetablePayload.self, from: data)
        } catch {
            throw TimetableShareError("解析课表分享数据失败：\(error.localizedDescription)", status: http.statusCode)
        }
    }

    public func status(_ request: ShareStatusRequest) async throws -> ShareStatusResponse {
        try await send(method: "POST", path: "/share/status", body: request)
    }

    public func delete(_ request: DeleteShareRequest) async throws -> DeleteShareResponse {
        try await send(method: "DELETE", path: "/share", body: request)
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

    private static func parseShareURL(_ rawURL: String) -> ParsedShareReference? {
        guard let comps = URLComponents(string: rawURL),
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

        // /s/<code>
        if segments.count >= 2 && segments[0].lowercased() == "s" && isValidShareCode(segments[1]) {
            return ParsedShareReference(code: segments[1], serverURL: origin)
        }
        // /api/v1/share/<code>
        if segments.count >= 4
            && segments[0].lowercased() == "api"
            && segments[1].lowercased() == "v1"
            && segments[2].lowercased() == "share"
            && isValidShareCode(segments[3])
        {
            return ParsedShareReference(code: segments[3], serverURL: origin)
        }
        // /share/<code>
        if segments.count >= 2 && segments[0].lowercased() == "share" && isValidShareCode(segments[1]) {
            return ParsedShareReference(code: segments[1], serverURL: origin)
        }
        return nil
    }

    private static func normalizedOrigin(_ normalizedURL: String) -> String? {
        guard let comps = URLComponents(string: normalizedURL),
            let scheme = comps.scheme?.lowercased(),
            let host = comps.host?.lowercased(), !host.isEmpty
        else {
            return nil
        }
        if let port = comps.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private func send<Req: Encodable, Res: Decodable>(
        method: String,
        path: String,
        body: Req
    ) async throws -> Res {
        guard let url = URL(string: "\(baseURL)/api/v1\(path)") else {
            throw TimetableShareError("服务器地址不正确")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.timeoutInterval = 30
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw TimetableShareError("无法连接到服务器：\(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw TimetableShareError("服务器返回了无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let errBody = try? JSONDecoder().decode(ShareErrorBody.self, from: data)
            let msg = errBody?.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TimetableShareError(
                (msg?.isEmpty == false ? msg! : "服务器返回 \(http.statusCode)"),
                status: http.statusCode
            )
        }
        guard !data.isEmpty else {
            throw TimetableShareError("服务器返回了空响应", status: http.statusCode)
        }
        do {
            return try JSONDecoder().decode(Res.self, from: data)
        } catch {
            throw TimetableShareError("解析服务器响应失败：\(error.localizedDescription)", status: http.statusCode)
        }
    }
}

// MARK: - Local Share Record Persistence

public struct TimetableShareRecord: Sendable, Hashable, Codable {
    public var serverUrl: String
    public var displayName: String
    public var boundStudentId: String
    public var code: String
    public var shareUrl: String
    public var semesterName: String
    public var updatedAt: Int64
    public var expiresAt: Int64

    public init(
        serverUrl: String,
        displayName: String,
        boundStudentId: String,
        code: String,
        shareUrl: String,
        semesterName: String,
        updatedAt: Int64,
        expiresAt: Int64
    ) {
        self.serverUrl = serverUrl
        self.displayName = displayName
        self.boundStudentId = boundStudentId
        self.code = code
        self.shareUrl = shareUrl
        self.semesterName = semesterName
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
    }
}

public enum TimetableShareStorage {
    private static let recordKey = "goke.timetableShare.activeRecord"
    private static let serverUrlKey = "goke.timetableShare.customServerUrl"
    private static let manageTokenKey = KeychainKey.custom("timetable.share.manageToken")

    public static func loadRecord() -> TimetableShareRecord? {
        guard let data = UserDefaults.standard.data(forKey: recordKey) else { return nil }
        return try? JSONDecoder().decode(TimetableShareRecord.self, from: data)
    }

    public static func saveRecord(_ record: TimetableShareRecord, manageToken: String?) async {
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: recordKey)
        }
        if let token = manageToken, !token.isEmpty {
            try? await KeychainStore.shared.set(token, for: manageTokenKey)
        }
    }

    public static func loadManageToken() async -> String? {
        try? await KeychainStore.shared.get(manageTokenKey)
    }

    public static func clearRecord() async {
        UserDefaults.standard.removeObject(forKey: recordKey)
        try? await KeychainStore.shared.delete(manageTokenKey)
    }

    public static func loadCustomServerURL() -> String {
        UserDefaults.standard.string(forKey: serverUrlKey) ?? ""
    }

    public static func saveCustomServerURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized = TimetableShareClient.normalizeServerURL(trimmed),
            normalized != TimetableShareClient.defaultServerURL
        else {
            UserDefaults.standard.removeObject(forKey: serverUrlKey)
            return
        }
        UserDefaults.standard.set(normalized, forKey: serverUrlKey)
    }
}

// MARK: - CoreImage QR Code Generator

public enum TimetableQRCodeGenerator {
    #if canImport(UIKit) && canImport(CoreImage)
        /// `CIContext` is thread-safe per Apple documentation; reuse one shared instance to avoid GPU/Metal state churn.
        private nonisolated(unsafe) static let sharedContext = CIContext()
        private static let cacheLock = NSLock()
        private nonisolated(unsafe) static var lastCacheKey: String?
        private nonisolated(unsafe) static var lastCachedImage: UIImage?

        public static func makeUIImage(from string: String, scale: CGFloat = 8) -> UIImage? {
            let cacheKey = "\(scale)|\(string)"
            if let cached = cacheLock.withLock({ lastCacheKey == cacheKey ? lastCachedImage : nil }) {
                return cached
            }
            guard let data = string.data(using: .utf8) else { return nil }
            let filter = CIFilter.qrCodeGenerator()
            filter.setValue(data, forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            guard let outputImage = filter.outputImage else { return nil }
            let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cgImage = sharedContext.createCGImage(transformed, from: transformed.extent) else { return nil }
            let image = UIImage(cgImage: cgImage)
            cacheLock.withLock {
                lastCacheKey = cacheKey
                lastCachedImage = image
            }
            return image
        }
    #endif
}

// MARK: - CoreImage QR Code Decoder

public enum TimetableQRCodeDecoder {
    #if canImport(UIKit) && canImport(CoreImage)
        public static func decodeFirstQRString(from imageData: Data) -> String? {
            guard let ciImage = CIImage(data: imageData) else { return nil }
            let detector = CIDetector(
                ofType: CIDetectorTypeQRCode,
                context: nil,
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
            )
            guard let features = detector?.features(in: ciImage) else { return nil }
            for feature in features {
                if let qr = feature as? CIQRCodeFeature,
                    let msg = qr.messageString?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !msg.isEmpty
                {
                    return msg
                }
            }
            return nil
        }
    #else
        public static func decodeFirstQRString(from imageData: Data) -> String? { nil }
    #endif
}
