//
//  ConnectPrinterView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import PaperangKit
import SwiftUI

struct ConnectPrinterView: View {
    @Environment(BluetoothManager.self) private var bluetooth
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                statusSection

                if bluetooth.state == .ready {
                    if let device = bluetooth.connectedDevice {
                        connectedDeviceSection(device)
                    }
                    Section {
                        Button("Disconnect", role: .destructive) {
                            bluetooth.disconnect()
                        }
                    }
                } else {
                    scanSection
                    if !bluetooth.devices.isEmpty {
                        deviceListSection
                    }
                }
            }
            .navigationTitle("Printer")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .sheetClose) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { refreshDeviceInfo() }
            .onChange(of: bluetooth.state) { _, new in
                if new == .ready { refreshDeviceInfo() }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 500)
        #endif
    }

    private func refreshDeviceInfo() {
        guard bluetooth.state == .ready else { return }
        bluetooth.queryBattery()
        bluetooth.queryStatus()
    }

    private var statusSection: some View {
        Section("Status") {
            LabeledContent("Connection") { Text(stateLabel) }
            if let battery = bluetooth.battery {
                LabeledContent("Battery", value: "\(battery)%")
            }
            if let status = bluetooth.lastStatus {
                LabeledContent("Status") {
                    Text(statusFlagsLabel(status))
                        .foregroundStyle(status.hasError ? .red : .secondary)
                }
            }
        }
    }

    private var scanSection: some View {
        Section {
            switch bluetooth.state {
            case .idle:
                Button {
                    bluetooth.startScan()
                } label: {
                    Label("Scan for Printer", systemImage: "antenna.radiowaves.left.and.right")
                }
            case .scanning:
                Button {
                    bluetooth.stopScan()
                } label: {
                    Label("Stop Scanning", systemImage: "stop.circle")
                }
            case .connecting:
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Connecting…").foregroundStyle(.secondary)
                }
            case .poweredOff:
                Text("Please turn on Bluetooth").foregroundStyle(.secondary)
            case .unauthorized:
                Text("Please allow OpenMiao to use Bluetooth in System Settings").foregroundStyle(.orange)
            case .unsupported:
                Text("This device doesn't support Bluetooth").foregroundStyle(.red)
            case .error(let msg):
                VStack(alignment: .leading) {
                    Text("Error: \(msg)").foregroundStyle(.red)
                    Button("Reset") { bluetooth.resetError() }
                }
            case .ready:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func connectedDeviceSection(_ device: BluetoothManager.DiscoveredDevice) -> some View {
        Section("Current Device") {
            VStack(alignment: .leading, spacing: 4) {
                Text(device.name).font(.body)
                Text(device.id.uuidString)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }
    }

    private var deviceListSection: some View {
        Section("Discovered Devices") {
            ForEach(bluetooth.devices) { device in
                Button {
                    bluetooth.connect(device)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).foregroundStyle(.primary)
                            Text(device.id.uuidString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: "\(device.rssi) dBm")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var stateLabel: LocalizedStringKey {
        switch bluetooth.state {
        case .poweredOff: "Bluetooth Off"
        case .unauthorized: "Unauthorized"
        case .unsupported: "Unsupported"
        case .idle: "Not Connected"
        case .scanning: "Scanning"
        case .connecting: "Connecting…"
        case .ready: "Connected"
        case .error(let msg): "Error: \(msg)"
        }
    }

    private func statusFlagsLabel(_ s: Response.Status) -> String {
        var flags: [String] = []
        if s.paperOut       { flags.append(String(localized: "Paper Out")) }
        if s.overHeat       { flags.append(String(localized: "Overheated")) }
        if s.tooCold        { flags.append(String(localized: "Too Cold")) }
        if s.lowBattery     { flags.append(String(localized: "Low Battery")) }
        if s.coverOpen      { flags.append(String(localized: "Cover Open")) }
        if s.almostPowerOff { flags.append(String(localized: "Powering Off Soon")) }
        return flags.isEmpty ? String(localized: "Normal") : flags.joined(separator: " / ")
    }
}
