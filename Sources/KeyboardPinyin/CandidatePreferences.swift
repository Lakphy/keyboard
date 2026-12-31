import CryptoKit
import Foundation
import KeyboardCore

/// Explicit edits are independent of automatic learning. Only salted IDs reach
/// disk, including for words which were never accepted in the first place.
public final class CandidatePreferences {
    // The decoder can return hundreds of alternatives per keystroke.
    // Compare digest prefixes directly and reuse the salt buffer for a row.
    private typealias DigestID = SIMD2<UInt64>
    private static func index(_ words: Set<Data>) -> Set<DigestID> {
        Set(words.map { $0.withUnsafeBytes { $0.loadUnaligned(as: DigestID.self) } })
    }

    private struct Snapshot: Codable, Sendable {
        var version = 1
        var salt = UUID().uuidString
        var blocked = Set<Data>()
        var demoted = [String: Set<Data>]()

        var valid: Bool {
            version == 1 && UUID(uuidString: salt) != nil && blocked.allSatisfy { $0.count == 16 }
                && demoted.allSatisfy { scope, words in
                    Data(base64Encoded: scope)?.count == 16 && !words.isEmpty &&
                    words.allSatisfy { $0.count == 16 && !blocked.contains($0) }
                }
        }

        func id(_ value: String) -> Data {
            Data(SHA256.hash(data: Data((salt + value).utf8)).prefix(16))
        }

        func matcher(_ index: Set<DigestID>) -> (String) -> Bool {
            var bytes = Array(salt.utf8)
            let prefix = bytes.count
            bytes.reserveCapacity(prefix + 24)
            return { text in
                bytes.removeLast(bytes.count - prefix)
                bytes.append(contentsOf: text.utf8)
                let id = SHA256.hash(data: bytes).withUnsafeBytes { $0.loadUnaligned(as: DigestID.self) }
                return index.contains(id)
            }
        }

        func scope(_ input: String?, after context: String) -> String {
            // The same spelling in another app should behave identically.
            // Passive suggestions follow the longest ordinary continuation key.
            let key = input.map { "s/" + $0 } ?? "c/" + context.suffix(4)
            return id(key).base64EncodedString()
        }
    }

    private typealias File = LocalModelFile<Snapshot>
    private var file: File?
    private var snapshot = Snapshot()
    private var blocked = Set<DigestID>()
    public private(set) var available = true

    /// Without a directory the trial editor keeps edits only for its lifetime.
    public init() {}

    public func open(in directory: URL) throws {
        available = false
        let disk = File(url: directory.appending(path: "candidate-preferences.json"), maxBytes: 4 * 1024 * 1024) { data in
            data.blocked.isEmpty && data.demoted.isEmpty ? nil : try JSONEncoder().encode(data)
        }
        let saved = try disk.read().map { try JSONDecoder().decode(Snapshot.self, from: $0) } ?? Snapshot()
        guard saved.valid else { throw File.Failure.invalidFile }
        snapshot = saved
        blocked = Self.index(saved.blocked)
        file = disk
        available = true
    }

    private func save(_ next: Snapshot) throws {
        guard available else { throw File.Failure.invalidFile }
        try file?.replace(next)
        if next.blocked != snapshot.blocked { blocked = Self.index(next.blocked) }
        snapshot = next
    }

    public var hasBlockedWords: Bool { !snapshot.blocked.isEmpty }
    public var hasDemotions: Bool { !snapshot.demoted.isEmpty }
    public func isBlocked(_ text: String) -> Bool {
        hasBlockedWords && snapshot.blocked.contains(snapshot.id(text))
    }

    public func demotions(input: String?, after context: String) -> ((String) -> Bool)? {
        guard !snapshot.demoted.isEmpty,
              let words = snapshot.demoted[snapshot.scope(input, after: context)] else { return nil }
        return snapshot.matcher(Self.index(words))
    }

    public func setDemoted(_ value: Bool, text: String, input: String?, after context: String) throws {
        guard !text.isEmpty, !isBlocked(text), !(input ?? context).isEmpty else { return }
        let scope = snapshot.scope(input, after: context)
        let id = snapshot.id(text)
        var next = snapshot
        if value {
            next.demoted[scope, default: []].insert(id)
        } else {
            next.demoted[scope]?.remove(id)
            if next.demoted[scope]?.isEmpty == true { next.demoted[scope] = nil }
        }
        try save(next)
    }

    func block(_ text: String) throws {
        let word = snapshot.id(text)
        var next = snapshot
        next.blocked.insert(word)
        for (scope, words) in snapshot.demoted where words.contains(word) {
            next.demoted[scope] = words.count == 1 ? nil : words.subtracting([word])
        }
        try save(next)
    }

    /// Only an explicit addition to the user's dictionary can undo a block.
    public func allow(_ text: String) throws {
        var next = snapshot
        if next.blocked.remove(snapshot.id(text)) != nil { try save(next) }
    }

    public func clearDemotions() throws {
        guard !snapshot.demoted.isEmpty else { return }
        var next = snapshot
        next.demoted.removeAll()
        try save(next)
    }

    func filtering(_ conversion: Conversion) -> Conversion {
        guard hasBlockedWords else { return conversion }
        let matches = snapshot.matcher(blocked)
        let options = conversion.candidates
        guard let first = options.firstIndex(where: { matches($0.text) }) else { return conversion }
        var row = Array(options[..<first])
        row.reserveCapacity(options.count - 1)
        for item in options.dropFirst(first + 1) where !matches(item.text) { row.append(item) }
        // Emoji and named symbols attached to a removed head must never
        // become the Space default ahead of a full Chinese reading.
        if first == 0, let head = options.first {
            func chinese(_ item: Candidate) -> Bool { item.text.unicodeScalars.first?.properties.isIdeographic == true }
            if let i = row.firstIndex(where: { $0.consumed == head.consumed && !$0.isSupplementary && chinese($0) })
                ?? row.firstIndex(where: { !$0.isSupplementary && chinese($0) })
                ?? row.firstIndex(where: chinese) {
                row.insert(row.remove(at: i), at: 0)
            } else if row.first?.isSupplementary == true { row = [] }
        }
        return Conversion(markedText: conversion.markedText, candidates: row,
                          match: conversion.match, protectsFirst: conversion.protectsFirst)
    }
}
