import AppKit
import Foundation
import Observation
import ServiceManagement

struct Run: Identifiable {
  let id: String
  let job: String
  let start: Date
  let log: String
  var pid: Int32?
  var end: Date?
  var exit: Int?
  // Started before this app launch and never ended: the app quit or crashed mid-run.
  var interrupted = false

  var running: Bool { end == nil && !interrupted }
  var failed: Bool { interrupted || (exit ?? 0) != 0 }
  var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }
}

private struct Record: Decodable {
  let event: String
  let id: String
  let job: String
  let at: Double
  let log: String?
  let exit: Int?
  let pid: Int32?
}

enum Overall { case ok, running, failed }

@Observable
final class Store {
  let root: URL
  private(set) var runs: [String: Run] = [:]
  private(set) var configs: [JobConfig] = []
  private(set) var configError: String?
  private(set) var notificationsAllowed = true
  private(set) var loginItemEnabled = SMAppService.mainApp.status == .enabled
  // Bumped on every poll, so relative times and open log views refresh.
  private(set) var tick = 0
  @ObservationIgnored var onOpenRun: ((Run.ID?) -> Void)?
  @ObservationIgnored let notifier = Notifier()
  @ObservationIgnored private let launchedAt = Date()
  @ObservationIgnored private var active: [String: Process] = [:]  // job name -> process
  // systemUptime does not advance during sleep, so a run frozen by sleep keeps its full budget after wake.
  @ObservationIgnored private var startedAt: [String: TimeInterval] = [:]
  @ObservationIgnored private var holdUntil = Date.distantPast
  @ObservationIgnored private var offset: UInt64 = 0
  @ObservationIgnored private var pending = Data()
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var activity: NSObjectProtocol?

  init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ccjobs-proto")) {
    self.root = root
  }

  var history: URL { root.appending(path: "history.jsonl") }
  var configFile: URL { root.appending(path: "jobs.json") }
  var jobs: [String] { configs.map(\.name) }

  func start() {
    notifier.onRerun = { [weak self] job in self?.runNow(job) }
    notifier.onOpen = { [weak self] id in self?.onOpenRun?(id) }
    notifier.debugLog = root.appending(path: "app.log")
    notifier.setup()

    // Without this, App Nap throttles the timer of a menu bar app that has no visible window.
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep], reason: "ccjobs scheduler")

    // Stay paused through maintenance DarkWakes: they last a few seconds, post no didWake, and freeze any job
    // started in them. Only a full wake resumes, after a delay since the network is often not back yet.
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.holdUntil = .distantFuture
      self?.notifier.debug("going to sleep; schedule paused")
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.holdUntil = Date().addingTimeInterval(30)
      self?.notifier.debug("woke; holding the schedule for 30s")
    }

    poll(notify: false)
    reapOrphans()
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      self?.poll(notify: true)
      self?.runDueJobs()
    }
    runDueJobs()
  }

  var sortedRuns: [Run] { runs.values.sorted { $0.start > $1.start } }

  func config(_ job: String) -> JobConfig? { configs.first { $0.name == job } }

  func latest(_ job: String) -> Run? {
    runs.values.filter { $0.job == job }.max { $0.start < $1.start }
  }

  // Status of the latest finished run, so a job that is running again still shows red until it recovers.
  func lastFinished(_ job: String) -> Run? {
    runs.values.filter { $0.job == job && !$0.running }.max { $0.start < $1.start }
  }

  func isActive(_ job: String) -> Bool { active[job] != nil }

  func nextRun(_ job: String) -> Date? {
    config(job)?.nextRun(lastStart: latest(job)?.start, since: launchedAt)
  }

  var overall: Overall {
    if jobs.contains(where: { lastFinished($0)?.failed == true }) { return .failed }
    if !active.isEmpty { return .running }
    return .ok
  }

  func runNow(_ job: String) {
    guard active[job] == nil else { return }
    let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: .current))
    let id = "\(stamp)-\(UUID().uuidString.prefix(6))"
    let p = Process()
    p.executableURL = root.appending(path: "bin/ccjobs-run")
    p.arguments = [job]
    p.environment = ProcessInfo.processInfo.environment.merging(["CCJOBS_ROOT": root.path, "CCJOBS_RUN_ID": id]) { $1 }
    p.terminationHandler = { [weak self] _ in
      DispatchQueue.main.async {
        self?.active[job] = nil
        self?.startedAt[job] = nil
        self?.poll(notify: true)
      }
    }
    do {
      try p.run()
      active[job] = p
      startedAt[job] = ProcessInfo.processInfo.systemUptime
      tick += 1
    } catch {
      notifier.debug("failed to start \(job): \(error)")
    }
  }

  func setLoginItem(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      notifier.debug("login item \(on ? "register" : "unregister") failed: \(error)")
    }
    loginItemEnabled = SMAppService.mainApp.status == .enabled
    notifier.debug("login item status=\(SMAppService.mainApp.status.rawValue)")
  }

  private func killOverdueJobs() {
    let uptime = ProcessInfo.processInfo.systemUptime
    for (job, p) in active {
      let limit = config(job)?.timeout ?? JobConfig.defaultTimeout
      if let started = startedAt[job], uptime - started > limit, p.isRunning {
        notifier.debug("timeout \(job) after \(Int(limit))s awake; terminating")
        p.terminate()
      }
    }
  }

  // Runs left by a previous app instance are not supervised (no timeout, no duplicate guard), so stop them.
  private func reapOrphans() {
    for run in runs.values where run.interrupted {
      guard let pid = run.pid, kill(pid, 0) == 0, commandLine(of: pid).contains("ccjobs-run \(run.job)") else { continue }
      notifier.debug("orphan \(run.job) pid=\(pid) from a previous launch; terminating")
      kill(pid, SIGTERM)
    }
  }

  func terminateAll() {
    for p in active.values where p.isRunning { p.terminate() }
  }

  private func commandLine(of pid: Int32) -> String {
    let p = Process()
    let out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-o", "command=", "-p", String(pid)]
    p.standardOutput = out
    guard (try? p.run()) != nil else { return "" }
    p.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  }

  private func runDueJobs() {
    killOverdueJobs()
    let now = Date()
    guard now >= holdUntil else { return }
    for job in jobs where active[job] == nil {
      if let next = nextRun(job), next <= now {
        notifier.debug("scheduled run \(job) (due \(next))")
        runNow(job)
      }
    }
  }

  private func reloadConfig() {
    guard let data = try? Data(contentsOf: configFile) else {
      configError = "\(configFile.path) がない"
      return
    }
    do {
      let parsed = try JSONDecoder().decode(JobsFile.self, from: data).jobs
      if parsed != configs { configs = parsed }
      if configError != nil { configError = nil }
    } catch {
      // Keep the last good config so a typo does not stop every job.
      configError = "jobs.json を読めない: \(error.localizedDescription)"
    }
  }

  private func poll(notify: Bool) {
    reloadConfig()
    notifier.checkAllowed { [weak self] allowed in
      if self?.notificationsAllowed != allowed { self?.notificationsAllowed = allowed }
    }
    tick += 1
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
      runs[r.id] = Run(id: r.id, job: r.job, start: at, log: r.log ?? "", pid: r.pid, interrupted: at < launchedAt)
    case "end":
      let previous = lastFinished(r.job)
      guard var run = runs[r.id] else { return }
      run.end = at
      run.exit = r.exit
      run.interrupted = false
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
