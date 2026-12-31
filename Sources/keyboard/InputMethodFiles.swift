import Darwin
import Foundation
import Security

/// Runs off the main thread. Neither inspecting nor copying a bundle starts it
/// or changes any of the user's input sources.
struct InputMethodFiles: Sendable {
    enum State: Equatable, Sendable { case missing, current, updateAvailable, newerInstalled }

    let source: URL
    let destination: URL
    private var directory: URL { destination.deletingLastPathComponent() }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private struct Signature: Equatable {
        let version: String
        let build: Int
        let codeDirectory: Data
        let cms: Data?
    }

    func state() throws -> State {
        let package = try signature(of: source)
        guard try isDirectory(directory) else { return .missing }
        return try state(for: package)
    }

    private func state(for package: Signature) throws -> State {
        guard try isDirectory(destination) else { return .missing }
        let installed = try signature(of: destination)
        if installed == package { return .current }
        if installed.build > package.build ||
            installed.version.compare(package.version, options: .numeric) == .orderedDescending {
            return .newerInstalled
        }
        return .updateAvailable
    }

    func install(expected: State? = nil) throws {
        let package = try signature(of: source)
        let manager = FileManager.default
        if try !isDirectory(directory) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Serialize concurrent installer windows, including copies opened from a DMG.
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure("无法打开输入法目录，请检查访问权限。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("正在安装 keyboard，请稍后重试。") }
        let action = try state(for: package)
        // A click on “enable” must not become an update if the files changed
        // since the UI last checked them.
        if let expected, expected != action {
            throw Failure("已安装的输入法发生变化，请重新检查。")
        }
        switch action {
        case .current: return
        case .newerInstalled: throw Failure("已安装的 keyboard 版本更新，请使用新版安装助手。")
        case .missing, .updateAvailable: break
        }

        // Keep both bundles on the same filesystem. Only a fully verified copy
        // replaces the destination, and there is never a gap in the live path.
        let staged = directory.appending(path: ".keyboard-\(UUID().uuidString)", directoryHint: .isDirectory)
        var discardStaged = true
        defer { if discardStaged { try? manager.removeItem(at: staged) } }
        try manager.copyItem(at: source, to: staged)
        guard try signature(of: staged) == package else {
            throw Failure("输入法在复制过程中发生变化，请重新打开安装助手。")
        }
        func move(_ from: URL, to: URL, swap: Bool) throws {
            let flags = UInt32(swap ? RENAME_SWAP : RENAME_EXCL) | UInt32(RENAME_NOFOLLOW_ANY)
            guard renameatx_np(fd, from.lastPathComponent, fd, to.lastPathComponent, flags) == 0 else {
                throw Failure("无法写入输入法目录。请检查权限和可用空间后重试。")
            }
        }
        if action == .missing {
            try move(staged, to: destination, swap: false)
        } else {
            // Rotate just one verified backup. An unrelated item, even at this
            // hidden path, must never be replaced or removed.
            let previous = directory.appending(path: ".keyboard-previous", directoryHint: .isDirectory)
            let hasBackup = try isDirectory(previous)
            if hasBackup { _ = try signature(of: previous) }
            guard try state(for: package) == .updateAvailable else {
                throw Failure("已安装的输入法发生变化，请重新检查。")
            }
            try move(staged, to: previous, swap: hasBackup)
            do {
                try move(previous, to: destination, swap: true)
            } catch {
                // A locked destination leaves the live app intact. Reverse the
                // backup rotation too, retaining the backup if that move fails.
                discardStaged = false
                try move(previous, to: staged, swap: hasBackup)
                discardStaged = true
                throw error
            }
        }
    }

    private func isDirectory(_ url: URL) throws -> Bool {
        var info = stat()
        // URL.path omits a trailing slash so lstat won't follow a directory link.
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw Failure("无法读取「\(url.lastPathComponent)」，请检查访问权限。")
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw Failure("「\(url.lastPathComponent)」是文件或符号链接，请移走后重试。")
        }
        return true
    }

    private func signature(of app: URL) throws -> Signature {
        let invalid = Failure(app == source
            ? "安装包不完整或签名无效，请重新下载 keyboard。"
            : "无法验证「\(app.lastPathComponent)」。请检查这个项目，或将它移出输入法目录后重试。")
        guard try isDirectory(app) else { throw invalid }
        // This payload is self-contained. Reject even signed links into other directories.
        let files = try FileManager.default.subpathsOfDirectory(atPath: app.path)
        for path in files {
            var info = stat()
            guard lstat(app.appending(path: path).path, &info) == 0,
                  [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { throw invalid }
        }
        let identifier = "org.lakphy.inputmethod.keyboard"
        let validation = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, validation, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let signed = info as? [String: Any],
              signed[kSecCodeInfoIdentifier as String] as? String == identifier,
              let hash = signed[kSecCodeInfoUnique as String] as? Data,
              let plist = signed[kSecCodeInfoPList as String] as? [String: Any],
              plist["CFBundleIdentifier"] as? String == identifier,
              plist["CFBundleExecutable"] as? String == "keyboard",
              FileManager.default.isExecutableFile(atPath: app.appending(path: "Contents/MacOS/keyboard").path),
              let version = plist["CFBundleShortVersionString"] as? String,
              let number = plist["CFBundleVersion"] as? String,
              let build = Int(number), build > 0 else { throw invalid }
        return Signature(version: version, build: build, codeDirectory: hash, cms: signed[kSecCodeInfoCMS as String] as? Data)
    }
}
