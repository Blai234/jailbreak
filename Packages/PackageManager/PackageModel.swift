import Foundation

// Файл намеренно называется PackageModel.swift, а не Package.swift:
// имя Package.swift зарезервировано для манифестов SwiftPM и путает инструменты.

struct Package {
    let id: String
    let name: String
    let version: String
    let source: String
    var isInstalled: Bool = false
    var dependencies: [String] = []
}

// MARK: - Package Manager

final class PackageManager {
    static let shared = PackageManager()

    private let lock = NSLock()
    private var packages: [String: Package] = [:]

    private init() {}

    convenience init(unshared: Bool) {
        self.init()
    }

    func register(_ package: Package) {
        lock.lock()
        packages[package.id] = package
        lock.unlock()
    }

    func allPackages() -> [Package] {
        lock.lock()
        defer { lock.unlock() }
        return packages.values.sorted { $0.id < $1.id }
    }

    /// Топологическая сортировка зависимостей с обнаружением циклов.
    /// Возвращает nil, если зависимость отсутствует или есть цикл.
    static func resolveInstallOrder(for rootID: String,
                                    available: [String: Package]) -> [String]? {
        var state: [String: Int] = [:] // 1 = в стеке, 2 = завершён
        var order: [String] = []

        func visit(_ id: String) -> Bool {
            if state[id] == 2 { return true }
            if state[id] == 1 { return false } // цикл зависимостей
            guard let pkg = available[id] else { return false } // нет пакета

            state[id] = 1
            for dep in pkg.dependencies {
                if !visit(dep) { return false }
            }
            state[id] = 2
            order.append(id)
            return true
        }

        guard visit(rootID) else { return nil }
        return order
    }

    func resolveInstallOrder(for id: String) -> [String]? {
        lock.lock()
        let snapshot = packages
        lock.unlock()
        return Self.resolveInstallOrder(for: id, available: snapshot)
    }

    /// Реальная установка возможна только при наличии dpkg в работающем бутстрапе.
    /// Без него метод возвращает false и пишет причину в журнал, а не имитирует успех.
    func install(_ package: Package, completion: @escaping (Bool) -> Void) {
        guard let order = resolveInstallOrder(for: package.id) else {
            DiagnosticsManager.shared.log("[Packages] Не удалось разрешить зависимости пакета \(package.id).")
            DispatchQueue.main.async { completion(false) }
            return
        }

        let dpkgJB = "/var/jb/usr/bin/dpkg"
        let dpkgRoot = "/usr/bin/dpkg"
        let fm = FileManager.default
        let hasDpkg = fm.isExecutableFile(atPath: dpkgJB) || fm.isExecutableFile(atPath: dpkgRoot)

        guard hasDpkg, RPJKrwIsReady(), !order.isEmpty else {
            DiagnosticsManager.shared.log(
                "[Packages] Установка \(package.id) невозможна: нет активного rootless-бутстрапа (dpkg) и/или сессии ядра. Пакеты не имитируются."
            )
            DispatchQueue.main.async { completion(false) }
            return
        }

        // Исполнитель установки через dpkg/launchd намеренно не активирован без
        // привилегий root и sandbox escape — честно сообщаем об отсутствии бэкенда.
        DiagnosticsManager.shared.log(
            "[Packages] dpkg найден, но исполнитель установки без root/launchd не подключён. \(package.id) не установлен."
        )
        DispatchQueue.main.async { completion(false) }
    }

    func remove(_ package: Package, completion: @escaping (Bool) -> Void) {
        DiagnosticsManager.shared.log("[Packages] Удаление \(package.id) требует dpkg в активном bootstrap.")
        DispatchQueue.main.async { completion(false) }
    }
}
