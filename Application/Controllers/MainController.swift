import UIKit

// MARK: - Main View Controller

final class MainController: UIViewController {
    private let jailbreakManager: JailbreakManager

    private let scrollView = UIScrollView()
    private let stackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let statusView = JailbreakStatusView()
    private let deviceInfoCard = DeviceInfoCard()

    private lazy var startButton: UIButton = makeButton(
        title: "Start Terminus (Kernel R/W)",
        background: .systemGreen,
        action: #selector(startTapped(_:))
    )
    private lazy var stopButton: UIButton = makeButton(
        title: "Stop и восстановить ядро (krw_deinit)",
        background: .systemRed,
        action: #selector(stopTapped(_:))
    )
    private lazy var verifyButton: UIButton = makeButton(
        title: "Проверить чтение Mach-O ядра",
        background: .systemBlue,
        action: #selector(verifyTapped(_:))
    )
    private lazy var bootstrapButton: UIButton = makeButton(
        title: "Проверить Rootless Bootstrap (/var/jb)",
        background: .systemIndigo,
        action: #selector(bootstrapTapped(_:))
    )
    private lazy var shareLogsButton: UIButton = makeButton(
        title: "Поделиться логами",
        background: .systemGray,
        action: #selector(shareLogsTapped(_:))
    )
    private lazy var clearLogsButton: UIButton = makeButton(
        title: "Очистить лог",
        background: .systemGray2,
        action: #selector(clearLogsTapped(_:))
    )

    private let warningLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12)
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
        tv.backgroundColor = .secondarySystemBackground
        tv.layer.cornerRadius = 10
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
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
        view.backgroundColor = .systemBackground

        setupLayout()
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

    private func makeButton(title: String, background: UIColor, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = background
        button.layer.cornerRadius = 10
        button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let actionsRow = UIStackView(arrangedSubviews: [shareLogsButton, clearLogsButton])
        actionsRow.axis = .horizontal
        actionsRow.spacing = 10
        actionsRow.distribution = .fillEqually

        stackView.addArrangedSubview(statusView)
        stackView.addArrangedSubview(deviceInfoCard)
        stackView.addArrangedSubview(startButton)
        stackView.addArrangedSubview(stopButton)
        stackView.addArrangedSubview(verifyButton)
        stackView.addArrangedSubview(bootstrapButton)
        stackView.addArrangedSubview(actionsRow)
        stackView.addArrangedSubview(warningLabel)
        stackView.addArrangedSubview(logTextView)

        logTextView.heightAnchor.constraint(equalToConstant: 240).isActive = true
    }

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
        startButton.alpha = busy ? 0.5 : 1.0
        verifyButton.isEnabled = !busy
        verifyButton.alpha = busy ? 0.5 : 1.0
        bootstrapButton.isEnabled = !busy
        bootstrapButton.alpha = busy ? 0.5 : 1.0
        // Stop всегда активен: krw_deinit может потребоваться сразу после сбоя/сворачивания.
        stopButton.isEnabled = true
        stopButton.alpha = 1.0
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
