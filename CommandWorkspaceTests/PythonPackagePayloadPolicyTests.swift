import Foundation
import XCTest
@testable import CommandWorkspace

final class PythonPackagePayloadPolicyTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PythonPackagePayloadPolicyTests-(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryRoot)
        temporaryRoot = nil
    }

    func testCommitMakesPipConsoleLauncherInertBeforeActivation() throws {
        let store = try makeStore()
        let transaction = try store.beginTransaction()
        let launcher = try makeExecutable(
            at: transaction.stagingURL.appendingPathComponent("bin/yt-dlp"),
            contents: "#!/private/var/containers/Bundle/Application/app/CommandWorkspace\nimport sys\n"
        )

        try store.commit(transaction)

        let activeLauncher = try XCTUnwrap(store.activeSite?.appendingPathComponent("bin/yt-dlp"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: launcher.path))
        XCTAssertEqual(try permissions(of: activeLauncher) & 0o111, 0)
        XCTAssertEqual(
            try String(contentsOf: activeLauncher, encoding: .utf8),
            "#!/private/var/containers/Bundle/Application/app/CommandWorkspace\nimport sys\n"
        )
    }

    func testCommitMakesExecutablePythonSourceInPackageDataInert() throws {
        let store = try makeStore()
        let transaction = try store.beginTransaction()
        let source = try makeExecutable(
            at: transaction.stagingURL.appendingPathComponent("package/tool.py"),
            contents: "#!/usr/bin/env python3\nprint('safe package data')\n"
        )

        try store.commit(transaction)

        let activeSource = try XCTUnwrap(store.activeSite?.appendingPathComponent("package/tool.py"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try permissions(of: activeSource) & 0o111, 0)
    }

    func testCommitRejectsExecutableWithoutShebangInConsoleBin() throws {
        let store = try makeStore()
        let transaction = try store.beginTransaction()
        _ = try makeExecutable(
            at: transaction.stagingURL.appendingPathComponent("bin/not-a-launcher"),
            contents: "import sys\n"
        )

        XCTAssertThrowsError(try store.commit(transaction)) { error in
            guard case let .incompatiblePayload(reason) = error as? PythonPackageStoreError else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("executable file"))
        }
    }

    func testCommitRejectsOpaqueExecutablePackageData() throws {
        let store = try makeStore()
        let transaction = try store.beginTransaction()
        let executable = transaction.stagingURL.appendingPathComponent("package/opaque-tool")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([0x00, 0x01, 0x02, 0x03, 0x04]).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        XCTAssertThrowsError(try store.commit(transaction)) { error in
            guard case let .incompatiblePayload(reason) = error as? PythonPackageStoreError else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("executable file"))
        }
    }

    func testNextTransactionStartsFromActiveGenerationWithoutMutatingIt() throws {
        let store = try makeStore()
        let first = try store.beginTransaction()
        let package = first.stagingURL.appendingPathComponent("example.py")
        try Data("version = 'old'\n".utf8).write(to: package)
        try store.commit(first)

        let second = try store.beginTransaction()
        let stagedPackage = second.stagingURL.appendingPathComponent("example.py")
        XCTAssertEqual(try String(contentsOf: stagedPackage, encoding: .utf8), "version = 'old'\n")

        try Data("version = 'new'\n".utf8).write(to: stagedPackage)

        let activePackage = try XCTUnwrap(store.activeSite).appendingPathComponent("example.py")
        XCTAssertEqual(try String(contentsOf: activePackage, encoding: .utf8), "version = 'old'\n")
    }

    private func makeStore() throws -> PythonPackageStore {
        try PythonPackageStore(home: temporaryRoot.appendingPathComponent("Home", isDirectory: true))
    }

    private func makeExecutable(at url: URL, contents: String) throws -> URL {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }
}
