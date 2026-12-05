import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  let store = Store()
  let ui = UIState()
  private var window: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    store.onOpen = { [weak self] job, run in self?.show(job: job, run: run) }
    store.start()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    store.stopAll { NSApp.reply(toApplicationShouldTerminate: true) }
    return .terminateLater
  }

  // Managed through AppKit rather than a SwiftUI Window scene so notification clicks can open it.
  func show(job: String? = nil, run: Run.ID? = nil) {
    if let job { ui.selectedJob = job }
    if let run { ui.selectedRun = run }
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640),
                       styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      w.title = "ccjobs"
      w.isReleasedWhenClosed = false
      w.contentView = NSHostingView(rootView: MainView(store: store, ui: ui))
      w.center()
      w.setFrameAutosaveName("main")
      window = w
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }
}

@main
struct CCJobsApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra {
      MenuContent(store: delegate.store) { job, run in delegate.show(job: job, run: run) }
    } label: {
      StatusLabel(store: delegate.store)
    }
    .menuBarExtraStyle(.window)
  }
}

// Command Line Tools ship without the SwiftUIMacros plugin, so @State cannot be used; view state lives here.
@Observable
final class UIState {
  var selectedJob: String?
  var selectedRun: Run.ID?
  var editor: EditorState?
}

// MARK: - Shared pieces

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
    Group {
      switch run?.status {
      case .running: ProgressView().controlSize(.small)
      case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
      case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary).help("スキップ")
      case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
      case nil: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
      }
    }
    .frame(width: 16)
  }
}

func formatDuration(_ d: TimeInterval?) -> String {
  guard let d else { return "-" }
  return d < 60 ? String(format: "%.1f 秒", d) : String(format: "%d 分 %d 秒", Int(d) / 60, Int(d) % 60)
}

func runResultText(_ r: Run) -> String {
  switch r.status {
  case .running: return "実行中"
  case .ok: return r.summary ?? "成功"
  case .skipped: return r.summary ?? "スキップ"
  case .failed: return r.reason ?? r.summary ?? "exit \(r.exit.map(String.init) ?? "?")"
  }
}

let triggerText = ["schedule": "定時", "catchup": "取り戻し", "manual": "手動"]

func nextText(_ d: Date?) -> String {
  guard let d else { return "-" }
  if d <= Date() { return "まもなく" }
  let sameDay = Calendar.current.isDateInToday(d)
  return d.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
}

// MARK: - Menu

struct MenuContent: View {
  let store: Store
  let open: (String?, Run.ID?) -> Void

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
      if let e = store.registryError {
        Label(e, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
      }
      ForEach(store.jobs) { s in
        MenuJobRow(store: store, spec: s, open: open)
      }
      Divider()
      Toggle("ログイン時に起動", isOn: Binding(get: { store.loginItemEnabled }, set: { store.setLoginItem($0) }))
        .toggleStyle(.checkbox)
      HStack {
        Button("ウィンドウを開く") { open(nil, nil) }
        Spacer()
        Button("終了") { NSApp.terminate(nil) }
      }
    }
    .padding(12)
    .frame(width: 380)
  }
}

struct MenuJobRow: View {
  let store: Store
  let spec: JobSpec
  let open: (String?, Run.ID?) -> Void

