import CryptoKit
import Foundation

/// The immutable metadata that accompanies one installed tool release.
///
/// A release is executable only after its payload has been copied into the
/// workspace, hashed, and activated by `ToolInstallStore`. Downloaders and
/// package-manager adapters produce this value; they do not edit activation
/// state directly.
struct ToolRelease: Codable, Equatable, Sendable {
    let toolID: String
    let version: String
    let runtimeABI: String
    let payloadDigest: String

    init(toolID: String, version: String, runtimeABI: String, payloadDigest: String) {
        self.toolID = toolID
        self.version = version
        self.runtimeABI = runtimeABI
        self.payloadDigest = payloadDigest
    }
}

struct ToolActivation: Codable, Equatable, Sendable {
    let toolID: String
    let version: String
    let runtimeABI: String
    let payloadDigest: String

    init(_ release: ToolRelease) {
        self.toolID = release.toolID
        self.version = release.version
        self.runtimeABI = release.runtimeABI
        self.payloadDigest = release.payloadDigest
    }

    var release: ToolRelease {
        ToolRelease(
            toolID: toolID,
            version: version,
            runtimeABI: runtimeABI,
            payloadDigest: payloadDigest
        )
    }
}

/// This is the only mutable decision record for installed tools.
///
/// Payload directories are immutable. Replacing this small JSON document is
/// the commit point, so a process or app interruption leaves either the old
/// activation or the new activation intact.
struct ToolActivationState: Codable, Equatable, Sendable {
    var active: [String: ToolActivation] = [:]
    var previous: [String: ToolActivation] = [:]
}

enum ToolUpdateError: Error, Equatable {
    case invalidIdentifier
    case invalidRelease
    case incompatibleRuntime(expected: String, actual: String)
    case noRollbackAvailable
}

/// Functional core for tool activation. It knows nothing about URLs, network,
/// package managers, or UIKit/SwiftUI.
enum ToolUpdateCore {
    static func activate(
        _ release: ToolRelease,
        in state: ToolActivationState,
        supportedRuntimeABI: String
    ) throws -> ToolActivationState {
        try validate(release, supportedRuntimeABI: supportedRuntimeABI)

        var next = state
        if let current = state.active[release.toolID], current != ToolActivation(release) {
            next.previous[release.toolID] = current
        }
        next.active[release.toolID] = ToolActivation(release)
        return next
    }

    static func rollback(
        toolID: String,
        in state: ToolActivationState,
        supportedRuntimeABI: String
    ) throws -> ToolActivationState {
        guard let old = state.previous[toolID] else {
            throw ToolUpdateError.noRollbackAvailable
        }
        guard old.runtimeABI == supportedRuntimeABI else {
            throw ToolUpdateError.incompatibleRuntime(
                expected: supportedRuntimeABI,
                actual: old.runtimeABI
            )
        }

        var next = state
        if let current = state.active[toolID] {
            next.previous[toolID] = current
        }
        next.active[toolID] = old
        return next
    }

    private static func validate(
        _ release: ToolRelease,
        supportedRuntimeABI: String
    ) throws {
        guard isSafePathSegment(release.toolID), isSafePathSegment(release.version),
              !release.runtimeABI.isEmpty, !release.payloadDigest.isEmpty
        else {
            throw ToolUpdateError.invalidRelease
        }
        guard release.runtimeABI == supportedRuntimeABI else {
            throw ToolUpdateError.incompatibleRuntime(
                expected: supportedRuntimeABI,
                actual: release.runtimeABI
            )
        }
    }

    private static func isSafePathSegment(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }
}

enum ToolInstallError: Error, Equatable {
    case invalidPayload
    case payloadDigestMismatch(expected: String, actual: String)
    case missingRelease
    case releaseMismatch
    case activeReleaseUnavailable
    case fileSystem(String)
}

