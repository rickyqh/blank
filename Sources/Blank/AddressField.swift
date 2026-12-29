import AppKit
import SwiftUI

/// Where you type an address or a search. AppKit's own field, because only that one can fill in the rest of a name while
/// you type.
struct AddressField: NSViewRepresentable {
    var resting: String             // What it shows while you aren't typing.
    var full: String                // What you get to edit.
    var hint: String
    var size: CGFloat = 13
    var centered = false
    var upward = false              // The list is above the field, so the up arrow goes further.
    var focus: Int                  // Goes up each time it should take the keyboard.
    var mayFocus: () -> Bool = { true }     // Not while it is on its way out, or it would take the keyboard along.
    var editing: (Bool) -> Void = { _ in }

    final class Field: NSTextField {
        var prepare: () -> Void = {}
        var began: () -> Void = {}
        override func becomeFirstResponder() -> Bool {
            // Before the typing starts: macOS ends it again as soon as the field's text or alignment is set from outside.
            if currentEditor() == nil { prepare() }
            let yes = super.becomeFirstResponder()
            if yes { began(); DispatchQueue.main.async { [weak self] in self?.currentEditor()?.selectAll(nil) } }
            return yes
        }
        // The first click selects everything. After that, clicks work as usual.
        override func mouseDown(with event: NSEvent) { if currentEditor() == nil { window?.makeFirstResponder(self) } else { super.mouseDown(with: event) } }
        override var mouseDownCanMoveWindow: Bool { false }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressField
        var focus = 0, erasing = false, typing = false, typed = ""
        init(_ parent: AddressField) { self.parent = parent; focus = parent.focus }
        private var browser: Browser { Browser.shared }

        func prepare(_ field: NSTextField) { field.stringValue = parent.full; field.alignment = .left }
        func began() { typing = true; parent.editing(true) }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
            typed = editor.string
            browser.suggest(typed)
            defer { erasing = false }
            guard !erasing, editor.selectedRange().location == (typed as NSString).length, let whole = browser.complete(typed) else { return }
            let count = (typed as NSString).length
            guard (whole as NSString).length > count else { return }
            let filled = typed + (whole as NSString).substring(from: count)
            editor.string = filled
            editor.selectedRange = NSRange(location: count, length: (filled as NSString).length - count)
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                let text = textView.string
                if !text.trimmingCharacters(in: .whitespaces).isEmpty { control.window?.makeFirstResponder(nil); browser.submit(text) }
                return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
                let count = browser.suggestions.count
                guard count > 0 else { return true }
                browser.chosen = (browser.chosen + ((command == #selector(NSResponder.moveDown(_:))) != parent.upward ? 1 : -1) + count) % count
                let one = browser.suggestions[browser.chosen]
                textView.string = browser.chosen == 0 ? typed : one.search ? one.title : one.url
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                browser.endTyping()
                control.window?.makeFirstResponder(nil)
                browser.focusPage()
                return true
            case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)), #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)):
                erasing = true
                return false
            default: return false
            }
        }
        func controlTextDidEndEditing(_ note: Notification) {
            typing = false
            if let field = note.object as? NSTextField { field.stringValue = parent.resting; field.alignment = parent.centered ? .center : .left }
            parent.editing(false)
            // A click on a suggestion ends the typing too, so let it arrive first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in if self?.typing == false { Browser.shared.endTyping() } }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .systemFont(ofSize: size); field.placeholderString = hint
        field.lineBreakMode = .byTruncatingTail; field.usesSingleLineMode = true; field.cell?.isScrollable = true
        field.stringValue = resting; field.alignment = centered ? .center : .left
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel(hint)
        let coordinator = context.coordinator
        field.prepare = { [weak field, weak coordinator] in if let field { coordinator?.prepare(field) } }
        field.began = { [weak coordinator] in coordinator?.began() }
        return field
    }
    /// It went away while you were typing in it, so say that the typing is over.
    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        guard coordinator.typing else { return }
        coordinator.typing = false
        let editing = coordinator.parent.editing
        DispatchQueue.main.async { editing(false) }
    }
    func updateNSView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if !coordinator.typing, field.stringValue != resting { field.stringValue = resting }
        if coordinator.focus != focus {
            coordinator.focus = focus
            DispatchQueue.main.async { guard coordinator.parent.mayFocus() else { return }; if field.currentEditor() == nil { field.window?.makeFirstResponder(field) } else { field.currentEditor()?.selectAll(nil) } }
        }
    }
}
