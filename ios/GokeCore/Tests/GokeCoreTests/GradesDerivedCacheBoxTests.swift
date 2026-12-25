import Foundation
import Testing
@testable import GokeCore
@testable import GokeCoreModel

@Suite("Grades Derived Cache Box")
struct GradesDerivedCacheBoxTests {
    private struct UncachedReferenceResult: Equatable {
        let grouping: Bool
        let countedKeys: Set<String>
        let preTransferKeys: Set<String>
        let supersededKeys: Set<String>
        let countedGrades: [JxfwGrade]
        let excludedGrades: [JxfwGrade]
        let availableTerms: [String]
        let termScopedGrades: [JxfwGrade]
        let termScopedExcludedGrades: [JxfwGrade]
        let categories: [String]
        let summary: JxfwGradeSummary
        let averageScore: Double?
        let displayedGrades: [JxfwGrade]
        let preTransferVisible: [JxfwGrade]
        let otherExcludedVisible: [JxfwGrade]
        let displayedRowIds: [String]
        let preTransferRowIds: [String]
        let otherExcludedRowIds: [String]
        let finishedExams: [ExamEntry]
        let pendingGradeExamKeys: Set<String>
    }

    private func computeUncachedReference(
        grades: [JxfwGrade],
        planCodes: [String],
        selectedTerm: String?,
        searchText: String,
        excludedKeys: Set<String>,
        excludedCategories: Set<String>,
        snapshot: AppSnapshot,
        deferredExamKeys: Set<String>,
        dismissedAutoDeferredExamKeys: Set<String>,
        hasSavedCredentials: Bool,
        autoGradeCheckEnabled: Bool,
        now: LocalDateTime
    ) -> UncachedReferenceResult {
        let grouping = !planCodes.isEmpty
        let countedKeys =
            grouping
            ? JxfwParse.countedGradeKeys(planCourseCodes: planCodes, grades: grades)
            : Set(grades.map(\.filterKey))
        let countedGrades = grouping ? grades.filter { countedKeys.contains($0.filterKey) } : grades
        let excludedGrades = grouping ? grades.filter { !countedKeys.contains($0.filterKey) } : []
        let availableTerms = Array(Set(countedGrades.map(\.term).filter { !$0.isEmpty })).sorted(by: >)
        let termScopedGrades =
            selectedTerm.map { term in countedGrades.filter { $0.term == term } } ?? countedGrades
        let termScopedExcludedGrades =
            selectedTerm.map { term in excludedGrades.filter { $0.term == term } } ?? excludedGrades
        let preTransferKeys =
            grouping ? JxfwParse.preTransferGradeKeys(planCourseCodes: planCodes, grades: grades) : []
        let categories = JxfwParse.gradeCategories(termScopedGrades)
        let supersededKeys = JxfwParse.supersededGradeKeys(grades)
        let summary = JxfwParse.summarizeGrades(
            termScopedGrades,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories,
            supersededKeys: supersededKeys
        )

        let active = JxfwParse.filterGrades(
            termScopedGrades,
            excludedKeys: excludedKeys,
            excludedCategories: excludedCategories
        )
        var weightedSum = 0.0
        var creditSum = 0.0
        var plainSum = 0.0
        var plainCount = 0
        for g in active {
            if JxfwParse.isDeferredGrade(g) || JxfwParse.isUngradedGrade(g) || supersededKeys.contains(g.filterKey) {
                continue
            }
            guard let numeric = Double(g.score.trimmingCharacters(in: .whitespacesAndNewlines)), numeric.isFinite else {
                continue
            }
            plainSum += numeric
            plainCount += 1
            if let c = g.credit, c > 0.0 {
                weightedSum += numeric * c
                creditSum += c
            }
        }
        let averageScore: Double? =
            if creditSum > 0.0 {
                weightedSum / creditSum
            } else {
                plainCount > 0 ? (plainSum / Double(plainCount)) : nil
            }

        func searchScoped(_ list: [JxfwGrade]) -> [JxfwGrade] {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let filtered =
                query.isEmpty
                ? list
                : list.filter {
                    $0.name.localizedCaseInsensitiveContains(query)
                        || $0.code.localizedCaseInsensitiveContains(query)
                        || $0.category.localizedCaseInsensitiveContains(query)
                }
            return filtered.sorted { lhs, rhs in
                if lhs.term != rhs.term { return lhs.term > rhs.term }
                return lhs.name < rhs.name
            }
        }

        func rowIds(_ list: [JxfwGrade]) -> [String] {
            var counts: [String: Int] = [:]
            return list.map { grade in
                let base = "\(grade.filterKey)|\(grade.examType)|\(grade.status)"
                let index = counts[base, default: 0]
                counts[base] = index + 1
                return index == 0 ? base : "\(base)#\(index)"
            }
        }

        let displayedGrades = searchScoped(termScopedGrades)
        let preTransferVisible = searchScoped(
            termScopedExcludedGrades.filter { preTransferKeys.contains($0.filterKey) }
        )
        let otherExcludedVisible = searchScoped(
            termScopedExcludedGrades.filter { !preTransferKeys.contains($0.filterKey) }
        )

        let nowMinute = LocalDateTime(
            date: now.date,
            time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: 0)
        )
        let finishedExams = ExamSchedule.build(
            snapshot: snapshot,
            now: nowMinute,
            grades: grades,
            manualDeferredKeys: deferredExamKeys,
            dismissedAutoDeferredKeys: dismissedAutoDeferredExamKeys
        ).finished
        let pendingGradeExamKeys: Set<String> =
            if hasSavedCredentials && autoGradeCheckEnabled {
                Set(
                    JxfwGradeCheck.pendingExamsForGradeCheck(
                        snapshot: snapshot,
                        now: nowMinute,
                        grades: grades,
                        manualDeferredKeys: deferredExamKeys,
                        dismissedAutoDeferredKeys: dismissedAutoDeferredExamKeys
                    ).map(\.key)
                )
            } else {
                []
            }

