import Foundation

/// One display-only sensor measurement. Use the original measurement timestamp.
/// Direction uses Nightscout names, for example "Flat" or "FortyFiveUp".
public struct MiBandReading: Equatable, Sendable {
    public let date: Date
    public let mgDL: Int
    public let direction: String?

    public init(date: Date, mgDL: Int, direction: String? = nil) {
        self.date = date
        self.mgDL = mgDL
        self.direction = direction
    }

    static func snapshot(_ readings: [Self], now: Date = Date()) -> BandSnapshot? {
        let newest = readings.sorted { $0.date > $1.date }.prefix(2)
        return BandSnapshot.latest(newest.map {
            .init(date: $0.date, mg: $0.mgDL, direction: $0.direction)
        }, now: now)
    }
}

#if os(iOS)
/// Keep one instance in the host, independent of SwiftUI screen recreation.
/// No database, sensor or therapy APIs are needed by this package.
@MainActor public final class MiBandClient {
    let probe = Probe()
    let hostName: String
    private var started = false

    public init(hostName: String) {
        self.hostName = hostName
    }

    public var isEnabled: Bool { probe.automatic }

    /// Register once on startup. The host reads fresh sensor data on enable or reconnect.
    public func start(onRefresh: @escaping @MainActor () -> Void) {
        guard !started else { return }
        started = true
        probe.refresh = { Task { @MainActor in onRefresh() } }
        probe.resumeLive()
    }

    /// Pass the last two sensor readings or an empty array to clear the display.
    public func update(_ readings: [MiBandReading]) {
        guard isEnabled else { return }
        probe.update(MiBandReading.snapshot(readings))
    }

    /// Use as the onDismiss action for the settings cover. Live mode stays connected.
    public func settingsClosed() {
        if !probe.automatic && !probe.operating { probe.stop() }
    }
}
#endif
