import Foundation

enum TerminalKey: Equatable, Sendable {
    case up
    case down
    case left
    case right
    case escape
    case delete
    case deleteForward
    case home
    case end
    case pageUp
    case pageDown
    case tab
    case `return`
    case characters(String)
}

struct TerminalKeyModifiers: OptionSet, Sendable {
    let rawValue: UInt8

    static let shift = TerminalKeyModifiers(rawValue: 1 << 0)
    static let control = TerminalKeyModifiers(rawValue: 1 << 1)
    static let option = TerminalKeyModifiers(rawValue: 1 << 2)
    static let command = TerminalKeyModifiers(rawValue: 1 << 3)
}

struct TerminalKeyStroke: Equatable, Sendable {
    let key: TerminalKey
    let modifiers: TerminalKeyModifiers

    init(key: TerminalKey, modifiers: TerminalKeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

enum TerminalKeyAction: Equatable, Sendable {
    case passThrough
    case send(Data)
    case previousHistory
    case nextHistory
    case clearComposer
    case insertComposer(String)
    case interrupt
}

enum TerminalKeyRouter {
    static func action(
        for stroke: TerminalKeyStroke,
        commandIsRunning: Bool
    ) -> TerminalKeyAction {
        if stroke.modifiers.contains(.command) {
            return .passThrough
        }
        if !commandIsRunning {
            return composerAction(for: stroke)
        }
        return terminalAction(for: stroke)
    }

    private static func composerAction(for stroke: TerminalKeyStroke) -> TerminalKeyAction {
        switch stroke.key {
        case .up:
            .previousHistory
        case .down:
            .nextHistory
        case .escape:
            .clearComposer
        case .tab:
            .insertComposer("\t")
        case .characters(let characters)
            where stroke.modifiers.contains(.control) && characters.lowercased() == "c":
            .clearComposer
        case .left, .right, .delete, .deleteForward, .home, .end,
             .pageUp, .pageDown, .return, .characters:
            .passThrough
        }
    }

    private static func terminalAction(for stroke: TerminalKeyStroke) -> TerminalKeyAction {
        switch stroke.key {
        case .up:
            .send(cursorSequence(final: "A", modifiers: stroke.modifiers))
        case .down:
            .send(cursorSequence(final: "B", modifiers: stroke.modifiers))
        case .right:
            .send(cursorSequence(final: "C", modifiers: stroke.modifiers))
        case .left:
            .send(cursorSequence(final: "D", modifiers: stroke.modifiers))
        case .home:
            .send(cursorSequence(final: "H", modifiers: stroke.modifiers))
        case .end:
            .send(cursorSequence(final: "F", modifiers: stroke.modifiers))
        case .pageUp:
            .send(tildeSequence(code: 5, modifiers: stroke.modifiers))
        case .pageDown:
            .send(tildeSequence(code: 6, modifiers: stroke.modifiers))
        case .deleteForward:
            .send(tildeSequence(code: 3, modifiers: stroke.modifiers))
        case .delete:
            .send(stroke.modifiers.contains(.option) ? Data([27, 127]) : Data([127]))
        case .escape:
            .send(Data([27]))
        case .tab:
            .send(stroke.modifiers.contains(.shift) ? Data("\u{1b}[Z".utf8) : Data([9]))
        case .return:
            .send(Data([13]))
        case .characters(let characters):
            characterAction(characters, modifiers: stroke.modifiers)
        }
    }

    private static func characterAction(
        _ characters: String,
        modifiers: TerminalKeyModifiers
    ) -> TerminalKeyAction {
        if modifiers.contains(.option) {
            return .passThrough
        }
        if modifiers.contains(.control), let byte = controlByte(for: characters) {
            if byte == 3 {
                return .interrupt
            }
            return .send(Data([byte]))
        }
        return .passThrough
    }

    private static func controlByte(for characters: String) -> UInt8? {
        guard characters.unicodeScalars.count == 1,
              let scalar = characters.unicodeScalars.first,
              scalar.isASCII else {
            return nil
        }

        let value = UInt8(scalar.value)
        switch value {
        case 32, 64:
            return 0
        case 65 ... 90:
            return value - 64
        case 97 ... 122:
            return value - 96
        case 91 ... 95:
            return value - 64
        case 63:
            return 127
        default:
            return nil
        }
    }

    private static func cursorSequence(
        final: Character,
        modifiers: TerminalKeyModifiers
    ) -> Data {
        let value = xtermModifierValue(modifiers)
        if value == 1 {
            return Data("\u{1b}[\(final)".utf8)
        }
        return Data("\u{1b}[1;\(value)\(final)".utf8)
    }

    private static func tildeSequence(
        code: Int,
        modifiers: TerminalKeyModifiers
    ) -> Data {
        let value = xtermModifierValue(modifiers)
        if value == 1 {
            return Data("\u{1b}[\(code)~".utf8)
        }
        return Data("\u{1b}[\(code);\(value)~".utf8)
    }

    private static func xtermModifierValue(_ modifiers: TerminalKeyModifiers) -> Int {
        1
            + (modifiers.contains(.shift) ? 1 : 0)
            + (modifiers.contains(.option) ? 2 : 0)
            + (modifiers.contains(.control) ? 4 : 0)
    }
}
