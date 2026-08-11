import Foundation
import XCTest
@testable import CommandWorkspace

final class HomeSeedInstallerTests: XCTestCase {
    func testInstallsNestedSeedWithPrivatePermissions() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let seed = HomeSeed(
            relativePath: ".config/example/tool.conf",
            contents: Data("enabled=true\n".utf8),
            permissions: 0o600
        )

        let result = try HomeSeedInstaller().install([seed], in: home)
        let installed = home.appendingPathComponent(seed.relativePath)

        XCTAssertEqual(result, [.installed(seed.relativePath)])
        XCTAssertEqual(try Data(contentsOf: installed), seed.contents)
        let attributes = try FileManager.default.attributesOfItem(atPath: installed.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testPreservesAnExistingUserEditedFile() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let destination = home.appendingPathComponent(".config/aria2/aria2.conf")
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("user-choice=true\n".utf8).write(to: destination)

        let result = try HomeSeedInstaller().install(ToolHomeDefaults.files, in: home)

        XCTAssertEqual(result, [.preserved(".config/aria2/aria2.conf")])
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "user-choice=true\n")
    }

    func testRejectsPathsThatCouldEscapeHome() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let invalid = HomeSeed(
            relativePath: "../outside.conf",
            contents: Data(),
            permissions: 0o600
        )

        XCTAssertThrowsError(try HomeSeedInstaller().install([invalid], in: home)) { error in
            XCTAssertEqual(error as? HomeSeedError, .invalidRelativePath("../outside.conf"))
        }
    }

    func testAria2DefaultContainsOnlySecurityAndCompatibilitySettings() {
        let aria2 = try? XCTUnwrap(
            ToolHomeDefaults.files.first { $0.relativePath == ".config/aria2/aria2.conf" }
        )
        let text = aria2.flatMap { String(data: $0.contents, encoding: .utf8) } ?? ""

        XCTAssertTrue(text.contains("ca-certificate=/etc/ssl/certs/ca-certificates.crt\n"))
        XCTAssertTrue(text.contains("check-certificate=true\n"))
        XCTAssertTrue(text.contains("async-dns=false\n"))
        XCTAssertFalse(text.contains("continue="))
        XCTAssertFalse(text.contains("file-allocation="))
        XCTAssertFalse(text.contains("summary-interval="))
        XCTAssertFalse(text.contains("enable-rpc=true"))
    }

    func testDoesNotReinstallAManagedSeedAfterTheUserDeletesIt() throws {
        let home = temporaryHome()
        let state = temporaryHome()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: state)
        }
        let seed = HomeSeed(
            relativePath: ".config/example/tool.conf",
            contents: Data("offered=true\n".utf8),
            permissions: 0o600
        )
        let installer = HomeSeedInstaller(stateRoot: state)
        let destination = home.appendingPathComponent(seed.relativePath)

        XCTAssertEqual(try installer.install([seed], in: home), [.installed(seed.relativePath)])
        try FileManager.default.removeItem(at: destination)

        XCTAssertEqual(try installer.install([seed], in: home), [.preserved(seed.relativePath)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testUpdatesAByteForByteUntouchedManagedSeed() throws {
        let home = temporaryHome()
        let state = temporaryHome()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: state)
        }
        let original = HomeSeed(
            relativePath: ".config/example/tool.conf",
            contents: Data("revision=one\n".utf8),
            permissions: 0o600
        )
        let replacement = HomeSeed(
            relativePath: original.relativePath,
            contents: Data("revision=two\n".utf8),
            permissions: 0o600
        )
        let installer = HomeSeedInstaller(stateRoot: state)

        XCTAssertEqual(try installer.install([original], in: home), [.installed(original.relativePath)])
        XCTAssertEqual(try installer.install([replacement], in: home), [.updated(original.relativePath)])
        XCTAssertEqual(
            try Data(contentsOf: home.appendingPathComponent(original.relativePath)),
            replacement.contents
        )
    }

    func testPreservesAnEditedManagedSeedAcrossCatalogUpdates() throws {
        let home = temporaryHome()
        let state = temporaryHome()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: state)
        }
        let original = HomeSeed(
            relativePath: ".config/example/tool.conf",
            contents: Data("revision=one\n".utf8),
            permissions: 0o600
        )
        let replacement = HomeSeed(
            relativePath: original.relativePath,
            contents: Data("revision=two\n".utf8),
            permissions: 0o600
        )
        let installer = HomeSeedInstaller(stateRoot: state)
        _ = try installer.install([original], in: home)
        let destination = home.appendingPathComponent(original.relativePath)
        try Data("my-setting=true\n".utf8).write(to: destination, options: .atomic)

        XCTAssertEqual(
            try installer.install([replacement], in: home),
            [.preserved(original.relativePath)]
        )
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "my-setting=true\n")
    }

    private func temporaryHome() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "CommandWorkspace-home-seed-\(UUID().uuidString)",
            isDirectory: true
        )
    }
}
