import WidgetKit
import SwiftUI
import AppIntents
import EventKit

// ============================================================
// 生日数据源
//
// 一、源码内置表（真实数据，从 App 的 mydb 导出）
// 二、App Group 里的 zwnl_birthdays.txt（你可自己加，不用重编译）
// 三、系统「生日」日历（通讯录生成）
//
// 格式说明：每条含 名字 / 阳历-农历 / 月 / 日
// 农历的会在显示时按当前年份换算成公历
// ============================================================

struct BirthItem {
    let name: String
    let isLunar: Bool
    let month: Int
    let day: Int
}

/// 一、源码内置表 —— 从 App 数据库 mydb/ecalendarBaseTable 导出的真实数据
/// 筛选条件：lineType=2 且 cycle=1（每年重复的生日/纪念日）
enum ManualBirthdays {
    static let items: [BirthItem] = [
        BirthItem(name: "结婚纪念日", isLunar: false, month: 1,  day: 16),
        BirthItem(name: "张德连",     isLunar: true,  month: 1,  day: 22),
        BirthItem(name: "李思沁",     isLunar: true,  month: 7,  day: 9),
        BirthItem(name: "李通",       isLunar: true,  month: 7,  day: 9),
        BirthItem(name: "爸爸",       isLunar: true,  month: 7,  day: 13),
        BirthItem(name: "李铭洋",     isLunar: true,  month: 7,  day: 24),
        BirthItem(name: "妈妈",       isLunar: true,  month: 10, day: 27),
        BirthItem(name: "奶奶",       isLunar: true,  month: 11, day: 17),
    ]
}

/// 二、App Group 里的 txt（两个文件，都会读并合并）
///   zwnl_birthdays.txt    ← ETBirthExport 注入模块自动从 App 数据库导出，别手改
///   manual_birthdays.txt  ← 你自己加的，加人只改这个
/// 每行一条，# 开头注释。支持：
///   01-16 结婚纪念日          ← 默认阳历
///   阳历 01-16 结婚纪念日
///   农历 10-27 妈妈           ← 农历（会自动按年份换算）
enum FileBirthdays {
    /// 中文名优先，英文名兼容旧版本
    static let autoNames = ["自动生日.txt", "zwnl_birthdays.txt"]
    static let manualNames = ["手动生日.txt", "manual_birthdays.txt"]
    static let groupIDs = ["group.tang0508qq", "group.tang0508qqzz", "group.tang0508qq0"]
    private static let seps = CharacterSet(charactersIn: " ,\t，、|")

    static func loadItems() -> [BirthItem] {
        for g in groupIDs {
            guard let base = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: g) else { continue }
            var items: [BirthItem] = []
            var found = false
            var seen = Set<String>()

            for fn in autoNames + manualNames {
                let url = base.appendingPathComponent(fn)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                found = true
                for it in parse(text) {
                    let key = "\(it.name)|\(it.isLunar)|\(it.month)|\(it.day)"
                    if seen.contains(key) { continue }
                    seen.insert(key)
                    items.append(it)
                }
            }
            if found { return items }
        }
        return []
    }

    static func parse(_ text: String) -> [BirthItem] {
        var out: [BirthItem] = []
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            var lunar = false
            if line.hasPrefix("农历") {
                lunar = true
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("阳历") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }

            let parts = line.components(separatedBy: seps).filter { !$0.isEmpty }
            guard parts.count >= 2 else { continue }

            let seg = parts[0].split(separator: "-")
            guard seg.count >= 2 else { continue }
            guard let m = Int(seg[seg.count - 2]), let d = Int(seg[seg.count - 1]) else { continue }
            if m < 1 || m > 12 || d < 1 || d > 31 { continue }

            let name = parts[1...].joined(separator: " ")
            if !name.isEmpty {
                out.append(BirthItem(name: name, isLunar: lunar, month: m, day: d))
            }
        }
        return out
    }
}

