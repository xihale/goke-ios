import Foundation
import Testing
@testable import GokeCore

@Suite("Erke and Repair Models & Contracts")
struct ErkeAndRepairTests {
    @Test("ErkeActivityPage.hasMore and Codable round-trip")
    func erkeModelsRoundTrip() throws {
        let activity = ErkeActivity(id: 101, name: "学术讲座", periods: 2.0, address: "大讲堂")
        let page = ErkeActivityPage(items: [activity], currentPage: 1, lastPage: 3, total: 25)
        #expect(page.hasMore == true)

        let lastPage = ErkeActivityPage(items: [activity], currentPage: 3, lastPage: 3, total: 25)
        #expect(lastPage.hasMore == false)

        let state = ErkeState(
            overview: ErkeOverview(
                studentName: "张三", campusId: 1, entryYear: 2023, totalPeriods: 18.5, activitiesCount: 6),
            modules: [ErkeModuleProgress(id: 1, name: "思想成长", minPeriods: 8.0, earnedPeriods: 6.0)],
            myActivities: [activity],
            phase: .idle
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(ErkeState.self, from: data)
        #expect(decoded == state)
        #expect(decoded.overview?.campusId == 1)
    }

    @Test("ErkeCampusFilter places user campus first, followed by all and remaining campuses")
    func erkeCampusFilterOrderingAndFiltering() {
        let activities = [
            ErkeActivity(id: 1, name: "大学城活动", campusId: 1),
            ErkeActivity(id: 2, name: "龙洞活动", campusId: 4),
            ErkeActivity(id: 3, name: "未知校区活动", campusId: 9),
        ]
        let ids = ErkeCampusFilter.buildCampusFilterIds(userCampusId: 4, activities: activities)
        #expect(ids == [4, nil, 1, 2, 3, 5, 9])

        let noUserIds = ErkeCampusFilter.buildCampusFilterIds(userCampusId: nil, activities: [])
        #expect(noUserIds == [nil, 1, 2, 3, 4, 5])

        let filtered = ErkeCampusFilter.filterActivities(activities, campusId: 4)
        #expect(filtered.map(\.id) == [2])
        #expect(ErkeCampusFilter.filterActivities(activities, campusId: nil).count == 3)
        #expect(ErkeCampusFilter.label(for: 1) == "大学城")
        #expect(ErkeCampusFilter.label(for: nil) == "全部校区")
    }

    @Test("ErkeActivityVisualState classifies ongoing, upcoming, and ended activities")
    func erkeActivityVisualStateClassification() {
        #expect(
            ErkeActivityVisualState.resolve(for: ErkeActivity(id: 1, name: "A", activityStatus: "ongoing")) == .ongoing)
        #expect(ErkeActivityVisualState.resolve(for: ErkeActivity(id: 2, name: "B", activityStatus: "ended")) == .ended)
        #expect(
            ErkeActivityVisualState.resolve(
                for: ErkeActivity(id: 3, name: "C", applyStatus: "报名中", activityStatus: "未开始")) == .ongoing)
        #expect(
            ErkeActivityVisualState.resolve(for: ErkeActivity(id: 4, name: "D", activityStatus: "not_started"))
                == .upcoming)
    }

    @Test("RepairOrder 14-day auto-complete and local completion rules")
    func repairOrderAutoCompleteRules() {
        let now = LocalDateTime(year: 2026, month: 5, day: 20, hour: 12, minute: 0)

        let recentActive = RepairOrder(
            id: 1,
            dateCreated: "2026-05-06 12:00:01",
            statusName: "已派工",
            cancelTag: "cancel"
        )
        #expect(recentActive.isActive == true)
        #expect(recentActive.canCancel == true)
        #expect(recentActive.canRate == false)
        #expect(recentActive.isAutoCompletedByAge(now: now) == false)
        #expect(recentActive.isEffectivelyActive(now: now) == true)
        #expect(recentActive.isEffectivelyActive(locallyCompletedIds: ["1"], now: now) == false)

        let exact14Days = RepairOrder(
            id: 2,
            dateCreated: "2026-05-06 12:00:00",
            statusName: "已派工"
        )
        #expect(exact14Days.isAutoCompletedByAge(now: now) == true)
        #expect(exact14Days.isEffectivelyActive(now: now) == false)

        let dateOnlyOld = RepairOrder(
            id: 3,
            dateCreated: "2026-05-01",
            statusName: "已受理"
        )
        #expect(dateOnlyOld.isAutoCompletedByAge(now: now) == true)

        let terminalOld = RepairOrder(
            id: 4,
            dateCreated: "2026-04-01 09:30",
            statusName: "已完工",
            valueTag: "rate"
        )
        #expect(terminalOld.isActive == false)
        #expect(terminalOld.canRate == true)
        #expect(terminalOld.isAutoCompletedByAge(now: now) == false)
        #expect(terminalOld.isEffectivelyActive(now: now) == false)
    }

    @Test("RepairFaultType flags lbs323 as requiring AC brand")
    func repairAcFaultFlag() {
        let ac = RepairFaultType(id: RepairConstants.acFaultTypeId, name: "空调故障", largeName: "电器类")
        let light = RepairFaultType(id: "lbs101", name: "日光灯", largeName: "电器类")
        #expect(ac.requiresAcBrand == true)
        #expect(light.requiresAcBrand == false)
    }

    @Test("Unavailable Erke and Repair adapters report unsupported")
    func unavailableAdaptersThrowUnsupported() async {
        let factory = UnavailableCampusAdapterFactory()
        let erke = factory.makeErkeClient()
        let repair = factory.makeRepairClient()
        #expect(erke.isSupported == false)
        #expect(repair.isSupported == false)

        do {
            _ = try await erke.applyActivity(activityId: 42)
            Issue.record("Expected ErkeError.unsupported")
        } catch let err as ErkeError {
            #expect(err.kind == .unsupported)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            _ = try await repair.submitRepair(
                RepairSubmitRequest(
                    schoolId: "1",
                    buildingId: "2",
                    wxType: "lbs323",
                    address: "西三 405",
                    phone: "13800138000",
                    content: "空调不制冷",
                    ktBrand: "美的"
                )
            )
            Issue.record("Expected RepairError.unsupported")
        } catch let err as RepairError {
            #expect(err.kind == .unsupported)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
