import WidgetKit
import SwiftUI
import AppIntents
import EventKit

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
// 生日 · 第一层：App Group 里的 txt（你自己随时改，不用重编译）
//
// 文件名：zwnl_birthdays.txt
// 放到 App 共享容器 group.tang0508qq 根目录（爱思助手 / iMazing / Filza）
// 每行一条：# 开头是注释
//   11-24 妈妈
//   11-24,妈妈
//   2026-11-24 妈妈
// ============================================================

enum FileBirthdays {
    static let fileName = "zwnl_birthdays.txt"
    static let groupIDs = ["group.tang0508qq", "group.tang0508qqzz"]
    private static let seps = CharacterSet(charactersIn: " ,\t，、|")

    static func load() -> [String: String] {
        for g in groupIDs {
            guard let base = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: g) else { continue }
            let url = base.appendingPathComponent(fileName)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let parsed = parse(text)
            if !parsed.isEmpty { return parsed }
        }
        return [:]
    }

    static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.components(separatedBy: seps).filter { !$0.isEmpty }
            guard parts.count >= 2 else { continue }

            var md = parts[0]
            let seg = md.split(separator: "-")
            if seg.count == 3 {
                md = "\(seg[1])-\(seg[2])"
            } else if seg.count == 2 {
                let m = Int(seg[0]) ?? 0
                let d = Int(seg[1]) ?? 0
                if m < 1 || m > 12 || d < 1 || d > 31 { continue }
                md = String(format: "%02d-%02d", m, d)
            } else {
                continue
            }
            let name = parts[1...].joined(separator: " ")
            if !name.isEmpty { out[md] = name }
        }
        return out
    }
}

// ============================================================
// 生日 · 第二层：编译进源码的表（改完要重新编译）
// ============================================================

enum ManualBirthdays {
    static let list: [String: String] = [
        "11-24": "妈妈",
        "12-05": "张三",
    ]

    static func forMonth(year: Int, month: Int) -> [String: String] {
        var out: [String: String] = [:]
        for (md, name) in list {
            let seg = md.split(separator: "-")
            guard seg.count == 2, Int(seg[0]) == month else { continue }
            out["\(year)-\(md)"] = name
        }
        return out
    }
}

// ============================================================
// 生日 · 第三层：系统「生日」日历（通讯录生成）
// 优先级：txt > 源码表 > 系统日历
// ============================================================

enum BirthdaySource {
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func fetch(year: Int, month: Int) -> [String: String] {
        // 1) txt
        var result: [String: String] = [:]
        for (md, name) in FileBirthdays.load() {
            let seg = md.split(separator: "-")
            if seg.count == 2, Int(seg[0]) == month {
                result["\(year)-\(md)"] = name
            }
        }

        // 2) 源码表
        for (k, v) in ManualBirthdays.forMonth(year: year, month: month) where result[k] == nil {
            result[k] = v
        }

        // 3) 系统日历
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let start = cal.date(from: comps),
              let end = cal.date(byAdding: .month, value: 1, to: start) else {
            return result
        }

        let store = EKEventStore()
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .denied || status == .restricted || status == .notDetermined {
            return result
        }
        let birthdayCals = store.calendars(for: .event).filter { $0.type == .birthday }
        guard !birthdayCals.isEmpty else { return result }

        let pred = store.predicateForEvents(withStart: start, end: end, calendars: birthdayCals)
        for e in store.events(matching: pred) {
            let name = e.title ?? ""
            if name.isEmpty { continue }
            let key = fmt.string(from: e.startDate)
            if result[key] == nil { result[key] = name }
        }
        return result
    }
}

// ============================================================
// 农历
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

    static func dayNumber(_ date: Date) -> Int { chineseCalendar.component(.day, from: date) }
    static func monthNumber(_ date: Date) -> Int { chineseCalendar.component(.month, from: date) }

    static func dayText(_ date: Date) -> String {
        let d = dayNumber(date)
        return (1...30).contains(d) ? dayNames[d - 1] : ""
    }

    static func monthText(_ date: Date) -> String {
        let m = monthNumber(date)
        return (1...12).contains(m) ? monthNames[m - 1] : ""
    }

    static func full(_ date: Date) -> String {
        let l = dayNumber(date)
        if l == 1 { return monthText(date) }
        return monthText(date) + dayText(date)
    }
}

// ============================================================
// 二十四节气（寿星公式）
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
        let c = Calendar(identifier: .gregorian)
        let comp = c.dateComponents([.year, .month, .day], from: date)
        guard let y = comp.year, let m = comp.month, let d = comp.day else { return nil }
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
}

struct MonthProvider: TimelineProvider {
    private func monthStart(_ now: Date, offset: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let base = cal.date(byAdding: .month, value: offset, to: now) ?? now
        let comps = cal.dateComponents([.year, .month], from: base)
        return cal.date(from: comps) ?? base
    }

    func placeholder(in context: Context) -> MonthEntry {
        MonthEntry(date: .now, monthOffset: 0, birthdays: [:])
    }

    func getSnapshot(in context: Context, completion: @escaping (MonthEntry) -> Void) {
        completion(MonthEntry(date: .now, monthOffset: WidgetStore.monthOffset, birthdays: [:]))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MonthEntry>) -> Void) {
        let now = Date()
        let offset = WidgetStore.monthOffset
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

        let start = monthStart(now, offset: offset)
        let comps = cal.dateComponents([.year, .month], from: start)
        let bdays = BirthdaySource.fetch(year: comps.year ?? 2026, month: comps.month ?? 1)

        let entry = MonthEntry(date: now, monthOffset: offset, birthdays: bdays)
        let next = cal.nextDate(after: now,
                                matching: DateComponents(hour: 0, minute: 5),
                                matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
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
        let comps = cal.dateComponents([.year, .month], from: shownMonth)
        return cal.date(from: comps) ?? shownMonth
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
        }
        .buttonStyle(.plain)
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
// Widget 声明（StaticConfiguration：按钮可用）
// ============================================================

struct RedCalendarWidget: Widget {
    let kind: String = "RedCalendarMonthWidgetV2"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MonthProvider()) { entry in
            MonthView(entry: entry)
                .unredacted()
                .containerBackground(for: .widget) { Color.white }
        }
        .configurationDisplayName("红历月历")
        .description("左右切月 · 今回今天 · 显示生日")
        .supportedFamilies([.systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}

@main
struct RedCalendarWidgetBundle: WidgetBundle {
    var body: some Widget { RedCalendarWidget() }
}
