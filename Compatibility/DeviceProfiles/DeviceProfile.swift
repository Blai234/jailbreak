import Foundation

// MARK: - Compatibility Status

enum CompatibilityStatus: String {
    case supported
    case requiresVerification
    case unsupported

    var localizedTitle: String {
        switch self {
        case .supported: return "Поддерживается (проверено upstream)"
        case .requiresVerification: return "В диапазоне 27.0–27.2.1 (проверка на устройстве)"
        case .unsupported: return "Не поддерживается"
        }
    }

    static func check(iOSVersion: String, build: String, machine: String = "") -> CompatibilityStatus {
        guard let v = versionTuple(iOSVersion) else {
            return .unsupported
        }

        let code = v.major * 10_000 + v.minor * 100 + v.patch
        let ios2700 = 270_000
        let ios2730 = 270_300

        // Уязвимость ANE (PlanarMap 0x581) и утечка LZFSE для KASLR
        // закрыты Apple в iOS 27.3 beta 1 (24C5037i). iOS 26.x не уязвим.
        if code < ios2700 || code >= ios2730 || build.hasPrefix("24C5037") {
            return .unsupported
        }

        if !machine.isEmpty && validatedPairs.contains("\(machine)|\(build)") {
            return .supported
        }

        // Если модель устройства не передана, опираемся на известные билды.
        if machine.isEmpty && validatedBuilds.contains(build) {
            return .supported
        }

        // Terminus не использует таблицу оффсетов: он выводит layout из точного
        // kernelcache и живой геометрии ANE и fail-closed при неподдерживаемом layout.
        return .requiresVerification
    }

    static func versionTuple(_ string: String) -> (major: Int, minor: Int, patch: Int)? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 && parts.count <= 3 else { return nil }
        guard let major = Int(parts[0]), let minor = Int(parts[1]), major >= 0, minor >= 0 else {
            return nil
        }
        var patch = 0
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            patch = parsedPatch
        }
        return (major, minor, patch)
    }

    private static let validatedBuilds: Set<String> = [
        "24A446",    // iOS 27.0.1 (upstream hardware validation)
        "24A94425",  // iOS 27.1
        "24B156",    // iOS 27.2.1
    ]

    /// Пары Device/Build, для которых upstream Terminus подтвердил работу на железе.
    private static let validatedPairs: Set<String> = [
        "iPad16,1|24B156",
        "iPhone12,1|24B156",
        "iPhone12,3|24B156",
        "iPhone12,5|24B156",
        "iPhone12,8|24A446",
        "iPhone12,8|24B156",
        "iPhone19,2|24A446",
        "iPhone19,4|24A94425",
    ]
}

// MARK: - Device Profile (единственное определение во всём проекте)

struct DeviceProfile {
    /// Аппаратная модель из hw.machine, например "iPhone12,1".
    let machine: String
    /// Версия iOS, например "27.2.1".
    let iOSVersion: String
    /// Номер сборки из kern.osversion, например "24B156".
    let buildNumber: String
    /// UUID kernelcache (не выдумывается; заполняется только если известен извне).
    let kernelcacheUUID: String?
    let compatibility: CompatibilityStatus

    var model: String { machine }
    var identifier: String { "\(machine)-\(buildNumber)" }
    var isSupported: Bool { compatibility == .supported }

    /// Read-only KRW diagnostics may run for requiresVerification profiles,
    /// but kernel-changing operations require an upstream hardware record.
    var allowsKernelChanges: Bool { compatibility == .supported }

    var kernelChangesBlockedReason: String? {
        guard !allowsKernelChanges else { return nil }
        if compatibility == .requiresVerification {
            return "Устройство \(machine)/\(buildNumber) требует проверки layout на железе. " +
                "Запись в ядро, bootstrap, Sileo и trust cache отключены; " +
                "диагностика Kernel R/W остаётся доступной."
        }
        return "Устройство \(machine)/\(buildNumber) не поддерживается. " +
            "Операции записи в ядро отключены."
    }

    init(machine: String,
         iOSVersion: String,
         buildNumber: String,
         kernelcacheUUID: String? = nil,
         compatibility: CompatibilityStatus? = nil) {
        self.machine = machine
        self.iOSVersion = iOSVersion
        self.buildNumber = buildNumber
        self.kernelcacheUUID = kernelcacheUUID
        self.compatibility = compatibility ?? CompatibilityStatus.check(
            iOSVersion: iOSVersion,
            build: buildNumber,
            machine: machine
        )
    }

    /// Реальные параметры текущего устройства (sysctl hw.machine / kern.osversion).
    static func current() -> DeviceProfile {
        let machine = RPJSystemInfoValue("hw.machine")
        let build = RPJSystemInfoValue("kern.osversion")
        let osv = ProcessInfo.processInfo.operatingSystemVersion
        let version = osv.patchVersion > 0
            ? "\(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion)"
            : "\(osv.majorVersion).\(osv.minorVersion)"

        return DeviceProfile(
            machine: machine.isEmpty ? "unknown" : machine,
            iOSVersion: version,
            buildNumber: build.isEmpty ? "unknown" : build
        )
    }

    static func getProfile(forDevice: String, iOSVersion: String, build: String) -> DeviceProfile {
        return DeviceProfile(machine: forDevice, iOSVersion: iOSVersion, buildNumber: build)
    }
}

// MARK: - Исследовательские JSON-профили Terminus

/// Файлы device_profiles/*.json — это исследовательские свидетельства upstream.
/// Сам Terminus при работе их НЕ загружает (он выводит адреса из kernelcache).
struct ResearchDeviceProfile: Decodable {
    let schema: Int?
    let machine: String
    let build: String
    let status: String
    let runtimeValidated: Bool?
    let kernelSHA256: String?

    enum CodingKeys: String, CodingKey {
        case schema, machine, build, status
        case runtimeValidated = "runtime_validated"
        case kernelSHA256 = "kernel_sha256"
    }

    static func loadBundled(bundle: Bundle = .main) -> [ResearchDeviceProfile] {
        let urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        let decoder = JSONDecoder()
        var result: [ResearchDeviceProfile] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url),
                  let profile = try? decoder.decode(ResearchDeviceProfile.self, from: data),
                  !profile.machine.isEmpty, !profile.build.isEmpty else {
                continue
            }
            result.append(profile)
        }
        return result.sorted {
            ($0.machine, $0.build) < ($1.machine, $1.build)
        }
    }
}
