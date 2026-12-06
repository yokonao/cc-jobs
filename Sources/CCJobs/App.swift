import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let store = Store()
  let ui = UIState()
  private var window: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    // A regular app in Info.plist (so launchers list it) that hides from the Dock until its window opens.
    NSApp.setActivationPolicy(.accessory)
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
      return snapshot(to: URL(fileURLWithPath: args[i + 1]), dark: args.contains("--dark"))
    }
    store.onOpen = { [weak self] job, run in self?.show(job: job, run: run) }
    store.start()
  }

  // Opening the app again from a launcher or Finder while it runs shows the window.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    show()
    return false
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    store.stopAll { NSApp.reply(toApplicationShouldTerminate: true) }
    return .terminateLater
  }

  func windowWillClose(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
  }

  // Managed through AppKit rather than a SwiftUI Window scene so notification clicks can open it.
  func show(job: String? = nil, run: Run.ID? = nil) {
    if let job { ui.selectedJob = job }
    if let run { ui.selectedRun = run }
    if ui.selectedJob == nil { ui.selectedJob = store.jobs.first?.name }
    if window == nil {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                       styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                       backing: .buffered, defer: false)
      w.title = "ccjobs"
      w.titlebarAppearsTransparent = true
      w.titleVisibility = .hidden
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.contentView = NSHostingView(rootView: MainView(store: store, ui: ui))
      w.center()
      w.setFrameAutosaveName("main")
      window = w
    }
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  // Renders the window and the editor to PNGs without scheduling anything, then quits. For checking the design.
  private func snapshot(to dir: URL, dark: Bool) {
    if dark { NSApp.appearance = NSAppearance(named: .darkAqua) }
    store.startReadOnly()
    ui.selectedJob = store.jobs.first { store.latest($0.name)?.status == .failed }?.name ?? store.jobs.first?.name
    ui.selectedRun = ui.selectedJob.flatMap { store.latest($0)?.id }
    show()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let suffix = dark ? "-dark" : ""
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      self.write(view: self.window?.contentView, to: dir.appending(path: "main\(suffix).png"))
      let menu = NSHostingView(rootView: MenuContent(store: self.store) { _, _ in })
      menu.frame = NSRect(origin: .zero, size: menu.fittingSize)
      self.write(view: menu, to: dir.appending(path: "menu\(suffix).png"))
      self.ui.editor = EditorState(spec: self.store.jobs.first)
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        self.write(view: self.window?.attachedSheet?.contentView, to: dir.appending(path: "editor\(suffix).png"))
        exit(0)
      }
    }
  }

  private func write(view: NSView?, to url: URL) {
    guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
  }
}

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
  var expandedGroups: Set<String> = []
}

// MARK: - Shared pieces

struct StatusLabel: View {
  let store: Store
  var body: some View {
    switch store.overall {
    case .ok: Image(systemName: "checkmark.circle")
    case .running: Image(systemName: "arrow.triangle.2.circlepath")
    case .attention: Image(systemName: "exclamationmark.circle.fill")
    case .failed: Image(systemName: "exclamationmark.octagon.fill")
    }
  }
}

struct RunBadge: View {
  let run: Run?
  var size: CGFloat = 14
  var body: some View {
    Group {
      switch run?.status {
      case .running: ProgressView().controlSize(.small).tint(Theme.clay)
      case .ok:
        if let run, run.handedOff {
          switch run.outcome?.status {
          case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
          case .attention: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.clay)
          case .missing: Image(systemName: "questionmark.circle.fill").foregroundStyle(Theme.clay)
          case nil: Image(systemName: "arrowshape.turn.up.right.circle.fill").foregroundStyle(Theme.clay)
          }
        } else if run?.noop == true {
          Image(systemName: "checkmark.circle").foregroundStyle(Theme.muted)
        } else {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
        }
      case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(Theme.muted)
      case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.fail)
      case nil: Image(systemName: "circle.dashed").foregroundStyle(Theme.muted)
      }
    }
    .font(.system(size: size))
    .frame(width: size + 4)
  }
}

