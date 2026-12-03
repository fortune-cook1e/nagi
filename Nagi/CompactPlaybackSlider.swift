import SwiftUI
import UIKit

struct CompactPlaybackSlider: UIViewRepresentable {
    @Binding var value: Double
    let upperBound: Double
    let enabled: Bool
    let onEditingChanged: (Bool) -> Void
    let onSeek: (Double) -> Void
    var timepoints: [VideoTimepoint] = []
    var onSelectTimepoints: ([VideoTimepoint]) -> Void = { _ in }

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
        slider.onSelectTimepoints = { [weak coordinator = context.coordinator] points in
            coordinator?.parent.onSelectTimepoints(points)
        }
        return slider
    }

    func updateUIView(_ slider: ProgressSlider, context: Context) {
        context.coordinator.parent = self
        slider.maximumValue = Float(upperBound)
        slider.markerDuration = upperBound
        slider.isEnabled = enabled
        slider.timepoints = timepoints
        slider.setNeedsLayout()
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
    var timepoints: [VideoTimepoint] = []
    var markerDuration: Double?
    var onSelectTimepoints: (([VideoTimepoint]) -> Void)?
    private let markerLayer = CAShapeLayer()
    private var touchOrigin = CGPoint.zero
    private var initialValue: Float = 0
    private var pendingTimepoints: [VideoTimepoint]?
    private var editingStarted = false

    private var markerGroups: [[VideoTimepoint]] {
        VideoTimepointMarkers.groups(timepoints, duration: markerDuration ?? Double(maximumValue), width: Double(railEnd - railStart))
    }
    private var railStart: CGFloat { thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: minimumValue).midX }
    private var railEnd: CGFloat { thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: maximumValue).midX }
    private func markerX(_ points: [VideoTimepoint]) -> CGFloat {
        let average = points.reduce(0) { $0 + $1.time } / Double(max(points.count, 1))
        return railStart + CGFloat(average / max(markerDuration ?? Double(maximumValue), 1)) * (railEnd - railStart)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if markerLayer.superlayer == nil { layer.addSublayer(markerLayer) }
        let path = UIBezierPath()
        let y = trackRect(forBounds: bounds).midY
        for group in markerGroups {
            let x = markerX(group)
            path.append(UIBezierPath(ovalIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)))
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        markerLayer.frame = bounds
        markerLayer.path = path.cgPath
        markerLayer.fillColor = UIColor.white.withAlphaComponent(0.9).cgColor
        markerLayer.strokeColor = UIColor.black.withAlphaComponent(0.35).cgColor
        markerLayer.lineWidth = 1
        CATransaction.commit()
        accessibilityCustomActions = timepoints.isEmpty ? nil : [UIAccessibilityCustomAction(name: "查看时间点") { [weak self] _ in
            guard let self else { return false }
            onSelectTimepoints?(timepoints)
            return true
        }]
    }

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
        touchOrigin = touch.location(in: self)
        initialValue = value
        pendingTimepoints = markerGroups.min { abs(markerX($0) - touchOrigin.x) < abs(markerX($1) - touchOrigin.x) }
        if let points = pendingTimepoints, abs(markerX(points) - touchOrigin.x) > 12 { pendingTimepoints = nil }
        editingStarted = false
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isInteracting else { return false }
        let point = touch.location(in: self)
        if !editingStarted {
            guard hypot(point.x - touchOrigin.x, point.y - touchOrigin.y) > 5 else { return true }
            pendingTimepoints = nil
            editingStarted = true
            sendActions(for: .editingDidBegin)
        }
        updateProgress(at: point, relative: true)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        guard isInteracting else { return }
        let point = touch?.location(in: self) ?? touchOrigin
        let dragged = editingStarted || hypot(point.x - touchOrigin.x, point.y - touchOrigin.y) > 5
        if let points = pendingTimepoints, !dragged {
            pendingTimepoints = nil
            isInteracting = false
            isHighlighted = false
            onSelectTimepoints?(points)
            return
        }
        if !editingStarted { sendActions(for: .editingDidBegin) }
        updateProgress(at: point, relative: dragged)
        sendActions(for: .editingDidEnd)
        pendingTimepoints = nil
        isInteracting = false
        isHighlighted = false
        editingStarted = false
    }

    override func cancelTracking(with event: UIEvent?) {
        guard isInteracting else { return }
        if editingStarted { sendActions(for: .editingDidEnd) }
        pendingTimepoints = nil
        editingStarted = false
        isInteracting = false
        isHighlighted = false
    }

    private func updateProgress(at point: CGPoint, relative: Bool) {
        let track = trackRect(forBounds: bounds)
        let start = thumbRect(forBounds: bounds, trackRect: track, value: minimumValue).midX
        let end = thumbRect(forBounds: bounds, trackRect: track, value: maximumValue).midX
        guard end > start else { return }
        let target: Float
        if relative {
            target = initialValue + Float((point.x - touchOrigin.x) / (end - start)) * (maximumValue - minimumValue)
        } else {
            target = minimumValue + Float((point.x - start) / (end - start)) * (maximumValue - minimumValue)
        }
        setValue(min(max(target, minimumValue), maximumValue), animated: false)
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
