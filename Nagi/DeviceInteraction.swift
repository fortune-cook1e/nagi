import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class NagiAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ScreenOrientation.allowed
    }
}

@MainActor
enum ScreenOrientation {
    static var allowed: UIInterfaceOrientationMask = .portrait
    static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
    }
    static func set(landscape: Bool, onFailure: (@MainActor () -> Void)? = nil) {
        allowed = landscape ? .landscape : .portrait
        guard let scene else { onFailure?(); return }
        var controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed)) { _ in
            Task { @MainActor in onFailure?() }
        }
    }
}

struct ShakeDetector: UIViewControllerRepresentable {
    var onShake: () -> Void
    func makeUIViewController(context: Context) -> ShakeController {
        let controller = ShakeController()
        controller.onShake = onShake
        return controller
    }
    func updateUIViewController(_ controller: ShakeController, context: Context) { controller.onShake = onShake }
}

final class ShakeController: UIViewController {
    var onShake: () -> Void = {}
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { onShake() }
        else { super.motionEnded(motion, with: event) }
    }
}

// Keep the system's volume control in the view hierarchy; gestures drive its public slider.
struct SystemVolumeSlider: UIViewRepresentable {
    let level: Float?
    final class Coordinator { var lastLevel: Float? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {
        guard let level, context.coordinator.lastLevel != level,
              let slider = view.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(min(1, max(0, level)), animated: false)
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        context.coordinator.lastLevel = level
    }
}
