import AppKit
import Foundation
import Observation

struct Run: Identifiable {
  let id: String
  let job: String
  let start: Date
  let log: String
  var end: Date?
  var exit: Int?

  var running: Bool { end == nil }
  var failed: Bool { (exit ?? 0) != 0 }
  var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }
}

private struct Record: Decodable {
  let event: String
  let id: String
  let job: String
  let at: Double
  let log: String?
  let exit: Int?
}

enum Overall { case ok, running, failed }

@Observable
final class Store {
  let root: URL
  private(set) var runs: [String: Run] = [:]
  private(set) var jobs: [String] = []
  private(set) var notificationsAllowed = true
  // Bumped on every poll while something runs, so open log views re-read their file.
  private(set) var tick = 0
  @ObservationIgnored var onOpenRun: ((Run.ID?) -> Void)?
  @ObservationIgnored let notifier = Notifier()
  @ObservationIgnored private var offset: UInt64 = 0
  @ObservationIgnored private var pending = Data()
  @ObservationIgnored private var timer: Timer?

  init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ccjobs-proto")) {
    self.root = root
  }

  var history: URL { root.appending(path: "history.jsonl") }

  func start() {
    notifier.onRerun = { [weak self] job in self?.runNow(job) }
    notifier.onOpen = { [weak self] id in self?.onOpenRun?(id) }
    notifier.debugLog = root.appending(path: "app.log")
    notifier.setup()
    poll(notify: false)
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      self?.poll(notify: true)
    }
  }

  var sortedRuns: [Run] { runs.values.sorted { $0.start > $1.start } }

  func latest(_ job: String) -> Run? {
    runs.values.filter { $0.job == job }.max { $0.start < $1.start }
  }

  // Status of the latest finished run, so a job that is running again still shows red until it recovers.
  func lastFinished(_ job: String) -> Run? {
    runs.values.filter { $0.job == job && !$0.running }.max { $0.start < $1.start }
  }

  var overall: Overall {
    if jobs.contains(where: { lastFinished($0)?.failed == true }) { return .failed }
    if runs.values.contains(where: \.running) { return .running }
    return .ok
  }

  func runNow(_ job: String) {
    let p = Process()
    p.executableURL = root.appending(path: "bin/ccjobs-run")
    p.arguments = [job]
    p.environment = ProcessInfo.processInfo.environment.merging(["CCJOBS_ROOT": root.path]) { $1 }
    try? p.run()
  }

  private func reloadJobs() {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "jobs").path)) ?? []
    let names = files.filter { $0.hasSuffix(".sh") }.map { String($0.dropLast(3)) }.sorted()
    if names != jobs { jobs = names }
  }

  private func poll(notify: Bool) {
    reloadJobs()
    notifier.checkAllowed { [weak self] allowed in
      if self?.notificationsAllowed != allowed { self?.notificationsAllowed = allowed }
    }
    if runs.values.contains(where: \.running) { tick += 1 }
    guard let h = try? FileHandle(forReadingFrom: history) else { return }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    if size < offset { offset = 0; pending = Data(); runs = [:] }  // truncated or rotated
    guard size > offset else { return }
    try? h.seek(toOffset: offset)
    pending.append(h.readDataToEndOfFile())
    offset = size

    // Keep a trailing partial line for the next poll.
    guard let lastNL = pending.lastIndex(of: UInt8(ascii: "\n")) else { return }
    let complete = pending[..<lastNL]
    pending = Data(pending[(lastNL + 1)...])

    for line in complete.split(separator: UInt8(ascii: "\n")) {
      guard let r = try? JSONDecoder().decode(Record.self, from: Data(line)) else { continue }
      apply(r, notify: notify)
    }
  }

  private func apply(_ r: Record, notify: Bool) {
    let at = Date(timeIntervalSince1970: r.at)
    switch r.event {
    case "start":
      runs[r.id] = Run(id: r.id, job: r.job, start: at, log: r.log ?? "")
    case "end":
      let previous = lastFinished(r.job)
      guard var run = runs[r.id] else { return }
      run.end = at
      run.exit = r.exit
      runs[r.id] = run
      guard notify else { return }
      if run.failed {
        notifier.post(job: run.job, runID: run.id, title: "✗ \(run.job) failed (exit \(run.exit ?? -1))",
                      body: lastLine(of: run.log))
      } else if previous?.failed == true {
        notifier.post(job: run.job, runID: run.id, title: "✓ \(run.job) recovered", body: "")
      }
    default:
      break
    }
  }

  private func lastLine(of path: String) -> String {
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").last.map(String.init) ?? ""
  }
}
