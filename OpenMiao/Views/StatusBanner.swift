//
//  StatusBanner.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/26.
//

import SwiftUI
import PaperangKit

// Floating status bar at the top of the print pages.
struct StatusBanner: View {
    enum Status {
        case disconnected
        case paperOut
        case coverOpen
        case tooCold
        case overheated

        var icon: String {
            switch self {
            case .disconnected: "antenna.radiowaves.left.and.right.slash"
            case .paperOut:     "doc.text"
            case .coverOpen:    "exclamationmark.triangle.fill"
            case .tooCold:      "thermometer.snowflake"
            case .overheated:   "thermometer.high"
            }
        }

        var message: LocalizedStringKey {
            switch self {
            case .disconnected: "Printer not connected"
            case .paperOut:     "Printer is out of paper"
            case .coverOpen:    "Printer cover is open"
            case .tooCold:      "Printer is too cold to print"
            case .overheated:   "Printer is overheated; waiting to cool down"
            }
        }

        var color: Color {
            switch self {
            case .disconnected:                     .gray
            case .paperOut, .coverOpen, .tooCold:   .yellow
            case .overheated:                       .red
            }
        }
    }

    let status: Status

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: status.icon)
            Text(status.message)
                .font(.callout)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .background {
            Capsule()
                .foregroundStyle(status.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    // Only one banner shown per slot; priority is disconnected > cover open > paper out > too cold > overheated.
    static func current(for bluetooth: BluetoothManager) -> Status? {
        if bluetooth.state != .ready              { return .disconnected }
        if bluetooth.lastStatus?.coverOpen == true { return .coverOpen }
        if bluetooth.lastStatus?.paperOut == true { return .paperOut }
        if bluetooth.lastStatus?.tooCold == true  { return .tooCold }
        if bluetooth.printController.isOverheated { return .overheated }
        return nil
    }
}

private struct PrinterStatusBannerModifier: ViewModifier {
    @Environment(BluetoothManager.self) private var bluetooth

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let status = StatusBanner.current(for: bluetooth) {
                StatusBanner(status: status)
            }
        }
    }
}

extension View {
    func printerStatusBanner() -> some View {
        modifier(PrinterStatusBannerModifier())
    }
}
