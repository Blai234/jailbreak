import UIKit

// MARK: - Main View Controller
// Простой экран в духе Dopamine: карточка устройства, крупные стеклянные кнопки
// (нативный Liquid Glass: UIGlassEffect и UIButton.Configuration.glass/prominentGlass),
// карточка лога и блок авторов.

final class MainController: UIViewController {
    private let jailbreakManager: JailbreakManager

    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let statusView = JailbreakStatusView()
    private let deviceInfoCard = DeviceInfoCard()
    private let warningCard = GlassCardView()
    private let logCard = GlassCardView()
    private let creditsCard = GlassCardView()

    private lazy var startButton: UIButton = makeGlassButton(
        title: "Start Terminus",
        subtitle: "Kernel R/W · krw_init",
        symbol: "bolt.fill",
        tint: .systemGreen,
        prominent: true,
        action: #selector(startTapped(_:))
    )
    private lazy var stopButton: UIButton = makeGlassButton(
        title: "Stop",
        subtitle: "восстановить ядро (krw_deinit)",
        symbol: "stop.fill",
        tint: .systemRed,
        prominent: true,
        action: #selector(stopTapped(_:))
    )
    private lazy var verifyButton: UIButton = makeGlassButton(
        title: "Проверить ядро",
        symbol: "checkmark.seal",
        tint: .systemBlue,
        action: #selector(verifyTapped(_:))
    )
    private lazy var bootstrapButton: UIButton = makeGlassButton(
        title: "Проверить /var/jb",
        symbol: "shippingbox",
        tint: .systemIndigo,
        action: #selector(bootstrapTapped(_:))
    )
    private lazy var shareLogsButton: UIButton = makeGlassButton(
        title: "Поделиться",
        symbol: "square.and.arrow.up",
        tint: .secondaryLabel,
        action: #selector(shareLogsTapped(_:))
    )
    private lazy var clearLogsButton: UIButton = makeGlassButton(
        title: "Очистить",
        symbol: "trash",
        tint: .secondaryLabel,
        action: #selector(clearLogsTapped(_:))
    )

