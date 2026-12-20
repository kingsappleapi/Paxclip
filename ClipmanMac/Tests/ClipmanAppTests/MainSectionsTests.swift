import AppKit
import ClipmanCore
import XCTest
@testable import Paxclip

final class MainSectionsTests: XCTestCase {
    @MainActor func testPrimaryNavigationSwitchesMainWindowSections() throws {
        _ = NSApplication.shared
        let controller = HistoryWindowController()
        let window = try XCTUnwrap(controller.window)

        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? []
                + view.subviews.flatMap { buttons(in: $0) }
        }

        for (title, expected) in [
            (Localization.t("Devices"), "devices"),
            (Localization.t("Transfers"), "transfers"),
            (Localization.t("Settings"), "settings"),
            (Localization.t("Clipboard"), "clipboard")
        ] {
            let button = try XCTUnwrap(buttons(in: window.contentView!).first { $0.title == title })
            button.performClick(nil)
            XCTAssertEqual(controller.activeSection, expected)
            let historyWindow = try XCTUnwrap(window as? HistoryWindow)
            XCTAssertEqual(historyWindow.clipboardShortcutsEnabled, expected == "clipboard")
            window.contentView?.layoutSubtreeIfNeeded()
        }
        window.orderOut(nil)
    }
}
