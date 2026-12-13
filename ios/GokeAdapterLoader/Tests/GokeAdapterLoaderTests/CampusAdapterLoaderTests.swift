import Testing
import GokeCore
import GokeAdapterLoader

@Suite("CampusAdapterLoader")
struct CampusAdapterLoaderTests {
    @Test("makeFactory matches hasPrivateAdapters and returns consistent fallback in open-source mode")
    func factoryMatchesCompileMode() async {
        let factory = CampusAdapterLoader.makeFactory()
        #expect(factory.isSupported == CampusAdapterLoader.hasPrivateAdapters)

        let jxfw = factory.makeJxfwClient()
        let notices = factory.makeJxfwNoticesClient()
        let jwcwx = factory.makeJwcwxClient()
        let tzcs = factory.makeTzcsClient()
        let hotWater = factory.makeHotWaterBackend()
        let workStudy = factory.makeWorkStudyClient()
        let erke = factory.makeErkeClient()
        let repair = factory.makeRepairClient()

        #expect(jxfw.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(notices.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(jwcwx.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(tzcs.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(hotWater.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(workStudy.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(erke.isSupported == CampusAdapterLoader.hasPrivateAdapters)
        #expect(repair.isSupported == CampusAdapterLoader.hasPrivateAdapters)

        if !CampusAdapterLoader.hasPrivateAdapters {
            do {
                try await jxfw.login(username: "u", password: "p")
                Issue.record("Expected JxfwError.unsupported")
            } catch let err as JxfwError {
                #expect(err.kind == .unsupported)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            do {
                _ = try await tzcs.fetchCaptchaChallenge()
                Issue.record("Expected TzcsError.unsupported")
            } catch let err as TzcsError {
                #expect(err.kind == .unsupported)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            let sms = await hotWater.sendSmsCode(phone: "13800138000")
            if case .err(let code, _) = sms {
                #expect(code == .unsupported)
            } else {
                Issue.record("Expected .err(.unsupported)")
            }

            do {
                _ = try await erke.fetchOverview()
                Issue.record("Expected ErkeError.unsupported")
            } catch let err as ErkeError {
                #expect(err.kind == .unsupported)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            do {
                _ = try await repair.fetchOrders()
                Issue.record("Expected RepairError.unsupported")
            } catch let err as RepairError {
                #expect(err.kind == .unsupported)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }
}
