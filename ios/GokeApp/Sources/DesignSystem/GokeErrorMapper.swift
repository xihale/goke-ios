import Foundation
import GokeCore

/// Mapped presentation-layer error payload keeping plain user copy separate from diagnostics.
struct MappedGokeError: Sendable, Equatable {
    let message: String
    let diagnosticDetail: String?
    let suggestsRelogin: Bool

    init(
        message: String,
        diagnosticDetail: String? = nil,
        suggestsRelogin: Bool = false
    ) {
        self.message = message
        self.diagnosticDetail = diagnosticDetail
        self.suggestsRelogin = suggestsRelogin
    }
}

/// UI-layer error message mapper translating Swift `Error` values and raw strings into
/// plain Simplified Chinese copy while preserving raw details only for diagnostic copy actions.
enum GokeErrorMapper: Sendable {
    private static let technicalPatterns: [String] = [
        "error domain=",
        "nsurlerrordomain",
        "ekerrordomain",
        "nsposixerrordomain",
        "nscocoaerrordomain",
        "the internet connection appears to be offline",
        "the request timed out",
        "the operation couldn",
        "a server with the specified hostname could not be found",
        "could not connect to the server",
        "network connection was lost",
        "http 4",
        "http 5",
        "status=",
        "code=",
        "exception",
        "timeout",
        "timed out",
        "ssl",
        "tls",
        "json",
        "decodingerror",
        "socket",
        "econn",
        "gatt",
        "bluetooth",
    ]

    private static let timeoutTokens: [String] = [
        "timed out",
        "timeout",
        "超时",
    ]

    private static let networkTokens: [String] = [
        "nsurlerrordomain",
        "offline",
        "cannot find host",
        "hostname could not be found",
        "could not connect",
        "connection was lost",
        "network",
        "socket",
        "ssl",
        "tls",
        "dns",
        "网络",
        "断网",
    ]

    private static let sessionTokens: [String] = [
        "session",
        "token expired",
        "unauthorized",
        "401",
        "403",
        "登录已过期",
        "登录过期",
        "会话过期",
        "会话已过期",
        "重新登录",
        "请先登录",
    ]

    private static let credentialTokens: [String] = [
        "invalid credentials",
        "wrong password",
        "authentication failed",
        "auth failed",
        "密码错误",
        "账号或密码",
        "学号或密码",
        "认证失败",
    ]

    private static let permissionTokens: [String] = [
        "ekerrordomain",
        "permission",
        "not authorized",
        "denied",
        "无权限",
        "未授权",
        "权限",
    ]

    private static let serverTokens: [String] = [
        "http 500",
        "http 502",
        "http 503",
        "http 504",
        "500 internal",
        "502 bad gateway",
        "503 service",
        "504 gateway",
        "服务器异常",
        "服务暂不可用",
    ]

    /// Returns `true` when `raw` appears to be raw exception/domain/non-localized text.
    static func looksTechnical(_ raw: String?) -> Bool {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if technicalPatterns.contains(where: { lower.contains($0) }) {
            return true
        }
        let hasCjk = trimmed.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
        return !hasCjk
    }

    /// Maps any Swift `Error` into plain-language Chinese copy plus optional raw diagnostic detail.
    static func map(
        _ error: any Error,
        fallback: String = "加载或操作失败，请稍后重试"
    ) -> MappedGokeError {
        let rawDetail = String(reflecting: error)

        if let jxfwError = error as? JxfwError {
            return mapJxfwError(jxfwError, rawDetail: rawDetail, fallback: fallback)
        }
        if let tzcsError = error as? TzcsError {
            return mapTzcsError(tzcsError, rawDetail: rawDetail, fallback: fallback)
        }
        if let repairError = error as? RepairError {
            return mapRepairError(repairError, rawDetail: rawDetail, fallback: fallback)
        }
        if let erkeError = error as? ErkeError {
            return mapErkeError(erkeError, rawDetail: rawDetail, fallback: fallback)
        }
        if let workStudyError = error as? WorkStudyError {
            return mapWorkStudyError(workStudyError, rawDetail: rawDetail, fallback: fallback)
        }
        if let urlError = error as? URLError {
            return mapURLError(urlError, rawDetail: rawDetail)
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            let code = URLError.Code(rawValue: nsError.code)
            return mapURLError(URLError(code), rawDetail: rawDetail)
        }
        if nsError.domain == "EKErrorDomain" {
            return MappedGokeError(
                message: "系统日历访问或同步失败，请检查日历权限后重试",
                diagnosticDetail: rawDetail,
                suggestsRelogin: false
            )
        }

        return mapMessage(
            error.localizedDescription,
            rawDetail: rawDetail,
            fallback: fallback
        )
    }

