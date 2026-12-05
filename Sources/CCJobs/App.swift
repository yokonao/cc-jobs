import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  let store = Store()
  func applicationDidFinishLaunching(_ notification: Notification) { store.start() }
}

@main
struct CCJobsApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra {
      MenuContent(store: delegate.store)
    } label: {
      StatusLabel(store: delegate.store)
    }
    .menuBarExtraStyle(.window)

    Window("ccjobs 履歴", id: "history") {
      HistoryView(store: delegate.store)
    }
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
  @Environment(\.openWindow) private var openWindow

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
        JobRow(store: store, job: job)
      }
      Divider()
      HStack {
        Button("履歴") {
          NSApp.activate(ignoringOtherApps: true)
          openWindow(id: "history")
        }
        Button("フォルダ") { NSWorkspace.shared.open(store.root) }
        Button("テスト通知") {
          store.notifier.post(job: "test", title: "ccjobs test", body: "通知のテスト", log: store.history.path)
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
      Button {
        if let log = run?.log { NSWorkspace.shared.open(URL(fileURLWithPath: log)) }
      } label: { Image(systemName: "doc.text") }
        .buttonStyle(.borderless).help("最新のログを開く")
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
  private let selection = HistorySelection()

  var body: some View {
    Table(store.sortedRuns, selection: Binding(get: { selection.id }, set: { selection.id = $0 })) {
      TableColumn("") { RunBadge(run: $0) }.width(20)
      TableColumn("ジョブ") { Text($0.job).font(.system(.body, design: .monospaced)) }
      TableColumn("開始") { Text($0.start.formatted(date: .abbreviated, time: .standard)) }
      TableColumn("所要") { Text(formatDuration($0.duration)) }
      TableColumn("exit") { Text($0.exit.map(String.init) ?? "-") }.width(40)
    }
    .contextMenu(forSelectionType: Run.ID.self) { ids in
      Button("ログを開く") { open(ids) }
    } primaryAction: { ids in
      open(ids)
    }
    .frame(minWidth: 560, minHeight: 320)
  }

  private func open(_ ids: Set<Run.ID>) {
    for id in ids {
      if let log = store.runs[id]?.log { NSWorkspace.shared.open(URL(fileURLWithPath: log)) }
    }
  }
}