/// 把上面的条目按某一年换算成 ["yyyy-MM-dd": "名字"]
enum BirthdayResolver {
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func resolve(year: Int, extra: [BirthItem]) -> [String: String] {
        var items = FileBirthdays.loadItems()
        if items.isEmpty { items = ManualBirthdays.items }
        items.append(contentsOf: extra)

        var out: [String: String] = [:]

        var gcal = Calendar(identifier: .gregorian)
        gcal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

        // 1) 阳历：直接定位
        var hasLunar = false
        for it in items where !it.isLunar {
            var c = DateComponents()
            c.year = year
            c.month = it.month
            c.day = it.day
            if let d = gcal.date(from: c) {
                out[fmt.string(from: d)] = it.name
            }
        }
        for it in items where it.isLunar { hasLunar = true }

        // 2) 农历：遍历整年，找农历月日匹配的那一天
        if hasLunar {
            let lunarItems = items.filter { $0.isLunar }
            var chinese = Calendar(identifier: .chinese)
            chinese.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

            var c = DateComponents()
            c.year = year
            c.month = 1
            c.day = 1
            guard var day = gcal.date(from: c) else { return out }
            let end = gcal.date(byAdding: .year, value: 1, to: day) ?? day
            let limit = 400
            var guardCount = 0
            while day < end && guardCount < limit {
                let cm = chinese.component(.month, from: day)
                let cd = chinese.component(.day, from: day)
                for it in lunarItems where it.month == cm && it.day == cd {
                    out[fmt.string(from: day)] = it.name
                }
                guard let next = gcal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
                guardCount += 1
            }
        }
        return out
    }
}

/// 三、系统「生日」日历（通讯录生成）—— 优先级最低
enum SystemBirthdays {
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func fetch(year: Int, month: Int) -> [String: String] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = 1
        guard let start = cal.date(from: c),
              let end = cal.date(byAdding: .month, value: 1, to: start) else { return [:] }

        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .denied || status == .restricted || status == .notDetermined { return [:] }

        let store = EKEventStore()
        let cals = store.calendars(for: .event).filter { $0.type == .birthday }
        guard !cals.isEmpty else { return [:] }

        let pred = store.predicateForEvents(withStart: start, end: end, calendars: cals)
        var out: [String: String] = [:]
        for e in store.events(matching: pred) {
            let n = e.title ?? ""
            if n.isEmpty { continue }
            let k = fmt.string(from: e.startDate)
            if out[k] == nil { out[k] = n }
        }
        return out
    }
}

// ============================================================
// 节假日（休 / 班）
//
// 三层数据源，后者覆盖前者：
//   1) 内置官方表（已录入 2026、2027，来自国办发明电〔2025〕7号 / 〔2026〕10号）
//   2) iOS 自带的「中国大陆节假日」日历（有权限读到就用，能自动跟上每年调整）
//   3) App Group 里的 zwnl_holidays.txt（你手动补未来年份用）
//
// txt 格式，每行一条，# 注释：
//   2026-10-01 休
//   2026-10-10 班
// ============================================================

enum HolidaySource {
    /// 中文名优先，英文名兼容旧版本
    static let fileNames = ["手动节假日.txt", "zwnl_holidays.txt"]
    static let groupIDs = ["group.tang0508qq", "group.tang0508qqzz", "group.tang0508qq0"]

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// 各年官方放假安排（国务院办公厅通知）
    /// 新年度的通知发布后，只在 officialYears 里加一段，其它代码都不用动。
    /// 每项： (月份, 日区间, "休" 或 "班")
    private static let officialYears: [Int: [(Int, ClosedRange<Int>, String)]] = [
        // 国办发明电〔2025〕7号 —— 2026 年
        2026: [
            (1, 1...3, "休"), (1, 4...4, "班"),                                  // 元旦
            (2, 15...23, "休"), (2, 14...14, "班"), (2, 28...28, "班"),           // 春节
            (4, 4...6, "休"),                                                     // 清明
            (5, 1...5, "休"), (5, 9...9, "班"),                                   // 劳动节
            (6, 19...21, "休"),                                                   // 端午
            (9, 25...27, "休"), (9, 20...20, "班"),                               // 中秋 + 国庆前调休
            (10, 1...7, "休"), (10, 10...10, "班"),                               // 国庆
        ],
        // 国办发明电〔2026〕10号 —— 2027 年
        2027: [
            (1, 1...3, "休"),                                                     // 元旦（连周末，不调休）
            (1, 31...31, "班"),                                                   // 春节前调休
            (2, 5...13, "休"), (2, 14...14, "班"),                                // 春节（9 天）
            (4, 3...5, "休"),                                                     // 清明（不调休）
            (5, 1...5, "休"), (5, 8...8, "班"),                                   // 劳动节
            (6, 9...9, "休"),                                                     // 端午（1 天）
            (9, 15...15, "休"),                                                   // 中秋（1 天）
            (9, 26...26, "班"),                                                   // 国庆前调休
            (10, 1...7, "休"), (10, 9...9, "班"),                                 // 国庆
        ],
    ]

