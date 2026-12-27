import Foundation
import Testing
@testable import GokeCore

@Suite("Global Cross-Entity Search")
struct GlobalSearchTests {
    private static let semester = Semester(
        id: "sem-1",
        name: "2026秋季学期",
        week1Monday: LocalDate(year: 2026, month: 9, day: 7)
    )

    private static var sampleSnapshot: AppSnapshot {
        AppSnapshot(
            semesters: [semester],
            courses: [
                Course(
                    id: "c-algo",
                    semesterId: "sem-1",
                    name: "数据结构与算法",
                    teacher: "张教授",
                    room: "教二-301",
                    dayOfWeek: 1,
                    startPeriod: 1,
                    endPeriod: 2,
                    weeks: Set(1...16),
                    note: "每周五提交实验报告"
                ),
                Course(
                    id: "c-algo-exam",
                    semesterId: "sem-1",
                    name: "算法期中考试",
                    teacher: "张教授",
                    room: "教一-105",
                    dayOfWeek: 3,
                    startPeriod: 3,
                    endPeriod: 4,
                    weeks: [9],
                    kind: .EXAM
                ),
                Course(
                    id: "c-deleted",
                    semesterId: "sem-1",
                    name: "已删除的高等数学",
                    teacher: "张教授",
                    room: "教二-301",
                    dayOfWeek: 2,
                    startPeriod: 1,
                    endPeriod: 2,
                    weeks: [1],
                    deletedAt: 123_456
                ),
            ],
            events: [
                Event(
                    id: "e-club",
                    title: "ACM 社团宣讲会",
                    start: LocalDateTime(year: 2026, month: 9, day: 15, hour: 19, minute: 0),
                    end: LocalDateTime(year: 2026, month: 9, day: 15, hour: 21, minute: 0),
                    location: "大礼堂-B201",
                    note: "带上算法笔记",
                    category: "社团"
                ),
                Event(
                    id: "e-exam",
                    title: "线性代数期末考试",
                    start: LocalDateTime(year: 2026, month: 12, day: 20, hour: 9, minute: 0),
                    end: LocalDateTime(year: 2026, month: 12, day: 20, hour: 11, minute: 0),
                    location: "工学馆-402",
                    category: "考试",
                    kind: .EXAM
                ),
                Event(
                    id: "e-deleted",
                    title: "已取消的考试",
                    start: LocalDateTime(year: 2026, month: 12, day: 21, hour: 9, minute: 0),
                    end: LocalDateTime(year: 2026, month: 12, day: 21, hour: 11, minute: 0),
                    kind: .EXAM,
                    deletedAt: 999
                ),
            ],
            tasks: [
                GokeTask(
                    id: "t-hw1",
                    title: "完成链表实验",
                    note: "注意边界条件",
                    listId: "l-hw",
                    tags: ["实验", "urgent"],
                    priority: 3,
                    courseId: "c-algo"
                ),
                GokeTask(
                    id: "t-hw1-sub",
                    title: "编写单元测试用例",
                    parentId: "t-hw1"
                ),
                GokeTask(
                    id: "t-parcel",
                    title: "取菜鸟快递",
                    listId: "l-life",
                    source: .PARCEL,
                    extra: ["code": "5-2-8841", "place": "西区菜鸟驿站", "company": "顺丰"]
                ),
                GokeTask(
                    id: "t-exam",
                    title: "大学英语四级考试",
                    priority: 3,
                    extra: ["kind": "EXAM", "location": "教三-208"]
                ),
                GokeTask(
                    id: "t-deleted",
                    title: "已删除的链表实验",
                    listId: "l-hw",
                    tags: ["urgent"],
                    priority: 3,
                    deletedAt: 888
                ),
            ],
            lists: [
                TaskList(id: "l-hw", name: "作业"),
                TaskList(id: "l-life", name: "生活"),
            ]
        )
    }

