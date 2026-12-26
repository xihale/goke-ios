import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("CourseCsvImporter & EasHtmlTimetableImporter")
struct CourseCsvAndEasHtmlImporterTests {
    private static func makeSemester() -> Semester {
        Semester(
            id: "sem-1",
            name: "2026-2027 第一学期",
            week1Monday: LocalDate(year: 2026, month: 8, day: 31),
            totalWeeks: 20,
            updatedAt: 1
        )
    }

    @Test("CSV template has UTF-8 BOM, 7 columns, and round-trips without manual fixes")
    func csvTemplateRoundTrip() throws {
        let csv = CourseCsvImporter.templateCsv
        #expect(csv.hasPrefix("\u{FEFF}"))
        #expect(csv.contains("课程名称,星期,开始节数,结束节数,老师,地点,周数"))
        #expect(CourseCsvImporter.looksLikeCourseCsv(csv))
        #expect(!ShiftScheduleImporter.looksLikeShiftCsv(csv))

        let res = CourseCsvImporter.import(text: csv, semester: Self.makeSemester(), now: 100)
        #expect(res.isSuccess)
        let imported = try #require(res.value)
        #expect(imported.courses.count == 1)
        let course = try #require(imported.courses.first)
        #expect(course.name == "高等数学")
        #expect(course.dayOfWeek == 1)
        #expect(course.startPeriod == 1)
        #expect(course.endPeriod == 2)
        #expect(course.teacher == "张老师")
        #expect(course.room == "教1-201")
        #expect(course.weeks == Set(1...16))
        #expect(imported.maxWeek == 16)
        #expect(res.warnings.isEmpty)
    }

    @Test("CSV importer supports quoted fields, tabs, ranges, single weeks, and odd-even suffixes")
    func csvQuotedTabAndWeeks() throws {
        let tsv = [
            "课程名称\t星期\t开始节数\t结束节数\t老师\t地点\t周数",
            "\"数据结构, 实验\"\t周一\t3\t4\t李老师\t\"实验楼 B-302\"\t\"1-8,10,12-16双\"",
            "大学物理\t星期三\t5\t6\t王老师\t教2-105\t1-15单",
            "体育\t5\t7\t8\t赵教练\t操场\t第4周",
        ].joined(separator: "\n")

        #expect(CourseCsvImporter.looksLikeCourseCsv(tsv))
        #expect(!ShiftScheduleImporter.looksLikeShiftCsv(tsv))

        let res = CourseCsvImporter.import(text: tsv, semester: Self.makeSemester(), now: 200)
        #expect(res.isSuccess)
        let courses = try #require(res.value).courses
        #expect(courses.count == 3)
        #expect(courses[0].name == "数据结构, 实验")
        #expect(courses[0].weeks == Set([1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16]))
        #expect(courses[1].dayOfWeek == 3)
        #expect(courses[1].weeks == Set([1, 3, 5, 7, 9, 11, 13, 15]))
        #expect(courses[2].dayOfWeek == 5)
        #expect(courses[2].weeks == Set([4]))
    }

    @Test("CSV importer reports warnings for malformed rows and never confuses shift CSVs")
    func csvMalformedRowsAndShiftSeparation() throws {
        let csv = """
            课程名称,星期,开始节数,结束节数,老师,地点,周数
            线性代数,2,1,2,陈老师,教3-101,1-16
            ,1,1,2,无名,教1-101,1-8
            概率论,星期八,3,4,周老师,教2-202,1-16
            英语,4,5,3,刘老师,教1-303,1-16
            毛概,5,7,8,孙老师,教4-404,无效周数
            """
        let res = CourseCsvImporter.import(text: csv, semester: Self.makeSemester(), now: 300)
        #expect(res.isSuccess)
        let imported = try #require(res.value)
        #expect(imported.courses.count == 1)
        #expect(imported.skipped.count == 4)
        #expect(res.warnings.count == 4)

        let shiftCsv = """
            节次,9/2 周一,9/3 周二,9/4 周三
            1-2节,张三,李四,张三
            3-4节,李四,张三,王五
            """
        #expect(!CourseCsvImporter.looksLikeCourseCsv(shiftCsv))
        #expect(ShiftScheduleImporter.looksLikeShiftCsv(shiftCsv))
    }

