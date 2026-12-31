import Foundation

/// Only the per-account TIS registry is simulated. Use the same signed files,
/// installer actions and state checks as the setup window.
@MainActor private final class IsolatedSources: KeyboardSources {
    var state: SourceState = .missing
    let canSwitchToABC = false

    func register(at url: URL) throws {
        guard state == .missing, Bundle(url: url)?.bundleIdentifier == MacKeyboardSources.identifier else {
            throw SetupFailure("模拟注册时输入法标识不正确。")
        }
        state = .registered
    }
    func enable() throws {
        guard state == .registered else { throw SetupFailure("注册前不能启用。") }
        state = .enabled
    }
    func select() throws {
        guard state == .enabled else { throw SetupFailure("启用前不能切换。") }
        state = .selected
    }
    func selectABC() throws { throw SetupFailure("首次安装不应切换到 ABC。") }
}

@main @MainActor private struct InstallProbe {
    static func main() async throws {
        let damaged = CommandLine.arguments.last == "--damaged"
        guard CommandLine.arguments.count == (damaged ? 3 : 2) else { throw SetupFailure("需要临时目录。") }
        let root = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let app = root.appending(path: "Applications/keyboard.app")
        let destination = root.appending(path: "Home/Library/Input Methods/keyboard.app")
        let files = InputMethodFiles(source: app.appending(path: "Contents/Helpers/keyboard.app"), destination: destination)
        let setup = InputSourceSetup(files: files, sources: IsolatedSources())
        guard let bundle = Bundle(url: app), LocalQwen(bundle: bundle).isAvailable else {
            throw SetupFailure("助手没有识别到内置千问。")
        }
        if damaged {
            let model = LocalQwen(bundle: bundle)
            model.prewarm()
            defer { model.stop() }
            let deadline = ContinuousClock.now + .seconds(10)
            while model.state == .warming && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard model.state == .unavailable else { throw SetupFailure("未能拒绝损坏的组件。") }
            await setup.check()
            guard setup.installation == nil, setup.message != nil else {
                throw SetupFailure("安装助手没有拒绝已损坏的包。")
            }
            print("损坏测试通过，输入法拒绝加载，助手拒绝安装")
            return
        }
        await setup.check()
        guard setup.action == .install else { throw SetupFailure(setup.message ?? "安装目录非空。") }
        await setup.perform(.install)
        guard setup.action == .select else { throw SetupFailure(setup.message ?? "安装失败。") }
        await setup.perform(.select)
        await setup.check()
        guard setup.action == .ready, setup.installation == .current else {
            throw SetupFailure(setup.message ?? "模拟切换失败。")
        }
        print("已安装完整输入法，模拟注册、启用和切换通过")
    }
}
