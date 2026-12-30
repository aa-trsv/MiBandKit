// Xiaomi Wear V2. File framing adapted from Mert Cobanov's Freeband TapTransfer (MIT, Freeband.txt).
import Foundation
import CryptoKit
import zlib

enum BandPackage: String, Identifiable {
    case receiver = "org.trioband.live"
    case face = "167284732"
    case graphite = "167284741"
    case paper = "167284742"
    case ridge = "167284743"

    static let gallery: [BandPackage] = [.graphite, .paper, .ridge]
    static let faces = gallery + [.face]
    var id: String { rawValue }
    var isFace: Bool { self != .receiver }
    var title: String {
        switch self {
        case .receiver: return "Мини-приложение"
        case .face: return "Исходный"
        case .graphite: return "Графит"
        case .paper: return "Бумага"
        case .ridge: return "Хребет"
        }
    }
    var resource: String {
        switch self {
        case .receiver, .face: return "TrioLive"
        case .graphite: return "Graphite"
        case .paper: return "Paper"
        case .ridge: return "Ridge"
        }
    }
    var fileExtension: String { isFace ? "face" : "rpk" }
    var reading: Reading { isFace ? .faces : .quick }
    var type: UInt8 { isFace ? 16 : 64 }
    var digest: String {
        switch self {
        case .receiver: return "330954ed08c3adf9a8e70c4a463d4cea9d5af48c073f951ea26c69cd9d80f93e"
        case .face: return "7db0a5e80683534a278360a3234656d2729f83f6c252448713a314e26f9c3028"
        case .graphite: return "31d066580effc16b908e3a3d13f05b51933cc464d152adf8512920f9ed39185f"
        case .paper: return "708401f1f61783ac6bac091abe7c252077c867c1fa87a97404b3ff3445934a46"
        case .ridge: return "a83341bb6ef4c8ec7879a845026bca0e3e72e4d6e6a10744cc45d142dc5153b7"
        }
    }
    func load() -> Data? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main // isolated command-line transport tests
        #endif
        guard let url = bundle.url(forResource: resource, withExtension: fileExtension) else { return nil }
        return try? Data(contentsOf: url)
    }
}

enum FaceRequest {
    case select(BandPackage)
    case verify(BandPackage?)

    var command: Data {
        var payload = PBWriter()
        switch self {
        case .select(let package):
            payload.string(2, package.id)
            return PBWriter.wrap(4, 1, 6, payload)
        case .verify:
            payload.varint(1, Reading.faces.route.0)
            payload.varint(2, Reading.faces.route.1)
            return payload.data
        }
    }
}

extension PBWriter {
    static func wrap(_ type: UInt64, _ id: UInt64, _ field: Int, _ inner: PBWriter) -> Data {
        var result = PBWriter()
        result.varint(1,type)
        result.varint(2,id)
        result.message(field,inner)
        return result.data
    }
}

enum BandError: Error {
    case reason(String)
}

final class BandTransfer {
    enum Stage: Equatable { case preparing, negotiating, uploading, confirming, checking }
    let package: BandPackage
    private let file: Data
    private let md5: Data
    private var bytes = Data()
    private var slice = 0
    private var hint: UInt64 = 0
    private var sent = 0
    private var total = 0
    private var waiting: [(seq: UInt8, frame: Data)] = []
    private var retries = 0
    private(set) var stage = Stage.preparing
    var percent: Int { total == 0 ? 0 : (sent - waiting.count) * 100 / total }
    var status: String {
        switch stage {
        case .preparing: return "Подготовка установки"
        case .negotiating: return "Согласование размера"
        case .uploading: return "Передача \(percent) %"
        case .confirming: return "Проверка на браслете"
        case .checking: return "Обновляю список"
        }
    }

    init?(_ package: BandPackage, file: Data) {
        guard SHA256.hash(data: file).map({ String(format:"%02x",$0) }).joined() == package.digest else { return nil }
        self.package = package
        self.file = file
        md5 = Data(Insecure.MD5.hash(data: file)) // wire file identifier required by Xiaomi
    }

    func start() -> Data {
        var info = PBWriter()
        info.string(1,package.id)
        let face = package.isFace
        info.varint(face ? 2 : 3, UInt64(file.count))
        info.varint(face ? 3 : 2, face ? 3 : 4)
        var payload = PBWriter()
        payload.message(face ? 6 : 2,info)
        return face ? PBWriter.wrap(4,4,6,payload) : PBWriter.wrap(20,1,22,payload)
    }

    private func ready(_ code: UInt64?) throws {
        guard let code else { throw BandError.reason("Неизвестный ответ при подготовке") }
        guard code != 0 else { return }
        let errors: [UInt64:String] = [1:"Устройство занято",2:"Уже установлено",3:"Не хватает памяти",
            4:"Низкий заряд",5:"На браслете более новая версия",6:"Установка не поддерживается",
            7:"Достигнут лимит пакетов",8:"Ошибка сети на браслете"]
        throw BandError.reason(errors[code] ?? "Отказ при подготовке · \(code)")
    }