    @Test("HTML importer parses Zhengfang GBK bytes without garbled Chinese")
    func htmlZhengfangGbk() throws {
        // GBK bytes for:
        // 高等数学 = B8 DF B5 C8 CA FD D1 A7
        // 星期一 = D0 C7 C6 DA D2 BB, 星期二 = D0 C7 C6 DA B6 FE, 星期三 = D0 C7 C6 DA C8 FD
        // 星期四 = D0 C7 C6 DA CB C4, 星期五 = D0 C7 C6 DA CE E5
        // 第1节 = B5 DA 31 BD DA, 周一第1,2节{第1-16周} = D6 DC D2 BB B5 DA 31 2C 32 BD DA 7B B5 DA 31 2D 31 36 D6 DC 7D
        // 张伟 = D5 C5 CE B0, 教1-201 = BD CC 31 2D 32 30 31
        var data = Data()
        data.append(contentsOf: "<html><head><meta charset=\"gbk\"></head><body><table><tr><td>".utf8)
        data.append(contentsOf: [0xBD, 0xDA, 0xB4, 0xCE])  // 节次
        data.append(contentsOf: "</td><td>".utf8)
        data.append(contentsOf: [0xD0, 0xC7, 0xC6, 0xDA, 0xD2, 0xBB])  // 星期一
        data.append(contentsOf: "</td><td>".utf8)
        data.append(contentsOf: [0xD0, 0xC7, 0xC6, 0xDA, 0xB6, 0xFE])  // 星期二
        data.append(contentsOf: "</td><td>".utf8)
        data.append(contentsOf: [0xD0, 0xC7, 0xC6, 0xDA, 0xC8, 0xFD])  // 星期三
        data.append(contentsOf: "</td><td>".utf8)
        data.append(contentsOf: [0xD0, 0xC7, 0xC6, 0xDA, 0xCB, 0xC4])  // 星期四
        data.append(contentsOf: "</td><td>".utf8)
        data.append(contentsOf: [0xD0, 0xC7, 0xC6, 0xDA, 0xCE, 0xE5])  // 星期五
        data.append(contentsOf: "</td></tr><tr><td>".utf8)
        data.append(contentsOf: [0xB5, 0xDA, 0x31, 0xBD, 0xDA])  // 第1节
        data.append(contentsOf: "</td><td rowspan=\"2\">".utf8)
        data.append(contentsOf: [0xB8, 0xDF, 0xB5, 0xC8, 0xCA, 0xFD, 0xD1, 0xA7])  // 高等数学
        data.append(contentsOf: "<br>".utf8)
        // 周一第1,2节{第1-16周}
        let zfTimeBytes: [UInt8] = [
            0xD6, 0xDC, 0xD2, 0xBB, 0xB5, 0xDA, 0x31, 0x2C, 0x32, 0xBD, 0xDA,
            0x7B, 0xB5, 0xDA, 0x31, 0x2D, 0x31, 0x36, 0xD6, 0xDC, 0x7D,
        ]
        data.append(contentsOf: zfTimeBytes)
        data.append(contentsOf: "<br>".utf8)
        data.append(contentsOf: [0xD5, 0xC5, 0xCE, 0xB0])  // 张伟
        data.append(contentsOf: "<br>".utf8)
        data.append(contentsOf: [0xBD, 0xCC, 0x31, 0x2D, 0x32, 0x30, 0x31])  // 教1-201
        data.append(contentsOf: "</td><td></td><td></td><td></td><td></td></tr></table></body></html>".utf8)

        #expect(EasHtmlTimetableImporter.looksLikeHtmlData(filename: "zhengfang.html", data: data))
        let res = EasHtmlTimetableImporter.import(data: data, semester: Self.makeSemester(), now: 400)
        #expect(res.isSuccess)
        let course = try #require(res.value?.courses.first)
        #expect(course.name == "高等数学")
        #expect(course.dayOfWeek == 1)
        #expect(course.startPeriod == 1)
        #expect(course.endPeriod == 2)
        #expect(course.teacher == "张伟")
        #expect(course.room == "教1-201")
        #expect(course.weeks == Set(1...16))
    }

    @Test("HTML importer parses Qiangzhi, URP, and GDUT JXFW fixtures")
    func htmlQiangzhiUrpAndJxfw() throws {
        let qiangzhi = """
            <!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
            <table id="kbtable">
              <tr><th></th><th>星期一</th><th>星期二</th><th>星期三</th><th>星期四</th><th>星期五</th></tr>
              <tr>
                <th>第一大节</th>
                <td>
                  <div class="kbcontent1">操作系统<br>1-16(周)</div>
                  <div class="kbcontent">操作系统<br><font title="老师">王芳</font><br>
                    <font title="周次(节次)">1-16(周)[01-02节]</font><br>
                    <font title="教室">教2-105</font></div>
                </td>
                <td></td><td></td><td></td><td></td>
              </tr>
            </table>
            </body></html>
            """
        let qzRes = EasHtmlTimetableImporter.import(data: Data(qiangzhi.utf8), semester: Self.makeSemester(), now: 500)
        #expect(qzRes.isSuccess)
        let os = try #require(qzRes.value?.courses.first)
        #expect(qzRes.value?.courses.count == 1)
        #expect(os.name == "操作系统")
        #expect(os.teacher == "王芳")
        #expect(os.room == "教2-105")
        #expect(os.weeks == Set(1...16))

        let urp = """
            <html><head><meta charset="utf-8"></head><body>
            <table>
              <tr><th>课程名</th><th>教师</th><th>周次</th><th>星期</th><th>节次</th><th>节数</th><th>教学楼</th><th>教室</th></tr>
              <tr><td>编译原理</td><td>刘强</td><td>1-12周</td><td>4</td><td>3</td><td>2</td><td>工学一号馆</td><td>405</td></tr>
            </table>
            </body></html>
            """
        let urpRes = EasHtmlTimetableImporter.import(data: Data(urp.utf8), semester: Self.makeSemester(), now: 501)
        #expect(urpRes.isSuccess)
        let compiler = try #require(urpRes.value?.courses.first)
        #expect(compiler.name == "编译原理")
        #expect(compiler.dayOfWeek == 4)
        #expect(compiler.startPeriod == 3)
        #expect(compiler.endPeriod == 4)
        #expect(compiler.room == "工学一号馆 405")

        let jxfw = """
            <!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
            <script>
              var kbxx = [{
                "kcmc":"机器学习","xq":"4","jcdm2":"03,04",
                "zcs":"1,2,3,4,5,6,7,8","teaxms":"林老师","jxcdmc":"实验二号楼502"
              }];
            </script>
            </body></html>
            """
        let jxfwRes = EasHtmlTimetableImporter.import(data: Data(jxfw.utf8), semester: Self.makeSemester(), now: 502)
        #expect(jxfwRes.isSuccess)
        let ml = try #require(jxfwRes.value?.courses.first)
        #expect(ml.name == "机器学习")
        #expect(ml.dayOfWeek == 4)
        #expect(ml.startPeriod == 3)
        #expect(ml.endPeriod == 4)
        #expect(ml.teacher == "林老师")
        #expect(ml.room == "实验二号楼502")
        #expect(ml.weeks == Set(1...8))
    }
}
