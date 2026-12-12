import Foundation

// Subcommands run and exit here, before any app machinery starts; anything else launches the menu bar app.
@main
enum Main {
  static func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "report" { exit(report(Array(args.dropFirst()))) }
    CCJobsApp.main()
  }

  static let usage = """
    usage: ccjobs report <run-id> done|attention [summary]
      done       the handed-off work is finished; nothing for a person to do
      attention  a person should look; the summary says what at
    """

  // The interface for a session to report on a run that handed off to it (docs/contract.md).
  static func report(_ args: [String]) -> Int32 {
    guard args.count >= 2, let status = OutcomeStatus(rawValue: args[1]), status != .missing else {
      FileHandle.standardError.write(Data((usage + "\n").utf8))
      return 64
    }
    let id = args[0]
    guard id.range(of: #"^[A-Za-z0-9-]+$"#, options: .regularExpression) != nil else {
      FileHandle.standardError.write(Data("ccjobs: not a run id: \(id)\n".utf8))
      return 64
    }
    let root = URL(fileURLWithPath: (((CFPreferencesCopyAppValue("root" as CFString, "com.yokonao.cc-jobs" as CFString)
      as? String) ?? "~/.ccjobs") as NSString).expandingTildeInPath)
    let history = (try? String(contentsOf: root.appending(path: "history.jsonl"), encoding: .utf8)) ?? ""
    guard history.contains("\"id\":\"\(id)\"") else {
      FileHandle.standardError.write(Data("ccjobs: no run \(id) in \(root.path)\n".utf8))
      return 65
    }
    let summary = args.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    let dir = root.appending(path: "reports")
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(Report(status: status.rawValue, summary: summary.isEmpty ? nil : summary))
      // Not .atomic: its intermediate file lives outside reports/, which a sandbox may forbid; .tmp keeps ingest away.
      let dest = dir.appending(path: "\(id).json")
      let tmp = dir.appending(path: "\(id).json.tmp")
      try data.write(to: tmp)
      guard rename(tmp.path, dest.path) == 0 else {
        let err = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        try? FileManager.default.removeItem(at: tmp)
        throw err
      }
    } catch {
      FileHandle.standardError.write(Data("ccjobs: could not write the report: \(error)\n".utf8))
      return 74
    }
    print("reported \(status.rawValue) for \(id)")
    return 0
  }
}
