import Darwin
import Foundation
import OSLog
import Synchronization

/// Coalesces snapshots on a private writer. The caller must flush before
/// opening another writer for the same path. A nil payload removes the file.
final class LocalModelFile<Snapshot: Sendable>: Sendable {
    enum Failure: Error { case invalidFile, io }
    private let maxBytes: Int
    private let encode: @Sendable (Snapshot) throws -> Data?
    private let url: URL
    private let queue = DispatchQueue(label: "org.lakphy.keyboard.personal-file", qos: .utility)
    private let pending = Mutex<Snapshot?>(nil)

    init(url: URL, maxBytes: Int, encode: @escaping @Sendable (Snapshot) throws -> Data?) {
        self.url = url
        self.maxBytes = maxBytes
        self.encode = encode
    }

    func stage(_ snapshot: Snapshot) {
        let enqueue = pending.withLock { previous in
            defer { previous = snapshot }
            return previous == nil
        }
        if enqueue {
            queue.asyncAfter(deadline: .now() + .milliseconds(650)) { self.savePending() }
        }
    }

    func flush() { queue.sync { savePending() } }

    // Explicit edits need an immediate error if persistence fails.
    func replace(_ snapshot: Snapshot) throws {
        pending.withLock { $0 = nil }
        try queue.sync { try store(snapshot) }
    }

    func clear() throws {
        pending.withLock { $0 = nil }
        try queue.sync {
            try access(create: false) { folder, name in
                try remove(name, from: folder)
                try remove("." + name + ".tmp", from: folder)
            }
        }
    }

    private func savePending() {
        guard let snapshot = pending.withLock({ s in defer { s = nil }; return s }) else { return }
        do { try store(snapshot) } catch {
            Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning")
                .error("无法保存本机个性化记录")
        }
    }

    private func store(_ snapshot: Snapshot) throws {
        if let data = try encode(snapshot) {
            try write(data)
        } else {
            try access(create: false) { folder, name in try remove(name, from: folder) }
        }
    }

    /// Like ReportStorage, keep the descriptor open and never follow links at
    /// either the store or temporary file. Do not chmod the shared parent.
    private func access(create: Bool, _ action: (Int32, String) throws -> Void) throws {
        let name = url.lastPathComponent
        guard url.isFileURL, !name.isEmpty, !["/", ".", ".."].contains(name),
              !name.utf8.contains(0), !url.path.utf8.contains(0) else { throw Failure.invalidFile }
        let directory = url.deletingLastPathComponent()
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if folder < 0, !create, errno == ENOENT { return }
        guard folder >= 0 else { throw Failure.io }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid() else { throw Failure.invalidFile }
        try action(folder, name)
    }

    private func valid(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid()
    }

    private func exists(_ name: String, in folder: Int32) throws -> Bool {
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw Failure.io
        }
        guard valid(info) else { throw Failure.invalidFile }
        return true
    }

    private func remove(_ name: String, from folder: Int32) throws {
        if try exists(name, in: folder), unlinkat(folder, name, 0) != 0 { throw Failure.io }
    }

    func read() throws -> Data? {
        var result: Data?
        try access(create: false) { folder, name in
            try remove("." + name + ".tmp", from: folder)
            guard try exists(name, in: folder) else { return }
            let fd = openat(folder, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw Failure.io }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, valid(info), (1...maxBytes).contains(Int(info.st_size)),
                  info.st_mode & 0o7777 == 0o600 || fchmod(fd, 0o600) == 0 else { throw Failure.invalidFile }
            var data = Data(count: Int(info.st_size))
            try data.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { throw Failure.io }
                var offset = 0
                while offset < bytes.count {
                    let n = Darwin.read(fd, base + offset, bytes.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Failure.io }
                    offset += n
                }
            }
            result = data
        }
        return result
    }

    private func write(_ data: Data) throws {
        guard data.count <= maxBytes else { throw Failure.invalidFile }
        try access(create: true) { folder, name in
            _ = try exists(name, in: folder)
            let tmp = "." + name + ".tmp"
            try remove(tmp, from: folder)
            let fd = openat(folder, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw Failure.io }
            defer { close(fd); _ = unlinkat(folder, tmp, 0) }
            try data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { throw Failure.io }
                var offset = 0
                while offset < bytes.count {
                    let n = Darwin.write(fd, base + offset, bytes.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Failure.io }
                    offset += n
                }
            }
            guard renameat(folder, tmp, folder, name) == 0 else { throw Failure.io }
        }
    }
}
