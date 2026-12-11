import XCTest
@testable import iPhoneUse

final class InputBackendPreferencesTests: XCTestCase {
    private let modern = "00008101-0018242C3400001E"
    private let older = "00008030-001A690E2EC3802E"

    func testEachExactDeviceRestoresSavedChoiceAcrossControllerRecreation() {
        let suite = "iPhoneUse.InputPreferenceTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = InputBackendPreferences(defaults: defaults)
        store.save(.ble, physicalID: modern)
        store.save(.usb, physicalID: older)
        let restartedStore = InputBackendPreferences(defaults: UserDefaults(suiteName: suite)!)
        let controller = USBInputController(requireUSB: { _ in XCTFail("Restore must not imply readiness") },
                                            preferences: restartedStore)
        XCTAssertEqual(controller.selected(modern), .ble)
        XCTAssertEqual(controller.selected(older), .usb)
        XCTAssertFalse(controller.applyDefault(physicalID: modern, version: "17.3"))
        XCTAssertEqual(controller.selected(modern), .ble, "Saved Bluetooth beats the iOS 17.3 default")
        XCTAssertEqual(controller.selected("unknown"), .ble)
        XCTAssertTrue(controller.stop(waitTimeout: 1))
    }

    func testDefaultsAndLaunchOverridesNeverOverwriteSavedUserChoice() throws {
        let suite = "iPhoneUse.InputPreferenceTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = InputBackendPreferences(defaults: defaults)
        let automatic = USBInputController(requireUSB: { _ in }, preferences: store)
        XCTAssertTrue(automatic.applyDefault(physicalID: modern, version: "17.3"))
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertTrue(automatic.stop(waitTimeout: 1))
        store.save(.ble, physicalID: modern)
        let launch = USBInputController(requireUSB: { _ in }, preferences: store)
        try launch.selectAtLaunch(physicalID: modern)
        XCTAssertEqual(launch.selected(modern), .ble, "The launch override is pending until a capture is verified")
        XCTAssertEqual(store.load()[modern], .ble)
        XCTAssertTrue(launch.stop(waitTimeout: 1))
        let restarted = USBInputController(preferences: store)
        XCTAssertEqual(restarted.selected(modern), .ble)
        XCTAssertTrue(restarted.stop(waitTimeout: 1))
    }

    /// The stored key is the app's capture identity, which macOS 27 publishes as
    /// an opaque screen-capture UUID. Format is therefore not a UDID check; the
    /// record must still be bounded/printable and only an exact key may match.
    func testMalformedRecordsAreDroppedAndOpaqueKeysNeverMatchByPrefix() {
        let suite = "iPhoneUse.InputPreferenceTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            [modern: "ble", older: "invalid", "": "usb", "bad\nkey": "usb",
             String(repeating: "x", count: 129): "usb"],
            forKey: InputBackendPreferences.defaultsKey)
        let store = InputBackendPreferences(defaults: defaults)
        XCTAssertEqual(store.load(), [modern: .ble])
        let captureUUID = "55CF8322-ED1A-4F7F-994E-BFB58571C45E"
        store.save(.usb, physicalID: captureUUID)
        XCTAssertEqual(store.load()[captureUUID], .usb)
        XCTAssertNil(store.load()["55CF8322"])
        let controller = USBInputController(requireUSB: { _ in throw USBBackendCompatibility.Failure.unavailable },
                                            preferences: store)
        XCTAssertEqual(controller.selected(captureUUID), .usb)
        XCTAssertEqual(controller.selected("55CF8322"), .ble, "No prefix matching between identities")
        XCTAssertThrowsError(try controller.checkSelection(.usb, id: modern))
        XCTAssertEqual(store.load()[modern], .ble)
        XCTAssertEqual(controller.selected(modern), .ble)
        XCTAssertTrue(controller.stop(waitTimeout: 1))
    }
}
