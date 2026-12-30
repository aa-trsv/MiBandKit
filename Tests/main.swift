import Foundation

let request = MiFrame.encode(kind: 2, seq: 0, payload: MiFrame.startSessionPayload)
let response = MiFrame.encode(kind: 2, seq: 0, payload: Data([2,1,3,0,1,0,0]))
precondition(MiFrame.crc16arc(Data("123456789".utf8)) == 0xbb3d)
for i in 0..<response.count {
    var buf = Array(response.prefix(i))
    precondition(MiFrame.drain(&buf).isEmpty)
    buf += response.dropFirst(i)
    let packets = MiFrame.drain(&buf)
    precondition(packets.count == 1 && packets[0].isStartResponse && buf.isEmpty)
}
var bad = response
bad[8] ^= 1
var mixed: [UInt8] = [0, 255] + Array(bad) + Array(request)
mixed += MiFrame.encode(kind: 1, seq: 0, payload: Data([2]))
mixed += MiFrame.encode(kind: 2, seq: 0, payload: Data([4]))
mixed += response
let results = MiFrame.drain(&mixed).map(\.isStartResponse)
precondition(results == [false, false, false, true] && mixed.isEmpty)
print("Frame checks passed, including all split points, invalid CRC, echo, ACK and STOP")

// Mock responses serialized independently with the AstroBox protocol.bin descriptor.
func bytes(_ hex: String) -> Data {
    var input = hex[...]
    var data = Data()
    while !input.isEmpty {
        data.append(UInt8(input.prefix(2), radix: 16)!)
        input = input.dropFirst(2)
    }
    return data
}

func outbound(_ data: Data, _ seq: UInt8, _ key: Data? = nil) -> PBMessage {
    var b = Array(data)
    let packets = MiFrame.drain(&b)
    precondition(b.isEmpty && packets.count == 1 && packets.first?.seq == seq)
    let frame = packets[0]
    precondition(frame.kind == 3 && frame.payload[0] == 1 && frame.payload[1] == (key == nil ? 1 : 2))
    let body = Data(frame.payload.dropFirst(2))
    return PBMessage(key.map { MiCrypto.ctr(key: $0, body) } ?? body)!
}
let accepted = bytes("0801101b1a058a02020801")
let denied = bytes("0801101b1a058a02020800")
let power = bytes("08021001220812060a04084e1001")
let menu = bytes("0802101d222652240a100a026872120ad09fd183d0bbd18cd1810a100a05616c61726d1205416c61726d1801")
let empty = bytes("08141000b201020a00")
let apps = bytes("08141000b201280a260a240a106f72672e6578616d706c652e6d6f636b1206313233343536180c20012a044d6f636b")
let fixture = Data(repeating: 0x12, count: 16)

