import AppKit
import Foundation
import Observation
import ServiceManagement

enum RunStatus: String { case running, ok, skipped, failed }

struct RunSession: Equatable {
  let id: String
  let name: String?
  // The run's work goes on in this session (a person may need to look), not just that the session took part.
  var handoff = false
}

// What the session a run handed off to reported back (docs/contract.md), or that it did not in time.
enum OutcomeStatus: String { case done, attention, missing }

struct Outcome: Equatable {
  let status: OutcomeStatus
  let summary: String?
  let at: Date
}

struct Run: Identifiable {
  let id: String
  let job: String
  let start: Date
  let trigger: String
  let log: String
  let pid: Int32?
  var end: Date?
  var exit: Int32?
  var status: RunStatus = .running
  var reason: String?
  var summary: String?
  var session: RunSession?
  // Succeeded without doing anything, as the script said with a noop output line.
  var noop = false
  var outcome: Outcome?

  var running: Bool { status == .running }
  // Runs that only show the job is alive: nothing done, or skipped. The UI folds them together.
  var quiet: Bool { noop || status == .skipped }
  var handedOff: Bool { status == .ok && session?.handoff == true }
  // Handed off and the session has not said it is done: still waiting, asked for a look, or went silent.
  var needsLook: Bool { handedOff && outcome?.status != .done }
  var needsAttention: Bool { handedOff && (outcome?.status == .attention || outcome?.status == .missing) }
  var failed: Bool { status == .failed }
  var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }
}

// history.jsonl is written by the app alone: a start record and an end record per run, and an outcome record
// when the session a run handed off to reports back.
private struct Record: Codable {
  var event: String
  var id: String
  var job: String
  var at: Double
  var trigger: String?
  var pid: Int32?
  var log: String?
  var exit: Int32?
  var status: String?
  var reason: String?
  var summary: String?
  var session_id: String?
  var session_name: String?
  var session_handoff: Bool?
  var noop: Bool?
}

private final class ActiveRun {
  let runID: String
  let pid: pid_t
  let uptimeStart = ProcessInfo.processInfo.systemUptime
  let outPath: String
  var stopReason: String?
  var source: DispatchSourceProcess?
  init(runID: String, pid: pid_t, outPath: String) {
    self.runID = runID
    self.pid = pid
    self.outPath = outPath
  }
}

enum Overall { case ok, running, attention, failed }

@Observable
final class Store {
  static let killGrace: TimeInterval = 10

  let root: URL
  private(set) var registry = Registry()
  private(set) var registryError: String?
  private(set) var runs: [String: Run] = [:]
  private(set) var notificationsAllowed = true
  private(set) var loginItemEnabled = SMAppService.mainApp.status == .enabled
  // Bumped every scheduler tick, so relative times and open log views refresh.
  private(set) var tick = 0
  @ObservationIgnored var onOpen: ((String?, Run.ID?) -> Void)?
  @ObservationIgnored let notifier = Notifier()
  @ObservationIgnored private let launchedAt = Date()
  @ObservationIgnored private var active: [String: ActiveRun] = [:]  // job name -> run
  @ObservationIgnored private var holdUntil = Date.distantPast
  // When a job last dropped its missed slots (catchup_within). In memory only: after a restart the same slots
  // are found too late again and dropped again.
  @ObservationIgnored private var droppedAt: [String: Date] = [:]
  @ObservationIgnored private var registryModified: Date?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var activity: NSObjectProtocol?

  // `defaults write com.yokonao.cc-jobs root <path>` points the app at another directory, e.g. for trying it out.
  init(root: URL = URL(fileURLWithPath: ((UserDefaults.standard.string(forKey: "root") ?? "~/.ccjobs") as NSString).expandingTildeInPath)) {
    self.root = root
  }

  var registryFile: URL { root.appending(path: "jobs.json") }
  // jobs.json may be a symlink into a dotfiles repo; read, watch and write the file it points to, so an atomic
  // save does not replace the link with a plain file.
  private var registryTarget: URL { registryFile.resolvingSymlinksInPath() }
  private var historyFile: URL { root.appending(path: "history.jsonl") }
  private var reportsDir: URL { root.appending(path: "reports") }
  var jobs: [JobSpec] { registry.jobs }

  // MARK: Lifecycle

  // Loads the registry and history without scheduling, writing or signalling anything (for --snapshot).
  func startReadOnly() {
    loadRegistry()
    loadHistory(closeStale: false)
  }

