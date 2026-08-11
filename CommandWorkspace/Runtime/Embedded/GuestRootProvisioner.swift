import Foundation

enum GuestRootError: LocalizedError, Equatable {
    case bundledRootfsMissing
    case incompleteInstalledRoot
    case installationFailed

    var errorDescription: String? {
        switch self {
        case .bundledRootfsMissing:
            "The bundled Alpine guest filesystem is missing. Run `make runtime-rootfs` and rebuild."
        case .incompleteInstalledRoot:
            "The installed guest filesystem is incomplete; user data was left untouched."
        case .installationFailed:
            "The Alpine guest filesystem could not be installed atomically."
        }
    }
}

struct GuestRootProvisioner {
    static let resourceName = "Alpine-3.22.5-x86"
    static let resourceRevision = "12"
    static let installRecordName = "GuestRoot.installation"
    static let legacyHomeMigrationRecordName = "LegacyHome.migrated"

    static func install(
        location: WorkspaceLocation,
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: location.home, withIntermediateDirectories: true)
        _ = try HomeSeedInstaller(
            fileManager: fileManager,
            stateRoot: location.root.appendingPathComponent("HomeSeeds", isDirectory: true)
        ).install(
            ToolHomeDefaults.files,
            in: location.home
        )
        let marker = location.root.appendingPathComponent(installRecordName)
        let rootIsPresent = fileManager.fileExists(atPath: location.guestRoot.path)
        let rootIsComplete = isComplete(location.guestRoot, fileManager: fileManager)

        // The guest root becomes user-managed state as soon as `apk add` runs.
        // App updates therefore never replace a complete root. App-owned tools
        // are updated independently through the read-only bundle mount.
        if rootIsComplete {
            try migrateLegacyHomeIfNeeded(location: location, fileManager: fileManager)
            return location.guestRoot
        }

        if rootIsPresent && !rootIsComplete {
            throw GuestRootError.incompleteInstalledRoot
        }

        guard let bundledRoot = bundle.url(forResource: resourceName, withExtension: nil) else {
            throw GuestRootError.bundledRootfsMissing
        }

        let stagingRoot = location.root.appendingPathComponent(
            ".GuestRoot.installing-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: stagingRoot) }

        do {
            try fileManager.copyItem(at: bundledRoot, to: stagingRoot)
            guard isComplete(stagingRoot, fileManager: fileManager) else {
                throw GuestRootError.installationFailed
            }

            try fileManager.moveItem(at: stagingRoot, to: location.guestRoot)

            let record = "runtime=\(resourceName)\nrevision=\(resourceRevision)\n"
            try Data(record.utf8).write(to: marker, options: .atomic)
            return location.guestRoot
        } catch let error as GuestRootError {
            throw error
        } catch {
            throw GuestRootError.installationFailed
        }
    }

    private static func isComplete(_ root: URL, fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: root.appendingPathComponent("meta.db").path) &&
            fileManager.fileExists(atPath: root.appendingPathComponent("data").path) &&
            fileManager.fileExists(atPath: root
                .appendingPathComponent("data", isDirectory: true)
                .appendingPathComponent("home", isDirectory: true)
                .appendingPathComponent("workspace", isDirectory: true)
                .path)
    }

    private static func migrateLegacyHomeIfNeeded(
        location: WorkspaceLocation,
        fileManager: FileManager
    ) throws {
        let migrationRecord = location.root.appendingPathComponent(
            legacyHomeMigrationRecordName
        )
        guard !fileManager.fileExists(atPath: migrationRecord.path) else { return }

        guard fileManager.fileExists(atPath: location.legacyGuestHome.path) else {
            try Data("complete\n".utf8).write(to: migrationRecord, options: .atomic)
            return
        }

        let legacyItems = try fileManager.contentsOfDirectory(
            at: location.legacyGuestHome,
            includingPropertiesForKeys: nil,
            options: []
        )
        guard !legacyItems.isEmpty else {
            try Data("complete\n".utf8).write(to: migrationRecord, options: .atomic)
            return
        }

        let currentItems = try fileManager.contentsOfDirectory(
            at: location.home,
            includingPropertiesForKeys: nil,
            options: []
        )
        let staging = location.documents.appendingPathComponent(
            ".Home.migrating-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        for item in legacyItems {
            let destination = staging.appendingPathComponent(item.lastPathComponent, isDirectory: false)
            try fileManager.copyItem(at: item, to: destination)
        }

        if currentItems.isEmpty {
            for item in try fileManager.contentsOfDirectory(
                at: staging,
                includingPropertiesForKeys: nil,
                options: []
            ) {
                let destination = location.home.appendingPathComponent(
                    item.lastPathComponent,
                    isDirectory: item.hasDirectoryPath
                )
                try fileManager.moveItem(at: item, to: destination)
            }
        } else {
            let preserved = location.home.appendingPathComponent(
                ".legacy-guest-home-\(UUID().uuidString)",
                isDirectory: true
            )
            try fileManager.moveItem(at: staging, to: preserved)
        }
        try Data("complete\n".utf8).write(to: migrationRecord, options: .atomic)
    }

}