        return UncachedReferenceResult(
            grouping: grouping,
            countedKeys: countedKeys,
            preTransferKeys: preTransferKeys,
            supersededKeys: supersededKeys,
            countedGrades: countedGrades,
            excludedGrades: excludedGrades,
            availableTerms: availableTerms,
            termScopedGrades: termScopedGrades,
            termScopedExcludedGrades: termScopedExcludedGrades,
            categories: categories,
            summary: summary,
            averageScore: averageScore,
            displayedGrades: displayedGrades,
            preTransferVisible: preTransferVisible,
            otherExcludedVisible: otherExcludedVisible,
            displayedRowIds: rowIds(displayedGrades),
            preTransferRowIds: rowIds(preTransferVisible),
            otherExcludedRowIds: rowIds(otherExcludedVisible),
            finishedExams: finishedExams,
            pendingGradeExamKeys: pendingGradeExamKeys
        )
    }

    private func makeExamSnapshot(baseDate: LocalDate = LocalDate(year: 2027, month: 1, day: 10)) -> AppSnapshot {
        let semester = Semester(
            id: "sem-202601",
            name: "2026 Fall",
            week1Monday: LocalDate(year: 2026, month: 9, day: 1),
            totalWeeks: 18,
            isCurrent: true,
            updatedAt: 1
        )
        var events: [Event] = []
        for idx in 0..<10 {
            let day = baseDate.addingDays(idx - 12)
            events.append(
                Event(
                    id: "jxfw-exam/202601/\(2000 + idx)",
                    title: "考试：期末科目\(idx)",
                    start: LocalDateTime(date: day, time: LocalTime(hour: 9, minute: 0)),
                    end: LocalDateTime(date: day, time: LocalTime(hour: 11, minute: 0)),
                    location: "教\(idx + 1)-101",
                    kind: .EXAM,
                    updatedAt: 1
                )
            )
        }
        return AppSnapshot(semesters: [semester], events: events)
    }

    private func makeLargeTranscript(gradeCount: Int = 80, planCodeCount: Int = 70) -> (
        grades: [JxfwGrade], planCodes: [String]
    ) {
        let terms = ["202301", "202302", "202401", "202402", "202501", "202502"]
        let categories = ["必修课", "专业选修课", "实践环节", JxfwParse.electiveCategory]
        var planCodes: [String] = []
        planCodes.reserveCapacity(planCodeCount)
        for idx in 0..<planCodeCount {
            planCodes.append(String(format: "CS%04d", idx))
        }

        var grades: [JxfwGrade] = []
        grades.reserveCapacity(gradeCount)
        for idx in 0..<gradeCount {
            let term = terms[idx % terms.count]
            let isPreTransfer = idx >= 68 && idx < 74
            let isElective = idx >= 74 && idx < 78
            let isRetakeOld = idx == 78
            let isRetakeNew = idx == 79

            let code: String
            let name: String
            let score: String
            let gpa: Double?
            let category: String
            let status: String
            let examType: String

            if isRetakeOld {
                code = "CS0005"
                name = "数据结构"
                score = "0"
                gpa = 0.0
                category = "必修课"
                status = "缓考"
                examType = "缓考"
            } else if isRetakeNew {
                code = "CS0005"
                name = "数据结构"
                score = "89"
                gpa = 3.9
                category = "必修课"
                status = ""
                examType = "重修"
            } else if isPreTransfer {
                code = String(format: "OLD%03d", idx)
                name = "原专业基础课\(idx)"
                score = "\(75 + (idx % 20))"
                gpa = 2.5 + Double(idx % 15) * 0.1
                category = "必修课"
                status = ""
                examType = "正常考试"
            } else if isElective {
                code = String(format: "GE%03d", idx)
                name = "通识选修课\(idx)"
                score = "\(82 + (idx % 15))"
                gpa = 3.2 + Double(idx % 10) * 0.1
                category = JxfwParse.electiveCategory
                status = ""
                examType = "正常考试"
            } else {
                code = String(format: "CS%04d", idx % planCodeCount)
                name = idx == 5 ? "数据结构" : "计算机专业课\(idx)"
                score = idx % 19 == 0 ? "优秀" : "\(68 + (idx % 30))"
                gpa = idx % 19 == 0 ? 4.5 : Double(68 + (idx % 30) - 50) / 10.0
                category = categories[idx % 3]
                status = ""
                examType = "正常考试"
            }

            grades.append(
                JxfwGrade(
                    term: term,
                    code: code,
                    name: name,
                    credit: Double((idx % 4) + 1),
                    score: score,
                    gpa: gpa,
                    category: category,
                    studyMode: "初修",
                    examType: examType,
                    status: status
                )
            )
        }
        return (grades, planCodes)
    }

    @Test("GradesDerivedCacheBox matches uncached JxfwParse and ExamSchedule semantics across edge cases")
    @MainActor
    func parityWithUncachedReferenceImplementation() {
        let grades: [JxfwGrade] = [
            // In-plan passing course
            JxfwGrade(
                term: "202601", code: "CS101", name: "算法设计", credit: 3.0,
                score: "92", gpa: 4.2, category: "必修课", studyMode: "初修", examType: "正常考试"
            ),
            // Duplicate row to verify stable suffixing (base + base#1)
            JxfwGrade(
                term: "202601", code: "CS101", name: "算法设计", credit: 3.0,
                score: "92", gpa: 4.2, category: "必修课", studyMode: "初修", examType: "正常考试"
            ),
            // Superseded 0-GPA placeholder + later passing retake
            JxfwGrade(
                term: "202502", code: "CS102", name: "操作系统", credit: 4.0,
                score: "0", gpa: 0.0, category: "必修课", studyMode: "初修", examType: "缓考", status: "缓考"
            ),
            JxfwGrade(
                term: "202601", code: "CS102", name: "操作系统", credit: 4.0,
                score: "86", gpa: 3.6, category: "必修课", studyMode: "重修", examType: "正常考试"
            ),
            // Public elective outside study plan (must remain counted)
            JxfwGrade(
                term: "202502", code: "GE201", name: "西方音乐赏析", credit: 1.5,
                score: "优秀", gpa: 4.5, category: JxfwParse.electiveCategory, studyMode: "初修", examType: "正常考试"
            ),
            // Pre-transfer course (not in plan and not public elective)
            JxfwGrade(
                term: "202501", code: "ME100", name: "工程制图", credit: 2.5,
                score: "84", gpa: 3.4, category: "必修课", studyMode: "初修", examType: "正常考试"
            ),
            // Failed in-plan course (other excluded, not pre-transfer)
            JxfwGrade(
                term: "202502", code: "CS103", name: "编译原理", credit: 3.0,
                score: "52", gpa: 0.0, category: "必修课", studyMode: "初修", examType: "正常考试"
            ),
            // Ungraded placeholder
            JxfwGrade(
                term: "202601", code: "CS104", name: "软件工程", credit: 2.0,
                score: "", gpa: nil, category: "专业选修课", studyMode: "初修", examType: "正常考试"
            ),
            // Matches finished exam course name so it is excluded from pending grade check
            JxfwGrade(
                term: "202601", code: "CS105", name: "期末科目0", credit: 2.0,
                score: "90", gpa: 4.0, category: "必修课", studyMode: "初修", examType: "正常考试"
            ),
        ]
        let planCodes = ["CS101", "CS102", "CS103", "CS104", "CS105"]
        let snapshot = makeExamSnapshot()
        let now = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 12),
            time: LocalTime(hour: 14, minute: 20, second: 35)
        )

        let scenarios:
            [(
                planCodes: [String],
                selectedTerm: String?,
                searchText: String,
                excludedKeys: Set<String>,
                excludedCategories: Set<String>,
                hasSavedCredentials: Bool,
                autoGradeCheckEnabled: Bool
            )] = [
                (planCodes, nil, "", [], [], true, true),
                (planCodes, "202601", "", [], [], true, true),
                (planCodes, nil, "  算法 ", [], [], true, false),
                (planCodes, nil, "制图", [grades[0].filterKey], ["必修课"], false, true),
                ([], nil, "", [], [], true, true),
            ]

        let cache = GradesDerivedCacheBox()
        for scenario in scenarios {
            let expected = computeUncachedReference(
                grades: grades,
                planCodes: scenario.planCodes,
                selectedTerm: scenario.selectedTerm,
                searchText: scenario.searchText,
                excludedKeys: scenario.excludedKeys,
                excludedCategories: scenario.excludedCategories,
                snapshot: snapshot,
                deferredExamKeys: [],
                dismissedAutoDeferredExamKeys: [],
                hasSavedCredentials: scenario.hasSavedCredentials,
                autoGradeCheckEnabled: scenario.autoGradeCheckEnabled,
                now: now
            )
            let actual = cache.resolve(
                grades: grades,
                planCodes: scenario.planCodes,
                selectedTerm: scenario.selectedTerm,
                searchText: scenario.searchText,
                excludedKeys: scenario.excludedKeys,
                excludedCategories: scenario.excludedCategories,
                snapshotRevision: 1,
                snapshot: snapshot,
                deferredExamKeys: [],
                dismissedAutoDeferredExamKeys: [],
                hasSavedCredentials: scenario.hasSavedCredentials,
                autoGradeCheckEnabled: scenario.autoGradeCheckEnabled,
                now: now
            )

            #expect(actual.grouping == expected.grouping)
            #expect(actual.countedKeys == expected.countedKeys)
            #expect(actual.preTransferKeys == expected.preTransferKeys)
            #expect(actual.supersededKeys == expected.supersededKeys)
            #expect(actual.countedGrades == expected.countedGrades)
            #expect(actual.excludedGrades == expected.excludedGrades)
            #expect(actual.availableTerms == expected.availableTerms)
            #expect(actual.termScopedGrades == expected.termScopedGrades)
            #expect(actual.termScopedExcludedGrades == expected.termScopedExcludedGrades)
            #expect(actual.categories == expected.categories)
            #expect(actual.summary == expected.summary)
            #expect(actual.averageScore == expected.averageScore)
            #expect(actual.displayedGrades == expected.displayedGrades)
            #expect(actual.preTransferVisible == expected.preTransferVisible)
            #expect(actual.otherExcludedVisible == expected.otherExcludedVisible)
            #expect(actual.displayedRows.map(\.id) == expected.displayedRowIds)
            #expect(actual.preTransferRows.map(\.id) == expected.preTransferRowIds)
            #expect(actual.otherExcludedRows.map(\.id) == expected.otherExcludedRowIds)
            #expect(actual.finishedExams == expected.finishedExams)
            #expect(actual.pendingGradeExamKeys == expected.pendingGradeExamKeys)
        }

        // Verify duplicate ID suffixing explicitly on the first scenario
        let dupCheck = cache.resolve(
            grades: grades,
            planCodes: planCodes,
            selectedTerm: "202601",
            searchText: "算法",
            excludedKeys: [],
            excludedCategories: [],
            snapshotRevision: 1,
            snapshot: snapshot,
            deferredExamKeys: [],
            dismissedAutoDeferredExamKeys: [],
            hasSavedCredentials: true,
            autoGradeCheckEnabled: true,
            now: now
        )
        #expect(dupCheck.displayedRows.count == 2)
        #expect(dupCheck.displayedRows[1].id == "\(dupCheck.displayedRows[0].id)#1")

        // Verify plain-average fallback when creditSum == 0
        let zeroCreditGrades = [
            JxfwGrade(term: "202601", code: "Z1", name: "无学分课1", credit: 0.0, score: "80", gpa: 3.0),
            JxfwGrade(term: "202601", code: "Z2", name: "无学分课2", credit: nil, score: "90", gpa: 4.0),
        ]
        let plainFallback = cache.resolve(
            grades: zeroCreditGrades,
            planCodes: [],
            selectedTerm: nil,
            searchText: "",
            excludedKeys: [],
            excludedCategories: [],
            snapshotRevision: 1,
            snapshot: snapshot,
            deferredExamKeys: [],
            dismissedAutoDeferredExamKeys: [],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: now
        )
        #expect(plainFallback.averageScore == 85.0)
    }

    @Test("Three-tier invalidation isolates query, base, and exam recomputations")
    @MainActor
    func tieredInvalidationAndCounterIsolation() {
        let dataset = makeLargeTranscript(gradeCount: 20, planCodeCount: 15)
        let snapshot = makeExamSnapshot()
        let baseNow = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 12),
            time: LocalTime(hour: 10, minute: 30, second: 5)
        )
        let sameMinuteLaterSecond = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 12),
            time: LocalTime(hour: 10, minute: 30, second: 59)
        )
        let nextMinute = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 12),
            time: LocalTime(hour: 10, minute: 31, second: 0)
        )

        let cache = GradesDerivedCacheBox()

        func resolve(
            grades: [JxfwGrade] = dataset.grades,
            planCodes: [String] = dataset.planCodes,
            selectedTerm: String? = nil,
            searchText: String = "",
            excludedKeys: Set<String> = [],
            excludedCategories: Set<String> = [],
            snapshotRevision: UInt64 = 1,
            deferredExamKeys: Set<String> = [],
            dismissedAutoDeferredExamKeys: Set<String> = [],
            hasSavedCredentials: Bool = true,
            autoGradeCheckEnabled: Bool = true,
            now: LocalDateTime = baseNow
        ) -> GradesDerivedSnapshot {
            cache.resolve(
                grades: grades,
                planCodes: planCodes,
                selectedTerm: selectedTerm,
                searchText: searchText,
                excludedKeys: excludedKeys,
                excludedCategories: excludedCategories,
                snapshotRevision: snapshotRevision,
                snapshot: snapshot,
                deferredExamKeys: deferredExamKeys,
                dismissedAutoDeferredExamKeys: dismissedAutoDeferredExamKeys,
                hasSavedCredentials: hasSavedCredentials,
                autoGradeCheckEnabled: autoGradeCheckEnabled,
                now: now
            )
        }

        // Initial cold resolve
        let initial = resolve()
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 1)
        #expect(cache.examsComputeCount == 1)

        // Identical repeated reads (e.g., toggling finishedExamsExpanded or opening detail sheet)
        for _ in 0..<10 {
            let repeatSnapshot = resolve(now: sameMinuteLaterSecond)
            #expect(repeatSnapshot == initial)
        }
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 1)
        #expect(cache.examsComputeCount == 1)

        // Search text change -> query tier ONLY
        _ = resolve(searchText: "计算机")
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 2)
        #expect(cache.examsComputeCount == 1)

        // Simulator course exclusion -> query tier ONLY
        _ = resolve(searchText: "计算机", excludedKeys: [dataset.grades[0].filterKey])
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 3)
        #expect(cache.examsComputeCount == 1)

        // Simulator category exclusion -> query tier ONLY
        _ = resolve(searchText: "计算机", excludedKeys: [dataset.grades[0].filterKey], excludedCategories: ["必修课"])
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 4)
        #expect(cache.examsComputeCount == 1)

        // Term filter change -> query tier ONLY
        _ = resolve(
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"]
        )
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 5)
        #expect(cache.examsComputeCount == 1)

        // Study plan change -> base + query tiers, exams tier stays cached
        let updatedPlanCodes = Array(dataset.planCodes.dropLast())
        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"]
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 1)

        // Exam-only inputs invalidate ONLY exams tier
        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 2)

        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"]
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 3)

        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"],
            dismissedAutoDeferredExamKeys: ["event:jxfw-exam/202601/2001"]
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 4)

        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"],
            dismissedAutoDeferredExamKeys: ["event:jxfw-exam/202601/2001"],
            hasSavedCredentials: false
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 5)

        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"],
            dismissedAutoDeferredExamKeys: ["event:jxfw-exam/202601/2001"],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 6)

        _ = resolve(
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"],
            dismissedAutoDeferredExamKeys: ["event:jxfw-exam/202601/2001"],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: nextMinute
        )
        #expect(cache.baseComputeCount == 2)
        #expect(cache.queryComputeCount == 6)
        #expect(cache.examsComputeCount == 7)

        // Transcript change invalidates all three tiers
        var updatedGrades = dataset.grades
        updatedGrades.append(
            JxfwGrade(term: "202601", code: "CS0099", name: "人工智能", credit: 3.0, score: "95", gpa: 4.5)
        )
        _ = resolve(
            grades: updatedGrades,
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"],
            dismissedAutoDeferredExamKeys: ["event:jxfw-exam/202601/2001"],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: nextMinute
        )
        #expect(cache.baseComputeCount == 3)
        #expect(cache.queryComputeCount == 7)
        #expect(cache.examsComputeCount == 8)

        // clear() evicts all three tiers
        cache.clear()
        _ = resolve(
            grades: updatedGrades,
            planCodes: updatedPlanCodes,
            selectedTerm: "202502",
            searchText: "计算机",
            excludedKeys: [dataset.grades[0].filterKey],
            excludedCategories: ["必修课"],
            snapshotRevision: 2,
            deferredExamKeys: ["event:jxfw-exam/202601/2000"],
            dismissedAutoDeferredExamKeys: ["event:jxfw-exam/202601/2001"],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: nextMinute
        )
        #expect(cache.baseComputeCount == 4)
        #expect(cache.queryComputeCount == 8)
        #expect(cache.examsComputeCount == 9)
    }

    @Test("Benchmark: 80 grades and 70 plan codes show clear latency reduction across search and simulator frames")
    @MainActor
    func benchmark80Grades70PlanCodesSearchAndSimulator() {
        let dataset = makeLargeTranscript(gradeCount: 80, planCodeCount: 70)
        let snapshot = makeExamSnapshot()
        let now = LocalDateTime(
            date: LocalDate(year: 2027, month: 1, day: 12),
            time: LocalTime(hour: 15, minute: 10, second: 0)
        )

        struct FrameInput {
            let searchText: String
            let excludedKeys: Set<String>
            let excludedCategories: Set<String>
            let secondOffset: Int
        }

        var frames: [FrameInput] = []
        let searchSteps = ["", "计", "计算", "计算机", "计算机专", "数据", "数据结构", "CS00", "CS001", ""]
        for (idx, query) in searchSteps.enumerated() {
            frames.append(FrameInput(searchText: query, excludedKeys: [], excludedCategories: [], secondOffset: idx))
        }
        var excluded: Set<String> = []
        for idx in 0..<10 {
            excluded.insert(dataset.grades[idx].filterKey)
            frames.append(
                FrameInput(
                    searchText: "",
                    excludedKeys: excluded,
                    excludedCategories: idx >= 5 ? ["专业选修课"] : [],
                    secondOffset: 10 + idx
                )
            )
        }
        // 30 repeated UI re-render frames (expanding finished exams, presenting sheets, scrolling)
        for idx in 0..<30 {
            frames.append(
                FrameInput(
                    searchText: "",
                    excludedKeys: excluded,
                    excludedCategories: ["专业选修课"],
                    secondOffset: 20 + (idx % 35)
                )
            )
        }

        let clock = ContinuousClock()

        // Before: replicate the exact uncached GradesView body work (quadratic filter closures + duplicate ExamSchedule.build)
        var uncachedChecksum = 0
        let uncachedDuration = clock.measure {
            for frame in frames {
                let frameNow = LocalDateTime(
                    date: now.date,
                    time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: frame.secondOffset)
                )
                let countedGrades = dataset.grades.filter {
                    JxfwParse.countedGradeKeys(planCourseCodes: dataset.planCodes, grades: dataset.grades)
                        .contains($0.filterKey)
                }
                let excludedGrades = dataset.grades.filter {
                    !JxfwParse.countedGradeKeys(planCourseCodes: dataset.planCodes, grades: dataset.grades)
                        .contains($0.filterKey)
                }
                let summary = JxfwParse.summarizeGrades(
                    countedGrades,
                    excludedKeys: frame.excludedKeys,
                    excludedCategories: frame.excludedCategories,
                    supersededKeys: JxfwParse.supersededGradeKeys(dataset.grades)
                )
                let active = JxfwParse.filterGrades(
                    countedGrades,
                    excludedKeys: frame.excludedKeys,
                    excludedCategories: frame.excludedCategories
                )
                var weightedSum = 0.0
                var creditSum = 0.0
                for g in active {
                    if JxfwParse.isDeferredGrade(g)
                        || JxfwParse.isUngradedGrade(g)
                        || JxfwParse.supersededGradeKeys(dataset.grades).contains(g.filterKey)
                    {
                        continue
                    }
                    if let numeric = Double(g.score), let c = g.credit, c > 0.0 {
                        weightedSum += numeric * c
                        creditSum += c
                    }
                }
                let preTransferVisible = excludedGrades.filter {
                    JxfwParse.preTransferGradeKeys(planCourseCodes: dataset.planCodes, grades: dataset.grades)
                        .contains($0.filterKey)
                }
                let otherExcludedVisible = excludedGrades.filter {
                    !JxfwParse.preTransferGradeKeys(planCourseCodes: dataset.planCodes, grades: dataset.grades)
                        .contains($0.filterKey)
                }
                let finishedExams = ExamSchedule.build(
                    snapshot: snapshot,
                    now: frameNow,
                    grades: dataset.grades
                ).finished
                let pendingKeys = Set(
                    JxfwGradeCheck.pendingExamsForGradeCheck(
                        snapshot: snapshot,
                        now: frameNow,
                        grades: dataset.grades
                    ).map(\.key)
                )
                var supersededRowHits = 0
                for g in countedGrades where JxfwParse.supersededGradeKeys(dataset.grades).contains(g.filterKey) {
                    supersededRowHits += 1
                }
                uncachedChecksum &+=
                    summary.count
                    + Int(creditSum)
                    + preTransferVisible.count
                    + otherExcludedVisible.count
                    + finishedExams.count
                    + pendingKeys.count
                    + supersededRowHits
            }
        }

        // After: GradesDerivedCacheBox (Tier 1 & Tier 3 computed once; Tier 2 computed only on query/simulator changes)
        let cache = GradesDerivedCacheBox()
        var cachedChecksum = 0
        let cachedDuration = clock.measure {
            for frame in frames {
                let frameNow = LocalDateTime(
                    date: now.date,
                    time: LocalTime(hour: now.time.hour, minute: now.time.minute, second: frame.secondOffset)
                )
                let derived = cache.resolve(
                    grades: dataset.grades,
                    planCodes: dataset.planCodes,
                    selectedTerm: nil,
                    searchText: frame.searchText,
                    excludedKeys: frame.excludedKeys,
                    excludedCategories: frame.excludedCategories,
                    snapshotRevision: 1,
                    snapshot: snapshot,
                    deferredExamKeys: [],
                    dismissedAutoDeferredExamKeys: [],
                    hasSavedCredentials: true,
                    autoGradeCheckEnabled: true,
                    now: frameNow
                )
                var supersededRowHits = 0
                for row in derived.countedGrades where derived.supersededKeys.contains(row.filterKey) {
                    supersededRowHits += 1
                }
                cachedChecksum &+=
                    derived.summary.count
                    + Int(derived.summary.totalCredits)
                    + derived.preTransferVisible.count
                    + derived.otherExcludedVisible.count
                    + derived.finishedExams.count
                    + derived.pendingGradeExamKeys.count
                    + supersededRowHits
            }
        }

        #expect(cache.baseComputeCount == 1)
        #expect(cache.examsComputeCount == 1)
        #expect(cache.queryComputeCount == 20)
        #expect(cachedChecksum != 0)
        #expect(uncachedChecksum != 0)
        #expect(cachedDuration < uncachedDuration)
    }

    @Test("Regression: GradesView uses GradesDerivedCacheBox and avoids uncached grade-set and ExamSchedule calls")
    func gradesViewUsesDerivedCacheBoxWithoutUncachedCalls() throws {
        let jxfwViewsURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // GokeCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // GokeCore
            .deletingLastPathComponent()  // ios
            .appendingPathComponent("GokeApp/Sources/Features/Campus/JxfwViews.swift")

        let source = try String(contentsOf: jxfwViewsURL, encoding: .utf8)
        let startRange = try #require(source.range(of: "public struct GradesView: View"))
        let endRange = try #require(source.range(of: "public struct PhysicalTestView: View"))
        let gradesViewSlice = String(source[startRange.lowerBound..<endRange.lowerBound])

        #expect(gradesViewSlice.contains("GradesDerivedCacheBox()"))
        #expect(gradesViewSlice.contains("derivedCache.resolve("))
        #expect(!gradesViewSlice.contains("JxfwParse.countedGradeKeys("))
        #expect(!gradesViewSlice.contains("JxfwParse.preTransferGradeKeys("))
        #expect(!gradesViewSlice.contains("JxfwParse.supersededGradeKeys("))
        #expect(!gradesViewSlice.contains("ExamSchedule.build("))
        #expect(!gradesViewSlice.contains("JxfwGradeCheck.pendingExamsForGradeCheck("))
    }

    @Test("Scale, scoreOverrides, and hypotheticals invalidate only Tier 2 and compute delta + trends")
    @MainActor
    func scaleAndSimulationInvalidateQueryTierOnly() {
        let cache = GradesDerivedCacheBox()
        let grades = [
            JxfwGrade(term: "202401", code: "CS101", name: "高等数学", credit: 4.0, score: "84", gpa: 3.4, category: "必修课"),
            JxfwGrade(term: "202402", code: "CS201", name: "数据结构", credit: 4.0, score: "92", gpa: 4.2, category: "必修课"),
        ]
        let snapshot = makeExamSnapshot()
        let now = LocalDateTime(date: LocalDate(year: 2027, month: 1, day: 10), time: LocalTime(hour: 10, minute: 0))

        let baseline = cache.resolve(
            grades: grades,
            planCodes: [],
            selectedTerm: nil,
            searchText: "",
            excludedKeys: [],
            excludedCategories: [],
            snapshotRevision: 1,
            snapshot: snapshot,
            deferredExamKeys: [],
            dismissedAutoDeferredExamKeys: [],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: now
        )
        #expect(baseline.scale == .gdut5)
        #expect(baseline.gpaDelta == nil)
        #expect(baseline.trendPoints.count == 2)
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 1)
        #expect(cache.examsComputeCount == 1)

        let scaled = cache.resolve(
            grades: grades,
            planCodes: [],
            selectedTerm: nil,
            searchText: "",
            excludedKeys: [],
            excludedCategories: [],
            snapshotRevision: 1,
            snapshot: snapshot,
            deferredExamKeys: [],
            dismissedAutoDeferredExamKeys: [],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: now,
            scale: .standard4
        )
        #expect(scaled.scale == .standard4)
        #expect(abs((scaled.summary.weightedGpa ?? 0) - 3.5) < 1e-9)
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 2)
        #expect(cache.examsComputeCount == 1)

        let simulated = cache.resolve(
            grades: grades,
            planCodes: [],
            selectedTerm: nil,
            searchText: "",
            excludedKeys: [],
            excludedCategories: [],
            snapshotRevision: 1,
            snapshot: snapshot,
            deferredExamKeys: [],
            dismissedAutoDeferredExamKeys: [],
            hasSavedCredentials: false,
            autoGradeCheckEnabled: false,
            now: now,
            scale: .gdut5,
            scoreOverrides: [grades[0].filterKey: "94"],
            hypotheticals: [JxfwHypotheticalGrade(id: "h1", name: "机器学习", credit: 2.0, score: "95")]
        )
        #expect(simulated.gpaDelta != nil)
        #expect((simulated.gpaDelta ?? 0) > 0.0)
        #expect(abs((simulated.officialSummary.weightedGpa ?? 0) - 3.8) < 1e-9)
        #expect(cache.baseComputeCount == 1)
        #expect(cache.queryComputeCount == 3)
        #expect(cache.examsComputeCount == 1)
    }
}