func formatDuration(_ d: TimeInterval?) -> String {
  guard let d else { return "-" }
  return d < 60 ? String(format: "%.1f 秒", d) : String(format: "%d 分 %d 秒", Int(d) / 60, Int(d) % 60)
}

func runResultText(_ r: Run) -> String {
  switch r.status {
  case .running: return "実行中"
  case .ok:
    if r.handedOff, let o = r.outcome {
      switch o.status {
      case .done: return o.summary ?? "完了"
      case .attention: return o.summary ?? "要確認"
      case .missing: return "セッションから報告がない"
      }
    }
    return r.summary ?? (r.handedOff ? "セッションに引き継いだ" : r.noop ? "何もなし" : "成功")
  case .skipped: return r.summary ?? "スキップ"
  case .failed: return r.reason ?? r.summary ?? "exit \(r.exit.map(String.init) ?? "?")"
  }
}

let triggerText = ["schedule": "定時", "catchup": "取り戻し", "manual": "手動"]

func nextText(_ d: Date?) -> String {
  guard let d else { return "-" }
  if d <= Date() { return "まもなく" }
  let sameDay = Calendar.current.isDateInToday(d)
  return sameDay ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
}

func relativeText(_ d: Date) -> String {
  let s = Int(Date().timeIntervalSince(d))
  if s < 60 { return "\(max(s, 0)) 秒前" }
  if s < 3600 { return "\(s / 60) 分前" }
  if s < 86400 { return "\(s / 3600) 時間前" }
  return "\(s / 86400) 日前"
}

// MARK: - Menu

struct MenuContent: View {
  let store: Store
  let open: (String?, Run.ID?) -> Void

  var body: some View {
    let failed = store.jobs.filter { $0.enabled && store.lastFinished($0.name)?.failed == true }.count
    let attention = store.attentionCount
    let (label, color) = failed > 0 ? ("失敗 \(failed)", Theme.fail) : attention > 0 ? ("要確認 \(attention)", Theme.clay)
      : ("すべて正常", Theme.ok)
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
        Text("ccjobs").font(Theme.serif(18, .medium)).foregroundStyle(Theme.ink)
        Spacer()
        Text(label)
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(color)
          .padding(.horizontal, 8).padding(.vertical, 3)
          .background(color.opacity(0.13), in: Capsule())
      }
      if !store.notificationsAllowed {
        Banner(text: "通知がオフ。失敗しても知らせられない", action: "設定を開く") {
          NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        }
      }
      if let e = store.registryError { Banner(text: e) }
      VStack(spacing: 2) {
        ForEach(store.jobs) { s in MenuJobRow(store: store, spec: s, open: open) }
      }
      .card(padding: 6)
      HStack {
        Toggle("ログイン時に起動", isOn: Binding(get: { store.loginItemEnabled }, set: { store.setLoginItem($0) }))
          .toggleStyle(.checkbox).font(.system(size: 12)).foregroundStyle(Theme.muted)
        Spacer()
        Button("終了") { NSApp.terminate(nil) }.buttonStyle(SecondaryButtonStyle())
        Button("開く") { open(nil, nil) }.buttonStyle(PrimaryButtonStyle())
      }
    }
    .padding(14)
    .frame(width: 400)
    .background(Theme.canvas)
    .tint(Theme.clay)
  }
}

struct MenuJobRow: View {
  let store: Store
  let spec: JobSpec
  let open: (String?, Run.ID?) -> Void