    func accept(_ msg: PBMessage, type: UInt64, id: UInt64) throws -> Data? {
        let face = package.isFace
        guard type == 22 || type == (face ? 4 : 20) else { return nil }
        if let code = msg.varints[100], code != 0 { throw BandError.reason("Отказ \(type)/\(id) · \(code)") }
        let mass = msg.message(24)
        if type == 22, id == 1, let control = mass?.message(3), control.blobs[3] == md5 {
            throw BandError.reason("Передача прервана браслетом · \(control.varints[1] ?? 0)")
        }
        let app = msg.message(22)
        let dial = msg.message(6)
        if stage == .preparing, type != 22, id == (face ? 4 : 1) {
            if face {
                let reply = dial?.message(9)
                if let reply {
                    guard reply.blobs[1] == Data(package.id.utf8), (reply.varints[3] ?? 0) == 0 else {
                        throw BandError.reason("Несовместимый ответ циферблата")
                    }
                    hint = reply.varints[4] ?? 0
                }
                try ready(reply?.varints[2] ?? dial?.varints[5])
            } else {
                let reply = app?.message(3)
                try ready(reply?.varints[1])
                hint = reply?.varints[2] ?? 0
            }
            var info = PBWriter()
            info.varint(1,UInt64(package.type))
            info.bytes(2,md5)
            info.varint(3,UInt64(file.count))
            var wrapper = PBWriter()
            wrapper.message(1,info)
            stage = .negotiating
            return PBWriter.wrap(22,0,24,wrapper)
        }
        if stage == .negotiating, type == 22, id == 0 {
            guard let reply = mass?.message(2) else { throw BandError.reason("Нет параметров передачи") }
            try ready(reply.varints[2])
            guard reply.blobs[1] == md5, (reply.varints[3] ?? 0) == 0, (reply.varints[4] ?? 0) == 0 else {
                throw BandError.reason("Браслет запросил другой файл, сжатие или продолжение передачи")
            }
            let size = [reply.varints[5] ?? 0,hint,4096].first { $0 != 0 }!
            guard (32...64512).contains(size) else { throw BandError.reason("Некорректный размер блока") }
            slice = Int(size)-6
            bytes = Data([0,package.type]) + md5
            withUnsafeBytes(of: UInt32(file.count).littleEndian) { bytes.append(contentsOf:$0) }
            bytes.append(file)
            let crc = bytes.withUnsafeBytes { crc32(0,$0.bindMemory(to: UInt8.self).baseAddress,uInt($0.count)) }
            withUnsafeBytes(of: UInt32(truncatingIfNeeded: crc).littleEndian) { bytes.append(contentsOf:$0) }
            total = (bytes.count + slice - 1)/slice
            stage = .uploading
            return nil
        }
        guard type != 22, id == (face ? 5 : 2), stage == .confirming || stage == .uploading else { return nil }
        if face {
            guard let result = dial?.message(7), result.blobs[1] == Data(package.id.utf8) else { return nil }
            guard let code = result.varints[2], code == 2 || code == 3 else {
                throw BandError.reason("Циферблат отклонён · \(result.varints[2] ?? 0)")
            }
        } else {
            guard let result = app?.message(4) else { return nil }
            if let name = result.blobs[2] ?? result.message(3)?.blobs[1], name != Data(package.id.utf8) { return nil }
            guard result.varints[1] == 0 else { throw BandError.reason("Мини-приложение отклонено · \(result.varints[1] ?? 255)") }
        }
        guard sent == total else { throw BandError.reason("Неполная передача") }
        stage = .checking
        waiting.removeAll()
        var list = PBWriter()
        list.varint(1,package.reading.route.0)
        list.varint(2,0)
        return list.data
    }

    func fill(sequence: inout UInt8) -> Data {
        var output = Data()
        while stage == .uploading && sent < total && waiting.count < 4 {
            let start = sent * slice
            sent += 1
            var chunk = Data([2,1])
            for n in [total,sent] {
                withUnsafeBytes(of: UInt16(n).littleEndian) { chunk.append(contentsOf:$0) }
            }
            chunk.append(bytes[start..<min(start+slice,bytes.count)])
            let packet = MiFrame.encode(kind: MiFrame.kindData,seq: sequence,payload: chunk)
            waiting.append((sequence,packet))
            output.append(packet)
            sequence &+= 1
        }
        return output
    }

    func ack(_ seq: UInt8) -> Bool {
        guard stage == .uploading, let i = waiting.firstIndex(where: { $0.seq == seq }) else { return false }
        waiting.removeFirst(i+1)
        retries = 0
        if waiting.isEmpty && sent == total { stage = .confirming }
        return true
    }

    func retry(_ seq: UInt8? = nil) throws -> Data {
        guard stage == .uploading, retries < 3, let index = waiting.firstIndex(where: { seq == nil || $0.seq == seq }) else {
            throw BandError.reason("Нет подтверждения блока. Проверь список перед повтором.")
        }
        retries += 1
        return waiting[index...].reduce(into: Data()) { $0.append($1.frame) }
    }
}

// The Vela ACK must identify this exact measurement and send attempt.
struct BandMessage {
    let token: String
    let fingerprint: Data
    let snapshot: BandSnapshot

