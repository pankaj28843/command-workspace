import Foundation

enum ToolKind: String, Equatable, Sendable {
    case bundledNative
    case alpinePackage
    case pythonTool
}

enum CommandProgressContract: Equatable, Sendable {
    case opaque
    case reportedPercentage
}

struct ToolDefinition: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let kind: ToolKind
    let purpose: String
    let version: String
    let license: String
    let source: String
    let smokeCommand: String
    let commands: [String]
    let progressContract: CommandProgressContract

    init(
        id: String,
        displayName: String,
        kind: ToolKind,
        purpose: String,
        version: String,
        license: String,
        source: String,
        smokeCommand: String,
        commands: [String]? = nil,
        progressContract: CommandProgressContract = .opaque
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.purpose = purpose
        self.version = version
        self.license = license
        self.source = source
        self.smokeCommand = smokeCommand
        self.commands = commands ?? [id]
        self.progressContract = progressContract
    }
}

struct ToolManifest: Equatable, Sendable {
    let schemaVersion: Int
    let tools: [ToolDefinition]

    func tool(named name: String) -> ToolDefinition? {
        tools.first { $0.id == name }
    }

    func progressContract(for command: ShellCommand) -> CommandProgressContract {
        let invokedName: String?
        if command.executable == "uvx" {
            invokedName = command.arguments.dropFirst().first(where: { !$0.hasPrefix("-") })
                .map { String($0.split(separator: "@", maxSplits: 1)[0]) }
        } else {
            invokedName = URL(fileURLWithPath: command.executable).lastPathComponent
        }
        guard let invokedName else { return .opaque }
        return tools.first(where: { $0.commands.contains(invokedName) })?.progressContract ?? .opaque
    }

    static let baseline = ToolManifest(
        schemaVersion: 1,
        tools: [
            ToolDefinition(
                id: "ffmpeg",
                displayName: "ffmpeg",
                kind: .alpinePackage,
                purpose: "Media conversion and processing",
                version: "bundled Alpine tool",
                license: "LGPL/GPL build configuration",
                source: "https://ffmpeg.org",
                smokeCommand: "ffmpeg -version"
            ),
            ToolDefinition(
                id: "ffprobe",
                displayName: "ffprobe",
                kind: .alpinePackage,
                purpose: "Media inspection",
                version: "bundled Alpine tool",
                license: "LGPL/GPL build configuration",
                source: "https://ffmpeg.org",
                smokeCommand: "ffprobe -version"
            ),
            ToolDefinition(
                id: "aria2c",
                displayName: "aria2c",
                kind: .alpinePackage,
                purpose: "Resumable downloads",
                version: "bundled Alpine tool",
                license: "GPL-2.0",
                source: "https://aria2.github.io",
                smokeCommand: "aria2c --version",
                progressContract: .reportedPercentage
            ),
            ToolDefinition(
                id: "yt-dlp",
                displayName: "yt-dlp",
                kind: .pythonTool,
                purpose: "Media extraction through Python tooling",
                version: "bundled pure-Python seed",
                license: "Unlicense",
                source: "https://github.com/yt-dlp/yt-dlp",
                smokeCommand: "uvx yt-dlp --help",
                commands: ["yt-dlp", "youtube-dl"],
                progressContract: .reportedPercentage
            )
        ]
    )
}