  var body: some View {
    let run = store.latest(spec.name)
    let _ = store.tick
    HStack(spacing: 10) {
      RunBadge(run: store.badgeRun(spec.name))
      VStack(alignment: .leading, spacing: 1) {
        Text(spec.displayTitle).font(.system(size: 13, weight: .medium)).foregroundStyle(spec.enabled ? Theme.ink : Theme.muted)
          .lineLimit(1)
        Group {
          if !store.problems(spec.name).isEmpty {
            Text("設定に問題がある").foregroundStyle(Theme.clay)
          } else if !spec.enabled {
            Text("無効")
          } else if let run, run.failed || run.running {
            Text("\(relativeText(run.start))・\(runResultText(run))")
          } else if let acted = store.lastActed(spec.name) {
            Text("\(relativeText(acted.start))・\(runResultText(acted))")
              .foregroundStyle(acted.needsLook ? Theme.clay : Theme.muted)
          } else if let run {
            Text("動きなし（確認 \(relativeText(run.start))）")
          } else {
            Text("未実行")
          }
        }
        .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
      }
      Spacer()
      if spec.enabled, store.problems(spec.name).isEmpty {
        Text(nextText(store.nextRun(spec.name))).font(.system(size: 11)).foregroundStyle(Theme.muted)
      }
      Button { store.runNow(spec.name) } label: { Image(systemName: "play.fill").font(.system(size: 10)) }
        .buttonStyle(.borderless).foregroundStyle(Theme.clay).help("今すぐ実行").disabled(store.isActive(spec.name))
      Button { open(spec.name, run?.id) } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
        .buttonStyle(.borderless).foregroundStyle(Theme.muted).help("開く")
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
  }
}

struct Banner: View {
  let text: String
  var action: String?
  var perform: (() -> Void)?
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.clay)
      Text(text).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(2)
      Spacer()
      if let action, let perform { Button(action, action: perform).buttonStyle(SecondaryButtonStyle()) }
    }
    .padding(10)
    .background(Theme.clay.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}

// MARK: - Main window

struct MainView: View {
  let store: Store
  let ui: UIState

  var body: some View {
    HStack(spacing: 0) {
      Sidebar(store: store, ui: ui).frame(width: 260)
      Rectangle().fill(Theme.border).frame(width: 1)
      Group {
        if let name = ui.selectedJob, let s = store.spec(name) {
          JobDetail(store: store, ui: ui, spec: s)
        } else {
          VStack(spacing: 8) {
            Text("ジョブを選ぶ").font(Theme.serif(22)).foregroundStyle(Theme.ink)
            Text(store.registryError ?? "左の一覧から選ぶか、新しく追加する").foregroundStyle(Theme.muted)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .background(Theme.canvas)
    }
    .sheet(isPresented: Binding(get: { ui.editor != nil }, set: { if !$0 { ui.editor = nil } })) {
      if let editor = ui.editor { EditorView(store: store, ui: ui, editor: editor) }
    }
    .tint(Theme.clay)
    .frame(minWidth: 980, minHeight: 600)
    .ignoresSafeArea()
  }
}

struct Sidebar: View {
  let store: Store
  let ui: UIState

  var body: some View {
    let _ = store.tick
    let failed = store.jobs.filter { $0.enabled && store.lastFinished($0.name)?.failed == true }.count
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
        VStack(alignment: .leading, spacing: 0) {
          Text("ccjobs").font(Theme.serif(21, .medium)).foregroundStyle(Theme.ink)
          let attention = store.attentionCount
          Text("\(store.jobs.count) ジョブ" + (failed > 0 ? "・失敗 \(failed)" : attention > 0 ? "・要確認 \(attention)" : "・すべて正常"))
            .font(.system(size: 11)).foregroundStyle(failed > 0 ? Theme.fail : attention > 0 ? Theme.clay : Theme.muted)
        }
      }
      .padding(.horizontal, 18).padding(.top, 40).padding(.bottom, 18)

      Text("ジョブ").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
        .padding(.horizontal, 20).padding(.bottom, 6)
      ScrollView {
        VStack(spacing: 2) {
          ForEach(store.jobs) { s in
            SidebarRow(store: store, spec: s, selected: ui.selectedJob == s.name)
              .contentShape(Rectangle())
              .onTapGesture {
                ui.selectedJob = s.name
                ui.selectedRun = store.latest(s.name)?.id
              }
          }
        }
        .padding(.horizontal, 10)
      }
      Spacer(minLength: 0)
      Button { ui.editor = EditorState(spec: nil) } label: {
        Label("ジョブを追加", systemImage: "plus").font(.system(size: 13, weight: .medium))
      }
      .buttonStyle(.borderless).foregroundStyle(Theme.clay)
      .padding(18)
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Theme.sidebar)
  }
}

struct SidebarRow: View {
  let store: Store
  let spec: JobSpec
  let selected: Bool

