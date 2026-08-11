import Foundation

/// A small readline-like history model for the native command composer.
///
/// The runtime still receives complete shell commands, so this model owns only
/// composer navigation. It preserves the text the user had before pressing
/// Up, then restores that draft after the newest history entry.
struct CommandHistory: Equatable, Sendable {
    private(set) var commands: [String]
    private var position: Int
    private var draft = ""

    init(commands: [String] = []) {
        self.commands = commands.filter { !$0.isEmpty }
        self.position = self.commands.count
    }

    mutating func record(_ command: String) {
        guard !command.isEmpty else { return }
        commands.append(command)
        position = commands.count
        draft = ""
    }

    mutating func edited(_ text: String) {
        position = commands.count
        draft = text
    }

    mutating func previous(from currentText: String) -> String? {
        guard !commands.isEmpty else { return nil }
        if position == commands.count {
            draft = currentText
        }
        guard position > 0 else { return commands[0] }
        position -= 1
        return commands[position]
    }

    mutating func next() -> String? {
        guard position < commands.count else { return nil }
        position += 1
        return position == commands.count ? draft : commands[position]
    }
}