  var body: some View {
    let run = store.latest(spec.name)
    let _ = store.tick
    HStack(spacing: 8) {
      RunBadge(run: run)
      VStack(alignment: .leading, spacing: 2) {
        Text(spec.name).font(.system(.body, design: .monospaced))
          .foregroundStyle(spec.enabled ? .primary : .secondary)
        Group {
          if !store.problems(spec.name).isEmpty {
            Text("設定に問題がある").foregroundStyle(.orange)
          } else if !spec.enabled {
            Text("無効")
          } else if let run {
            Text(run.start, style: .relative) + Text(" 前・\(runResultText(run))・次 \(nextText(store.nextRun(spec.name)))")
          } else {
            Text("次 \(nextText(store.nextRun(spec.name)))")
          }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      Button { store.runNow(spec.name) } label: { Image(systemName: "play.fill") }
        .buttonStyle(.borderless).help("今すぐ実行").disabled(store.isActive(spec.name))
      Button { open(spec.name, run?.id) } label: { Image(systemName: "doc.text") }
        .buttonStyle(.borderless).help("開く")
    }
  }
}

// MARK: - Main window

struct MainView: View {
  let store: Store
  let ui: UIState

  var body: some View {
    NavigationSplitView {
      List(selection: Binding(get: { ui.selectedJob }, set: { ui.selectedJob = $0; ui.selectedRun = nil })) {
        ForEach(store.jobs) { s in
          SidebarRow(store: store, spec: s).tag(s.name)
        }
      }
      .safeAreaInset(edge: .bottom) {
        HStack {
          Button { ui.editor = EditorState(spec: nil) } label: { Label("ジョブを追加", systemImage: "plus") }
            .buttonStyle(.borderless)
          Spacer()
        }
        .padding(8)
      }
      .navigationSplitViewColumnWidth(min: 200, ideal: 240)
    } detail: {
      if let name = ui.selectedJob, let s = store.spec(name) {
        JobDetail(store: store, ui: ui, spec: s)
      } else {
        Text(store.registryError ?? "左からジョブを選ぶ").foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .sheet(isPresented: Binding(get: { ui.editor != nil }, set: { if !$0 { ui.editor = nil } })) {
      if let editor = ui.editor { EditorView(store: store, ui: ui, editor: editor) }
    }
    .frame(minWidth: 900, minHeight: 520)
  }
}

struct SidebarRow: View {
  let store: Store
  let spec: JobSpec
  var body: some View {
    let _ = store.tick
    HStack(spacing: 8) {
      RunBadge(run: store.latest(spec.name))
      VStack(alignment: .leading, spacing: 2) {
        Text(spec.name).font(.system(.body, design: .monospaced))
        Text(!store.problems(spec.name).isEmpty ? "設定に問題がある" : spec.enabled ? "次 \(nextText(store.nextRun(spec.name)))" : "無効")
          .font(.caption).foregroundStyle(store.problems(spec.name).isEmpty ? Color.secondary : .orange)
      }
    }
    .opacity(spec.enabled ? 1 : 0.6)
  }
}

struct JobDetail: View {
  let store: Store
  let ui: UIState
  let spec: JobSpec

  var body: some View {
    let _ = store.tick
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text(spec.name).font(.system(.title2, design: .monospaced))
        if let d = spec.description, !d.isEmpty { Text(d).foregroundStyle(.secondary) }
        Spacer()
        Toggle("有効", isOn: Binding(get: { spec.enabled }, set: { store.setEnabled(spec.name, $0) }))
        Button("今すぐ実行") { store.runNow(spec.name) }.disabled(store.isActive(spec.name))
        Button("停止") { store.stop(spec.name, reason: "manual") }.disabled(!store.isActive(spec.name))
        Button("編集") { ui.editor = EditorState(spec: spec) }
      }
      ForEach(store.problems(spec.name), id: \.self) { p in
        Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
      }
      Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
        GridRow { Text("スケジュール").foregroundStyle(.secondary); Text(spec.scheduleText) }
        GridRow { Text("次の実行").foregroundStyle(.secondary); Text(spec.enabled ? nextText(store.nextRun(spec.name)) : "無効") }
        GridRow { Text("タイムアウト").foregroundStyle(.secondary); Text(spec.timeout ?? "30m（既定）") }
        GridRow {
          Text("コマンド").foregroundStyle(.secondary)
          HStack {
            Text(spec.command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: spec.expandedCommand)]) } label: {
              Image(systemName: "folder")
            }.buttonStyle(.borderless).help("Finder で表示")
          }
        }
      }
      .font(.callout)
      Divider()
      HSplitView {
        RunTable(store: store, ui: ui, runs: store.runs(of: spec.name)).frame(minWidth: 380)
        Group {
          if let id = ui.selectedRun, let run = store.runs[id], run.job == spec.name {
            RunDetail(store: store, run: run)
          } else {
            Text("実行を選ぶ").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
        .frame(minWidth: 320)
      }
    }
    .padding(14)
  }
}

struct RunTable: View {
  let store: Store
  let ui: UIState
  let runs: [Run]

