import Foundation
func hex(_ s:String)->Data {var t=s[...];var d=Data();while !t.isEmpty {d.append(UInt8(t.prefix(2),radix:16)!);t=t.dropFirst(2)};return d}
let p=CBCentralManager.p
let sr=p.services![0]
let rx=sr.characteristics![0]
let probe=Probe()
probe.search()
let c=CBCentralManager.created!
probe.centralManagerDidUpdateState(c)
probe.select(probe.items[0])
var incoming=Data(),outgoing=Data()
var seq:UInt8=0
func receive(_ payload:Data, kind:UInt8=3){
 rx.value=MiFrame.encode(kind:kind,seq:seq,payload:payload)
 seq &+= 1
 probe.peripheral(p,didUpdateValueFor:rx,error:nil)
}
func reply(_ d:Data){receive(Data([1,2])+MiCrypto.ctr(key:incoming,d))}
func last(_ encrypted:Bool=true)->PBMessage{
 var bytes=Array(p.writes.last!)
 let payload=Data(MiFrame.drain(&bytes).last!.payload.dropFirst(2))
 return PBMessage(encrypted ? MiCrypto.ctr(key:outgoing,payload):payload)!
}
func begin(){
 seq=0;p.state = .connected
 probe.centralManager(c,didConnect:p)
 probe.peripheral(p,didDiscoverServices:nil)
 probe.peripheral(p,didDiscoverCharacteristicsFor:sr,error:nil)
 if !probe.automatic && !probe.hasIncomingKey { probe.readSaved() }
 probe.peripheral(p,didUpdateNotificationStateFor:rx,error:nil)
 receive(Data([2,1,3,0,1,0,0]),kind:2)
 let phone=last(false).message(3)!.message(30)!.blobs[1]!
 let watch=Data(repeating:3,count:16)
 let key=MiCrypto.sessionKeyMaterial(authKey:PairingStore.key,phoneNonce:phone,watchNonce:watch)
 incoming=Data(key.prefix(16))
 outgoing=Data(key.dropFirst(16).prefix(16))
 var challenge=PBWriter(),account=PBWriter()
 challenge.bytes(1,watch);challenge.bytes(2,MiCrypto.hmacSHA256(key:incoming,watch+phone))
 account.message(31,challenge)
 receive(Data([1,1])+PBWriter.wrap(1,26,3,account))
 receive(Data([1,1])+hex("0801101b1a058a02020801"))
 reply(hex("08021001220812060a04084e1001"))
 reply(hex("0802101d222652240a100a026872120ad09fd183d0bbd18cd1810a100a05616c61726d1205416c61726d1801"))
 for package in [BandPackage.receiver,.face] {
  var entry=PBWriter(),list=PBWriter(),container=PBWriter()
  entry.string(1,package.id);entry.bytes(2,Data("123456".utf8));entry.varint(3,4)
  list.message(1,entry);container.message(1,list)
  reply(PBWriter.wrap(package == .receiver ? 20:4,0,package == .receiver ? 22:6,container))
 }
 reply(hex("08021002221e1a1c0a001205332e322e371a0022074d3234353942312a066f3636676c74"))
 precondition(probe.online && probe.compatible && (probe.canEnable || probe.sending))
}
let now=Date()
func sample(_ seconds:TimeInterval,_ n:Int)->BandSnapshot {
 .latest([.init(date:now.addingTimeInterval(-seconds),mg:n,direction:"SingleUp")])!
}
var newest=sample(200,115)
probe.refresh={probe.update(newest)}
begin()
probe.enableLive()
precondition(probe.automatic && probe.sending && PairingStore.background)
func deliver(_ value:Int){
 RunLoop.main.run(until:Date().addingTimeInterval(2.25))
 let content=last().message(22)!.message(9)!
 let token=(try! JSONSerialization.jsonObject(with:content.blobs[2]!) as! [String:String])["live"]!
 precondition(token.split(separator:"|")[2]==String(value))
 var ack=PBWriter(),app=PBWriter()
 ack.bytes(1,content.blobs[1]!)
 ack.bytes(2,try! JSONSerialization.data(withJSONObject:["ack":token]))
 app.message(9,ack)
 reply(PBWriter.wrap(20,9,22,app))
 precondition(!probe.sending && !UIApplication.shared.active)
}
deliver(64)
probe.update(newest)
precondition(!probe.sending)
func faces(_ items:[BandPackage], _ active:BandPackage) {
 var list=PBWriter(),wrapper=PBWriter()
 for item in items {
  var row=PBWriter()
  row.string(1,item.id); row.string(2,item.title); row.bool(3,item == active)
  list.message(1,row)
 }
 wrapper.message(1,list)
 reply(PBWriter.wrap(4,0,6,wrapper))
}
func selection(_ success:Bool) {
 var result=PBWriter()
 result.bool(4,success)
 reply(PBWriter.wrap(4,1,6,result))
}
precondition(probe.canInstall(.graphite) && !probe.canSelect(.graphite))
probe.install(.graphite)
precondition(probe.managingFaces && !probe.canEnable && !probe.canInstall(.paper))
precondition(last().message(6)?.message(6)?.blobs[1] == Data(BandPackage.graphite.id.utf8))
reply(hex("0804100432022800"))
let md5=last().message(24)!.message(1)!.blobs[2]!
var mt=PBWriter(),wrapper=PBWriter()
mt.bytes(1,md5);mt.varint(2,0);mt.varint(5,800)
wrapper.message(2,mt)
reply(PBWriter.wrap(22,0,24,wrapper))
var bursts=0
while probe.progress != 100 {
 var buf=Array(p.writes.last!)
 let packet=MiFrame.drain(&buf).last!
 precondition(packet.payload.starts(with:[2,1]) && bursts < 100)
 bursts+=1
 rx.value=MiFrame.encode(kind:MiFrame.kindAck,seq:packet.seq,payload:Data())
 probe.peripheral(p,didUpdateValueFor:rx,error:nil)
}
var installed=PBWriter(),faceResult=PBWriter()
installed.string(1,BandPackage.graphite.id);installed.varint(2,2)
faceResult.message(7,installed)
reply(PBWriter.wrap(4,5,6,faceResult))
precondition(last().varints == [1:4,2:0])
faces([.face,.graphite],.face)
precondition(probe.managingFaces && !probe.isActive(.graphite))
precondition(last().varints == [1:4,2:1] && last().message(6)?.blobs[2] == Data(BandPackage.graphite.id.utf8))
newest=sample(150,130)
probe.update(newest)
precondition(!probe.sending && probe.automatic)
selection(true)
precondition(last().varints == [1:4,2:0] && !probe.isActive(.graphite))
faces([.face,.graphite],.graphite)
precondition(probe.isActive(.graphite) && probe.sending && !probe.managingFaces)
deliver(72)
precondition(probe.canEnable && !probe.canSelect(.graphite))
probe.selectFace(.face)
selection(false)
precondition(probe.issue && probe.isActive(.graphite) && probe.canEnable)
probe.selectFace(.face)
selection(true)
faces([.graphite,.face],.graphite)
precondition(probe.issue && probe.isActive(.graphite) && !probe.isActive(.face))
probe.refreshFaces()
faces([.ridge,.paper],.ridge)
precondition(probe.canEnable && !probe.installed(.face) && probe.isActive(.ridge))
probe.selectFace(.paper)
precondition(last().varints == [1:4,2:1] && last().message(6)?.blobs[2] == Data(BandPackage.paper.id.utf8))
selection(true)
faces([.paper,.ridge],.paper)
precondition(!probe.issue && probe.isActive(.paper) && probe.canEnable && !UIApplication.shared.active)
print("Gallery installation, readback, switch, rejection, stale list, original absent and queued measurement OK")
// Read-only verification must never disrupt the current live session.
import SQLite3
func importFixture(_ digits: [String]) throws -> URL {
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let dir=root.appendingPathComponent("Mi Fitness/VirtualDevice_registerList")
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    var db:OpaquePointer?
    precondition(sqlite3_open(dir.appendingPathComponent("manifest.sqlite").path,&db)==SQLITE_OK)
    defer { sqlite3_close(db) }
    let blob = try JSONSerialization.data(withJSONObject:digits.map {
        ["name":"Band","encryptKey":String(repeating:$0,count:16)]
    }).map { String(format:"%02x",$0) }.joined()
    let sql = "CREATE TABLE manifest (key TEXT, inline_data BLOB, filename TEXT); INSERT INTO manifest VALUES ('registerList_test', X'\(blob)', NULL);"
    precondition(sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK)
    return root
}
func selectURL(_ url: URL, cancel: Bool = false) {
    var done = false
    Task { @MainActor in
        if cancel { DispatchQueue.main.async { probe.clearImport() } }
        await probe.readMiFitness(url)
        done = true
    }
    let deadline = Date().addingTimeInterval(5)
    while !done && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    precondition(done && !probe.importing)
}
let matching = try importFixture(["34","12"])
let different = try importFixture(["56"])
defer {
    try? FileManager.default.removeItem(at:matching)
    try? FileManager.default.removeItem(at:different)
}
let folder=matching.appendingPathComponent("Mi Fitness")
let writesBefore=p.writes.count
selectURL(folder)
precondition(probe.automatic && probe.online && probe.importChoices.isEmpty)
precondition(probe.importStatus.contains("совпадает"))
selectURL(different.appendingPathComponent("Mi Fitness"))
precondition(probe.importStatus.contains("не изменён"))
precondition(probe.automatic && probe.online && PairingStore.background && p.writes.count==writesBefore)
print("Mi Fitness match and mismatch leave active transmission unchanged")
probe.selectFace(.ridge)
p.state = .disconnected
probe.centralManager(c,didDisconnectPeripheral:p,error:nil)
precondition(c.connections==2 && !probe.online && !probe.managingFaces && !probe.isActive(.paper))
newest=sample(100,148)
probe.update(newest)
begin()
deliver(82)
probe.update(nil)
deliver(0)
probe.disableLive()
precondition(!probe.automatic && !probe.online && !PairingStore.background)
print("Mock BLE connect, auth, enabled stream, background lease, ACK, deduplication, link loss, reauth, new sample, clear and disable OK")

