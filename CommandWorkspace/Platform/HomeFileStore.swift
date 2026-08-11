import Foundation

struct HomeFileEntry: Equatable, Identifiable, Sendable {
    let path: HomePath
    let name: String
    let isDirectory: Bool
    let byteCount: Int64

    var id: String { path.displayValue }
}

enum HomeFileError: LocalizedError, Equatable {
    case invalidName
    case outsideHome
    case sourceUnavailable
    case sourceIsHome
    case sourceContainsSymbolicLink
    case destinationExists
    case directoryExportUnsupported
    case io(String)

    var errorDescription: String? {
        switch self {
        case .invalidName:
            "The file name is not valid."
        case .outsideHome:
            "That path is outside the terminal home."
        case .sourceUnavailable:
            "The selected item is no longer available."
        case .sourceIsHome:
            "The terminal home cannot be imported into itself."
        case .sourceContainsSymbolicLink:
            "The selected directory contains a symbolic link and cannot be imported safely."
        case .destinationExists:
            "A file with that name already exists in the terminal home."
        case .directoryExportUnsupported:
            "Directory export is not supported by this Home action yet."
        case .io(let message):
            message
        }
    }
}

/// The one imperative boundary for files that belong to the terminal HOME.
/// The shell and Files app both operate on this directory; callers never need
/// to reimplement path containment or atomic import behavior.
final class HomeFileStore: @unchecked Sendable {
    let root: URL
    private let fileManager: FileManager

    init(root: URL, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    func list(_ path: HomePath = .home) throws -> [HomeFileEntry] {
        let directory = try url(for: path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw HomeFileError.io("Home path is not a directory: \(path.displayValue)")
        }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: []
            )
        } catch {
            throw HomeFileError.io(error.localizedDescription)
        }

        return urls.compactMap { child in
            guard let childPath = try? HomePath("~\(child.path.dropFirst(directory.path.count))") else {
                return nil
            }
            return try? entry(at: child, path: childPath)
        }
        .sorted {
            if $0.isDirectory != $1.isDirectory {
                return $0.isDirectory && !$1.isDirectory
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func importItem(from source: URL, named requestedName: String? = nil) throws -> HomeFileEntry {
        guard source.isFileURL else { throw HomeFileError.sourceUnavailable }
        let accessed = source.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                source.stopAccessingSecurityScopedResource()
            }
        }

        try rejectSymbolicLink(at: source)
        let sourceURL = canonicalURL(source)
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw HomeFileError.sourceUnavailable
        }
        guard !isWithinRoot(sourceURL) else {
            throw HomeFileError.sourceIsHome
        }
        try rejectSymbolicLinks(in: sourceURL)

        let name = requestedName ?? sourceURL.lastPathComponent
        guard isValidSingleName(name) else { throw HomeFileError.invalidName }
        let destinationPath = HomePath(components: [name])
        let destinationURL = try url(for: destinationPath)
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw HomeFileError.destinationExists
        }

        let stagingURL = root.appendingPathComponent(
            ".importing-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: stagingURL) }

        do {
            try fileManager.copyItem(at: sourceURL, to: stagingURL)
            try rejectSymbolicLinks(in: stagingURL)
            guard !fileManager.fileExists(atPath: destinationURL.path) else {
                throw HomeFileError.destinationExists
            }
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            return try entry(at: destinationURL, path: destinationPath)
        } catch let error as HomeFileError {
            throw error
        } catch {
            throw HomeFileError.io(error.localizedDescription)
        }
    }

    func exportURL(for path: HomePath) throws -> URL {
        let fileURL = try url(for: path)
        try rejectSymbolicLink(at: fileURL)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory) else {
            throw HomeFileError.sourceUnavailable
        }
        guard !isDirectory.boolValue else {
            throw HomeFileError.directoryExportUnsupported
        }
        return fileURL
    }

    private func entry(at url: URL, path: HomePath) throws -> HomeFileEntry {
        let safeURL = canonicalURL(url)
        guard isWithinRoot(safeURL) else { throw HomeFileError.outsideHome }
        let values: URLResourceValues
        do {
            values = try safeURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        } catch {
            throw HomeFileError.io(error.localizedDescription)
        }
        guard let isDirectory = values.isDirectory else {
            throw HomeFileError.sourceUnavailable
        }
        return HomeFileEntry(
            path: path,
            name: path.components.last ?? "~",
            isDirectory: isDirectory,
            byteCount: Int64(values.fileSize ?? 0)
        )
    }

    private func url(for path: HomePath) throws -> URL {
        let candidate = path.components.reduce(root) { partial, component in
            partial.appendingPathComponent(component, isDirectory: false)
        }
        let safeURL = canonicalURL(candidate)
        guard isWithinRoot(safeURL) else { throw HomeFileError.outsideHome }
        return candidate.standardizedFileURL
    }

    private func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func isWithinRoot(_ url: URL) -> Bool {
        let rootPath = root.path
        let candidatePath = canonicalURL(url).path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private func rejectSymbolicLinks(in url: URL) throws {
        try rejectSymbolicLink(at: url)
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }

        for item in enumerator {
            guard let child = item as? URL else { continue }
            try rejectSymbolicLink(at: child)
        }
    }

    private func rejectSymbolicLink(at url: URL) throws {
        do {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                throw HomeFileError.sourceContainsSymbolicLink
            }
        } catch let error as HomeFileError {
            throw error
        } catch {
            throw HomeFileError.io(error.localizedDescription)
        }
    }

    private func isValidSingleName(_ name: String) -> Bool {
        !name.isEmpty &&
            name != "." &&
            name != ".." &&
            !name.contains("/") &&
            !name.contains("\\") &&
            !name.contains("\0")
    }
}
