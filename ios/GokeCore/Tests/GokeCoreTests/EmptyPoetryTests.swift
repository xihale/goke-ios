import GokeCoreModel
import Testing

@Suite("EmptyPoetry")
struct EmptyPoetryTests {
    @Test("Every kind expands monotonically from micro to wide")
    func monotonicWidthExpansion() {
        let date = LocalDate(year: 2026, month: 12, day: 14)
        for kind in EmptyPoetry.Kind.allCases {
            let micro = EmptyPoetry.pick(kind: kind, tier: .micro, date: date, multiline: false)
            let short = EmptyPoetry.pick(kind: kind, tier: .short, date: date, multiline: false)
            let medium = EmptyPoetry.pick(kind: kind, tier: .medium, date: date, multiline: false)
            let wide = EmptyPoetry.pick(kind: kind, tier: .wide, date: date, multiline: false)

            #expect(!micro.isEmpty)
            #expect(micro.count <= short.count)
            #expect(short.count <= medium.count)
            #expect(medium.count <= wide.count)
            #expect(!wide.contains("\n"))
        }
    }

    @Test("Daily rotation is deterministic and cycles across days")
    func dailyRotation() {
        let d1 = LocalDate(year: 2026, month: 12, day: 14)
        let d2 = LocalDate(year: 2026, month: 12, day: 15)
        let p1a = EmptyPoetry.pick(kind: .parcel, tier: .medium, date: d1)
        let p1b = EmptyPoetry.pick(kind: .parcel, tier: .medium, date: d1)
        let p2 = EmptyPoetry.pick(kind: .parcel, tier: .medium, date: d2)

        #expect(p1a == p1b)
        #expect(p1a != p2)
    }
}
