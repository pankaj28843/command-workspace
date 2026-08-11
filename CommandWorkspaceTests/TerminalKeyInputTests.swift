import Foundation
import XCTest
@testable import CommandWorkspace

final class TerminalKeyInputTests: XCTestCase {
    func testComposerKeysNavigateHistoryAndPreserveTextEditing() {
        XCTAssertEqual(route(.up, running: false), .previousHistory)
        XCTAssertEqual(route(.down, running: false), .nextHistory)
        XCTAssertEqual(route(.escape, running: false), .clearComposer)
        XCTAssertEqual(route(.tab, running: false), .insertComposer("\t"))
        XCTAssertEqual(route(.characters("x"), running: false), .passThrough)
        XCTAssertEqual(route(.left, running: false), .passThrough)
    }

    func testRunningKeysEncodeTerminalControlSequences() {
        XCTAssertEqual(route(.up), .send(Data("\u{1b}[A".utf8)))
        XCTAssertEqual(route(.down), .send(Data("\u{1b}[B".utf8)))
        XCTAssertEqual(route(.left), .send(Data("\u{1b}[D".utf8)))
        XCTAssertEqual(route(.right), .send(Data("\u{1b}[C".utf8)))
        XCTAssertEqual(route(.home), .send(Data("\u{1b}[H".utf8)))
        XCTAssertEqual(route(.end), .send(Data("\u{1b}[F".utf8)))
        XCTAssertEqual(route(.pageUp), .send(Data("\u{1b}[5~".utf8)))
        XCTAssertEqual(route(.pageDown), .send(Data("\u{1b}[6~".utf8)))
        XCTAssertEqual(route(.delete), .send(Data([127])))
        XCTAssertEqual(route(.deleteForward), .send(Data("\u{1b}[3~".utf8)))
        XCTAssertEqual(route(.return), .send(Data([13])))
        XCTAssertEqual(route(.tab), .send(Data([9])))
        XCTAssertEqual(route(.escape), .send(Data([27])))
    }

    func testModifiersUseXtermAndUnixControlConventions() {
        XCTAssertEqual(
            route(.up, modifiers: [.control]),
            .send(Data("\u{1b}[1;5A".utf8))
        )
        XCTAssertEqual(
            route(.characters("d"), modifiers: [.control]),
            .send(Data([4]))
        )
        XCTAssertEqual(route(.characters("x"), modifiers: [.option]), .passThrough)
        XCTAssertEqual(
            route(.characters("c"), modifiers: [.control]),
            .interrupt
        )
        XCTAssertEqual(
            route(.characters("c"), modifiers: [.command]),
            .passThrough
        )
    }

    func testOrdinaryRunningTextPassesThroughForLayoutAwareTextInput() {
        XCTAssertEqual(route(.characters("æ")), .passThrough)
        XCTAssertEqual(route(.characters("A"), modifiers: [.shift]), .passThrough)
        XCTAssertEqual(route(.characters("@"), modifiers: [.option]), .passThrough)
    }

    func testControlCCancelsDuringProviderStartup() {
        XCTAssertEqual(
            route(.characters("c"), modifiers: [.control], running: true),
            .interrupt
        )
    }

    private func route(
        _ key: TerminalKey,
        modifiers: TerminalKeyModifiers = [],
        running: Bool = true
    ) -> TerminalKeyAction {
        TerminalKeyRouter.action(
            for: TerminalKeyStroke(key: key, modifiers: modifiers),
            commandIsRunning: running
        )
    }
}
