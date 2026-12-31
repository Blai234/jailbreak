import Foundation

// MARK: - Trust Manager

/// Проверяет наличие структурно корректной встроенной code signature в Mach-O 64
/// и ведёт список явно доверенных компонентов.
/// Раньше verifySignature возвращала `true` для любых байт — это исправлено.
final class TrustManager {
    static let shared = TrustManager()

    private let lock = NSLock()
    private var trustedIdentities: [String] = []
    private var trustedComponents: [String: Bool] = [:]

    private init() {}

    // Позволяет создавать независимые экземпляры в тестах.
    convenience init(unshared: Bool) {
        self.init()
    }

    func addTrustedComponent(_ identity: String) {
        guard !identity.isEmpty else { return }
        lock.lock()
        if !trustedIdentities.contains(identity) {
            trustedIdentities.append(identity)
        }
        trustedComponents[identity] = true
        lock.unlock()
    }

    func removeTrustedComponent(_ identity: String) {
        lock.lock()
        trustedIdentities.removeAll { $0 == identity }
        trustedComponents.removeValue(forKey: identity)
        lock.unlock()
    }

    func isComponentTrusted(_ identity: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return trustedComponents[identity] ?? false
    }

    func getTrustedIdentities() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return trustedIdentities
    }

    /// Проверяет, что data — Mach-O 64 и в load commands есть LC_CODE_SIGNATURE,
    /// чей superblob начинается с CSMAGIC_EMBEDDED_SIGNATURE (0xfade0cc0).
    /// Полная криптографическая проверка CMS у Apple отсутствует на не-jailbroken SDK
    /// без приватных фреймворков, но наличие и границы подписи проверяются честно.
    func verifySignature(_ data: Data, identity: String = "") -> Bool {
        return Self.hasValidEmbeddedSignature(data)
    }

    static func hasValidEmbeddedSignature(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 32 else { return false }

        func u32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }

        // MH_MAGIC_64 (0xfeedfacf little-endian)
        guard u32(0) == 0xfeedfacf else { return false }
        guard let ncmds = u32(16), let sizeofcmds = u32(20) else { return false }
        guard UInt64(sizeofcmds) <= UInt64(bytes.count - 32) else { return false }

        let endCommands = 32 + Int(sizeofcmds)
        var offset = 32
        let lcCodeSignature: UInt32 = 0x1d

        for _ in 0..<ncmds {
            guard offset + 8 <= endCommands else { return false }
            guard let cmd = u32(offset), let cmdsize = u32(offset + 4), cmdsize >= 8 else { return false }
            guard UInt64(cmdsize) <= UInt64(endCommands - offset) else { return false }

            if cmd == lcCodeSignature {
                guard cmdsize >= 16,
                      let dataoff = u32(offset + 8),
                      let datasize = u32(offset + 12) else { return false }

                let start = Int(dataoff)
                let size = Int(datasize)
                guard start >= 32, size >= 12, start + size <= bytes.count else { return false }

                // CSMAGIC_EMBEDDED_SIGNATURE = 0xfade0cc0 (big-endian magic on disk)
                return bytes[start] == 0xfa
                    && bytes[start + 1] == 0xde
                    && bytes[start + 2] == 0x0c
                    && bytes[start + 3] == 0xc0
            }

            offset += Int(cmdsize)
        }
        return false
    }
}
