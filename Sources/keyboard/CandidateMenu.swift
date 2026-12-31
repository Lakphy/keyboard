import AppKit

enum CandidateOperation: Equatable {
    case demote, restore, forget
}

@MainActor protocol CandidateMenuSource: AnyObject {
    func candidateMenu(at index: Int, text: String) -> CandidateMenu?
}

@MainActor struct CandidateMenu {
    let isDemoted: Bool
    let perform: (CandidateOperation) -> Void

    func menu(for text: String, whileCurrent isCurrent: @escaping () -> Bool) -> NSMenu {
        func command(_ title: String, _ operation: CandidateOperation) -> NSMenuItem {
            Command(title) {
                guard isCurrent() else { return }
                perform(operation)
            }
        }

        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: text))
        menu.addItem(isDemoted ? command("恢复优先级", .restore) : command("降低优先级", .demote))
        menu.addItem(.separator())
        let deletion = menu.addItem(withTitle: "彻底删除此词", action: nil, keyEquivalent: "")
        let confirmation = command("确认删除「\(text)」", .forget)
        confirmation.subtitle = "清除学习记录和同名用户词条，以后不再推荐"
        let submenu = NSMenu()
        submenu.addItem(confirmation)
        deletion.submenu = submenu
        return menu
    }

    private final class Command: NSMenuItem {
        private var run: (() -> Void)?

        convenience init(_ title: String, run: @escaping () -> Void) {
            self.init(title: title, action: #selector(invoke), keyEquivalent: "")
            self.run = run
            target = self
        }

        @objc private func invoke() { run?() }
    }
}