    @Test("Matches courses by teacher and room while excluding tombstones")
    func matchesCoursesAndExcludesTombstones() {
        let byTeacher = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "张教授")
        #expect(byTeacher.courses.map(\.id) == ["c-algo"])
        #expect(byTeacher.exams.map(\.id) == ["c-algo-exam"])
        #expect(!byTeacher.allHits.contains(where: { $0.id == "c-deleted" }))

        let byRoom = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "教二-301")
        #expect(byRoom.courses.map(\.id) == ["c-algo"])
        #expect(byRoom.totalCount == 1)
    }

    @Test("Classifies exams across courses, events, and tasks")
    func classifiesExamsAcrossEntities() {
        let result = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "考试")
        #expect(Set(result.exams.map(\.id)) == Set(["c-algo-exam", "e-exam", "t-exam"]))
        #expect(result.courses.isEmpty)
        #expect(result.events.isEmpty)
        #expect(result.todos.isEmpty)

        let examOnly = GlobalSearch.search(
            snapshot: Self.sampleSnapshot,
            query: "考试",
            category: .exams
        )
        #expect(examOnly.exams.count == 3)
        #expect(examOnly.totalCount == 3)
    }

    @Test("Matches todos by structured tokens, subtasks, linked course, and parcel metadata")
    func matchesTodosWithStructuredFiltersAndMetadata() {
        let structured = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "#作业 @urgent !high")
        #expect(structured.todos.map(\.id) == ["t-hw1"])
        #expect(structured.courses.isEmpty)
        #expect(structured.events.isEmpty)

        let bySubtask = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "单元测试")
        #expect(bySubtask.todos.map(\.id) == ["t-hw1"])

        let byLinkedCourse = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "数据结构")
        #expect(byLinkedCourse.courses.map(\.id) == ["c-algo"])
        #expect(byLinkedCourse.todos.map(\.id) == ["t-hw1"])

        let byParcel = GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "8841")
        #expect(byParcel.todos.map(\.id) == ["t-parcel"])
    }

    @Test("Ranks exact and prefix title matches ahead of substring and note matches")
    func ranksDeterministicallyByRelevance() {
        let snap = AppSnapshot(
            courses: [
                Course(
                    id: "c-note",
                    semesterId: "sem-1",
                    name: "计算机基础",
                    dayOfWeek: 1,
                    startPeriod: 1,
                    endPeriod: 2,
                    weeks: [1],
                    note: "包含算法导论"
                ),
                Course(
                    id: "c-sub",
                    semesterId: "sem-1",
                    name: "数据结构与算法",
                    dayOfWeek: 1,
                    startPeriod: 3,
                    endPeriod: 4,
                    weeks: [1]
                ),
                Course(
                    id: "c-prefix",
                    semesterId: "sem-1",
                    name: "算法设计与分析",
                    dayOfWeek: 2,
                    startPeriod: 1,
                    endPeriod: 2,
                    weeks: [1]
                ),
                Course(
                    id: "c-exact",
                    semesterId: "sem-1",
                    name: "算法",
                    dayOfWeek: 3,
                    startPeriod: 1,
                    endPeriod: 2,
                    weeks: [1]
                ),
            ]
        )
        let result = GlobalSearch.search(snapshot: snap, query: "算法")
        #expect(result.courses.map(\.id) == ["c-exact", "c-prefix", "c-sub", "c-note"])
    }

    @Test("Respects category filter and returns empty on blank query")
    func respectsCategoryFilterAndBlankQuery() {
        #expect(GlobalSearch.search(snapshot: Self.sampleSnapshot, query: "   ").isEmpty)

        let onlyTodos = GlobalSearch.search(
            snapshot: Self.sampleSnapshot,
            query: "算法",
            category: .todos
        )
        #expect(onlyTodos.courses.isEmpty)
        #expect(onlyTodos.exams.isEmpty)
        #expect(onlyTodos.events.isEmpty)
        #expect(onlyTodos.todos.map(\.id) == ["t-hw1"])
    }
}