    /// 内置官方表
    private static func official(year: Int) -> [String: String] {
        var d: [String: String] = [:]
        guard let rows = officialYears[year] else { return d }
        for (month, days, tag) in rows {
            for day in days where day >= 1 && day <= 31 {
                d[String(format: "%04d-%02d-%02d", year, month, day)] = tag
            }
        }
        return d
    }

    /// iOS 自带节假日日历
    private static func fromSystemCalendar(year: Int) -> [String: String] {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .denied || status == .restricted || status == .notDetermined { return [:] }

        let store = EKEventStore()
        let cals = store.calendars(for: .event).filter { c in
            let t = c.title
            return t.contains("节假日") || t.contains("假日")
                || t.localizedCaseInsensitiveContains("holiday")
        }
        guard !cals.isEmpty else { return [:] }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var c = DateComponents()
        c.year = year
        c.month = 1
        c.day = 1
        guard let start = cal.date(from: c),
              let end = cal.date(byAdding: .year, value: 1, to: start) else { return [:] }

        let pred = store.predicateForEvents(withStart: start, end: end, calendars: cals)
        var out: [String: String] = [:]
        for e in store.events(matching: pred) {
            let title = e.title ?? ""
            if title.isEmpty { continue }
            var tag: String? = nil
            if title.contains("班") { tag = "班" }
            else if title.contains("休") { tag = "休" }
            else if e.isAllDay { tag = "休" }
            guard let t = tag else { continue }

            // 整天事件可能跨多天，逐天标记
            var day = cal.startOfDay(for: e.startDate)
            let last = cal.startOfDay(for: e.endDate)
            var guardCount = 0
            while day <= last && guardCount < 40 {
                out[fmt.string(from: day)] = t
                guard let nx = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = nx
                guardCount += 1
            }
        }
        return out
    }

    /// App Group 里手工维护的 txt
    private static func fromFile() -> [String: String] {
        for g in groupIDs {
            guard let base = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: g) else { continue }

            var out: [String: String] = [:]
            var found = false
            for fn in fileNames {
                let url = base.appendingPathComponent(fn)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                found = true
                for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    if line.isEmpty || line.hasPrefix("#") { continue }
                    let parts = line.components(separatedBy: CharacterSet(charactersIn: " ,\t，、|"))
                        .filter { !$0.isEmpty }
                    guard parts.count >= 2 else { continue }
                    let key = parts[0]
                    guard key.count >= 8 else { continue }
                    let tag = parts[1].contains("班") ? "班" : "休"
                    out[key] = tag
                }
            }
            if found && !out.isEmpty { return out }
        }
        return [:]
    }

    /// 合并三层：官方表 → iOS 日历 → txt
    static func fetch(year: Int) -> [String: String] {
        var out = official(year: year)
        for (k, v) in fromSystemCalendar(year: year) { out[k] = v }
        for (k, v) in fromFile() where k.hasPrefix(String(format: "%04d-", year)) {
            out[k] = v
        }
        return out
    }
}

// ============================================================
// 状态存储
// ============================================================

