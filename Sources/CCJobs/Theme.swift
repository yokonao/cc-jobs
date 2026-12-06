import AppKit
import SwiftUI

// Warm, paper-like palette with a clay accent; every color has a dark-mode pair.
enum Theme {
  static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                     blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    })
  }

  static let canvas = dynamic(0xFAF9F5, 0x262624)
  static let sidebar = dynamic(0xF0EEE6, 0x1F1E1D)
  static let card = dynamic(0xFFFFFF, 0x30302E)
  static let well = dynamic(0xF5F4EE, 0x1F1E1D)
  static let border = dynamic(0xE6E3D8, 0x3E3E3A)
  static let ink = dynamic(0x141413, 0xF5F4EE)
  static let muted = dynamic(0x73726C, 0xA8A59C)
  static let clay = dynamic(0xD97757, 0xE08A6D)
  static let ok = dynamic(0x4F8A5C, 0x82BC8D)
  static let fail = dynamic(0xBD4B41, 0xE5806F)

  static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .serif)
  }
  static let mono = Font.system(size: 12, design: .monospaced)
}

struct CardModifier: ViewModifier {
  var padding: CGFloat = 16
  func body(content: Content) -> some View {
    content
      .padding(padding)
      .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border))
  }
}

extension View {
  func card(padding: CGFloat = 16) -> some View { modifier(CardModifier(padding: padding)) }
}

struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(.white)
      .padding(.horizontal, 14).padding(.vertical, 7)
      .background(Theme.clay.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
      .opacity(enabled ? 1 : 0.45)
  }
}

struct SecondaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13))
      .foregroundStyle(Theme.ink)
      .padding(.horizontal, 12).padding(.vertical, 6)
      .background(Theme.card.opacity(configuration.isPressed ? 0.6 : 1), in: Capsule())
      .overlay(Capsule().strokeBorder(Theme.border))
      .opacity(enabled ? 1 : 0.45)
  }
}

struct StatusPill: View {
  let run: Run?
  var body: some View {
    let (text, color): (String, Color) = {
      switch run?.status {
      case .running: return ("実行中", Theme.clay)
      case .ok:
        if let run, run.handedOff {
          switch run.outcome?.status {
          case .done: return ("完了", Theme.ok)
          case .attention: return ("要確認", Theme.clay)
          case .missing: return ("報告なし", Theme.clay)
          case nil: return ("引き継ぎ", Theme.clay)
          }
        }
        return run?.noop == true ? ("何もなし", Theme.muted) : ("成功", Theme.ok)
      case .skipped: return ("スキップ", Theme.muted)
      case .failed: return ("失敗", Theme.fail)
      case nil: return ("未実行", Theme.muted)
      }
    }()
    Text(text)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 8).padding(.vertical, 3)
      .background(color.opacity(0.13), in: Capsule())
  }
}

struct Chip: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.system(size: 10, weight: .medium))
      .foregroundStyle(Theme.muted)
      .padding(.horizontal, 6).padding(.vertical, 2)
      .background(Theme.well, in: Capsule())
  }
}