// Reproduce suspension or dismissal while the user switches apps.
PairingStore.saved = false
probe.search()
probe.select(probe.items[0])
p.state = .connected
probe.centralManager(c,didConnect:p)
probe.peripheral(p,didDiscoverServices:nil)
probe.peripheral(p,didDiscoverCharacteristicsFor:sr,error:nil)
precondition(probe.ready && !probe.saved)
probe.beginHandoff()
let pendingRequest = probe.handoff!
let copied = pendingRequest.clipboardText
precondition(!probe.ready && !probe.busy && !probe.online)
probe.stop()
c.state = .poweredOff
probe.centralManagerDidUpdateState(c)
probe.stop()
c.state = .poweredOn
probe.centralManagerDidUpdateState(c)
probe.checkHandoff()
precondition(probe.handoff === pendingRequest && !probe.hasIncomingKey)
let dest = try BandHandoff.Destination(clipboardText:copied)
precondition(dest.displayCode == pendingRequest.code)
let response = try dest.seal(PairingStore.key)
probe.receiveHandoff(copied)
precondition(probe.handoff === pendingRequest && !probe.hasIncomingKey)
probe.receiveHandoff(response)
precondition(probe.handoff == nil && probe.hasIncomingKey && probe.selecting)
precondition(!PairingStore.saved)
probe.select(probe.items[0])
probe.centralManager(c,didDisconnectPeripheral:p,error:nil)
precondition(probe.hasIncomingKey && !PairingStore.saved)
probe.search()
probe.select(probe.items[0])
begin()
precondition(probe.online && probe.saved && PairingStore.saved && !probe.hasIncomingKey)
probe.stop()
probe.beginHandoff()
probe.checkHandoff(now:Date().addingTimeInterval(181))
precondition(probe.handoff == nil && !probe.hasIncomingKey)
probe.stageForLogin(PairingStore.key)
probe.checkHandoff(now:Date().addingTimeInterval(181))
precondition(!probe.hasIncomingKey)
probe.stop()
probe.beginHandoff()
probe.cancelHandoff()
precondition(probe.handoff == nil)
precondition(!probe.log.joined().contains(copied) && !probe.log.joined().contains(response))
print("App switch, lost link, paste retry, reconnect, verified save, expiry and cancel OK")


