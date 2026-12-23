import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Shared campus error classification and user-facing copy across iOS campus views.
/// Keeps routine off-campus / offline network errors calm and recoverable without exposing raw exception text.
public enum CampusErrorPresentation {
    public static let networkMessagePrefix = "网络连接失败"
    public static let plainNetworkMessage = "网络连接失败，请检查校园网或 VPN 后重试。"

    public static func isNetworkError(_ error: Error) -> Bool {
        if let err = error as? JxfwError {
            return err.kind == .network
        }
        if let err = error as? TzcsError {
            return err.kind == .network
        }
        if let err = error as? RepairError {
            return err.kind == .network
        }
        if let err = error as? ErkeError {
            return err.kind == .network
        }
        if let err = error as? WorkStudyError {
            return err.kind == .network
        }
        if let urlError = error as? URLError {
            return isNetworkURLErrorCode(urlError.code)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            #if canImport(FoundationNetworking)
                if let code = URLError.Code(rawValue: nsError.code) {
                    return isNetworkURLErrorCode(code)
                }
            #else
                return isNetworkURLErrorCode(URLError.Code(rawValue: nsError.code))
            #endif
        }
        return false
    }

    private static func isNetworkURLErrorCode(_ code: URLError.Code) -> Bool {
        switch code {
        case .notConnectedToInternet,
            .cannotFindHost,
            .dnsLookupFailed,
            .timedOut,
            .networkConnectionLost,
            .cannotConnectToHost,
            .secureConnectionFailed,
            .cannotLoadFromNetwork:
            return true
        #if !os(Linux)
            case .internationalRoamingOff,
                .dataNotAllowed,
                .callIsActive:
                return true
        #endif
        default:
            return false
        }
    }

    public static func jxfwErrorMessage(_ error: Error) -> String {
        if let err = error as? JxfwError {
            switch err.kind {
            case .credentials:
                return "学号或密码错误：\(err.message)"
            case .captcha:
                return "统一认证触发了图形验证码，请先在浏览器完成一次登录后重试。"
            case .sms:
                return "统一认证需要短信二次验证，请先在校园网或浏览器完成认证。"
            case .blocked:
                return "当前网络或 IP 触发了学校安全防护/风控拦截，请尝试切换校园网、关闭代理或稍后重试"
            case .session:
                return "教务会话已过期，请重新登录。"
            case .network:
                return plainNetworkMessage
            case .unsupported:
                return err.message.isEmpty ? CampusAdapterErrorMessages.unsupported : err.message
            case .protocolError, .other:
                return err.message
            }
        }
        if isNetworkError(error) {
            return plainNetworkMessage
        }
        return error.localizedDescription
    }

    public static func isUnexpectedJxfwError(_ error: Error) -> Bool {
        if isNetworkError(error) {
            return false
        }
        guard let err = error as? JxfwError else { return true }
        switch err.kind {
        case .protocolError, .other:
            return true
        case .network, .credentials, .captcha, .sms, .blocked, .session, .unsupported:
            return false
        }
    }

    public static func isUnexpectedBannerMessage(_ message: String) -> Bool {
        let expectedPrefixes = [
            networkMessagePrefix,
            "学号或密码错误",
            "统一认证触发了图形验证码",
            "统一认证需要短信二次验证",
            "当前网络或 IP 触发了学校安全防护",
            "教务会话已过期",
            "当前版本暂不支持",
            "需连接校园网",
            "连接校园网方可使用",
            "体测会话已过期",
        ]
        return !expectedPrefixes.contains { message.hasPrefix($0) }
    }

    /// Plain user-facing error message for secondary campus & sync screens
    /// (Repair, Erke, Work-Study, Calendar Sync). Replaces raw network errors with plain campus guidance.
    public static func campusErrorMessage(_ error: Error) -> String {
        if isNetworkError(error) {
            return plainNetworkMessage
        }
        if let err = error as? JxfwError {
            return jxfwErrorMessage(err)
        }
        if let err = error as? RepairError {
            return err.message.isEmpty ? "报修服务暂不可用，请稍后重试。" : err.message
        }
        if let err = error as? ErkeError {
            return err.message.isEmpty ? "第二课堂服务暂不可用，请稍后重试。" : err.message
        }
        if let err = error as? WorkStudyError {
            return err.message.isEmpty ? "勤工俭学服务暂不可用，请稍后重试。" : err.message
        }
        if let err = error as? TzcsError {
            return err.message.isEmpty ? "体测服务暂不可用，请稍后重试。" : err.message
        }
        return error.localizedDescription
    }
}
