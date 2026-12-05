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
  var command: String
  var schedule: ScheduleSpec
  var timeout: String?
  var enabled: Bool
  var description: String?

  var id: String { name }

  static let defaultTimeout: TimeInterval = 30 * 60

  init(name: String, command: String, schedule: ScheduleSpec, timeout: String? = nil, enabled: Bool = true,
       description: String? = nil) {
    self.name = name
    self.command = command
    self.schedule = schedule
    self.timeout = timeout
    self.enabled = enabled
    self.description = description
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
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
    if let cron = schedule.cron?.trimmed, !cron.isEmpty { return "cron \(cron)" }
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