  var body: some View {
    let hasProblem = !store.problems(spec.name).isEmpty
    HStack(spacing: 10) {
      RunBadge(run: store.badgeRun(spec.name))
      VStack(alignment: .leading, spacing: 1) {
        Text(spec.displayTitle).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(Theme.ink)
          .lineLimit(1)
        Text(hasProblem ? "設定に問題がある" : spec.enabled ? "次 \(nextText(store.nextRun(spec.name)))" : "無効")
          .font(.system(size: 11)).foregroundStyle(hasProblem ? Theme.clay : Theme.muted)
      }
      Spacer()
    }
    .padding(.horizontal, 10).padding(.vertical, 7)
    .background(selected ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? Theme.border : .clear))
    .opacity(spec.enabled ? 1 : 0.55)
  }
}

struct JobDetail: View {
  let store: Store
  let ui: UIState
  let spec: JobSpec

  var body: some View {
    let _ = store.tick
    let latest = store.latest(spec.name)
    let finished = store.lastFinished(spec.name)
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 10) {
            Text(spec.displayTitle).font(Theme.serif(28)).foregroundStyle(Theme.ink).lineLimit(1)
            StatusPill(run: latest)
          }
          HStack(spacing: 8) {
            if spec.title != nil { Chip(text: spec.name) }
            Text(spec.description ?? "説明なし").font(.system(size: 13)).foregroundStyle(Theme.muted)
          }
        }
        Spacer()
        Toggle("有効", isOn: Binding(get: { spec.enabled }, set: { store.setEnabled(spec.name, $0) }))
          .toggleStyle(.switch).controlSize(.small).font(.system(size: 12)).foregroundStyle(Theme.muted)
        if store.isActive(spec.name) {
          Button("停止") { store.stop(spec.name, reason: "manual") }.buttonStyle(SecondaryButtonStyle())
        }
        Button("編集") { ui.editor = EditorState(spec: spec) }.buttonStyle(SecondaryButtonStyle())
        Button { store.runNow(spec.name) } label: { Label("今すぐ実行", systemImage: "play.fill") }
          .buttonStyle(PrimaryButtonStyle()).disabled(store.isActive(spec.name))
      }
      .padding(.top, 22)

      ForEach(store.problems(spec.name), id: \.self) { Banner(text: $0) }

      HStack(spacing: 12) {
        StatCard(label: "スケジュール", value: spec.scheduleText)
        StatCard(label: "次の実行", value: spec.enabled ? nextText(store.nextRun(spec.name)) : "無効")
        StatCard(label: "最終確認",
                 value: finished.map { "\(relativeText($0.start))・\($0.failed ? "失敗" : $0.noop ? "何もなし" : "成功")" } ?? "-",
                 color: finished?.failed == true ? Theme.fail : nil)
        StatCard(label: "最後の動き", value: store.lastActed(spec.name).map { relativeText($0.start) } ?? "まだない",
                 detail: store.lastActed(spec.name).map(runResultText))
      }
      .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 6) {
        Image(systemName: "terminal").foregroundStyle(Theme.muted)
        Text(spec.command).font(Theme.mono).foregroundStyle(Theme.muted).textSelection(.enabled)
        Chip(text: "タイムアウト \(spec.timeout ?? "30m")")
        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: spec.expandedCommand)]) } label: {
          Image(systemName: "arrow.up.forward.square")
        }
        .buttonStyle(.borderless).foregroundStyle(Theme.muted).help("Finder で表示")
      }
      .font(.system(size: 12))

      HStack(alignment: .top, spacing: 16) {
        RunList(store: store, ui: ui, runs: store.runs(of: spec.name)).frame(width: 400)
        Group {
          if let id = ui.selectedRun, let run = store.runs[id], run.job == spec.name {
            RunDetail(store: store, run: run)
          } else {
            Text("実行を選ぶ").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity).card()
          }
        }
        .frame(maxWidth: .infinity)
      }
      .frame(maxHeight: .infinity)
    }
    .padding(.horizontal, 28).padding(.bottom, 24)
  }
}

