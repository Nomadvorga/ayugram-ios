import UIKit
import XCTest
@testable import AyuPluginBridge

@MainActor
final class AyuPluginDynamicSwitchTests: XCTestCase {
    func testKeylessChangeReloadAndGeneration() async throws {
        let stack = try AyuEndToEnd.shared()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_dynamic_switch", """
        from base_plugin import BasePlugin
        from ui.settings import Switch, Text

        class DynamicPlugin(BasePlugin):
            checked = True

            def changed(self, view, checked):
                assert view is None and type(checked) is bool
                self.checked = checked
                return object()

            def create_settings(self):
                return [Switch(text="Live", get_value=lambda: self.checked, on_change=self.changed),
                        Switch(text="Mirror", get_value=lambda: self.checked),
                        Text("More", create_sub_fragment=self.page)]

            def page(self):
                return [Switch(text="Other", get_value=lambda: self.checked,
                               on_change=lambda value: setattr(self, "checked", value))]
        """))
        let rows = try await stack.service.settings(id)
        XCTAssertEqual(rows.map(\.value), [.bool(true), .bool(true), .null])
        XCTAssertNil(rows[0].key)
        let generation = try XCTUnwrap(rows[0].pythonGeneration)
        do {
            try await stack.service.set(rows[1], value: .bool(false), pluginID: id)
            XCTFail("Read-only switch accepted a change")
        } catch AyuPluginService.Failure.operation("SETTING_DISABLED") {}
        do {
            try await stack.service.set(rows[0], value: .integer(0), pluginID: id)
            XCTFail("A switch must receive a boolean")
        } catch AyuPluginService.Failure.protocolError {}
        let reload = self.expectation(forNotification: AyuPluginNativeHost.settingsDidChange, object: stack.service.host) { note in
            note.userInfo?["pluginID"] as? String == id && note.userInfo?["generation"] as? String == generation
        }
        try await stack.service.set(rows[0], value: .bool(false), pluginID: id)
        await self.fulfillment(of: [reload], timeout: 5)
        let changed = try await stack.service.settings(id)
        XCTAssertEqual(changed.map(\.value), [.bool(false), .bool(false), .null])
        let opener = try XCTUnwrap(changed[2].descriptor["create_sub_fragment"]["$callback"].string)
        let nested = try await stack.service.subpage(pluginID: id, callbackID: opener)
        try await stack.service.set(nested[0], value: .bool(true), pluginID: id)
        let updated = try await stack.service.subpage(pluginID: id, callbackID: opener)
        XCTAssertEqual(updated.first?.value, .bool(true))
        XCTAssertTrue(stack.stored(id).isEmpty)
        try await stack.service.disable(id)
        XCTAssertFalse(stack.service.shouldReloadSettings(pluginID: id, generation: generation))
        try await stack.service.enable(id)
        do {
            try await stack.service.set(updated[0], value: .bool(false), pluginID: id)
            XCTFail("Previous generation changed a re-enabled plugin")
        } catch AyuPluginService.Failure.operation("STALE_SETTING") {}
        let fresh = try await stack.service.settings(id)
        XCTAssertEqual(fresh.first?.value, .bool(true))
        await stack.remove(id)
    }

    func testManagerReadsBackTheGetterAndDisablesDependentRow() async throws {
        let stack = try AyuEndToEnd.shared()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_dynamic_manager", """
        from base_plugin import BasePlugin
        from ui.settings import Switch

        class ManagerPlugin(BasePlugin):
            locked = False

            def change(self, checked):
                self.locked = not checked

            def create_settings(self):
                return [Switch(text="Always on", get_value=lambda: True, on_change=self.change),
                        Switch(text="Dependent", enabled=not self.locked,
                               get_value=lambda: self.locked, on_change=self.change)]
        """))
        let screen = AyuPluginSettingsViewController(service: stack.service, plugin: try XCTUnwrap(stack.record(id)))
        screen.loadViewIfNeeded()
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        let table = try XCTUnwrap(screen.tableView)
        @MainActor func toggle(_ index: Int) throws -> UISwitch {
            guard index < screen.tableView(table, numberOfRowsInSection: 0) else { throw AyuPluginService.Failure.protocolError }
            let cell = screen.tableView(table, cellForRowAt: IndexPath(row: index, section: 0))
            return try XCTUnwrap(cell.accessoryView as? UISwitch)
        }
        @MainActor func waitForRows() async throws {
            let deadline = Date().addingTimeInterval(5)
            while !table.isUserInteractionEnabled && Date() < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(table.isUserInteractionEnabled)
            XCTAssertEqual(screen.tableView(table, numberOfRowsInSection: 0), 2)
        }
        try await waitForRows()
        XCTAssertTrue(try toggle(0).isOn)
        XCTAssertTrue(try toggle(1).isEnabled)
        screen.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await waitForRows()
        XCTAssertTrue(try toggle(0).isOn, "The listener left the first switch on")
        XCTAssertTrue(try toggle(1).isOn)
        XCTAssertFalse(try toggle(1).isEnabled)
        try await stack.service.disable(id)
        XCTAssertEqual(screen.tableView(table, numberOfRowsInSection: 0), 0)
        await stack.remove(id)
    }
}
