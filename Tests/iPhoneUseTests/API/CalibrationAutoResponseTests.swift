import XCTest

@testable import iPhoneUse

final class CalibrationAutoResponseTests: XCTestCase {
    func testCalibrationStartIsMergedWithoutReplacingPerDeviceStatus() throws {
        let existingStatus: [String: Any] = [
            "devices": [[
                "id": "screen-1",
                "pointer": ["automaticCalibration": ["state": "measuring", "progress": 0.5]],
            ]],
            "capture": ["identityState": "verified"],
        ]
        let response = ControlAPI.calibrationAutoResponse(
            [["screen": "screen-1", "state": "not_started", "reason": "Already running"]],
            status: .json(existingStatus, status: 207))

        XCTAssertEqual(response.status, 207)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let devices = try XCTUnwrap(payload["devices"] as? [[String: Any]])
        let pointer = try XCTUnwrap(devices.first?["pointer"] as? [String: Any])
        let automaticCalibration = try XCTUnwrap(pointer["automaticCalibration"] as? [String: Any])
        XCTAssertEqual(automaticCalibration["state"] as? String, "measuring")
        XCTAssertEqual(automaticCalibration["progress"] as? Double, 0.5)
        XCTAssertEqual((payload["capture"] as? [String: String])?["identityState"], "verified")
        let calibrationStart = try XCTUnwrap(payload["calibrationStart"] as? [[String: String]])
        XCTAssertEqual(calibrationStart.first?["screen"], "screen-1")
        XCTAssertEqual(calibrationStart.first?["state"], "not_started")
        XCTAssertEqual(calibrationStart.first?["reason"], "Already running")
    }

    func testInvalidStatusBodyLeavesTheOriginalResponseUntouched() throws {
        let original = HTTPResponse(status: 503, contentType: "application/json", headers: [:], body: Data("not-json".utf8))
        let response = ControlAPI.calibrationAutoResponse([], status: original)

        XCTAssertEqual(response.status, 503)
        XCTAssertEqual(response.body, original.body)
    }
}