  var body: some View {
    Table(runs, selection: Binding(get: { ui.selectedRun }, set: { ui.selectedRun = $0 })) {
      TableColumn("") { RunBadge(run: $0) }.width(20)
      TableColumn("開始") { Text($0.start.formatted(date: .numeric, time: .standard)) }.width(min: 130, ideal: 150)
      TableColumn("契機") { Text(triggerText[$0.trigger] ?? $0.trigger) }.width(60)
      TableColumn("所要") { Text($0.running ? "実行中" : formatDuration($0.duration)) }.width(70)
      TableColumn("結果") { Text(runResultText($0)).lineLimit(1) }
    }
    .contextMenu(forSelectionType: Run.ID.self) { ids in
      Button("ログをエディタで開く") {
        for id in ids { if let log = store.runs[id]?.log { openText(log) } }
      }
    }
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
        Text(runResultText(run)).font(.headline).lineLimit(2)
      }
      HStack(spacing: 12) {
        Text(run.start.formatted(date: .numeric, time: .standard))
        Text(triggerText[run.trigger] ?? run.trigger)
        Text(run.running ? "実行中" : formatDuration(run.duration))
        if let exit = run.exit { Text("exit \(exit)") }
      }
      .font(.caption).foregroundStyle(.secondary)
      if let s = run.session {
        HStack {
          Image(systemName: "bubble.left.and.text.bubble.right")
          Text(s.name.map { "\($0)（\(s.id)）" } ?? s.id).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          Button("再開コマンドをコピー") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("claude --resume \(s.id)", forType: .string)
          }
        }
      }
      Divider()
      ScrollView {
        Text(text.isEmpty ? "(出力なし)" : text)
          .font(.system(.callout, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(10)
  }
}

// MARK: - Editor

@Observable
final class EditorState {
  let originalName: String?
  var name: String
  var command: String
  var useCron: Bool
  var cron: String
  var every: String
  var timeout: String
  var enabled: Bool
  var description: String

  init(spec: JobSpec?) {
    originalName = spec?.name
    name = spec?.name ?? ""
    command = spec?.command ?? ""
    useCron = spec?.schedule.every == nil
    cron = spec?.schedule.cron ?? ""
    every = spec?.schedule.every ?? ""
    timeout = spec?.timeout ?? ""
    enabled = spec?.enabled ?? true
    description = spec?.description ?? ""
  }

  var spec: JobSpec {
    JobSpec(name: name.trimmed, command: command.trimmed,
            schedule: useCron ? ScheduleSpec(cron: cron.trimmed) : ScheduleSpec(every: every.trimmed),
            timeout: timeout.trimmed.isEmpty ? nil : timeout.trimmed, enabled: enabled,
            description: description.trimmed.isEmpty ? nil : description.trimmed)
  }
}

struct EditorView: View {
  let store: Store
  let ui: UIState
  @Bindable var editor: EditorState

  var body: some View {
    let spec = editor.spec
    let problems = spec.problems(among: store.jobs.filter { $0.name != editor.originalName })
    VStack(alignment: .leading, spacing: 12) {
      Text(editor.originalName == nil ? "ジョブを追加" : "\(editor.originalName!) を編集").font(.headline)
      Form {
        TextField("名前", text: $editor.name)
        HStack {
          TextField("コマンド", text: $editor.command)
          Button("選択…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            if panel.runModal() == .OK, let url = panel.url {
              editor.command = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            }
          }
        }
        Picker("スケジュール", selection: $editor.useCron) {
          Text("cron").tag(true)
          Text("間隔").tag(false)
        }
        .pickerStyle(.segmented)
        if editor.useCron {
          TextField("cron 式", text: $editor.cron, prompt: Text("0,15,30,45 * * * *"))
        } else {
          TextField("間隔", text: $editor.every, prompt: Text("36h"))
        }
        TextField("タイムアウト", text: $editor.timeout, prompt: Text("30m（既定）"))
        Toggle("有効", isOn: $editor.enabled)
        TextField("説明", text: $editor.description)
      }
      SchedulePreview(spec: spec)
      ForEach(problems, id: \.self) { p in
        Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
      }
      HStack {
        if let original = editor.originalName {
          Button("削除", role: .destructive) {
            let alert = NSAlert()
            alert.messageText = "\(original) を削除する？"
            alert.informativeText = "登録簿から消える。スクリプト、状態、履歴は残る。"
            alert.addButton(withTitle: "削除")
            alert.addButton(withTitle: "キャンセル")
            if alert.runModal() == .alertFirstButtonReturn {
              store.delete(original)
              ui.selectedJob = nil
              ui.editor = nil
            }
          }
        }
        Spacer()
        Button("キャンセル") { ui.editor = nil }.keyboardShortcut(.cancelAction)
        Button("保存") {
          store.save(spec, replacing: editor.originalName)
          ui.selectedJob = spec.name
          ui.editor = nil
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!problems.isEmpty)
      }
    }
    .padding(18)
    .frame(width: 520)
  }
}

struct SchedulePreview: View {
  let spec: JobSpec
  var body: some View {
    let times: [Date] = {
      guard (try? spec.parsedSchedule()) != nil else { return [] }
      var out: [Date] = []
      var last: Date? = nil
      for _ in 0..<3 {
        guard let n = spec.nextRun(after: last ?? Date(), since: Date()) else { break }
        out.append(n)
        last = n
      }
      return out
    }()
    if !times.isEmpty {
      Text("次の実行: " + times.map { $0.formatted(date: .abbreviated, time: .shortened) }.joined(separator: "、"))
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}
