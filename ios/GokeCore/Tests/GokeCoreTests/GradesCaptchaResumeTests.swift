import Foundation
import Testing
@testable import GokeCore

@Suite("Grades CAPTCHA resume routing")
struct GradesCaptchaResumeTests {
    @Test("transcript .captcha error opens slider challenge and resumes login + transcript lookup")
    func transcriptCaptchaOpensChallengeAndResumesTranscript() async throws {
        let challenge = JxfwSliderChallenge(
            background: Data([0x01, 0x02]),
            piece: Data([0x03, 0x04])
        )
        let lastFailedAction: GradesLoadAction = .transcript
        var events: [String] = []

        let prepareOutcome = try await GradesCaptchaResumeFlow.handleTranscriptCaptchaError(
            prepareCaptcha: {
                events.append("prepareCaptcha")
                return challenge
            },
            resumeWithoutChallenge: {
                events.append("unexpectedResumeWithoutChallenge")
                return .resumedTranscript
            }
        )
        #expect(prepareOutcome == .presentCaptcha(challenge))
        #expect(lastFailedAction == .transcript)
        #expect(lastFailedAction.diagnosticSource == "Jxfw.transcript")

        let resumeOutcome = try await GradesCaptchaResumeFlow.resumeAfterCaptcha(
            lastFailedAction: lastFailedAction,
            loginAndPersistCredentials: {
                events.append("loginAndPersistCredentials")
            },
            fetchGradesViaTranscript: {
                events.append("fetchGradesViaTranscript")
            },
            completeStandardRefresh: {
                events.append("completeStandardRefresh")
            }
        )
        #expect(resumeOutcome == .resumedTranscript)
        #expect(events == ["prepareCaptcha", "loginAndPersistCredentials", "fetchGradesViaTranscript"])
    }

    @Test("standard refresh .captcha error resumes standard refresh without calling transcript lookup")
    func refreshCaptchaResumesStandardRefresh() async throws {
        var events: [String] = []

        let resumeOutcome = try await GradesCaptchaResumeFlow.resumeAfterCaptcha(
            lastFailedAction: .refresh,
            loginAndPersistCredentials: {
                events.append("loginAndPersistCredentials")
            },
            fetchGradesViaTranscript: {
                events.append("fetchGradesViaTranscript")
            },
            completeStandardRefresh: {
                events.append("completeStandardRefresh")
            }
        )
        #expect(resumeOutcome == .resumedRefresh)
        #expect(GradesLoadAction.refresh.diagnosticSource == "Jxfw.grades")
        #expect(events == ["completeStandardRefresh"])
    }
}
