//
//  MainMenuView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

struct MainMenuView: View {
    @Environment(BluetoothManager.self) private var bluetooth

    let onImageSelected: (CGImage) -> Void
    let onTextSelected: () -> Void
    let onSettingsSelected: () -> Void

    #if os(iOS)
    @State private var photoItem: PhotosPickerItem?
    #else
    @State private var showImporter = false
    #endif

    private var isPrinterReady: Bool {
        if case .ready = bluetooth.state { return true }
        return false
    }

    var body: some View {
        List {
            Section {
                #if os(iOS)
                PhotosPicker(selection: $photoItem, matching: .images) {
                    menuRow(systemImage: "photo", title: "Print Image", subtitle: "Choose an image to print")
                }
                .onChange(of: photoItem) { _, item in
                    guard let item else { return }
                    Task { await loadFromPhotosPicker(item) }
                }
                .buttonStyle(.plain)
                #else
                Button {
                    showImporter = true
                } label: {
                    menuRow(systemImage: "photo", title: "Print Image", subtitle: "Choose an image to print")
                }
                .buttonStyle(.plain)
                .fileImporter(
                    isPresented: $showImporter,
                    allowedContentTypes: [.image],
                    onCompletion: handlePickedFile
                )
                #endif

                Button {
                    onTextSelected()
                } label: {
                    menuRow(systemImage: "text.alignleft", title: "Print Text", subtitle: "Type text to print")
                }
                .buttonStyle(.plain)
            }

            Section {
                Button {
                    onSettingsSelected()
                } label: {
                    menuRow(
                        systemImage: "gearshape",
                        title: "Settings",
                        subtitle: isPrinterReady ? "Adjust printer parameters" : "Connect printer first"
                    )
                }
                .buttonStyle(.plain)
                .disabled(!isPrinterReady)
                .opacity(isPrinterReady ? 1.0 : 0.5)
            }
        }
    }

    private func menuRow(
        systemImage: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey
    ) -> some View {
        HStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }

    #if os(iOS)
    private func loadFromPhotosPicker(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        guard let img = ImageLoader.decode(from: data) else { return }
        await MainActor.run {
            photoItem = nil
            onImageSelected(img)
        }
    }
    #else
    private func handlePickedFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result,
              let img = ImageLoader.decode(fromSecurityScopedURL: url) else { return }
        onImageSelected(img)
    }
    #endif
}
