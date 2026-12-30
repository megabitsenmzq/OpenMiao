//
//  PrintActionButton.swift
//  OpenMiao
//
//  Created by megabits on 2026/12/29.
//

import SwiftUI

struct PrintActionButton: View {
    @Environment(BluetoothManager.self) private var bluetooth

    let title: LocalizedStringKey
    let systemImage: String
    let isDisabled: Bool
    let onPrint: () -> Void
    let onConnectRequired: () -> Void

    var body: some View {
        if bluetooth.isPrinting {
            Button(action: { bluetooth.cancelPrint() }) {
                Label(cancelButtonLabel, systemImage: "stop.circle.fill")
            }
            .buttonStyle(PrintProgressButtonStyle(progress: bluetooth.printProgress, tint: .red))
        } else {
            Button(action: handleTap) {
                Label(title, systemImage: systemImage)
            }
            .buttonStyle(PrintProgressButtonStyle())
            // Disable when the caller requests it, or when connected but unable to print
            // (e.g., out of paper / cover open / too cold). Keep tappable when disconnected
            // so the user can open the connect sheet.
            .disabled(isDisabled || (bluetooth.state == .ready && !bluetooth.canStartPrint))
        }
    }

    private var cancelButtonLabel: LocalizedStringKey {
        if bluetooth.totalPrintFrames > 0 {
            let pct = bluetooth.printProgress.formatted(.percent.precision(.fractionLength(0)))
            return "Printing \(pct)"
        }
        return "Printing (preparing)"
    }

    private func handleTap() {
        if case .ready = bluetooth.state {
            onPrint()
        } else {
            onConnectRequired()
        }
    }
}
