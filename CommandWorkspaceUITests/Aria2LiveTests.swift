import XCTest

@MainActor
final class Aria2LiveTests: XCTestCase {
    private enum ProofError: Error {
        case missingOutput(String)
    }

    func testAria2StreamsInterruptsResumesAndPersistsHTTPSDownload() throws {
        guard liveProofEnabled else {
            throw XCTSkip("run make runtime-aria2-proof to enable the live network proof")
        }

        let app = XCUIApplication()
        app.launchEnvironment["CW_UI_TEST_SESSION_ID"] = UUID().uuidString
        app.launch()

        try run(
            "mkdir -p ~/Downloads && "
                + "rm -f ~/Downloads/aria2-proof.tar.xz "
                + "~/Downloads/aria2-proof.tar.xz.aria2 ~/Downloads/aria2-proof.log && "
                + "cat ~/.config/aria2/aria2.conf",
            expecting: "async-dns=false",
            in: app,
            timeout: 30
        )
        try run(
            "aria2c --version",
            expecting: "aria2 version 1.37.0",
            in: app,
            timeout: 30
        )

        submit(downloadCommand(limit: "128K", logRequests: false), in: app)
        guard waitForNewOutput(containing: "DL:", in: app, timeout: 45) else {
            XCTFail("aria2c did not stream a progress summary")
            throw ProofError.missingOutput("DL:")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        let interrupt = app.buttons["interruptButton"]
        XCTAssertTrue(interrupt.exists)
        interrupt.tap()
        XCTAssertTrue(waitForLatestStatus("interrupted", in: app, timeout: 20))

        try run(
            "partial=$(wc -c < ~/Downloads/aria2-proof.tar.xz) && "
                + "test \"$partial\" -gt 1048576 && test \"$partial\" -lt 1705256 && "
                + "test -f ~/Downloads/aria2-proof.tar.xz.aria2 && "
                + "rm -f ~/Downloads/aria2-proof.log && "
                + "printf 'aria2-partial-bytes:%s\\n' \"$partial\"",
            expecting: "aria2-partial-bytes:",
            in: app,
            timeout: 30
        )

        try run(
            downloadCommand(limit: "512K", logRequests: true),
            expecting: "Download complete",
            in: app,
            timeout: 120
        )
        try run(
            "grep -E 'Range: bytes=[1-9][0-9]*-' ~/Downloads/aria2-proof.log >/dev/null "
                + "&& printf '%s\\n' aria2-range-resume",
            expecting: "aria2-range-resume",
            in: app,
            timeout: 30
        )
        try assertProofHash(in: app)

        app.terminate()
        app.launch()
        try assertProofHash(in: app)
    }

    private func assertProofHash(in app: XCUIApplication) throws {
        try run(
            "sha256sum ~/Downloads/aria2-proof.tar.xz",
            expecting: expectedSHA256,
            in: app,
            timeout: 30
        )
    }

    private func downloadCommand(limit: String, logRequests: Bool) -> String {
        let logOptions = logRequests
            ? "--log ~/Downloads/aria2-proof.log --log-level=info "
            : ""
        return "aria2c --summary-interval=1 --split=1 --max-download-limit=\(limit) "
            + logOptions
            + "--dir ~/Downloads --out aria2-proof.tar.xz \(sourceURL)"
    }

    private func run(
        _ command: String,
        expecting expectedOutput: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) throws {
        submit(command, in: app)
        guard waitForLatestCommand(command, in: app, timeout: 10),
              waitForLatestStatus("exit 0", in: app, timeout: timeout) else {
            XCTFail("command did not finish successfully: \(command)")
            throw ProofError.missingOutput("exit 0")
        }
        guard latestRunOutputContains(expectedOutput, in: app) else {
            XCTFail("command did not stream expected output: \(expectedOutput)")
            throw ProofError.missingOutput(expectedOutput)
        }
    }

    private func submit(_ command: String, in app: XCUIApplication) {
        let field = app.textFields["command"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(command)
        let returnKey = app.keyboards.buttons["return"]
        XCTAssertTrue(returnKey.waitForExistence(timeout: 5))
        returnKey.tap()
    }

    private func waitForNewOutput(
        containing text: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if latestRunOutputContains(text, in: app) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private func latestRunOutputContains(_ text: String, in app: XCUIApplication) -> Bool {
        latestRun(in: app).staticTexts.matching(
            NSPredicate(
                format: "identifier == %@ AND label CONTAINS[c] %@",
                "terminal.run.output",
                text
            )
        ).firstMatch.exists
    }

    private func waitForLatestStatus(
        _ status: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let statusElement = latestRun(in: app).staticTexts.matching(
                identifier: "terminal.run.status"
            ).firstMatch
            if statusElement.exists, statusElement.label == status {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private func waitForLatestCommand(
        _ command: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let commandElement = latestRun(in: app).staticTexts.matching(
                identifier: "terminal.run.command"
            ).firstMatch
            if commandElement.exists, commandElement.label.hasSuffix(command) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private func latestRun(in app: XCUIApplication) -> XCUIElement {
        let runs = app.otherElements.matching(identifier: "terminal.run")
        return runs.element(boundBy: max(runs.count - 1, 0))
    }

    private let sourceURL =
        "https://github.com/aria2/aria2/releases/download/release-1.37.0/aria2-1.37.0.tar.xz"
    private let expectedSHA256 =
        "60a420ad7085eb616cb6e2bdf0a7206d68ff3d37fb5a956dc44242eb2f79b66b"

    private var liveProofEnabled: Bool {
        #if CW_LIVE_ARIA2_PROOF
        true
        #else
        false
        #endif
    }
}
