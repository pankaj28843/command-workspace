import Foundation
import XCTest
@testable import CommandWorkspace

final class GuestRootProvisionerTests: XCTestCase {
    func testAppUpdatePreservesACompleteUserManagedGuestRoot() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: temporary) }

        let applicationRoot = temporary.appendingPathComponent("Application", isDirectory: true)
        let documents = temporary.appendingPathComponent("Documents", isDirectory: true)
        let home = documents.appendingPathComponent("Home", isDirectory: true)
        let guestRoot = applicationRoot.appendingPathComponent("GuestRoot", isDirectory: true)
        let guestData = guestRoot.appendingPathComponent("data", isDirectory: true)
        let legacyHome = guestData
            .appendingPathComponent("home", isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
        let userTool = guestData
            .appendingPathComponent("usr/local/bin/user-installed-tool")

        try FileManager.default.createDirectory(
            at: userTool.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: legacyHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data().write(to: guestRoot.appendingPathComponent("meta.db"))
        try Data("kept\n".utf8).write(to: userTool)
        try Data("revision=older\n".utf8).write(
            to: applicationRoot.appendingPathComponent(GuestRootProvisioner.installRecordName)
        )

        let location = WorkspaceLocation(
            root: applicationRoot,
            documents: documents,
            home: home,
            tools: applicationRoot.appendingPathComponent("Tools", isDirectory: true),
            guestRoot: guestRoot,
            legacyGuestHome: legacyHome
        )

        let installed = try GuestRootProvisioner.install(location: location, bundle: .main)

        XCTAssertEqual(installed, guestRoot)
        XCTAssertEqual(try String(contentsOf: userTool, encoding: .utf8), "kept\n")
        XCTAssertFalse(
            try FileManager.default.contentsOfDirectory(atPath: applicationRoot.path)
                .contains(where: { $0.hasPrefix(".GuestRoot.recovery-") })
        )
    }
}
