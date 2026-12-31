import Foundation

// MARK: - Diagnostics Manager

final class DiagnosticsManager {
    static let shared = DiagnosticsManager()

    private let lock = NSLock()
    private var logs: [String] = []
    private let maxLogEntries = 5_000
    private var _onLog: ((String) -> Void)?
    private lazy var formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    var onLog: ((String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onLog
        }
        set {
            lock.lock()
            _onLog = newValue
            lock.unlock()
        }
    }

    func log(_ message: String) {
        lock.lock()
        let entry = "[\(formatter.string(from: Date()))] \(message)"
        logs.append(entry)
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
        let handler = _onLog
        lock.unlock()

        handler?(entry)
    }

    func getLogs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return logs
    }

    func formattedLogs() -> String {
        getLogs().joined(separator: "\n")
    }

    func clearLogs() {
        lock.lock()
        logs.removeAll()
        lock.unlock()
    }

    func diagnoseSystem() -> [String: Any] {
        let profile = DeviceProfile.current()
        let logCount = getLogs().count
        return [
            "jailbreakStatus": RPJKrwIsReady(),
            "iOSVersion": profile.iOSVersion,
            "buildNumber": profile.buildNumber,
            "machine": profile.machine,
            "compatibility": profile.compatibility.rawValue,
            "logCount": logCount,
        ]
    }

    /// Сохраняет логи в Documents, откуда их можно забрать через Files / 3uTools / UIFileSharingEnabled.
    func writeLogsToDocuments() -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let url = docs?.appendingPathComponent("RecPlay-KRW.log") else { return nil }
        do {
            try formattedLogs().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            log("Не удалось записать файл лога: \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Error Types

enum JailbreakError: Error, LocalizedError {
    case incompatibleVersion
    case kernelAccessFailed
    case cleanupFailed
    case bootstrapInstallFailed
    case bootstrapPayloadMissing
    case tweakInjectionUnavailable
    case invalidAddress
    case invalidSize
    case unsupportedDevice

    var errorDescription: String? {
        switch self {
        case .incompatibleVersion:
            return "Версия iOS устройства не поддерживается Terminus (нужна iOS 27.0–27.2.1; исправлено в 27.3 beta 1, 24C5037i)."
        case .kernelAccessFailed:
            return "Не удалось установить доступ к ядру через Terminus backend."
        case .cleanupFailed:
            return "Не удалось восстановить состояние ядра через krw_deinit."
        case .bootstrapInstallFailed:
            return "Установка bootstrap не выполнена."
        case .bootstrapPayloadMissing:
            return "Rootless-бутстрап (/var/jb) не входит в Terminus и не встроен в приложение."
        case .tweakInjectionUnavailable:
            return "Внедрение твиков требует компонента RemoteCall/launchd внедрения и подписи — одной записи krw_kwritebuf недостаточно."
        case .invalidAddress:
            return "Некорректный адрес ядра."
        case .invalidSize:
            return "Некорректный размер буфера."
        case .unsupportedDevice:
            return "Модель устройства не поддерживается."
        }
    }
}
