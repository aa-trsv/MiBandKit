import Foundation
import Security

struct BandApp: Equatable {
    let code: String
    let name: String
    let detail: String
    var isCurrent = false
}

enum Reading: CaseIterable {
    case battery, menu, quick, faces, identity
    var route: (UInt64, UInt64) {
        switch self {
        case .battery: return (2, 1)
        case .menu: return (2, 29)
        case .quick: return (20, 0)
        case .faces: return (4, 0)
        case .identity: return (2, 2)
        }
    }
    var label: String {
        switch self {
        case .battery: return "Батарея"
        case .menu: return "Меню браслета"
        case .quick: return "Мини-приложения"
        case .faces: return "Циферблаты"
        case .identity: return "Модель"
        }
    }

    func parse(_ message: PBMessage) -> Value? {
        if let error = message.varints[100], error != 0 {
            return .failed(error == 1 ? "Не поддерживается" : "Ошибка \(error)")
        }
        if self == .battery {
            guard let level = MiAuth.batteryLevel(message) else { return nil }
            return .power(Int(level), MiAuth.batteryCharging(message) == true)
        }
        if self == .identity {
            guard let info = message.message(4)?.message(3) else { return nil }
            func text(_ i: Int) -> String { String(decoding: info.blobs[i] ?? Data(), as: UTF8.self) }
            return .device(text(4), text(5), text(2))
        }
        let list = self == .menu ? message.message(4)?.message(10) : message.message(self == .faces ? 6 : 22)?.message(1)
        guard let list else { return nil }
        var rows: [BandApp] = []
        for record in list.records {
            guard let item = PBMessage(record), let id = item.blobs[1],
                  let code = String(data: id, encoding: .utf8), !code.isEmpty else { return nil }
            let name = item.blobs[self == .quick ? 5 : 2].flatMap { String(data: $0, encoding: .utf8) } ?? ""
            var detail = ""
            if self == .menu {
                if item.varints[3] == 1 { detail = "Скрыто" }
                else if item.varints[6] == 1 { detail = "Ещё" }
            } else if self == .faces {
                if item.varints[3] == 1 { detail = "Активен" }
            } else if let version = item.varints[3] { detail = "Версия \(version)" }
            rows.append(BandApp(code: code, name: name.isEmpty ? code : name, detail: detail,
                                isCurrent: self == .faces && item.varints[3] == 1))
        }
        return .apps(rows)
    }

    enum Value: Equatable {
        case device(String,String,String)
        case power(Int, Bool)
        case apps([BandApp])
        case failed(String)

        var summary: String {
            switch self {
            case let .device(model, product, fw): return (model.isEmpty ? product : model) + " · " + fw
            case let .power(level, charging): return "\(level) %" + (charging ? " · зарядка" : "")
            case .apps(let items): return items.isEmpty ? "Нет" : "\(items.count)"
            case .failed(let text): return text
            }
        }
    }
}

// One V2 session, one owner-selected credential and initial read-only checks.
struct BandSession {
    enum State: Equatable {
        case verify, confirm, read(Reading), complete
    }
    enum Failure: Error {
        case credential, invalid, rejected, random
    }
    let ownerKey: Data
    private let nonce: Data
    private var keys: MiAuth.SessionKeys?
    private(set) var state: State = .verify
    private(set) var results: [Reading: Reading.Value] = [:]
    private var sequence: UInt8 = 0
    private(set) var fingerprint: Data?
    var compatible: Bool {
        guard case let .device(model, product, version) = results[.identity] else { return false }
        let ids = [model, product].map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        return ids.contains { ["m2459b1","o66glt","o66gl","miwear.watch.o66glt","miwear.watch.o66gl","xiaomi smart band 10 ceramic edition"].contains($0) }
            && version == "3.2.7"
    }

    mutating func control(_ data: Data) -> Data {
        guard state == .complete, let keys else { return Data() }
        return frame(data, encryptUsing: keys)
    }

    mutating func fill(_ upload: BandTransfer) -> Data {
        guard state == .complete else { return Data() }
        return upload.fill(sequence: &sequence)
    }

