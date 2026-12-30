import CoreBluetooth
import Foundation
import RecallContracts

@MainActor
protocol ProximityRadio: AnyObject {
    var issue: String? { get }
    var connectedDeviceID: UUID? { get }
    var candidates: [ProximityCandidate] { get }
    func start(target: UUID?)
    func stop()
    func read() -> Int?
}

@MainActor
final class BluetoothRadio: NSObject, ProximityRadio, @preconcurrency CBCentralManagerDelegate,
                            @preconcurrency CBPeripheralDelegate {
    private var central: CBCentralManager?
    private var target: UUID?
    private var peripheral: CBPeripheral?
    private var discovered = [UUID: ProximityCandidate]()
    private var latest: (signal: Int, time: TimeInterval)?
    private var pendingSince: TimeInterval?
    private var retryAfter: TimeInterval = 0
    private(set) var issue: String?

    var connectedDeviceID: UUID? {
        guard central?.state == .poweredOn, let peripheral, peripheral.state == .connected else { return nil }
        return peripheral.identifier
    }

    var candidates: [ProximityCandidate] {
        discovered.values.sorted {
            if $0.device.name == $1.device.name { return $0.id.uuidString < $1.id.uuidString }
            return $0.device.name.localizedStandardCompare($1.device.name) == .orderedAscending
        }
    }

    func start(target: UUID?) {
        stop()
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else {
            issue = L10n.text("请从打包的 Recall.app 使用蓝牙。")
            return
        }
        self.target = target
        issue = L10n.text("正在连接蓝牙…")
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        central?.delegate = nil
        peripheral?.delegate = nil
        if let central, central.state == .poweredOn {
            central.stopScan()
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
        }
        central = nil
        clearReadings()
        issue = nil
    }

    private func clearReadings() {
        peripheral?.delegate = nil
        peripheral = nil
        latest = nil
        pendingSince = nil
        retryAfter = 0
        discovered.removeAll()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        clearReadings()
        switch central.state {
        case .poweredOn:
            issue = nil
            if let target {
                if let known = central.retrievePeripherals(withIdentifiers: [target]).first {
                    connect(known)
                }
            } else {
                let services = ["1800", "180A", "180F"].map { CBUUID(string: $0) }
                for device in central.retrieveConnectedPeripherals(withServices: services) {
                    list(device, name: device.name, signal: nil)
                }
            }
            scan(central)
        case .unauthorized: issue = L10n.text("请允许 Recall 使用蓝牙。")
        case .poweredOff: issue = L10n.text("蓝牙已关闭，监测已暂停。")
        case .unsupported: issue = L10n.text("此 Mac 不支持低功耗蓝牙。")
        default: issue = L10n.text("正在等待蓝牙恢复…")
        }
    }

    private func scan(_ central: CBCentralManager) {
        guard !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func list(_ device: CBPeripheral, name: String?, signal: Int?) {
        let id = device.identifier
        let label = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = discovered[id]?.device.name ?? L10n.text("未命名设备")
        let display = label.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) } ?? fallback
        let item = ProximityDevice(id: id, name: display)
        discovered[id] = ProximityCandidate(device: item, signal: signal)
    }

    func centralManager(_ central: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, central.state == .poweredOn else { return }
        let signal = Self.valid(RSSI)
        guard let target else {
            list(device, name: device.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String,
                 signal: signal)
            return
        }
        guard device.identifier == target else { return }
        if peripheral?.state != .connected, let signal { record(signal) }
        if peripheral == nil, advertisementData[CBAdvertisementDataIsConnectable] as? Bool != false {
            connect(device)
        }
    }

    private func connect(_ device: CBPeripheral) {
        guard ProcessInfo.processInfo.systemUptime >= retryAfter else { return }
        peripheral = device
        device.delegate = self
        central?.connect(device)
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        guard self.central === central, peripheral === device else { return }
        central.stopScan()
        latest = nil
        requestReading(device)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        disconnected(central, device)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        disconnected(central, device)
    }

    private func disconnected(_ central: CBCentralManager, _ device: CBPeripheral) {
        guard self.central === central, peripheral === device, central.state == .poweredOn else { return }
        device.delegate = nil
        peripheral = nil
        pendingSince = nil
        latest = nil
        retryAfter = ProcessInfo.processInfo.systemUptime + 5
        issue = nil
        scan(central)
    }

    private static func valid(_ value: NSNumber) -> Int? {
        (-127 ... -1).contains(value.intValue) ? value.intValue : nil
    }

    private func record(_ signal: Int) {
        latest = (signal, ProcessInfo.processInfo.systemUptime)
        issue = nil
    }

    private func requestReading(_ device: CBPeripheral) {
        pendingSince = ProcessInfo.processInfo.systemUptime
        device.readRSSI()
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard self.peripheral === peripheral, central?.state == .poweredOn else { return }
        pendingSince = nil
        if error == nil, let signal = Self.valid(RSSI) {
            record(signal)
        } else {
            issue = L10n.text("读取信号失败，监测已暂停。")
            latest = nil
        }
    }

    func read() -> Int? {
        guard let central, central.state == .poweredOn else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        if let peripheral, peripheral.state == .connected {
            if let pendingSince {
                if now - pendingSince > 3 {
                    issue = L10n.text("读取信号失败，监测已暂停。")
                    central.cancelPeripheralConnection(peripheral)
                }
            } else {
                requestReading(peripheral)
            }
        } else {
            scan(central)
            if peripheral == nil, retryAfter > 0, now >= retryAfter, let target,
               let known = central.retrievePeripherals(withIdentifiers: [target]).first {
                connect(known)
            }
        }
        defer { latest = nil }
        guard let latest, now - latest.time < 2 else { return nil }
        return latest.signal
    }
}
