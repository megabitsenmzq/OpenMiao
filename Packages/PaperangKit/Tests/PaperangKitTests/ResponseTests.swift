import Foundation
import Testing
@testable import PaperangKit

@Suite struct ResponseTests {
    @Test func temperature_extractsFirstByteAsCelsius() {
        let frame = Frame.pack(
            command: .sentTemp,
            payload: Data([45]),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(frame)[0]) == .temperature(celsius: 45))
    }

    @Test func battery_extractsFirstByteAsLevel() {
        let frame = Frame.pack(
            command: .sentBatStatus,
            payload: Data([0x55]),
            seed: Frame.negotiatedSeed
        )
        let response = Response.interpret(Frame.parse(frame)[0])
        #expect(response == .battery(level: 0x55))
    }

    @Test func status_bothFlagsSet() {
        let frame = Frame.pack(
            command: .sentStatus,
            payload: Data([0x11, 0x00]),  // bit 0 (paper out) + bit 4 (cover open)
            seed: Frame.negotiatedSeed
        )
        guard case .status(let status) = Response.interpret(Frame.parse(frame)[0]) else {
            Issue.record("status case expected")
            return
        }
        #expect(status.raw == 0x0011)
        #expect(status.coverOpen)
        #expect(status.paperOut)
        #expect(status.hasError)
    }

    @Test func status_allBitDefinitions() {
        // Complete bit definitions taken from the official APK at i/v1.java:3312-3364.
        let cases: [(UInt8, KeyPath<Response.Status, Bool>, String)] = [
            (0x01, \.paperOut, "paperOut"),
            (0x02, \.overHeat, "overHeat"),
            (0x04, \.tooCold, "tooCold"),
            (0x08, \.lowBattery, "lowBattery"),
            (0x10, \.coverOpen, "coverOpen"),
            (0x20, \.almostPowerOff, "almostPowerOff"),
        ]
        for (bit, keyPath, label) in cases {
            let frame = Frame.pack(
                command: .sentStatus,
                payload: Data([bit, 0x00]),
                seed: Frame.negotiatedSeed
            )
            guard case .status(let s) = Response.interpret(Frame.parse(frame)[0]) else {
                Issue.record("\(label): status case expected"); continue
            }
            #expect(s[keyPath: keyPath], "\(label) should be set when raw=\(bit)")
        }
    }

    @Test func status_clean() {
        let frame = Frame.pack(
            command: .sentStatus,
            payload: Data([0x00, 0x00]),
            seed: Frame.negotiatedSeed
        )
        guard case .status(let status) = Response.interpret(Frame.parse(frame)[0]) else {
            Issue.record("status case expected")
            return
        }
        #expect(!status.coverOpen)
        #expect(!status.paperOut)
        #expect(!status.hasError)
    }

    @Test func serialNumber_decodesUTF8() {
        let serial = "ABC1234567"
        let frame = Frame.pack(
            command: .sentSn,
            payload: Data(serial.utf8),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(frame)[0]) == .serialNumber(serial))
    }

    @Test func firmwareVersion_decodesReversedTriplet() {
        let frame = Frame.pack(
            command: .sentVersion,
            payload: Data([0x07, 0x02, 0x01]),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(frame)[0]) == .firmwareVersion("1.2.7"))
    }

    @Test func boardVersion_decodesEmptyAndCString() {
        let empty = Frame.pack(
            command: .sentBoardVersion,
            payload: Data(),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(empty)[0]) == .boardVersion(""))

        let populated = Frame.pack(
            command: .sentBoardVersion,
            payload: Data("V1.2".utf8),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(populated)[0]) == .boardVersion("V1.2"))
    }

    @Test func hardwareInfo_decodesEnumsAndHandlesShortPayload() {
        let zeroFrame = Frame.pack(
            command: .sentHwInfo,
            payload: Data([0x00, 0x00, 0x00]),
            seed: Frame.negotiatedSeed
        )
        guard case .hardwareInfo(let zeroInfo) = Response.interpret(Frame.parse(zeroFrame)[0]) else {
            Issue.record("hardwareInfo case expected")
            return
        }
        #expect(zeroInfo.btModelName == "I482/default")
        #expect(zeroInfo.tphModel == 0)
        #expect(zeroInfo.batteryModelName == nil)

        let ycFrame = Frame.pack(
            command: .sentHwInfo,
            payload: Data([0x02, 0x00, 0x01]),
            seed: Frame.negotiatedSeed
        )
        guard case .hardwareInfo(let ycInfo) = Response.interpret(Frame.parse(ycFrame)[0]) else {
            Issue.record("hardwareInfo case expected")
            return
        }
        #expect(ycInfo.btModelName == "YC1021")
        #expect(ycInfo.batteryModelName == "CPM995")

        let i484Frame = Frame.pack(
            command: .sentHwInfo,
            payload: Data([0x03, 0x00, 0x02]),
            seed: Frame.negotiatedSeed
        )
        guard case .hardwareInfo(let i484Info) = Response.interpret(Frame.parse(i484Frame)[0]) else {
            Issue.record("hardwareInfo case expected")
            return
        }
        #expect(i484Info.btModelName == "I484")
        #expect(i484Info.batteryModelName == "PLM653448")

        let shortPayload = Data([0x01, 0x02])
        let shortFrame = Frame.pack(
            command: .sentHwInfo,
            payload: shortPayload,
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(shortFrame)[0]) == .rawResponse(.sentHwInfo, shortPayload))
    }

    @Test func countryName_truncatesAtFirstNullByte() {
        let p1LogPayload = Data([
            0x00, 0x8e, 0xb4, 0xb7, 0x2b, 0xb3, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0xff, 0x87, 0x00, 0x00,
        ])
        let emptyFrame = Frame.pack(
            command: .sentCountryName,
            payload: p1LogPayload,
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(emptyFrame)[0]) == .countryName(""))

        let cnFrame = Frame.pack(
            command: .sentCountryName,
            payload: Data([0x43, 0x4e, 0x00, 0xff, 0x87, 0x12]),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(cnFrame)[0]) == .countryName("CN"))
    }

    @Test func paperType_extractsFirstByte() {
        let frame = Frame.pack(
            command: .sentPaperType,
            payload: Data([0x00]),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(frame)[0]) == .paperType(0))
    }

    @Test func maxGapLength_extractsFirstByte() {
        let frame = Frame.pack(
            command: .sentMaxGapLength,
            payload: Data([0x70]),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(frame)[0]) == .maxGapLength(0x70))
    }

    @Test func factoryStatus_extractsFirstByte() {
        let frame = Frame.pack(
            command: .sentFactoryStatus,
            payload: Data([0xff]),
            seed: Frame.negotiatedSeed
        )
        #expect(Response.interpret(Frame.parse(frame)[0]) == .factoryStatus(0xff))
    }

    @Test func requestCommandEcho_returnsAcknowledgment() {
        // The device echoes the request cmd byte verbatim for setCrcKey / printTestPage / getBatStatus / etc.
        for cmd: CommandByte in [.setCrcKey, .printTestPage, .getBatStatus, .feedLine] {
            let frame = Frame.pack(command: cmd, payload: Data(), seed: Frame.negotiatedSeed)
            #expect(Response.interpret(Frame.parse(frame)[0]) == .acknowledgment(cmd))
        }
    }

    @Test func isResponse_correctlyClassifiesEachCommand() {
        #expect(CommandByte.sentBatStatus.isResponse)
        #expect(CommandByte.sentSn.isResponse)
        #expect(CommandByte.sentModelVersion.isResponse)
        #expect(!CommandByte.getBatStatus.isResponse)
        #expect(!CommandByte.setCrcKey.isResponse)
        #expect(!CommandByte.printTestPage.isResponse)
    }

    @Test func unknownCommand_returnsUnknownCase() {
        // Feed a cmd byte that RawBT also doesn't recognize (e.g., 99).
        var bytes = Data([0x02, 99, 0x00, 0x00, 0x00])  // cmd=99, len=0.
        let crc = CRC32.compute(Data(), seed: Frame.negotiatedSeed)
        bytes.append(UInt8(truncatingIfNeeded: crc))
        bytes.append(UInt8(truncatingIfNeeded: crc >> 8))
        bytes.append(UInt8(truncatingIfNeeded: crc >> 16))
        bytes.append(UInt8(truncatingIfNeeded: crc >> 24))
        bytes.append(0x03)
        let response = Response.interpret(Frame.parse(bytes)[0])
        guard case .unknown(let command, let payload) = response else {
            Issue.record("unknown case expected")
            return
        }
        #expect(command == 99)
        #expect(payload.isEmpty)
    }
}