    private let warningLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "ВАЖНО:\n" +
            "• Поддерживается только iOS 27.0–27.2.1 (уязвимость исправлена в iOS 27.3 beta 1, 24C5037i).\n" +
            "• Первый холодный запуск требует Wi‑Fi: Terminus скачивает точный kernelcache и строит модели ANE. Обычное время — от десятков секунд до нескольких минут (не сворачивайте экран и не закрывайте приложение).\n" +
            "• ОБЯЗАТЕЛЬНО нажимайте Stop перед выходом из приложения: закрытие сокета carrier до krw_deinit() может вызвать панику ядра.\n" +
            "• Это kernel read/write (как Terminus upstream), а не полный rootless-джейлбрейк с /var/jb и твиками."
        return label
    }()

    private let logTextView: UITextView = {
        let tv = UITextView()
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.isEditable = false
        tv.isSelectable = true
        tv.alwaysBounceVertical = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private let creditsTextView: UITextView = {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.linkTextAttributes = [.foregroundColor: UIColor.systemBlue]
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private var statusTimer: Timer?

    init(jailbreakManager: JailbreakManager) {
        self.jailbreakManager = jailbreakManager
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.jailbreakManager = JailbreakManager()
        super.init(coder: coder)
    }

    deinit {
        statusTimer?.invalidate()
        DiagnosticsManager.shared.onLog = nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "RecPlay Jailbreak"
        navigationItem.largeTitleDisplayMode = .always
        navigationController?.navigationBar.prefersLargeTitles = true
        view.backgroundColor = .systemBackground

        addBackgroundGlow()
        setupLayout()

        creditsTextView.attributedText = makeCreditsText()
        logTextView.text = DiagnosticsManager.shared.getLogs().joined(separator: "\n")
        DiagnosticsManager.shared.onLog = { [weak self] entry in
            DispatchQueue.main.async {
                self?.appendLogLine(entry)
            }
        }

        refreshPassiveStatus()
        updateButtons(busy: jailbreakManager.isBusy)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshPassiveStatus()
        startStatusTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        statusTimer?.invalidate()
        statusTimer = nil
    }

    // MARK: - Styling

    private func addBackgroundGlow() {
        let glowGreen = UIView()
        glowGreen.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.16)
        glowGreen.layer.cornerRadius = 150
        glowGreen.isUserInteractionEnabled = false
        glowGreen.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowGreen)

        let glowIndigo = UIView()
        glowIndigo.backgroundColor = UIColor.systemIndigo.withAlphaComponent(0.14)
        glowIndigo.layer.cornerRadius = 170
        glowIndigo.isUserInteractionEnabled = false
        glowIndigo.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowIndigo)

        NSLayoutConstraint.activate([
            glowGreen.widthAnchor.constraint(equalToConstant: 300),
            glowGreen.heightAnchor.constraint(equalToConstant: 300),
            glowGreen.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: -110),
            glowGreen.topAnchor.constraint(equalTo: view.topAnchor, constant: -120),

            glowIndigo.widthAnchor.constraint(equalToConstant: 340),
            glowIndigo.heightAnchor.constraint(equalToConstant: 340),
            glowIndigo.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: 130),
            glowIndigo.topAnchor.constraint(equalTo: view.topAnchor, constant: 260),
        ])
    }

    private func makeGlassButton(title: String, subtitle: String? = nil, symbol: String,
                                 tint: UIColor, prominent: Bool = false,
                                 action: Selector) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.subtitle = subtitle
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: prominent ? 17 : 15, weight: .semibold)
            return outgoing
        }
        if subtitle != nil {
            config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 11, weight: .medium)
                return outgoing
            }
        }

        let button = UIButton(type: .system)
        button.configuration = config
        button.tintColor = tint
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: prominent ? 58 : 50).isActive = true
        return button
    }

    private func makeCreditsText() -> NSAttributedString {
        let result = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3

        let nameStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph,
        ]
        let roleStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: UIColor.secondaryLabel,
            .paragraphStyle: paragraph,
        ]
        let channelLinkStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.systemBlue,
            .link: URL(string: "https://t.me/recplaylive_official") as Any,
            .paragraphStyle: paragraph,
        ]
        let authorLinkStyle: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.systemBlue,
            .link: URL(string: "https://t.me/recplay_official") as Any,
            .paragraphStyle: paragraph,
        ]

        result.append(NSAttributedString(string: "RecPlay Studio (Pavel Hursky)", attributes: nameStyle))
        result.append(NSAttributedString(string: " — главный разработчик\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "RustA12+", attributes: nameStyle))
        result.append(NSAttributedString(string: " — создатель Terminus\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "Signet", attributes: nameStyle))
        result.append(NSAttributedString(string: " — компилятор джейлбрейка\n", attributes: roleStyle))
        result.append(NSAttributedString(string: "Telegram-канал: ", attributes: roleStyle))
        result.append(NSAttributedString(string: "t.me/recplaylive_official", attributes: channelLinkStyle))
        result.append(NSAttributedString(string: "\nСоздатель: ", attributes: roleStyle))
        result.append(NSAttributedString(string: "@recplay_official", attributes: authorLinkStyle))
        return result
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let diagnosticsRow = UIStackView(arrangedSubviews: [verifyButton, bootstrapButton])
        diagnosticsRow.axis = .horizontal
        diagnosticsRow.spacing = 10
        diagnosticsRow.distribution = .fillEqually

        let logsRow = UIStackView(arrangedSubviews: [shareLogsButton, clearLogsButton])
        logsRow.axis = .horizontal
        logsRow.spacing = 10
        logsRow.distribution = .fillEqually

        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        warningCard.contentView.addSubview(warningLabel)
        NSLayoutConstraint.activate([
            warningLabel.topAnchor.constraint(equalTo: warningCard.contentView.topAnchor, constant: 16),
            warningLabel.leadingAnchor.constraint(equalTo: warningCard.contentView.leadingAnchor, constant: 18),
            warningLabel.trailingAnchor.constraint(equalTo: warningCard.contentView.trailingAnchor, constant: -18),
            warningLabel.bottomAnchor.constraint(equalTo: warningCard.contentView.bottomAnchor, constant: -16),
        ])

        logCard.contentView.addSubview(logTextView)
        NSLayoutConstraint.activate([
            logTextView.topAnchor.constraint(equalTo: logCard.contentView.topAnchor, constant: 12),
            logTextView.leadingAnchor.constraint(equalTo: logCard.contentView.leadingAnchor, constant: 14),
            logTextView.trailingAnchor.constraint(equalTo: logCard.contentView.trailingAnchor, constant: -14),
            logTextView.bottomAnchor.constraint(equalTo: logCard.contentView.bottomAnchor, constant: -12),
            logTextView.heightAnchor.constraint(equalToConstant: 220),
        ])

        let creditsTitle = UILabel()
        creditsTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        creditsTitle.textColor = .secondaryLabel
        creditsTitle.text = "АВТОРЫ"

        let creditsStack = UIStackView(arrangedSubviews: [creditsTitle, creditsTextView])
        creditsStack.axis = .vertical
        creditsStack.spacing = 6
        creditsStack.translatesAutoresizingMaskIntoConstraints = false
        creditsCard.contentView.addSubview(creditsStack)
        NSLayoutConstraint.activate([
            creditsStack.topAnchor.constraint(equalTo: creditsCard.contentView.topAnchor, constant: 14),
            creditsStack.leadingAnchor.constraint(equalTo: creditsCard.contentView.leadingAnchor, constant: 18),
            creditsStack.trailingAnchor.constraint(equalTo: creditsCard.contentView.trailingAnchor, constant: -18),
            creditsStack.bottomAnchor.constraint(equalTo: creditsCard.contentView.bottomAnchor, constant: -14),
        ])

        stackView.addArrangedSubview(deviceInfoCard)
        stackView.addArrangedSubview(statusView)
        stackView.addArrangedSubview(startButton)
        stackView.addArrangedSubview(stopButton)
        stackView.addArrangedSubview(diagnosticsRow)
        stackView.addArrangedSubview(logsRow)
        stackView.addArrangedSubview(warningCard)
        stackView.addArrangedSubview(logCard)
        stackView.addArrangedSubview(creditsCard)
    }

    // MARK: - Status

    private func startStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refreshPassiveStatus()
        }
    }

    /// Только пассивное чтение krw_is_ready() — никогда не вызывает krw_init.
    func refreshPassiveStatus() {
        let profile = jailbreakManager.backend.getDeviceProfile()
        deviceInfoCard.configure(profile: profile)

        guard !jailbreakManager.isBusy else { return }
        let ready = jailbreakManager.backend.isKernelReady
        statusView.configure(
            isJailbroken: ready,
            iOSVersion: profile.iOSVersion,
            buildNumber: profile.buildNumber,
            compatibilityText: profile.compatibility.localizedTitle
        )
    }

    private func updateButtons(busy: Bool) {
        startButton.isEnabled = !busy
        verifyButton.isEnabled = !busy
        bootstrapButton.isEnabled = !busy
        // Stop всегда активен: krw_deinit может потребоваться сразу после сбоя/сворачивания.
        stopButton.isEnabled = true
    }

    private func appendLogLine(_ line: String) {
        if logTextView.text.isEmpty {
            logTextView.text = line
        } else {
            logTextView.text.append("\n\(line)")
        }
        let bottom = NSRange(location: max(0, logTextView.text.count - 1), length: 1)
        logTextView.scrollRangeToVisible(bottom)
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - Actions

    @objc private func startTapped(_ sender: UIButton) {
        guard !jailbreakManager.isBusy else { return }
        statusView.configureLoading()
        updateButtons(busy: true)

        jailbreakManager.startKernelAccess { [weak self] success in
            guard let self = self else { return }
            self.updateButtons(busy: false)
            self.refreshPassiveStatus()
            if success {
                let base = self.jailbreakManager.backend.kernelBaseValue
                let slide = self.jailbreakManager.backend.kernelSlideValue
                self.showAlert(
                    title: "Terminus Kernel R/W активен",
                    message: String(format: "Mach-O заголовок ядра прочитан через примитив.\nbase = 0x%llx\nslide = 0x%llx", base, slide)
                )
            } else {
                let reason = self.jailbreakManager.lastErrorMessage ?? "Неизвестная ошибка инициализации."
                self.showAlert(title: "Terminus не запустился", message: reason)
            }
        }
    }

    @objc private func stopTapped(_ sender: UIButton) {
        jailbreakManager.stopKernelAccess { [weak self] success in
            guard let self = self else { return }
            self.updateButtons(busy: self.jailbreakManager.isBusy)
            self.refreshPassiveStatus()
            if !success {
                let reason = self.jailbreakManager.lastErrorMessage ?? "Ошибка krw_deinit."
                self.showAlert(title: "Очистка ядра не завершена", message: reason)
            }
        }
    }

    @objc private func verifyTapped(_ sender: UIButton) {
        jailbreakManager.readKernelHeaderProof { [weak self] ok, summary in
            guard let self = self else { return }
            DiagnosticsManager.shared.log("[Verify] \(summary.replacingOccurrences(of: "\n", with: " | "))")
            self.showAlert(
                title: ok ? "Чтение ядра подтверждено" : "Чтение ядра не выполнено",
                message: summary
            )
        }
    }

    @objc private func bootstrapTapped(_ sender: UIButton) {
        guard !jailbreakManager.isBusy else { return }
        jailbreakManager.installBootstrap { [weak self] installed in
            guard let self = self else { return }
            if installed {
                self.showAlert(title: "Bootstrap", message: "Окружение /var/jb доступно.")
            } else {
                let reason = self.jailbreakManager.lastBootstrapMessage ??
                    "Bootstrap не установлен. Terminus даёт kernel R/W без rootless-окружения."
                self.showAlert(title: "Bootstrap", message: reason)
            }
        }
    }

    @objc private func shareLogsTapped(_ sender: UIButton) {
        _ = DiagnosticsManager.shared.writeLogsToDocuments()
        let logs = DiagnosticsManager.shared.formattedLogs()
        let items: [Any] = [logs.isEmpty ? "Лог пуст" : logs]
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // Обязательно для iPad (iPad16,1 — одна из целевых моделей Terminus).
        activity.popoverPresentationController?.sourceView = sender
        activity.popoverPresentationController?.sourceRect = sender.bounds
        present(activity, animated: true)
    }

    @objc private func clearLogsTapped(_ sender: UIButton) {
        DiagnosticsManager.shared.clearLogs()
        logTextView.text = ""
    }
}
