import Foundation

/// Only categories reach the ranker. Never pass the host identity or window title.
public enum InputScenario: String, Codable, CaseIterable, Sendable {
    case general, chat, development, document, browser, mail
}

/// The engine has a single owner. Detached writers only hold immutable snapshots.
final class Personalization {
    private let lexicon: Lexicon
    private var directory: URL?
    private var enabled = false
    private var scenarios = false
    private(set) var model: PersonalModel?

    init(lexicon: Lexicon) { self.lexicon = lexicon }

    func configure(directory: URL, enabled: Bool, scenarios: Bool, learning: Bool) throws {
        let split = enabled && scenarios
        guard self.directory != directory || self.enabled != enabled || self.scenarios != split else { return }
        let erase = self.directory == directory && self.enabled && !enabled
        let eraseScenes = self.directory == directory && self.scenarios && !split
        model?.flush()
        model = nil
        self.directory = directory
        self.enabled = enabled
        self.scenarios = split
        defer { activate(learning) }
        if erase || eraseScenes { try PersonalModel.remove(in: directory, scenariosOnly: !erase) }
    }

    func activate(_ learning: Bool) {
        model?.flush()
        model = nil
        if enabled, learning, let directory {
            model = PersonalModel(directory: directory, lexicon: lexicon, scenarios: scenarios)
        }
    }

    func forget(_ text: String) {
        if let model {
            model.forget(text)
        } else if let directory {
            let paused = PersonalModel(directory: directory, lexicon: lexicon, scenarios: true)
            paused.forget(text)
            paused.flush()
        }
    }

    func clear(learning: Bool) throws {
        guard let directory else { return }
        model?.flush()
        model = nil
        // Never reload data whose deletion failed into an active session.
        try PersonalModel.remove(in: directory, scenariosOnly: false)
        activate(learning)
    }
}
