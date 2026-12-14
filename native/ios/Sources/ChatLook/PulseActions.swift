import UIKit

/// Plain, always discoverable actions. The same recording state machine handles taps and gestures.
/// No network requests or display link are created here. Button hit regions are at least 44 pt high.
final class PulseActions: UIView {
    enum State: Equatable { case idle, recording, preview, preparing }
    private let rail = UIStackView()
    private let buttons = (0..<3).map { _ in UIButton(type: .system) }
    private let signal = CAShapeLayer()
    private var displayed: State?
    private var dark: Bool?
    private var category: UIContentSizeCategory?
    var onAction: ((Int, State) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        layer.cornerRadius = 19
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / UIScreen.main.scale
        signal.lineWidth = 1.6
        signal.fillColor = UIColor.clear.cgColor
        signal.lineJoin = .round
        signal.lineCap = .round
        layer.addSublayer(signal)
        rail.axis = .horizontal
        rail.distribution = .fillEqually
        rail.spacing = 4
        addSubview(rail)
        for (index, button) in buttons.enumerated() {
            button.tag = index
            button.titleLabel?.numberOfLines = 1
            button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            rail.addArrangedSubview(button)
        }
    }

    required init?(coder: NSCoder) { return nil }

    private static var vertical: Bool {
        UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
            || UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 14) > 18
    }

    static func height(for state: State) -> CGFloat {
        let font = ceil(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 14))
        guard vertical else { return max(68, font + 48) }
        let rows: CGFloat = state == .recording ? 2 : state == .preparing ? 1 : 3
        return rows * max(48, font + 24) + (rows - 1) * 4 + 10
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory {
            category = nil
            superview?.setNeedsLayout()
        }
    }

    func show(_ state: State, connection: String, canRecord: Bool) {
        let currentCategory = UIApplication.shared.preferredContentSizeCategory
        if displayed != state || dark != Theme.dark || category != currentCategory {
            category = currentCategory
            rail.axis = Self.vertical ? .vertical : .horizontal
            displayed = state
            dark = Theme.dark
            backgroundColor = Theme.dark ? UIColor(white: 0.10, alpha: 0.96) : UIColor(white: 0.97, alpha: 0.98)
            layer.borderColor = Theme.veil(0.17).cgColor
            let entries: [(String, String, String)]
            switch state {
            case .idle:
                entries = [("phone", "Позвонить", "Позвонить собеседнику"), ("mic", "Голосовое", "Начать запись голосового сообщения"), ("video.circle", "Кружок", "Начать запись видеосообщения")]
            case .recording:
                entries = [("stop.circle", "Остановить", "Остановить и проверить запись"), ("trash", "Отменить", "Отменить запись"), ("", "", "")]
            case .preview:
                entries = [("play.circle", "Проверить", "Воспроизвести или приостановить запись"), ("arrow.up.circle.fill", "Отправить", "Отправить запись"), ("trash", "Удалить", "Удалить запись")]
            case .preparing:
                entries = [("hourglass", "Подготовка", "Подготовка записи"), ("", "", ""), ("", "", "")]
            }
            for (index, button) in buttons.enumerated() {
                let entry = entries[index]
                var config = UIButton.Configuration.plain()
                config.image = entry.0.isEmpty ? nil : UIImage(systemName: entry.0)
                config.title = entry.1
                config.imagePlacement = Self.vertical ? .leading : .top
                config.imagePadding = 4
                config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 1, bottom: 5, trailing: 1)
                config.baseForegroundColor = Theme.text
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
                    return out
                }
                button.configuration = config
                button.accessibilityLabel = entry.2
                button.isHidden = entry.1.isEmpty
            }
        }
        buttons[0].isEnabled = state != .preparing
        buttons[1].isEnabled = state == .idle ? canRecord : state != .preparing
        buttons[2].isEnabled = state == .idle ? canRecord : state == .preview
        let color: UIColor = state == .recording ? UIColor(hex: 0xF66B76)
            : connection == "connected" ? UIColor(hex: Theme.dark ? 0x71E6BD : 0x147C5F)
            : connection == "offline" ? Theme.muted : UIColor(hex: Theme.dark ? 0xF3CD89 : 0x956012)
        signal.strokeColor = color.cgColor
        // The real connection is also described in words in the chat header. Color is supplementary.
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rail.frame = bounds.insetBy(dx: 7, dy: 5)
        let center = bounds.midX
        let line = UIBezierPath()
        line.move(to: CGPoint(x: center - 17, y: 2))
        line.addLine(to: CGPoint(x: center - 6, y: 2))
        line.addLine(to: CGPoint(x: center - 3, y: -2))
        line.addLine(to: CGPoint(x: center + 1, y: 5))
        line.addLine(to: CGPoint(x: center + 5, y: 2))
        line.addLine(to: CGPoint(x: center + 17, y: 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        signal.frame = bounds
        signal.path = line.cgPath
        CATransaction.commit()
    }

    #if targetEnvironment(simulator)
    static func simulatorCheck(width: CGFloat) -> Bool {
        let probe = PulseActions()
        var picked: [Int] = []
        probe.onAction = { index, _ in picked.append(index) }
        for (state, indices) in [(State.idle, [0, 1, 2]), (.recording, [0, 1]), (.preview, [0, 1, 2]), (.preparing, [])] {
            probe.show(state, connection: "connected", canRecord: true)
            probe.frame = CGRect(x: 0, y: 0, width: width, height: height(for: state))
            probe.layoutSubviews()
            probe.rail.layoutIfNeeded()
            picked = []
            for i in indices {
                let button = probe.buttons[i]
                guard !button.isHidden, button.isEnabled, button.bounds.width >= 44, button.bounds.height >= 44,
                      !(button.accessibilityLabel ?? "").isEmpty else { return false }
                button.sendActions(for: .touchUpInside)
            }
            guard picked == indices else { return false }
        }
        probe.show(.idle, connection: "offline", canRecord: false)
        return probe.buttons[0].isEnabled && !probe.buttons[1].isEnabled && !probe.buttons[2].isEnabled
    }
    #endif

    @objc private func tapped(_ button: UIButton) {
        guard let displayed, button.isEnabled else { return }
        onAction?(button.tag, displayed)
    }
}