private let kOffsetKey = "rcal_month_offset"
private let kSelKey = "rcal_selected_stamp"
private let kWidgetKind = "RedCalendarMonthWidgetV2"

enum WidgetStore {
    static var monthOffset: Int {
        get { UserDefaults.standard.integer(forKey: kOffsetKey) }
        set { UserDefaults.standard.set(newValue, forKey: kOffsetKey) }
    }
    static var selectedStamp: Double {
        get { UserDefaults.standard.double(forKey: kSelKey) }
        set { UserDefaults.standard.set(newValue, forKey: kSelKey) }
    }
}

// ============================================================
// 农历工具
// ============================================================

enum Lunar {
    static let dayNames = ["初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
                           "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
                           "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"]
    static let monthNames = ["正月", "二月", "三月", "四月", "五月", "六月",
                             "七月", "八月", "九月", "十月", "冬月", "腊月"]

    static var chineseCalendar: Calendar {
        var c = Calendar(identifier: .chinese)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return c
    }

    static func dayNumber(_ d: Date) -> Int { chineseCalendar.component(.day, from: d) }
    static func monthNumber(_ d: Date) -> Int { chineseCalendar.component(.month, from: d) }

    static func dayText(_ d: Date) -> String {
        let n = dayNumber(d)
        return (1...30).contains(n) ? dayNames[n - 1] : ""
    }
    static func monthText(_ d: Date) -> String {
        let m = monthNumber(d)
        return (1...12).contains(m) ? monthNames[m - 1] : ""
    }
    static func full(_ d: Date) -> String {
        let n = dayNumber(d)
        if n == 1 { return monthText(d) }
        return monthText(d) + dayText(d)
    }
}

// ============================================================
// 二十四节气
// ============================================================

enum SolarTerm {
    static let names = ["小寒", "大寒", "立春", "雨水", "惊蛰", "春分", "清明", "谷雨",
                        "立夏", "小满", "芒种", "夏至", "小暑", "大暑", "立秋", "处暑",
                        "白露", "秋分", "寒露", "霜降", "立冬", "小雪", "大雪", "冬至"]

    private static let c21: [Double] = [
        5.4055, 20.12, 3.87, 18.73, 5.63, 20.646, 4.81, 20.1,
        5.52, 21.04, 5.678, 21.37, 7.108, 22.83, 7.5, 23.13,
        7.646, 23.042, 8.318, 23.438, 7.438, 22.36, 7.18, 21.94,
    ]
    private static let fix: [Int: Int] = [200001: -1, 201601: 1, 202601: -1, 208201: 1]

    static func day(year: Int, index: Int) -> Int {
        let y = year % 100
        var d = Int(Double(y) * 0.2422 + c21[index]) - (y - 1) / 4
        if let f = fix[year * 100 + index] { d += f }
        return d
    }

    static func name(for date: Date) -> String? {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        for k in 0..<2 {
            let idx = (m - 1) * 2 + k
            if idx < 24, day(year: y, index: idx) == d { return names[idx] }
        }
        return nil
    }
}

// ============================================================
// 节日
// ============================================================

enum Festival {
    private static let solar: [Int: String] = [
        101: "元旦", 214: "情人节", 308: "妇女节", 312: "植树节",
        315: "消费者权益日", 401: "愚人节", 422: "地球日",
        501: "劳动节", 504: "青年节", 512: "护士节",
        601: "儿童节", 605: "环境日", 701: "建党节",
        801: "建军节", 910: "教师节", 918: "九一八",
        1001: "国庆节", 1024: "程序员节", 1101: "万圣节",
        1108: "记者节", 1111: "光棍节",
        1201: "艾滋病日", 1204: "宪法日", 1213: "国家公祭日",
        1224: "平安夜", 1225: "圣诞节",
    ]
    private static let lunarFest: [Int: String] = [
        101: "春节", 115: "元宵", 202: "龙抬头",
        505: "端午", 707: "七夕", 715: "中元",
        815: "中秋", 909: "重阳",
        1001: "寒衣节", 1015: "下元节",
        1208: "腊八", 1223: "小年",
    ]

