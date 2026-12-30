//
//  BluetoothManager.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import CoreBluetooth
import CoreGraphics
import Foundation
import Observation
import PaperangKit

// Workflow:
//   1. CBCentralManager ready → scan
//   2. Show filtered devices
//   3. Connect to device → discover FF02 / FF01 / FF03
//   4. Subscribe FF01 (notify) + FF03 (control channel)
//   5. Send handshake packet to FF02 (PRT_SET_CRC_KEY)
//   6. Switch CRC seed to negotiatedSeed, state = .ready
//   7. From here on, send commands via Frame.pack + writeValue
//
@Observable
@MainActor
final class BluetoothManager: NSObject {

    // MARK: - Nested types

    enum ConnectionState: Equatable {
        case poweredOff
        case unauthorized
        case unsupported
        case idle
        case scanning
        case connecting
        case ready
        case error(String)
    }

    struct DiscoveredDevice: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rssi: Int
        @ObservationIgnored let peripheral: CBPeripheral

        static func == (lhs: DiscoveredDevice, rhs: DiscoveredDevice) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.rssi == rhs.rssi
        }
    }

    // The firmware reuses the same response code sentSn(11) for both SN and BT MAC queries;
    // this enum records which one we just asked for.
    private enum SnQueryContext { case serialNumber, btMac }

    // MARK: - Collaborators

    let logStore = BLELogStore()
    let printController = PrintJobController()
    let firmwareController = FirmwareUpdateController()

    // MARK: - Public state (@Observable)

    // Connection
    private(set) var state: ConnectionState = .idle
    private(set) var devices: [DiscoveredDevice] = []
    private(set) var connectedDevice: DiscoveredDevice?
    private(set) var connectedModel: PrinterModel = .unknown

    // Device-state query cache (populated only after a response arrives).
    private(set) var battery: UInt8?
    private(set) var temperature: UInt8?
    private(set) var lastStatus: Response.Status?
    private(set) var powerDownTimeSeconds: UInt16?
    private(set) var heatDensity: UInt8?
    private(set) var firmwareVersion: String?

    // Conditions under which printing cannot start.
    var canStartPrint: Bool {
        guard state == .ready else { return false }
        if firmwareController.isActive { return false }
        if lastStatus?.paperOut == true { return false }
        if lastStatus?.coverOpen == true { return false }
        if lastStatus?.tooCold == true { return false }
        return true
    }

    // KeyPath-bindable projections for SettingsView (avoids echo loops without skip flags).
    static let availablePowerDownMinutes: [Int] = [0, 10, 30, 60, 120]
    static let availableHeatDensities: [UInt8] = [50, 60, 70, 80, 90, 100]

    var selectedPowerDownMinutes: Int {
        get {
            guard let seconds = powerDownTimeSeconds else {
                return Self.availablePowerDownMinutes[0]
            }
            let minutes = Double(seconds) / 60
            return Self.availablePowerDownMinutes.min(by: {
                abs(Double($0) - minutes) < abs(Double($1) - minutes)
            }) ?? Self.availablePowerDownMinutes[0]
        }
        set {
            let seconds = UInt16(newValue * 60)
            guard powerDownTimeSeconds != seconds else { return }
            powerDownTimeSeconds = seconds
            setPowerDownTime(seconds: seconds)
        }
    }

    var selectedHeatDensity: UInt8 {
        get {
            guard let value = heatDensity else {
                return Self.availableHeatDensities[0]
            }
            return Self.availableHeatDensities.min(by: {
                abs(Int($0) - Int(value)) < abs(Int($1) - Int(value))
            }) ?? Self.availableHeatDensities[0]
        }
        set {
            guard heatDensity != newValue else { return }
            heatDensity = newValue
            setHeatDensity(newValue)
        }
    }

    // Convenience forwarding to PrintJobController.
    var isPrinting: Bool { printController.isPrinting }
    var isOverheated: Bool { printController.isOverheated }
    var printProgress: Double { printController.progress }
    var totalPrintFrames: Int { printController.totalPrintFrames }

    // MARK: - Internal state (@ObservationIgnored)

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var notifyCharacteristic: CBCharacteristic?
    @ObservationIgnored private var controlCharacteristic: CBCharacteristic?
    @ObservationIgnored private var handshakeSent = false

    // Protocol-layer state
    @ObservationIgnored private var crcSeed: UInt32 = Frame.initialSeed
    @ObservationIgnored private var notifyBuffer = Data()
    @ObservationIgnored private var pendingSnContext: SnQueryContext = .serialNumber
    @ObservationIgnored private var firmwareMtu: Int?
    @ObservationIgnored private var flowControl = CreditFlowControl()
    @ObservationIgnored private var creditWaiters: [CheckedContinuation<Void, Never>] = []

    // Timeouts
    @ObservationIgnored private var scanTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var connectTimeoutTask: Task<Void, Never>?

    // Auto-connect waiting flag; auto-connects to the first discovered device.
    @ObservationIgnored private var autoConnectPending = false

    // MARK: - Constants

    static let scanTimeoutSeconds: Duration = .seconds(10)
    static let connectTimeoutSeconds: Duration = .seconds(10)

    nonisolated static let serviceUUID = CBUUID(string: "FF00")
    nonisolated static let writeCharacteristicUUID = CBUUID(string: "FF02")
    nonisolated static let notifyCharacteristicUUID = CBUUID(string: "FF01")
    nonisolated static let controlCharacteristicUUID = CBUUID(string: "FF03")

    // MARK: - Initialization

    override init() {
        super.init()
        // queue=nil means delegate callbacks land on the main queue.
        central = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - Scan / connect

    func startAutoConnect() {
        autoConnectPending = true
        if central?.state == .poweredOn, state == .idle {
            startScan()
        }
    }

    func startScan() {
        guard let central, central.state == .poweredOn else {
            logStore.append("- bluetooth not ready")
            return
        }
        devices.removeAll()
        state = .scanning
        // Scan all devices, then filter.
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        logStore.append("- start scanning BLE devices")

        scanTimeoutTask?.cancel()
        scanTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.scanTimeoutSeconds)
            } catch {
                return
            }
            guard let self, self.state == .scanning else { return }
            self.stopScan()
            self.logStore.append("- scan timed out")
        }
    }

    func stopScan() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        central?.stopScan()
        if state == .scanning { state = .idle }
    }

    func connect(_ device: DiscoveredDevice) {
        autoConnectPending = false
        stopScan()
        state = .connecting
        logStore.append("- connecting to \(device.name)")
        connectedModel = PrinterModel(modelString: device.name)
        if connectedModel != .unknown {
            logStore.append("- identified as \(connectedModel.displayName) (by device name)")
        }
        device.peripheral.delegate = self
        peripheral = device.peripheral
        connectedDevice = device
        central?.connect(device.peripheral, options: nil)

        // CoreBluetooth's connect has no built-in timeout, so we add one.
        connectTimeoutTask?.cancel()
        connectTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.connectTimeoutSeconds)
            } catch {
                return
            }
            guard let self, self.state == .connecting else { return }
            if let p = self.peripheral {
                self.central?.cancelPeripheralConnection(p)
            }
            self.logStore.append("- connect timed out (printer may be powered off or out of range)")
            self.resetConnection()
            self.state = .idle
        }
    }

    func disconnect() {
        // After manual disconnect, don't auto-reconnect.
        autoConnectPending = false
        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        } else {
            resetConnection()
            state = .idle
        }
    }

    func resetError() {
        autoConnectPending = false
        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
        resetConnection()
        state = .idle
    }

    // MARK: - One-shot commands (self-test / feed / status query)

    func printTestPage() {
        guard canStartPrint else { return }
        logStore.append("- print test page")
        sendCommand(.printTestPage, payload: Data([0x00]))
    }

    func feedPaper(distanceMm: Int) {
        guard state == .ready else { return }
        let steps = connectedModel.feedSteps(distanceMm: distanceMm)
        logStore.append("- manual feed \(distanceMm) mm → \(steps) step")
        sendCommand(.feedLine, payload: connectedModel.feedLinePayload(distanceMm: distanceMm))
    }

    func queryBattery() {
        guard state == .ready else { return }
        logStore.append("- query battery")
        sendCommand(.getBatStatus, payload: Data([0x01]))
    }

    func queryStatus() {
        guard state == .ready else { return }
        logStore.append("- query status")
        sendCommand(.getStatus, payload: Data([0x01]))
    }

    // MARK: - Device-parameter read/write

    func queryPowerDownTime() {
        guard state == .ready else { return }
        logStore.append("- query auto-off time")
        sendCommand(.getPowerDownTime, payload: Data([0x01]))
    }

    func clearPowerDownTimeCache() {
        powerDownTimeSeconds = nil
    }

    // payload is a little-endian UInt16 second count (per python-paperang/hardware.py's '<H').
    func setPowerDownTime(seconds: UInt16) {
        guard state == .ready else { return }
        logStore.append("- set auto-off \(seconds)s")
        let payload = Data([UInt8(seconds & 0xff), UInt8(seconds >> 8)])
        sendCommand(.setPowerDownTime, payload: payload)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.queryPowerDownTime()
        }
    }

    func queryHeatDensity() {
        guard state == .ready else { return }
        logStore.append("- query print density")
        sendCommand(.getHeatDensity, payload: Data([0x01]))
    }

    func clearHeatDensityCache() {
        heatDensity = nil
    }

    func setHeatDensity(_ value: UInt8) {
        guard state == .ready else { return }
        logStore.append("- set print density \(value)")
        sendCommand(.setHeatDensity, payload: Data([value]))
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.queryHeatDensity()
        }
    }

    // MARK: - Probe

    func runProbe() {
        guard state == .ready else {
            logStore.append("- not connected, probe skipped")
            return
        }
        let probes: [(CommandByte, String)] = [
            (.getModel,         "model"),
            (.getModelVersion,  "model version"),
            (.getVersion,       "firmware version"),
            (.getBoardVersion,  "board version"),
            (.getHwInfo,        "hardware info"),
            (.getSn,            "serial number"),
            (.getBtMac,         "BT MAC"),
            (.getCountryName,   "country"),
            (.getPaperType,     "paper type"),
            (.getMaxGapLength,  "max gap"),
            (.getHeatDensity,   "heat density"),
            (.getPowerDownTime, "auto-off"),
            (.getStatus,        "status"),
            (.getBatStatus,     "battery"),
            (.getVoltage,       "voltage"),
            (.getTemp,          "temperature"),
            (.getFactoryStatus, "factory status"),
        ]
        logStore.append("=== device probe start ===")
        Task { [weak self] in
            guard let self else { return }
            for (cmd, desc) in probes {
                guard self.state == .ready else { break }
                self.logStore.append("- query \(desc) (cmd=\(cmd.rawValue))")
                self.sendCommand(cmd, payload: Data([0x01]))
                try? await Task.sleep(for: .milliseconds(500))
            }
            self.logStore.append("=== device probe end ===")
        }
    }

    // MARK: - Print flow

    func queryFirmwareVersion() {
        sendCommand(.getVersion, payload: Data([0x01]))
    }

    func clearFirmwareVersionCache() {
        firmwareVersion = nil
    }

    func startFirmwareUpdate(image: P1FirmwareImage) {
        guard connectedModel == .p1, state == .ready, !isPrinting, !firmwareController.isUpdating else { return }
        firmwareController.startUpdate(image: image, transport: self, logStore: logStore)
    }

    func printImage(
        _ image: CGImage,
        dithering: ImagePipeline.Dithering = .atkinson,
        contrast: Double = 1.0,
        rotation: Int = 0
    ) {
        guard canStartPrint else { return }
        printController.startPrint(
            image: image,
            dithering: dithering,
            contrast: contrast,
            rotation: rotation,
            transport: self,
            logStore: logStore
        )
    }

    func cancelPrint() {
        printController.cancel()
    }

    // MARK: - Internal: BLE write

    private func sendCommand(_ command: CommandByte, payload: Data) {
        guard let peripheral, let writeChar = writeCharacteristic else { return }
        // The device returns SN and BT MAC under the same response code, so record context
        // here so the parsing side can label them correctly.
        switch command {
        case .getSn:    pendingSnContext = .serialNumber
        case .getBtMac: pendingSnContext = .btMac
        default: break
        }
        let frame = Frame.pack(command: command, payload: payload, seed: crcSeed)
        logStore.append("↑ FF02 [\(frame.count)B] \(command)", payload: Data(frame))
        let writeType: CBCharacteristicWriteType =
            writeChar.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let mtu = effectiveWriteMtu(peripheral: peripheral, writeType: writeType)
        guard mtu > 0 else { return }
        var offset = 0
        while offset < frame.count {
            let end = min(offset + mtu, frame.count)
            peripheral.writeValue(frame[offset..<end], for: writeChar, type: writeType)
            flowControl.recordWrite(isFlowControlled: false)
            offset = end
        }
    }

    // Pick the effective MTU. Sending at iOS's default MTU fails on P2.
    private func effectiveWriteMtu(peripheral: CBPeripheral, writeType: CBCharacteristicWriteType) -> Int {
        let iosMtu = peripheral.maximumWriteValueLength(for: writeType)
        if let firmware = firmwareMtu {
            return min(iosMtu, firmware)
        }
        if let fallback = connectedModel.fallbackWriteMtu {
            return min(iosMtu, fallback)
        }
        return iosMtu
    }

    // MARK: - Internal: protocol responses

    private func performHandshake() {
        sendCommand(.setCrcKey, payload: Frame.handshakePayload)
        crcSeed = Frame.negotiatedSeed
        state = .ready
        logStore.append("- handshake done, ready to send commands")
        sendCommand(.getModel, payload: Data([0x01]))
        sendCommand(.getStatus, payload: Data([0x01]))
    }

    private func humanReadableResponse(_ response: Response, rawPayload: Data) -> String? {
        switch response {
        case .battery(let level):
            battery = level
            return "battery \(level)%"
        case .temperature(let c):
            temperature = c
            return "temperature \(c)°C"
        case .status(let s):
            lastStatus = s
            printController.handleOverheatStatus(s.overHeat)
            var flags: [String] = []
            if s.paperOut       { flags.append("paper out") }
            if s.overHeat       { flags.append("overheated") }
            if s.tooCold        { flags.append("too cold") }
            if s.lowBattery     { flags.append("low battery") }
            if s.coverOpen      { flags.append("cover open") }
            if s.almostPowerOff { flags.append("powering off") }
            return flags.isEmpty ? "status: normal" : "status: \(flags.joined(separator: "/"))"
        case .serialNumber(let value):
            switch pendingSnContext {
            case .serialNumber:
                return "SN \(value)"
            case .btMac:
                return "BT MAC \(BLELogStore.formatMac(value))"
            }
        case .model(let m):
            let model = PrinterModel(modelString: m)
            if model != .unknown, model != connectedModel {
                connectedModel = model
            }
            return "model \(m) → \(model.displayName)"
        case .modelVersion(let v):
            return "version \(v)"
        case .firmwareVersion(let version):
            firmwareVersion = version
            return "firmware v\(version)"
        case .boardVersion(let v):
            return v.isEmpty ? "board version: (empty)" : "board version \(v)"
        case .hardwareInfo(let info):
            let bt = info.btModelName.map { "\(info.btModel) (\($0))" } ?? "\(info.btModel)"
            let bat = info.batteryModelName.map { "\(info.batteryModel) (\($0))" } ?? "\(info.batteryModel)"
            return "hw info: bt=\(bt), tph=\(info.tphModel), bat=\(bat)"
        case .countryName(let c):
            return c.isEmpty ? "country: (empty)" : "country \(c)"
        case .paperType(let type):
            return type == 0 ? "paper type: continuous (0)" : "paper type: \(type)"
        case .maxGapLength(let raw):
            return String(format: "max gap raw: %u (0x%02x)", raw, raw)
        case .factoryStatus(let status):
            return String(format: "factory status: 0x%02x", status)
        case .powerDownTime(let seconds):
            powerDownTimeSeconds = seconds
            return "auto-off \(seconds)s"
        case .heatDensity(let value):
            heatDensity = value
            return "density \(value)"
        case .acknowledgment(let cmd):
            if cmd == .firmwareData {
                let status = rawPayload.first ?? 0
                firmwareController.handleFirmwareAck(status: status)
                return status == 0 ? "ACK firmwareData" : "ACK firmwareData [err=\(status)]"
            }
            if cmd == .printData {
                printController.handlePrintDataAcknowledged()
                if let err = rawPayload.first, err != 0 {
                    let reason: String
                    switch err {
                    case 1: reason = "generic/timeout"
                    case 2: reason = "timeout"
                    case 3: reason = "crc"
                    case 4: reason = "bad frame"
                    case 5: reason = "too long"
                    default: reason = "unknown"
                    }
                    return "ACK printData [err=\(err) \(reason)]"
                }
            }
            return "ACK \(cmd)"
        case .rawResponse(let cmd, let payload):
            return "response \(cmd) [\(payload.count)B]\(BLELogStore.asciiHint(payload))"
        case .unknown(let cmd, let payload):
            return "unrecognized cmd=\(cmd) [\(payload.count)B]\(BLELogStore.asciiHint(payload))"
        }
    }

    private func resumeAllCreditWaiters() {
        guard !creditWaiters.isEmpty else { return }
        let waiters = creditWaiters
        creditWaiters.removeAll()
        for cont in waiters {
            cont.resume()
        }
    }

    private func applyControlEvent(_ data: Data) {
        guard let event = ControlChannel.parse(data) else { return }
        switch event {
        case .creditGrant(let delta):
            flowControl.grantCredits(delta)
            if hasSendCredit {
                resumeAllCreditWaiters()
            }
        case .firmwareMtu(let mtu):
            firmwareMtu = mtu
        case .unknown:
            break
        }
    }

    // MARK: - Internal: connection reset

    private func resetConnection() {
        printController.reset()
        firmwareController.handleDisconnected()
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        controlCharacteristic = nil
        handshakeSent = false
        crcSeed = Frame.initialSeed
        notifyBuffer.removeAll()
        pendingSnContext = .serialNumber
        battery = nil
        temperature = nil
        lastStatus = nil
        powerDownTimeSeconds = nil
        heatDensity = nil
        firmwareVersion = nil
        connectedDevice = nil
        connectedModel = .unknown
        firmwareMtu = nil
        flowControl.reset()
        resumeAllCreditWaiters()
    }
}

