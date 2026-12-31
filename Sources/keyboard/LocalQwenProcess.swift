import CryptoKit
import Darwin
import Foundation
import Synchronization

/// App builds use only their own signed payload. The flat layout is for
/// explicit developer tools and fixtures and is never an automatic fallback.
struct LocalQwenResources: Sendable {
    let directory: URL
    let helper: URL
    let libraries: URL
    private let manifestHash: String?

    init(bundle: Bundle) {
        let service = bundle.bundleIdentifier == "org.lakphy.keyboard"
            ? Bundle(url: bundle.bundleURL.appending(path: "Contents/Helpers/keyboard.app")) : bundle
        let contents = (service ?? bundle).bundleURL.appending(path: "Contents")
        directory = contents.appending(path: "Resources/LocalQwen", directoryHint: .isDirectory)
        helper = contents.appending(path: "Helpers/score")
        libraries = contents.appending(path: "Frameworks", directoryHint: .isDirectory)
        manifestHash = service?.object(forInfoDictionaryKey: "KeyboardQwenManifestSHA256") as? String ?? ""
    }

    init(directory: URL) {
        self.directory = directory
        helper = directory.appending(path: "score")
        libraries = directory
        manifestHash = nil
    }

    private static let files = [
        "model.gguf": "1c728e4fe4abb28cde33b59cd66396e62b2ef755f53db44cdb54e9655b863782",
        "libggml-base.0.dylib": "b4e9f6a8caa456281a3f1d1b626af55a24bf31279faa7472d743a15690208600",
        "libggml-blas.0.dylib": "140b7ab61b70a360cb70671989de241f03bd4624f98bdcd40ec17b8ae5bba343",
        "libggml-cpu.0.dylib": "fbb9ee56d150364f3a3cf55d1eb839ca8565f970d0aca71190b0b1a1c4eab654",
        "libggml-metal.0.dylib": "51e4a54b87a83a9cd6044b5bca8284333cc07766f9740515350bb3f5abfc7225",
        "libggml-rpc.0.dylib": "a5b13bed597fff03c075cf8689827cf1aeb1d45d07afbe130ca827e903d22ef1",
        "libggml.0.dylib": "5dcaa60db2ca40dbbdec4cbd39a0cefb7f179c3797f206d9226a6af3107b9544",
        "libllama.0.dylib": "151b441f84e57bcd17ff4510c1b692e63576213a5103a7d0ade7085434649f44"
    ]

    private func owned(_ file: URL, folder: Bool = false) -> Int64? {
        var info = stat()
        var path = file.path(percentEncoded: false)
        // POSIX resolves a trailing slash through a directory symlink.
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard lstat(path, &info) == 0,
              info.st_uid == getuid() || (manifestHash != nil && info.st_uid == 0),
              info.st_mode & 0o022 == 0,
              info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG) else { return nil }
        return info.st_size
    }

    private func resource(_ name: String) -> URL {
        switch name {
        case "score": return helper
        case "model.gguf": return directory.appending(path: name)
        default: return libraries.appending(path: name)
        }
    }

    var isAvailable: Bool {
        guard directory.isFileURL, owned(directory, folder: true) != nil,
              owned(resource("model.gguf")) == 396_704_960, owned(helper) != nil,
              FileManager.default.isExecutableFile(atPath: helper.path) else { return false }
        if let manifestHash {
            guard manifestHash.utf8.count == 64, owned(libraries, folder: true) != nil,
                  owned(helper.deletingLastPathComponent(), folder: true) != nil,
                  let size = owned(directory.appending(path: "manifest.json")), (1...4096).contains(size)
            else { return false }
        } else if owned(directory.appending(path: "score.sha256")) != 65 { return false }
        return Self.files.keys.allSatisfy { owned(resource($0)) != nil }
    }

    // Re-signing Mach-O files changes their hashes. The installer verifies
    // the signed app, whose Info.plist binds this exact post-signing list.
    func verify(cancelled: () -> Bool) throws -> Bool {
        guard isAvailable else { return false }
        var checks = Self.files
        if let manifestHash {
            let data = try Data(contentsOf: directory.appending(path: "manifest.json"))
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == manifestHash else { return false }
            let signed = try JSONDecoder().decode([String: String].self, from: data)
            let names = Set(Self.files.keys).subtracting(["model.gguf"]).union(["score"])
            guard Set(signed.keys) == names else { return false }
            checks.merge(signed) { _, hash in hash }
        } else {
            let digest = try String(contentsOf: directory.appending(path: "score.sha256"), encoding: .utf8)
            checks["score"] = digest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Check binaries before reading the large, independently pinned GGUF.
        for name in checks.keys.sorted() where name != "model.gguf" {
            guard try matches(resource(name), hash: checks[name], cancelled: cancelled) else { return false }
        }
        return try matches(resource("model.gguf"), hash: checks["model.gguf"], cancelled: cancelled)
    }

    private func matches(_ url: URL, hash: String?, cancelled: () -> Bool) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            if cancelled() { return false }
            sha.update(data: chunk)
        }
        return sha.finalize().map({ String(format: "%02x", $0) }).joined() == hash
    }
}

