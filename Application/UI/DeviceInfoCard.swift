import UIKit

// MARK: - Device Info Card

final class DeviceInfoCard: UIView {
    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .secondaryLabel
        label.text = "УСТРОЙСТВО"
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let deviceLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        label.textColor = .label
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let compatibilityLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    var summaryText: String {
        [deviceLabel.text, compatibilityLabel.text].compactMap { $0 }.joined(separator: "\n")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 12
        layer.masksToBounds = true

        addSubview(titleLabel)
        addSubview(deviceLabel)
        addSubview(compatibilityLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            deviceLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            deviceLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            deviceLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            compatibilityLabel.topAnchor.constraint(equalTo: deviceLabel.bottomAnchor, constant: 6),
            compatibilityLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            compatibilityLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            compatibilityLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func configure(profile: DeviceProfile) {
        deviceLabel.text = "\(profile.machine) · iOS \(profile.iOSVersion) (\(profile.buildNumber))"
        compatibilityLabel.text = profile.compatibility.localizedTitle
        switch profile.compatibility {
        case .supported:
            compatibilityLabel.textColor = .systemGreen
        case .requiresVerification:
            compatibilityLabel.textColor = .systemOrange
        case .unsupported:
            compatibilityLabel.textColor = .systemRed
        }
    }
}