    private struct Floating {
        let month: Int
        let weekday: Int
        let nth: Int
        let name: String
    }
    private static let floating: [Floating] = [
        Floating(month: 5, weekday: 1, nth: 2, name: "母亲节"),
        Floating(month: 6, weekday: 1, nth: 3, name: "父亲节"),
        Floating(month: 11, weekday: 5, nth: 4, name: "感恩节"),
    ]

    static func name(for date: Date) -> String? {
        let g = Calendar(identifier: .gregorian)
        let c = g.dateComponents([.month, .day, .weekday, .weekdayOrdinal], from: date)
        guard let m = c.month, let d = c.day else { return nil }

        let lm = Lunar.monthNumber(date), ld = Lunar.dayNumber(date)
        if lm == 1, ld == 1 { return "春节" }
        if let s = lunarFest[lm * 100 + ld] { return s }
        if let s = solar[m * 100 + d] { return s }

        if let wd = c.weekday, let nth = c.weekdayOrdinal {
            for f in floating where f.month == m && f.weekday == wd && f.nth == nth {
                return f.name
            }
        }
        return nil
    }
}

// ============================================================
// 按钮意图
// ============================================================

struct ShiftMonthIntent: AppIntent {
    static var title: LocalizedStringResource = "切换月份"

    @Parameter(title: "步进")
    var delta: Int

    init() { self.delta = 0 }
    init(delta: Int) { self.delta = delta }

    func perform() async throws -> some IntentResult {
        var v = WidgetStore.monthOffset + delta
        if v > 60 { v = 60 }
        if v < -60 { v = -60 }
        WidgetStore.monthOffset = v
        WidgetCenter.shared.reloadTimelines(ofKind: kWidgetKind)
        return .result()
    }
}

struct ResetMonthIntent: AppIntent {
    static var title: LocalizedStringResource = "回到今天"

    func perform() async throws -> some IntentResult {
        WidgetStore.monthOffset = 0
        WidgetStore.selectedStamp = 0
        WidgetCenter.shared.reloadTimelines(ofKind: kWidgetKind)
        return .result()
    }
}

struct SelectDayIntent: AppIntent {
    static var title: LocalizedStringResource = "选中日期"

    @Parameter(title: "时间戳")
    var stamp: Double

    init() { self.stamp = 0 }
    init(stamp: Double) { self.stamp = stamp }

    func perform() async throws -> some IntentResult {
        if abs(WidgetStore.selectedStamp - stamp) < 1 {
            WidgetStore.selectedStamp = 0
        } else {
            WidgetStore.selectedStamp = stamp
        }
        WidgetCenter.shared.reloadTimelines(ofKind: kWidgetKind)
        return .result()
    }
}

// ============================================================
// Timeline
// ============================================================

struct MonthEntry: TimelineEntry {
    let date: Date
    let monthOffset: Int
    let birthdays: [String: String]
    /// ["2026-10-01": "休", "2026-10-10": "班"]
    let holidays: [String: String]
}

