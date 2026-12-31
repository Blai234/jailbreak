import Foundation
import Compression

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



// MARK: - Sileo Installer

/// Этап установки Sileo — отображается на экране установщика и в логе.
enum SileoInstallStage: Int, CaseIterable {
    case kernel = 0
    case download
    case unpack
    case install
    case respring

    var title: String {
        switch self {
        case .kernel:
            return "Сессия Terminus (Kernel R/W)"
        case .download:
            return "Загрузка Sileo 2.5.1 (.deb)"
        case .unpack:
            return "Распаковка пакета (ar → tar/xz/gzip)"
        case .install:
            return "Установка в /var/jb"
        case .respring:
            return "Респринг SpringBoard"
        }
    }
}

/// Делегат загрузки .deb с прогрессом.
final class SileoDownloadDelegate: NSObject, URLSessionDataDelegate {
    var onProgress: ((Double) -> Void)?
    var onFinish: ((Data?, Error?) -> Void)?

    private var buffer = Data()
    private var expectedLength: Int64 = -1
    private var httpError: String?

    func start(request: URLRequest, session: URLSession) {
        let task = session.dataTask(with: request)
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            httpError = "HTTP \(http.statusCode)"
            completionHandler(.cancel)
            return
        }
        expectedLength = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        if expectedLength > 0 {
            onProgress?(min(1.0, Double(buffer.count) / Double(expectedLength)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let failure: Error?
        if let httpError = httpError {
            failure = NSError(domain: "SileoInstaller", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Сервер вернул \(httpError)"])
        } else {
            failure = error
        }
        let data: Data? = (failure == nil) ? buffer : nil
        onFinish?(data, failure)
        session.finishTasksAndInvalidate()
    }
}

/// Установщик Sileo: скачивает официальный rootless .deb (2.5.1, iphoneos-arm64),
/// разбирает ar-контейнер, распаковывает data.tar (tar / tar.gz) и раскладывает
/// файлы в /var/jb. Никаких «успехов по таймеру»: каждый шаг возвращает реальный
/// результат, ошибки честно попадают в лог и на экран установщика.
final class SileoInstaller {
    static let packageVersion = "2.5.1"
    static let packageIdentifier = "org.coolstar.sileo"
    static let sileoPackageURL = URL(string: "https://github.com/Sileo/Sileo/releases/download/2.5.1/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb")!
    static let installRoot = "/var/jb"

    let workDirectory: URL

    private var downloadSession: URLSession?
    private var downloadDelegate: SileoDownloadDelegate?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        workDirectory = base.appendingPathComponent("SileoInstaller", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    // MARK: Скачивание .deb

    func downloadPackage(progress: @escaping (Double) -> Void,
                         completion: @escaping (URL?, String?) -> Void) {
        let delegate = SileoDownloadDelegate()
        delegate.onProgress = { value in
            DispatchQueue.main.async { progress(value) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        downloadSession = session
        downloadDelegate = delegate
        delegate.onFinish = { [weak self] data, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.downloadSession = nil
                self.downloadDelegate = nil
                if let error = error {
                    completion(nil, "Сеть: \(error.localizedDescription)")
                    return
                }
                guard let data = data, data.count >= 8,
                      Data(data.prefix(8)) == Data("!<arch>\n".utf8) else {
                    completion(nil, "Сервер вернул не .deb (нет сигнатуры ar)")
                    return
                }
                let fileURL = self.workDirectory.appendingPathComponent("sileo-\(Self.packageVersion).deb")
                do {
                    try data.write(to: fileURL, options: .atomic)
                    completion(fileURL, nil)
                } catch {
                    completion(nil, "Не удалось сохранить .deb: \(error.localizedDescription)")
                }
            }
        }
        var request = URLRequest(url: Self.sileoPackageURL)
        request.timeoutInterval = 120
        delegate.start(request: request, session: session)
    }

    // MARK: Разбор ar-контейнера .deb

    static func arMembers(of data: Data) -> [(name: String, payload: Data)]? {
        guard data.count >= 8, Data(data.prefix(8)) == Data("!<arch>\n".utf8) else { return nil }
        var members: [(name: String, payload: Data)] = []
        var offset = 8
        let total = data.count
        while offset + 60 <= total {
            let header = data.subdata(in: offset..<(offset + 60))
            guard let text = String(data: header, encoding: .ascii), text.count >= 58 else { return nil }
            let nameField = String(text.prefix(16)).trimmingCharacters(in: .whitespaces)
            let sizeField = String(text.dropFirst(48).prefix(10)).trimmingCharacters(in: .whitespaces)
            guard let size = Int(sizeField), size >= 0 else { return nil }
            let name = nameField.hasSuffix("/") ? String(nameField.dropLast()) : nameField
            let start = offset + 60
            guard start + size <= total else { return nil }
            members.append((name: name, payload: data.subdata(in: start..<(start + size))))
            offset = start + size
            if size % 2 == 1 { offset += 1 }
        }
        return members
    }

    // MARK: Распаковка data.tar в staging

    func unpackPackage(at debURL: URL,
                       log: @escaping (String) -> Void,
                       completion: @escaping (URL?, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try Data(contentsOf: debURL)
                guard let members = Self.arMembers(of: data) else {
                    DispatchQueue.main.async { completion(nil, "Не удалось разобрать ar-контейнер .deb") }
                    return
                }
                log("deb: \(data.count) байт; члены ar: \(members.map { $0.name }.joined(separator: ", "))")
                guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
                    DispatchQueue.main.async { completion(nil, "В .deb нет члена data.tar") }
                    return
                }
                let tarData: Data
                if dataMember.name.hasSuffix(".gz") {
                    guard let inflated = Self.gunzip(dataMember.payload) else {
                        DispatchQueue.main.async { completion(nil, "gzip data.tar не распаковался") }
                        return
                    }
                    tarData = inflated
                } else if dataMember.name.hasSuffix(".xz") {
                    guard let inflated = Self.unxz(dataMember.payload) else {
                        DispatchQueue.main.async { completion(nil, "xz data.tar не распаковался (LZMA2/xz через Compression)") }
                        return
                    }
                    tarData = inflated
                } else if dataMember.name.hasSuffix(".tar") {
                    tarData = dataMember.payload
                } else {
                    let suffix = dataMember.name.replacingOccurrences(of: "data.tar", with: "")
                    DispatchQueue.main.async {
                        completion(nil, "Сжатие data.tar\(suffix) пока не поддерживается (поддерживаются xz, gzip и несжатый tar)")
                    }
                    return
                }
                log("\(dataMember.name): \(dataMember.payload.count) байт → tar \(tarData.count) байт")
                let staging = self.workDirectory.appendingPathComponent("staging", isDirectory: true)
                try? FileManager.default.removeItem(at: staging)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let files = try Self.extractTar(tarData, into: staging, log: log)
                log("staging готов: \(files) файлов")
                DispatchQueue.main.async { completion(staging, nil) }
            } catch {
                DispatchQueue.main.async { completion(nil, error.localizedDescription) }
            }
        }
    }

    // MARK: gzip и xz (через Compression framework)

    static func gunzip(_ gz: Data) -> Data? {
        let bytes = [UInt8](gz)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var pos = 10
        if flags & 0x04 != 0 {
            guard pos + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8)
            pos += 2 + xlen
        }
        if flags & 0x08 != 0 {
            while pos < bytes.count, bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x10 != 0 {
            while pos < bytes.count, bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x02 != 0 { pos += 2 }
        guard pos < bytes.count else { return nil }
        return inflateRawDeflate(Data(bytes[pos...]))
    }

    static func inflateRawDeflate(_ input: Data) -> Data? {
        return decompress(input, algorithm: COMPRESSION_ZLIB)
    }

    /// Разжимает поток .xz (LZMA2 в контейнере xz). Начиная с iOS 9 libcompression
    /// (COMPRESSION_LZMA) принимает именно xz-контейнер — это официально
    /// документированный формат Apple Compression framework.
    static func unxz(_ xz: Data) -> Data? {
        let magic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
        guard xz.count > magic.count, Array(xz.prefix(magic.count)) == magic else { return nil }
        return decompress(xz, algorithm: COMPRESSION_LZMA)
    }

    /// Потоковая распаковка через libcompression: COMPRESSION_ZLIB — сырой
    /// DEFLATE (RFC 1951), COMPRESSION_LZMA — LZMA2 в контейнере .xz.
    static func decompress(_ input: Data, algorithm: compression_algorithm) -> Data? {
        guard !input.isEmpty else { return nil }
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { scratch.deallocate() }
        var stream = compression_stream(dst_ptr: scratch, dst_size: 0,
                                        src_ptr: UnsafePointer(scratch), src_size: 0,
                                        state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }
        let chunk = 64 * 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }
        var output = Data()
        var status = COMPRESSION_STATUS_OK
        var failed = false
        input.withUnsafeBytes { raw in
            guard let srcBase = raw.bindMemory(to: UInt8.self).baseAddress else {
                failed = true
                return
            }
            stream.src_ptr = srcBase
            stream.src_size = input.count
            while true {
                stream.dst_ptr = dst
                stream.dst_size = chunk
                let srcBefore = stream.src_size
                status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.dst_size
                if produced > 0 {
                    output.append(dst, count: produced)
                }
                if status == COMPRESSION_STATUS_END { break }
                if status == COMPRESSION_STATUS_ERROR {
                    failed = true
                    break
                }
                // COMPRESSION_STATUS_OK без прогресса — не зацикливаемся на обрезанных данных.
                if produced == 0 && stream.src_size == srcBefore { break }
            }
        }
        if failed { return nil }
        if status != COMPRESSION_STATUS_END && status != COMPRESSION_STATUS_OK { return nil }
        return output
    }

    // MARK: tar

    private static func tarString(_ header: [UInt8], _ start: Int, _ length: Int) -> String {
        let end = min(start + length, header.count)
        guard start < end else { return "" }
        let bytes = header[start..<end].prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static func tarOctal(_ header: [UInt8], _ start: Int, _ length: Int) -> Int? {
        let end = min(start + length, header.count)
        guard start < end else { return nil }
        var text = ""
        for b in header[start..<end] {
            if b == 0 || b == 32 { continue }
            text.append(Character(UnicodeScalar(b)))
        }
        return text.isEmpty ? nil : Int(text, radix: 8)
    }

    private static func normalizeTarPath(_ raw: String) -> String? {
        var path = raw
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasPrefix("/") { path.removeFirst(1) }
        if path == "var" || path == "var/jb" { return nil }
        if path.hasPrefix("var/jb/") { path = String(path.dropFirst("var/jb/".count)) }
        if path.isEmpty { return nil }
        let comps = path.split(separator: "/")
        if comps.contains(where: { $0 == ".." }) { return nil }
        return comps.joined(separator: "/")
    }

    /// Извлекает tar в каталог root; пути вида var/jb/... трактуются относительно /var/jb.
    static func extractTar(_ data: Data, into root: URL, log: (String) -> Void) throws -> Int {
        let fm = FileManager.default
        var offset = 0
        let total = data.count
        var files = 0
        var dirs = 0
        var longName: String?
        var paxPath: String?
        while offset + 512 <= total {
            let headerData = data.subdata(in: offset..<(offset + 512))
            let h = [UInt8](headerData)
            if h.allSatisfy({ $0 == 0 }) { break }

            let rawName = tarString(h, 0, 100)
            let mode = tarOctal(h, 100, 8) ?? 0o644
            let size = tarOctal(h, 124, 12) ?? 0
            let type = h[156]
            let linkName = tarString(h, 157, 100)
            let prefix = tarString(h, 345, 155)

            let payloadStart = offset + 512
            guard payloadStart + size <= total else {
                throw NSError(domain: "SileoInstaller", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Обрезанный tar: запись выходит за пределы архива"])
            }
            let payload = data.subdata(in: payloadStart..<(payloadStart + size))
            offset = payloadStart + ((size + 511) / 512) * 512

            // GNU longname (L = 76) и PAX-заголовки (x = 120, g = 103)
            if type == 76 {
                if let s = String(data: payload, encoding: .utf8) {
                    longName = s.replacingOccurrences(of: "\0", with: "")
                }
                continue
            }
            if type == 120 || type == 103 {
                if let s = String(data: payload, encoding: .utf8) {
                    for line in s.split(separator: "\n") {
                        if let range = line.range(of: " path=") {
                            paxPath = String(line[range.upperBound...])
                        }
                    }
                }
                continue
            }

            var entryName = prefix.isEmpty ? rawName : prefix + "/" + rawName
            if let name = longName { entryName = name; longName = nil }
            if let name = paxPath { entryName = name; paxPath = nil }
            guard let relPath = normalizeTarPath(entryName) else { continue }
            let destination = root.appendingPathComponent(relPath)

            switch type {
            case 48, 0: // '0' — обычный файл, 0 — старый формат
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try payload.write(to: destination, options: .atomic)
                try? fm.setAttributes([.posixPermissions: NSNumber(value: mode & 0o7777)],
                                      ofItemAtPath: destination.path)
                files += 1
            case 53: // '5' — каталог
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                dirs += 1
            case 50: // '2' — символическая ссылка
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: linkName)
                files += 1
            case 49: // '1' — жёсткая ссылка: копируем уже распакованную цель
                if let targetRel = normalizeTarPath(linkName) {
                    let src = root.appendingPathComponent(targetRel)
                    try? fm.removeItem(at: destination)
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.copyItem(at: src, to: destination)
                    files += 1
                }
            default:
                break
            }
        }
        log("tar: файлов \(files), каталогов \(dirs)")
        return files
    }

    // MARK: Раскладка в /var/jb

    func installToJB(stagingDir: URL,
                     log: @escaping (String) -> Void,
                     completion: @escaping (Bool, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.performInstall(stagingDir: stagingDir, log: log)
            DispatchQueue.main.async { completion(result.0, result.1) }
        }
    }

    private func performInstall(stagingDir: URL, log: (String) -> Void) -> (Bool, String?) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: Self.installRoot, isDirectory: true)
        do {
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: root.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else {
                    return (false, "\(Self.installRoot) существует, но это не каталог")
                }
            } else {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
            }
        } catch {
            return (false, "Не удалось создать \(Self.installRoot): \(error.localizedDescription). " +
                "Sandbox приложения не пишет в /var без rootless-bootstrap или sandbox escape.")
        }
        guard fm.isWritableFile(atPath: root.path) else {
            return (false, "Каталог \(Self.installRoot) недоступен для записи из sandbox приложения.")
        }
        do {
            guard let enumerator = fm.enumerator(at: stagingDir, includingPropertiesForKeys: nil) else {
                return (false, "staging-каталог пуст")
            }
            let prefix = stagingDir.standardizedFileURL.path + "/"
            var copied = 0
            while let src = enumerator.nextObject() as? URL {
                let srcPath = src.standardizedFileURL.path
                guard srcPath.hasPrefix(prefix) else { continue }
                let rel = String(srcPath.dropFirst(prefix.count))
                let dst = root.appendingPathComponent(rel)
                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: srcPath, isDirectory: &isDir)
                if exists && isDir.boolValue {
                    try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                    continue
                }
                if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: srcPath) {
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: dst)
                    try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: linkTarget)
                    continue
                }
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
                copied += 1
            }
            log("скопировано файлов в \(Self.installRoot): \(copied)")
            let appInfo = root.appendingPathComponent("Applications/Sileo.app/Info.plist")
            if fm.fileExists(atPath: appInfo.path) {
                return (true, nil)
            }
            return (false, "Файлы скопированы (\(copied)), но \(Self.installRoot)/Applications/Sileo.app не найден")
        } catch {
            return (false, "Запись в \(Self.installRoot): \(error.localizedDescription)")
        }
    }
}
