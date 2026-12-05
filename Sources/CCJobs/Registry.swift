import Foundation

// The job registry (docs/contract.md). The app owns it; scripts never read it.
struct Registry: Codable, Equatable {
  var version: Int = 1
  var path: String?
  var jobs: [JobSpec] = []
}

struct ScheduleSpec: Codable, Equatable, Hashable {
  var cron: String?
  var every: String?
}

struct JobSpec: Codable, Equatable, Hashable, Identifiable {
  var name: String
  var title: String?
  var command: String
  var schedule: ScheduleSpec
  var timeout: String?
  var enabled: Bool
  var description: String?

  var id: String { name }
  var displayTitle: String { title?.trimmed.isEmpty == false ? title! : name }

  static let defaultTimeout: TimeInterval = 30 * 60

  init(name: String, title: String? = nil, command: String, schedule: ScheduleSpec, timeout: String? = nil,
       enabled: Bool = true, description: String? = nil) {
    self.name = name
    self.title = title
    self.command = command
    self.schedule = schedule
    self.timeout = timeout
    self.enabled = enabled
    self.description = description
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    command = try c.decode(String.self, forKey: .command)
    schedule = try c.decode(ScheduleSpec.self, forKey: .schedule)
    timeout = try c.decodeIfPresent(String.self, forKey: .timeout)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    description = try c.decodeIfPresent(String.self, forKey: .description)
  }

  enum Schedule {
    case cron(CronExpr)
    case every(TimeInterval)
  }

  func parsedSchedule() throws -> Schedule {
    switch (schedule.cron?.trimmed, schedule.every?.trimmed) {
    case let (cron?, nil) where !cron.isEmpty: return .cron(try CronExpr(cron))
    case let (nil, every?) where !every.isEmpty:
      guard let s = parseDuration(every), s >= 60 else { throw SpecError("every は 1m 以上の期間で書く（例: 15m、36h）") }
      return .every(s)
    default: throw SpecError("schedule には cron か every のどちらか一方を書く")
    }
  }

  var timeoutSeconds: TimeInterval { timeout.flatMap(parseDuration) ?? Self.defaultTimeout }

  var expandedCommand: String { (command as NSString).expandingTildeInPath }

  // Every problem that stops this job from running, in the order the editor shows them.
  func problems(among others: [JobSpec]) -> [String] {
    var out: [String] = []
    if name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) == nil {
      out.append("名前は英数字と . _ - だけで書く")
    }
    if others.contains(where: { $0.name == name }) { out.append("同じ名前のジョブがある") }
    if !FileManager.default.isExecutableFile(atPath: expandedCommand) {
      out.append("\(command) が実行可能なファイルではない")
    }
    do { _ = try parsedSchedule() } catch { out.append("\(error)") }
    if let t = timeout?.trimmed, !t.isEmpty, parseDuration(t) == nil { out.append("timeout を読めない（例: 10m、1h）") }
    return out
  }

  func nextRun(after last: Date?, since: Date) -> Date? {
    switch try? parsedSchedule() {
    case .cron(let expr): return expr.next(after: last ?? since)
    case .every(let s): return last.map { $0.addingTimeInterval(s) } ?? since
    case nil: return nil
    }
  }

  var scheduleText: String {
    if let cron = schedule.cron?.trimmed, !cron.isEmpty { return describeCron(cron) ?? "cron \(cron)" }
    if let every = schedule.every?.trimmed, !every.isEmpty { return "\(every) ごと" }
    return "未設定"
  }
}

struct SpecError: Error, CustomStringConvertible {
  let description: String
  init(_ d: String) { description = d }
}

// "90s", "15m", "36h", "1d", "1h30m".
func parseDuration(_ s: String) -> TimeInterval? {
  let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
  var total: TimeInterval = 0
  var digits = ""
  for ch in s.trimmed {
    if ch.isNumber { digits.append(ch); continue }
    guard let unit = units[ch], let n = Double(digits) else { return nil }
    total += n * unit
    digits = ""
  }
  return digits.isEmpty && total > 0 ? total : nil
}

extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// Common cron shapes in words ("毎時 0・30 分", "毎日 9:00", "毎週日曜 9:00"); nil for anything else.
func describeCron(_ text: String) -> String? {
  let f = text.split(whereSeparator: \.isWhitespace).map(String.init)
  guard f.count == 5, f[2] == "*", f[3] == "*" else { return nil }
  let (minute, hour, weekday) = (f[0], f[1], f[4])
  let isList = { (s: String) in s.split(separator: ",").allSatisfy { Int($0) != nil } }
  if hour == "*", weekday == "*" {
    if minute == "*" { return "毎分" }
    if minute.hasPrefix("*/"), let n = Int(minute.dropFirst(2)) { return "\(n) 分ごと" }
    if isList(minute) { return "毎時 " + minute.split(separator: ",").joined(separator: "・") + " 分" }
    return nil
  }
  guard let h = Int(hour), let m = Int(minute) else { return nil }
  let time = String(format: "%d:%02d", h, m)
  let names = ["日", "月", "火", "水", "木", "金", "土", "日"]
  switch weekday {
  case "*": return "毎日 \(time)"
  case "1-5": return "平日 \(time)"
  default:
    guard let w = Int(weekday), (0...7).contains(w) else { return nil }
    return "毎週\(names[w])曜 \(time)"
  }
}
