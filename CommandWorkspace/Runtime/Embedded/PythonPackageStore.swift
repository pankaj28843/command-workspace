import Foundation

struct PythonPackageTransaction: Sendable, Equatable {
    let identifier: String
    let stagingURL: URL
    let targetURL: URL
}

enum PythonPackageStoreError: LocalizedError, Equatable {
    case invalidState
    case missingTransaction
    case commitFailed
    case incompatiblePayload(String)

    var errorDescription: String? {
        switch self {
        case .invalidState:
            "embedded Python package state is invalid; existing releases were left untouched"
        case .missingTransaction:
            "embedded Python package transaction is missing"
        case .commitFailed:
            "embedded Python package update could not be activated atomically"
        case .incompatiblePayload(let reason):
            "embedded Python package contains an unsupported payload: \(reason)"
        }
    }
}

/// Keeps pure-Python packages outside the app bundle and changes the active
/// release with one small manifest write. A failed pip run leaves the previous
/// release selected and the incomplete staging directory is discarded.
struct PythonPackageStore {
    private struct State: Codable, Equatable {
        let activeVersion: String
    }

    let root: URL
    private let versions: URL
    private let stateURL: URL
    private let fileManager: FileManager
    private let payloadPolicy: PythonPackagePayloadPolicy

    init(home: URL, fileManager: FileManager = .default) throws {
        self.root = home.appendingPathComponent(".commandworkspace/python", isDirectory: true)
        self.versions = root.appendingPathComponent("versions", isDirectory: true)
        self.stateURL = root.appendingPathComponent("active.json")
        self.fileManager = fileManager
        self.payloadPolicy = PythonPackagePayloadPolicy(fileManager: fileManager)
        try fileManager.createDirectory(at: versions, withIntermediateDirectories: true)
    }

    var activeSite: URL? {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(State.self, from: data),
              UUID(uuidString: state.activeVersion) != nil else {
            return nil
        }

        let active = versions.appendingPathComponent(state.activeVersion, isDirectory: true)
        guard isSafeDirectory(active), fileManager.fileExists(atPath: active.path) else {
            return nil
        }
        return active
    }

    func beginTransaction() throws -> PythonPackageTransaction {
        let identifier = UUID().uuidString
        let staging = versions.appendingPathComponent(".staging-\(identifier)", isDirectory: true)
        if let activeSite {
            try fileManager.copyItem(at: activeSite, to: staging)
        } else {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        }
        return PythonPackageTransaction(
            identifier: identifier,
            stagingURL: staging,
            targetURL: staging
        )
    }

    func commit(_ transaction: PythonPackageTransaction) throws {
        guard isSafeDirectory(transaction.stagingURL),
              fileManager.fileExists(atPath: transaction.stagingURL.path) else {
            throw PythonPackageStoreError.missingTransaction
        }

        try payloadPolicy.prepareForActivation(at: transaction.stagingURL)

        let finalURL = versions.appendingPathComponent(transaction.identifier, isDirectory: true)
        guard !fileManager.fileExists(atPath: finalURL.path) else {
            throw PythonPackageStoreError.commitFailed
        }

        do {
            try fileManager.moveItem(at: transaction.stagingURL, to: finalURL)
            let state = State(activeVersion: transaction.identifier)
            let data = try JSONEncoder().encode(state)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            // The old manifest remains authoritative if either move or state
            // publication fails. An orphaned new version is harmless and can
            // be garbage-collected by a later maintenance pass.
            throw PythonPackageStoreError.commitFailed
        }
    }

    func discard(_ transaction: PythonPackageTransaction) {
        guard isSafeDirectory(transaction.stagingURL) else { return }
        try? fileManager.removeItem(at: transaction.stagingURL)
    }

    private func isSafeDirectory(_ url: URL) -> Bool {
        let normalizedVersions = versions.standardizedFileURL.path
        let normalizedURL = url.standardizedFileURL.path
        guard normalizedURL.hasPrefix(normalizedVersions + "/") else { return false }

        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              values.isSymbolicLink != true,
              values.isDirectory == true else {
            return false
        }
        return true
    }

}
