import SwiftUI
import UIKit

struct CompactPlaybackSlider: UIViewRepresentable {
    @Binding var value: Double
    let upperBound: Double
    let enabled: Bool
    let onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ProgressSlider {
        let slider = ProgressSlider()
        slider.minimumValue = 0
        slider.minimumTrackTintColor = UIColor(NagiStyle.accent)
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12))
        let thumb = renderer.image { drawing in
            UIColor(NagiStyle.accent).setFill()
            drawing.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 12, height: 12))
        }
        slider.setThumbImage(thumb, for: .normal)
        slider.setThumbImage(thumb, for: .highlighted)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.begin), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.end), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        slider.accessibilityLabel = "播放进度"
        return slider
    }

    func updateUIView(_ slider: ProgressSlider, context: Context) {
        context.coordinator.parent = self
        slider.maximumValue = Float(upperBound)
        slider.isEnabled = enabled
        if !slider.isTracking { slider.setValue(Float(min(max(value, 0), upperBound)), animated: false) }
        slider.accessibilityValue = NagiStyle.timestamp(value)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: CompactPlaybackSlider
        init(_ parent: CompactPlaybackSlider) { self.parent = parent }
        @objc func begin() { parent.onEditingChanged(true) }
        @objc func changed(_ slider: UISlider) {
            parent.value = Double(slider.value)
            if !slider.isTracking { parent.onEditingChanged(false) }
        }
        @objc func end() { parent.onEditingChanged(false) }
    }
}

final class ProgressSlider: UISlider {
    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        let track = super.trackRect(forBounds: bounds)
        return CGRect(x: track.minX, y: track.midY - 1.5, width: track.width, height: 3)
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }
}
