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
    private var connection: String?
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

    static var height: CGFloat {
        max(64, ceil(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 14)) + 48)
    }

    func show(_ state: State, connection: String, canRecord: Bool) {
        if displayed != state || dark != Theme.dark {
            displayed = state
            dark = Theme.dark
            backgroundColor = Theme.dark ? UIColor(white: 0.10, alpha: 0.96) : UIColor(white: 0.97, alpha: 0.98)
            layer.borderColor = Theme.veil(0.17).cgColor
            let entries: [(String, String, String)]
            switch state {
            case .idle:
                entries = [("phone", "Позвонить", "Позвонить собеседнику"), ("mic", "Голосовое", "Начать запись голосового сообщения"), ("video.circle", "Кружок", "Начать запись видеосообщения")]
            case .recording:
                entries = [("stop.circle", "Стоп", "Остановить и проверить запись"), ("trash", "Отменить", "Отменить запись"), ("waveform", "Запись", "Идёт запись")]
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
                config.imagePlacement = .top
                config.imagePadding = 4
                config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 1, bottom: 5, trailing: 1)
                config.baseForegroundColor = Theme.text
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 13, weight: .semibold))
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
        self.connection = connection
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
        signal.path = line.cgPath
    }

    @objc private func tapped(_ button: UIButton) {
        guard let displayed, button.isEnabled else { return }
        onAction?(button.tag, displayed)
    }
}
