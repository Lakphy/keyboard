import AppKit
import Carbon.HIToolbox
import Observation

/// File installation, enabling a source, and making it current are distinct operations.
enum SourceState: Comparable {
    case missing, registered, enabled, selected
}

@MainActor protocol KeyboardSources {
    var state: SourceState { get }
    var canSwitchToABC: Bool { get }
    func register(at url: URL) throws
    func enable() throws
    func select() throws
    func selectABC() throws
}

@MainActor struct MacKeyboardSources: KeyboardSources {
    static let identifier = "org.lakphy.inputmethod.keyboard"
    private let mode = identifier + ".Pinyin"
    private let abc = "com.apple.keylayout.ABC"

    var canSwitchToABC: Bool { source(abc) != nil }

    func selectABC() throws {
        guard let entry = source(abc), TISSelectInputSource(entry) == noErr else {
            throw SetupFailure("无法切换到 ABC。请从菜单栏选择其他输入法后更新。")
        }
    }

    private func source(_ id: String, includeDisabled: Bool = false) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, includeDisabled)?.takeRetainedValue(),
              CFArrayGetCount(list) > 0, let entry = CFArrayGetValueAtIndex(list, 0) else { return nil }
        return Unmanaged<TISInputSource>.fromOpaque(entry).takeUnretainedValue()
    }

    var state: SourceState {
        guard source(mode) != nil else {
            return source(mode, includeDisabled: true) != nil ? .registered : .missing
        }
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) else { return .enabled }
        let name = Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
        return name == mode ? .selected : .enabled
    }

    func register(at url: URL) throws {
        let status = TISRegisterInputSource(url as CFURL)
        guard status == noErr else { throw SetupFailure("macOS 未能注册输入法（\(status)）。请注销后重新登录，再试一次。") }
    }

    func enable() throws {
        // HIToolbox requires the input method before its child mode.
        for id in [Self.identifier, mode] where source(id) == nil {
            guard let entry = source(id, includeDisabled: true) else { throw SetupFailure.notListed }
            let status = TISEnableInputSource(entry)
            guard status == noErr else { throw SetupFailure("macOS 未能启用 keyboard（\(status)）。请在键盘设置中手动添加。") }
        }
    }

    func select() throws {
        guard let entry = source(mode) else { throw SetupFailure.notListed }
        let status = TISSelectInputSource(entry)
        guard status == noErr else { throw SetupFailure("macOS 未能切换输入法（\(status)）。请在菜单栏中选择 keyboard。") }
    }
}

struct SetupFailure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
    static let notListed = Self("系统还没列出 keyboard。请先在键盘设置中查找，仍找不到时注销后重新登录。")
}

@MainActor @Observable final class InputSourceSetup {
    enum Action: Equatable {
        case check, install, update, switchBeforeUpdate, enable, select, ready
    }

    let files: InputMethodFiles
    private let sources: any KeyboardSources
    private(set) var installation: InputMethodFiles.State?
    private(set) var source = SourceState.missing
    private(set) var busy = false
    private(set) var needsLogin = false
    var canSwitchToABC: Bool { sources.canSwitchToABC }
    private var registrationPending = false
    var message: String?

    init(files: InputMethodFiles, sources: any KeyboardSources = MacKeyboardSources()) {
        self.files = files
        self.sources = sources
    }

    var action: Action {
        switch installation {
        case nil: return .check
        case .missing: return .install
        case .updateAvailable: return source == .selected ? .switchBeforeUpdate : .update
        case .current, .newerInstalled:
            if registrationPending { return .enable }
            switch source {
            case .missing, .registered: return .enable
            case .enabled: return .select
            case .selected: return .ready
            }
        }
    }

    func refreshSource() {
        guard !busy else { return }
        let next = sources.state
        if next != source { message = nil }
        source = next
    }

    func check() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            installation = try await Task.detached(priority: .userInitiated) { [files] in
                try files.state()
            }.value
        } catch {
            installation = nil
            message = error.localizedDescription
        }
        source = sources.state
    }

    // TIS changes can appear on a later main run loop iteration. Re-read
    // system state before reporting success, even if the call returned noErr.
    private func wait(until matches: (SourceState) -> Bool) async -> Bool {
        for _ in 0..<25 {
            if matches(sources.state) { return true }
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return false }
        }
        return matches(sources.state)
    }

    func perform(_ requested: Action) async {
        guard !busy else { return }
        if requested == .check { await check(); return }
        refreshSource()
        guard requested == action else { return }
        busy = true
        message = nil
        defer {
            source = sources.state
            busy = false
        }
        do {
            switch requested {
            case .install, .update, .enable:
                let replacing = requested == .update
                let wasRunning = replacing && !NSRunningApplication.runningApplications(
                    withBundleIdentifier: MacKeyboardSources.identifier).isEmpty
                let previous = installation
                installation = try await Task.detached(priority: .userInitiated) { [files] in
                    if previous == .newerInstalled {
                        guard try files.state() == .newerInstalled else {
                            throw SetupFailure("已安装的版本发生变化，请重新检查。")
                        }
                        return InputMethodFiles.State.newerInstalled
                    }
                    try files.install(expected: previous)
                    return .current
                }.value
                if wasRunning { needsLogin = true }
                if requested != .enable || sources.state == .missing || registrationPending {
                    registrationPending = true
                    try sources.register(at: files.destination)
                    guard await wait(until: { $0 >= .registered }) else { throw SetupFailure.notListed }
                    registrationPending = false
                }
                if sources.state < .enabled { try sources.enable() }
                guard await wait(until: { $0 >= .enabled }) else {
                    throw SetupFailure("已安装，系统尚未启用 keyboard。请在键盘设置中手动添加。")
                }
            case .select:
                try sources.select()
                guard await wait(until: { $0 == .selected }) else {
                    throw SetupFailure("当前输入法没有改变。请从菜单栏的输入法菜单选择 keyboard。")
                }
            case .switchBeforeUpdate:
                try sources.selectABC()
                guard await wait(until: { $0 != .selected }) else {
                    throw SetupFailure("请从菜单栏选择其他输入法后再更新。")
                }
            case .check, .ready: break
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
