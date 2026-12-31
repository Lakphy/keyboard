import AppKit
import Carbon.HIToolbox
import SwiftUI
import KeyboardCore

/// Exercises exactly the same key handling, candidate UI and client adapter as the
/// input method, without registering a keyboard or changing the current input source.
@MainActor final class TrialEditor: NSTextView, TextClient {
    lazy var session = InputSession(client: self, runtime: Runtime.shared)

    override func keyDown(with event: NSEvent) {
        if !session.handle(event) { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        session.commitRaw()
        super.mouseDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        session.commitRaw()
        session.hide()
        return super.resignFirstResponder()
    }

    func mark(_ text: NSAttributedString, caret: Int) {
        let range = NSRange(location: min(max(0, caret), text.length), length: 0)
        setMarkedText(text, selectedRange: range, replacementRange: insertion)
    }
    func insert(_ text: String) { insertText(text, replacementRange: insertion) }
    var selection: NSRange { selectedRange() }
    var markedSelection: NSRange { markedRange() }
    var secureInput: Bool { IsSecureEventInputEnabled() }
    var clientLevel: Int { window?.level.rawValue ?? 0 }
    var followsDigit: Bool? {
        let offset = selectedRange().location
        guard offset > 0, offset <= string.utf16.count else { return false }
        return (string as NSString).substring(with: NSRange(location: offset - 1, length: 1)).last?.isDecimalDigit
    }
    var caretRect: NSRect {
        let range = hasMarkedText() ? markedRange() : selectedRange()
        return firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
    }

    func sample(_ code: String) {
        window?.makeFirstResponder(self)
        session.send(.cancel)
        for c in code { session.send(.character(c)) }
    }
}

private struct EditorPane: NSViewRepresentable {
    let editor: TrialEditor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 23)
        editor.textColor = .textColor
        editor.textContainerInset = NSSize(width: 22, height: 24)
        editor.setAccessibilityLabel("拼音试打区")
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {}
}

private struct TrialView: View {
    let onReturn: (() -> Void)?
    let editor: TrialEditor
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text("试试").foregroundStyle(.secondary)
                ForEach(["nihao", "kaixin", "jsj", "xi'an"], id: \.self) { code in
                    Button(code) { editor.sample(code) }.buttonStyle(.glass)
                }
                Spacer()
                if let onReturn {
                    Button("安装与使用", systemImage: "arrow.left", action: onReturn).buttonStyle(.glass)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 13)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text("这里可直接试打，无需切换输入法。输入 nihao，再按空格得到「你好」。")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 26).padding(.top, 20)
                EditorPane(editor: editor)
            }.background(.background)
            Divider()
            HStack(spacing: 20) {
                Text("空格选词")
                Text("回车输入原文")
                Text("↓ 展开")
                Text("Tab 声调")
                Text("Esc 取消")
                Spacer()
                Button("清空") {
                    editor.session.send(.cancel)
                    editor.string = ""
                    editor.window?.makeFirstResponder(editor)
                }.buttonStyle(.borderless)
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 22).padding(.vertical, 13)
        }
        .frame(minWidth: 560, minHeight: 340)
    }
}

@MainActor final class Preview {
    let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 680, height: 260))
    let window: NSWindow

    init(onReturn: (() -> Void)? = nil) {
        let controller = NSHostingController(rootView: TrialView(onReturn: onReturn, editor: editor))
        window = NSWindow(contentViewController: controller)
        window.title = "keyboard · 拼音试打"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 690, height: 400))
        window.center()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(editor)
    }
}
