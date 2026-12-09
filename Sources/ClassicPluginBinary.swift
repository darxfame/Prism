import Foundation
import Darwin

// Only a bounded inspection of Mach-O/PE headers. No part of the file runs.
enum ClassicPluginBinary {
    enum Failure: LocalizedError, Equatable {
        case unreadable, malformed, windows, unsupportedFormat, wrongArchitecture, notLibrary, notMacOS, changed, tooLargeToStage

        var errorDescription: String? {
            switch self {
            case .unreadable: "Не удалось прочитать обычный локальный файл. Символические ссылки не открываются."
            case .malformed: "Заголовок файла повреждён, неполон или превышает предел проверки."
            case .windows: "Это PE-файл Windows. Плагины Notepad++ для Windows (.dll) не запускаются в Prism на macOS."
            case .unsupportedFormat: "Не распознан формат библиотеки Mach-O."
            case .wrongArchitecture: "В файле нет сборки \(ClassicPluginBinary.architectureName). Для Apple Silicon нужна macOS-библиотека arm64."
            case .notLibrary: "В файле не динамическая библиотека Mach-O (.dylib)."
            case .notMacOS: "Заголовок не подтверждает, что эта сборка предназначена для macOS."
            case .tooLargeToStage: "Размер библиотеки превышает 64 МБ."
            case .changed: "Файл библиотеки изменился после проверки. Выберите его заново."
            }
        }
    }

    struct Identity: Equatable {
        private let device: dev_t
        private let inode: ino_t
        let size: UInt64
        private let modified: timespec
        private let changed: timespec

        init(_ file: FileHandle) throws {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw Failure.unreadable }
            device = info.st_dev
            inode = info.st_ino
            size = UInt64(info.st_size)
            modified = info.st_mtimespec
            changed = info.st_ctimespec
        }

