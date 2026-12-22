import AppKit
import XCTest
@testable import RizzoCharge

final class PerformancePolicyTests: XCTestCase {
    func testPowerFlowOnlyAnimatesWhenVisibleAndCharging() {
        for power in [PowerState.connected, .battery, .unknown] {
            XCTAssertFalse(PerformancePolicy.animateRoute(power, visible: true, reduceMotion: false))
        }
        XCTAssertFalse(PerformancePolicy.animateRoute(.charging, visible: false, reduceMotion: false))
        XCTAssertFalse(PerformancePolicy.animateRoute(.charging, visible: true, reduceMotion: true))
        XCTAssertTrue(PerformancePolicy.animateRoute(.charging, visible: true, reduceMotion: false))
    }

    func testPollingAllowsFallbackWhileKeepingVisibleReadingsFresh() {
        XCTAssertEqual(PerformancePolicy.pollInterval(visible: true), 5)
        XCTAssertEqual(PerformancePolicy.pollInterval(visible: false), 30)
        XCTAssertGreaterThan(PerformancePolicy.statusMaxAge, PerformancePolicy.pollInterval(visible: false))
        let sample = BatterySample(at: Date(timeIntervalSince1970: 0), state: .charging, percent: 83)
        XCTAssertNil(sample.fresh(at: Date(timeIntervalSince1970: 20)))
        XCTAssertNotNil(sample.fresh(at: Date(timeIntervalSince1970: 30), maxAge: PerformancePolicy.statusMaxAge))
        XCTAssertNil(sample.fresh(at: Date(timeIntervalSince1970: 30), suspended: true, maxAge: PerformancePolicy.statusMaxAge))
    }

    @MainActor func testLavaCacheReusesRasterizedFramesAndRetainsMotion() async throws {
        let cache = StatusFrameCache()
        let charging = BatterySample(at: .now, state: .charging, percent: 83)
        let other = BatterySample(at: .now, state: .charging, percent: 84)
        let first = cache.image(charging, frame: 0)
        XCTAssertTrue(first === cache.image(charging, frame: 0))
        XCTAssertTrue(first === cache.image(charging, frame: PerformancePolicy.lavaFrameCount))
        let next = cache.image(charging, frame: PerformancePolicy.lavaFrameCount / 4)
        XCTAssertNotEqual(first.tiffRepresentation, next.tiffRepresentation)
        XCTAssertFalse(first === cache.image(other, frame: 0))
        XCTAssertEqual(first.size, NSSize(width: 53, height: 22))
    }
}
