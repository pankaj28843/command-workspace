import Foundation
import XCTest
@testable import CommandWorkspace

final class EmbeddedShellBridgeTests: XCTestCase {
    func testTwoShellSessionsRunConcurrentlyWithIndependentWorkingDirectories() async throws {
        let location = try WorkspaceLocation.current()
        _ = try GuestRootProvisioner.install(location: location)
        let first = EmbeddedTerminalRuntime(location: location)
        let second = EmbeddedTerminalRuntime(location: location)

        async let firstEvents = collectEvents(
            from: first,
            command: "cd /tmp; printf 'first:%s\\n' \"$PWD\"; sleep 1"
        )
        try await Task.sleep(for: .milliseconds(100))
        async let secondEvents = collectEvents(
            from: second,
            command: "cd /home/workspace; printf 'second:%s\\n' \"$PWD\""
        )

        let (firstResult, secondResult) = try await (firstEvents, secondEvents)
        first.shutdown()
        second.shutdown()

        XCTAssertTrue(firstResult.output.contains("first:/tmp"))
        XCTAssertEqual(firstResult.workingDirectory, "/tmp")
        XCTAssertEqual(firstResult.status, 0)
        XCTAssertTrue(secondResult.output.contains("second:/home/workspace"))
        XCTAssertEqual(secondResult.workingDirectory, "/home/workspace")
        XCTAssertEqual(secondResult.status, 0)
    }

    func testInteractiveShellCompletesCommandsAndEscalatesIgnoredInterrupt() throws {
        let location = try WorkspaceLocation.current()
        _ = try GuestRootProvisioner.install(location: location)

        let ready = expectation(description: "interactive shell ready")
        let completed = expectation(description: "first command completed")
        let interrupted = expectation(description: "long command interrupted")
        let stateLock = NSLock()
        var transcript = ""
        var sentCommand = false
        var sawCompletion = false
        var sentInterruptCommand = false
        var requestedEscalation = false
        var sawInterruptTerminalEvent = false
        var exitStatus: Int?
        var runtime: CommandWorkspaceNativeRuntime?

        runtime = CommandWorkspaceNativeRuntime(
            rootPath: location.guestRoot.path,
            homePath: location.home.path,
            managedToolsPath: try XCTUnwrap(
                Bundle.main.url(forResource: "ManagedGuestTools", withExtension: nil)
            ).path,
            output: { data in
                let text = String(decoding: data, as: UTF8.self)
                stateLock.lock()
                transcript.append(text)
                let shouldSend = transcript.contains(ShellStartupHandshake.marker) && !sentCommand
                if shouldSend {
                    sentCommand = true
                }
                let shouldFinish = transcript.contains("__CW_DONE_test:") && !sawCompletion
                if shouldFinish {
                    sawCompletion = true
                }
                let shouldStartInterrupt = shouldFinish && !sentInterruptCommand
                if shouldStartInterrupt {
                    sentInterruptCommand = true
                }
                let shouldEscalate = transcript.contains("__CW_IGNORE_READY__")
                    && !requestedEscalation
                if shouldEscalate {
                    requestedEscalation = true
                }
                let shouldFinishInterrupt = transcript.contains("__CW_DONE_interrupt:")
                    && !sawInterruptTerminalEvent
                if shouldFinishInterrupt {
                    sawInterruptTerminalEvent = true
                }
                stateLock.unlock()

                if shouldSend {
                    ready.fulfill()
                    let command = "__CW_EXEC_test cd /tmp; "
                        + "test \"$(command -v youtube-dl)\" = "
                        + "\"/opt/commandworkspace/bin/youtube-dl\"; "
                        + "test \"$(command -v uvx)\" = "
                        + "\"/opt/commandworkspace/bin/uvx\"; "
                        + "if printf x >> /opt/commandworkspace/bin/youtube-dl; "
                        + "then exit 91; else :; fi; "
                        + "command -v umount >/dev/null || exit 92; "
                        + "if umount /opt/commandworkspace 2>/dev/null; "
                        + "then exit 93; else :; fi; "
                        + "command -v mount >/dev/null || exit 94; "
                        + "if mount -t tmpfs tmpfs /opt/commandworkspace/bin 2>/dev/null; "
                        + "then exit 95; else :; fi; "
                        + "CW_MANAGED_TOOLS_OFFLINE=1 youtube-dl --version; "
                        + "CW_MANAGED_TOOLS_OFFLINE=1 uvx yt-dlp --version\n"
                    runtime?.sendInput(Data(command.utf8))
                }
                if shouldFinish {
                    completed.fulfill()
                }
                if shouldStartInterrupt {
                    let command = "__CW_EXEC_interrupt trap '' INT; "
                        + "printf '__CW_IGNORE_READY__\\n'; "
                        + "while :; do sleep 30; done\n"
                    runtime?.sendInput(Data(command.utf8))
                }
                if shouldEscalate {
                    runtime?.sendInput(ShellInput.interrupt)
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
                        runtime?.stop()
                    }
                }
                if shouldFinishInterrupt {
                    interrupted.fulfill()
                }
            },
            exit: { status in
                stateLock.lock()
                exitStatus = status
                let shouldFinishInterrupt = sentInterruptCommand && !sawInterruptTerminalEvent
                if shouldFinishInterrupt {
                    sawInterruptTerminalEvent = true
                }
                stateLock.unlock()
                if shouldFinishInterrupt {
                    interrupted.fulfill()
                }
            }
        )

        XCTAssertEqual(runtime?.prepare(), 0)
        XCTAssertEqual(
            runtime?.startShell(
                atPath: ShellProfile.sh.path,
                withEnvironment: [
                    "HOME": GuestPath.home.unixValue,
                    "PWD": GuestPath.home.unixValue,
                    "PS1": "",
                    "TERM": "xterm-256color",
                ]
            ),
            0
        )

        wait(for: [ready, completed, interrupted], timeout: 45)
        runtime?.stop()

        stateLock.lock()
        let finalTranscript = transcript
        let finalExitStatus = exitStatus
        let sawInterrupt = sawInterruptTerminalEvent
        stateLock.unlock()
        XCTAssertTrue(
            finalTranscript.contains("__CW_DONE_test:0\t/tmp"),
            "Unexpected guest transcript: \(String(reflecting: finalTranscript))"
        )
        XCTAssertTrue(
            finalTranscript.contains("2026.07.04"),
            "Expected bundled yt-dlp version in: \(String(reflecting: finalTranscript))"
        )
        XCTAssertTrue(
            sawInterrupt,
            "Guest produced neither an interrupt completion nor an exit callback; "
                + "exit=\(String(describing: finalExitStatus)), "
                + "transcript=\(String(reflecting: finalTranscript))"
        )
    }
}

private struct CollectedRuntimeEvents {
    var output = ""
    var workingDirectory: String?
    var status: Int32?
}

private func collectEvents(
    from runtime: EmbeddedTerminalRuntime,
    command: String
) async throws -> CollectedRuntimeEvents {
    let stream = try await runtime.execute(try ShellCommand(command), at: .home)
    var collected = CollectedRuntimeEvents()
    for await event in stream {
        switch event {
        case .output(let chunk):
            collected.output += chunk.text
        case .workingDirectory(let path):
            collected.workingDirectory = path
        case .finished(let status):
            collected.status = status
        case .cancelled, .interrupted:
            break
        }
    }
    return collected
}
