//
//  BLELogStore.swift
//  OpenMiao
//
//  Created by megabits on 2026/12/29.
//

import Foundation
import Observation
import OSLog

private let bleLogger = Logger(subsystem: "io.megabits.openmiao", category: "ble")

@Observable
@MainActor
final class BLELogStore {
    struct Entry: Identifiable, Equatable, Sendable {
        let id: UUID
        let timestamp: Date
        let message: String
        let payload: Data?
        var count: Int = 1

        init(
            id: UUID = UUID(),
            timestamp: Date = Date(),
            message: String,
            payload: Data? = nil,
            count: Int = 1
        ) {
            self.id = id
            self.timestamp = timestamp
            self.message = message
            self.payload = payload
            self.count = count
        }
    }

    private static let maxEntries = 5000

    private(set) var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }

    func append(_ message: String, payload: Data? = nil) {
        if let payload {
            let hex = payload.map { String(format: "%02X", $0) }.joined(separator: " ")
            bleLogger.info("\(message, privacy: .public) | \(hex, privacy: .public)")
        } else {
            bleLogger.info("\(message, privacy: .public)")
        }

        // Collapse identical consecutive entries to avoid log flooding.
        if let last = entries.last, last.message == message, last.payload == payload {
            entries[entries.count - 1].count += 1
        } else {
            entries.append(Entry(message: message, payload: payload))
        }

        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    // Printing one image produces dozens of printData frames, each with ~1.5 KB of hex
    // payload. Copying all of them expanded is too noisy to read, so for those entries we
    // keep only the header line and collapse the hex to "...".
    func formattedForClipboard() -> String {
        entries.map { entry -> String in
            let label = entry.count > 1 ? "\(entry.message) ×\(entry.count)" : entry.message
            guard let payload = entry.payload else { return label }
            if entry.message.contains("printData") {
                return "\(label)\n  ..."
            }
            return "\(label)\n  \(Self.hexDump(payload))"
        }.joined(separator: "\n")
    }

    // 16 bytes per line with an offset column, for easy correlation against protocol byte positions.
    static func hexDump(_ data: Data) -> String {
        guard !data.isEmpty else { return String(localized: "(empty)") }
        var lines: [String] = []
        var i = 0
        while i < data.count {
            let end = min(i + 16, data.count)
            let chunk = data[i..<end]
            let offset = String(format: "%04x", i)
            let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            lines.append("\(offset)  \(hex)")
            i = end
        }
        return lines.joined(separator: "\n")
    }

    // "0015832bfa1e" -> "00:15:83:2b:fa:1e".
    static func formatMac(_ hex: String) -> String {
        guard hex.count == 12 else { return hex }
        return stride(from: 0, to: 12, by: 2).map { i in
            let start = hex.index(hex.startIndex, offsetBy: i)
            let end = hex.index(start, offsetBy: 2)
            return String(hex[start..<end])
        }.joined(separator: ":")
    }

    // If the payload looks like ASCII (carries string info), append it after the title for readability.
    static func asciiHint(_ data: Data) -> String {
        guard data.count >= 2,
              let s = String(data: data, encoding: .utf8),
              s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7f })
        else { return "" }
        return "  \"\(s)\""
    }
}
