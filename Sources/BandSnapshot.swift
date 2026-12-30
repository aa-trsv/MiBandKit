import Foundation

/// Times are seconds since 1970. Only display values cross the BLE boundary.
struct BandSnapshot: Equatable {
    struct Sample {
        let date: Date
        let mg: Int
        let direction: String?
    }
    let stamp: Int
    let value: Int
    let trend: Int
    let delta: Int?
    let clock: String
    static let lifetime = 360
    static let arrows = ["↑↑↑","↑↑","↑","↗","→","↘","↓","↓↓","↓↓↓","—"]
    private static let names = ["TripleUp","DoubleUp","SingleUp","FortyFiveUp","Flat",
                                "FortyFiveDown","SingleDown","DoubleDown","TripleDown"]

    static func clear(at now: Date) -> Self {
        Self(stamp: Int(now.timeIntervalSince1970), value: 0, trend: 9, delta: nil, clock: "0000")
    }

    static func latest(_ rows: [Sample], now: Date = Date()) -> Self? {
        // Same .0555 conversion and one-place rounding as Trio Live Activity.
        func tenths(_ n: Int) -> Int { (n * 555 + 500) / 1000 }
        guard let row = rows.first, (39...600).contains(row.mg), row.date <= now,
              now.timeIntervalSince(row.date) < Double(lifetime) else { return nil }
        let value = tenths(row.mg)
        var change: Int?
        if let previous = rows.dropFirst().first {
            let gap = row.date.timeIntervalSince(previous.date)
            guard gap > 0 else { return nil }
            if gap <= 420, (39...600).contains(previous.mg) { change = value - tenths(previous.mg) }
        }
        let parts = Calendar.current.dateComponents([.hour,.minute], from: row.date)
        let clock = String(format:"%02d%02d", parts.hour ?? 0, parts.minute ?? 0)
        return Self(stamp: Int(row.date.timeIntervalSince1970), value: value,
                    trend: names.firstIndex(of: row.direction ?? "") ?? 9, delta: change, clock: clock)
    }

    func fresh(at now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince1970 - Double(stamp)
        return age >= 0 && age < Double(Self.lifetime)
    }

    var label: String {
        func decimal(_ n: Int) -> String { "\(abs(n)/10),\(abs(n)%10)" }
        let diff = delta.map { ($0 < 0 ? "−" : "+") + decimal($0) } ?? "—"
        return "\(decimal(value)) \(Self.arrows[trend])   \(diff)  ·  \(clock.prefix(2)):\(clock.suffix(2))"
    }
}