        static func == (left: Self, right: Self) -> Bool {
            left.device == right.device && left.inode == right.inode && left.size == right.size &&
                left.modified.tv_sec == right.modified.tv_sec && left.modified.tv_nsec == right.modified.tv_nsec &&
                left.changed.tv_sec == right.changed.tv_sec && left.changed.tv_nsec == right.changed.tv_nsec
        }
    }

    struct Report {
        let identity: Identity
        let universal: Bool

        var description: String {
            let slice = universal ? "В универсальной библиотеке есть сборка" : "Найдена сборка"
            return "\(slice) macOS \(ClassicPluginBinary.architectureName). Это проверка формата, архитектуры и платформы, а не подписи, безопасности или поддержки команд. Библиотека не загружалась."
        }
    }

    #if arch(x86_64)
    private static let currentCPU: UInt32 = 0x01000007 // CPU_TYPE_X86_64
    private static let architectureName = "x86_64"
    #else
    private static let currentCPU: UInt32 = 0x0100000C // CPU_TYPE_ARM64
    private static let architectureName = "arm64"
    #endif

    static func inspect(_ url: URL, matching approved: Identity? = nil) throws -> Report {
        guard url.isFileURL else { throw Failure.unreadable }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unreadable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let identity = try Identity(file)
        if let approved, approved != identity { throw Failure.changed }
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            guard offset <= identity.size, UInt64(count) <= identity.size - offset else { throw Failure.malformed }
            do {
                try file.seek(toOffset: offset)
                if count == 0 { return [] }
                guard let data = try file.read(upToCount: count), data.count == count else { throw Failure.malformed }
                return Array(data)
            } catch let error as Failure { throw error }
              catch { throw Failure.unreadable }
        }

        let magic = try read(0, 4)
        if magic[0] == 0x4D, magic[1] == 0x5A { // DOS header preceding a Windows PE image
            let dos = try read(0, 64)
            let pe = UInt64(word(dos, at: 60, width: 4, little: true))
            guard pe >= 64, pe <= 1 << 20 else { throw Failure.malformed }
            if try read(pe, 4) == [0x50, 0x45, 0, 0] { throw Failure.windows }
            throw Failure.unsupportedFormat
        }

        let marker = word(magic, at: 0, width: 4)
        let fat = [UInt64(0xCAFEBABE), 0xCAFEBABF, 0xBEBAFECA, 0xBFBAFECA].contains(marker)
        var slice = (offset: UInt64(0), size: identity.size)
        if fat {
            let little = marker == 0xBEBAFECA || marker == 0xBFBAFECA
            let wide = marker == 0xCAFEBABF || marker == 0xBFBAFECA
            let count = Int(word(try read(4, 4), at: 0, width: 4, little: little))
            guard (1...32).contains(count) else { throw Failure.malformed }
            let stride = wide ? 32 : 20
            let table = try read(8, count * stride)
            var found = false
            for i in 0..<count {
                let start = i * stride
                let fieldWidth = wide ? 8 : 4
                let offset = word(table, at: start + 8, width: fieldWidth, little: little)
                let size = word(table, at: start + 8 + fieldWidth, width: fieldWidth, little: little)
                guard offset >= UInt64(8 + table.count), offset <= identity.size,
                      size >= 28, size <= identity.size - offset else { throw Failure.malformed }
                if word(table, at: start, width: 4, little: little) == UInt64(currentCPU), !found {
                    slice = (offset, size)
                    found = true
                }
            }
            guard found else { throw Failure.wrongArchitecture }
        }

        let headerMagic = word(try read(slice.offset, 4), at: 0, width: 4)
        switch headerMagic {
        case 0xFEEDFACE, 0xCEFAEDFE: throw Failure.wrongArchitecture
        case 0xFEEDFACF, 0xCFFAEDFE: break
        default: throw fat ? Failure.malformed : Failure.unsupportedFormat
        }
        let little = headerMagic == 0xCFFAEDFE
        guard slice.size >= 32 else { throw Failure.malformed }
        let header = try read(slice.offset, 32)
        guard word(header, at: 4, width: 4, little: little) == UInt64(currentCPU) else {
            throw fat ? Failure.malformed : Failure.wrongArchitecture
        }
        guard word(header, at: 12, width: 4, little: little) == 6 else { throw Failure.notLibrary } // MH_DYLIB
        let commands = Int(word(header, at: 16, width: 4, little: little))
        let commandBytes = Int(word(header, at: 20, width: 4, little: little))
        guard commandBytes <= 64 * 1024, UInt64(commandBytes) <= slice.size - 32,
              commands <= commandBytes / 8 else { throw Failure.malformed }

        let load = try read(slice.offset + 32, commandBytes)
        var offset = 0
        var mac = false
        for _ in 0..<commands {
            guard offset <= load.count - 8 else { throw Failure.malformed }
            let type = word(load, at: offset, width: 4, little: little)
            let size = Int(word(load, at: offset + 4, width: 4, little: little))
            guard size >= 8, size.isMultiple(of: 8), size <= load.count - offset else { throw Failure.malformed }
            if type == 0x32 { // LC_BUILD_VERSION
                guard size >= 24,
                      word(load, at: offset + 20, width: 4, little: little) <= UInt64((size - 24) / 8) else {
                    throw Failure.malformed
                }
                mac = mac || word(load, at: offset + 8, width: 4, little: little) == 1 // PLATFORM_MACOS
            } else if type == 0x24 { // LC_VERSION_MIN_MACOSX
                guard size >= 16 else { throw Failure.malformed }
                mac = true
            }
            offset += size
        }
        guard offset == load.count else { throw Failure.malformed }
        guard mac else { throw Failure.notMacOS }
        guard try Identity(file) == identity else { throw Failure.changed }
        return Report(identity: identity, universal: fat)
    }

    static func stage(_ source: URL, matching approved: Identity, at destination: URL) throws {
        guard source.isFileURL, destination.isFileURL else { throw Failure.unreadable }
        guard approved.size <= 64 * 1024 * 1024 else { throw Failure.tooLargeToStage }
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unreadable }
        let original = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? original.close() }
        guard try Identity(original) == approved else { throw Failure.changed }
        let copy = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw ClassicPlugin.Failure.scratchError }
        defer { close(copy) }
        // Keep quarantine and other metadata. Never weaken the OS's library validation.
        guard fcopyfile(fd, copy, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0 else {
            throw ClassicPlugin.Failure.scratchError
        }
        guard try Identity(original) == approved else { throw Failure.changed }
    }

    private static func word(_ bytes: [UInt8], at index: Int, width: Int, little: Bool = false) -> UInt64 {
        (0..<width).reduce(0) { result, i in
            (result << 8) | UInt64(bytes[index + (little ? width - 1 - i : i)])
        }
    }
}
