import Foundation

// Standard 5-field cron: minute hour day-of-month month day-of-week (0 or 7 = Sunday).
// Supports *, lists, ranges and steps. When both day fields are restricted, either may match, as in cron.
struct CronExpr: Equatable {
  let minutes: Set<Int>
  let hours: Set<Int>
  let days: Set<Int>
  let months: Set<Int>
  let weekdays: Set<Int>
  let anyDay: Bool
  let anyWeekday: Bool

  init(_ text: String) throws {
    let f = text.split(whereSeparator: \.isWhitespace)
    guard f.count == 5 else { throw SpecError("cron は 5 つのフィールドで書く（分 時 日 月 曜日）") }
    minutes = try Self.field(f[0], 0...59, "分")
    hours = try Self.field(f[1], 0...23, "時")
    days = try Self.field(f[2], 1...31, "日")
    months = try Self.field(f[3], 1...12, "月")
    weekdays = Set(try Self.field(f[4], 0...7, "曜日").map { $0 % 7 })
    anyDay = f[2] == "*"
    anyWeekday = f[4] == "*"
  }

  private static func field(_ s: Substring, _ range: ClosedRange<Int>, _ label: String) throws -> Set<Int> {
    let bad = SpecError("cron の\(label)フィールド \(s) を読めない（\(range.lowerBound)〜\(range.upperBound)）")
    var out = Set<Int>()
    for part in s.split(separator: ",", omittingEmptySubsequences: false) {
      var body = part
      var step = 1
      if let slash = part.firstIndex(of: "/") {
        guard let n = Int(part[part.index(after: slash)...]), n > 0 else { throw bad }
        step = n
        body = part[..<slash]
      }
      let lo: Int
      let hi: Int
      if body == "*" {
        lo = range.lowerBound
        hi = range.upperBound
      } else if let dash = body.firstIndex(of: "-") {
        guard let a = Int(body[..<dash]), let b = Int(body[body.index(after: dash)...]) else { throw bad }
        lo = a
        hi = b
      } else {
        guard let a = Int(body) else { throw bad }
        lo = a
        hi = step > 1 ? range.upperBound : a
      }
      guard range.contains(lo), range.contains(hi), lo <= hi else { throw bad }
      out.formUnion(stride(from: lo, through: hi, by: step))
    }
    return out
  }

  private func dayMatches(day: Int, weekday: Int) -> Bool {
    let d = days.contains(day)
    let w = weekdays.contains(weekday)
    switch (anyDay, anyWeekday) {
    case (true, true): return true
    case (true, false): return w
    case (false, true): return d
    case (false, false): return d || w
    }
  }

  // The first matching minute strictly after `date`.
  func next(after date: Date, calendar cal: Calendar = .current) -> Date? {
    guard var t = cal.dateInterval(of: .minute, for: date)?.end else { return nil }
    let limit = date.addingTimeInterval(5 * 366 * 86400)
    while t < limit {
      let c = cal.dateComponents([.month, .day, .weekday, .hour, .minute], from: t)
      guard let month = c.month, let day = c.day, let weekday = c.weekday, let hour = c.hour, let minute = c.minute
      else { return nil }
      if !months.contains(month) {
        guard let n = cal.dateInterval(of: .month, for: t)?.end else { return nil }
        t = n
      } else if !dayMatches(day: day, weekday: weekday - 1) {
        guard let n = cal.dateInterval(of: .day, for: t)?.end else { return nil }
        t = n
      } else if !hours.contains(hour) {
        guard let n = cal.dateInterval(of: .hour, for: t)?.end else { return nil }
        t = n
      } else if !minutes.contains(minute) {
        t = t.addingTimeInterval(60)
      } else {
        return t
      }
    }
    return nil
  }
}
