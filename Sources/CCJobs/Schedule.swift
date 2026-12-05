import Foundation

// jobs.json: {"jobs": [{"name": "x", "every": 60}, {"name": "y", "calendar": {"weekday": 1, "hour": 9, "minute": 0}}]}
// calendar takes the keys of DateComponents (weekday 1 = Sunday), like launchd's StartCalendarInterval.
struct JobConfig: Decodable, Equatable {
  let name: String
  let every: Double?
  let calendar: [String: Int]?
  let timeout: Double?

  static let defaultTimeout: TimeInterval = 30 * 60

  enum Schedule { case every(TimeInterval), calendar(DateComponents), none }

  var schedule: Schedule {
    if let every { return .every(every) }
    if let c = calendar {
      return .calendar(DateComponents(month: c["month"], day: c["day"], hour: c["hour"], minute: c["minute"],
                                      second: c["second"], weekday: c["weekday"]))
    }
    return .none
  }

  var scheduleText: String {
    switch schedule {
    case .every(let s): return s < 120 ? "\(Int(s)) 秒ごと" : "\(Int(s / 60)) 分ごと"
    case .calendar:
      let c = calendar ?? [:]
      let weekdays = ["日", "月", "火", "水", "木", "金", "土"]
      var parts: [String] = []
      if let w = c["weekday"], (1...7).contains(w) { parts.append("毎週\(weekdays[w - 1])曜") }
      if let d = c["day"] { parts.append("毎月 \(d) 日") }
      switch (c["hour"], c["minute"], c["second"]) {
      case let (h?, m, _): parts.append(String(format: "%d:%02d", h, m ?? 0))
      case let (nil, m?, _): parts.append("毎時 \(m) 分")
      case let (nil, nil, s?): parts.append("毎分 \(s) 秒")
      default: break
      }
      return parts.joined(separator: " ")
    case .none: return "手動のみ"
    }
  }

  // The first scheduled time after the last run (or after `since` for a job that never ran).
  func nextRun(lastStart: Date?, since: Date) -> Date? {
    switch schedule {
    case .every(let s): return lastStart.map { $0.addingTimeInterval(s) } ?? since
    case .calendar(let dc):
      return Calendar.current.nextDate(after: lastStart ?? since, matching: dc, matchingPolicy: .nextTime)
    case .none: return nil
    }
  }
}

struct JobsFile: Decodable {
  let jobs: [JobConfig]
}
