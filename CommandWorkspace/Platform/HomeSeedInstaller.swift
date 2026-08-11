import Foundation

struct HomeSeed: Equatable, Sendable {
    let relativePath: String
    let contents: Data
    let permissions: Int
}

enum HomeSeedInstallResult: Equatable, Sendable {
    case installed(String)
    case updated(String)
    case preserved(String)
}

enum HomeSeedError: LocalizedError, Equatable {
    case invalidRelativePath(String)
    case unsafeParent(String)

    var errorDescription: String? {
        switch self {
        case .invalidRelativePath(let path):
            "Home seed path is not relative and contained: \(path)"
        case .unsafeParent(let path):
            "Home seed parent is not a regular directory: \(path)"
        }
    }
}

struct HomeSeedInstaller {
    private let fileManager: FileManager
    private let stateRoot: URL?

    init(fileManager: FileManager = .default, stateRoot: URL? = nil) {
        self.fileManager = fileManager
        self.stateRoot = stateRoot
    }

    func install(_ seeds: [HomeSeed], in home: URL) throws -> [HomeSeedInstallResult] {
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        if let stateRoot {
            try fileManager.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        }
        return try seeds.map { seed in
            let components = try pathComponents(for: seed.relativePath)
            let parent = try prepareParent(
                components: Array(components.dropLast()),
                in: home
            )
            let destination = parent.appendingPathComponent(components.last!, isDirectory: false)

            if fileManager.fileExists(atPath: destination.path) {
                let values = try destination.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                )
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    return .preserved(seed.relativePath)
                }

                let currentContents = try Data(contentsOf: destination)
                if currentContents == seed.contents {
                    try record(seed)
                    return .preserved(seed.relativePath)
                }
                guard try recordedContents(for: seed) == currentContents else {
                    return .preserved(seed.relativePath)
                }

                try write(seed, to: destination)
                try record(seed)
                return .updated(seed.relativePath)
            }

            if try recordedContents(for: seed) != nil {
                return .preserved(seed.relativePath)
            }

            let result = try installNew(seed, at: destination)
            if result == .installed(seed.relativePath) {
                try record(seed)
            }
            return result
        }
    }

    private func installNew(_ seed: HomeSeed, at destination: URL) throws -> HomeSeedInstallResult {
        let staging = stagingURL(for: destination)
        defer { try? fileManager.removeItem(at: staging) }
        try write(seed, to: staging)

        do {
            try fileManager.moveItem(at: staging, to: destination)
            return .installed(seed.relativePath)
        } catch where fileManager.fileExists(atPath: destination.path) {
            return .preserved(seed.relativePath)
        }
    }

    private func write(_ seed: HomeSeed, to destination: URL) throws {
        try seed.contents.write(to: destination, options: .atomic)
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: seed.permissions)],
            ofItemAtPath: destination.path
        )
    }

    private func record(_ seed: HomeSeed) throws {
        guard let recordURL = recordURL(for: seed.relativePath) else { return }
        try seed.contents.write(to: recordURL, options: .atomic)
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: recordURL.path
        )
    }

    private func recordedContents(for seed: HomeSeed) throws -> Data? {
        guard let recordURL = recordURL(for: seed.relativePath),
              fileManager.fileExists(atPath: recordURL.path) else {
            return nil
        }
        return try Data(contentsOf: recordURL)
    }

    private func recordURL(for relativePath: String) -> URL? {
        guard let stateRoot else { return nil }
        let name = Data(relativePath.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return stateRoot.appendingPathComponent("\(name).seed", isDirectory: false)
    }

    private func stagingURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).installing-\(UUID().uuidString)",
            isDirectory: false
        )
    }

    private func pathComponents(for relativePath: String) throws -> [String] {
        let components = relativePath.split(
            separator: "/",
            omittingEmptySubsequences: false
        ).map(String.init)
        guard !relativePath.hasPrefix("/"),
              !components.isEmpty,
              components.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0")
              }) else {
            throw HomeSeedError.invalidRelativePath(relativePath)
        }
        return components
    }

    private func prepareParent(components: [String], in home: URL) throws -> URL {
        var parent = home.standardizedFileURL
        for component in components {
            let candidate = parent.appendingPathComponent(component, isDirectory: true)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory) {
                let values = try candidate.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard isDirectory.boolValue, values.isSymbolicLink != true else {
                    throw HomeSeedError.unsafeParent(candidate.path)
                }
            } else {
                try fileManager.createDirectory(
                    at: candidate,
                    withIntermediateDirectories: false
                )
            }
            parent = candidate
        }
        return parent
    }
}

enum ToolHomeDefaults {
    static let files = [
        HomeSeed(
            relativePath: ".config/aria2/aria2.conf",
            contents: Data(aria2Configuration.utf8),
            permissions: 0o600
        ),
    ]

    private static let aria2Configuration = """
    # CommandWorkspace starter defaults. Edit or replace this file freely.
    ca-certificate=/etc/ssl/certs/ca-certificates.crt
    check-certificate=true
    async-dns=false

    """
}
