import XCTest

@MainActor
final class CommandWorkspaceUITests: XCTestCase {
    private let sessionEnvironmentKey = "CW_UI_TEST_SESSION_ID"
    private var sessionID: String!

    override func setUp() {
        super.setUp()
        sessionID = UUID().uuidString
    }

    func testTerminalStartsWithCommandInput() {
        let app = isolatedApplication()
        app.launch()

        XCTAssertTrue(app.navigationBars["Local"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["command"].exists)
        XCTAssertFalse(app.buttons["Run"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["terminalContext"].exists)
        XCTAssertFalse(app.staticTexts["sessionHint"].exists)
    }

    func testCommandAccessoryProvidesShellEditingControls() {
        let app = isolatedApplication()
        app.launch()

        let field = app.textFields["command"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()

        XCTAssertTrue(app.buttons["keyboard.tab"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["keyboard.escape"].exists)
        XCTAssertTrue(app.buttons["keyboard.historyPrevious"].exists)
        XCTAssertTrue(app.buttons["keyboard.historyNext"].exists)
        XCTAssertTrue(app.buttons["keyboard.controlC"].exists)
        XCTAssertTrue(app.buttons["keyboard.selectAll"].exists)
        XCTAssertTrue(app.buttons["keyboard.copy"].exists)
        XCTAssertTrue(app.buttons["keyboard.paste"].exists)
        XCTAssertTrue(app.buttons["keyboard.dismiss"].exists)

        field.typeText("draft")
        app.buttons["keyboard.escape"].tap()
        XCTAssertEqual(field.value as? String, "command")

        submit("echo history-check", in: app)
        app.buttons["keyboard.historyPrevious"].tap()
        XCTAssertEqual(field.value as? String, "echo history-check")
    }

    func testTerminalHistoryProvidesPersistentCopyAllAction() {
        let app = isolatedApplication()
        app.launch()

        let copyAll = app.buttons["terminal.copyAll"]
        XCTAssertTrue(copyAll.waitForExistence(timeout: 3))
        XCTAssertFalse(copyAll.isEnabled)

        submit("printf copy-history-proof", in: app)
        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS[c] %@", "copy-history-proof")
            ).firstMatch.waitForExistence(timeout: 10)
        )
        XCTAssertTrue(copyAll.isEnabled)
        XCTAssertEqual(copyAll.label, "Copy all terminal history")
    }

    func testTerminalSessionMenuOffersClearAndNewSession() {
        let app = isolatedApplication()
        app.launch()

        XCTAssertTrue(app.buttons["terminal.newSession"].waitForExistence(timeout: 3))
        let menu = app.buttons["terminal.sessionMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.tap()

        XCTAssertTrue(app.buttons["Clear history"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["New session"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Rename session"].exists)
        XCTAssertTrue(app.buttons["Close session"].exists)
    }

    func testCreatesAndSwitchesIndependentSessions() {
        let app = isolatedApplication()
        app.launch()

        let field = app.textFields["command"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("draft in Local")

        app.buttons["terminal.newSession"].tap()

        XCTAssertTrue(app.navigationBars["Local 2"].waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "command")
        field.tap()
        field.typeText("draft in Local 2")

        openSessionListIfNeeded(in: app)
        app.buttons["Local, ready"].tap()

        XCTAssertTrue(app.navigationBars["Local"].waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "draft in Local")

        openSessionListIfNeeded(in: app)
        app.buttons["Local 2, ready"].tap()
        XCTAssertEqual(field.value as? String, "draft in Local 2")
    }

    func testSwitchingSessionsLeavesLongCommandRunning() {
        let app = isolatedApplication()
        app.launch()

        submit("sleep 30", in: app)
        XCTAssertTrue(app.buttons["terminal.newSession"].waitForExistence(timeout: 3))
        app.buttons["terminal.newSession"].tap()

        openSessionListIfNeeded(in: app)
        XCTAssertTrue(app.buttons["Local, running"].waitForExistence(timeout: 5))
        app.buttons["Local, running"].tap()
        XCTAssertTrue(app.buttons["Interrupt"].waitForExistence(timeout: 3))
        app.buttons["Interrupt"].tap()
        XCTAssertTrue(app.staticTexts["interrupted"].waitForExistence(timeout: 5))
    }

    private func openSessionListIfNeeded(in app: XCUIApplication) {
        let compactSwitcher = app.buttons["terminal.sessionSwitcher"]
        if compactSwitcher.exists {
            compactSwitcher.tap()
        }
    }

    func testPhysicalKeyboardRoutesHistoryAndTerminalKeys() {
        let app = isolatedApplication()
        app.launch()

        submit("echo hardware-history", in: app)
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 10))

        let field = app.textFields["command"]
        field.tap()
        field.typeKey(.upArrow, modifierFlags: [])
        XCTAssertEqual(field.value as? String, "echo hardware-history")

        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        submit("read -r value; printf '%s' \"$value\" | od -An -tx1", in: app)
        XCTAssertTrue(app.staticTexts["stdin >"].waitForExistence(timeout: 5))

        field.tap()
        field.typeKey(.upArrow, modifierFlags: [])
        app.keyboards.buttons["return"].tap()

        let encodedArrow = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "1b 5b 41")
        ).firstMatch
        XCTAssertTrue(encodedArrow.waitForExistence(timeout: 10))
    }

    func testShellPickerStartsBashWhenSelectedBeforeTheFirstCommand() {
        let app = isolatedApplication()
        app.launch()

        let picker = app.buttons["shellPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertTrue(picker.isEnabled)
        picker.tap()

        let bash = app.buttons["Bash"]
        XCTAssertTrue(bash.waitForExistence(timeout: 3))
        bash.tap()

        let context = app.descendants(matching: .any)["terminalContext"]
        XCTAssertTrue(context.label.localizedCaseInsensitiveContains("bash"))

        submit(
            "if [ -n \"$BASH_VERSION\" ]; then printf 'shell:bash\\n'; "
                + "else printf 'shell:not-bash\\n'; fi",
            in: app
        )
        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "shell:bash")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    func testEmbeddedShellRunsEcho() {
        let app = isolatedApplication()
        app.launch()

        submit("echo native-runtime", in: app)

        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "native-runtime")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    func testNativeFrameworkCommandWritesAndReadsHome() {
        let app = isolatedApplication()
        app.launch()

        submit("touch ~/native-provider-proof.txt", in: app)
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 10))

        submit("ls ~/native-provider-proof.txt", in: app)
        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "native-provider-proof.txt")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    func testEmbeddedGuestRunsApk() {
        let app = isolatedApplication()
        app.launch()

        submit("apk --version", in: app)

        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "apk-tools")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 10))
    }

    func testEmbeddedGuestProvidesBashAndZsh() {
        let app = isolatedApplication()
        app.launch()

        submit("command -v bash && command -v zsh", in: app)

        let bash = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "/bin/bash")
        ).firstMatch
        let zsh = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "/bin/zsh")
        ).firstMatch
        XCTAssertTrue(bash.waitForExistence(timeout: 10))
        XCTAssertTrue(zsh.waitForExistence(timeout: 10))
    }

    func testEmbeddedShellHonorsNoglob() {
        let app = isolatedApplication()
        app.launch()

        submit("set -f && printf 'noglob:%s\\n' *", in: app)

        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "noglob:*")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    func testEmbeddedGuestRunsUvxYtDlpHelp() {
        let app = isolatedApplication()
        app.launch()

        submit("uvx yt-dlp --help", in: app)

        // Installer progress can push the opening Usage line into the compact
        // scrollback's omitted middle. The complete journal retains it; this
        // surface-level smoke waits for provider-confirmed completion.
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 180))
    }

    func testEmbeddedGuestRunsGenericUvxWheelEntryPoint() {
        let app = isolatedApplication()
        app.launch()

        submit(
            "uvx --from /usr/local/share/commandworkspace/python/cw-proof/"
                + "commandworkspace_proof-0.1.0-py3-none-any.whl "
                + "commandworkspace-proof",
            in: app
        )

        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "pip-home-proof")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 180))
    }

    func testEmbeddedGuestRunsPythonAndReadsHomeFile() {
        let app = isolatedApplication()
        app.launch()

        submit(
            "python3 -c \"open('/home/workspace/python-proof.txt','w').write('python-home')\"",
            in: app
        )
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 15))

        submit("cat ~/python-proof.txt", in: app)

        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "python-home")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    func testNativePythonInstallsAndReloadsUniversalWheel() {
        let app = isolatedApplication()
        app.launch()

        let wheelBase64 =
            "UEsDBBQAAAAIAIFWC11H1NaNNAAAADkAAAAlAAAAbmF0aXZlX3Byb29mLTAuMS4wLmRpc3QtaW5mby9NRVRBREFUQfNNLUlMSSxJ1A1LLSrOzM+zUjDSM+TyS8xNtVLISyzJLEvVLSjKz0/jgssb6BnqGXBxAQBQSwMEFAAAAAgAgVYLXTcMhcbQAAAAKgEAACMAAABuYXRpdmVfcHJvb2YtMC4xLjAuZGlzdC1pbmZvL1JFQ09SRH3MsXKCMAAA0N1viUiAFDp0QKFiNXKlwVCXXFQoEZqkEKD+fSfvOvk+4EluxFgy3SlVLRgTUhjGLH0Dfc0d9PTSlxe6YnoQb9AJxvX7ct8NJM+89ARdFWz1oSb5b/a1P0EFPDST/7q5bUHLti6iN3MhK7XAMQmjkIT3W2xdkaCh4SRZk82tXHrkSmv1I+jRMH52rthv7EOD9TQB5D++aRLHu3v8rXx9VvgY4HbzOkQfUQcdnn4WqKU5LvjOey5GU7WycicQBI/jLF6lWQTA7A9QSwMEFAAAAAgAgVYLXYLaQ7hYAAAAWAAAACIAAABuYXRpdmVfcHJvb2YtMC4xLjAuZGlzdC1pbmZvL1dIRUVMBcFBCoMwEAXQ/ZwiFxhpcZcLSHdFpK7H+GmlOhMmCeLtfW/+ATt/4GUzjeHZPWiAwqWax5DsOETX0/xfsiTQaFb5VfjdHPu2xFC9gSb5xpCvntUULHoR3VBLAwQUAAAACACBVgtdJ+GqoyoAAAAtAAAAGAAAAG5hdGl2ZV9wcm9vZi9fX2luaXRfXy5weUtJTVMoKMrPT9PQtOJSAIKi1JLSojwF9bzEksyyVN3yjNTUHF2wCnUuAFBLAQIUAxQAAAAIAIFWC11H1NaNNAAAADkAAAAlAAAAAAAAAAAAAACAAQAAAABuYXRpdmVfcHJvb2YtMC4xLjAuZGlzdC1pbmZvL01FVEFEQVRBUEsBAhQDFAAAAAgAgVYLXTcMhcbQAAAAKgEAACMAAAAAAAAAAAAAAIABdwAAAG5hdGl2ZV9wcm9vZi0wLjEuMC5kaXN0LWluZm8vUkVDT1JEUEsBAhQDFAAAAAgAgVYLXYLaQ7hYAAAAWAAAACIAAAAAAAAAAAAAAIABiAEAAG5hdGl2ZV9wcm9vZi0wLjEuMC5kaXN0LWluZm8vV0hFRUxQSwECFAMUAAAACACBVgtdJ+GqoyoAAAAtAAAAGAAAAAAAAAAAAAAAgAEgAgAAbmF0aXZlX3Byb29mL19faW5pdF9fLnB5UEsFBgAAAAAEAAQAOgEAAIACAAAAAA=="

        submit(
            "python3 -c \"open('/home/workspace/native_proof-0.1.0-py3-none-any.whl','wb').write(__import__('base64').b64decode('\(wheelBase64)'))\"",
            in: app
        )
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 15))

        submit("pip install --no-index --no-deps ~/native_proof-0.1.0-py3-none-any.whl", in: app)
        let installed = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "Successfully installed native-proof")
        ).firstMatch
        XCTAssertTrue(installed.waitForExistence(timeout: 30))

        let importCommand = "python3 -c \"import native_proof; print(native_proof.proof())\""
        submit(importCommand, in: app)
        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS[c] %@", "native-wheel-proof")
            ).firstMatch.waitForExistence(timeout: 15)
        )

        app.terminate()
        app.launch()
        submit(importCommand, in: app)
        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS[c] %@", "native-wheel-proof")
            ).firstMatch.waitForExistence(timeout: 15)
        )
    }

    func testNativePythonUsesIOSPlatformWithoutForkExec() {
        let app = isolatedApplication()
        app.launch()

        submit(
            "python3 -c \"import subprocess,sys; print('python-platform:' "
                + "+ sys.platform + ':' + str(subprocess._can_fork_exec).lower())\"",
            in: app
        )

        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS[c] %@", "python-platform:ios:false")
            ).firstMatch.waitForExistence(timeout: 30)
        )
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 15))
    }

    func testEmbeddedGuestInstallsAndReloadsPurePythonPackageFromBundledSource() {
        let app = isolatedApplication()
        app.launch()

        submit(
            "rm -rf \"$HOME/.cw-python-lane\" && " +
                "mkdir -p \"$HOME/.cw-python-lane/site-packages\" && " +
                "python3 -m pip install --no-index --no-cache-dir " +
                "--disable-pip-version-check --no-deps --no-build-isolation " +
                "--target \"$HOME/.cw-python-lane/site-packages\" " +
                "/usr/local/share/commandworkspace/python/cw-proof/" +
                "commandworkspace_proof-0.1.0-py3-none-any.whl && " +
                "PYTHONPATH=\"$HOME/.cw-python-lane/site-packages\" " +
                "python3 -c \"import commandworkspace_proof; " +
                "print(commandworkspace_proof.proof())\"",
            in: app
        )
        let installed = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "pip-home-proof")
        ).firstMatch
        XCTAssertTrue(installed.waitForExistence(timeout: 30))

        app.terminate()
        app.launch()

        submit(
            "PYTHONPATH=\"$HOME/.cw-python-lane/site-packages\" " +
                "python3 -c \"import commandworkspace_proof; " +
                "print(commandworkspace_proof.proof())\"",
            in: app
        )
        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS[c] %@", "pip-home-proof")
            ).firstMatch.waitForExistence(timeout: 10)
        )
    }

    func testInteractiveShellPreservesDirectoryAndEnvironment() {
        let app = isolatedApplication()
        app.launch()

        submit("cd /tmp", in: app)
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 15))

        submit("export CW_SENTINEL=ok", in: app)
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 10))

        submit("printf \"%s\\n\" \"$CW_SENTINEL\"", in: app)
        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "ok")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))

        submit("pwd", in: app)
        let path = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "/tmp")
        ).firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 10))
    }

    func testShellCreatedFileAppearsInHome() {
        let app = isolatedApplication()
        app.launch()

        submit("cd ~ && printf 'from-shell\\n' > from-shell.txt", in: app)
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 10))

        let homeButton = app.buttons["Home"]
        XCTAssertTrue(homeButton.waitForExistence(timeout: 3))
        homeButton.tap()

        XCTAssertTrue(app.staticTexts["from-shell.txt"].waitForExistence(timeout: 5))
    }

    func testLongRunningCommandCanBeInterrupted() {
        let app = isolatedApplication()
        app.launch()

        submit("sleep 30", in: app)
        let interruptButton = app.buttons["Interrupt"]
        XCTAssertTrue(interruptButton.waitForExistence(timeout: 5))
        interruptButton.tap()

        XCTAssertTrue(app.staticTexts["interrupted"].waitForExistence(timeout: 10))
    }

    func testIgnoredInterruptEscalatesWithoutCrashing() {
        let app = isolatedApplication()
        app.launch()

        submit("trap '' INT; printf 'ignoring-int\\n'; while :; do sleep 30; done", in: app)
        let ready = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "ignoring-int")
        ).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 10))

        let interruptButton = app.buttons["Interrupt"]
        XCTAssertTrue(interruptButton.waitForExistence(timeout: 5))
        interruptButton.tap()

        XCTAssertTrue(app.staticTexts["interrupted"].waitForExistence(timeout: 10))
    }

    func testActiveGuestCommandReceivesLineFromTheComposer() {
        let app = isolatedApplication()
        app.launch()

        submit("read -r value; printf 'read:%s\\n' \"$value\"", in: app)

        let field = app.textFields["command"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["stdin >"].waitForExistence(timeout: 3))
        field.tap()
        field.typeText("terminal-input")
        app.keyboards.buttons["return"].tap()

        let output = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "read:terminal-input")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    func testRelaunchRecoversAnInFlightRun() {
        let app = isolatedApplication()
        app.launch()

        submit("sleep 30", in: app)
        XCTAssertTrue(app.buttons["Interrupt"].waitForExistence(timeout: 5))
        app.terminate()

        app.launch()
        XCTAssertTrue(app.staticTexts["interrupted"].waitForExistence(timeout: 10))
    }

    func testRelaunchPreservesNonHomeCurrentDirectory() {
        let app = isolatedApplication()
        app.launch()

        submit("cd /tmp", in: app)
        XCTAssertTrue(app.staticTexts["exit 0"].waitForExistence(timeout: 15))

        app.terminate()
        app.launch()

        let context = app.descendants(matching: .any)["terminalContext"]
        XCTAssertTrue(context.waitForExistence(timeout: 10))
        XCTAssertTrue(context.label.localizedCaseInsensitiveContains("/tmp"))
        submit("pwd", in: app)

        let output = app.staticTexts["/tmp"]
        XCTAssertTrue(output.waitForExistence(timeout: 10))
    }

    private func isolatedApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment[sessionEnvironmentKey] = sessionID
        return app
    }

    private func submit(_ command: String, in app: XCUIApplication) {
        let field = app.textFields["command"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText(command)
        let returnKey = app.keyboards.buttons["return"]
        XCTAssertTrue(returnKey.waitForExistence(timeout: 3))
        returnKey.tap()
    }
}
