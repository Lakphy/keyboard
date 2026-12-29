import AppKit
import SwiftUI
import KeyboardPinyin
import KeyboardEnglish
import KeyboardPreferences

@MainActor final class Runtime {
    static var shared: Runtime!
    let preferences: PreferenceStore
    let panel = CandidatePanel()
    let engine: PinyinEngine
    let english: EnglishEngine
    let learning: LearningStore
    private var settings: NSWindow?
    private var rebuild: Task<Void, Never>?
    private var lastPhrases: [UserPhrase] = []

    init(lexicon: Lexicon, testMode: Bool = false, englishVocabulary: URL? = nil) {
        let directory = testMode ? URL.temporaryDirectory.appending(path: UUID().uuidString)
            : URL.applicationSupportDirectory.appending(path: "keyboard", directoryHint: .isDirectory)
        preferences = PreferenceStore(directory: directory)
        learning = LearningStore(url: directory.appending(path: "learned.json"))
        engine = PinyinEngine(lexicon: lexicon, learning: learning)
        let vocabulary = englishVocabulary ?? Bundle.main.url(forResource: "english", withExtension: "txt")
        english = EnglishEngine(vocabulary: vocabulary.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "hello help world keyboard Swift SwiftUI Apple GitHub")
        if !testMode {
            Task { [weak self] in
                let words = await Task.detached(priority: .utility) {
                    try? EnglishDictionary(contentsOf: URL(filePath: "/usr/share/dict/words"))
                }.value
                self?.english.dictionary = words
            }
        }
        if let url = Bundle.main.url(forResource: "characters", withExtension: "tsv") {
            // Keep startup and first key handling independent of optional metadata.
            Task { [weak self] in
                let catalog = await Task.detached(priority: .utility) { try? CharacterCatalog(url: url) }.value
                self?.engine.catalog = catalog
            }
        }
        if let url = Bundle.main.url(forResource: "strokes", withExtension: "tsv") {
            Task { [weak self] in
                let index = await Task.detached(priority: .utility) { try? StrokeIndex(url: url) }.value
                self?.engine.strokes = index
            }
        }
        panel.animationsEnabled = !testMode
        preferences.onChange = { [weak self] in self?.reload() }
        preferences.clearLearning = { [weak self] in self?.learning.clear() }
        reload()
    }

    private func reload() {
        engine.learningEnabled = preferences.learningEnabled
        let phrases = preferences.phrases
        guard phrases != lastPhrases else { return }
        lastPhrases = phrases
        rebuild?.cancel()
        if phrases.count < 2000 {
            engine.personal = PersonalDictionary(phrases.map { ($0.code, $0.text) })
            return
        }
        rebuild = Task { [weak self] in
            let overlay = await Task.detached(priority: .userInitiated) {
                PersonalDictionary(phrases.map { ($0.code, $0.text) })
            }.value
            guard !Task.isCancelled else { return }
            self?.engine.personal = overlay
        }
    }

    func showSettings() {
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PreferencesView(store: preferences)))
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.title = "keyboard 设置"
            window.contentMinSize = NSSize(width: 520, height: 420)
            window.setContentSize(NSSize(width: 590, height: 500))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("keyboardSettings")
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
}