/// All Process and FileHandle operations are confined to one private serial
/// queue. Cross-thread flags and replies use Mutex. No actor blocks on I/O.
final class LocalQwenProcess: @unchecked Sendable {
    private let resources: LocalQwenResources
    private let queue = DispatchQueue(label: "org.lakphy.keyboard.LocalQwen", qos: .utility)
    private let stopped = Mutex(false)
    private let busy = Mutex(false)
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(_ resources: LocalQwenResources) { self.resources = resources }
    convenience init(_ directory: URL) { self.init(LocalQwenResources(directory: directory)) }

    private var cancelled: Bool { stopped.withLock { $0 } }

    private func verify() throws -> Bool {
        guard try resources.verify(cancelled: { cancelled }), !cancelled else { return false }
        let verifier = Process()
        verifier.executableURL = URL(filePath: "/usr/bin/codesign")
        verifier.arguments = ["--verify", "--strict", "-R=identifier \"org.lakphy.keyboard.LocalQwen\"",
                              resources.helper.path]
        verifier.standardInput = FileHandle.nullDevice
        verifier.standardOutput = FileHandle.nullDevice
        verifier.standardError = FileHandle.nullDevice
        verifier.environment = [:]
        try verifier.run()
        verifier.waitUntilExit()
        return verifier.terminationStatus == 0
    }

    // After the GPU starts decoding, a cancelled commit can immediately let
    // the caller return. The serial queue still drains the corresponding
    // line, so a later request cannot consume the cancelled result.
    private final class Reply: Sendable {
        private struct State: Sendable {
            var continuation: CheckedContinuation<String?, Never>?
            var cancelled = false
        }
        private let state = Mutex(State())

        func register(_ continuation: CheckedContinuation<String?, Never>) -> Bool {
            state.withLock {
                guard !$0.cancelled else { return false }
                $0.continuation = continuation
                return true
            }
        }

        var abandoned: Bool { state.withLock { $0.cancelled } }

        func finish(_ result: String?, cancelled: Bool = false) {
            let waiting = state.withLock { s in
                if cancelled { s.cancelled = true }
                let pending = s.continuation
                s.continuation = nil
                return pending
            }
            waiting?.resume(returning: result)
        }
    }

    func start() async -> Bool {
        await withCheckedContinuation { ready in
            queue.async { [self] in
                do {
                    guard try verify(), !cancelled,
                          fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                        ready.resume(returning: false)
                        return
                    }
                    process.executableURL = resources.helper
                    // Give foreground editing priority over model setup and scoring.
                    process.qualityOfService = .utility
                    process.currentDirectoryURL = resources.directory
                    process.arguments = ["--live", "model.gguf"]
                    process.standardInput = input
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    process.environment = ["LANG": "C", "PATH": "/usr/bin:/bin"]
                    try process.run()
                    let line = read(until: .now + .seconds(45))
                    guard line == "ready-v1" else { ready.resume(returning: false); return }
                    // Compile the most common graph shapes before serving
                    // user requests. Both examples are fixed public strings.
                    for example in ["明天我想去\t北京\t上海\n", "我正在修改桌面\t背景\t壁纸\t设置\n"] {
                        guard !cancelled else { ready.resume(returning: false); return }
                        try input.fileHandleForWriting.write(contentsOf: Data(example.utf8))
                        guard read(until: .now + .seconds(15))?.hasPrefix("v1\t") == true else {
                            ready.resume(returning: false)
                            return
                        }
                    }
                    ready.resume(returning: true)
                } catch { ready.resume(returning: false) }
            }
        }
    }

    func score(_ line: String, until deadline: ContinuousClock.Instant) async -> String? {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return "" }
        let reply = Reply()
        let timer = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            reply.finish("", cancelled: true)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                guard reply.register(done) else { done.resume(returning: ""); return }
                let acquired = busy.withLock { active in
                    guard !active else { return false }
                    active = true
                    return true
                }
                guard acquired else { reply.finish(""); return }
                queue.async { [self] in
                    let result = exchange(line, reply: reply, deadline: deadline)
                    busy.withLock { $0 = false }
                    reply.finish(result)
                }
            }
        } onCancel: {
            reply.finish("", cancelled: true)
        }
    }

    /// The display deadline discards a score, not the warm GPU context. Keep
    /// the pipe busy until the previous line was drained. A dead process or
    /// an actual stall breaks the transport and triggers the owner's backoff.
    private func exchange(_ line: String, reply: Reply, deadline: ContinuousClock.Instant) -> String? {
        guard !cancelled, process.isRunning else { return nil }
        guard !reply.abandoned, ContinuousClock.now < deadline else { return "" }
        do {
            try input.fileHandleForWriting.write(contentsOf: Data(line.utf8))
            if let result = read(until: .now + .seconds(2)) { return result }
        } catch {}
        stop()
        return nil
    }

    private func read(until deadline: ContinuousClock.Instant) -> String? {
        let fd = output.fileHandleForReading.fileDescriptor
        var events = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while !cancelled, ContinuousClock.now < deadline {
            let status = poll(&events, 1, 5)
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0, events.revents & Int16(POLLIN) != 0 else { return nil }
            let size = Darwin.read(fd, &buffer, buffer.count)
            guard size > 0, data.count + size <= 2048 else { return nil }
            data.append(contentsOf: buffer.prefix(size))
            if data.last == 10 { return String(data: data.dropLast(), encoding: .utf8) }
        }
        return nil
    }

    func stop() {
        let shouldStop = stopped.withLock { flag in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard shouldStop else { return }
        queue.async { [self] in
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
        }
    }
}
