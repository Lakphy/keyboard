import Darwin
import Foundation
import Testing
@testable import KeyboardDiagnostics

struct ReportStorageTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var folder: URL { root.appending(path: "Diagnostics", directoryHint: .isDirectory) }
    private let bytes = Data("{\"version\":1}".utf8)
    private let manager = FileManager.default

    private func permissions(_ url: URL) throws -> Int? {
        try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func writesAndClearsOnlyItsOwnPrivateFiles() throws {
        defer { try? manager.removeItem(at: root) }
        let storage = ReportStorage(directory: root)
        #expect(try storage.read() == nil)
        #expect(try storage.readChoices() == nil)
        #expect(!manager.fileExists(atPath: root.path))
        try storage.withExclusiveAccess {
            try storage.write(bytes)
            try storage.writeChoices(bytes)
        }
        #expect(try permissions(folder) == 0o700)
        #expect(try permissions(folder.appending(path: "usage.json")) == 0o600)
        #expect(try permissions(folder.appending(path: "choices.json")) == 0o600)
        #expect(try storage.read() == bytes)
        #expect(try storage.readChoices() == bytes)
        let other = folder.appending(path: "other.json")
        let learned = root.appending(path: "learned.json")
        let staged = folder.appending(path: ".choices.json.tmp")
        try bytes.write(to: other)
        try bytes.write(to: learned)
        try bytes.write(to: staged)
        try storage.withExclusiveAccess { try storage.clearChoices() }
        #expect(!manager.fileExists(atPath: staged.path))
        #expect(try storage.readChoices() == nil)
        #expect(try storage.read() == bytes)
        try storage.withExclusiveAccess {
            try storage.writeChoices(bytes)
            try storage.clear()
            try storage.clear()
        }
        #expect(try storage.read() == nil)
        #expect(try storage.readChoices() == nil)
        #expect(try Data(contentsOf: other) == bytes)
        #expect(try Data(contentsOf: learned) == bytes)
    }

    @Test func oversizedFilesFailClosedButCanStillBeErased() throws {
        defer { try? manager.removeItem(at: root) }
        let storage = ReportStorage(directory: root)
        let large = Data(repeating: 65, count: ReportStorage.maximumBytes + 1)
        try storage.withExclusiveAccess {
            try storage.write(bytes)
            #expect(throws: ReportStorage.Failure.self) { try storage.write(large) }
            #expect(try storage.read() == bytes)
            let url = folder.appending(path: "choices.json")
            try large.write(to: url)
            #expect(throws: ReportStorage.Failure.self) { try storage.readChoices() }
            #expect(throws: ReportStorage.Failure.self) { try storage.writeChoices(bytes) }
            #expect(try Data(contentsOf: url) == large)
            try storage.clear()
        }
        #expect(try storage.readChoices() == nil)
    }

    @Test func rejectsRedirectedRootsAndDiagnosticsFolders() throws {
        defer { try? manager.removeItem(at: root) }
        let outside = root.appending(path: "outside", directoryHint: .isDirectory)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        let linkedRoot = root.appending(path: "alias", directoryHint: .isDirectory)
        try manager.createSymbolicLink(at: linkedRoot, withDestinationURL: outside)
        try manager.createSymbolicLink(at: folder, withDestinationURL: outside)
        for storage in [ReportStorage(directory: linkedRoot), ReportStorage(directory: root)] {
            #expect(throws: ReportStorage.Failure.self) { try storage.read() }
            #expect(throws: ReportStorage.Failure.self) {
                try storage.withExclusiveAccess { try storage.write(bytes) }
            }
            #expect(throws: ReportStorage.Failure.self) { try storage.clear() }
        }
        #expect(try manager.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func rejectsLinkedAndSpecialFilesWithoutTouchingTargets() throws {
        defer { try? manager.removeItem(at: root) }
        let storage = ReportStorage(directory: root)
        let url = folder.appending(path: "usage.json")
        let learned = root.appending(path: "learned.json")
        try storage.withExclusiveAccess {
            try bytes.write(to: learned)
            for kind in 0..<4 {
                switch kind {
                case 0: try manager.createSymbolicLink(at: url, withDestinationURL: learned)
                case 1: try manager.linkItem(at: learned, to: url)
                case 2: try manager.createDirectory(at: url, withIntermediateDirectories: false)
                default: try #require(mkfifo(url.path, 0o600) == 0)
                }
                #expect(throws: ReportStorage.Failure.self) { try storage.read() }
                #expect(throws: ReportStorage.Failure.self) { try storage.write(Data()) }
                #expect(throws: ReportStorage.Failure.self) { try storage.clear() }
                #expect(try Data(contentsOf: learned) == bytes)
                try manager.removeItem(at: url)
            }
            try storage.write(bytes)
            let staging = folder.appending(path: ".usage.json.tmp")
            try manager.createSymbolicLink(at: staging, withDestinationURL: learned)
            #expect(throws: ReportStorage.Failure.self) { try storage.write(Data()) }
            #expect(try storage.read() == bytes)
            #expect(try Data(contentsOf: learned) == bytes)
        }
    }

    @Test func independentWritersShareOneLockAcrossRenames() async throws {
        defer { try? manager.removeItem(at: root) }
        let directory = root
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    let storage = ReportStorage(directory: directory)
                    for _ in 0..<8 {
                        try storage.withExclusiveAccess {
                            let data = try storage.read() ?? Data("0".utf8)
                            let value = try JSONDecoder().decode(Int.self, from: data)
                            usleep(250)
                            try storage.write(try JSONEncoder().encode(value + 1))
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        let storage = ReportStorage(directory: root)
        #expect(try storage.read() == Data("32".utf8))
    }
}

extension ReportStorageTests {
    @Test @MainActor func startupRemovesStagingLeftByInterruptedWriterWithCaptureEnabled() throws {
        defer { try? manager.removeItem(at: root) }
        let storage = ReportStorage(directory: root)
        let staged = folder.appending(path: ".choices.json.tmp")
        try storage.withExclusiveAccess { try bytes.write(to: staged) }
        let service = UsageRecorder(directory: root)
        service.configure(enabled: true, captureChoices: true)
        service.flush()
        #expect(!manager.fileExists(atPath: staged.path))
    }
}
