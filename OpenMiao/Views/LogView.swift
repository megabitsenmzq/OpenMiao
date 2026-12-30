//
//  LogView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct LogView: View {
    @Environment(BluetoothManager.self) private var bluetooth
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if bluetooth.logStore.isEmpty {
                    ContentUnavailableView(
                        "No Logs",
                        systemImage: "list.bullet.rectangle"
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(bluetooth.logStore.entries.reversed()) { entry in
                                LogRow(entry: entry)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Logs")
            .inlineNavigationTitle()
            .toolbar {
                // On macOS, putting multiple ToolbarItems at the same placement hides one of
                // them, so combine into a single item with an HStack.
                ToolbarItem(placement: .sheetLeading) {
                    HStack(spacing: 8) {
                        Button("Probe") { bluetooth.runProbe() }
                            .disabled(bluetooth.state != .ready)
                        Button("Copy") { copyLog() }
                            .disabled(bluetooth.logStore.isEmpty)
                    }
                }
                ToolbarItem(placement: .sheetClose) {
                    Button("Close") { dismiss() }
                }
            }
        }
        #if os(macOS)
        // macOS sheet sizes to the content's intrinsic size; ScrollView has no intrinsic size and
        // would collapse to minimum without an explicit frame.
        .frame(minWidth: 480, minHeight: 500)
        #endif
    }

    private func copyLog() {
        let text = bluetooth.logStore.formattedForClipboard()
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

private struct LogRow: View {
    let entry: BLELogStore.Entry
    @State private var isExpanded = false

    private var label: String {
        entry.count > 1 ? "\(entry.message) ×\(entry.count)" : entry.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let payload = entry.payload {
                DisclosureGroup(isExpanded: $isExpanded) {
                    Text(BLELogStore.hexDump(payload))
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                } label: {
                    Text(label)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                }
                .tint(.primary)
            } else {
                Text(label)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
    }
}
