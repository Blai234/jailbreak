import Foundation

// MARK: - Bootstrap Manager

/// Отвечает за проверку окружения /var/jb.
/// ВАЖНО (по коду upstream Terminus): Terminus даёт только kernel read/write
/// (ANE -> KASLR -> socket carrier). Он НЕ включает rootless bootstrap `/var/jb`,
/// launchd-injection, trust-cache подмену или ElleKit, которые есть в Dopamine.
/// Поэтому менеджер больше не рисует "/var/jb installed = true" по таймеру.
final class BootstrapManager {
    private let lock = NSLock()
    private let kernelReadyProvider: () -> Bool
    private var _lastErrorMessage: String?
    private var _environmentPath: String = ""

    private let jbRoot = "/var/jb"

    init(kernelReadyProvider: @escaping () -> Bool = { RPJKrwIsReady() }) {
        self.kernelReadyProvider = kernelReadyProvider
    }

    var lastErrorMessage: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastErrorMessage
    }

    private func setError(_ message: String?) {
        lock.lock()
        _lastErrorMessage = message
        lock.unlock()
    }

    /// Честная попытка установки: без интегрированного rootless-пакета и механизма
    /// доверия кодовой подписи установка /var/jb не имитируется.
    func installBootstrap(completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion(false) }
                return
            }

            guard self.kernelReadyProvider() else {
                let message = "Сначала запустите сессию ядра Terminus (Kernel R/W), затем повторите проверку."
                self.setError(message)
                DiagnosticsManager.shared.log("[Bootstrap] \(message)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            let message = JailbreakError.bootstrapPayloadMissing.localizedDescription + " " +
                "Terminus обеспечивает kernel R/W и persistent socket carrier. Для полноценного rootless-окружения " +
                "(/var/jb, dpkg/apt, trust cache и запуск launch daemons) нужен отдельный интегрированный бутстрап " +
                "и выход из sandbox приложения, которых в текущей сборке нет. Статус ядра (krw_is_ready) при этом реальный."
            self.setError(message)
            DiagnosticsManager.shared.log("[Bootstrap] \(message)")
            DispatchQueue.main.async { completion(false) }
        }
    }

    func removeBootstrap(completion: @escaping (Bool) -> Void) {
        // Никакого фейкового удаления: проверяем реальное состояние каталога.
        let stillExists = FileManager.default.fileExists(atPath: jbRoot)
        lock.lock()
        _environmentPath = stillExists ? jbRoot : ""
        _lastErrorMessage = stillExists
            ? "Каталог \(jbRoot) присутствует, но удаление без реального менеджера bootstrap не выполнялось."
            : nil
        lock.unlock()
        DiagnosticsManager.shared.log("[Bootstrap] removeBootstrap: /var/jb present=\(stillExists)")
        DispatchQueue.main.async { completion(!stillExists) }
    }

    func isBootstrapInstalled() -> Bool {
        // В обычном sandbox iOS доступ к /var/jb может быть закрыт даже на взломанном
        // устройстве — поэтому это лишь индикатор видимости файловой системы.
        let exists = FileManager.default.fileExists(atPath: jbRoot)
        lock.lock()
        _environmentPath = exists ? jbRoot : ""
        lock.unlock()
        return exists
    }

    func getEnvironmentPath() -> String {
        lock.lock()
        defer { lock.unlock() }
        return _environmentPath
    }

    func verifyEnvironment() -> Bool {
        guard isBootstrapInstalled() else { return false }
        return FileManager.default.isExecutableFile(atPath: "\(jbRoot)/usr/bin/dpkg")
    }
}