func runExchange(valid: Bool = true, approved: Bool = true, skipMenu: Bool = false) throws {
    var session = try BandSession(key: fixture)
    let initial = outbound(session.start(), 0)
    let phone = initial.message(3)!.message(30)!.blobs[1]!
    precondition(phone.count == 16)
    let watch = Data(repeating: 4, count: 16)
    let material = MiCrypto.sessionKeyMaterial(authKey: fixture, phoneNonce: phone, watchNonce: watch)
    let incoming = Data(material.prefix(16))
    let outgoing = Data(material.dropFirst(16).prefix(16))
    func reply(_ data: Data) -> Data { Data([1,2]) + MiCrypto.ctr(key: incoming, data) }
    var challenge = PBWriter()
    challenge.bytes(1, watch)
    challenge.bytes(2, valid ? MiCrypto.hmacSHA256(key: incoming, watch + phone) : Data(count: 32))
    var account = PBWriter()
    account.message(31, challenge)
    var response = PBWriter()
    response.varint(1,1)
    response.varint(2,26)
    response.message(3,account)
    let confirm = try outbound(session.receive(Data([1,1]) + response.data)!, 1)
    precondition(confirm.message(3)?.message(32)?.blobs[1] == MiCrypto.hmacSHA256(key: outgoing, phone + watch))
    let request = try outbound(session.receive(Data([1,1]) + (approved ? accepted : denied))!, 2, outgoing)
    precondition(request.varints == [1:2,2:1])
    let menuRequest = try outbound(session.receive(reply(power))!, 3, outgoing)
    precondition(session.results[.battery] == .power(78, true) && menuRequest.varints == [1:2,2:29])
    let next: Data?
    if skipMenu { next = session.finishReading(.failed("Нет ответа")) }
    else { next = try session.receive(reply(menu)) }
    let quickRequest = outbound(next!, 4, outgoing)
    precondition(quickRequest.varints == [1:20,2:0])
    if !skipMenu {
        precondition(session.results[.menu] == .apps([BandApp(code:"hr", name:"Пульс", detail:""),
                                                    BandApp(code:"alarm", name:"Alarm", detail:"Скрыто")]))
    }
    let faceRequest = try outbound(session.receive(reply(skipMenu ? empty : apps))!, 5, outgoing)
    precondition(faceRequest.varints == [1:4,2:0])
    let watchList = bytes("0804100032170a150a130a03393939120442616e6418013a0042004a00")
    let infoRequest = try outbound(session.receive(reply(watchList))!, 6, outgoing)
    precondition(infoRequest.varints == [1:2,2:2])
    precondition(session.results[.faces] == .apps([BandApp(code:"999", name:"Band", detail:"Активен", isCurrent:true)]))
    _ = try session.receive(reply(bytes("08021002221e1a1c0a001205332e322e371a0022074d3234353942312a066f3636676c74")))
    precondition(session.compatible)
    let expected: [BandApp] = skipMenu ? [] : [BandApp(code:"org.example.mock", name:"Mock", detail:"Версия 12")]
    precondition(session.state == .complete && session.results[.quick] == .apps(expected))
}
try runExchange()
try runExchange(skipMenu: true)
do { try runExchange(valid: false); fatalError() } catch BandSession.Failure.credential {}
do { try runExchange(approved: false); fatalError() } catch BandSession.Failure.rejected {}
precondition(Reading.quick.parse(PBMessage(Data())!) == nil)
precondition(Reading.battery.parse(PBMessage(bytes("08021001220812060a0408ff1001"))!) == nil)
precondition(BandKey.manual("0x" + String(repeating: "12", count: 16)) == fixture)
precondition(BandKey.manual("short") == nil)
let sample = try JSONSerialization.data(withJSONObject: [["name":"Band", "encryptKey":String(repeating:"12",count:16)]])
precondition(KeyLoader.parseRegisterList(sample).first?.data == fixture)
print("Session, authorization rejection, charge, menu, partial replies, Vela apps and local import checks passed")

import SQLite3

func testLocalImport() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = root.appendingPathComponent("VirtualDevice_registerList")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = folder.appendingPathComponent("manifest.sqlite")
    var db: OpaquePointer?
    precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
    let archive = try NSKeyedArchiver.archivedData(withRootObject: [["deviceName":"Test", "encryptKey":String(repeating:"12", count:16)]], requiringSecureCoding: false)
    let hex = archive.map { String(format: "%02x", $0) }.joined()
    let sql = "CREATE TABLE manifest (key TEXT, inline_data BLOB, filename TEXT); INSERT INTO manifest VALUES ('registerList_test', X'\(hex)', NULL);"
    precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    let imported = try KeyLoader.load(from: root)
    precondition(imported.count == 1 && imported.first?.data == fixture)
    print("Folder import and keyed archive fixture OK")
}
try testLocalImport()

