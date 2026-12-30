import Combine
import CoreData
import UIKit
import MiBandKit

/// Lives in the Trio target only. No writes to the medical store or pump APIs.
@MainActor final class TrioBandBridge {
    static let shared = TrioBandBridge()
    let client = MiBandClient(hostName: "Trio")
    private var observers = Set<AnyCancellable>()
    private var generation = 0
    private var source: FetchGlucoseManager?

    func start(storage: GlucoseStorage, source: FetchGlucoseManager) {
        guard observers.isEmpty else { return }
        self.source = source
        let changes = CoreDataStack.shared.entityChangePublisher.filteredByEntityName("GlucoseStored").map { _ in () }
        let active = Foundation.NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in () }
        Publishers.Merge3(storage.updatePublisher, changes, active)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.reload() }
            .store(in: &observers)
        client.start { [weak self] in self?.reload() }
    }

    private func reload() {
        guard client.isEnabled else { return }
        generation &+= 1
        let ticket = generation
        guard let source, source.cgmGlucoseSourceType != .none, source.cgmGlucoseSourceType != .simulator else {
            client.update([])
            return
        }
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "TrioBand.readOnly"
        context.perform { [weak self] in
            let request = NSFetchRequest<GlucoseStored>(entityName:"GlucoseStored")
            request.sortDescriptors = [NSSortDescriptor(key:"date",ascending:false)]
            request.predicate = NSPredicate(format:"isManual == NO AND date != nil")
            request.fetchLimit = 2
            let rows = (try? context.fetch(request))?.compactMap { row -> MiBandReading? in
                guard let date = row.date else { return nil }
                return .init(date:date,mgDL:Int(row.glucose),direction:row.direction)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.client.update(rows ?? [])
            }
        }
    }
}
