import Foundation
import GokeCore
import GokeCoreModel
import Testing

@Suite("ShowParser & Important Schedule Models")
struct ShowParserTests {
    private let now = LocalDateTime(
        date: LocalDate(year: 2026, month: 12, day: 17),
        time: LocalTime(hour: 19, minute: 42)
    )

    @Test("parsesShowStartSampleSms")
    func parsesShowStartSampleSms() {
        let sms = "【秀动】演出将于12-25 20:30开演，进入票夹查看门票：https://t.showstart.com/L/1HgzVO"
        let info = ShowParser.parse(sms, now: now)
        #expect(info != nil)
        #expect(info?.title == "秀动演出")
        #expect(
            info?.start
                == LocalDateTime(
                    date: LocalDate(year: 2026, month: 12, day: 25),
                    time: LocalTime(hour: 20, minute: 30)
                )
        )
        #expect(info?.platform == "秀动")
        #expect(info?.venue == "")
        #expect(info?.ticketUrl == "https://t.showstart.com/L/1HgzVO")
    }

    @Test("rollsOverYearWhenMonthDayAlreadyPassed")
    func rollsOverYearWhenMonthDayAlreadyPassed() {
        let sms = "【秀动】演出将于01-05 20:00开演，进入票夹查看门票：https://t.showstart.com/L/abc"
        let info = ShowParser.parse(sms, now: now)
        #expect(info != nil)
        #expect(
            info?.start
                == LocalDateTime(
                    date: LocalDate(year: 2027, month: 1, day: 5),
                    time: LocalTime(hour: 20, minute: 0)
                )
        )
    }

    @Test("parsesDamaiWithTitleAndVenue")
    func parsesDamaiWithTitleAndVenue() {
        let sms = "【大麦】您购买的《2026巡回演唱会广州站》将于2026年12月28日(周一) 19:30在广州奥体中心体育场开演，请携带身份证入场。"
        let info = ShowParser.parse(sms, now: now)
        #expect(info != nil)
        #expect(info?.title == "2026巡回演唱会广州站")
        #expect(
            info?.start
                == LocalDateTime(
                    date: LocalDate(year: 2026, month: 12, day: 28),
                    time: LocalTime(hour: 19, minute: 30)
                )
        )
        #expect(info?.platform == "大麦")
        #expect(info?.venue == "广州奥体中心体育场")
    }

    @Test("parsesMaoyanCornerBracketsAndChineseDate")
    func parsesMaoyanCornerBracketsAndChineseDate() {
        let sms = "【猫眼演出】您预订的「声音玩具2026巡演」将于12月25日20:00在MAOLivehouse广州开演，入场时间19:00"
        let info = ShowParser.parse(sms, now: now)
        #expect(info != nil)
        #expect(info?.title == "声音玩具2026巡演")
        #expect(
            info?.start
                == LocalDateTime(
                    date: LocalDate(year: 2026, month: 12, day: 25),
                    time: LocalTime(hour: 20, minute: 0)
                )
        )
        #expect(info?.venue == "MAOLivehouse广州")
    }

    @Test("parsesPiaoxingqiuMotianlunAndFenwandao")
    func parsesAdditionalPlatformsAndVenueLabel() {
        let sms1 = "【票星球】您购买的《草莓音乐节》门票，演出时间2026/12/26 15:00，演出场馆：广州长隆音乐节广场，请提前检票入场。"
        let info1 = ShowParser.parse(sms1, now: now)
        #expect(info1?.title == "草莓音乐节")
        #expect(info1?.platform == "票星球")
        #expect(info1?.venue == "广州长隆音乐节广场")
        #expect(
            info1?.start
                == LocalDateTime(
                    date: LocalDate(year: 2026, month: 12, day: 26),
                    time: LocalTime(hour: 15, minute: 0)
                )
        )

        let sms2 = "【摩天轮票务】【落日飞车广州专场】将于12.29 20:00在声音共和Livehouse开演"
        let info2 = ShowParser.parse(sms2, now: now)
        #expect(info2?.title == "落日飞车广州专场")
        #expect(info2?.platform == "摩天轮票务")
        #expect(info2?.venue == "声音共和Livehouse")

        let sms3 = "【纷玩岛】您购买的《夏日入侵企画》将于12月30日 19:30准时上演，地点：广州体育馆1号馆。"
        let info3 = ShowParser.parse(sms3, now: now)
        #expect(info3?.title == "夏日入侵企画")
        #expect(info3?.platform == "纷玩岛")
        #expect(info3?.venue == "广州体育馆1号馆")
    }

    @Test("rejectsVerificationCodePresaleAndRefundSms")
    func rejectsVerificationCodePresaleAndRefundSms() {
        #expect(ShowParser.parse("【秀动】您的验证码为123456，请于12-25 20:30前使用。", now: now) == nil)
        #expect(ShowParser.parse("【大麦】《某演唱会》将于12-25 12:00开抢，记得定好闹钟！", now: now) == nil)
        #expect(ShowParser.parse("【票星球】您关注的演出将于12-25 14:00预售开票。", now: now) == nil)
        #expect(ShowParser.parse("【秀动】您购买的12-25 20:30演出已退票成功，退款将原路返回。", now: now) == nil)
        #expect(ShowParser.parse("【顺丰速运】您的快递已到驿站，请于12-25 20:30前凭取件码1234取件。", now: now) == nil)
    }

    @Test("redactsPhoneAndLongNumbersAndBuildsImportantShowTask")
    func redactsAndBuildsImportantShowTask() throws {
        let sms = "【秀动】演出将于12-25 20:30开演，联系13800138000，订单123456789012，进入票夹查看门票：https://t.showstart.com/L/1HgzVO"
        let info = try #require(ShowParser.parse(sms, now: now))
        let task = ShowParser.buildTask(from: info, id: "show-1", nowMillis: 1_700_000_000_000)

        #expect(task.id == "show-1")
        #expect(task.title == "秀动演出")
        #expect(task.isShow)
        #expect(task.important)
        #expect(task.isImportant)
        #expect(task.remindPersistent)
        #expect(task.effectiveRemindMinutes == [90, 180, 1440])
        #expect(task.blockStart == info.start)
        #expect(task.blockMinutes == 120)
        #expect(task.due == info.start.addingMinutes(120))
        #expect(task.dueHasTime)
        #expect(task.tags == ["演出"])
        #expect(task.source == .IMPORT)
        #expect(task.extra["kind"] == "SHOW")
        #expect(task.extra["important"] == "true")
        #expect(task.extra["showKey"] == info.dedupKey)
        #expect(task.extra["platform"] == "秀动")
        #expect(task.extra["ticketUrl"] == "https://t.showstart.com/L/1HgzVO")
        #expect(task.note.contains("[手机号]"))
        #expect(task.note.contains("[长数字]"))
        #expect(!task.note.contains("13800138000"))
    }

    @Test("Task and Event important flag is backward-compatible with legacy JSON")
    func importantFlagBackwardCompatibleCodable() throws {
        let legacyTaskJSON = """
            {"_t":"task","id":"t1","title":"Legacy Task","extra":{}}
            """
        let decodedTask = try MintJSON.decodeFromString(GokeTask.self, from: legacyTaskJSON)
        #expect(decodedTask.important == false)
        #expect(decodedTask.isImportant == false)
        #expect(decodedTask.isShow == false)

        let androidShowTaskJSON = """
            {"_t":"task","id":"t2","title":"Android Show","extra":{"kind":"SHOW","important":"true"}}
            """
        let decodedAndroidShow = try MintJSON.decodeFromString(GokeTask.self, from: androidShowTaskJSON)
        #expect(decodedAndroidShow.important == false)
        #expect(decodedAndroidShow.isShow == true)
        #expect(decodedAndroidShow.isImportant == true)

        let legacyEventJSON = """
            {"_t":"event","id":"e1","title":"Legacy Event","start":"2026-12-25T20:00","end":"2026-12-25T22:00"}
            """
        let decodedEvent = try MintJSON.decodeFromString(Event.self, from: legacyEventJSON)
        #expect(decodedEvent.important == false)
        #expect(decodedEvent.isImportant == false)

        let importantEvent = Event(
            id: "e2",
            title: "Important Show",
            start: LocalDateTime(date: LocalDate(year: 2026, month: 12, day: 25), time: LocalTime(hour: 20, minute: 0)),
            end: LocalDateTime(date: LocalDate(year: 2026, month: 12, day: 25), time: LocalTime(hour: 22, minute: 0)),
            important: true
        )
        let encoded = try MintJSON.encodeToString(importantEvent)
        let roundTripped = try MintJSON.decodeFromString(Event.self, from: encoded)
        #expect(roundTripped.important == true)
        #expect(roundTripped.isImportant == true)
    }
}
