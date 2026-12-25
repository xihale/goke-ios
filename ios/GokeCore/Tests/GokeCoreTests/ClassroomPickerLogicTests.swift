import Foundation
import Testing
@testable import GokeCore

@Suite("ClassroomPickerLogic Period Scoping")
struct ClassroomPickerLogicTests {
    @Test("isRoomFree checks targetPeriods when non-empty and whole day otherwise")
    func isRoomFreePeriodScoped() {
        let occupied: Set<Int> = [1, 2, 5]

        #expect(ClassroomPickerLogic.isRoomFree(occupiedPeriods: occupied, targetPeriods: []))
        #expect(!ClassroomPickerLogic.isRoomFree(occupiedPeriods: Set(1...12), targetPeriods: []))

        #expect(ClassroomPickerLogic.isRoomFree(occupiedPeriods: occupied, targetPeriods: [3, 4]))
        #expect(!ClassroomPickerLogic.isRoomFree(occupiedPeriods: occupied, targetPeriods: [2, 3]))
        #expect(!ClassroomPickerLogic.isRoomFree(occupiedPeriods: occupied, targetPeriods: [1, 2]))
        #expect(ClassroomPickerLogic.isRoomFree(occupiedPeriods: occupied, targetPeriods: [0, 13]))
    }

    @Test("roomStatus scopes to targetPeriods when non-empty and whole day when empty")
    func roomStatusPeriodScoped() {
        let occupied: Set<Int> = [1, 2, 3]

        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, hasOccupancyData: false) == .unknown)
        #expect(
            ClassroomPickerLogic.roomStatus(
                occupiedPeriods: occupied,
                targetPeriods: [4, 5],
                hasOccupancyData: false
            ) == .unknown
        )

        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: [], targetPeriods: []) == .fullFree)
        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, targetPeriods: []) == .partialFree)
        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: Set(1...12), targetPeriods: []) == .fullOccupied)

        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, targetPeriods: [4, 5]) == .fullFree)
        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, targetPeriods: [3, 4]) == .partialFree)
        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, targetPeriods: [1, 2]) == .fullOccupied)
        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, targetPeriods: [2]) == .fullOccupied)
        #expect(ClassroomPickerLogic.roomStatus(occupiedPeriods: occupied, targetPeriods: [0, 13]) == .fullFree)
    }

    @Test("roomStatus occupancy-list overload respects targetPeriods")
    func roomStatusOccupancyListOverload() {
        let occupancies = [
            ClassroomOccupancy(id: "1", roomCode: "R1", roomName: "教3-101", periods: [1, 2], type: .COURSE),
            ClassroomOccupancy(id: "2", roomCode: "R1", roomName: "教3-101", periods: [5], type: .BORROWED),
        ]

        #expect(
            ClassroomPickerLogic.roomStatus(
                occupancies: occupancies,
                roomCode: "R1",
                targetPeriods: [3, 4]
            ) == .fullFree
        )
        #expect(
            ClassroomPickerLogic.roomStatus(
                occupancies: occupancies,
                roomCode: "R1",
                targetPeriods: [2, 3]
            ) == .partialFree
        )
        #expect(
            ClassroomPickerLogic.roomStatus(
                occupancies: occupancies,
                roomCode: "R1",
                targetPeriods: [1, 2, 5]
            ) == .fullOccupied
        )
    }

    @Test("freeCount and freeRatio scope to targetPeriods")
    func freeCountAndRatioPeriodScoped() {
        let occupied: Set<Int> = [1, 2, 3]

        #expect(ClassroomPickerLogic.freeCount(occupiedPeriods: occupied) == 9)
        #expect(ClassroomPickerLogic.freeRatio(occupiedPeriods: occupied) == 9.0 / 12.0)

        #expect(ClassroomPickerLogic.freeCount(occupiedPeriods: occupied, targetPeriods: [4, 5]) == 2)
        #expect(ClassroomPickerLogic.freeRatio(occupiedPeriods: occupied, targetPeriods: [4, 5]) == 1.0)

        #expect(ClassroomPickerLogic.freeCount(occupiedPeriods: occupied, targetPeriods: [3, 4]) == 1)
        #expect(ClassroomPickerLogic.freeRatio(occupiedPeriods: occupied, targetPeriods: [3, 4]) == 0.5)

        #expect(ClassroomPickerLogic.freeCount(occupiedPeriods: occupied, targetPeriods: [1, 2]) == 0)
        #expect(ClassroomPickerLogic.freeRatio(occupiedPeriods: occupied, targetPeriods: [1, 2]) == 0.0)

        #expect(
            ClassroomPickerLogic.freeRatio(
                occupiedPeriods: occupied,
                targetPeriods: [4, 5],
                hasOccupancyData: false
            ) == 0.0
        )
    }

    @Test("ClassroomStatus badgeLabel reflects whole-day vs period-scoped context")
    func badgeLabels() {
        #expect(ClassroomStatus.fullFree.badgeLabel == "全天空闲")
        #expect(ClassroomStatus.fullFree.badgeLabel(isPeriodScoped: true) == "所选空闲")
        #expect(ClassroomStatus.partialFree.badgeLabel(isPeriodScoped: true) == "部分空闲")
        #expect(ClassroomStatus.fullOccupied.badgeLabel == "全天满")
        #expect(ClassroomStatus.fullOccupied.badgeLabel(isPeriodScoped: true) == "所选满")
        #expect(ClassroomStatus.unknown.badgeLabel(isPeriodScoped: true) == "未知")
    }
}
