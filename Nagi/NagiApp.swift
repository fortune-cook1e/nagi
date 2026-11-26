import SwiftUI

@main
struct NagiApp: App {
    @UIApplicationDelegateAdaptor(NagiAppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .preferredColorScheme(.dark)
                .tint(NagiStyle.accent)
        }
    }
}

enum NagiStyle {
    static let background = Color(red: 0.063, green: 0.067, blue: 0.075)
    static let surface = Color(red: 0.11, green: 0.12, blue: 0.135)
    static let accent = Color(red: 1, green: 0.52, blue: 0.63)
    static let secondary = Color(red: 0.61, green: 0.62, blue: 0.66)

    static func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
