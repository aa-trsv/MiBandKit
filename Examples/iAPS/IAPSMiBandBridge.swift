import Combine
import Foundation
import MiBandKit
import UIKit

/// Output only. This observer never registers a CGM or writes back into iAPS.
@MainActor final class IAPSMiBandBridge: GlucoseObserver {
    static let shared = IAPSMiBandBridge()
    let client = MiBandClient(hostName: "iAPS")
    private var storage: GlucoseStorage?
    private var device: DeviceDataManager?
    private var foreground: AnyCancellable?

    private init() {}

    func start(broadcaster: Broadcaster, storage: GlucoseStorage, device: DeviceDataManager) {
        guard self.storage == nil else { return }
        self.storage = storage
        self.device = device
        broadcaster.register(GlucoseObserver.self, observer: self)
        foreground = Foundation.NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reload() }
        client.start { [weak self] in self?.reload() }
    }

    nonisolated func glucoseDidUpdate(_: [BloodGlucose]) {
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }

    private func reload() {
        guard client.isEnabled else { return }
        guard let storage, let cgm = device?.cgmManager,
              KnownPlugins.cgmIdForStatistics(for: cgm) != "simulator"
        else {
            client.update([])
            return
        }
        client.update(Self.displayReadings(storage.retrieveRaw()))
    }

    // Use the calibrated unfiltered field shown in the iAPS home header.
    // A missing or invalid latest value must not resurface an older reading.
    nonisolated static func displayReadings(_ rows: [BloodGlucose]) -> [MiBandReading] {
        rows.filter { $0.type == nil || $0.type == GlucoseType.sgv.rawValue }
            .sorted { $0.dateString > $1.dateString }
            .prefix(2)
            .map { row in
                let value = row.unfiltered ?? Decimal(row.glucose ?? row.sgv ?? 0)
                let valid = row.noise != 4 && value >= 39 && value <= 600
                return MiBandReading(
                    date: row.dateString,
                    mgDL: valid ? NSDecimalNumber(decimal: value).intValue : 0,
                    direction: row.direction?.rawValue
                )
            }
    }
}
