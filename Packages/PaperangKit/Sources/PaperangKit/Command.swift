import Foundation

// Command bytes accepted by Paperang printers. `get*` are outbound commands;
// `sent*` are inbound responses.
public enum CommandByte: UInt8, Sendable, CaseIterable {
    case printData = 0
    case printDataCompress = 1
    case firmwareData = 2
    case usbUpdateFirmware = 3
    case getVersion = 4
    case sentVersion = 5
    case getModel = 6
    case sentModel = 7
    case getBtMac = 8
    case sentBtMac = 9
    case getSn = 10
    case sentSn = 11
    case getStatus = 12
    case sentStatus = 13
    case getVoltage = 14
    case sentVoltage = 15
    case getBatStatus = 16
    case sentBatStatus = 17
    case getTemp = 18
    case sentTemp = 19
    case setFactoryStatus = 20
    case getFactoryStatus = 21
    case sentFactoryStatus = 22
    case sentBtStatus = 23
    case setCrcKey = 24
    case setHeatDensity = 25
    case feedLine = 26
    case printTestPage = 27
    case getHeatDensity = 28
    case sentHeatDensity = 29
    case setPowerDownTime = 30
    case getPowerDownTime = 31
    case sentPowerDownTime = 32
    case feedToHeadLine = 33
    case printDefaultPara = 34
    case getBoardVersion = 35
    case sentBoardVersion = 36
    case getHwInfo = 37
    case sentHwInfo = 38
    case setMaxGapLength = 39
    case getMaxGapLength = 40
    case sentMaxGapLength = 41
    case getPaperType = 42
    case sentPaperType = 43
    case setPaperType = 44
    case getCountryName = 45
    case sentCountryName = 46
    case disconnectBtCmd = 47
    case getModelVersion = 48
    case sentModelVersion = 49
    case printerBluetoothFirmwareUpdate = 50
    case printerUSBFirmwareUpdate = 51
    case getPrintedLineNum = 52
    case sentPrintedLineNum = 53
    case getPrinterIdleStatus = 54
    case sentPrinterIdleStatus = 55

    public var isResponse: Bool {
        switch self {
        case .sentVersion, .sentModel, .sentBtMac, .sentSn, .sentStatus,
             .sentVoltage, .sentBatStatus, .sentTemp, .sentFactoryStatus,
             .sentBtStatus, .sentHeatDensity, .sentPowerDownTime,
             .sentBoardVersion, .sentHwInfo, .sentMaxGapLength,
             .sentPaperType, .sentCountryName, .sentModelVersion,
             .sentPrintedLineNum, .sentPrinterIdleStatus:
            return true
        default:
            return false
        }
    }
}