import CryptoKit
import zlib
func verifyUpload(_ package: BandPackage, mtu: Int) throws {
    let file = try Data(contentsOf: URL(fileURLWithPath:"Sources/Packages/" + package.resource + "." + package.fileExtension))
    let task = BandTransfer(package,file:file)!
    precondition(BandTransfer(package,file:file + Data([0])) == nil)
    let face = package.isFace
    if face {
        precondition(file[40..<49] == Data(package.id.utf8))
        let select = PBMessage(FaceRequest.select(package).command)!
        precondition(select.varints == [1:4,2:1] && select.message(6)?.blobs[2] == Data(package.id.utf8))
    }
    let request = PBMessage(task.start())!
    let fields = request.message(face ? 6:22)!.message(face ? 6:2)!
    precondition(fields.blobs[1] == Data(package.id.utf8))
    precondition(fields.varints[face ? 2:3] == UInt64(file.count) && fields.varints[face ? 3:2] == (face ? 3 : 4))
    let ready = PBMessage(bytes(face ? "0804100432022800":"08141001b201041a020800"))!
    let cmd = try task.accept(ready,type:face ? 4:20,id:face ? 4:1)!
    let meta = PBMessage(cmd)!.message(24)!.message(1)!
    let md5 = Data(Insecure.MD5.hash(data:file))
    precondition(meta.varints[1] == UInt64(package.type) && meta.blobs[2] == md5)
    var response = PBWriter()
    response.bytes(1,md5)
    response.varint(2,0)
    response.varint(5,UInt64(mtu))
    var mass = PBWriter()
    mass.message(2,response)
    _ = try task.accept(PBMessage(PBWriter.wrap(22,0,24,mass))!, type:22,id:0)
    var seq: UInt8 = 254
    var joined = Data()
    var blocks = 0
    while task.stage == .uploading {
        let wire = task.fill(sequence:&seq)
        var buffer = Array(wire)
        let packets = MiFrame.drain(&buffer)
        precondition(!packets.isEmpty && packets.count <= 4 && buffer.isEmpty)
        if blocks == 0 {
            let retry = try task.retry(packets[0].seq)
            precondition(retry == wire)
        }
        for packet in packets {
            let b = packet.payload
            blocks += 1
            precondition(b.count <= mtu && b[0] == 2 && b[1] == 1 && Int(b[4])+Int(b[5])*256 == blocks)
            joined.append(b.dropFirst(6))
        }
        precondition(task.ack(packets.last!.seq))
    }
    precondition(task.stage == .confirming && task.percent == 100)
    precondition(joined[1] == package.type && joined[2..<18] == md5 && joined[22..<(joined.count-4)] == file)
    let crc = joined.dropLast(4).withUnsafeBytes { crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,uInt($0.count)) }
    precondition(joined.suffix(4).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) } == crc)
    var status = PBWriter()
    status.string(face ? 1:2,package.id)
    status.varint(face ? 2:1,face ? 2:0)
    var result = PBWriter()
    result.message(face ? 7:4,status)
    let responseMsg = PBMessage(PBWriter.wrap(face ? 4:20,face ? 5:2,face ? 6:22,result))!
    let list = try task.accept(responseMsg,type:face ? 4:20,id:face ? 5:2)!
    precondition(PBMessage(list)?.varints[2] == 0 && task.stage == .checking)
    print(package.rawValue,blocks,"blocks OK")
}
for mtu in [128,4096] {
    for face in BandPackage.faces { try verifyUpload(face,mtu:mtu) }
    try verifyUpload(.receiver,mtu:mtu)
}
let now = Date(timeIntervalSince1970: 1_802_300_000)
func row(_ age: Int, _ n: Int, _ trend: String? = nil) -> BandSnapshot.Sample {
    .init(date:now.addingTimeInterval(-Double(age)),mg:n,direction:trend)
}
func snap(_ rows: [BandSnapshot.Sample]) -> BandSnapshot? { BandSnapshot.latest(rows, now:now) }
let first = snap([row(0,115,"FortyFiveUp"),row(300,110)])!
precondition(first.value == 64 && first.delta == 3 && first.trend == 3)
precondition(snap([row(359,148,"Flat")])?.value == 82)
precondition(snap([row(360,90)]) == nil && snap([row(-1,90)]) == nil && snap([]) == nil)
precondition(snap([row(0,38)]) == nil && snap([row(0,601)]) == nil)
precondition(snap([row(0,100),row(0,120)]) == nil)
precondition(snap([row(0,100),row(421,90)])?.delta == nil)
precondition(snap([row(0,100)])?.trend == 9)
precondition(snap([row(0,100),row(300,110)])?.delta == -5)
precondition(BandSnapshot.clear(at:now).value == 0)
let example = BandMessage(snapshot:first,fingerprint:fixture,now:now)!
precondition(example.token.hasPrefix("TB4|1802300000|64|3|3|"))
precondition(BandMessage(snapshot:first,fingerprint:fixture,now:now.addingTimeInterval(360)) == nil)
precondition(BandMessage(snapshot:first,fingerprint:Data(),now:now) == nil)
print("Snapshot timing, rounded deltas, invalid values and trends OK")
let message = PBMessage(example.command(8))!.message(22)!.message(9)!
precondition(example.matches(message.message(1)))
let value = try JSONSerialization.jsonObject(with:message.blobs[2]!) as! [String:String]
precondition(value["live"] == example.token)
var basic = PBWriter()
basic.string(1,BandPackage.receiver.id)
basic.bytes(2,fixture)
var ack = PBWriter()
ack.message(1,basic)
ack.bytes(2,try JSONSerialization.data(withJSONObject:["ack": example.token]))
var ackWrapper = PBWriter()
ackWrapper.message(9,ack)
precondition(example.acknowledges(PBMessage(ackWrapper.data)!))
precondition(!BandMessage(snapshot:.clear(at:now),fingerprint:fixture,now:now)!.acknowledges(PBMessage(ackWrapper.data)!))
print("Vela token ACK and rejection of unrelated ACK OK")