struct StatCard: View {
  let label: String
  let value: String
  var color: Color?
  var detail: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
      Text(value).font(Theme.serif(17)).foregroundStyle(color ?? Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
      if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .card(padding: 14)
  }
}

struct RunList: View {
  let store: Store
  let ui: UIState
  let runs: [Run]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("実行履歴").font(Theme.serif(17, .medium)).foregroundStyle(Theme.ink)
        Spacer()
        Text("\(runs.count) 回").font(.system(size: 11)).foregroundStyle(Theme.muted)
      }
      .padding(.horizontal, 6)
      ScrollView {
        LazyVStack(spacing: 1) {
          ForEach(foldQuietRuns(runs)) { item in
            switch item {
            case .run(let r):
              row(r)
            case .quiet(let id, let rs):
              let expanded = ui.expandedGroups.contains(id)
              QuietGroupRow(runs: rs, expanded: expanded)
                .contentShape(Rectangle())
                .onTapGesture {
                  if expanded { ui.expandedGroups.remove(id) } else { ui.expandedGroups.insert(id) }
                }
              if expanded {
                ForEach(rs) { r in row(r).padding(.leading, 14) }
              }
            }
          }
        }
      }
    }
    .card(padding: 10)
  }

  private func row(_ r: Run) -> some View {
    RunRow(run: r, selected: ui.selectedRun == r.id)
      .contentShape(Rectangle())
      .onTapGesture { ui.selectedRun = r.id }
      .contextMenu { Button("ログをエディタで開く") { openText(r.log) } }
  }
}

enum RunItem: Identifiable {
  case run(Run)
  case quiet(id: String, runs: [Run])
  var id: String {
    switch self {
    case .run(let r): return r.id
    case .quiet(let id, _): return id
    }
  }
}

// Folds each stretch of two or more quiet runs (newest first) into one item. The group is keyed by its oldest
// run, which stays put as new quiet runs join at the top, so an expanded group stays expanded.
func foldQuietRuns(_ runs: [Run]) -> [RunItem] {
  var out: [RunItem] = []
  var bucket: [Run] = []
  func flush() {
    if bucket.count >= 2, let oldest = bucket.last {
      out.append(.quiet(id: "quiet-\(oldest.id)", runs: bucket))
    } else {
      out += bucket.map { .run($0) }
    }
    bucket = []
  }
  for r in runs {
    if r.quiet { bucket.append(r) } else { flush(); out.append(.run(r)) }
  }
  flush()
  return out
}

struct QuietGroupRow: View {
  let runs: [Run]
  let expanded: Bool
  var body: some View {
    let skipped = runs.filter { $0.status == .skipped }.count
    let span = [runs.last?.start, runs.first?.start].compactMap { $0 }
      .map { $0.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()) }
    HStack(spacing: 10) {
      Image(systemName: expanded ? "chevron.down" : "chevron.right")
        .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 16)
      Text("何もなし × \(runs.count)").font(.system(size: 12)).foregroundStyle(Theme.muted)
      if skipped > 0 { Chip(text: "うちスキップ \(skipped)") }
      Spacer()
      Text(span.joined(separator: "〜")).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
  }
}

struct RunRow: View {
  let run: Run
  let selected: Bool
  var body: some View {
    HStack(spacing: 10) {
      RunBadge(run: run, size: 12)
      Text(run.start.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second()))
        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.ink)
      Chip(text: triggerText[run.trigger] ?? run.trigger)
      Text(runResultText(run)).font(.system(size: 12))
        .foregroundStyle(run.failed ? Theme.fail : run.needsLook ? Theme.clay : Theme.muted).lineLimit(1)
      Spacer()
      Text(run.running ? "" : formatDuration(run.duration)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
    .opacity(run.quiet && !selected ? 0.7 : 1)
    .background(selected ? Theme.clay.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
  }
}

struct RunDetail: View {
  let store: Store
  let run: Run