    func unpack(_ payload: Data) -> PBMessage? {
        guard state == .complete, payload.count > 2, payload[0] & 15 == 1,
              payload[1] == 2, let keys else { return nil }
        return PBMessage(MiCrypto.ctr(key: keys.decryptionKey, Data(payload.dropFirst(2))))
    }

    mutating func record(_ kind: Reading, _ msg: PBMessage) -> Reading.Value {
        let value = kind.parse(msg) ?? .failed("Неизвестный формат")
        if kind == .quick {
            fingerprint = nil
            for data in msg.message(22)?.message(1)?.records ?? [] {
                if let entry = PBMessage(data), entry.blobs[1] == Data(BandPackage.receiver.id.utf8),
                   let sign = entry.blobs[2], !sign.isEmpty, sign.count <= 128 {
                    fingerprint = sign
                }
            }
        }
        results[kind] = value
        return value
    }


    init(key: Data) throws {
        guard key.count == 16 else { throw Failure.credential }
        ownerKey = key
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw Failure.random }
        nonce = Data(bytes)
    }

    private mutating func frame(_ command: Data, encryptUsing session: MiAuth.SessionKeys? = nil) -> Data {
        let payload: Data
        if let session {
            payload = Data([1, 2]) + MiCrypto.ctr(key: session.encryptionKey, command)
        } else {
            payload = Data([1, 1]) + command
        }
        defer { sequence &+= 1 }
        return MiFrame.encode(kind: MiFrame.kindData, seq: sequence, payload: payload)
    }

    mutating func start() -> Data { frame(MiAuth.nonceCommand(phoneNonce: nonce)) }

    private mutating func request(_ reading: Reading, using session: MiAuth.SessionKeys) -> Data {
        state = .read(reading)
        var cmd = PBWriter()
        cmd.varint(1, reading.route.0)
        cmd.varint(2, reading.route.1)
        return frame(cmd.data, encryptUsing: session)
    }

    mutating func finishReading(_ value: Reading.Value) -> Data? {
        guard case let .read(kind) = state, let keys else { return nil }
        results[kind] = value
        switch kind {
        case .battery: return request(.menu, using: keys)
        case .menu: return request(.quick, using: keys)
        case .quick: return request(.faces, using: keys)
        case .faces: return request(.identity, using: keys)
        case .identity: state = .complete; return nil
        }
    }

    mutating func receive(_ payload: Data) throws -> Data? {
        guard payload.count > 2, payload[0] & 15 == 1 else { return nil }
        let encoded = Data(payload.dropFirst(2))
        let command: Data
        switch payload[1] {
        case 1: command = encoded
        case 2:
            guard let keys else { return nil }
            command = MiCrypto.ctr(key: keys.decryptionKey, encoded)
        default: return nil
        }
        guard let msg = PBMessage(command), let type = msg.varints[1], let id = msg.varints[2] else { return nil }
        if case let .read(kind) = state {
            guard (type,id) == kind.route else { return nil }
            guard payload[1] == 2 else { return finishReading(.failed("Нет шифрования")) }
            let value = record(kind,msg)
            return finishReading(value)
        }
        guard type == 1, (state == .verify && id == 26) || (state == .confirm && id == 27) else { return nil }
        guard let account = msg.message(3), (msg.varints[100] ?? 0) == 0,
              (account.varints[3] ?? 0) == 0 else { throw Failure.rejected }
        if state == .verify {
            guard let challenge = account.message(31), let random = challenge.blobs[1], random.count == 16,
                  let signature = challenge.blobs[2], signature.count == 32 else { throw Failure.invalid }
            guard let result = MiAuth.confirmCommand(authKey: ownerKey, phoneNonce: nonce,
                watchNonce: random, watchHmac: signature, deviceName: "Trio Band") else { throw Failure.credential }
            keys = result.keys
            state = .confirm
            return frame(result.command)
        }
        guard let keys, account.message(33)?.varints[1] == 1 else { throw Failure.rejected }
        return request(.battery, using: keys)
    }
}
