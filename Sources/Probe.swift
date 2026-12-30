#if os(iOS) || !SWIFT_PACKAGE
import UIKit
import CoreBluetooth
import Combine
import Foundation

// CoreBluetooth delegate callbacks and UI actions all run on the main queue.
final class Probe: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Item: Identifiable {
        let device: CBPeripheral
        let name: String
        let source: String
        var id: UUID { device.identifier }
    }
    private enum Phase { case idle, waiting, scan, choose, connecting, services, characteristics, ready, subscribe, send, receive, exchange }
    private let fe95 = CBUUID(string: "FE95")
    private let rxID = CBUUID(string: "005E")
    private let txID = CBUUID(string: "005F")
    private var manager: CBCentralManager?
    private var device: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private var timeout: DispatchWorkItem?
    private var buffer = [UInt8]()
    private var pending = Data()
    private var session: BandSession?
    private var transfer: BandTransfer?
    private var message: BandMessage?
    private var sentMessage = false
    private var scheduledMessage: DispatchWorkItem?
    private static let targetKey = "trioBand.live.peripheral"
    private var target: UUID?
    private var reconnect: DispatchWorkItem?
    private var failures = 0
    private var task = UIBackgroundTaskIdentifier.invalid
    private var latest: BandSnapshot?
    private var delivered: BandSnapshot?
    private var highWater = 0
    var refresh: (() -> Void)?
    @Published private(set) var automatic = false
    @Published private(set) var lastReceipt: Date?
    @Published private(set) var current: BandSnapshot?
    var authenticatedBand: UUID? { online && saved ? device?.identifier : nil }
    var canEnable: Bool { saved && compatible && canSend && installed(.receiver) && BandPackage.faces.contains(where: installed) }

    // The shared probe outlives Files, the settings cover and BLE reconnects.
    // Only the owner-selected URL is read. Never persist the list of candidates.
    @Published private(set) var importChoices: [BandKey] = []
    @Published private(set) var importStatus = ""
    @Published private(set) var importing = false
    private var importID: UUID?
    private var importDeadline: Date?
    private var importTimer: DispatchWorkItem?
    private var verifyingTarget: UUID?

    var canImport: Bool {
        !operating && !importing && !hasIncomingKey && handoff == nil &&
            (automatic || (!online && !busy))
    }

    func clearImport(_ status: String = "") {
        importTimer?.cancel()
        importTimer = nil
        importDeadline = nil
        verifyingTarget = nil
        importID = nil
        importChoices.removeAll()
        importing = false
        importStatus = status
    }

    func checkImport(now: Date = Date()) {
        if let expires = importDeadline, now >= expires {
            clearImport("Время выбора истекло. Открой папку ещё раз.")
        }
    }

    @MainActor func readMiFitness(_ url: URL) async {
        // A live sample can start sending while Files is open. Reading is local.
        guard handoff == nil, !hasIncomingKey, automatic || (!online && !busy) else {
            clearImport("Дождись окончания подключения и повтори выбор.")
            return
        }
        clearImport()
        let ticket = UUID()
        importID = ticket
        verifyingTarget = automatic ? target : nil
        importing = true
        importStatus = "Читаю данные Mi Fitness…"
        note("Импорт Mi Fitness · выбор получен")
        do {
            let rows = try await Task.detached(priority: .userInitiated) {
                try KeyLoader.load(from: url)
            }.value
            guard importID == ticket else { return }
            receiveMiFitness(rows)
        } catch {
            guard importID == ticket else { return }
            note("Импорт Mi Fitness · ошибка чтения")
            switch error {
            case KeyLoader.Failure.noManifest:
                clearImport("В выбранной папке нет привязки. Выбери папку Mi Fitness в разделе «На iPhone».")
            case KeyLoader.Failure.noKeys:
                clearImport("Нет доступных записей. Синхронизируй браслет в Mi Fitness и повтори выбор папки.")
            default:
                clearImport("Не удалось прочитать данные. Проверь доступ к папке Mi Fitness.")
            }
        }
    }

    private func receiveMiFitness(_ rows: [BandKey]) {
        guard !rows.isEmpty else { clearImport("Нет записей привязки."); return }
        if let id = verifyingTarget {
            guard automatic, id == target, let saved = PairingStore.read(id) else {
                clearImport("Не удалось проверить действующую привязку. Выбери папку ещё раз.")
                return
            }
            let match = rows.contains { $0.data == saved }
            clearImport(match
                ? "Привязка совпадает. Передача остаётся включённой."
                : "Совпадений нет. Ключ не изменён. Для замены выключи передачу и выполни импорт заново.")
            return
        }
        guard !automatic && !online else { clearImport(); return }
        importing = false
        importChoices = rows
        importStatus = "Выбери свой браслет. Записи доступны 3 минуты."
        importDeadline = Date().addingTimeInterval(180)
        let timer = DispatchWorkItem { [weak self] in self?.checkImport() }
        importTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 180.1, execute: timer)
        note("Импорт Mi Fitness · ожидаю выбор браслета")
    }

    func chooseMiFitness(_ index: Int) {
        checkImport()
        guard !automatic, canImport, importChoices.indices.contains(index) else { return }
        let key = importChoices[index].data
        clearImport()
        stageForLogin(key)
    }

    // A handoff belongs to the shared probe, not to a view or BLE session.
    // A radio reset, reconnect or dismissal must not discard a pending reply.
    @Published private(set) var handoff: BandHandoff?
    @Published private(set) var handoffStatus = ""
    @Published private(set) var hasIncomingKey = false
    private var incomingKey: Data?
    private var handoffDeadline: Date?
    private var handoffTimer: DispatchWorkItem?

    func beginHandoff() {
        guard !automatic, !online, !operating, !busy, !hasIncomingKey else { return }
        clearImport()
        if phase != .idle { stop() }
        let request = BandHandoff()
        handoff = request
        handoffStatus = ""
        expireHandoff(at: request.expires)
        note("Создан запрос переноса")
    }

    private func expireHandoff(at date: Date) {
        handoffTimer?.cancel()
        handoffDeadline = date
        let timer = DispatchWorkItem { [weak self] in self?.checkHandoff() }
        handoffTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow) + 0.1, execute:timer)
    }

    func checkHandoff(now: Date = Date()) {
        if let end = handoffDeadline, now >= end {
            cancelHandoff()
            handoffStatus = "Время переноса истекло. Создай новый запрос."
        }
    }

    func cancelHandoff() {
        handoffTimer?.cancel()
        handoffTimer = nil
        handoffDeadline = nil
        handoff = nil
        incomingKey = nil
        hasIncomingKey = false
        handoffStatus = ""
    }

    func receiveHandoff(_ text: String) {
        checkHandoff()
        guard !automatic, !online, let handoff else { return }
        do {
            let key = try handoff.receive(text)
            self.handoff = nil
            stageForLogin(key)
            note("Привязка принята. Жду выбора браслета")
        } catch {
            handoffStatus = "Это не ответ на текущий запрос. В Trio Band подтверди перенос и вернись сюда."
        }
    }

    func stageForLogin(_ key: Data) {
        guard !automatic, !online, key.count == 16 else { return }
        clearImport()
        cancelHandoff()
        incomingKey = key
        hasIncomingKey = true
        expireHandoff(at: Date().addingTimeInterval(180))
        if ready { read(key) }
        else if !busy { search() }
    }

    private func startRadio() {
        manager = CBCentralManager(delegate:self, queue:.main, options:[
            CBCentralManagerOptionShowPowerAlertKey: false,
            CBCentralManagerOptionRestoreIdentifierKey: "org.trioband.live.central"
        ])
    }

    func resumeLive() {
        guard let raw = UserDefaults.standard.string(forKey: Self.targetKey),
              let id = UUID(uuidString: raw), !automatic else { return }
        target = id
        clearImport()
        automatic = true
        started = true
        startRadio()
        refresh?()
    }

    func enableLive() {
        guard canEnable, let id = device?.identifier, let key = session?.ownerKey,
              PairingStore.save(key, id:id, background:true) else {
            hint = "Не удалось сохранить доступ к браслету для работы в фоне."
            return
        }
        timeout?.cancel()
        target = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.targetKey)
        clearImport()
        automatic = true
        failures = 0
        title = "Ожидаю замер"
        hint = "Включена автоматическая передача."
        note(title)
        refresh?()
    }

    func disableLive() {
        clearImport()
        automatic = false
        UserDefaults.standard.removeObject(forKey: Self.targetKey)
        reconnect?.cancel()
        if let id = target, let key = PairingStore.read(id) { _ = PairingStore.save(key,id:id) }
        target = nil
        current = nil
        latest = nil
        delivered = nil
        highWater = 0
        lastReceipt = nil
        releaseLink()
        title = "Передача выключена"
        hint = "Последний замер исчезнет с циферблата по истечении 6 минут с момента измерения."
        note(title)
    }

    func update(_ input: BandSnapshot?) {
        guard automatic else { return }
        let sample = input.flatMap { $0.stamp >= highWater && $0.fresh() ? $0 : nil }
        if let sample { highWater = sample.stamp }
        current = sample
        let previousClear = latest.flatMap { $0.value == 0 && $0.fresh() ? $0 : nil }
        let next = sample ?? previousClear ?? .clear(at: Date())
        if latest != next { failures = 0 }
        latest = next
        if !online && (failures == 0 || device == nil && reconnect == nil) { connectSaved() }
        flush()
    }

    private func connectSaved() {
        guard automatic, let target, let manager, manager.state == .poweredOn,
              phase == .idle, device == nil else { return }
        reconnect?.cancel()
        guard let p = manager.retrievePeripherals(withIdentifiers:[target]).first else {
            title = "Нужен повторный поиск"
            hint = "Выключи передачу и выбери браслет заново."
            return
        }
        phase = .connecting
        device = p
        p.delegate = self
        title = "Жду браслет"
        hint = "Восстановлю соединение, когда браслет будет рядом."
        note(title)
        // Keep the pending connect alive when out of range. iOS can wake us on connection.
        if p.state == .connected { centralManager(manager, didConnect:p) }
        else { manager.connect(p) }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String:Any]) {
        for p in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
            if p.identifier != target { central.cancelPeripheralConnection(p) }
        }
    }

    private func backgroundTime() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName:"Mi Band") { [weak self] in
            self?.finishBackground()
        }
    }

    private func finishBackground() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    private func flush() {
        guard automatic, canEnable, let latest, latest != delivered, latest.fresh() else { return }
        send(latest)
    }

    @Published var online = false
    @Published var progress: Int?
    @Published var sending = false
    @Published private(set) var faceRequest: FaceRequest?
    @Published private(set) var faceNotice = ""
    var managingFaces: Bool { faceRequest != nil || transfer?.package.isFace == true }
    var operating: Bool { progress != nil || sending || faceRequest != nil }
    var compatible: Bool { session?.compatible == true }
    var canSend: Bool { online && !operating && session?.fingerprint != nil }
    func installed(_ package: BandPackage) -> Bool {
        guard case let .apps(rows) = readings[package.reading] else { return false }
        return rows.contains { $0.code == package.id }
    }
    func canInstall(_ package: BandPackage) -> Bool {
        guard (!automatic || package.isFace), online, compatible, !operating, !installed(package),
              case .apps = readings[package.reading] else { return false }
        return true
    }
    func isActive(_ face: BandPackage) -> Bool {
        guard online, face.isFace, case .apps(let rows) = readings[.faces] else { return false }
        return rows.filter(\.isCurrent).map(\.code) == [face.id]
    }

    func canSelect(_ face: BandPackage) -> Bool {
        face.isFace && online && compatible && !operating && installed(face) && !isActive(face)
    }

    func selectFace(_ face: BandPackage) {
        guard canSelect(face) else { return }
        requestFace(.select(face))
    }

    func refreshFaces() {
        guard online && compatible && !operating else { return }
        requestFace(.verify(nil))
    }

    private func requestFace(_ request: FaceRequest) {
        guard let p = device else { return }
        if automatic { backgroundTime() }
        faceRequest = request
        issue = false
        switch request {
        case .select(let face): title = "Включаю «\(face.title)»"
        case .verify: title = "Проверяю циферблаты"
        }
        faceNotice = title
        hint = title
        note(title)
        enqueue(request.command)
        deadline(8) { probe in
            if case .select(let face) = probe.faceRequest {
                // Some firmware revisions may omit the selection reply. Only read back.
                probe.requestFace(.verify(face))
            } else {
                probe.finishFace("Нет ответа. Обнови список циферблатов.", failed: true)
            }
        }
        pumpWrites(p)
    }

    private func finishFace(_ text: String, failed: Bool = false) {
        faceNotice = text
        completeAction(failed ? "Проверь циферблат" : "Циферблаты", text, failed: failed)
    }

    private func handleFace(_ request: FaceRequest, _ msg: PBMessage, id: UInt64) {
        switch request {
        case .select(let face):
            guard id == 1 else { return }
            if (msg.varints[100] ?? 0) != 0 || msg.message(6)?.varints[4] == 0 {
                finishFace("Браслет отклонил выбор «\(face.title)». Обнови список.", failed: true)
                return
            }
            requestFace(.verify(face))
        case .verify(let face):
            guard id == 0 else { return }
            // Preserve the last good inventory on read failure so live delivery can resume.
            guard case .apps(let rows) = Reading.faces.parse(msg) else {
                finishFace("Не удалось проверить список. Обнови его ещё раз.", failed: true)
                return
            }
            readings[.faces] = .apps(rows)
            if let face {
                if isActive(face) { finishFace("Активен «\(face.title)»") }
                else { finishFace("Выбор «\(face.title)» не подтверждён. Проверь браслет.", failed: true) }
            } else { finishFace("Список обновлён") }
        }
    }

    private var previousSequence: UInt8?
    @Published var saved = false
    @Published var auth = "—"
    @Published var readings = [Reading: Reading.Value]()
    @Published private var phase = Phase.idle
    @Published var radio = "—"
    @Published var link = "—"
    @Published var service = "—"
    @Published var channel = "—"
    @Published var reply = "—"
    @Published var title = "Готов к поиску"
    @Published var hint = "Положи браслет рядом и начни поиск. Если iPhone спросит о доступе к Bluetooth, разреши его."
    @Published var issue = false
    @Published var started = false
    @Published var denied = false
    @Published var items = [Item]()
    @Published var log = [String]()
    var busy: Bool { ![.idle, .choose, .ready].contains(phase) }
    var ready: Bool { phase == .ready }
    var selecting: Bool { phase == .scan || phase == .choose }

    private func note(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        log.append("\(time)  \(text)")
        if log.count > 60 { log.removeFirst() }
    }

    private func deadline(_ seconds: Double, _ action: @escaping (Probe) -> Void) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if let self { action(self) }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func search() {
        guard !automatic else { return }
        releaseLink()
        items.removeAll()
        issue = false
        readings.removeAll()
        auth = "—"
        saved = false
        started = true
        link = "—"
        service = "—"
        channel = "—"
        reply = "—"
        phase = .waiting
        title = "Проверяю Bluetooth"
        hint = "Дождись разрешения iOS."
        note("Начало поиска")
        if let manager { centralManagerDidUpdateState(manager) }
        else { startRadio() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        denied = central.state == .unauthorized
        switch central.state {
        case .poweredOn:
            radio = "Включён"
            if automatic { connectSaved(); return }
            guard phase == .waiting else { return }
            phase = .scan
            title = "Ищу браслет"
            hint = "Поиск займёт до 15 секунд. Если браслет уже подключён к iOS, он тоже появится в списке."
            for p in central.retrieveConnectedPeripherals(withServices: [fe95]) {
                add(p, p.name, "Подключён к iPhone · FE95")
            }
            central.scanForPeripherals(withServices: nil)
            deadline(15) { probe in
                probe.manager?.stopScan()
                if probe.items.isEmpty {
                    probe.fail("Браслет не найден", "Разбуди экран браслета и проверь связь в Mi Fitness. Затем вернись сюда и повтори поиск. Отвязывать устройство не нужно.")
                } else {
                    probe.phase = .choose
                    probe.note("Поиск завершён")
                }
            }
        case .unknown, .resetting:
            radio = "Запуск"
            if phase != .waiting { fail("Bluetooth перезапущен", "Повтори поиск.") }
        case .unauthorized:
            radio = "Нет доступа"
            fail("Доступ запрещён", "Разреши Bluetooth для приложения в настройках iPhone и повтори поиск.")
        case .poweredOff:
            radio = "Выключен"
            fail("Bluetooth выключен", "Включи Bluetooth в настройках iPhone и повтори поиск.")
        default:
            radio = "Недоступен"
            fail("Нет Bluetooth LE", "Проверь поддержку Bluetooth LE на устройстве.")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData ad: [String: Any], rssi RSSI: NSNumber) {
        guard phase == .scan else { return }
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let services = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let data = ad[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        let normalized = (name ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        guard normalized.contains("band10") || normalized.contains("手环10") ||
              services.contains(fe95) || data?[fe95] != nil else { return }
        add(peripheral, name, RSSI.intValue == 127 ? "Рядом" : "Сигнал \(RSSI) дБм")
    }

    private func add(_ p: CBPeripheral, _ name: String?, _ source: String) {
        guard !items.contains(where: { $0.id == p.identifier }) else { return }
        items.append(Item(device: p, name: name ?? "Устройство Xiaomi", source: source))
        title = "Найдено: \(items.count)"
        hint = "Выбери свой Smart Band 10. Сервис FE95 встречается и у других устройств Xiaomi."
        note("Найдено устройств: \(items.count)")
    }

    func select(_ item: Item) {
        guard selecting, let manager, manager.state == .poweredOn else { return }
        manager.stopScan()
        phase = .connecting
        title = "Подключаюсь"
        hint = "Проверяю сервис и характеристики Xiaomi."
        device = item.device
        item.device.delegate = self
        note("Подключение к выбранному устройству")
        manager.connect(item.device)
        deadline(15) { $0.fail("Время ожидания истекло", "Поднеси браслет ближе. Если Mi Fitness синхронизируется, дождись завершения и повтори поиск.") }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === device, phase == .connecting else { return }
        if automatic {
            backgroundTime()
            deadline(12) { $0.fail("Браслет не готов", "Повторю подключение.") }
        }
        phase = .services
        link = "Установлена"
        note("Соединение BLE установлено")
        p.discoverServices([fe95])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p === device else { return }
        link = "Ошибка"
        fail("Нет подключения", "Проверь доступность браслета и повтори поиск.", error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === device else { return }
        link = "Прервана"
        fail("Связь прервана", "Разбуди экран браслета и повтори поиск.", error)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === device, phase == .services else { return }
        guard error == nil, let s = p.services?.first(where: { $0.uuid == fe95 }) else {
            service = "Не найден"
            return fail("Нет FE95", "Проверь, что выбрал именно Smart Band 10.", error)
        }
        service = "FE95"
        note("Найден FE95")
        phase = .characteristics
        p.discoverCharacteristics([rxID, txID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === device, phase == .characteristics, s.uuid == fe95 else { return }
        rx = s.characteristics?.first { $0.uuid == rxID }
        tx = s.characteristics?.first { $0.uuid == txID }
        guard error == nil, let rx, let tx else {
            channel = [rx?.uuid.uuidString, tx?.uuid.uuidString].compactMap { $0 }.joined(separator: " ")
            if channel.isEmpty { channel = "Не найден" }
            return fail("Неполный канал", "Для проверки нужны обе характеристики 005E и 005F.", error)
        }
        note("005E: \(rx.properties.rawValue), 005F: \(tx.properties.rawValue)")
        guard rx.properties.contains(.notify) || rx.properties.contains(.indicate),
              tx.properties.contains(.writeWithoutResponse) else {
            channel = "Несовместим"
            return fail("Другой режим BLE", "Браслет не поддерживает ожидаемый способ обмена. Запрос не отправлен.")
        }
        channel = "005E / 005F"
        saved = PairingStore.read(p.identifier) != nil
        phase = .ready
        title = "Канал V2 найден"
        hint = "Для чтения данных нужен ключ привязки. Дождись окончания синхронизации Mi Fitness, чтобы не прервать её."
        if automatic {
            guard saved else {
                fail("Ключ недоступен", "Разблокируй iPhone и проверь ключ.")
                return
            }
            readSaved()
            return
        }
        checkHandoff()
        if let incomingKey {
            note("Проверяю выбранную привязку")
            read(incomingKey)
            return
        }
        deadline(300) { $0.stop() }
    }

    func forget() {
        clearImport()
        cancelHandoff()
        if PairingStore.clear() {
            saved = false
            note("Привязки Mi Band удалены")
        } else {
            note("Не удалось удалить ключ")
        }
    }

    func readSaved() {
        guard let device, let key = PairingStore.read(device.identifier) else {
            saved = false
            hint = "Не удалось прочитать ключ. Выполни импорт ещё раз."
            return
        }
        read(key)
    }

    func read(_ key: Data) {
        guard ready else { return }
        if !automatic { clearImport() }
        do {
            session = try BandSession(key: key)
            auth = "Ожидание"
            ping()
        } catch {
            fail("Сеанс не создан", "Ключ должен содержать 16 байт. Повтори импорт.")
        }
    }

    func ping() {
        guard ready, let p = device, let rx else { return }
        phase = .subscribe
        title = "Проверяю ответ"
        hint = "Держи браслет рядом и оставь приложение открытым."
        reply = "Ожидание"
        note("Подписка на 005E")
        deadline(10) { probe in
            probe.reply = "Нет ответа"
            probe.fail("Нет ответа V2", "Канал найден, но ответ не пришёл. Дождись завершения синхронизации Mi Fitness и попробуй ещё раз.")
        }
        p.setNotifyValue(true, for: rx)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === device, c === rx, phase == .subscribe else { return }
        guard error == nil, c.isNotifying else {
            return fail("Нет подписки", "Не удалось включить приём на 005E.", error)
        }
        pending = MiFrame.encode(kind: MiFrame.kindSessionConfig, seq: 0, payload: MiFrame.startSessionPayload)
        phase = .send
        pumpWrites(p)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { pumpWrites(peripheral) }

    private func pumpWrites(_ p: CBPeripheral) {
        guard p === device, [.send, .exchange].contains(phase), let tx else { return }
        let maxSize = p.maximumWriteValueLength(for: .withoutResponse)
        guard maxSize > 0 else { return fail("Нет канала записи", "iOS не разрешила отправку запроса.") }
        while !pending.isEmpty && p.canSendWriteWithoutResponse {
            let part = Data(pending.prefix(maxSize))
            pending.removeFirst(part.count)
            p.writeValue(part, for: tx, type: .withoutResponse)
        }
        if pending.isEmpty && phase == .send {
            phase = .receive
            note("Запрос L1 Start передан в CoreBluetooth")
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === device, c === rx, phase == .receive || phase == .exchange else { return }
        guard error == nil, let value = c.value else {
            return fail("Ошибка приёма", "Не удалось прочитать ответ 005E.", error)
        }
        buffer.append(contentsOf: value)
        for packet in MiFrame.drain(&buffer) {
            if phase == .receive, packet.isStartResponse {
                reply = "Получен"
                note("Получен L1 Start Response")
                guard session != nil else {
                    title = "Браслет ответил"
                    hint = "Связь по BLE V2 подтверждена. Для авторизации начни новый поиск."
                    releaseLink()
                    return
                }
                phase = .exchange
                auth = "Проверка"
                let request = session?.start()
                advance(request, on: p)
                continue
            }
            guard phase == .exchange else { continue }
            if online && (packet.kind == MiFrame.kindAck || packet.kind == MiFrame.kindNack),
               let transfer, transfer.stage == .uploading {
                if packet.kind == MiFrame.kindNack { retryTransfer(from: packet.seq) }
                else if transfer.ack(packet.seq) { serviceTransfer(p) }
                continue
            }
            if packet.kind == MiFrame.kindNack || packet.kind == MiFrame.kindSessionConfig {
                fail("Сеанс прерван", "Браслет запросил повтор или новый сеанс. Закрой Mi Fitness и повтори поиск.")
                return
            }
            guard packet.kind == MiFrame.kindData else { continue }
            pending.append(MiFrame.encode(kind: MiFrame.kindAck, seq: packet.seq, payload: Data()))
            if previousSequence == packet.seq { pumpWrites(p); continue }
            previousSequence = packet.seq
            if online {
                if let msg = session?.unpack(packet.payload) { handleOperation(msg, p) }
                pumpWrites(p)
                continue
            }
            do {
                let prior = session?.state
                let request = try session?.receive(packet.payload)
                if prior == .confirm, session?.state == .read(.battery), let key = session?.ownerKey {
                    if hasIncomingKey || handoff != nil { cancelHandoff() }
                    auth = "Успешно"
                    saved = automatic || PairingStore.save(key, id: p.identifier)
                    note(saved ? "Вход подтверждён, ключ сохранён на iPhone" : "Вход подтверждён, ключ не сохранён")
                }
                if prior != session?.state { advance(request, on: p) }
                else { pumpWrites(p) }
            } catch BandSession.Failure.credential {
                if hasIncomingKey { cancelHandoff() }
                pumpWrites(p)
                fail("Ключ не подошёл", "Выбери ключ именно этого браслета. После новой привязки нужен повторный импорт.")
                return
            } catch {
                pumpWrites(p)
                fail("Вход не подтверждён", "Проверь привязку браслета в Mi Fitness, закрой Mi Fitness и повтори попытку.")
                return
            }
        }
    }

    private func advance(_ frame: Data?, on p: CBPeripheral) {
        guard let session else { return }
        if let frame { pending.append(frame) }
        for (kind, result) in session.results where readings[kind] == nil {
            note(kind.label + " · " + result.summary)
        }
        readings = session.results
        switch session.state {
        case .verify: title = "Проверяю браслет"
        case .confirm: title = "Подтверждаю вход"
        case .read(let kind): title = kind.label
        case .complete:
            online = true
            title = "Сеанс открыт"
            hint = compatible ? "Выбери действие. Не сворачивай приложение до завершения передачи." : "Для установки нужна модель Band 10 Global с прошивкой 3.2.7. Проверь ответ в строке модели."
            note(title)
            pumpWrites(p)
            if automatic {
                guard canEnable else {
                    fail("Проверь Trio Live", "Нужны мини-приложение Trio Live, один из его циферблатов и совместимая прошивка.")
                    return
                }
                timeout?.cancel()
                issue = false
                hint = "Подключено. Жду свежий замер."
                finishBackground()
                refresh?()
            } else { deadline(180) { $0.stop() } }
            return
        }
        note(title)
        deadline(8) { probe in
            if case .read = probe.session?.state, let device = probe.device {
                let next = probe.session?.finishReading(.failed("Нет ответа"))
                probe.advance(next, on: device)
            } else {
                probe.fail("Нет ответа при входе", "Закрой Mi Fitness и повтори проверку. Отвязывать браслет не нужно.")
            }
        }
        pumpWrites(p)
    }

    func install(_ package: BandPackage) {
        guard canInstall(package), let p = device else { return }
        guard let data = package.load(), let task = BandTransfer(package,file:data) else {
            return fail("Пакет недоступен", "Не удалось проверить встроенный файл.")
        }
        if automatic { backgroundTime() }
        if package.isFace { faceNotice = "Загружаю «\(package.title)»" }
        transfer = task
        issue = false
        hint = "Держи устройства рядом и оставь приложение открытым."
        note(package.title + " · " + String(data.count) + " байт")
        enqueue(task.start())
        serviceTransfer(p)
    }

    private func enqueue(_ command: Data) {
        if let frame = session?.control(command) { pending.append(frame) }
    }

    private func serviceTransfer(_ p: CBPeripheral) {
        guard let transfer else { return }
        if let frames = session?.fill(transfer) { pending.append(frames) }
        progress = transfer.percent
        title = transfer.status
        if transfer.stage != .uploading { note(title) }
        deadline(transfer.stage == .uploading ? 7 : 25) { probe in
            if probe.transfer?.stage == .uploading && probe.pending.isEmpty {
                probe.retryTransfer(from:nil)
            } else {
                probe.fail("Нет подтверждения", "Повтори чтение списка, чтобы проверить результат. Автоматического повтора установки нет.")
            }
        }
        pumpWrites(p)
    }

    private func retryTransfer(from seq: UInt8?) {
        guard let transfer, let p = device else { return }
        do {
            pending.append(try transfer.retry(seq))
            note("Повтор блока")
            serviceTransfer(p)
        } catch {
            fail("Блок не подтверждён", "Проверь список после повторного подключения.")
        }
    }

    private func handleOperation(_ msg: PBMessage, _ p: CBPeripheral) {
        guard let type = msg.varints[1], let id = msg.varints[2] else { return }
        if let faceRequest {
            if type == 4 { handleFace(faceRequest, msg, id: id) }
            return
        }
        if let transfer {
            let kind = transfer.package.reading
            if transfer.stage == .checking, (type,id) == kind.route {
                readings[kind] = session?.record(kind,msg)
                guard installed(transfer.package) else {
                    fail("Пакет не найден", "Получен ответ об установке, но в списке пакета пока нет. Подключись ещё раз.")
                    return
                }
                if transfer.package.isFace {
                    let face = transfer.package
                    if isActive(face) { finishFace("Активен «\(face.title)»") }
                    else {
                        self.transfer = nil
                        progress = nil
                        requestFace(.select(face))
                    }
                    return
                }
                completeAction(transfer.package.title + " · установлено",
                               "Trio Live найден в списке браслета. Можно перейти к следующему шагу.")
                return
            }
            do {
                let old = transfer.stage
                if let command = try transfer.accept(msg,type:type,id:id) { enqueue(command) }
                if old != transfer.stage { serviceTransfer(p) }
            } catch BandError.reason(let reason) {
                fail(reason, "Установка не подтверждена. Проверь список при следующем подключении.")
            } catch { fail("Ошибка передачи", "Проверь журнал.") }
            return
        }
        guard let message, type == 20 else { return }
        if [4,7,8].contains(id), let code = msg.varints[100], code != 0 {
            fail("Отказ 20/\(id) · \(code)", "Проверь запуск Trio Live на браслете.")
            return
        }
        guard let app = msg.message(22) else { return }
        if id == 6 && message.matches(app.message(5)) {
            enqueue(message.command(7))
            note("Получатель запрашивает статус телефона")
            if !sentMessage { scheduleMessage(delay:0.45) }
        } else if (id == 9 || id == 8) && sentMessage && message.acknowledges(app) {
            delivered = message.snapshot
            lastReceipt = Date()
            failures = 0
            completeAction("Запись подтверждена", message.snapshot.value == 0 ?
                           "Нет свежих данных сенсора. Число скрыто." : "Trio Live сохранил замер. Проверь циферблат.")
        }
    }

    private func send(_ sample: BandSnapshot) {
        guard canEnable, let p = device, let sign = session?.fingerprint,
              let message = BandMessage(snapshot:sample,fingerprint:sign) else { return }
        backgroundTime()
        self.message = message
        sending = true
        sentMessage = false
        issue = false
        title = "Запускаю Trio Live"
        note(title)
        hint = "Оставь браслет рядом. Ожидаю подтверждение записи."
        enqueue(message.command(4))
        pumpWrites(p)
        scheduleMessage(delay:2)
        deadline(16) { probe in
            probe.fail("Нет подтверждения", "Запись не подтверждена. Проверю соединение заново.")
        }
    }

    private func scheduleMessage(delay: TimeInterval) {
        scheduledMessage?.cancel()
        let job = DispatchWorkItem { [weak self] in
            guard let self, let message = self.message, let p = self.device, !self.sentMessage else { return }
            guard message.snapshot == self.latest, message.snapshot.fresh() else {
                self.completeAction("Замер заменён", "Проверяю свежие данные.")
                return
            }
            self.sentMessage = true
            self.enqueue(message.command(7))
            self.enqueue(message.command(8))
            self.title = "Ожидаю ответ"
            self.note("Отправлен пакет · 20/8")
            self.pumpWrites(p)
        }
        scheduledMessage = job
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:job)
    }

    private func completeAction(_ result: String, _ detail: String, failed: Bool = false) {
        transfer = nil
        faceRequest = nil
        progress = nil
        scheduledMessage?.cancel()
        scheduledMessage = nil
        sending = false
        message = nil
        title = result
        hint = detail
        issue = failed
        note(result)
        if automatic {
            timeout?.cancel()
            finishBackground()
            flush()
        } else { deadline(180) { $0.stop() } }
    }

    func stop() {
        guard !automatic else { return }
        note("Проверка остановлена")
        releaseLink()
        title = "Сеанс закрыт"
        hint = "Можно начать новый поиск."
    }

    private func fail(_ reason: String, _ detail: String, _ error: Error? = nil) {
        issue = true
        title = reason
        hint = detail
        let code = error.map { " (\(($0 as NSError).domain) \(($0 as NSError).code))" } ?? ""
        note(reason + code)
        if reply == "Ожидание" { reply = "Ошибка" }
        let lost = device?.state == .disconnected && online
        releaseLink()
        guard automatic, manager?.state == .poweredOn else { return }
        if lost { connectSaved(); return }
        failures = min(6, failures + 1)
        let job = DispatchWorkItem { [weak self] in self?.connectSaved() }
        reconnect?.cancel()
        reconnect = job
        DispatchQueue.main.asyncAfter(deadline:.now() + Double(1 << failures),execute:job)
    }

    private func releaseLink() {
        finishBackground()
        timeout?.cancel()
        timeout = nil
        faceNotice = ""
        if session != nil && auth != "Успешно" { auth = issue ? "Не выполнено" : "Отменено" }
        scheduledMessage?.cancel()
        scheduledMessage = nil
        message = nil
        sentMessage = false
        transfer = nil
        faceRequest = nil
        progress = nil
        sending = false
        online = false
        session = nil
        previousSequence = nil
        if manager?.state == .poweredOn {
            if manager?.isScanning == true { manager?.stopScan() }
            if let device { manager?.cancelPeripheralConnection(device) }
        }
        device?.delegate = nil
        device = nil
        items.removeAll()
        rx = nil
        tx = nil
        pending.removeAll()
        buffer.removeAll()
        if link == "Установлена" { link = "Проверена" }
        if reply == "Ожидание" { reply = "—" }
        phase = .idle
    }
}
#endif
