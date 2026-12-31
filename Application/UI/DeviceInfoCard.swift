import UIKit

// MARK: - Glass Card
// Базовая стеклянная карточка интерфейса: нативный Liquid Glass (UIGlassEffect, iOS 26+).

class GlassCardView: UIView {
    private let glassView: UIVisualEffectView
    let contentView = UIView()

    override init(frame: CGRect) {
        glassView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        super.init(frame: frame)
        setupGlass()
    }

    required init?(coder: NSCoder) {
        glassView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        super.init(coder: coder)
        setupGlass()
    }

    private func setupGlass() {
        backgroundColor = .clear
        glassView.translatesAutoresizingMaskIntoConstraints = false
        glassView.layer.cornerRadius = 26
        glassView.layer.cornerCurve = .continuous
        glassView.clipsToBounds = true
        addSubview(glassView)

        contentView.backgroundColor = .clear
        contentView.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(contentView)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentView.topAnchor.constraint(equalTo: glassView.contentView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor),
        ])
    }
}

// MARK: - Device Info Card
// Компактная карточка устройства: модель, версия iOS и статус совместимости.

final class DeviceInfoCard: GlassCardView {
    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabel
        label.text = "УСТРОЙСТВО"
        return label
    }()

    private let deviceLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        label.textColor = .label
        label.numberOfLines = 0
        return label
    }()

    private let compatibilityLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.numberOfLines = 0
        return label
    }()

    private let statusDot: UIView = {
        let dot = UIView()
        dot.layer.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        return dot
    }()

    var summaryText: String {
        [deviceLabel.text, compatibilityLabel.text].compactMap { $0 }.joined(separator: "\n")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupContent()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupContent()
    }

    private func setupContent() {
        let compatibilityRow = UIStackView(arrangedSubviews: [statusDot, compatibilityLabel])
        compatibilityRow.axis = .horizontal
        compatibilityRow.spacing = 8
        compatibilityRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [titleLabel, deviceLabel, compatibilityRow])
        stack.axis = .vertical
        stack.spacing = 5
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 9),
            statusDot.heightAnchor.constraint(equalToConstant: 9),

            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
    }

    func configure(profile: DeviceProfile) {
        deviceLabel.text = "\(profile.machine) · iOS \(profile.iOSVersion) (\(profile.buildNumber))"
        compatibilityLabel.text = profile.compatibility.localizedTitle
        let color: UIColor
        switch profile.compatibility {
        case .supported:
            color = .systemGreen
        case .requiresVerification:
            color = .systemOrange
        case .unsupported:
            color = .systemRed
        }
        compatibilityLabel.textColor = color
        statusDot.backgroundColor = color
    }
}
