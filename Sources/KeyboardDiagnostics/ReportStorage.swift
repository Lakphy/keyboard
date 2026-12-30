import Darwin
import Foundation

/// File operations only. The caller checks the schema and retention period,
/// and wraps every mutation (including its preceding read) in withExclusiveAccess.
/// Standalone reads see either the old or new complete snapshot.
public struct ReportStorage: Sendable {
    public enum Failure: LocalizedError {
        case unavailable, unsafeLocation, tooLarge, busy

        public var errorDescription: String? {
            switch self {
            case .unavailable: "无法读写本机诊断文件。"
            case .unsafeLocation: "诊断目录或文件不符合安全要求。"
            case .tooLarge: "诊断文件超过 4 MiB，已停止读写。"
            case .busy: "诊断文件正由其他进程使用，请稍后重试。"
            }
        }
    }

    private enum Snapshot: String, CaseIterable {
        case usage = "usage.json", choices = "choices.json"
        // A fixed staging name lets a subsequent clear remove an interrupted write.
        var staging: String { "." + rawValue + ".tmp" }
    }

    static let maximumBytes = 4 * 1024 * 1024
    private let directory: URL

    /// The parent is keyboard's Application Support directory, shared with
    /// preferences and learning. Never modify its existing permissions.
    public init(directory: URL) { self.directory = directory }

    /// Only call under the directory lock. No live writer can own a
    /// staging file then, including immediately after a process crash.
    func discardInterruptedWrites() throws {
        guard let folder = try openDirectory(create: false) else { return }
        defer { close(folder) }
        for snapshot in Snapshot.allCases { try unlink(snapshot.staging, in: folder) }
    }

    public func read() throws -> Data? { try load(.usage) }
    public func readChoices() throws -> Data? { try load(.choices) }
    public func write(_ data: Data) throws { try save(data, as: .usage) }
    public func writeChoices(_ data: Data) throws { try save(data, as: .choices) }
    public func clearChoices() throws { try remove([.choices]) }
    public func clear() throws { try remove(Snapshot.allCases) }

    /// A directory lock survives replacement of either JSON file. Keep wait
    /// time bounded if another process is suspended while holding the lock.
    public func withExclusiveAccess<T>(_ body: () throws -> T) throws -> T {
        guard let fd = try openDirectory(create: true) else { throw Failure.unavailable }
        defer { close(fd) }
        for _ in 0..<100 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return try body() }
            guard errno == EWOULDBLOCK || errno == EINTR else { throw Failure.unavailable }
            usleep(5_000)
        }
        throw Failure.busy
    }

    private func openDirectory(create: Bool) throws -> Int32? {
        guard directory.isFileURL else { throw Failure.unsafeLocation }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        var parent = open(directory.path, flags)
        if parent == -1 && errno == ENOENT {
            guard create else { return nil }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch { throw Failure.unavailable }
            parent = open(directory.path, flags)
        }
        guard parent >= 0 else { throw Failure.unsafeLocation }
        defer { close(parent) }
        if create, mkdirat(parent, "Diagnostics", 0o700) != 0 && errno != EEXIST {
            throw Failure.unavailable
        }
        let fd = openat(parent, "Diagnostics", flags)
        if fd == -1 && !create && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.unsafeLocation }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == 0o700 || fchmod(fd, 0o700) == 0 else {
            close(fd)
            throw Failure.unsafeLocation
        }
        return fd
    }

    private func check(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1 else { throw Failure.unsafeLocation }
    }

    /// Never open a device, FIFO or link as a report. Recheck the descriptor
    /// after open to cover a replacement between the two system calls.
    private func status(_ name: String, in folder: Int32) throws -> stat? {
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw Failure.unavailable
        }
        try check(info)
        return info
    }

    private func load(_ snapshot: Snapshot) throws -> Data? {
        guard let folder = try openDirectory(create: false) else { return nil }
        defer { close(folder) }
        guard try status(snapshot.rawValue, in: folder) != nil else { return nil }
        let fd = openat(folder, snapshot.rawValue, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd == -1 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.unavailable }
        try check(info)
        guard (0...Self.maximumBytes).contains(Int(info.st_size)) else { throw Failure.tooLarge }
        guard info.st_mode & 0o7777 == 0o600 || fchmod(fd, 0o600) == 0 else { throw Failure.unsafeLocation }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.read(fd, base.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.unavailable }
                offset += n
            }
        }
        return data
    }

    private func save(_ data: Data, as snapshot: Snapshot) throws {
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        guard let folder = try openDirectory(create: true) else { throw Failure.unavailable }
        defer { close(folder) }
        if let old = try status(snapshot.rawValue, in: folder), old.st_size > Self.maximumBytes {
            throw Failure.tooLarge
        }
        let staging = snapshot.staging
        try unlink(staging, in: folder)
        let fd = openat(folder, staging, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer {
            close(fd)
            unlinkat(folder, staging, 0)
        }
        guard fchmod(fd, 0o600) == 0 else { throw Failure.unavailable }
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.unavailable }
                offset += n
            }
        }
        guard renameat(folder, staging, folder, snapshot.rawValue) == 0 else { throw Failure.unavailable }
    }

    private func unlink(_ name: String, in folder: Int32) throws {
        if try status(name, in: folder) != nil && unlinkat(folder, name, 0) != 0 { throw Failure.unavailable }
    }

    private func remove(_ snapshots: [Snapshot]) throws {
        guard let folder = try openDirectory(create: false) else { return }
        defer { close(folder) }
        var failure: Error?
        for name in snapshots.flatMap({ [$0.rawValue, $0.staging] }) {
            do { try unlink(name, in: folder) }
            catch { failure = error }
        }
        if let failure { throw failure }
    }
}
