import UIKit

// MARK: - Jailbreak Status View
// Карточка состояния сессии Terminus (kernel R/W).

final class JailbreakStatusView: UIView {
    private let statusLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 18, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let statusImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let detailsLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        return label
    }()

    /// Только для чтения — используется в unit-тестах.
    var statusText: String { statusLabel.text ?? "" }
    var detailsText: String { detailsLabel.text ?? "" }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupLayout()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayout()
    }

    private func setupLayout() {
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 12
        layer.masksToBounds = true

        addSubview(statusImageView)
        addSubview(statusLabel)
        addSubview(detailsLabel)

        NSLayoutConstraint.activate([
            statusImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusImageView.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            statusImageView.widthAnchor.constraint(equalToConstant: 48),
            statusImageView.heightAnchor.constraint(equalToConstant: 48),

            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.topAnchor.constraint(equalTo: statusImageView.bottomAnchor, constant: 10),

            detailsLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 6),
            detailsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            detailsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            detailsLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
        ])
    }

    /// isJailbroken означает активную сессию kernel R/W Terminus (не rootless /var/jb).
    func configure(isJailbroken: Bool, iOSVersion: String, buildNumber: String,
                   compatibilityText: String? = nil) {
        if isJailbroken {
            statusLabel.text = "Kernel R/W активен"
            statusLabel.textColor = .systemGreen
            statusImageView.image = UIImage(systemName: "checkmark.shield.fill")
            statusImageView.tintColor = .systemGreen
            detailsLabel.text = "iOS \(iOSVersion) (\(buildNumber))\nTerminus: примитив чтения/записи ядра работает\nRootless /var/jb и твики отдельно не установлены"
        } else {
            statusLabel.text = "Сессия ядра не запущена"
            statusLabel.textColor = .systemOrange
            statusImageView.image = UIImage(systemName: "shield.slash")
            statusImageView.tintColor = .systemOrange
            let compat = compatibilityText ?? "Поддерживаемый диапазон: iOS 27.0–27.2.1"
            detailsLabel.text = "iOS \(iOSVersion) (\(buildNumber))\n\(compat)\nkrw_init запускается только по кнопке Start"
        }
    }

    func configureLoading(message: String = "Terminus: инициализация ANE / KASLR / socket carrier… Холодный старт может занять несколько минут.") {
        statusLabel.text = "Запуск Terminus…"
        statusLabel.textColor = .label
        statusImageView.image = UIImage(systemName: "arrow.triangle.2.circlepath")
        statusImageView.tintColor = .systemBlue
        detailsLabel.text = message
    }
}
