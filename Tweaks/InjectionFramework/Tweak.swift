// Tweak - модель расширения (единственное определение struct Tweak в проекте)

import Foundation

struct Tweak {
    let id: String
    let name: String
    let bundleIdentifier: String
    let dylibPath: String?
    var isEnabled: Bool = false
    var configuration: [String: Any] = [:]

    init(id: String, name: String, bundleIdentifier: String, dylibPath: String? = nil) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.dylibPath = dylibPath
    }

    /// Меняет только флаг модели. Реальное внедрение dylib в целевой процесс
    /// выполняется отдельным injector-компонентом (см. JailbreakManager.installTweak).
    mutating func enable() {
        isEnabled = true
    }

    mutating func disable() {
        isEnabled = false
    }
}