PairingStore.saved = false
selectURL(folder.appendingPathComponent("missing"))
precondition(probe.importChoices.isEmpty && !probe.importStatus.isEmpty)
selectURL(folder)
precondition(probe.importChoices.count==2 && !probe.online && !PairingStore.saved)
probe.stop()
probe.checkImport()
precondition(probe.importChoices.count==2)
probe.checkImport(now:Date().addingTimeInterval(181))
probe.chooseMiFitness(0)
precondition(probe.importChoices.isEmpty && !probe.hasIncomingKey)
selectURL(folder.appendingPathComponent("VirtualDevice_registerList/manifest.sqlite"))
precondition(probe.importChoices.count==2)
probe.clearImport()
selectURL(folder,cancel:true)
precondition(probe.importChoices.isEmpty && !probe.hasIncomingKey)
selectURL(folder)
let selected=probe.importChoices.firstIndex(where:{$0.data==PairingStore.key})!
probe.chooseMiFitness(selected)
precondition(probe.hasIncomingKey && probe.importChoices.isEmpty && !PairingStore.saved && probe.selecting)
probe.select(probe.items[0])
begin()
precondition(probe.online && probe.saved && PairingStore.saved && !probe.hasIncomingKey)
precondition(!probe.log.joined().contains(String(repeating:"12",count:16)))
probe.stop()
print("Direct Mi Fitness import, screen dismissal, expiry, file fallback, cancel, device selection and verified login OK")
