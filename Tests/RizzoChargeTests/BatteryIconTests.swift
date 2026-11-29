import AppKit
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

    func testBrightChargingDropletsMoveWithinTheBattery() throws {
        let charging = BatterySample(at: .now, state: .charging, percent: 72)
        let unplugged = BatterySample(at: .now, state: .battery, percent: 72)

        func brightGreenPixels(phase: Double) throws -> Set<Int> {
            let data = try XCTUnwrap(statusItemImage(charging, lavaPhase: phase).tiffRepresentation)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            var pixels: Set<Int> = []
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.greenComponent > 0.72, color.redComponent < 0.52 else { continue }
                    XCTAssertLessThan(Double(x) / Double(bitmap.pixelsWide), 0.67)
                    pixels.insert(y * bitmap.pixelsWide + x)
                }
            }
            return pixels
        }

        XCTAssertEqual(statusItemImage(charging).size, statusItemImage(unplugged).size)
        let first = try brightGreenPixels(phase: 0)
        let second = try brightGreenPixels(phase: 0.25)
        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(second.isEmpty)
        XCTAssertNotEqual(first, second)
    }

    func testUnavailableChargeLeavesTheIconEmpty() {
        let interior = CGRect(x: 2, y: 7, width: 15, height: 8)
        XCTAssertTrue(batteryFillRect(in: interior, percent: nil).isEmpty)
    }
}
