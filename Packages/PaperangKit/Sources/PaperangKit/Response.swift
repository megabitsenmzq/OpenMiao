import Foundation

// Parsed response payloads.
public enum Response: Sendable, Equatable {
    case battery(level: UInt8)
    case temperature(celsius: UInt8)
    case status(Status)
    case serialNumber(String)
    case model(String)
    case modelVersion(String)
    case firmwareVersion(String)
    case boardVersion(String)
    case hardwareInfo(HardwareInfo)
    case countryName(String)
    case paperType(UInt8)
    case maxGapLength(UInt8)
    case factoryStatus(UInt8)
    case powerDownTime(seconds: UInt16)
    case heatDensity(UInt8)
    case acknowledgment(CommandByte)
    // Known to be a sent* response but not specifically parsed.
    case rawResponse(CommandByte, Data)
    case unknown(command: UInt8, payload: Data)

    public struct HardwareInfo: Sendable, Equatable {
        public let btModel: UInt8
        public let tphModel: UInt8
        public let batteryModel: UInt8

        public init(btModel: UInt8, tphModel: UInt8, batteryModel: UInt8) {
            self.btModel = btModel
            self.tphModel = tphModel
            self.batteryModel = batteryModel
        }

        /// BT_MODEL enum from P1 firmware (0x1150..0x11ae). Note: 0 is both I482 and unconfigured SRAM default.
        public var btModelName: String? {
            switch btModel {
            case 0: "I482/default"
            case 1: "I435"
            case 2: "YC1021"
            case 3: "I484"
            default: nil
            }
        }

        /// BATTERY enum from P1 firmware (0x11fc..0x1220). 0 means unset/default.
        public var batteryModelName: String? {
            switch batteryModel {
            case 1: "CPM995"
            case 2: "PLM653448"
            default: nil
            }
        }
    }

    public struct Status: Sendable, Equatable {
        public let raw: UInt16

        public var paperOut: Bool       { raw & 0x01 != 0 }
        public var overHeat: Bool       { raw & 0x02 != 0 }
        public var tooCold: Bool        { raw & 0x04 != 0 }
        public var lowBattery: Bool     { raw & 0x08 != 0 }
        public var coverOpen: Bool      { raw & 0x10 != 0 }
        public var almostPowerOff: Bool { raw & 0x20 != 0 }
        public var hasError: Bool       { raw != 0 }
    }

    public static func interpret(_ frame: Frame.Parsed) -> Response {
        guard let command = CommandByte(rawValue: frame.command) else {
            return .unknown(command: frame.command, payload: frame.payload)
        }
        switch command {
        case .sentBatStatus:
            return frame.payload.first.map { .battery(level: $0) }
                ?? .unknown(command: frame.command, payload: frame.payload)
        case .sentTemp:
            return frame.payload.first.map { .temperature(celsius: $0) }
                ?? .unknown(command: frame.command, payload: frame.payload)
        case .sentStatus:
            guard let raw = frame.payload.readUInt16LE() else {
                return .unknown(command: frame.command, payload: frame.payload)
            }
            return .status(Status(raw: raw))
        case .sentSn:
            return .serialNumber(decodeCString(frame.payload))
        case .sentModel:
            return .model(decodeCString(frame.payload))
        case .sentModelVersion:
            return .modelVersion(decodeCString(frame.payload))
        case .sentVersion:
            guard frame.payload.count >= 3 else {
                return .rawResponse(command, frame.payload)
            }
            let base = frame.payload.startIndex
            return .firmwareVersion("\(frame.payload[base + 2]).\(frame.payload[base + 1]).\(frame.payload[base])")
        case .sentBoardVersion:
            return .boardVersion(decodeCString(frame.payload))
        case .sentHwInfo:
            guard frame.payload.count >= 3 else {
                return .rawResponse(command, frame.payload)
            }
            let base = frame.payload.startIndex
            return .hardwareInfo(HardwareInfo(
                btModel: frame.payload[base],
                tphModel: frame.payload[base + 1],
                batteryModel: frame.payload[base + 2]
            ))
        case .sentCountryName:
            return .countryName(decodeCString(frame.payload))
        case .sentPaperType:
            return frame.payload.first.map { .paperType($0) }
                ?? .unknown(command: frame.command, payload: frame.payload)
        case .sentMaxGapLength:
            // P1 firmware (0x3c9c -> 0x7922) truncates its internal 32-bit step count (default 0x0270 = 624)
            // to the low byte (0x70 = 112) instead of dividing back to mm.
            return frame.payload.first.map { .maxGapLength($0) }
                ?? .unknown(command: frame.command, payload: frame.payload)
        case .sentFactoryStatus:
            return frame.payload.first.map { .factoryStatus($0) }
                ?? .unknown(command: frame.command, payload: frame.payload)
        case .sentPowerDownTime:
            guard let seconds = frame.payload.readUInt16LE() else {
                return .unknown(command: frame.command, payload: frame.payload)
            }
            return .powerDownTime(seconds: seconds)
        case .sentHeatDensity:
            return frame.payload.first.map { .heatDensity($0) }
                ?? .unknown(command: frame.command, payload: frame.payload)
        case .getPrintedLineNum, .getPrinterIdleStatus:
            // These two commands share the same cmd byte in firmware; return as-is.
            return .rawResponse(command, frame.payload)
        default:
            if command.isResponse {
                return .rawResponse(command, frame.payload)
            }
            return .acknowledgment(command)
        }
    }

    private static func decodeCString(_ data: Data) -> String {
        let prefix = data.prefix { $0 != 0 }
        return String(data: prefix, encoding: .utf8) ?? ""
    }
}
