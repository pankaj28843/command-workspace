import SwiftUI

enum TerminalHardwareKeyboard {
    static func stroke(for press: KeyPress) -> TerminalKeyStroke {
        TerminalKeyStroke(
            key: terminalKey(for: press),
            modifiers: terminalModifiers(for: press.modifiers)
        )
    }

    private static func terminalKey(for press: KeyPress) -> TerminalKey {
        switch press.key {
        case .upArrow: .up
        case .downArrow: .down
        case .leftArrow: .left
        case .rightArrow: .right
        case .escape: .escape
        case .delete: .delete
        case .deleteForward: .deleteForward
        case .home: .home
        case .end: .end
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case .tab: .tab
        case .return: .return
        default: .characters(press.characters)
        }
    }

    private static func terminalModifiers(
        for modifiers: EventModifiers
    ) -> TerminalKeyModifiers {
        var terminal: TerminalKeyModifiers = []
        if modifiers.contains(.shift) { terminal.insert(.shift) }
        if modifiers.contains(.control) { terminal.insert(.control) }
        if modifiers.contains(.option) { terminal.insert(.option) }
        if modifiers.contains(.command) { terminal.insert(.command) }
        return terminal
    }
}
