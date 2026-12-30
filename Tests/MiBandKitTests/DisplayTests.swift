import XCTest
@testable import MiBandKit

final class DisplayTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    func testDirectionOrderAndDelta() {
        let a = MiBandReading(date: now.addingTimeInterval(-300), mgDL: 120)
        let b = MiBandReading(date: now, mgDL: 132, direction: "FortyFiveUp")
        let display = MiBandReading.snapshot([a, b], now: now)
        XCTAssertEqual(display?.value, 73)
        XCTAssertEqual(display?.delta, 6)
        XCTAssertEqual(display?.trend, 3)
        XCTAssertNil(MiBandReading.snapshot([b, b], now: now))
        XCTAssertNil(MiBandReading.snapshot([a], now: now)?.delta)
    }

    func testClearAndFreshness() {
        XCTAssertNil(MiBandReading.snapshot([], now: now))
        for age in [-1, 360, 600] {
            XCTAssertNil(MiBandReading.snapshot([.init(date: now.addingTimeInterval(-Double(age)), mgDL: 132)], now: now))
        }
        XCTAssertNil(MiBandReading.snapshot([.init(date: now, mgDL: 0)], now: now))
    }

    func testBundledResources() throws {
        for file in BandPackage.faces + [.receiver] {
            let bytes = try XCTUnwrap(file.load())
            XCTAssertNotNil(BandTransfer(file, file: bytes))
            if file.isFace { XCTAssertEqual(bytes[40..<49], Data(file.id.utf8)) }
        }
    }
}