    /// Maps a raw message string to plain-language Chinese copy while preserving technical detail separately.
    static func mapMessage(
        _ raw: String?,
        rawDetail: String? = nil,
        fallback: String = "加载或操作失败，请稍后重试"
    ) -> MappedGokeError {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail =
            (rawDetail?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (trimmed.isEmpty ? nil : trimmed)

        if trimmed.isEmpty {
            return MappedGokeError(message: fallback, diagnosticDetail: detail, suggestsRelogin: false)
        }

        let lower = trimmed.lowercased()
        let suggestsRelogin =
            credentialTokens.contains(where: { lower.contains($0) })
            || sessionTokens.contains(where: { lower.contains($0) })

        if !looksTechnical(trimmed) {
            return MappedGokeError(
                message: trimmed,
                diagnosticDetail: rawDetail,
                suggestsRelogin: suggestsRelogin
            )
        }

        let plainMessage: String
        if timeoutTokens.contains(where: { lower.contains($0) }) {
            plainMessage = "请求超时，服务响应较慢，请稍后重试"
        } else if credentialTokens.contains(where: { lower.contains($0) }) {
            plainMessage = "账号或密码校验失败，请重新登录后重试"
        } else if sessionTokens.contains(where: { lower.contains($0) }) {
            plainMessage = "登录状态已过期，请重新登录后重试"
        } else if permissionTokens.contains(where: { lower.contains($0) }) {
            plainMessage = "缺少所需系统权限，请授权后重试"
        } else if serverTokens.contains(where: { lower.contains($0) }) {
            plainMessage = "校园服务暂时不可用，请稍后重试"
        } else if networkTokens.contains(where: { lower.contains($0) }) {
            plainMessage = "网络连接失败，请检查网络或校园网后重试"
        } else {
            plainMessage = fallback
        }

        return MappedGokeError(
            message: plainMessage,
            diagnosticDetail: detail,
            suggestsRelogin: suggestsRelogin
        )
    }

    private static func mapJxfwError(
        _ error: JxfwError,
        rawDetail: String,
        fallback: String
    ) -> MappedGokeError {
        switch error.kind {
        case .credentials:
            return MappedGokeError(
                message: "账号或密码校验失败，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .session:
            return MappedGokeError(
                message: "教务会话已过期，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .captcha:
            return MappedGokeError(
                message: "统一认证触发了图形验证码，请先在浏览器完成一次登录后重试。",
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .sms:
            return MappedGokeError(
                message: "统一认证需要短信二次验证，请先在校园网或浏览器完成认证。",
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .blocked:
            return MappedGokeError(
                message: "当前网络或 IP 触发了学校安全防护/风控拦截，请尝试切换校园网、关闭代理或稍后重试",
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .network:
            return MappedGokeError(
                message: timeoutTokens.contains(where: { error.message.lowercased().contains($0) })
                    ? "请求超时，教务服务响应较慢，请稍后重试"
                    : CampusErrorPresentation.plainNetworkMessage,
                diagnosticDetail: rawDetail,
                suggestsRelogin: false
            )
        case .unsupported:
            return MappedGokeError(
                message: error.message.isEmpty ? CampusAdapterErrorMessages.unsupported : error.message,
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .protocolError, .other:
            return mapMessage(error.message, rawDetail: rawDetail, fallback: fallback)
        }
    }

    private static func mapTzcsError(
        _ error: TzcsError,
        rawDetail: String,
        fallback: String
    ) -> MappedGokeError {
        switch error.kind {
        case .credentials:
            return MappedGokeError(
                message: "账号或密码校验失败，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .session:
            return MappedGokeError(
                message: "体测会话已过期，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .captcha:
            return MappedGokeError(
                message: looksTechnical(error.message) ? "验证码校验失败，请刷新验证码后重试" : error.message,
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .network:
            return MappedGokeError(
                message: timeoutTokens.contains(where: { error.message.lowercased().contains($0) })
                    ? "请求超时，体测服务响应较慢，请稍后重试"
                    : CampusErrorPresentation.plainNetworkMessage,
                diagnosticDetail: rawDetail,
                suggestsRelogin: false
            )
        case .unsupported:
            return MappedGokeError(
                message: error.message.isEmpty ? CampusAdapterErrorMessages.unsupported : error.message,
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .protocolError, .other:
            return mapMessage(error.message, rawDetail: rawDetail, fallback: fallback)
        }
    }

    private static func mapRepairError(
        _ error: RepairError,
        rawDetail: String,
        fallback: String
    ) -> MappedGokeError {
        switch error.kind {
        case .credentials:
            return MappedGokeError(
                message: "账号或密码校验失败，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .session:
            return MappedGokeError(
                message: "登录状态已过期，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .network:
            return MappedGokeError(
                message: timeoutTokens.contains(where: { error.message.lowercased().contains($0) })
                    ? "请求超时，报修服务响应较慢，请稍后重试"
                    : "网络连接失败，请检查网络或校园网后重试",
                diagnosticDetail: rawDetail,
                suggestsRelogin: false
            )
        case .unsupported:
            return MappedGokeError(
                message: "当前版本暂不支持校园报修服务",
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .validation:
            return mapMessage(error.message, rawDetail: rawDetail, fallback: "提交信息有误，请检查后重试")
        case .protocolError, .other:
            return mapMessage(error.message, rawDetail: rawDetail, fallback: fallback)
        }
    }

    private static func mapErkeError(
        _ error: ErkeError,
        rawDetail: String,
        fallback: String
    ) -> MappedGokeError {
        switch error.kind {
        case .credentials:
            return MappedGokeError(
                message: "账号或密码校验失败，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .session:
            return MappedGokeError(
                message: "登录状态已过期，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .network:
            return MappedGokeError(
                message: timeoutTokens.contains(where: { error.message.lowercased().contains($0) })
                    ? "请求超时，第二课堂服务响应较慢，请稍后重试"
                    : "网络连接失败，请检查网络或校园网后重试",
                diagnosticDetail: rawDetail,
                suggestsRelogin: false
            )
        case .unsupported:
            return MappedGokeError(
                message: "当前版本暂不支持第二课堂服务",
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .protocolError, .other:
            return mapMessage(error.message, rawDetail: rawDetail, fallback: fallback)
        }
    }

    private static func mapWorkStudyError(
        _ error: WorkStudyError,
        rawDetail: String,
        fallback: String
    ) -> MappedGokeError {
        switch error.kind {
        case .credentials:
            return MappedGokeError(
                message: "账号或密码校验失败，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .session:
            return MappedGokeError(
                message: "登录状态已过期，请重新登录后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .captcha:
            return MappedGokeError(
                message: "需要完成安全验证，请稍后重试",
                diagnosticDetail: nil,
                suggestsRelogin: true
            )
        case .network:
            return MappedGokeError(
                message: timeoutTokens.contains(where: { error.message.lowercased().contains($0) })
                    ? "请求超时，勤工俭学服务响应较慢，请稍后重试"
                    : "网络连接失败，请检查网络或校园网后重试",
                diagnosticDetail: rawDetail,
                suggestsRelogin: false
            )
        case .unsupported:
            return MappedGokeError(
                message: "当前版本暂不支持勤工俭学在线报送",
                diagnosticDetail: nil,
                suggestsRelogin: false
            )
        case .protocolError, .other:
            return mapMessage(error.message, rawDetail: rawDetail, fallback: fallback)
        }
    }

    private static func mapURLError(
        _ error: URLError,
        rawDetail: String
    ) -> MappedGokeError {
        let message: String
        switch error.code {
        case .timedOut:
            message = "请求超时，服务响应较慢，请稍后重试"
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
            .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            message = "网络连接失败，请检查网络或校园网后重试"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            message = "安全连接建立失败，请检查网络环境后重试"
        default:
            message = "网络请求失败，请稍后重试"
        }
        return MappedGokeError(message: message, diagnosticDetail: rawDetail, suggestsRelogin: false)
    }
}
