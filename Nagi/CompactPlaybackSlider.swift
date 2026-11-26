import SwiftUI
import UIKit

struct CompactPlaybackSlider: UIViewRepresentable {
    @Binding var value: Double
    let upperBound: Double
    let enabled: Bool
    let onEditingChanged: (Bool) -> Void
    let onSeek: (Double) -> Void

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
        slider.addTarget(context.coordinator, action: #selector(Coordinator.begin), for: .editingDidBegin)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.end(_:)), for: .editingDidEnd)
        slider.accessibilityLabel = "播放进度"
        return slider
    }

    func updateUIView(_ slider: ProgressSlider, context: Context) {
        context.coordinator.parent = self
        slider.maximumValue = Float(upperBound)
        slider.isEnabled = enabled
        if !slider.isInteracting { slider.setValue(Float(min(max(value, 0), upperBound)), animated: false) }
        slider.accessibilityValue = NagiStyle.timestamp(value)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: CompactPlaybackSlider
        init(_ parent: CompactPlaybackSlider) { self.parent = parent }
        private var editing = false
        @objc func begin() { editing = true; parent.onEditingChanged(true) }
        @objc func changed(_ slider: UISlider) {
            parent.value = Double(slider.value)
            if !editing { parent.onSeek(Double(slider.value)) }
        }
        @objc func end(_ slider: UISlider) {
            guard editing else { return }
            let selectedTime = Double(slider.value)
            editing = false
            parent.value = selectedTime
            parent.onEditingChanged(false)
            parent.onSeek(selectedTime)
        }
    }
}

final class ProgressSlider: UISlider {
    private(set) var isInteracting = false

    // Own the touch sequence so tapping anywhere on the rail behaves like dragging the thumb.
    // UISlider's inherited touch routing can decline taps that begin outside its thumb.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isInteracting, let touch = touches.first else { return }
        _ = beginTracking(touch, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isInteracting, let touch = touches.first else { return }
        _ = continueTracking(touch, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isInteracting else { return }
        endTracking(touches.first, with: event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isInteracting else { return }
        cancelTracking(with: event)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        isInteracting = true
        isHighlighted = true
        sendActions(for: .editingDidBegin)
        updateProgress(at: touch.location(in: self))
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isInteracting else { return false }
        updateProgress(at: touch.location(in: self))
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        guard isInteracting else { return }
        if let touch { updateProgress(at: touch.location(in: self)) }
        sendActions(for: .editingDidEnd)
        isInteracting = false
        isHighlighted = false
    }

    override func cancelTracking(with event: UIEvent?) {
        guard isInteracting else { return }
        sendActions(for: .editingDidEnd)
        isInteracting = false
        isHighlighted = false
    }

    private func updateProgress(at point: CGPoint) {
        let track = trackRect(forBounds: bounds)
        let start = thumbRect(forBounds: bounds, trackRect: track, value: minimumValue).midX
        let end = thumbRect(forBounds: bounds, trackRect: track, value: maximumValue).midX
        guard end > start else { return }
        let fraction = Float(min(max((point.x - start) / (end - start), 0), 1))
        setValue(minimumValue + fraction * (maximumValue - minimumValue), animated: false)
        sendActions(for: .valueChanged)
    }

    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        let track = super.trackRect(forBounds: bounds)
        return CGRect(x: track.minX, y: track.midY - 1.5, width: track.width, height: 3)
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }
}
