import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("JwcwxAdapterClient contract")
struct JwcwxAdapterContractTests {
    private struct MinimalJwcwxClient: JwcwxAdapterClient {
        let isSupported: Bool = true
        var isAuthenticated: Bool { get async { false } }

        func login(username: String, password: String) async throws {}
        func resetSession() async {}
        func fetchBuildings() async throws -> [ClassroomBuilding] { [] }
        func fetchRooms(buildingCode: String) async throws -> [ClassroomRoom] { [] }
        func fetchOccupancy(buildingCode: String, date: LocalDate) async throws -> [ClassroomOccupancy] { [] }
        func fetchWeekOccupancy(buildingCode: String, weekStart: LocalDate) async throws -> [LocalDate:
            [ClassroomOccupancy]]
        { [:] }
    }

    private struct CaptchaEnabledJwcwxClient: JwcwxAdapterClient {
        let isSupported: Bool = true
        var isAuthenticated: Bool { get async { false } }
        let challenge: JxfwSliderChallenge

        func login(username: String, password: String) async throws {}
        func resetSession() async {}
        func fetchBuildings() async throws -> [ClassroomBuilding] { [] }
        func fetchRooms(buildingCode: String) async throws -> [ClassroomRoom] { [] }
        func fetchOccupancy(buildingCode: String, date: LocalDate) async throws -> [ClassroomOccupancy] { [] }
        func fetchWeekOccupancy(buildingCode: String, weekStart: LocalDate) async throws -> [LocalDate:
            [ClassroomOccupancy]]
        { [:] }

        func prepareLoginCaptcha(username: String) async throws -> JxfwSliderChallenge? {
            username.isEmpty ? nil : challenge
        }

        func verifyLoginCaptcha(canvasLength: Int, moveLength: Int, tracks: [JxfwSliderTrack]) async throws -> Bool {
            canvasLength > 0 && moveLength > 0 && !tracks.isEmpty
        }
    }

    @Test("Default JwcwxAdapterClient captcha hooks return nil and false")
    func defaultCaptchaHooks() async throws {
        let minimal: any JwcwxAdapterClient = MinimalJwcwxClient()
        let unavailable: any JwcwxAdapterClient = UnavailableJwcwxAdapterClient()

        #expect(try await minimal.prepareLoginCaptcha(username: "3120000001") == nil)
        #expect(try await minimal.verifyLoginCaptcha(canvasLength: 280, moveLength: 100, tracks: []) == false)
        #expect(try await unavailable.prepareLoginCaptcha(username: "3120000001") == nil)
        #expect(try await unavailable.verifyLoginCaptcha(canvasLength: 280, moveLength: 100, tracks: []) == false)
    }

    @Test("Custom JwcwxAdapterClient captcha hooks dispatch dynamically through existential")
    func customCaptchaHooksDispatch() async throws {
        let expected = JxfwSliderChallenge(
            background: Data([0x01, 0x02]),
            piece: Data([0x03, 0x04]),
            canvasLength: 280,
            canvasHeight: 155
        )
        let client: any JwcwxAdapterClient = CaptchaEnabledJwcwxClient(challenge: expected)

        let prepared = try await client.prepareLoginCaptcha(username: "3120000001")
        #expect(prepared == expected)
        #expect(
            try await client.verifyLoginCaptcha(
                canvasLength: 280,
                moveLength: 96,
                tracks: [JxfwSliderTrack(dx: 10, dy: 0, dt: 20)]
            ) == true
        )
    }

    @Test("JxfwAdapterClient and JwcwxAdapterClient conform to CampusLoginCaptchaClient")
    func sharedCaptchaClientProtocolConformance() async throws {
        let expected = JxfwSliderChallenge(
            background: Data([0x0A, 0x0B]),
            piece: Data([0x0C, 0x0D]),
            canvasLength: 280,
            canvasHeight: 155
        )
        let defaultJwcwx: any CampusLoginCaptchaClient = MinimalJwcwxClient()
        let captchaJwcwx: any CampusLoginCaptchaClient = CaptchaEnabledJwcwxClient(challenge: expected)
        let unavailableJxfw: any CampusLoginCaptchaClient = UnavailableJxfwAdapterClient()

        #expect(try await defaultJwcwx.prepareLoginCaptcha(username: "3120000001") == nil)
        #expect(try await defaultJwcwx.verifyLoginCaptcha(canvasLength: 280, moveLength: 80, tracks: []) == false)
        #expect(try await captchaJwcwx.prepareLoginCaptcha(username: "3120000001") == expected)
        #expect(
            try await captchaJwcwx.verifyLoginCaptcha(
                canvasLength: 280,
                moveLength: 80,
                tracks: [JxfwSliderTrack(dx: 8, dy: 0, dt: 20)]
            ) == true
        )
        await #expect(throws: JxfwError.self) {
            _ = try await unavailableJxfw.prepareLoginCaptcha(username: "3120000001")
        }
    }
}