/// Canonical digest for a payload directory. File names and bytes are both
/// hashed in sorted order so two copies are comparable across machines.
enum ToolPayloadDigest {
    static func of(directory: URL, fileManager: FileManager = .default) throws -> String {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: []
        ) else {
            throw ToolInstallError.invalidPayload
        }

        let files = enumerator.compactMap { item -> URL? in
            guard let url = item as? URL else { return nil }
            guard url.lastPathComponent != ToolInstallStore.releaseFileName else { return nil }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                return nil
            }
            return url
        }.sorted { $0.path < $1.path }

        var hasher = SHA256()
        for file in files {
            let relativePath = String(file.path.dropFirst(directory.path.count + 1))
            hasher.update(data: Data(relativePath.utf8))
            hasher.update(data: Data([0]))

            guard let handle = try? FileHandle(forReadingFrom: file) else {
                throw ToolInstallError.invalidPayload
            }
            defer { try? handle.close() }

            while true {
                let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Persistence shell around the activation core.
///
/// Layout:
///
///     Tools/<tool>/versions/<version>/...
///     Tools/activation.json
///
/// A staged payload is never referenced by activation.json. The JSON file is
/// replaced atomically only after the final version directory has been fully
/// copied and verified. Old versions remain available for rollback and are
/// intentionally not removed during activation.
actor ToolInstallStore {
    static let releaseFileName = "release.json"
    static let activationFileName = "activation.json"

    let root: URL
    let supportedRuntimeABI: String
    private let fileManager: FileManager

    init(
        root: URL,
        supportedRuntimeABI: String,
        fileManager: FileManager = .default
    ) throws {
        self.root = root
        self.supportedRuntimeABI = supportedRuntimeABI
        self.fileManager = fileManager
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func stage(_ release: ToolRelease, from payload: URL) throws {
        let staged = try stagedURL(for: release)
        try removeIfPresent(staged)
        try fileManager.createDirectory(at: staged, withIntermediateDirectories: true)

        do {
            let entries = try fileManager.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
            guard !entries.contains(where: { $0.lastPathComponent == Self.releaseFileName }) else {
                throw ToolInstallError.invalidPayload
            }
            for entry in entries {
                try fileManager.copyItem(
                    at: entry,
                    to: staged.appendingPathComponent(entry.lastPathComponent, isDirectory: entry.hasDirectoryPath)
                )
            }

            let actualDigest = try ToolPayloadDigest.of(directory: staged, fileManager: fileManager)
            guard actualDigest == release.payloadDigest else {
                throw ToolInstallError.payloadDigestMismatch(
                    expected: release.payloadDigest,
                    actual: actualDigest
                )
            }
            try writeRelease(release, to: staged)
        } catch {
            try? removeIfPresent(staged)
            throw error
        }
    }

    @discardableResult
    func activate(_ release: ToolRelease) throws -> ToolActivationState {
        let staged = try stagedURL(for: release)
        let installed = try installedURL(for: release)

        try verifyRelease(release, at: staged)
        if fileManager.fileExists(atPath: installed.path) {
            try verifyRelease(release, at: installed)
            try removeIfPresent(staged)
        } else {
            try fileManager.moveItem(at: staged, to: installed)
        }

        let current = try loadState()
        let next = try ToolUpdateCore.activate(
            release,
            in: current,
            supportedRuntimeABI: supportedRuntimeABI
        )
        do {
            try writeStateAtomically(next)
        } catch {
            // The new payload remains immutable but unreachable; the old
            // activation record is still intact and can continue to run.
            throw error
        }
        return next
    }

    @discardableResult
    func rollback(toolID: String) throws -> ToolActivationState {
        let current = try loadState()
        let next = try ToolUpdateCore.rollback(
            toolID: toolID,
            in: current,
            supportedRuntimeABI: supportedRuntimeABI
        )
        guard let release = next.active[toolID]?.release else {
            throw ToolInstallError.activeReleaseUnavailable
        }
        try verifyRelease(release, at: try installedURL(for: release))
        try writeStateAtomically(next)
        return next
    }

    func state() throws -> ToolActivationState {
        try loadState()
    }

    func activeRelease(for toolID: String) throws -> ToolRelease? {
        let state = try loadState()
        guard let activation = state.active[toolID] else { return nil }
        let release = activation.release
        do {
            try verifyRelease(release, at: try installedURL(for: release))
            return release
        } catch {
            if let previous = state.previous[toolID]?.release {
                try verifyRelease(previous, at: try installedURL(for: previous))
                return previous
            }
            throw ToolInstallError.activeReleaseUnavailable
        }
    }

    /// Removes only abandoned staging directories. Installed versions and the
    /// activation record are never garbage-collected as part of recovery.
    func recover() throws {
        let tools = try contents(of: root)
        for toolDirectory in tools {
            let versions = toolDirectory.appendingPathComponent("versions", isDirectory: true)
            guard fileManager.fileExists(atPath: versions.path) else { continue }
            for item in try contents(of: versions) where item.lastPathComponent.hasSuffix(".staging") {
                try removeIfPresent(item)
            }
        }
    }

    private func loadState() throws -> ToolActivationState {
        let url = root.appendingPathComponent(Self.activationFileName)
        guard fileManager.fileExists(atPath: url.path) else { return ToolActivationState() }
        do {
            return try JSONDecoder().decode(ToolActivationState.self, from: Data(contentsOf: url))
        } catch {
            throw ToolInstallError.fileSystem("activation record is unreadable: \(error.localizedDescription)")
        }
    }

    private func writeStateAtomically(_ state: ToolActivationState) throws {
        let destination = root.appendingPathComponent(Self.activationFileName)
        let temporary = root.appendingPathComponent(".\(Self.activationFileName).tmp")
        let data = try JSONEncoder.sorted.encode(state)
        try data.write(to: temporary, options: [.atomic])
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    private func writeRelease(_ release: ToolRelease, to directory: URL) throws {
        let data = try JSONEncoder.sorted.encode(release)
        try data.write(to: directory.appendingPathComponent(Self.releaseFileName), options: [.atomic])
    }

    private func verifyRelease(_ release: ToolRelease, at directory: URL) throws {
        guard fileManager.fileExists(atPath: directory.path) else {
            throw ToolInstallError.missingRelease
        }
        let descriptorURL = directory.appendingPathComponent(Self.releaseFileName)
        guard let data = try? Data(contentsOf: descriptorURL),
              let stored = try? JSONDecoder().decode(ToolRelease.self, from: data),
              stored == release
        else {
            throw ToolInstallError.releaseMismatch
        }
        let actualDigest = try ToolPayloadDigest.of(directory: directory, fileManager: fileManager)
        guard actualDigest == release.payloadDigest else {
            throw ToolInstallError.payloadDigestMismatch(
                expected: release.payloadDigest,
                actual: actualDigest
            )
        }
    }

    private func stagedURL(for release: ToolRelease) throws -> URL {
        try releaseDirectory(for: release, suffix: ".staging")
    }

    private func installedURL(for release: ToolRelease) throws -> URL {
        try releaseDirectory(for: release, suffix: "")
    }

    private func releaseDirectory(for release: ToolRelease, suffix: String) throws -> URL {
        guard Self.isSafePathSegment(release.toolID), Self.isSafePathSegment(release.version) else {
            throw ToolInstallError.invalidPayload
        }
        let versions = root
            .appendingPathComponent(release.toolID, isDirectory: true)
            .appendingPathComponent("versions", isDirectory: true)
        try fileManager.createDirectory(at: versions, withIntermediateDirectories: true)
        return versions.appendingPathComponent(release.version + suffix, isDirectory: true)
    }

    private func contents(of directory: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        do {
            return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            throw ToolInstallError.fileSystem(error.localizedDescription)
        }
    }

    private func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw ToolInstallError.fileSystem(error.localizedDescription)
        }
    }

    private static func isSafePathSegment(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
