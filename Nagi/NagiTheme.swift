import SwiftUI
import Observation
import UIKit

enum NagiCanvasMode: String, CaseIterable, Identifiable {
    case light, dark, system
    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    var title: String {
        switch self {
        case .light: "日间纸感"
        case .dark: "夜间柔炭"
        case .system: "跟随系统"
        }
    }
}

enum NagiMood: String, CaseIterable, Identifiable {
    case coral, amber, sage, blue
    var id: String { rawValue }

    var title: String {
        switch self {
        case .coral: "珊瑚 · 轻快"
        case .amber: "琥珀 · 灵感"
        case .sage: "鼠尾草 · 秩序"
        case .blue: "暮云蓝 · 专注"
        }
    }

    var shortName: String {
        switch self {
        case .coral: "珊瑚"
        case .amber: "琥珀"
        case .sage: "鼠尾草"
        case .blue: "暮云蓝"
        }
    }

    var accent: Color {
        switch self {
        case .coral:
            Color.adaptive(light: UIColor(red: 0.878, green: 0.369, blue: 0.475, alpha: 1),
                           dark: UIColor(red: 1, green: 0.52, blue: 0.63, alpha: 1))
        case .amber:
            Color.adaptive(light: UIColor(red: 0.898, green: 0.584, blue: 0.141, alpha: 1),
                           dark: UIColor(red: 0.961, green: 0.690, blue: 0.255, alpha: 1))
        case .sage:
            Color.adaptive(light: UIColor(red: 0.180, green: 0.522, blue: 0.384, alpha: 1),
                           dark: UIColor(red: 0.345, green: 0.725, blue: 0.553, alpha: 1))
        case .blue:
            Color.adaptive(light: UIColor(red: 0.275, green: 0.451, blue: 0.659, alpha: 1),
                           dark: UIColor(red: 0.435, green: 0.639, blue: 0.863, alpha: 1))
        }
    }

    var softGradient: LinearGradient {
        let (lightTop, lightBottom, darkTop, darkBottom): (UIColor, UIColor, UIColor, UIColor) = switch self {
        case .coral:
            (UIColor(red: 1, green: 0.922, blue: 0.941, alpha: 1),
             UIColor(red: 0.980, green: 0.824, blue: 0.863, alpha: 1),
             UIColor(red: 1, green: 0.52, blue: 0.63, alpha: 0.22),
             UIColor(red: 0.878, green: 0.369, blue: 0.475, alpha: 0.10))
        case .amber:
            (UIColor(red: 1, green: 0.961, blue: 0.859, alpha: 1),
             UIColor(red: 0.992, green: 0.906, blue: 0.698, alpha: 1),
             UIColor(red: 0.961, green: 0.690, blue: 0.255, alpha: 0.20),
             UIColor(red: 0.851, green: 0.510, blue: 0.094, alpha: 0.10))
        case .sage:
            (UIColor(red: 0.906, green: 0.961, blue: 0.933, alpha: 1),
             UIColor(red: 0.812, green: 0.918, blue: 0.851, alpha: 1),
             UIColor(red: 0.345, green: 0.725, blue: 0.553, alpha: 0.20),
             UIColor(red: 0.180, green: 0.522, blue: 0.384, alpha: 0.10))
        case .blue:
            (UIColor(red: 0.918, green: 0.945, blue: 0.980, alpha: 1),
             UIColor(red: 0.831, green: 0.890, blue: 0.961, alpha: 1),
             UIColor(red: 0.435, green: 0.639, blue: 0.863, alpha: 0.20),
             UIColor(red: 0.275, green: 0.451, blue: 0.659, alpha: 0.10))
        }
        return LinearGradient(
            colors: [
                Color.adaptive(light: lightTop, dark: darkTop),
                Color.adaptive(light: lightBottom, dark: darkBottom)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var pillBackground: Color {
        switch self {
        case .coral:
            Color.adaptive(light: UIColor(red: 0.992, green: 0.906, blue: 0.925, alpha: 1),
                           dark: UIColor(red: 1, green: 0.52, blue: 0.63, alpha: 0.18))
        case .amber:
            Color.adaptive(light: UIColor(red: 0.996, green: 0.953, blue: 0.780, alpha: 1),
                           dark: UIColor(red: 0.961, green: 0.690, blue: 0.255, alpha: 0.18))
        case .sage:
            Color.adaptive(light: UIColor(red: 0.875, green: 0.953, blue: 0.910, alpha: 1),
                           dark: UIColor(red: 0.345, green: 0.725, blue: 0.553, alpha: 0.18))
        case .blue:
            Color.adaptive(light: UIColor(red: 0.894, green: 0.933, blue: 0.976, alpha: 1),
                           dark: UIColor(red: 0.435, green: 0.639, blue: 0.863, alpha: 0.18))
        }
    }

    var ambientGlow: Color {
        switch self {
        case .coral:
            Color.adaptive(light: UIColor(red: 0.878, green: 0.369, blue: 0.475, alpha: 0.14),
                           dark: UIColor(red: 1, green: 0.52, blue: 0.63, alpha: 0.20))
        case .amber:
            Color.adaptive(light: UIColor(red: 0.898, green: 0.584, blue: 0.141, alpha: 0.16),
                           dark: UIColor(red: 0.961, green: 0.690, blue: 0.255, alpha: 0.20))
        case .sage:
            Color.adaptive(light: UIColor(red: 0.180, green: 0.522, blue: 0.384, alpha: 0.16),
                           dark: UIColor(red: 0.345, green: 0.725, blue: 0.553, alpha: 0.20))
        case .blue:
            Color.adaptive(light: UIColor(red: 0.275, green: 0.451, blue: 0.659, alpha: 0.16),
                           dark: UIColor(red: 0.435, green: 0.639, blue: 0.863, alpha: 0.20))
        }
    }
}

@MainActor
@Observable
final class NagiTheme {
    private let defaults: UserDefaults
    var canvasMode: NagiCanvasMode {
        didSet { defaults.set(canvasMode.rawValue, forKey: "nagi.canvasMode") }
    }
    var mood: NagiMood {
        didSet { defaults.set(mood.rawValue, forKey: "nagi.mood") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        canvasMode = defaults.string(forKey: "nagi.canvasMode").flatMap(NagiCanvasMode.init) ?? .light
        mood = defaults.string(forKey: "nagi.mood").flatMap(NagiMood.init) ?? .coral
    }

    func toggleCanvas(currentSystemScheme: ColorScheme) {
        switch canvasMode {
        case .light: canvasMode = .dark
        case .dark: canvasMode = .light
        case .system: canvasMode = currentSystemScheme == .dark ? .light : .dark
        }
    }

    func cycleMood() {
        let all = NagiMood.allCases
        guard let index = all.firstIndex(of: mood) else { mood = .coral; return }
        mood = all[(index + 1) % all.count]
    }
}

extension Color {
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

enum NagiShape {
    static let cardRadius: CGFloat = 22
    static let bentoRadius: CGFloat = 26
    static let chipRadius: CGFloat = 14

    static func card(_ radius: CGFloat = cardRadius) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

struct NagiPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: configuration.isPressed)
    }
}