  var body: some View {
    let _ = store.tick
    let text = (try? String(contentsOfFile: run.log, encoding: .utf8)) ?? "(ログがない)"
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        StatusPill(run: run)
        Text(runResultText(run)).font(Theme.serif(18)).foregroundStyle(Theme.ink).lineLimit(2)
      }
      HStack(spacing: 8) {
        Chip(text: triggerText[run.trigger] ?? run.trigger)
        Text(run.start.formatted(date: .abbreviated, time: .standard))
        Text("・\(run.running ? "実行中" : formatDuration(run.duration))")
        if let exit = run.exit { Text("・exit \(exit)") }
      }
      .font(.system(size: 12)).foregroundStyle(Theme.muted)
      if let s = run.session {
        HStack(spacing: 8) {
          Image(systemName: "bubble.left.and.text.bubble.right.fill").foregroundStyle(Theme.clay)
          VStack(alignment: .leading, spacing: 1) {
            Text((s.handoff ? "引き継ぎ先: " : "関わったセッション: ") + (s.name ?? "Claude セッション"))
              .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
            Text(s.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled)
          }
          Spacer()
          Button("再開コマンドをコピー") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("claude --resume \(s.id)", forType: .string)
          }
          .buttonStyle(SecondaryButtonStyle())
        }
        .padding(10)
        .background(Theme.clay.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
      if run.handedOff {
        HStack(spacing: 8) {
          Image(systemName: run.outcome == nil ? "hourglass" : "text.bubble").foregroundStyle(Theme.muted)
          Text(run.outcome.map { "\($0.at.formatted(date: .abbreviated, time: .shortened)) に報告: " + ($0.summary ?? "(要約なし)") }
            ?? "セッションからの報告を待っている")
            .font(.system(size: 12)).foregroundStyle(Theme.ink).textSelection(.enabled)
        }
      }
      ScrollView {
        Text(text.isEmpty ? "(出力なし)" : text)
          .font(Theme.mono).foregroundStyle(Theme.ink)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
      }
      .background(Theme.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .card()
  }
}

// MARK: - Editor

@Observable
final class EditorState {
  let originalName: String?
  var name: String
  var title: String
  var command: String
  var useCron: Bool
  var cron: String
  var every: String
  // Hand-edited in jobs.json only; kept so saving from the editor does not drop them.
  let skipDates: String?
  let catchupWithin: String?
  let reportWithin: String?
  var timeout: String
  var enabled: Bool
  var description: String

  init(spec: JobSpec?) {
    originalName = spec?.name
    name = spec?.name ?? ""
    title = spec?.title ?? ""
    command = spec?.command ?? ""
    useCron = spec?.schedule.every == nil
    cron = spec?.schedule.cron ?? ""
    every = spec?.schedule.every ?? ""
    skipDates = spec?.schedule.skipDates
    catchupWithin = spec?.schedule.catchupWithin
    reportWithin = spec?.reportWithin
    timeout = spec?.timeout ?? ""
    enabled = spec?.enabled ?? true
    description = spec?.description ?? ""
  }

  var spec: JobSpec {
    JobSpec(name: name.trimmed, title: title.trimmed.isEmpty ? nil : title.trimmed, command: command.trimmed,
            schedule: useCron
              ? ScheduleSpec(cron: cron.trimmed, skipDates: skipDates, catchupWithin: catchupWithin)
              : ScheduleSpec(every: every.trimmed, skipDates: skipDates, catchupWithin: catchupWithin),
            timeout: timeout.trimmed.isEmpty ? nil : timeout.trimmed, enabled: enabled,
            description: description.trimmed.isEmpty ? nil : description.trimmed, reportWithin: reportWithin)
  }
}

struct EditorView: View {
  let store: Store
  let ui: UIState
  @Bindable var editor: EditorState