for (index, trend) in ["TripleUp", "DoubleUp", "SingleUp", "FortyFiveUp", "Flat", "FortyFiveDown",
                       "SingleDown", "DoubleDown", "TripleDown"].enumerated() {
    precondition(snap([row(5,120,trend)])?.trend == index)
}
for value in 39...600 {
    var raw = Decimal(value) * Decimal(555) / Decimal(10000)
    var rounded = Decimal.zero
    NSDecimalRound(&rounded, &raw, 1, .plain)
    precondition(Decimal(snap([row(0,value)])!.value) == rounded * 10)
}
precondition(snap([row(0,600),row(420,39)])?.delta == 311)
precondition(snap([row(0,39),row(420,600)])?.delta == -311)
precondition(snap([row(0,120),row(300,0)])?.delta == nil)
precondition(snap([row(1,115,"NOT COMPUTABLE")])?.trend == 9)
print("All nine trends, bounds and 562 display conversions match Trio decimal rounding")

let migration = BandHandoff(now: now)
let destination = try BandHandoff.Destination(migration.request,code:migration.code,now:now)
let answer = try destination.seal(fixture,now:now)
precondition(!answer.contains(fixture.base64EncodedString()))
precondition((try? BandHandoff.Destination(migration.request,code:"",now:now)) == nil)
precondition((try? BandHandoff.Destination(migration.request,code:migration.code,now:now.addingTimeInterval(181))) == nil)
precondition((try? BandHandoff(now:now).receive(answer,now:now)) == nil)
precondition((try? migration.receive(answer,now:now.addingTimeInterval(181))) == nil)
precondition((try? migration.receive("TBR1.invalid",now:now)) == nil)
precondition((try? migration.receive(answer,now:now)) == fixture)
precondition((try? migration.receive(answer,now:now)) == nil)
print("One-use local transfer, wrong recipient, invalid confirmation, expiry and replay OK")

let tapToCopy = BandHandoff(now:now)
let pasted = try BandHandoff.Destination(clipboardText:tapToCopy.clipboardText, now:now)
precondition(pasted.displayCode == tapToCopy.code)
let invalidCode = tapToCopy.code == "11111111" ? "22222222" : "11111111"
precondition((try? BandHandoff.Destination(clipboardText:invalidCode+"\n"+tapToCopy.request,now:now)) == nil)
precondition((try? BandHandoff.Destination(clipboardText:tapToCopy.code,now:now)) == nil)
let sealed = try pasted.seal(fixture,now:now)
precondition((try? tapToCopy.receive(sealed,now:now)) == fixture)
print("Combined tap-to-copy payload, matching confirmation, altered code and one-use reply OK")
