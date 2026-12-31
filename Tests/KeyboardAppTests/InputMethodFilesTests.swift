import Foundation
import Testing
@testable import keyboard

struct InputMethodFilesTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let manager = FileManager.default
    private var directory: URL { root.appending(path: "Input Methods", directoryHint: .isDirectory) }
    private var destination: URL { directory.appending(path: "keyboard.app", directoryHint: .isDirectory) }
    private var backup: URL { directory.appending(path: ".keyboard-previous", directoryHint: .isDirectory) }

    // Construct small signed fixtures, independent of make app. Nothing is
    // launched from a fixture or registered with Text Input Sources.
    private func fixture(_ build: Int, executable: String = "true",
                         identifier: String = "org.lakphy.inputmethod.keyboard") throws -> InputMethodFiles {
        let source = root.appending(path: "\(UUID())/keyboard.app", directoryHint: .isDirectory)
        let contents = source.appending(path: "Contents", directoryHint: .isDirectory)
        try manager.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try manager.copyItem(at: URL(filePath: "/usr/bin/\(executable)"), to: contents.appending(path: "MacOS/keyboard"))
        let plist = ["CFBundleIdentifier": identifier, "CFBundleVersion": String(build),
                     "CFBundleShortVersionString": "1.0.\(build)", "CFBundlePackageType": "APPL",
                     "CFBundleExecutable": "keyboard"]
        try PropertyListEncoder().encode(plist).write(to: contents.appending(path: "Info.plist"))
        let signer = Process()
        signer.executableURL = URL(filePath: "/usr/bin/codesign")
        signer.arguments = ["--force", "--sign", "-", source.path]
        signer.standardError = FileHandle.nullDevice
        try signer.run()
        signer.waitUntilExit()
        try #require(signer.terminationStatus == 0)
        return InputMethodFiles(source: source, destination: destination)
    }

    @Test func cleanInstallIsIdempotentAndUpdatesRotateOneBackup() throws {
        defer { try? manager.removeItem(at: root) }
        let first = try fixture(9)
        #expect(try first.state() == .missing)
        #expect(!manager.fileExists(atPath: directory.path))
        try first.install()
        #expect(try first.state() == .current)
        let inode = try manager.attributesOfItem(atPath: destination.path)[.systemFileNumber] as? NSNumber
        try first.install()
        #expect(try manager.attributesOfItem(atPath: destination.path)[.systemFileNumber] as? NSNumber == inode)
        #expect(!manager.fileExists(atPath: backup.path))

        let second = try fixture(10)
        #expect(try second.state() == .updateAvailable)
        #expect(throws: Error.self) { try second.install(expected: .missing) }
        #expect(throws: Error.self) { try second.install(expected: .current) }
        #expect(try first.state() == .current)
        try second.install(expected: .updateAvailable)
        #expect(try second.state() == .current)
        #expect(try first.state() == .newerInstalled)
        #expect(throws: Error.self) { try first.install() }
        #expect(try InputMethodFiles(source: first.source, destination: backup).state() == .current)

        let rebuilt = try fixture(10, executable: "false")
        #expect(try rebuilt.state() == .updateAvailable)
        try rebuilt.install()
        #expect(try rebuilt.state() == .current)
        #expect(try InputMethodFiles(source: second.source, destination: backup).state() == .current)
        #expect(try manager.contentsOfDirectory(atPath: directory.path).sorted() == [".keyboard-previous", "keyboard.app"])
    }

    @Test func tamperingOrForeignBundlesCannotOverwriteAWorkingInstall() throws {
        defer { try? manager.removeItem(at: root) }
        let first = try fixture(1)
        try first.install()
        let foreign = try fixture(2, identifier: "org.example.anotherKeyboard")
        #expect(throws: Error.self) { try foreign.install() }
        let broken = try fixture(3)
        try Data("broken".utf8).write(to: broken.source.appending(path: "Contents/Resources.txt"))
        #expect(throws: Error.self) { try broken.install() }
        #expect(try first.state() == .current)
        let update = try fixture(4)
        try manager.copyItem(at: foreign.source, to: backup)
        #expect(throws: Error.self) { try update.install() }
        #expect(try first.state() == .current)
        #expect(manager.contentsEqual(atPath: foreign.source.path, andPath: backup.path))
        try manager.removeItem(at: destination)
        try manager.moveItem(at: backup, to: destination)
        #expect(throws: Error.self) { try update.install() }
        #expect(manager.contentsEqual(atPath: foreign.source.path, andPath: destination.path))
    }

    @Test func failedReplacementPreservesBothTheLiveAppAndItsBackup() throws {
        defer { try? manager.removeItem(at: root) }
        let first = try fixture(1)
        let live = try fixture(2)
        let update = try fixture(3)
        try first.install()
        try live.install()
        try manager.setAttributes([.immutable: true], ofItemAtPath: destination.path)
        defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: destination.path) }
        #expect(throws: Error.self) { try update.install() }
        #expect(try live.state() == .current)
        #expect(try InputMethodFiles(source: first.source, destination: backup).state() == .current)
        #expect(try manager.contentsOfDirectory(atPath: directory.path).sorted() == [".keyboard-previous", "keyboard.app"])
    }

    @Test func refusesParentDestinationAndPayloadLinks() throws {
        defer { try? manager.removeItem(at: root) }
        let files = try fixture(1)
        let outside = root.appending(path: "outside", directoryHint: .isDirectory)
        try manager.createDirectory(at: outside, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: directory, withDestinationURL: outside)
        #expect(throws: Error.self) { try files.install() }
        #expect(try manager.contentsOfDirectory(atPath: outside.path).isEmpty)
        try manager.removeItem(at: directory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: destination, withDestinationURL: files.source)
        #expect(throws: Error.self) { try files.install() }
        #expect(try manager.destinationOfSymbolicLink(atPath: destination.path) == files.source.path)
        try manager.removeItem(at: destination)
        try manager.createSymbolicLink(at: files.source.appending(path: "Contents/link"), withDestinationURL: outside)
        #expect(throws: Error.self) { try files.install() }
        #expect(!manager.fileExists(atPath: destination.path))
    }

    @MainActor private final class MockSources: KeyboardSources {
        enum Call: Equatable { case register(URL), enable, select, selectABC }
        var calls: [Call] = []
        var failure: Call?
        var state: SourceState = .missing
        let canSwitchToABC = true

        func selectABC() throws {
            try record(.selectABC)
            state = .enabled
        }

        func register(at url: URL) throws {
            try record(.register(url))
            if state == .missing { state = .registered }
        }

        func enable() throws {
            try record(.enable)
            state = .enabled
        }

        func select() throws {
            try record(.select)
            state = .selected
        }

        private func record(_ call: Call) throws {
            calls.append(call)
            if call == failure { throw SetupFailure("模拟系统拒绝操作") }
        }
    }

    @MainActor @Test func setupInstallsAndEnablesButOnlySwitchesOnRequest() async throws {
        defer { try? manager.removeItem(at: root) }
        let files = try fixture(1)
        let sources = MockSources()
        let setup = InputSourceSetup(files: files, sources: sources)
        #expect(setup.action == .check)
        await setup.check()
        #expect(setup.action == .install)
        #expect(sources.calls.isEmpty)
        await setup.perform(.install)
        #expect(try files.state() == .current)
        #expect(setup.source == .enabled)
        #expect(setup.action == .select)
        #expect(sources.calls == [.register(destination), .enable])

        sources.failure = .select
        await setup.perform(.select)
        #expect(setup.message != nil)
        #expect(setup.action == .select)
        sources.failure = nil
        await setup.perform(.select)
        #expect(setup.message == nil)
        #expect(setup.action == .ready)
        #expect(setup.source == .selected)
        #expect(sources.calls == [.register(destination), .enable, .select, .select])
    }

    @MainActor @Test func registrationAndEnableFailuresResumeAtTheFailedStep() async throws {
        defer { try? manager.removeItem(at: root) }
        let files = try fixture(1)
        let sources = MockSources()
        let setup = InputSourceSetup(files: files, sources: sources)
        await setup.check()
        sources.failure = .register(destination)
        await setup.perform(.install)
        #expect(setup.installation == .current)
        #expect(setup.source == .missing)
        #expect(setup.action == .enable)
        #expect(setup.message != nil)
        #expect(sources.calls == [.register(destination)])

        sources.failure = .enable
        await setup.perform(.enable)
        #expect(setup.source == .registered)
        #expect(setup.action == .enable)
        #expect(setup.message != nil)
        sources.failure = nil
        await setup.perform(.enable)
        #expect(setup.message == nil)
        #expect(setup.action == .select)
        #expect(sources.calls == [.register(destination), .register(destination), .enable, .enable])
        #expect(!manager.fileExists(atPath: backup.path))
    }

    @MainActor @Test func upgradeRechecksTheActiveSourceAndWaitsForAnExternalSwitch() async throws {
        defer { try? manager.removeItem(at: root) }
        let old = try fixture(1)
        try old.install()
        let update = try fixture(2)
        let sources = MockSources()
        sources.state = .enabled
        let setup = InputSourceSetup(files: update, sources: sources)
        await setup.check()
        #expect(setup.action == .update)
        sources.state = .selected
        await setup.perform(.update)
        #expect(setup.action == .switchBeforeUpdate)
        #expect(sources.calls.isEmpty)
        #expect(try old.state() == .current)

        sources.state = .enabled
        setup.refreshSource()
        #expect(setup.action == .update)
        await setup.perform(.update)
        #expect(try update.state() == .current)
        #expect(setup.action == .select)
        #expect(sources.calls == [.register(destination)])
    }

    @MainActor @Test func failedUpgradeRegistrationRetriesEvenWhenTheOldSourceIsEnabled() async throws {
        defer { try? manager.removeItem(at: root) }
        let old = try fixture(1)
        try old.install()
        let sources = MockSources()
        sources.state = .enabled
        let setup = InputSourceSetup(files: try fixture(2), sources: sources)
        await setup.check()
        sources.failure = .register(destination)
        await setup.perform(.update)
        #expect(setup.installation == .current)
        #expect(setup.message != nil)
        #expect(setup.action == .enable)
        sources.failure = nil
        await setup.perform(.enable)
        #expect(setup.message == nil)
        #expect(setup.action == .select)
        #expect(sources.calls == [.register(destination), .register(destination)])
        #expect(try InputMethodFiles(source: old.source, destination: backup).state() == .current)
    }

    @MainActor @Test func leavingTheRunningVersionRequiresASeparateUpdateClick() async throws {
        defer { try? manager.removeItem(at: root) }
        let old = try fixture(1)
        try old.install()
        let sources = MockSources()
        sources.state = .selected
        let setup = InputSourceSetup(files: try fixture(2), sources: sources)
        await setup.check()
        #expect(setup.action == .switchBeforeUpdate)
        await setup.perform(.switchBeforeUpdate)
        #expect(setup.action == .update)
        #expect(sources.calls == [.selectABC])
        #expect(try old.state() == .current)
    }

    @MainActor @Test func olderInstallerEnablesTheNewerCopyWithoutReinstalling() async throws {
        defer { try? manager.removeItem(at: root) }
        let newer = try fixture(2)
        try newer.install()
        let sources = MockSources()
        let setup = InputSourceSetup(files: try fixture(1), sources: sources)
        await setup.check()
        #expect(setup.installation == .newerInstalled)
        #expect(setup.action == .enable)
        await setup.perform(.install)
        await setup.perform(.update)
        #expect(sources.calls.isEmpty)
        await setup.perform(.enable)
        #expect(setup.message == nil)
        #expect(setup.installation == .newerInstalled)
        #expect(setup.action == .select)
        #expect(sources.calls == [.register(destination), .enable])
        #expect(try newer.state() == .current)
        #expect(!manager.fileExists(atPath: backup.path))
    }
}