  var body: some View {
    let spec = editor.spec
    let problems = spec.problems(among: store.jobs.filter { $0.name != editor.originalName })
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text(editor.originalName == nil ? "ジョブを追加" : spec.displayTitle).font(Theme.serif(24)).foregroundStyle(Theme.ink)
        Text("いつ・どう動かすかをここで決める。何をするかはスクリプトに書く。")
          .font(.system(size: 12)).foregroundStyle(Theme.muted)
      }
      VStack(alignment: .leading, spacing: 12) {
        Field(label: "表示名") { TextField("", text: $editor.title, prompt: Text("何かの確認")) }
        Field(label: "ID（履歴と状態ディレクトリの名前。変えると別のジョブになる）") {
          TextField("", text: $editor.name, prompt: Text("check-something")).font(Theme.mono)
        }
        Field(label: "コマンド") {
          HStack {
            TextField("", text: $editor.command, prompt: Text("~/.ccjobs/jobs/check-something.sh"))
            Button("選択…") {
              let panel = NSOpenPanel()
              panel.canChooseDirectories = false
              if panel.runModal() == .OK, let url = panel.url {
                editor.command = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
              }
            }
            .buttonStyle(SecondaryButtonStyle())
          }
        }
        Field(label: "スケジュール") {
          VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: $editor.useCron) {
              Text("cron").tag(true)
              Text("間隔").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 160)
            if editor.useCron {
              TextField("", text: $editor.cron, prompt: Text("0,15,30,45 * * * *")).font(Theme.mono)
            } else {
              TextField("", text: $editor.every, prompt: Text("36h")).font(Theme.mono)
            }
            SchedulePreview(spec: spec)
          }
        }
        HStack(alignment: .top, spacing: 16) {
          Field(label: "タイムアウト") { TextField("", text: $editor.timeout, prompt: Text("30m")) }
          Field(label: "有効") { Toggle("", isOn: $editor.enabled).toggleStyle(.switch).labelsHidden() }.frame(width: 80)
        }
        Field(label: "説明") { TextField("", text: $editor.description, prompt: Text("何のためのジョブか")) }
      }
      .textFieldStyle(.roundedBorder)
      .card()
      ForEach(problems, id: \.self) { Banner(text: $0) }
      HStack {
        if let original = editor.originalName {
          Button("削除") {
            let alert = NSAlert()
            alert.messageText = "\(spec.displayTitle) を削除する？"
            alert.informativeText = "登録簿から消える。スクリプト、状態、履歴は残る。"
            alert.addButton(withTitle: "削除")
            alert.addButton(withTitle: "キャンセル")
            if alert.runModal() == .alertFirstButtonReturn {
              store.delete(original)
              ui.selectedJob = nil
              ui.editor = nil
            }
          }
          .buttonStyle(.borderless).foregroundStyle(Theme.fail)
        }
        Spacer()
        Button("キャンセル") { ui.editor = nil }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
        Button("保存") {
          store.save(spec, replacing: editor.originalName)
          ui.selectedJob = spec.name
          ui.editor = nil
        }
        .buttonStyle(PrimaryButtonStyle())
        .keyboardShortcut(.defaultAction)
        .disabled(!problems.isEmpty)
      }
    }
    .padding(24)
    .frame(width: 560)
    .background(Theme.canvas)
    .tint(Theme.clay)
  }
}

struct Field<Content: View>: View {
  let label: String
  @ViewBuilder let content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct SchedulePreview: View {
  let spec: JobSpec
  var body: some View {
    let times: [Date] = {
      guard (try? spec.parsedSchedule()) != nil else { return [] }
      var out: [Date] = []
      var last = Date()
      for _ in 0..<3 {
        guard let n = spec.nextRun(after: last, since: Date()) else { break }
        out.append(n)
        last = n
      }
      return out
    }()
    if !times.isEmpty {
      Text("次の実行: " + times.map { $0.formatted(date: .abbreviated, time: .shortened) }.joined(separator: "、"))
        .font(.system(size: 11)).foregroundStyle(Theme.muted)
    }
  }
}
