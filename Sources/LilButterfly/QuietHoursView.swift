import AppKit

/// "From" and "To" hour sliders for quiet hours, hosted in the status menu,
/// editing either the every-day hours or a one-off set for today.
final class QuietHoursView: NSView {
    private let scope = NSSegmentedControl(labels: ["Every day", "Just today"], trackingMode: .selectOne, target: nil, action: nil)
    private let fromLabel = NSTextField(labelWithString: "")
    private let toLabel = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    let fromSlider = NSSlider()
    let toSlider = NSSlider()
    private var config: Config
    private let onChange: (Config) -> Void

    init(config: Config, onChange: @escaping (Config) -> Void) {
        self.config = config
        self.onChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 108))

        scope.controlSize = .small
        scope.frame = NSRect(x: 14, y: 78, width: 212, height: 20)
        scope.segmentDistribution = .fillEqually
        scope.target = self
        scope.action = #selector(scopeChanged)
        scope.selectedSegment = config.activeQuietOverride() == nil ? 0 : 1
        addSubview(scope)

        for (slider, label, y) in [(fromSlider, fromLabel, 50.0), (toSlider, toLabel, 26.0)] {
            label.frame = NSRect(x: 14, y: y + 1, width: 72, height: 16)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            addSubview(label)
            slider.frame = NSRect(x: 86, y: y, width: 140, height: 18)
            slider.minValue = 0
            slider.maxValue = 23
            slider.controlSize = .small
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(hoursChanged)
            addSubview(slider)
        }

        note.frame = NSRect(x: 14, y: 6, width: 212, height: 14)
        note.font = .systemFont(ofSize: 10.5)
        note.textColor = .secondaryLabelColor
        addSubview(note)
        showSelectedScope()
    }

    required init?(coder: NSCoder) { fatalError("unavailable") }

    static func formatted(hour: Int) -> String {
        "\(hour % 12 == 0 ? 12 : hour % 12) \(hour < 12 ? "AM" : "PM")"
    }

    static func formatted(from start: Int, to end: Int) -> String {
        start == end ? "None" : "\(formatted(hour: start)) – \(formatted(hour: end))"
    }

    private var isTodayOnly: Bool { scope.selectedSegment == 1 }

    private func showSelectedScope() {
        let override = isTodayOnly ? config.activeQuietOverride() : nil
        fromSlider.integerValue = override?.start ?? config.quietHoursStart
        toSlider.integerValue = override?.end ?? config.quietHoursEnd
        updateLabels()
    }

    private func updateLabels() {
        let start = fromSlider.integerValue, end = toSlider.integerValue
        fromLabel.stringValue = "From \(Self.formatted(hour: start))"
        toLabel.stringValue = "To \(Self.formatted(hour: end))"
        fromSlider.setAccessibilityLabel("Quiet from")
        toSlider.setAccessibilityLabel("Quiet until")
        // Only say something when the sliders alone don't.
        if start == end {
            note.stringValue = "No quiet time"
        } else if isTodayOnly, config.activeQuietOverride() != nil {
            note.stringValue = "Back to every day at \(Self.formatted(hour: end))"
        } else {
            note.stringValue = ""
        }
    }

    /// Choosing "Every day" drops today's one-off hours.
    @objc private func scopeChanged() {
        Haptics.tap()
        if !isTodayOnly {
            config.quietOverride = nil
            onChange(config)
        }
        showSelectedScope()
    }

    @objc private func hoursChanged() {
        // The sliders are continuous; settle on whole hours.
        let before = [fromLabel.stringValue, toLabel.stringValue]
        fromSlider.integerValue = Int(fromSlider.doubleValue.rounded())
        toSlider.integerValue = Int(toSlider.doubleValue.rounded())
        config.setQuietHours(start: fromSlider.integerValue, end: toSlider.integerValue, todayOnly: isTodayOnly)
        updateLabels()
        if before != [fromLabel.stringValue, toLabel.stringValue] { Haptics.step() }
        onChange(config)
    }
}
