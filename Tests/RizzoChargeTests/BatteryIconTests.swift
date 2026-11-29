import CoreGraphics
import XCTest
@testable import RizzoCharge

final class BatteryIconTests: XCTestCase {
    func testFillUsesTheReportedPercentageAcrossTheEntireRange() {
        let interior = CGRect(x: 2, y: 7, width: 15, height: 8)
        for percent in 0...100 {
            let fill = batteryFillRect(in: interior, percent: percent)
            XCTAssertEqual(fill.origin, interior.origin)
            XCTAssertEqual(fill.height, interior.height)
            XCTAssertEqual(fill.width / interior.width, CGFloat(percent) / 100, accuracy: 0.000001)
        }
    }

    func testLavaFramesChangeOnlyWhileCharging() throws {
        let charging = BatterySample(at: .now, state: .charging, percent: 72)
        let unplugged = BatterySample(at: .now, state: .battery, percent: 72)

        let first = try XCTUnwrap(statusItemImage(charging, lavaPhase: 0).tiffRepresentation)
        let second = try XCTUnwrap(statusItemImage(charging, lavaPhase: 0.25).tiffRepresentation)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, statusItemImage(charging, lavaPhase: 1).tiffRepresentation)
        XCTAssertEqual(statusItemImage(unplugged).tiffRepresentation,
                       statusItemImage(unplugged, lavaPhase: 0.25).tiffRepresentation)
    }

    func testUnavailableChargeLeavesTheIconEmpty() {
        let interior = CGRect(x: 2, y: 7, width: 15, height: 8)
        XCTAssertTrue(batteryFillRect(in: interior, percent: nil).isEmpty)
    }
}