  func start() {
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    notifier.onRerun = { [weak self] job in self?.runNow(job, trigger: "manual") }
    notifier.onOpen = { [weak self] job, run in self?.onOpen?(job, run) }
    notifier.debugLog = root.appending(path: "app.log")
    notifier.setup()

    // Without this, App Nap throttles the timer of a menu bar app that has no visible window.
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep], reason: "ccjobs scheduler")

    // Stay paused through maintenance DarkWakes: they last a few seconds, post no didWake, and freeze any job
    // started in them. Only a full wake resumes, after a delay since the network is often not back yet.
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
      self?.holdUntil = .distantFuture
      self?.notifier.debug("going to sleep; schedule paused")
    }
    center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
      self?.holdUntil = Date().addingTimeInterval(30)
      self?.notifier.debug("woke; holding the schedule for 30s")
    }

    loadRegistry()
    try? FileManager.default.createDirectory(at: reportsDir, withIntermediateDirectories: true)
    loadHistory()
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.schedulerTick() }
    schedulerTick()
  }

  private func schedulerTick() {
    if registryFileChanged() { loadRegistry() }
    notifier.checkAllowed { [weak self] allowed in
      if self?.notificationsAllowed != allowed { self?.notificationsAllowed = allowed }
    }
    stopOverdueRuns()
    ingestReports()
    markMissingReports()
    runDueJobs()
    tick += 1
  }

  // Stops every run for app quit; calls `done` once all have exited or the kill grace has passed.
  func stopAll(then done: @escaping () -> Void) {
    guard !active.isEmpty else { return done() }
    for job in active.keys { stop(job, reason: "quit") }
    var remaining = 0
    let check = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] t in
      remaining += 1
      if self?.active.isEmpty ?? true || remaining > Int((Self.killGrace + 1) / 0.2) {
        t.invalidate()
        done()
      }
    }
    RunLoop.main.add(check, forMode: .common)
  }

  // MARK: Registry

  func spec(_ name: String) -> JobSpec? { jobs.first { $0.name == name } }

  func problems(_ name: String) -> [String] {
    guard let s = spec(name) else { return [] }
    return s.problems(among: jobs.filter { $0.name != name })
  }

  private func registryFileChanged() -> Bool {
    let m = (try? FileManager.default.attributesOfItem(atPath: registryTarget.path))?[.modificationDate] as? Date
    return m != registryModified
  }

  private func loadRegistry() {
    registryModified = (try? FileManager.default.attributesOfItem(atPath: registryTarget.path))?[.modificationDate] as? Date
    guard let data = try? Data(contentsOf: registryFile) else {
      registryError = "\(registryFile.path) がない。ジョブを追加すると作られる"
      return
    }
    do {
      let parsed = try JSONDecoder().decode(Registry.self, from: data)
      guard parsed.version == 1 else { throw SpecError("version \(parsed.version) には対応していない") }
      if parsed != registry { registry = parsed }
      registryError = nil
    } catch {
      // Keep the last good registry so a typo in a hand edit does not stop every job.
      registryError = "jobs.json を読めない: \(error)"
    }
  }

  func save(_ spec: JobSpec, replacing oldName: String?) {
    var r = registry
    if let oldName, let i = r.jobs.firstIndex(where: { $0.name == oldName }) {
      r.jobs[i] = spec
    } else {
      r.jobs.append(spec)
    }
    write(r)
  }

  func delete(_ name: String) {
    var r = registry
    r.jobs.removeAll { $0.name == name }
    write(r)
  }

  func setEnabled(_ name: String, _ on: Bool) {
    guard var s = spec(name) else { return }
    s.enabled = on
    save(s, replacing: name)
  }

  private func write(_ r: Registry) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    do {
      try enc.encode(r).write(to: registryTarget, options: .atomic)
      registry = r
      registryError = nil
      registryModified = (try? FileManager.default.attributesOfItem(atPath: registryTarget.path))?[.modificationDate] as? Date
    } catch {
      registryError = "jobs.json を書けない: \(error.localizedDescription)"
    }
  }

  // MARK: Queries

  var sortedRuns: [Run] { runs.values.sorted { $0.start > $1.start } }

  func runs(of job: String) -> [Run] { runs.values.filter { $0.job == job }.sorted { $0.start > $1.start } }

  func latest(_ job: String) -> Run? { runs.values.filter { $0.job == job }.max { $0.start < $1.start } }

  // Latest run that ended ok or failed. Skipped runs say nothing about health, so they neither show red nor
  // end a failure streak.
  func lastFinished(_ job: String) -> Run? {
    runs.values.filter { $0.job == job && ($0.status == .ok || $0.status == .failed) }.max { $0.start < $1.start }
  }

  // Latest run that did something. lastFinished says the job is alive; this says when it last mattered.
  func lastActed(_ job: String) -> Run? {
    runs.values.filter { $0.job == job && $0.status == .ok && !$0.noop }.max { $0.start < $1.start }
  }

  // The hand-off a person should look at: asked for attention, or no report within report_within.
  func attention(_ job: String) -> Run? {
    lastActed(job).flatMap { $0.needsAttention ? $0 : nil }
  }

  // The run a job's badge stands for: a hand-off still waiting on its session stays in view behind later quiet runs.
  func badgeRun(_ job: String) -> Run? {
    let run = latest(job)
    if let run, run.running || run.failed { return run }
    if let acted = lastActed(job), acted.needsLook { return acted }
    return run
  }

  var attentionCount: Int { jobs.filter { $0.enabled && attention($0.name) != nil }.count }

  func isActive(_ job: String) -> Bool { active[job] != nil }

  func nextRun(_ job: String) -> Date? {
    guard let s = spec(job), s.enabled, problems(job).isEmpty else { return nil }
    let after = [latest(job)?.start, droppedAt[job]].compactMap { $0 }.max()
    return s.nextRun(after: after, since: launchedAt)
  }

  var overall: Overall {
    if jobs.contains(where: { $0.enabled && lastFinished($0.name)?.failed == true }) { return .failed }
    if jobs.contains(where: { $0.enabled && attention($0.name) != nil }) { return .attention }
    if !active.isEmpty { return .running }
    return .ok
  }

  // MARK: Running

  private func runDueJobs() {
    let now = Date()
    guard now >= holdUntil else { return }
    for s in jobs where s.enabled && active[s.name] == nil {
      guard var due = nextRun(s.name), due <= now else { continue }
      if let window = s.catchupWindow {
        var steps = 0
        while steps < 100_000, let n = s.nextRun(after: due, since: launchedAt), n <= now { due = n; steps += 1 }
        if due < now.addingTimeInterval(-window) {
          droppedAt[s.name] = now
          notifier.debug("drop \(s.name): missed slots older than catchup_within")
          continue
        }
      }
      // More than one slot behind means the app was not running or the Mac slept through it.
      runNow(s.name, trigger: due < now.addingTimeInterval(-90) ? "catchup" : "schedule")
    }
  }

  func runNow(_ job: String, trigger: String = "manual") {
    guard active[job] == nil, let s = spec(job) else { return }
    let problems = problems(job)
    let fm = FileManager.default
    let id = Self.newRunID()
    let runDir = root.appending(path: "runs/\(job)")
    let stateDir = root.appending(path: "state/\(job)")
    let log = runDir.appending(path: "\(id).log").path
    let out = runDir.appending(path: "\(id).out.jsonl").path
    try? fm.createDirectory(at: runDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    fm.createFile(atPath: out, contents: nil)

    let env = environment(job: job, runID: id, trigger: trigger, stateDir: stateDir.path, out: out)
    let started = Date()
    do {
      guard problems.isEmpty else { throw SpecError(problems.joined(separator: "、")) }
      let pid = try spawnJob(SpawnRequest(command: s.expandedCommand, workingDirectory: stateDir.path,
                                          environment: env, logPath: log))
      let a = ActiveRun(runID: id, pid: pid, outPath: out)
      active[job] = a
      record(Record(event: "start", id: id, job: job, at: started.timeIntervalSince1970, trigger: trigger, pid: pid, log: log))
      a.source = watchExit(of: pid) { [weak self] code in self?.finish(job, code: code) }
      notifier.debug("start \(job) trigger=\(trigger) pid=\(pid)")
    } catch {
      try? "ccjobs: could not start: \(error)\n".write(toFile: log, atomically: true, encoding: .utf8)
      record(Record(event: "start", id: id, job: job, at: started.timeIntervalSince1970, trigger: trigger, log: log))
      record(Record(event: "end", id: id, job: job, at: Date().timeIntervalSince1970, status: "failed",
                    reason: "起動できない: \(error)"))
    }
  }

  private func environment(job: String, runID: String, trigger: String, stateDir: String, out: String) -> [String: String] {
    let home = NSHomeDirectory()
    let defaultPath = "~/.local/bin:~/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    let path = (registry.path ?? defaultPath).split(separator: ":").map { ($0 as NSString).expandingTildeInPath }
    return [
      "HOME": home,
      "USER": NSUserName(),
      "LOGNAME": NSUserName(),
      "TMPDIR": ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp",
      "LANG": "en_US.UTF-8",
      "PATH": path.joined(separator: ":"),
      "CCJOBS_CONTRACT": "1",
      "CCJOBS_JOB": job,
      "CCJOBS_RUN_ID": runID,
      "CCJOBS_TRIGGER": trigger,
      "CCJOBS_STATE_DIR": stateDir,
      "CCJOBS_OUTPUT": out,
    ]
  }

  private func finish(_ job: String, code: Int32) {
    guard let a = active.removeValue(forKey: job) else { return }
    a.source?.cancel()
    var rec = Record(event: "end", id: a.runID, job: job, at: Date().timeIntervalSince1970, exit: code)
    if let reason = a.stopReason {
      rec.status = "failed"
      rec.reason = reason == "timeout" ? "タイムアウト" : "アプリの終了で停止"
    } else {
      rec.status = code == 0 ? "ok" : code == 75 ? "skipped" : "failed"
    }
    let output = Self.readOutput(a.outPath)
    rec.summary = output.summary
    // noop only qualifies a success; a failed run that also said noop is still a failure.
    if rec.status == "ok", output.noop { rec.noop = true }
    rec.session_id = output.session?.id
    rec.session_name = output.session?.name
    rec.session_handoff = output.session?.handoff == true ? true : nil

    let previous = lastFinished(job)
    record(rec)
    notifier.debug("end \(job) exit=\(code) status=\(rec.status ?? "")")
    guard let run = runs[a.runID] else { return }
    if run.failed {
      let what = run.reason ?? "exit \(code)"
      notifier.post(job: job, runID: run.id, title: "✗ \(spec(job)?.displayTitle ?? job) 失敗（\(what)）",
                    body: run.summary ?? Self.lastLine(of: run.log))
    } else if run.status == .ok, previous?.failed == true {
      notifier.post(job: job, runID: run.id, title: "✓ \(spec(job)?.displayTitle ?? job) 復旧", body: run.summary ?? "")
    }
  }

  // Unknown types and malformed lines are ignored (contract: additive output types).
  private static func readOutput(_ path: String) -> (summary: String?, session: RunSession?, noop: Bool) {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return (nil, nil, false) }
    var summary: String?
    var session: RunSession?
    var noop = false
    for line in text.split(separator: "\n") {
      guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
      switch obj["type"] as? String {
      case "summary": summary = (obj["text"] as? String) ?? summary
      case "noop": noop = true
      case "session":
        // The last session wins, except that a hand-off is not overwritten by a later plain mention.
        guard let id = obj["id"] as? String else { break }
        let s = RunSession(id: id, name: obj["name"] as? String, handoff: obj["handoff"] as? Bool ?? false)
        if s.handoff || session?.handoff != true { session = s }
      default: break
      }
    }
    return (summary, session, noop)
  }

  func stop(_ job: String, reason: String) {
    guard let a = active[job], a.stopReason == nil else { return }
    a.stopReason = reason
    notifier.debug("stop \(job) (\(reason)): SIGTERM to group \(a.pid)")
    signalGroup(a.pid, SIGTERM)
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.killGrace) { [weak self] in
      guard self?.active[job]?.runID == a.runID else { return }
      self?.notifier.debug("stop \(job): still alive after \(Int(Self.killGrace))s; SIGKILL")
      signalGroup(a.pid, SIGKILL)
    }
  }

  // Timeouts count awake time only: systemUptime does not advance during sleep.
  private func stopOverdueRuns() {
    let uptime = ProcessInfo.processInfo.systemUptime
    for (job, a) in active where a.stopReason == nil {
      let limit = spec(job)?.timeoutSeconds ?? JobSpec.defaultTimeout
      if uptime - a.uptimeStart > limit { stop(job, reason: "timeout") }
    }
  }

  // MARK: Hand-off outcomes

  // `ccjobs report` drops one file per report into reports/; the app turns each into an outcome record.
  private func ingestReports() {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(at: reportsDir, includingPropertiesForKeys: nil) else { return }
    for file in files where file.pathExtension == "json" {
      let id = file.deletingPathExtension().lastPathComponent
      // The session may answer before the script that handed off has exited; wait for the run's end.
      if runs[id]?.running == true { continue }
      defer { try? fm.removeItem(at: file) }
      guard let run = runs[id] else {
        notifier.debug("report for unknown run \(id); dropped")
        continue
      }
      guard let data = try? Data(contentsOf: file),
            let r = try? JSONDecoder().decode(Report.self, from: data),
            let status = OutcomeStatus(rawValue: r.status), status != .missing
      else {
        notifier.debug("malformed report for \(id); dropped")
        continue
      }
      record(Record(event: "outcome", id: id, job: run.job, at: Date().timeIntervalSince1970, status: status.rawValue,
                    summary: r.summary))
      notifier.debug("outcome \(run.job) \(id) \(status.rawValue)")
      if status == .attention {
        notifier.post(job: run.job, runID: id, title: "⚠ \(spec(run.job)?.displayTitle ?? run.job) 要確認",
                      body: r.summary ?? "引き継いだセッションが確認を求めている")
      }
    }
  }

  // Only the latest hand-off of a job is chased: an older one is covered by the newer run's report.
  private func markMissingReports() {
    let now = Date()
    for s in jobs where s.enabled {
      guard let within = s.reportWindow, let run = lastActed(s.name), run.handedOff, run.outcome == nil,
            let end = run.end, now.timeIntervalSince(end) > within
      else { continue }
      record(Record(event: "outcome", id: run.id, job: s.name, at: now.timeIntervalSince1970, status: "missing"))
      notifier.post(job: s.name, runID: run.id, title: "⚠ \(s.displayTitle) 報告がない",
                    body: "引き継いでから \(s.reportWithin ?? "") 経っても、セッションから報告がない")
    }
  }

  // MARK: Login item

  func setLoginItem(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      notifier.debug("login item \(on ? "register" : "unregister") failed: \(error)")
    }
    loginItemEnabled = SMAppService.mainApp.status == .enabled
  }

  // MARK: History

  private func record(_ r: Record) {
    apply(r)
    guard var line = try? JSONEncoder().encode(r) else { return }
    line.append(UInt8(ascii: "\n"))
    if let h = try? FileHandle(forWritingTo: historyFile) {
      defer { try? h.close() }
      _ = try? h.seekToEnd()
      try? h.write(contentsOf: line)
    } else {
      try? line.write(to: historyFile)
    }
  }

  private func apply(_ r: Record) {
    let at = Date(timeIntervalSince1970: r.at)
    switch r.event {
    case "start":
      runs[r.id] = Run(id: r.id, job: r.job, start: at, trigger: r.trigger ?? "schedule", log: r.log ?? "", pid: r.pid)
    case "outcome":
      guard var run = runs[r.id], let status = OutcomeStatus(rawValue: r.status ?? "") else { return }
      run.outcome = Outcome(status: status, summary: r.summary, at: at)
      runs[r.id] = run
    case "end":
      guard var run = runs[r.id] else { return }
      run.end = at
      run.exit = r.exit
      run.status = RunStatus(rawValue: r.status ?? "") ?? ((r.exit ?? 1) == 0 ? .ok : .failed)
      run.reason = r.reason
      run.summary = r.summary
      run.session = r.session_id.map { RunSession(id: $0, name: r.session_name, handoff: r.session_handoff ?? false) }
      run.noop = r.noop ?? false
      runs[r.id] = run
    default:
      break
    }
  }

  private func loadHistory(closeStale: Bool = true) {
    guard let text = try? String(contentsOf: historyFile, encoding: .utf8) else { return }
    let dec = JSONDecoder()
    for line in text.split(separator: "\n") {
      if let r = try? dec.decode(Record.self, from: Data(line.utf8)) { apply(r) }
    }
    guard closeStale else { return }
    // A run without an end was cut off by an app crash or kill. If it is somehow still alive, nothing supervises
    // it (no timeout, no duplicate guard), so stop it. Either way, close it in the history.
    for run in runs.values where run.running {
      var reason = "中断（アプリが止まっていた）"
      if let pid = run.pid, isSameProcess(pid: pid, startedAt: run.start) {
        notifier.debug("orphan \(run.job) pid=\(pid); stopping its group")
        signalGroup(pid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.killGrace) { signalGroup(pid, SIGKILL) }
        reason = "前回のアプリから残っていたので停止"
      }
      record(Record(event: "end", id: run.id, job: run.job, at: Date().timeIntervalSince1970, status: "failed", reason: reason))
    }
  }

  private static func newRunID() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd'T'HHmmss"
    return "\(f.string(from: Date()))-\(UUID().uuidString.prefix(6))"
  }

  static func lastLine(of path: String) -> String {
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").last.map(String.init) ?? ""
  }
}

// A report file written by `ccjobs report`.
struct Report: Codable {
  var status: String
  var summary: String?
}
