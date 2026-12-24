import CoreBluetooth
import Foundation

/// A small Bluetooth link between phones, used for two things:
///  1. Knowing a friend's phone is nearby even when their app isn't in the group
///     (locked, in another app, or frozen by iOS).
///  2. Ringing them: a Bluetooth write wakes their app briefly so it can ring
///     like a phone call ("Convoy is calling you").
///
/// It can't reach a phone that's off, has Bluetooth off, or where the app was
/// swiped closed: iOS doesn't relaunch apps the user force-quit.
final class RingBeacon: NSObject, CBPeripheralManagerDelegate, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "6E1B6A10-7C2D-4C38-9E2B-3C1A5D0F7A01")
    static let identityUUID = CBUUID(string: "6E1B6A11-7C2D-4C38-9E2B-3C1A5D0F7A01")
    static let ringUUID = CBUUID(string: "6E1B6A12-7C2D-4C38-9E2B-3C1A5D0F7A01")

    /// Main thread. A friend's phone is reachable by Bluetooth (their id and name).
    var onPeerSeen: ((UUID, String) -> Void)?
    /// Main thread. A friend's phone is no longer reachable by Bluetooth.
    var onPeerLost: ((UUID) -> Void)?
    /// Main thread. Someone is ringing this phone (their name).
    var onRung: ((String) -> Void)?

    private let myID: UUID
    private var myName: String
    private let queue = DispatchQueue(label: "convoytalk.bluetooth")
    private var peripheralManager: CBPeripheralManager!
    private var centralManager: CBCentralManager!

    // Central side, keyed by the Bluetooth identifier of each friend's phone.
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var ringCharacteristic: [UUID: CBCharacteristic] = [:]
    private var friendForPeripheral: [UUID: UUID] = [:]

    init(myID: UUID, name: String) {
        self.myID = myID
        self.myName = name
        super.init()
        peripheralManager = CBPeripheralManager(delegate: self, queue: queue, options: [
            CBPeripheralManagerOptionRestoreIdentifierKey: "convoytalk.peripheral"
        ])
        centralManager = CBCentralManager(delegate: self, queue: queue, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "convoytalk.central"
        ])
    }

    func updateName(_ name: String) {
        queue.async { self.myName = name }
    }

    /// Rings a friend. Completion (main thread) says whether the ring was sent.
    func ring(friend: UUID, callerName: String, completion: @escaping (Bool) -> Void) {
        queue.async {
            guard let peripheralID = self.friendForPeripheral.first(where: { $0.value == friend })?.key,
                  let peripheral = self.peripherals[peripheralID],
                  peripheral.state == .connected,
                  let characteristic = self.ringCharacteristic[peripheralID] else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            peripheral.writeValue(Data(callerName.utf8.prefix(64)), for: characteristic, type: .withResponse)
            DispatchQueue.main.async { completion(true) }
        }
    }

    private func identityPayload() -> Data {
        Wire.bytes(of: myID) + Data(myName.utf8.prefix(64))
    }

    // MARK: - Peripheral (this phone, so friends can find and ring it)

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else { return }
        publishService(on: peripheral)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        // Services are republished in peripheralManagerDidUpdateState.
    }

    private func publishService(on manager: CBPeripheralManager) {
        manager.stopAdvertising()
        manager.removeAllServices()
        let identity = CBMutableCharacteristic(type: Self.identityUUID, properties: [.read],
                                               value: nil, permissions: [.readable])
        let ring = CBMutableCharacteristic(type: Self.ringUUID, properties: [.write],
                                           value: nil, permissions: [.writeable])
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [identity, ring]
        manager.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard error == nil else { return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID]])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard request.characteristic.uuid == Self.identityUUID else {
            peripheral.respond(to: request, withResult: .requestNotSupported)
            return
        }
        let value = identityPayload()
        guard request.offset <= value.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = value.subdata(in: request.offset..<value.count)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        var callers: [String] = []
        for request in requests where request.characteristic.uuid == Self.ringUUID {
            let name = String(decoding: request.value ?? Data(), as: UTF8.self)
            callers.append(name.isEmpty ? "Someone" : name)
        }
        peripheral.respond(to: first, withResult: .success)
        if let caller = callers.first {
            DispatchQueue.main.async { self.onRung?(caller) }
        }
    }

    // MARK: - Central (finding friends' phones)

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
        for peripheral in peripherals.values where peripheral.state == .disconnected {
            central.connect(peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for peripheral in restored {
            peripheral.delegate = self
            peripherals[peripheral.identifier] = peripheral
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard peripherals[peripheral.identifier] == nil else { return }
        peripheral.delegate = self
        peripherals[peripheral.identifier] = peripheral
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        // Forget it; scanning will find it again if it comes back.
        peripherals[peripheral.identifier] = nil
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        ringCharacteristic[peripheral.identifier] = nil
        if let friend = friendForPeripheral.removeValue(forKey: peripheral.identifier) {
            DispatchQueue.main.async { self.onPeerLost?(friend) }
        }
        // A pending connect never times out, so this reconnects when they're back in range.
        central.connect(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            centralManager.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.identityUUID, Self.ringUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == Self.ringUUID {
                ringCharacteristic[peripheral.identifier] = characteristic
            } else if characteristic.uuid == Self.identityUUID {
                peripheral.readValue(for: characteristic)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.identityUUID,
              let value = characteristic.value, value.count >= 16 else { return }
        let bytes = Data(value)
        let friend = Wire.uuid(from: bytes.subdata(in: 0..<16))
        let name = String(decoding: bytes.subdata(in: 16..<bytes.count), as: UTF8.self)
        friendForPeripheral[peripheral.identifier] = friend
        DispatchQueue.main.async { self.onPeerSeen?(friend, name) }
    }
}
