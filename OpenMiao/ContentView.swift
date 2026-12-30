//
//  ContentView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import CoreGraphics
import Foundation
import SwiftUI

struct ContentView: View {
    @State private var bluetooth = BluetoothManager()
    @State private var showLog = false
    @State private var showConnect = false
    @State private var imagePreviewRoute: ImageRoute?
    @State private var showTextInput = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            MainMenuView(
                onImageSelected: { image in
                    imagePreviewRoute = ImageRoute(image: image)
                },
                onTextSelected: { showTextInput = true },
                onSettingsSelected: { showSettings = true }
            )
            .navigationTitle("OpenMiao")
            .toolbar {
                ToolbarItem(placement: .appLeading) {
                    Button {
                        showLog = true
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                    }
                    .accessibilityLabel("Logs")
                }
                ToolbarItem(placement: .appTrailing) {
                    Button {
                        showConnect = true
                    } label: {
                        PrinterStatusIcon(state: bluetooth.state)
                    }
                    .accessibilityLabel("Printer")
                }
            }
            .navigationDestination(item: $imagePreviewRoute) { route in
                PrintImageView(image: route.image)
            }
            .navigationDestination(isPresented: $showTextInput) {
                PrintTextView()
            }
            .navigationDestination(isPresented: $showSettings) {
                SettingsView()
            }
        }
        .environment(bluetooth)
        .task { bluetooth.startAutoConnect() }
        .onOpenURL(perform: handleOpenURL)
        .sheet(isPresented: $showLog) {
            LogView().environment(bluetooth)
        }
        .sheet(isPresented: $showConnect) {
            ConnectPrinterView().environment(bluetooth)
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard let image = ImageLoader.decode(fromSecurityScopedURL: url, requireImageType: true) else {
            return
        }
        imagePreviewRoute = ImageRoute(image: image)
    }
}

// Wraps a selected CGImage in a Hashable wrapper so navigationDestination(item:) can push.
struct ImageRoute: Identifiable, Hashable {
    let id = UUID()
    let image: CGImage

    static func == (lhs: ImageRoute, rhs: ImageRoute) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// Printer icon with a connection-status indicator dot at the top-right.
struct PrinterStatusIcon: View {
    let state: BluetoothManager.ConnectionState

    private var connected: Bool {
        if case .ready = state { return true }
        return false
    }

    var body: some View {
        Image(systemName: "printer")
            .overlay(alignment: .topTrailing) {
                Circle()
                    .fill(connected ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(.background, lineWidth: 1))
                    .offset(x: 2, y: -2)
            }
    }
}

#Preview {
    ContentView()
}