// MARK: - PrintTransport

extension BluetoothManager: PrintTransport {
    var isReadyForPrint: Bool {
        state == .ready && peripheral != nil && writeCharacteristic != nil
    }

    var currentCrcSeed: UInt32 { crcSeed }

    var currentWriteType: CBCharacteristicWriteType? {
        guard let writeCharacteristic else { return nil }
        return writeCharacteristic.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse
    }

    var currentEffectiveWriteMtu: Int {
        guard let peripheral, let writeType = currentWriteType else { return 0 }
        return effectiveWriteMtu(peripheral: peripheral, writeType: writeType)
    }

    var canSendWithoutResponse: Bool {
        peripheral?.canSendWriteWithoutResponse ?? false
    }

    var hasSendCredit: Bool {
        flowControl.canSend(fallbackWindow: connectedModel.fallbackMaxInFlight)
    }

    func waitForSendCredit() async {
        guard isReadyForPrint, !Task.isCancelled, !hasSendCredit else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if !isReadyForPrint || Task.isCancelled || hasSendCredit {
                    cont.resume()
                    return
                }
                creditWaiters.append(cont)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeAllCreditWaiters()
            }
        }
    }

    func writeRawChunk(_ data: Data) -> Bool {
        guard let peripheral, let writeCharacteristic, let writeType = currentWriteType else {
            return false
        }
        peripheral.writeValue(data, for: writeCharacteristic, type: writeType)
        flowControl.recordWrite(isFlowControlled: true)
        return true
    }

    func sendTrailingFeed(distanceMm: Int) {
        sendCommand(.feedLine, payload: connectedModel.feedLinePayload(distanceMm: distanceMm))
    }
}

