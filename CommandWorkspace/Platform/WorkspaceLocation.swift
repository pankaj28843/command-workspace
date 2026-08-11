import Foundation

struct WorkspaceLocation: Sendable {
    let root: URL
    let documents: URL
    let home: URL
    let tools: URL
    let guestRoot: URL
    let legacyGuestHome: URL

    static func current(fileManager: FileManager = .default) throws -> WorkspaceLocation {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = applicationSupport.appendingPathComponent("CommandWorkspace", isDirectory: true)
        let documents = try fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let tools = root.appendingPathComponent("Tools", isDirectory: true)
        let guestRoot = root.appendingPathComponent("GuestRoot", isDirectory: true)
        let home = documents
            .appendingPathComponent("Home", isDirectory: true)
        let legacyGuestHome = guestRoot
            .appendingPathComponent("data", isDirectory: true)
            .appendingPathComponent("home", isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
        try fileManager.createDirectory(at: tools, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        return WorkspaceLocation(
            root: root,
            documents: documents,
            home: home,
            tools: tools,
            guestRoot: guestRoot,
            legacyGuestHome: legacyGuestHome
        )
    }
}
