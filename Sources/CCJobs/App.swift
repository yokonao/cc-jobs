import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  let store = Store()
  let selection = HistorySelection()
  private var historyWindow: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    store.onOpenRun = { [weak self] id in self?.showHistory(select: id) }
    store.start()
  }

  // Managed through AppKit rather than a SwiftUI Window scene so notification clicks can open it.
  func showHistory(select id: Run.ID? = nil) {
    if let id { selection.id = id }
    if historyWindow == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 520),
                       styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      w.title = "ccjobs"
      w.isReleasedWhenClosed = false
      w.contentView = NSHostingView(rootView: HistoryView(store: store, selection: selection))
      w.center()
      w.setFrameAutosaveName("history")
      historyWindow = w
    }
    NSApp.activate(ignoringOtherApps: true)
    historyWindow?.makeKeyAndOrderFront(nil)
  }
}

@main
struct CCJobsApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra {
      MenuContent(store: delegate.store) { delegate.showHistory(select: $0) }
    } label: {
      StatusLabel(store: delegate.store)
    }
    .menuBarExtraStyle(.window)
  }
}

struct StatusLabel: View {
  let store: Store
  var body: some View {
    switch store.overall {
    case .ok: Image(systemName: "checkmark.circle")
    case .running: Image(systemName: "arrow.triangle.2.circlepath")
    case .failed: Image(systemName: "exclamationmark.octagon.fill")
    }
  }
}

struct RunBadge: View {
  let run: Run?
  var body: some View {
    if let run, run.running {
      ProgressView().controlSize(.small).frame(width: 16)
    } else if let run {
      Image(systemName: run.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
        .foregroundStyle(run.failed ? .red : .green).frame(width: 16)
    } else {
      Image(systemName: "circle.dashed").foregroundStyle(.secondary).frame(width: 16)
    }
  }
}

func formatDuration(_ d: TimeInterval?) -> String {
  guard let d else { return "実行中" }
  return d < 60 ? String(format: "%.1f 秒", d) : String(format: "%d 分 %d 秒", Int(d) / 60, Int(d) % 60)
}

struct MenuContent: View {
  let store: Store
  let open: (Run.ID?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("ccjobs").font(.headline)
      if !store.notificationsAllowed {
        HStack {
          Image(systemName: "bell.slash.fill").foregroundStyle(.orange)
          Text("通知がオフ。失敗しても知らせられない").font(.caption)
          Spacer()
          Button("設定を開く") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
          }
        }
      }
      if store.jobs.isEmpty {
        Text("\(store.root.path)/jobs にジョブがない").foregroundStyle(.secondary)
      }
      ForEach(store.jobs, id: \.self) { job in
        JobRow(store: store, job: job, open: open)
      }
      Divider()
      HStack {
        Button("履歴") { open(nil) }
        Button("テスト通知") {
          store.notifier.post(job: "test", runID: store.sortedRuns.first?.id, title: "ccjobs test", body: "クリックで最新の実行を開く")
        }
        Spacer()
        Button("終了") { NSApp.terminate(nil) }
      }
    }
    .padding(12)
    .frame(width: 360)
  }
}

struct JobRow: View {
  let store: Store
  let job: String
  let open: (Run.ID?) -> Void

  var body: some View {
    let run = store.latest(job)
    HStack(spacing: 8) {
      RunBadge(run: run)
      VStack(alignment: .leading, spacing: 2) {
        Text(job).font(.system(.body, design: .monospaced))
        if let run {
          HStack(spacing: 4) {
            Text(run.start, style: .relative) + Text(" 前")
            Text("・\(formatDuration(run.duration))")
            if let exit = run.exit, exit != 0 { Text("・exit \(exit)").foregroundStyle(.red) }
          }
          .font(.caption).foregroundStyle(.secondary)
        } else {
          Text("未実行").font(.caption).foregroundStyle(.secondary)
        }
      }
      Spacer()
      Button { store.runNow(job) } label: { Image(systemName: "play.fill") }
        .buttonStyle(.borderless).help("今すぐ実行")
        .disabled(run?.running == true)
      Button { open(run?.id) } label: { Image(systemName: "doc.text") }
        .buttonStyle(.borderless).help("最新の実行を開く")
        .disabled(run == nil)
    }
  }
}

// Command Line Tools ship without the SwiftUIMacros plugin, so @State cannot be used; selection lives here instead.
@Observable
final class HistorySelection {
  var id: Run.ID?
}

struct HistoryView: View {
  let store: Store
  let selection: HistorySelection

  var body: some View {
    HSplitView {
      Table(store.sortedRuns, selection: Binding(get: { selection.id }, set: { selection.id = $0 })) {
        TableColumn("") { RunBadge(run: $0) }.width(20)
        TableColumn("ジョブ") { Text($0.job).font(.system(.body, design: .monospaced)) }
        TableColumn("開始") { Text($0.start.formatted(date: .numeric, time: .standard)) }
        TableColumn("所要") { Text(formatDuration($0.duration)) }.width(70)
      }
      .contextMenu(forSelectionType: Run.ID.self) { ids in
        Button("エディタで開く") {
          for id in ids { if let log = store.runs[id]?.log { openText(log) } }
        }
      }
      .frame(minWidth: 380)

      Group {
        if let id = selection.id, let run = store.runs[id] {
          RunDetail(store: store, run: run)
        } else {
          Text("左から実行を選ぶ").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(minWidth: 360)
    }
    .frame(minWidth: 760, minHeight: 380)
  }
}

struct RunDetail: View {
  let store: Store
  let run: Run

  var body: some View {
    let _ = store.tick
    let text = (try? String(contentsOfFile: run.log, encoding: .utf8)) ?? "(ログがない)"
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        RunBadge(run: run)
        Text(run.job).font(.system(.title3, design: .monospaced))
        Spacer()
        Button("再実行") { store.runNow(run.job) }.disabled(store.latest(run.job)?.running == true)
      }
      HStack(spacing: 12) {
        Text(run.start.formatted(date: .numeric, time: .standard))
        Text(formatDuration(run.duration))
        if let exit = run.exit { Text("exit \(exit)").foregroundStyle(exit == 0 ? Color.secondary : .red) }
      }
      .font(.caption).foregroundStyle(.secondary)
      Divider()
      ScrollView {
        Text(text.isEmpty ? "(出力なし)" : text)
          .font(.system(.callout, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(12)
  }
}
