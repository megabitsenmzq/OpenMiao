//
//  PrintTextView.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import CoreGraphics
import PaperangKit
import SwiftUI

struct PrintTextView: View {
    @Environment(BluetoothManager.self) private var bluetooth

    @AppStorage(AppSettings.Key.printTextLastText) private var text: String = ""
    @AppStorage(AppSettings.Key.printTextFontSize) private var fontSize: Double = 28
    @AppStorage(AppSettings.Key.printTextIsBold) private var isBold: Bool = false
    @State private var showConnect = false
    @State private var estimatedHeightPx: Int?
    @State private var heightEstimateTask: Task<Void, Never>?
    // On-screen width given to TextEditor (pt); reused at offscreen render time so layout
    // matches the preview 1:1.
    @State private var previewWidth: CGFloat = 0

    private let paperWidth: CGFloat = CGFloat(ImagePipeline.lineWidth)
    private var outputWidth: CGFloat { CGFloat(bluetooth.connectedModel.lineWidth) }
    private let lineSpacingValue: CGFloat = 4
    private var fontName: String { isBold ? "PingFangSC-Semibold" : "PingFangSC-Regular" }
    // Visual margin around the "paper" area on screen; purely UI, does not affect print rendering.
    private let paperOuterPadding: CGFloat = 16

    var body: some View {
        VStack(spacing: 0) {
            paperArea
                .padding(.horizontal, paperOuterPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            controlBar
        }
        .printerStatusBanner()
        .navigationTitle("Print Text")
        .inlineNavigationTitle()
        .onAppear { scheduleHeightEstimate() }
        .onDisappear {
            heightEstimateTask?.cancel()
            heightEstimateTask = nil
        }
        .onChange(of: text) { _, _ in scheduleHeightEstimate() }
        .onChange(of: fontSize) { _, _ in scheduleHeightEstimate() }
        .onChange(of: isBold) { _, _ in scheduleHeightEstimate() }
        .onChange(of: bluetooth.connectedModel) { _, _ in scheduleHeightEstimate() }
        .sheet(isPresented: $showConnect) {
            ConnectPrinterView().environment(bluetooth)
        }
    }

    // MARK: Paper surface (on-screen)

    private var paperArea: some View {
        GeometryReader { geo in
            // Scale the 384 pt paper proportionally to the screen width. Multiply font size
            // and line spacing by the same ratio so line breaks land identically to the print.
            let scale = geo.size.width / paperWidth
            let displayFont = CGFloat(fontSize) * scale
            let displayLineSpacing = lineSpacingValue * scale

            ZStack(alignment: .topLeading) {
                Color.white

                TextEditor(text: $text)
                    .font(.custom(fontName, size: displayFont))
                    .lineSpacing(displayLineSpacing)
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(.black)

                if text.isEmpty {
                    Text("Enter text to print…")
                        .font(.custom(fontName, size: displayFont))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { previewWidth = geo.size.width }
            .onChange(of: geo.size.width) { _, new in previewWidth = new }
        }
    }

    // MARK: Bottom control area

    private var controlBar: some View {
        VStack(spacing: 12) {
            HStack {
                Toggle(isOn: $isBold) {
                    Image(systemName: "bold")
                }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .help("Bold")

                Text("Font Size").font(.callout)
                Slider(value: $fontSize, in: 14...180, step: 1)
                Text(verbatim: "\(Int(fontSize))pt")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            PrintActionButton(
                title: printButtonTitle,
                systemImage: "printer.fill",
                isDisabled: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onPrint: {
                    guard let img = renderForPrint() else { return }
                    bluetooth.printImage(img, dithering: .threshold(127), contrast: 1.0)
                },
                onConnectRequired: { showConnect = true }
            )
        }
        .padding()
    }

    // MARK: Print (offscreen rendering)

    // Render via ImageRenderer. Core idea: use the preview's geo.size.width as the render
    // canvas width, and use the same displayFont/displayLineSpacing as in the preview so
    // line breaks match 1:1.
    @MainActor
    private func renderForPrint() -> CGImage? {
        guard previewWidth > 0 else { return nil }
        let scale = previewWidth / paperWidth
        let displayFont = CGFloat(fontSize) * scale
        let displayLineSpacing = lineSpacingValue * scale

        let content = Text(text)
            .font(.custom(fontName, size: displayFont))
            .lineSpacing(displayLineSpacing)
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .frame(width: previewWidth, alignment: .leading)
            .background(Color.white)

        let renderer = ImageRenderer(content: content)
        renderer.scale = outputWidth / previewWidth
        renderer.proposedSize = ProposedViewSize(width: previewWidth, height: nil)
        return renderer.cgImage
    }

    // Rendering on every keystroke is laggy; debounce 50 ms while the user is typing.
    private func scheduleHeightEstimate() {
        heightEstimateTask?.cancel()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            estimatedHeightPx = nil
            return
        }
        heightEstimateTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
            estimatedHeightPx = renderForPrint()?.height
        }
    }

    private var printButtonTitle: LocalizedStringKey {
        guard let height = estimatedHeightPx else { return "Print" }
        let length = bluetooth.connectedModel.formatPrintLength(heightPx: height)
        return "Print (\(length))"
    }
}
