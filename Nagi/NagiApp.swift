import SwiftUI
import UIKit

@main
struct NagiApp: App {
    @UIApplicationDelegateAdaptor(NagiAppDelegate.self) private var appDelegate
    @State private var theme = NagiTheme()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(theme)
                .preferredColorScheme(theme.canvasMode.colorScheme)
                .tint(theme.mood.accent)
        }
    }
}

enum NagiStyle {
    static let background = Color.adaptive(
        light: UIColor(red: 0.969, green: 0.961, blue: 0.941, alpha: 1),
        dark: UIColor(red: 0.067, green: 0.071, blue: 0.086, alpha: 1)
    )
    static let surface = Color.adaptive(
        light: UIColor(red: 1, green: 1, blue: 1, alpha: 1),
        dark: UIColor(red: 0.106, green: 0.110, blue: 0.133, alpha: 1)
    )
    static let surfaceSecondary = Color.adaptive(
        light: UIColor(red: 0.937, green: 0.925, blue: 0.902, alpha: 1),
        dark: UIColor(red: 0.141, green: 0.149, blue: 0.180, alpha: 1)
    )
    static let primaryText = Color.adaptive(
        light: UIColor(red: 0.094, green: 0.094, blue: 0.106, alpha: 1),
        dark: UIColor(red: 0.957, green: 0.957, blue: 0.961, alpha: 1)
    )
    static let secondary = Color.adaptive(
        light: UIColor(red: 0.443, green: 0.443, blue: 0.478, alpha: 1),
        dark: UIColor(red: 0.631, green: 0.631, blue: 0.667, alpha: 1)
    )
    static let hairline = Color.adaptive(
        light: UIColor(red: 0.094, green: 0.094, blue: 0.106, alpha: 0.07),
        dark: UIColor(red: 1, green: 1, blue: 1, alpha: 0.08)
    )
    static let shadow = Color.adaptive(
        light: UIColor(red: 0.094, green: 0.094, blue: 0.106, alpha: 0.06),
        dark: UIColor(red: 0, green: 0, blue: 0, alpha: 0.32)
    )
    static let accent = NagiMood.coral.accent

    static func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
