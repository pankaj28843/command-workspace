import XCTest

@MainActor
final class NativeYTDLPLiveTests: XCTestCase {
    private enum ProofError: Error {
        case missingOutput(String)
        case commandStillRunning
    }

    func testEmbeddedPythonInstallsAndDownloadsWithCurrentYTDLP() throws {
        guard let videoURL = liveFixtureURL else {
            throw XCTSkip("run make runtime-native-yt-dlp-proof to enable the live network proof")
        }
        let app = XCUIApplication()
        app.launch()

        try run(
            "python3 -c \"import pathlib; pathlib.Path('Downloads/native-yt-dlp-proof.mp4').unlink(missing_ok=True); "
                + "print('native-' + 'cleanup:ok')\"",
            expecting: "native-cleanup:ok",
            in: app,
            timeout: 30
        )
        try run(
            "pip install --upgrade yt-dlp certifi",
            expecting: "Successfully installed",
            in: app,
            timeout: 300
        )

        // pip 26 installs a process-wide import audit hook. Relaunching proves
        // package persistence and gives the downloaded tool a clean embedded
        // interpreter until pip is moved to an isolated interpreter host.
        app.terminate()
        app.launch()

        try run(
            "python3 -c \"import subprocess; print('native-subprocess-' + 'spawn:' "
                + "+ str(subprocess._can_fork_exec).lower())\"",
            expecting: "native-subprocess-spawn:false",
            in: app,
            timeout: 60
        )
        try run(
            "python3 -c \"import platform; print('native-' + 'arch:' + platform.machine())\"",
            expecting: "native-arch:arm64",
            in: app,
            timeout: 60
        )
        try run(
            "python3 -c \"import yt_dlp.version; print('native-yt-' + 'dlp-version:' "
                + "+ yt_dlp.version.__version__)\"",
            expecting: "native-yt-dlp-version:",
            in: app,
            timeout: 60
        )
        try run(
            "python3 -c \"import certifi; print('native-ca-' + 'bundle:' + certifi.where())\"",
            expecting: "native-ca-bundle:",
            in: app,
            timeout: 60
        )
        try run(
            "python3 -m yt_dlp --no-playlist -f 18 "
                + "-o ~/Downloads/native-yt-dlp-proof.mp4 \(videoURL)",
            expecting: "[download]",
            in: app,
            timeout: 600
        )
        try run(
            "python3 -c \"import pathlib; p=pathlib.Path('Downloads/native-yt-dlp-proof.mp4'); "
                + "print('native-download-' + 'bytes:' + str(p.stat().st_size))\"",
            expecting: "native-download-bytes:",
            in: app,
            timeout: 60
        )
    }

    private func run(
        _ command: String,
        expecting expectedOutput: String? = nil,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) throws {
        let startingOutputCount = expectedOutput.map { outputCount(containing: $0, in: app) }

        submit(command, in: app)
        if let expectedOutput, let startingOutputCount {
            guard waitForOutputCount(
                greaterThan: startingOutputCount,
                containing: expectedOutput,
                in: app,
                timeout: timeout
            ) else {
                XCTFail("command did not stream expected output: \(expectedOutput)")
                throw ProofError.missingOutput(expectedOutput)
            }
        }
        guard app.buttons["interruptButton"].waitForNonExistence(timeout: timeout) else {
            XCTFail("command remained active past the test-harness deadline")
            throw ProofError.commandStillRunning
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

    private func waitForOutputCount(
        greaterThan startingCount: Int,
        containing text: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let startupDeadline = Date().addingTimeInterval(3)
        var observedRunningCommand = false
        var completionDeadline: Date?
        while Date() < deadline {
            if outputCount(containing: text, in: app) > startingCount {
                return true
            }
            if app.buttons["interruptButton"].exists {
                observedRunningCommand = true
                completionDeadline = nil
            } else if observedRunningCommand {
                completionDeadline = completionDeadline ?? Date().addingTimeInterval(2)
                if let completionDeadline, Date() >= completionDeadline {
                    return false
                }
            } else if Date() >= startupDeadline {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private func outputCount(containing text: String, in app: XCUIApplication) -> Int {
        app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", text)
        ).count
    }

    private var liveFixtureURL: String? {
        #if CW_LIVE_YTDLP_PROOF
        "https://www.youtube.com/watch?v=nTFEUsudhfs"
        #else
        nil
        #endif
    }
}