struct MonthProvider: TimelineProvider {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return c
    }

    private func shownYear(_ now: Date, offset: Int) -> Int {
        let base = cal.date(byAdding: .month, value: offset, to: now) ?? now
        return cal.component(.year, from: base)
    }

    func placeholder(in context: Context) -> MonthEntry {
        MonthEntry(date: .now, monthOffset: 0, birthdays: [:], holidays: [:])
    }

    func getSnapshot(in context: Context, completion: @escaping (MonthEntry) -> Void) {
        completion(MonthEntry(date: .now, monthOffset: WidgetStore.monthOffset,
                              birthdays: [:], holidays: [:]))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MonthEntry>) -> Void) {
        let now = Date()
        let offset = WidgetStore.monthOffset
        let year = shownYear(now, offset: offset)
        let shownMonth = cal.component(.month, from: cal.date(byAdding: .month, value: offset, to: now) ?? now)

        // 农历/阳历换算 + 系统日历
        var bdays = BirthdayResolver.resolve(year: year, extra: [])
        for (k, v) in SystemBirthdays.fetch(year: year, month: shownMonth) where bdays[k] == nil {
            bdays[k] = v
        }

        // 节假日
        let hdays = HolidaySource.fetch(year: year)

        let entry = MonthEntry(date: now, monthOffset: offset,
                               birthdays: bdays, holidays: hdays)

        // 兜底：每 15 分钟重读一次，保证 App 里改完生日后能自动反映
        // （注入模块还会主动调 reloadAllTimelines，那条是即时的）
        let next = now.addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// ============================================================
// 配色
// ============================================================

private let kHeaderA = Color(red: 0.93, green: 0.36, blue: 0.27)
private let kHeaderB = Color(red: 0.87, green: 0.20, blue: 0.14)
private let kInk = Color(red: 0.13, green: 0.12, blue: 0.11)
private let kLunarGray = Color(red: 0.62, green: 0.60, blue: 0.58)
private let kRed = Color(red: 0.88, green: 0.23, blue: 0.19)
private let kGreen = Color(red: 0.29, green: 0.62, blue: 0.33)
private let kPurple = Color(red: 0.55, green: 0.28, blue: 0.72)
private let kOrange = Color(red: 0.95, green: 0.55, blue: 0.15)
private let kOutGray = Color(red: 0.80, green: 0.79, blue: 0.78)

// ============================================================
// 视图
// ============================================================

struct MonthView: View {
    let entry: MonthEntry

    private static let keyFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        c.firstWeekday = 1
        c.minimumDaysInFirstWeek = 1
        return c
    }

    private var shownMonth: Date {
        let base = cal.startOfDay(for: entry.date)
        return cal.date(byAdding: .month, value: entry.monthOffset, to: base) ?? base
    }
    private var monthStart: Date {
        let c = cal.dateComponents([.year, .month], from: shownMonth)
        return cal.date(from: c) ?? shownMonth
    }
    private var monthTitle: String {
        let c = cal.dateComponents([.year, .month], from: monthStart)
        return "\(c.year ?? 0)年\(c.month ?? 0)月"
    }

    private var cells: [Date] {
        let days = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 30
        let lead = cal.component(.weekday, from: monthStart) - 1
        var out: [Date] = []
        for i in stride(from: lead, to: 0, by: -1) {
            if let d = cal.date(byAdding: .day, value: -i, to: monthStart) { out.append(d) }
        }
        for d in 0..<days {
            if let x = cal.date(byAdding: .day, value: d, to: monthStart) { out.append(x) }
        }
        var n = days
        while out.count % 7 != 0 {
            if let x = cal.date(byAdding: .day, value: n, to: monthStart) { out.append(x) }
            n += 1
        }
        return out
    }

    private var rows: [[Date]] {
        let all = cells
        return stride(from: 0, to: all.count, by: 7).map {
            Array(all[$0..<min($0 + 7, all.count)])
        }
    }

    private func inThisMonth(_ d: Date) -> Bool {
        cal.isDate(d, equalTo: monthStart, toGranularity: .month)
    }
    private func isToday(_ d: Date) -> Bool { cal.isDateInToday(d) }
    private func isSelected(_ d: Date) -> Bool {
        let s = WidgetStore.selectedStamp
        guard s > 0 else { return false }
        return abs(s - d.timeIntervalSince1970) < 1
    }
    private var anchorDate: Date {
        let s = WidgetStore.selectedStamp
        if s > 0 { return Date(timeIntervalSince1970: s) }
        return entry.date
    }

    private func birthday(_ d: Date) -> String? {
        entry.birthdays[Self.keyFmt.string(from: d)]
    }

    private func holidayTag(_ d: Date) -> String? {
        entry.holidays[Self.keyFmt.string(from: d)]
    }

    private func subText(_ d: Date) -> String {
        if let b = birthday(d) { return b }
        if let f = Festival.name(for: d) { return f }
        if let t = SolarTerm.name(for: d) { return t }
        return Lunar.dayText(d)
    }

    private func numberColor(_ d: Date) -> Color {
        if !inThisMonth(d) { return kOutGray }
        if isToday(d) || isSelected(d) { return .white }
        let wd = cal.component(.weekday, from: d)
        if wd == 1 || wd == 7 { return kRed }
        return kInk
    }

    private func subColor(_ d: Date) -> Color {
        if !inThisMonth(d) { return kOutGray.opacity(0.7) }
        if isToday(d) || isSelected(d) { return .white.opacity(0.9) }
        if birthday(d) != nil { return kPurple }
        if Festival.name(for: d) != nil { return kGreen }
        if SolarTerm.name(for: d) != nil { return kRed }
        return kLunarGray
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            calendarBody
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button(intent: ShiftMonthIntent(delta: -1)) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)

            Text(monthTitle)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize()

            Button(intent: ShiftMonthIntent(delta: 1)) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)

            Button(intent: ResetMonthIntent()) {
                Text("今")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(entry.monthOffset == 0 ? .white.opacity(0.45) : .white)
                    .frame(width: 27, height: 22)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(.white.opacity(entry.monthOffset == 0 ? 0.35 : 0.85), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 2)

            Text("第\(cal.component(.weekOfYear, from: anchorDate))周")
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
                .fixedSize()

            Text(Lunar.full(anchorDate))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.white.opacity(0.95))
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [kHeaderA, kHeaderB],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
    }

    private let weekdayTitles = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    private var calendarBody: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdayTitles[i])
                        .font(.system(size: 12.5))
                        .foregroundColor(kLunarGray)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 2)

            ForEach(Array(rows.indices), id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(Array(rows[r].indices), id: \.self) { c in
                        dayCell(rows[r][c])
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white)
    }

    @ViewBuilder
    private func dayCell(_ d: Date) -> some View {
        let stamp = d.timeIntervalSince1970
        Button(intent: SelectDayIntent(stamp: stamp)) {
            VStack(spacing: 0) {
                Text("\(cal.component(.day, from: d))")
                    .font(.system(size: 21, weight: (isToday(d) || isSelected(d)) ? .semibold : .regular))
                    .foregroundColor(numberColor(d))
                Text(subText(d))
                    .font(.system(size: 11.5))
                    .foregroundColor(subColor(d))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(cellBackground(d))
            .overlay(alignment: .topTrailing) {
                holidayBadge(d)
            }
        }
        .buttonStyle(.plain)
    }

    /// 右上角「休 / 班」小圆标
    @ViewBuilder
    private func holidayBadge(_ d: Date) -> some View {
        if let tag = holidayTag(d) {
            Text(tag)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 13, height: 13)
                .background(Circle().fill(tag == "班" ? kOrange : kGreen))
                .offset(x: -1, y: 1)
        }
    }

    @ViewBuilder
    private func cellBackground(_ d: Date) -> some View {
        if isToday(d) {
            RoundedRectangle(cornerRadius: 8)
                .fill(kHeaderB)
                .padding(.horizontal, 1)
                .padding(.vertical, 1)
        } else if isSelected(d) {
            Capsule()
                .fill(Color(white: 0.88))
                .padding(.horizontal, 3)
                .padding(.vertical, 2)
        } else {
            Color.clear
        }
    }
}

// ============================================================
// Widget
// ============================================================

struct RedCalendarWidget: Widget {
    let kind: String = "RedCalendarMonthWidgetV2"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MonthProvider()) { entry in
            MonthView(entry: entry)
                .unredacted()
                // 点日期格子 → 由 Button 拦截，只做高亮
                // 点其它任何地方 → 打开中华万年历
                .widgetURL(URL(string: "zhwnl://"))
                .containerBackground(for: .widget) { Color.white }
        }
        .configurationDisplayName("红历月历")
        .description("左右切月 · 今回今天 · 点日期高亮 · 点空白进 App")
        .supportedFamilies([.systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}

@main
struct RedCalendarWidgetBundle: WidgetBundle {
    var body: some Widget { RedCalendarWidget() }
}
