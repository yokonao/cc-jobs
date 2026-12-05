import AppKit
import UniformTypeIdentifiers

// Opens with the default plain-text editor, since .jsonl and .log may have no or an unexpected default app.
func openText(_ path: String) {
  let url = URL(fileURLWithPath: path)
  guard let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) else {
    NSWorkspace.shared.activateFileViewerSelecting([url])
    return
  }
  NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
}
