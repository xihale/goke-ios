import Foundation
import Testing
@testable import GokeCore

@Suite("JxfwStudyPlan & 官方成绩单口径")
struct JxfwStudyPlanTests {
    private func grade(
        term: String = "202501",
        code: String = "A1",
        name: String = "课程",
        credit: Double? = 1.0,
        score: String = "90",
        gpa: Double? = 4.0,
        category: String = "专业基础课"
    ) -> JxfwGrade {
        JxfwGrade(
            term: term,
            code: code,
            name: name,
            credit: credit,
            score: score,
            gpa: gpa,
            category: category
        )
    }

    private func round4(_ value: Double) -> Double {
        (value * 10_000.0).rounded() / 10_000.0
    }

    // MARK: - 规则一：命中培养方案或公共选修课

    @Test("方案内课程编号命中即计入；编号前后空白不影响命中")
    func planCourseCounts() {
        let grades = [grade(code: "A1"), grade(code: "B2", name: "另一门")]
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: ["A1", "B2"], grades: grades)
                == [grades[0].filterKey, grades[1].filterKey]
        )
        // 课程编号前后空白不影响命中
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: [" A1 "], grades: grades)
                == [grades[0].filterKey]
        )
    }

    @Test("公共选修课跨专业通用，即使不在培养方案内也计入")
    func electiveOutsidePlanCounts() {
        let elective = grade(code: "X9", name: "大学美育(1)", category: "公共选修课")
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: [], grades: [elective])
                == [elective.filterKey]
        )
    }

    @Test("既不在方案内、也不是公共选修课的课程被排除")
    func nonPlanNonElectiveIsExcluded() {
        // 旧口径（学籍异动 + 课程性质）会误判的就是这类
        let grades = [
            grade(code: "A1", name: "专业导论"),
            grade(code: "Z1", name: "无机化学(1)", category: "专业基础课"),
            grade(code: "Z2", name: "无机化学实验(1)", category: "实验实习实训"),
            grade(code: "Z3", name: "人工智能基础", category: "公共基础课"),
            grade(code: "Z4", name: "类别缺失课"),
        ]
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: ["A1"], grades: grades)
                == [grades[0].filterKey]
        )
    }

    // MARK: - 规则二：绩点必须 > 0

    @Test("未通过 / 0 分 / 未出分的行没有绩点，不计入")
    func zeroOrMissingGpaIsExcluded() {
        let passed = grade(code: "A1", name: "通过")
        let failed = grade(code: "A2", name: "未通过", score: "0", gpa: 0.0)
        let pending = grade(code: "A3", name: "未出分", score: "", gpa: nil)
        let grades = [passed, failed, pending]
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: ["A1", "A2", "A3"], grades: grades)
                == [passed.filterKey]
        )
    }

    // MARK: - 规则三：同编号只取绩点最高的一行

    @Test("同编号跨学期重修取绩点最高；绩点并列取学期较新")
    func repeatedCourseTakesHighestGpa() {
        let older = grade(term: "202401", code: "A1", name: "高等数学(1)", credit: 4.0, gpa: 4.0)
        let newer = grade(term: "202501", code: "A1", name: "高等数学(1)", credit: 5.0, gpa: 4.9)
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: ["A1"], grades: [older, newer])
                == [newer.filterKey]
        )
        // 绩点并列时取学期代码较大（较新）的一条
        let tied = grade(term: "202502", code: "A1", name: "高等数学(1)", credit: 5.0, gpa: 4.0)
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: ["A1"], grades: [older, tied])
                == [tied.filterKey]
        )
    }

    @Test("课程编号为空时按课程名称分组")
    func blankCodeGroupsByName() {
        let older = grade(term: "202401", code: "", name: "同名课", gpa: 3.0, category: "公共选修课")
        let newer = grade(term: "202501", code: "", name: "同名课", gpa: 4.2, category: "公共选修课")
        let other = grade(term: "202501", code: "", name: "另一门课", gpa: 3.1, category: "公共选修课")
        #expect(
            JxfwParse.countedGradeKeys(planCourseCodes: [], grades: [older, newer, other])
                == [newer.filterKey, other.filterKey]
        )
    }

    @Test("调用方按原始成绩顺序过滤，不会打乱展示顺序")
    func countedKeysKeepOriginalOrder() {
        let first = grade(code: "A1", name: "一")
        let skipped = grade(code: "Z1", name: "不在方案")
        let second = grade(code: "A2", name: "二")
        let grades = [first, skipped, second]
        let keys = JxfwParse.countedGradeKeys(planCourseCodes: ["A1", "A2"], grades: grades)
        #expect(grades.filter { keys.contains($0.filterKey) }.map(\.filterKey) == [first.filterKey, second.filterKey])
    }

    // MARK: - 转专业前课程

    @Test("转专业前 = 方案外且非公共选修课；方案内（含未通过）与公共选修课都不算")
    func preTransferKeysAreOutsidePlanNonElective() {
        let inPlan = grade(code: "A1", name: "专业导论")
        let outOfPlan = grade(code: "Z1", name: "无机化学(1)", category: "专业基础课")
        let outOfPlanPublic = grade(code: "Z3", name: "人工智能基础", category: "公共基础课")
        let elective = grade(code: "X9", name: "大学美育(1)", category: "公共选修课")
        let failedInPlan = grade(code: "A2", name: "高等数学", score: "0", gpa: 0.0)
        let grades = [inPlan, outOfPlan, outOfPlanPublic, elective, failedInPlan]

        #expect(
            JxfwParse.preTransferGradeKeys(planCourseCodes: ["A1", "A2"], grades: grades)
                == [outOfPlan.filterKey, outOfPlanPublic.filterKey]
        )
        // 课程编号前后空白不影响命中
        #expect(
            JxfwParse.preTransferGradeKeys(planCourseCodes: [" A1 ", "A2"], grades: grades)
                == [outOfPlan.filterKey, outOfPlanPublic.filterKey]
        )
    }

    @Test("方案为空（抓不到）时返回空集，调用方不分组")
    func preTransferKeysEmptyWithoutPlan() {
        let grades = [grade(code: "Z1", name: "无机化学(1)")]
        #expect(JxfwParse.preTransferGradeKeys(planCourseCodes: [], grades: grades).isEmpty)
    }

    // MARK: - 培养方案拉取时机

    @Test("shouldFetchPlan 静默且一年一次")
    func shouldFetchPlanIsSilentAndYearly() {
        let today = LocalDate(year: 2026, month: 10, day: 1)
        // 当前方案代码拿不到 → 无法判定，保持缓存
        #expect(
            !JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "",
                lastFetchedAt: LocalDate(year: 2025, month: 6, day: 20),
                lastAttemptAt: LocalDate(year: 2025, month: 6, day: 20),
                today: today
            )
        )
        // 失败后 7 天冷却内不重试
        #expect(
            !JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "P1",
                lastFetchedAt: nil,
                lastAttemptAt: LocalDate(year: 2026, month: 9, day: 28),
                today: today
            )
        )
        // 方案代码变了（转专业 / 大类分专业）→ 立刻重拉
        #expect(
            JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "P2",
                lastFetchedAt: LocalDate(year: 2026, month: 9, day: 20),
                lastAttemptAt: LocalDate(year: 2026, month: 9, day: 20),
                today: today
            )
        )
        // 从未成功抓过 → 补抓
        #expect(
            JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "P1",
                lastFetchedAt: nil,
                lastAttemptAt: nil,
                today: today
            )
        )
        // 9 月 15 日前不拉
        #expect(
            !JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "P1",
                lastFetchedAt: LocalDate(year: 2025, month: 6, day: 20),
                lastAttemptAt: LocalDate(year: 2025, month: 6, day: 20),
                today: LocalDate(year: 2026, month: 9, day: 14)
            )
        )
        // 过 9 月 15 日且上次成功早于当年 9 月 1 日 → 一年一次
        #expect(
            JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "P1",
                lastFetchedAt: LocalDate(year: 2025, month: 6, day: 20),
                lastAttemptAt: LocalDate(year: 2025, month: 6, day: 20),
                today: today
            )
        )
        // 当年 9 月 1 日之后已抓过 → 不重复拉
        #expect(
            !JxfwParse.shouldFetchPlan(
                cachedPlanId: "P1",
                currentPlanId: "P1",
                lastFetchedAt: LocalDate(year: 2026, month: 9, day: 2),
                lastAttemptAt: LocalDate(year: 2026, month: 9, day: 2),
                today: today
            )
        )
    }

    // MARK: - 常量与模型

    @Test("常量与模型默认值")
    func constantsAndModel() {
        #expect(JxfwParse.electiveCategory == "公共选修课")
        #expect(JxfwParse.planRetryCooldownDays == 7)

        let empty = JxfwStudyPlan()
        #expect(empty.id.isEmpty)
        #expect(empty.courseCodes.isEmpty)

        let plan = JxfwStudyPlan(id: "P1", courseCodes: ["A1", "B2"])
        let decoded = try? MintJSON.decodeFromString(JxfwStudyPlan.self, from: MintJSON.encodeToString(plan))
        #expect(decoded == plan)
    }

    @Test("开源降级桩的 cachedStudyPlan 默认返回 nil")
    func unavailableClientCachedStudyPlanIsNil() {
        let client = UnavailableJxfwAdapterClient()
        #expect(client.cachedStudyPlan() == nil)
    }

    // MARK: - 真实账号回归

    @Test("官方成绩单回归：26 门 / 55.0 学分 / 加权均绩 4.1055")
    func officialTranscriptRegression() {
        // 真实账号实测数据：39 行成绩 + 当前专业培养方案 85 门（硬编码，不读文件）。
        let planCodes = [
            "TMP0923", "TMP4895", "TMP5019", "TMP0920", "TMP12223", "TMP12902", "TMP2787", "TMP5194",
            "TMP0597", "TMP2756", "TMP2761", "TMP5241", "TMP11524", "TMP0897", "TMP4226", "TMP4911",
            "TMP6087", "TMP7185", "TMP9625", "TMP11934", "TMP11754", "TMP1757", "TMP3540", "TMP0459",
            "TMP4738", "TMP8385", "TMP11522", "TMP11162", "TMP7010", "TMP0441", "TMP0801", "TMP0928",
            "TMP11544", "TMP3230", "TMP6804", "TMP7484", "TMP0919", "TMP12222", "TMP1859", "TMP5239",
            "TMP4892", "TMP4897", "TMP5022", "TMP5240", "TMP1643", "TMP12712", "TMP12912", "TMP2789",
            "TMP0596", "TMP0598", "TMP2758", "TMP4072", "TMP0147", "TMP2771", "TMP2754", "TMP4909",
            "TMP4912", "TMP7184", "TMP8741", "TMP11922", "TMP11959", "TMP4904", "TMP0458", "TMP0460",
            "TMP9807", "TMP2750", "TMP11244", "TMP0444", "TMP6989", "TMP0915", "TMP11240", "TMP1673",
            "TMP3234", "TMP5238", "TMP6146", "TMP6943", "TMP8438", "TMP0910", "TMP0929", "TMP11503",
            "TMP11545", "TMP1674", "TMP3411", "TMP5978", "TMP11420",
        ]
        #expect(planCodes.count == 85)

        let grades = [
            JxfwGrade(
                term: "202401", code: "TMP6943", name: "专业导论", credit: 1.0, score: "89", gpa: 3.9, category: "专业基础课"),
            JxfwGrade(
                term: "202401", code: "TMP3234", name: "军训", credit: 2.0, score: "良好", gpa: 3.5, category: "实验实习实训"),
            JxfwGrade(
                term: "202401", code: "TMP5642", name: "无机化学(1)", credit: 2.0, score: "91", gpa: 4.1, category: "专业基础课"),
            JxfwGrade(
                term: "202401", code: "TMP5645", name: "无机化学实验(1)", credit: 0.5, score: "91", gpa: 4.1,
                category: "实验实习实训"),
            JxfwGrade(
                term: "202401", code: "TMP11578", name: "人工智能基础：科学与工程", credit: 2.0, score: "97", gpa: 4.7,
                category: "公共基础课"),
            JxfwGrade(
                term: "202401", code: "TMP5238", name: "体育(1)", credit: 1.0, score: "94", gpa: 4.4, category: "公共基础课"),
            JxfwGrade(
                term: "202401", code: "TMP1673", name: "高等数学(1)", credit: 4.0, score: "90", gpa: 4.0, category: "公共基础课"),
            JxfwGrade(
                term: "202401", code: "TMP11503", name: "思想道德与法治", credit: 3.0, score: "80", gpa: 3.0, category: "公共基础课"
            ),
            JxfwGrade(
                term: "202401", code: "TMP3230", name: "军事理论", credit: 2.0, score: "80", gpa: 3.0, category: "公共基础课"),
            JxfwGrade(
                term: "202401", code: "TMP0928", name: "大学英语(1)", credit: 3.0, score: "97", gpa: 4.7, category: "公共基础课"),
            JxfwGrade(
                term: "202401", code: "TMP11544", name: "国家安全教育", credit: 1.0, score: "80", gpa: 3.0, category: "公共基础课"),
            JxfwGrade(
                term: "202401", code: "TMP0915", name: "大学生职业规划与创业教育", credit: 1.0, score: "87", gpa: 3.7,
                category: "公共基础课"),
            JxfwGrade(
                term: "202402", code: "TMP0919", name: "大学物理(1)", credit: 2.5, score: "90", gpa: 4.0, category: "公共基础课"),
            JxfwGrade(
                term: "202402", code: "TMP1674", name: "高等数学(2)", credit: 4.0, score: "93", gpa: 4.3, category: "公共基础课"),
            JxfwGrade(
                term: "202402", code: "TMP5239", name: "体育(2)", credit: 1.0, score: "82", gpa: 3.2, category: "公共基础课"),
            JxfwGrade(
                term: "202402", code: "TMP5646", name: "无机化学实验(2)", credit: 0.5, score: "90", gpa: 4.0,
                category: "实验实习实训"),
            JxfwGrade(
                term: "202402", code: "TMP0929", name: "大学英语(2)", credit: 3.0, score: "85", gpa: 3.5, category: "公共基础课"),
            JxfwGrade(
                term: "202402", code: "TMP6546", name: "有机化学实验(1)", credit: 0.5, score: "91", gpa: 4.1,
                category: "实验实习实训"),
            JxfwGrade(
                term: "202402", code: "TMP6804", name: "中国近现代史纲要", credit: 3.0, score: "95", gpa: 4.5, category: "公共基础课"
            ),
            JxfwGrade(
                term: "202402", code: "TMP11545", name: "\"四史\"大视野", credit: 1.0, score: "96", gpa: 4.6,
                category: "公共选修课"),
            JxfwGrade(
                term: "202402", code: "TMP6543", name: "有机化学(1)", credit: 2.5, score: "88", gpa: 3.8, category: "专业基础课"),
            JxfwGrade(
                term: "202402", code: "TMP0073", name: "C语言程序设计", credit: 1.5, score: "60", gpa: 1.0, category: "公共选修课"),
            JxfwGrade(
                term: "202402", code: "TMP5643", name: "无机化学(2)", credit: 2.0, score: "85", gpa: 3.5, category: "专业基础课"),
            JxfwGrade(
                term: "202402", code: "TMP9945", name: "爱情心理学", credit: 1.5, score: "94", gpa: 4.4, category: "公共选修课"),
            JxfwGrade(
                term: "202402", code: "TMP11935", name: "数学建模创新与创业实践", credit: 1.5, score: "0", gpa: 0.0,
                category: "公共选修课"),
            JxfwGrade(
                term: "202402", code: "TMP12222", name: "大学美育(1)", credit: 1.5, score: "97", gpa: 4.7, category: "公共选修课"
            ),
            JxfwGrade(
                term: "202501", code: "TMP11936", name: "数学建模双创提升实践", credit: 1.5, score: "0", gpa: 0.0,
                category: "公共选修课"),
            JxfwGrade(
                term: "202501", code: "TMP11935", name: "数学建模创新与创业实践", credit: 1.5, score: "0", gpa: 0.0,
                category: "公共选修课"),
            JxfwGrade(
                term: "202501", code: "TMP7484", name: "程序设计课程设计", credit: 1.0, score: "优秀", gpa: 4.5,
                category: "设计(论文)"),
            JxfwGrade(
                term: "202501", code: "TMP0801", name: "程序设计", credit: 3.0, score: "96", gpa: 4.6, category: "专业基础课"),
            JxfwGrade(
                term: "202501", code: "TMP8438", name: "程序设计实验", credit: 1.0, score: "优秀", gpa: 4.5, category: "实验实习实训"),
            JxfwGrade(
                term: "202501", code: "TMP1673", name: "高等数学(1)", credit: 5.0, score: "99", gpa: 4.9, category: "公共基础课"),
            JxfwGrade(
                term: "202501", code: "TMP6943", name: "专业导论", credit: 1.0, score: "88", gpa: 3.8, category: "专业基础课"),
            JxfwGrade(
                term: "202502", code: "TMP1859", name: "工程训练", credit: 1.5, score: "84", gpa: 3.4, category: "实验实习实训"),
            JxfwGrade(
                term: "202502", code: "TMP11420", name: "Python数值分析", credit: 2.0, score: "97", gpa: 4.7,
                category: "专业基础课"),
            JxfwGrade(
                term: "202502", code: "TMP3411", name: "离散数学", credit: 3.0, score: "93", gpa: 4.3, category: "专业基础课"),
            JxfwGrade(
                term: "202502", code: "TMP1674", name: "高等数学(2)", credit: 5.5, score: "94", gpa: 4.4, category: "公共基础课"),
            JxfwGrade(
                term: "202502", code: "TMP5978", name: "线性代数", credit: 2.5, score: "96", gpa: 4.6, category: "公共基础课"),
            JxfwGrade(
                term: "202601", code: "TMP11316", name: "晶体世界与生活", credit: 1.5, score: "99", gpa: 4.9, category: "公共选修课"
            ),
        ]
        #expect(grades.count == 39)

        let keys = JxfwParse.countedGradeKeys(planCourseCodes: planCodes, grades: grades)
        let counted = grades.filter { keys.contains($0.filterKey) }

        // 与门户官方成绩单逐行一致：26 门 / 55.0 学分 / 加权均绩 4.1055
        #expect(counted.count == 26)
        let credits = counted.reduce(0.0) { $0 + ($1.credit ?? 0.0) }
        #expect(credits == 55.0)
        let points = counted.reduce(0.0) { $0 + ($1.credit ?? 0.0) * ($1.gpa ?? 0.0) }
        #expect(round4(points / credits) == 4.1055)

        // 旧口径误判的 3 门（转专业前的专业基础课）必须被排除
        #expect(!counted.contains { $0.name == "无机化学(1)" })
        #expect(!counted.contains { $0.name == "有机化学(1)" })
        #expect(!counted.contains { $0.name == "无机化学(2)" })
        // 同一编号跨学期重修只留绩点最高的一条
        #expect(counted.filter { $0.code == "TMP1673" }.count == 1)
        #expect(counted.filter { $0.code == "TMP1674" }.count == 1)
        #expect(counted.filter { $0.code == "TMP6943" }.count == 1)
        // 方案外但属公共选修课、且绩点 > 0 的行仍计入
        #expect(counted.contains { $0.code == "TMP11316" })
        #expect(counted.contains { $0.code == "TMP9945" })
        // 0 分的公共选修课不计入
        #expect(!counted.contains { $0.code == "TMP11935" })
        #expect(!counted.contains { $0.code == "TMP11936" })
    }
}
