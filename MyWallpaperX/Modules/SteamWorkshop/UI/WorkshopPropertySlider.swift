import AppKit

final class WorkshopPropertySlider: NSSlider {
    private var stepValue: Double?
    private var stepScale = 1.0
    var isTrackingMouse = false
    var onTrackingBegan: ((NSSlider) -> Void)?
    var onTrackingEnded: ((NSSlider) -> Void)?

    func setAuthoredStep(_ step: Double, allowsFractional: Bool) -> Bool {
        guard step >= max(minValue.ulp, maxValue.ulp),
              (maxValue - minValue) / step < 1 / Double.ulpOfOne,
              allowsFractional || (minValue.rounded() == minValue && maxValue.rounded() == maxValue)
        else { return false }
        let decimalLocale = Locale(identifier: "en_US_POSIX")
        guard let lower = Decimal(string: String(minValue), locale: decimalLocale),
              let width = Decimal(string: String(step), locale: decimalLocale) else { return false }
        let scale = pow(10, Double(-min(0, lower.exponent, width.exponent)))
        guard (max(abs(minValue), abs(maxValue)) * scale).isFinite else { return false }
        stepValue = step
        stepScale = scale
        return true
    }

    func snappedValue(_ value: Double) -> Double {
        guard let stepValue else { return value }
        let index = ((value - minValue) / stepValue).rounded()
        let regular = gridValue(at: index, step: stepValue)
        return maxValue - value <= abs(regular - value) ? maxValue : regular
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: if moveStep(increasing: false) { return }
        case 124, 126: if moveStep(increasing: true) { return }
        default: break
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformIncrement() -> Bool {
        moveStep(increasing: true) || super.accessibilityPerformIncrement()
    }

    override func accessibilityPerformDecrement() -> Bool {
        moveStep(increasing: false) || super.accessibilityPerformDecrement()
    }

    private func moveStep(increasing: Bool) -> Bool {
        guard let stepValue else { return false }
        let current = doubleValue
        let index = ((current - minValue) / stepValue).rounded()
        let regular = gridValue(at: index, step: stepValue)
        let atRegular = abs(current - regular) <= max(current.ulp, regular.ulp)
        let adjacent = increasing
            ? index + (atRegular || current > regular ? 1 : 0)
            : index - (atRegular || current < regular ? 1 : 0)
        let next = min(maxValue, max(minValue, gridValue(at: adjacent, step: stepValue)))
        if current != next {
            doubleValue = next
            sendAction(action, to: target)
        }
        return true
    }

    private func gridValue(at index: Double, step: Double) -> Double {
        // Keep authored decimal boundaries exact for scripts that quantize the resulting pixels.
        (minValue.addingProduct(index, step) * stepScale).rounded() / stepScale
    }

    override func mouseDown(with event: NSEvent) {
        isTrackingMouse = true
        onTrackingBegan?(self)
        super.mouseDown(with: event)
        isTrackingMouse = false
        onTrackingEnded?(self)
    }
}

