import AppKit
import CryptoKit
import Darwin
import Security

enum AppUpdate {
    private static let bundleID = "local.readwrite.markdown"
    static let helperArgument = "--install-prism-update"
    private static let signatureName = "update.sig"
    private static let archiveName = "update.zip"
    private static let temporaryPrefix = "Prism-update-"
    private static let maxArchiveSize = 256 * 1024 * 1024

    enum Failure: LocalizedError {
        case download, signature, contents, running

        var errorDescription: String? {
            switch self {
            case .download: "Не удалось скачать архив обновления."
            case .signature: "Подпись архива обновления не прошла проверку."
            case .contents: "Архив содержит неподходящую версию Prism."
            case .running: "Prism всё ещё работает. Обновление отложено."
            }
        }
    }

    struct Pending: Equatable {
        let folder: URL
        let version: String

        func scheduleAfterQuit(in bundle: Bundle = .main) throws {
            guard let executable = bundle.executableURL else { throw Failure.contents }
            let helper = Process()
            helper.executableURL = executable
            helper.arguments = [AppUpdate.helperArgument, String(ProcessInfo.processInfo.processIdentifier), folder.path, version]
            try helper.run()
        }
    }

    static func canUpdate(_ bundle: Bundle = .main) -> Bool {
        let manager = FileManager.default
        let location = bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let parent = location.deletingLastPathComponent()
        let applications = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                            manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
        return location.lastPathComponent == "Prism.app" && bundle.bundleIdentifier == bundleID
            && applications.contains { $0.resolvingSymlinksInPath().path == parent.path }
            && manager.isWritableFile(atPath: parent.path)
            && bundle.url(forResource: "PrismSigning", withExtension: "pem") != nil
    }

    static func download(_ release: ProjectLinks.Release, bundle: Bundle = .main) async throws -> Pending {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(temporaryPrefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let version = String(release.tag_name.dropFirst())
            try await download(release.downloadURL(asset: ProjectLinks.archiveName + ".sig"),
                               to: folder.appendingPathComponent(signatureName), maximumSize: 1024)
            try await download(release.downloadURL(asset: ProjectLinks.archiveName),
                               to: folder.appendingPathComponent(archiveName), maximumSize: maxArchiveSize)
            try verify(folder, bundle: bundle)
            return Pending(folder: folder, version: version)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func download(_ url: URL, to destination: URL, maximumSize: Int) async throws {
        let (temporary, reply) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 90))
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let response = reply as? HTTPURLResponse, response.statusCode == 200,
              let source = response.url, source.scheme == "https",
              let host = source.host, host == "github.com" || host.hasSuffix(".githubusercontent.com"),
              let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maximumSize else { throw Failure.download }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static func verify(_ folder: URL, bundle: Bundle) throws {
        guard let certificateURL = bundle.url(forResource: "PrismSigning", withExtension: "pem"),
              let pem = try? String(contentsOf: certificateURL, encoding: .utf8),
              let der = Data(base64Encoded: pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()),
              let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let publicKey = SecCertificateCopyKey(certificate) else { throw Failure.signature }

        let signature = try Data(contentsOf: folder.appendingPathComponent(signatureName))
        let archive = try FileHandle(forReadingFrom: folder.appendingPathComponent(archiveName))
        defer { try? archive.close() }
        var hash = SHA256()
        var size = 0
        while let block = try archive.read(upToCount: 1024 * 1024), !block.isEmpty {
            size += block.count
            guard size <= maxArchiveSize else { throw Failure.contents }
            hash.update(data: block)
        }
        guard signature.count == SecKeyGetBlockSize(publicKey),
              SecKeyVerifySignature(publicKey, .rsaSignatureDigestPKCS1v15SHA256,
                                    Data(hash.finalize()) as CFData, signature as CFData, nil) else {
            throw Failure.signature
        }
    }

    static func install(arguments: [String], bundle: Bundle = .main) throws {
        let manager = FileManager.default
        guard arguments.count == 5, let processID = Int32(arguments[2]), processID > 1,
              bundle.bundleIdentifier == bundleID, bundle.bundleURL.lastPathComponent == "Prism.app",
              let current = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let installed = ProjectLinks.Version(current), let next = ProjectLinks.Version(arguments[4]),
              installed < next else { throw Failure.contents }

        let folder = URL(fileURLWithPath: arguments[3]).resolvingSymlinksInPath()
        guard folder.lastPathComponent.hasPrefix(temporaryPrefix),
              folder.deletingLastPathComponent().path == manager.temporaryDirectory.resolvingSymlinksInPath().path else {
            throw Failure.contents
        }
        defer { try? manager.removeItem(at: folder) }
        try verify(folder, bundle: bundle)
        let target = bundle.bundleURL.resolvingSymlinksInPath()
        let stage = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: target, create: true)
        defer { try? manager.removeItem(at: stage) }
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", folder.appendingPathComponent(archiveName).path, stage.path]
        try unpack.run()
        unpack.waitUntilExit()

        let candidate = stage.appendingPathComponent("Prism.app")
        let info = Bundle(url: candidate)
        guard unpack.terminationStatus == 0, info?.bundleIdentifier == bundleID,
              info?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == arguments[4],
              let originalKey = bundle.url(forResource: "PrismSigning", withExtension: "pem"),
              let replacementKey = info?.url(forResource: "PrismSigning", withExtension: "pem"),
              try Data(contentsOf: originalKey) == Data(contentsOf: replacementKey) else { throw Failure.contents }

        for _ in 0..<120 {
            if kill(processID, 0) == -1, errno == ESRCH { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard kill(processID, 0) == -1, errno == ESRCH,
              !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: {
                  $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                      && $0.bundleURL?.resolvingSymlinksInPath().path == target.path
              }) else { throw Failure.running }
        guard renameatx_np(AT_FDCWD, target.path, AT_FDCWD, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