    init?(snapshot: BandSnapshot, fingerprint: Data, now: Date = Date()) {
        guard snapshot.fresh(at: now), !fingerprint.isEmpty else { return nil }
        self.snapshot = snapshot
        self.fingerprint = fingerprint
        token = ["TB4", String(snapshot.stamp), String(snapshot.value), String(snapshot.trend),
                 snapshot.delta.map(String.init) ?? "X", snapshot.clock,
                 String(Int.random(in:100000...999999)), "END"].joined(separator:"|")
    }

    func command(_ id: UInt64) -> Data {
        var basic = PBWriter()
        basic.string(1,BandPackage.receiver.id)
        basic.bytes(2,fingerprint)
        var detail = PBWriter()
        detail.message(1,basic)
        let field: Int
        switch id {
        case 4:
            detail.string(2,"hap://app/\(BandPackage.receiver.id)/pages/index")
            field = 6
        case 7:
            detail.varint(2,1)
            field = 8
        default:
            detail.string(2,"{\"live\":\"\(token)\"}")
            field = 9
        }
        var app = PBWriter()
        app.message(field,detail)
        return PBWriter.wrap(20,id,22,app)
    }

    func matches(_ info: PBMessage?) -> Bool {
        info?.blobs[1] == Data(BandPackage.receiver.id.utf8) && info?.blobs[2] == fingerprint
    }

    func acknowledges(_ app: PBMessage) -> Bool {
        guard let content = app.message(9), matches(content.message(1)),
              let data = content.blobs[2],
              let response = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return false }
        return response["ack"] as? String == token
    }
}

/// Local one-use handoff. Only the public request and sealed response may
/// go on the pasteboard. Confirmation binds the recipient to the code in Trio.
final class BandHandoff {
    enum Failure: Error { case invalid, expired, wrongCode }
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static let context = Data("TrioBand.LocalPairing.v1".utf8)
    private var secret: Curve25519.KeyAgreement.PrivateKey?
    let expires: Date
    let request: String
    let code: String

    init(now: Date = Date()) {
        let key = Curve25519.KeyAgreement.PrivateKey()
        secret = key
        expires = now.addingTimeInterval(180)
        request = "TBQ1.\(Int(expires.timeIntervalSince1970))." + key.publicKey.rawRepresentation.base64EncodedString()
        code = Self.confirmation(request)
    }

    private static func confirmation(_ request: String) -> String {
        let prefix = SHA256.hash(data: Data(request.utf8)).prefix(4)
        let value = prefix.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format:"%08u",value % 100_000_000)
    }

    // Copy a single text payload. The short code is a visual check, never
    // a password. The sender must confirm it against the screen in Trio.
    var clipboardText: String { code + "\n" + request }

    struct Destination {
        let displayCode: String

        init(clipboardText: String, now: Date = Date()) throws {
            guard clipboardText.utf8.count < 128 else { throw Failure.invalid }
            let lines = clipboardText.split(whereSeparator: { $0.isNewline })
            guard let last = lines.last, lines.count <= 2 else { throw Failure.invalid }
            let request = String(last)
            let code = lines.count == 2 ? String(lines[0]) : BandHandoff.confirmation(request)
            try self.init(request, code: code, now: now)
        }

        fileprivate let key: Curve25519.KeyAgreement.PublicKey
        let expires: Date

        init(_ request: String, code: String, now: Date = Date()) throws {
            guard request.utf8.count < 100 else { throw Failure.invalid }
            let parts = request.split(separator:".",omittingEmptySubsequences:false)
            guard parts.count == 3, parts[0] == "TBQ1", let timestamp = Int(parts[1]),
                  let raw = Data(base64Encoded:String(parts[2])), raw.count == 32 else { throw Failure.invalid }
            expires = Date(timeIntervalSince1970:Double(timestamp))
            guard expires > now, expires.timeIntervalSince(now) <= 180 else { throw Failure.expired }
            guard code == BandHandoff.confirmation(request) else { throw Failure.wrongCode }
            displayCode = code
            key = try .init(rawRepresentation:raw)
        }

        func seal(_ data: Data, now: Date = Date()) throws -> String {
            guard now < expires else { throw Failure.expired }
            guard data.count == 16 else { throw Failure.invalid }
            var sender = try HPKE.Sender(recipientKey:key, ciphersuite:suite, info:context)
            let sealed = try sender.seal(data)
            return "TBR1." + (sender.encapsulatedKey + sealed).base64EncodedString()
        }
    }

    func receive(_ response: String, now: Date = Date()) throws -> Data {
        guard now < expires, let secret else { throw Failure.expired }
        guard response.utf8.count < 128, response.hasPrefix("TBR1."),
              let raw = Data(base64Encoded:String(response.dropFirst(5))), raw.count == 64 else {
            throw Failure.invalid
        }
        var recipient = try HPKE.Recipient(privateKey:secret, ciphersuite:Self.suite,
            info:Self.context, encapsulatedKey:Data(raw.prefix(32)))
        let result = try recipient.open(Data(raw.dropFirst(32)))
        guard result.count == 16 else { throw Failure.invalid }
        self.secret = nil
        return result
    }
}
