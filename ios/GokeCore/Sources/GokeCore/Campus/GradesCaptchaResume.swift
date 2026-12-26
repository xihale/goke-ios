import Foundation

/// Action that last failed on the grades screen, used to route error retry and post-CAPTCHA resume.
public enum GradesLoadAction: String, Sendable, Equatable {
    case refresh
    case transcript

    public var diagnosticSource: String {
        switch self {
        case .refresh:
            return "Jxfw.grades"
        case .transcript:
            return "Jxfw.transcript"
        }
    }
}

/// Outcome of handling a `.captcha` error or completing CAPTCHA verification on the grades screen.
public enum GradesCaptchaResumeOutcome: Sendable, Equatable {
    case presentCaptcha(JxfwSliderChallenge)
    case resumedRefresh
    case resumedTranscript
}

/// Pure coordination helpers for grades CAPTCHA recovery so `.transcript` lookups open the slider
/// CAPTCHA sheet, mint `CASTGC` via prepared login, and resume transcript lookup instead of standard refresh.
public enum GradesCaptchaResumeFlow {
    public static func handleTranscriptCaptchaError(
        prepareCaptcha: () async throws -> JxfwSliderChallenge?,
        resumeWithoutChallenge: () async throws -> GradesCaptchaResumeOutcome
    ) async throws -> GradesCaptchaResumeOutcome {
        if let challenge = try await prepareCaptcha() {
            return .presentCaptcha(challenge)
        }
        return try await resumeWithoutChallenge()
    }

    public static func resumeAfterCaptcha(
        lastFailedAction: GradesLoadAction,
        loginAndPersistCredentials: () async throws -> Void,
        fetchGradesViaTranscript: () async throws -> Void,
        completeStandardRefresh: () async throws -> Void
    ) async throws -> GradesCaptchaResumeOutcome {
        switch lastFailedAction {
        case .transcript:
            try await loginAndPersistCredentials()
            try await fetchGradesViaTranscript()
            return .resumedTranscript
        case .refresh:
            try await completeStandardRefresh()
            return .resumedRefresh
        }
    }
}
