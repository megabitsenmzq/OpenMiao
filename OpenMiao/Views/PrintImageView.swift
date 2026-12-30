//
//  PrintImageView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import CoreGraphics
import PaperangKit
import SwiftUI

struct PrintImageView: View {
    @Environment(BluetoothManager.self) private var bluetooth
    let image: CGImage

    @State private var dithering: DitheringMode = .atkinson
    @State private var contrast: Double = 1.0
    @State private var rotation: Int = 0  // 0/90/180/270, clockwise
    @State private var previewImage: CGImage?
    @State private var previewDebounceTask: Task<Void, Never>?
    @State private var showConnect = false
    @State private var isGeneratingPreview = false

    enum DitheringMode: String, CaseIterable, Identifiable {
        case atkinson = "Atkinson"
        case floydSteinberg = "Floyd-Steinberg"
        case threshold = "Threshold"

        var id: String { rawValue }

        var kit: ImagePipeline.Dithering {
            switch self {
            case .atkinson: .atkinson
            case .floydSteinberg: .floydSteinberg
            case .threshold: .threshold(127)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            previewArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            controlBar
        }
        .printerStatusBanner()
        .navigationTitle("Adjust Preview")
        .inlineNavigationTitle()
        .onAppear { schedulePreview() }
        .onDisappear {
            previewDebounceTask?.cancel()
            previewDebounceTask = nil
        }
        .onChange(of: dithering) { _, _ in schedulePreview() }
        .onChange(of: contrast) { _, _ in schedulePreview() }
        .onChange(of: rotation) { _, _ in schedulePreview() }
        // When the connected model changes (initial connect / switching models), recompute
        // the preview so its width matches the actual print width.
        .onChange(of: bluetooth.connectedModel) { _, _ in schedulePreview() }
        .sheet(isPresented: $showConnect) {
            // Sheet contents don't inherit custom environments — must re-inject explicitly.
            ConnectPrinterView().environment(bluetooth)
        }
    }

    // MARK: Top preview area (scrollable)

    private var previewArea: some View {
        ScrollView {
            if let preview = previewImage {
                Image(decorative: preview, scale: 1, orientation: .up)
                    .resizable()
                    .interpolation(.none)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .padding()
            } else {
                Color.clear
            }
        }
        .overlay {
            if previewImage == nil {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Generating Preview…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
    }

    // MARK: Bottom parameters and print button (layout matches the text-print page)

    private var controlBar: some View {
        VStack(spacing: 12) {
            Picker("Dithering", selection: $dithering) {
                ForEach(DitheringMode.allCases) { mode in
                    Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Text("Contrast").font(.callout)
                Slider(value: $contrast, in: 0.5...2.5, step: 0.05)
                Text(verbatim: String(format: "%.2f", contrast))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }

            HStack {
                Text("Rotation").font(.callout)
                Spacer()
                Text(verbatim: "\(rotation)°")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    // +270 is equivalent to -90 and avoids Int modulo on negative numbers.
                    rotation = (rotation + 270) % 360
                } label: {
                    Image(systemName: "rotate.left")
                }
                .buttonStyle(.bordered)
            }

            PrintActionButton(
                title: isGeneratingPreview
                    ? LocalizedStringKey("Generating Preview…")
                    : "Print (\(bluetooth.connectedModel.formatPrintLength(heightPx: estimatedPrintHeightPx)))",
                systemImage: isGeneratingPreview ? "hourglass" : "printer.fill",
                isDisabled: isGeneratingPreview,
                onPrint: {
                    bluetooth.printImage(
                        image,
                        dithering: dithering.kit,
                        contrast: contrast,
                        rotation: rotation
                    )
                },
                onConnectRequired: { showConnect = true }
            )
        }
        .padding()
    }

    // Final printed height after scaling proportionally to the connected model's lineWidth.
    private var estimatedPrintHeightPx: Int {
        let isSideways = rotation == 90 || rotation == 270
        let srcWidth = isSideways ? image.height : image.width
        let srcHeight = isSideways ? image.width : image.height
        let targetWidth = bluetooth.connectedModel.lineWidth
        return max(1, Int((Double(srcHeight) * Double(targetWidth) / Double(srcWidth)).rounded()))
    }

    // MARK: Actions

    private func schedulePreview() {
        previewDebounceTask?.cancel()
        let srcImage = image
        let currentRotation = rotation
        let currentDithering = dithering.kit
        let currentContrast = contrast
        let lineWidth = bluetooth.connectedModel.lineWidth
        isGeneratingPreview = true
        previewDebounceTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    isGeneratingPreview = false
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) {
                let oriented = currentRotation != 0
                    ? ImageLoader.rotate(srcImage, degrees: currentRotation)
                    : srcImage
                guard let bitmap = try? ImagePipeline.makeBitmap(
                    from: oriented, dithering: currentDithering, contrast: currentContrast, lineWidth: lineWidth
                ) else { return Optional<CGImage>.none }
                return ImagePipeline.renderPreviewImage(from: bitmap)
            }.value
            if Task.isCancelled { return }
            previewImage = result
        }
    }
}