// MARK: - CBCentralManagerDelegate

extension BluetoothManager: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                state = .idle
                logStore.append("- bluetooth ready")
                if autoConnectPending {
                    startScan()
                }
            case .poweredOff:
                state = .poweredOff
            case .unauthorized:
                state = .unauthorized
            case .unsupported:
                state = .unsupported
            case .resetting, .unknown:
                state = .idle
            @unknown default:
                state = .idle
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertisedName = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        guard let name = advertisedName, Self.looksLikePaperang(name: name) else { return }
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            let device = DiscoveredDevice(id: id, name: name, rssi: rssi, peripheral: peripheral)
            if let index = devices.firstIndex(where: { $0.id == id }) {
                devices[index] = device
                return
            }
            devices.append(device)
            logStore.append("- discovered \(name) (\(rssi) dBm)")
            if autoConnectPending, state == .scanning {
                logStore.append("- auto-connecting to \(name)")
                connect(device)
            }
        }
    }

    nonisolated private static func looksLikePaperang(name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("paperang") || lower.contains("miaomiaoji") || name.contains("喵喵机")
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            connectTimeoutTask?.cancel()
            connectTimeoutTask = nil
            logStore.append("- connected, discovering FF00")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let message = error?.localizedDescription ?? String(localized: "Unknown reason")
        MainActor.assumeIsolated {
            connectTimeoutTask?.cancel()
            connectTimeoutTask = nil
            state = .error(String(localized: "Connection failed: \(message)"))
            resetConnection()
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        let message = error?.localizedDescription
        MainActor.assumeIsolated {
            if let message {
                logStore.append("- disconnected: \(message)")
            } else {
                logStore.append("- disconnected")
            }
            resetConnection()
            if case .error = state {
                // Keep error state visible until the user taps Reset.
            } else {
                state = .idle
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BluetoothManager: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        let uuidList = services.map { $0.uuid.uuidString }.joined(separator: ", ")
        let target = services.first { $0.uuid == Self.serviceUUID }
        let category = DeviceCategory.classify(serviceUUIDs: services.map { $0.uuid.uuidString })
        MainActor.assumeIsolated {
            logStore.append("- services: \(uuidList.isEmpty ? "(none)" : uuidList)")
            switch category {
            case .unknown:
                state = .error(String(localized: "FF00 service not found"))
                central?.cancelPeripheralConnection(peripheral)
                return
            case .classicPaperang:
                break
            }
            guard let target else {
                state = .error(String(localized: "FF00 service not found"))
                central?.cancelPeripheralConnection(peripheral)
                return
            }
            if connectedModel == .unknown {
                logStore.append("- device name didn't identify P1/P2, defaulting to P1 parameters")
                connectedModel = .p1
            }
            peripheral.discoverCharacteristics(
                [Self.writeCharacteristicUUID, Self.notifyCharacteristicUUID, Self.controlCharacteristicUUID],
                for: target
            )
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let chars = service.characteristics ?? []
        MainActor.assumeIsolated {
            for char in chars {
                if char.uuid == Self.writeCharacteristicUUID {
                    writeCharacteristic = char
                    logStore.append("- found FF02")
                } else if char.uuid == Self.notifyCharacteristicUUID {
                    notifyCharacteristic = char
                    peripheral.setNotifyValue(true, for: char)
                    logStore.append("- subscribed FF01")
                } else if char.uuid == Self.controlCharacteristicUUID {
                    controlCharacteristic = char
                    peripheral.setNotifyValue(true, for: char)
                    logStore.append("- subscribed FF03 (control channel)")
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let isControl = characteristic.uuid == Self.controlCharacteristicUUID
        let isNotify = characteristic.uuid == Self.notifyCharacteristicUUID
        let errorDescription = error?.localizedDescription
        MainActor.assumeIsolated {
            guard isControl || isNotify else { return }
            if isControl {
                if let errorDescription {
                    logStore.append("- failed to subscribe FF03: \(errorDescription)")
                    controlCharacteristic = nil
                    flowControl.setControlChannelAvailable(false)
                    resumeAllCreditWaiters()
                } else if characteristic.isNotifying {
                    flowControl.setControlChannelAvailable(true)
                }
            }
            guard !handshakeSent,
                  notifyCharacteristic?.isNotifying == true,
                  controlCharacteristic == nil || controlCharacteristic?.isNotifying == true
            else { return }
            handshakeSent = true
            performHandshake()
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value else { return }
        let isControl = characteristic.uuid == Self.controlCharacteristicUUID
        MainActor.assumeIsolated {
            if isControl {
                applyControlEvent(data)
                logStore.append("↓ FF03 [\(data.count)B] ack", payload: data)
                return
            }
            notifyBuffer.append(data)
            let parsed = Frame.parseStream(notifyBuffer)
            var summaries: [String] = []
            for frame in parsed.frames {
                if let string = humanReadableResponse(Response.interpret(frame), rawPayload: frame.payload) {
                    summaries.append(string)
                }
            }
            let suffix = summaries.isEmpty ? "" : " (\(summaries.joined(separator: "; ")))"
            logStore.append("↓ FF01 [\(data.count)B]\(suffix)", payload: data)
            if parsed.bytesConsumed > 0 {
                notifyBuffer.removeFirst(parsed.bytesConsumed)
            }
            if notifyBuffer.count > 4096 {
                logStore.append("- FF01 buffer exceeded 4KB (suspect protocol desync), resetting")
                notifyBuffer.removeAll()
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            if let error {
                logStore.append("- write failed: \(error.localizedDescription)")
            }
            printController.handleWriteReady()
            firmwareController.handleWriteReady()
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            printController.handleWriteReady()
            firmwareController.handleWriteReady()
        }
    }
}
