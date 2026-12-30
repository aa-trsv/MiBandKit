import Foundation
protocol CBCentralManagerDelegate {}
protocol CBPeripheralDelegate {}
struct CBUUID: Hashable {
 let uuidString:String
 init(string:String) { uuidString=string }
}
let CBCentralManagerOptionShowPowerAlertKey="power",CBCentralManagerOptionRestoreIdentifierKey="restore",CBCentralManagerRestoredStatePeripheralsKey="devices"
let CBAdvertisementDataLocalNameKey="name",CBAdvertisementDataServiceUUIDsKey="services",CBAdvertisementDataServiceDataKey="data"
enum UIBackgroundTaskIdentifier { case invalid, busy }
class UIApplication {
 static let shared=UIApplication()
 var active=false
 func beginBackgroundTask(withName:String,expirationHandler:()->Void)->UIBackgroundTaskIdentifier { active=true;return .busy }
 func endBackgroundTask(_ id:UIBackgroundTaskIdentifier) {active=false}
}
enum PairingStore {
 static var saved=true
 static var background=false
 static let key=Data(repeating:0x12,count:16)
 static func read(_ id:UUID)->Data? { saved ? key:nil }
 static func save(_ k:Data,id:UUID,background:Bool=false)->Bool {self.background=background;saved = k==key;return saved}
 static func clear()->Bool {true}
}
class CBCharacteristic {
 struct Props:OptionSet {
  let rawValue:Int
  static let notify=Props(rawValue:1),indicate=Props(rawValue:2),writeWithoutResponse=Props(rawValue:4)
 }
 var isNotifying=true, value:Data?
 var properties:Props = [.notify,.writeWithoutResponse]
 let uuid:CBUUID
 init(_ s:String){uuid=CBUUID(string:s)}
}
class CBService {
 let uuid=CBUUID(string:"FE95")
 var characteristics:[CBCharacteristic]?=[CBCharacteristic("005E"),CBCharacteristic("005F")]
}
class CBPeripheral {
 enum Write {case withoutResponse}
 enum State {case connected,disconnected}
 var state=State.disconnected
 let identifier=UUID()
 var delegate:Probe?
 var name:String?="Band 10"
 var services:[CBService]?=[CBService()]
 var canSendWriteWithoutResponse=true
 var writes=[Data]()
 func writeValue(_ d:Data,for:CBCharacteristic,type:Write) {writes.append(d)}
 func maximumWriteValueLength(for:Write)->Int {4096}
 func discoverServices(_ s:[CBUUID]){}
 func discoverCharacteristics(_ cs:[CBUUID],for s:CBService){}
 func setNotifyValue(_ v:Bool,for c:CBCharacteristic){}
}
class CBCentralManager {
 enum State {case poweredOn,poweredOff,unknown,resetting,unauthorized,unsupported}
 var state=State.poweredOn
 var isScanning=false
 static let p=CBPeripheral()
 static var created:CBCentralManager!
 var connections=0
 init(delegate:Probe,queue:DispatchQueue,options:[String:Any]){Self.created=self}
 func retrieveConnectedPeripherals(withServices:[CBUUID])->[CBPeripheral] { [Self.p] }
 func retrievePeripherals(withIdentifiers ids:[UUID])->[CBPeripheral] { ids==[Self.p.identifier] ? [Self.p]:[] }
 func connect(_ p:CBPeripheral) {connections+=1}
 func cancelPeripheralConnection(_ p:CBPeripheral) {p.state = .disconnected}
 func scanForPeripherals(withServices:[CBUUID]?) {isScanning=true}
 func stopScan(){isScanning=false}
}
