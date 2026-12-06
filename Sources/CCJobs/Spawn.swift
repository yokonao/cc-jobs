import Darwin
import Foundation

struct SpawnRequest {
  let command: String
  let workingDirectory: String
  let environment: [String: String]
  let logPath: String
}

// Starts the script in its own process group with stdin from /dev/null and stdout+stderr appended to the log.
// No other descriptor of the app leaks into it (POSIX_SPAWN_CLOEXEC_DEFAULT).
func spawnJob(_ r: SpawnRequest) throws -> pid_t {
  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
  posix_spawn_file_actions_addopen(&actions, 1, r.logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
  posix_spawn_file_actions_adddup2(&actions, 1, 2)
  posix_spawn_file_actions_addchdir_np(&actions, r.workingDirectory)

  var attr: posix_spawnattr_t?
  posix_spawnattr_init(&attr)
  defer { posix_spawnattr_destroy(&attr) }
  posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
  posix_spawnattr_setpgroup(&attr, 0)

  let argv: [UnsafeMutablePointer<CChar>?] = [strdup(r.command), nil]
  let envp: [UnsafeMutablePointer<CChar>?] = r.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
  defer { (argv + envp).forEach { free($0) } }

  var pid: pid_t = 0
  let rc = posix_spawn(&pid, r.command, &actions, &attr, argv, envp)
  guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EIO) }
  return pid
}

// Calls `onExit` once on the main queue with the exit code; a signal death maps to 128 + signal, as in shells.
func watchExit(of pid: pid_t, onExit: @escaping (Int32) -> Void) -> DispatchSourceProcess {
  var done = false
  let reap = {
    guard !done else { return }
    var status: Int32 = 0
    guard waitpid(pid, &status, WNOHANG) == pid else { return }
    done = true
    let signal = status & 0x7f
    onExit(signal == 0 ? (status >> 8) & 0xff : 128 + signal)
  }
  let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
  source.setEventHandler(handler: reap)
  source.resume()
  // The exit event can arrive before the process is reapable, and it fires only once, so keep checking.
  func poll() {
    reap()
    if !done { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: poll) }
  }
  DispatchQueue.main.async(execute: poll)
  return source
}

// Signals the whole process group, so children of the script stop too.
func signalGroup(_ pid: pid_t, _ sig: Int32) {
  kill(-pid, sig)
}

// Whether `pid` is still the process we started at `startedAt`, not a later process that reused the pid.
func isSameProcess(pid: pid_t, startedAt: Date) -> Bool {
  var info = proc_bsdinfo()
  let size = Int32(MemoryLayout<proc_bsdinfo>.size)
  guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
  let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
  return abs(start.timeIntervalSince(startedAt)) < 2
}
