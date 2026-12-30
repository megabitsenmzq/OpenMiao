//
//  SettingsView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import PaperangKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(BluetoothManager.self) private var bluetooth
    @Environment(\.dismiss) private var dismiss

    // Trailing feed distance after a print (mm).
    @AppStorage(AppSettings.Key.feedDistanceMm) private var feedDistanceMm: Int = 15
    // Whether to emit the hex payload of printData frames in the log.
    @AppStorage(AppSettings.Key.verboseLogging) private var verboseLogging: Bool = false

    @State private var showingFirmwareImporter = false
    @State private var pendingFirmware: (name: String, image: P1FirmwareImage)?
    @State private var firmwareErrorMessage: String?

    var body: some View {
        @Bindable var bluetooth = bluetooth

        List {
            Section {
                if bluetooth.powerDownTimeSeconds == nil {
                    loadingRow
                } else {
                    Picker("Auto-Off Time", selection: $bluetooth.selectedPowerDownMinutes) {
                        ForEach(BluetoothManager.availablePowerDownMinutes, id: \.self) { m in
                            if m == 0 {
                                Text("Never").tag(m)
                            } else {
                                Text("\(m) minutes").tag(m)
                            }
                        }
                    }
                }
            } header: {
                Text("Power")
            } footer: {
                Text("Printer auto-powers off after idling for the set time.")
            }

            Section {
                if bluetooth.heatDensity == nil {
                    loadingRow
                } else {
                    Picker("Print Density", selection: $bluetooth.selectedHeatDensity) {
                        ForEach(BluetoothManager.availableHeatDensities, id: \.self) { d in
                            Text(verbatim: "\(d)").tag(d)
                        }
                    }
                }

                HStack {
                    Text("Trailing Feed")
                    Spacer()
                    TextField("Distance", value: $feedDistanceMm, format: .number)
                        .multilineTextAlignment(.trailing)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .frame(width: 80)
                    Text(verbatim: "mm").foregroundStyle(.secondary)
                }
            } header: {
                Text("Print")
            } footer: {
                Text("Trailing feed defaults to \(bluetooth.connectedModel.defaultFeedDistanceMm) mm (\(bluetooth.connectedModel.displayName) actual \(bluetooth.connectedModel.defaultFeedLines) steps = mm × \(bluetooth.connectedModel.feedDotsPerMm)).")
            }

            Section {
                Button {
                    bluetooth.printTestPage()
                } label: {
                    Label("Print Test Page", systemImage: "doc.text.image")
                }
                .disabled(!bluetooth.canStartPrint)
                Button {
                    // mm → step conversion and LE payload packing live in PaperangKit; the UI only passes mm.
                    bluetooth.feedPaper(distanceMm: feedDistanceMm)
                } label: {
                    Label("Feed paper \(feedDistanceMm) mm", systemImage: "arrow.up.to.line")
                }
            }

            if bluetooth.connectedModel == .p1 || bluetooth.firmwareController.state != .idle {
                Section {
                    if let version = bluetooth.firmwareVersion {
                        LabeledContent("Version", value: "v\(version)")
                    } else if bluetooth.state == .ready {
                        LabeledContent("Version") { loadingRow }
                    }

                    switch bluetooth.firmwareController.state {
                    case .idle:
                        EmptyView()
                    case .uploading(let sent, let total):
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: Double(sent), total: Double(total))
                            Text("Uploading firmware \(sent)/\(total)…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .rebooting:
                        Label("Upload complete. Printer is rebooting to apply firmware…", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }

                    Button {
                        showingFirmwareImporter = true
                    } label: {
                        Label("Update Firmware…", systemImage: "arrow.down.doc")
                    }
                    .disabled(
                        bluetooth.state != .ready
                        || bluetooth.isPrinting
                        || bluetooth.firmwareController.isUpdating
                    )
                } header: {
                    Text("Firmware")
                } footer: {
                    Text("Select a validated Paperang P1 firmware .bin file to flash over BLE. Do not power off the printer during upload.")
                }
            }

            Section {
                Toggle("Verbose Logging (include frame hex)", isOn: $verboseLogging)
            } header: {
                Text("Debug")
            } footer: {
                Text("When enabled, printData frames in the log can be expanded to view their hex contents, which helps when debugging protocol misalignment. However, keeping LogView in the foreground while printing a long image slows BLE by roughly 1×. Leave it off by default and only turn it on when investigating an issue.")
            }
        }
        .navigationTitle("Settings")
        .inlineNavigationTitle()
        .onAppear {
            bluetooth.clearPowerDownTimeCache()
            bluetooth.clearHeatDensityCache()
            bluetooth.clearFirmwareVersionCache()
            bluetooth.queryPowerDownTime()
            bluetooth.queryHeatDensity()
            if bluetooth.connectedModel == .p1 {
                bluetooth.queryFirmwareVersion()
            }
        }
        .onChange(of: bluetooth.connectedModel) { _, newModel in
            if newModel == .p1 && bluetooth.firmwareVersion == nil && bluetooth.state == .ready {
                bluetooth.queryFirmwareVersion()
            }
        }
        .onChange(of: feedDistanceMm) { _, newValue in
            let range = AppSettings.allowedFeedDistanceRange
            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
            if clamped != newValue { feedDistanceMm = clamped }
        }
        .onChange(of: bluetooth.state) { _, newState in
            // Disconnect while on the settings page → dismiss, avoid tweaking against a dead connection.
            // Keep open while firmware OTA status/reboot feedback is displayed.
            if newState != .ready && bluetooth.firmwareController.state == .idle {
                dismiss()
            } else if newState == .ready && bluetooth.firmwareController.state == .rebooting {
                bluetooth.firmwareController.clearStatus()
                bluetooth.clearFirmwareVersionCache()
                bluetooth.queryFirmwareVersion()
            }
        }
        .onDisappear {
            bluetooth.firmwareController.clearStatus()
        }
        .fileImporter(
            isPresented: $showingFirmwareImporter,
            allowedContentTypes: [.data]
        ) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    let image = try P1FirmwareImage(validating: data)
                    pendingFirmware = (url.lastPathComponent, image)
                } catch {
                    firmwareErrorMessage = localizedFirmwareError(error)
                }
            case .failure(let error):
                firmwareErrorMessage = error.localizedDescription
            }
        }
        .alert(
            "Flash Firmware?",
            isPresented: Binding(
                get: { pendingFirmware != nil },
                set: { if !$0 { pendingFirmware = nil } }
            ),
            presenting: pendingFirmware
        ) { pending in
            Button("Cancel", role: .cancel) {}
            Button("Flash", role: .destructive) {
                bluetooth.startFirmwareUpdate(image: pending.image)
            }
        } message: { pending in
            let crcHex = String(format: "%08X", pending.image.crc32)
            if let version = pending.image.embeddedVersion {
                Text("\(pending.name)\nSize: \(pending.image.data.count) bytes\nCRC32: 0x\(crcHex)\nVersion: v\(version)\n\nDo not power off the printer during upload.")
            } else {
                Text("\(pending.name)\nSize: \(pending.image.data.count) bytes\nCRC32: 0x\(crcHex)\n\nDo not power off the printer during upload.")
            }
        }
        .alert(
            "Invalid Firmware",
            isPresented: Binding(
                get: { firmwareErrorMessage != nil },
                set: { if !$0 { firmwareErrorMessage = nil } }
            ),
            presenting: firmwareErrorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var loadingRow: some View {
        HStack {
            ProgressView().controlSize(.small)
            Text("Loading…").foregroundStyle(.secondary)
        }
    }

    private func localizedFirmwareError(_ error: Error) -> String {
        guard let validationError = error as? P1FirmwareImage.ValidationError else {
            return error.localizedDescription
        }
        switch validationError {
        case .tooSmall(let count):
            return String(localized: "Firmware file is too small (\(count) bytes).")
        case .tooLarge(let count):
            return String(localized: "Firmware file exceeds maximum P1 size (\(count) > \(P1FirmwareImage.maxLength) bytes).")
        case .invalidMagic(let magic):
            let actualHex = String(format: "%08X", magic)
            let expectedHex = String(format: "%08X", P1FirmwareImage.expectedMagic)
            return String(localized: "Invalid firmware magic (0x\(actualHex), expected 0x\(expectedHex)).")
        case .lengthMismatch(let declared, let actual):
            return String(localized: "Firmware length mismatch (header declares \(Int(declared)) bytes, file has \(actual) bytes).")
        case .crcMismatch(let expected, let actual):
            let expectedHex = String(format: "%08X", expected)
            let actualHex = String(format: "%08X", actual)
            return String(localized: "Firmware CRC32 mismatch (expected 0x\(expectedHex), computed 0x\(actualHex)).")
        }
    }
}
