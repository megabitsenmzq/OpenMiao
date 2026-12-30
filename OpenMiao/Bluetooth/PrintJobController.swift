//
//  PrintJobController.swift
//  OpenMiao
//
//  Created by megabits on 2026/12/29.
//

import CoreBluetooth
import CoreGraphics
import Foundation
import Observation
import PaperangKit
#if os(iOS)
import UIKit
#endif

@MainActor
protocol PrintTransport: AnyObject {
    var isReadyForPrint: Bool { get }
    var connectedModel: PrinterModel { get }
    var currentCrcSeed: UInt32 { get }
    var currentWriteType: CBCharacteristicWriteType? { get }
    var currentEffectiveWriteMtu: Int { get }
    var canSendWithoutResponse: Bool { get }
    var hasSendCredit: Bool { get }
    func waitForSendCredit() async
    func writeRawChunk(_ data: Data) -> Bool
    func sendTrailingFeed(distanceMm: Int)
}

@Observable
@MainActor
final class PrintJobController {
    // Overheat stall threshold.
    static let overheatStallThresholdMs: Double = 2000
    // Cooldown after overheating.
    static let overheatCooldownSeconds: Double = 1.0
    // Safety cap for frame-boundary pause when overHeat status push arrives.
    static let overheatPauseTimeoutSeconds: Double = 30.0

    private(set) var isPrinting: Bool = false {
        didSet {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = isPrinting
            #endif
            if !isPrinting {
                isOverheated = false
            }
        }
    }

    // Overheat bit pushed by firmware status (cmd=0x0D). Used to update UI state.
    private(set) var isOverheated: Bool = false

    // Print progress
    private(set) var printedFrames: Int = 0
    private(set) var totalPrintFrames: Int = 0

    var progress: Double {
        guard totalPrintFrames > 0 else { return 0 }
        return min(1.0, Double(printedFrames) / Double(totalPrintFrames))
    }

    // Print task.
    @ObservationIgnored private var currentPrintTask: Task<Void, Never>?
    // Waits for the print to finish before sending the trailing feed.
    @ObservationIgnored private var currentFeedTask: Task<Void, Never>?
    // Waits on the local iOS BLE ATT queue to drain.
    @ObservationIgnored private var bleWriteContinuation: CheckedContinuation<Void, Never>?
    // Waits for overHeat status to clear at a frame boundary (P1).
    @ObservationIgnored private var overheatWaiter: CheckedContinuation<Void, Never>?
    // Used to wait before the trailing feed.
    @ObservationIgnored private var printDataAckSeen: Bool = false

    func startPrint(
        image: CGImage,
        dithering: ImagePipeline.Dithering = .atkinson,
        contrast: Double = 1.0,
        rotation: Int = 0,
        transport: PrintTransport,
        logStore: BLELogStore
    ) {
        guard !isPrinting else { return }

        printDataAckSeen = false
        printedFrames = 0
        totalPrintFrames = 0
        logStore.append("- processing image (\(image.width)×\(image.height))...")
        isPrinting = true

        currentPrintTask = Task { [weak self, weak transport, weak logStore] in
            guard let self, let transport, let logStore else { return }
            defer {
                self.isPrinting = false
                self.currentPrintTask = nil
            }

            let model = transport.connectedModel
            let lineWidth = model.lineWidth

            // Rotate and preprocess image off the main actor.
            let encoded: Data
            do {
                encoded = try await Task.detached(priority: .userInitiated) {
                    let oriented = rotation != 0 ? ImageLoader.rotate(image, degrees: rotation) : image
                    let bitmap = try ImagePipeline.makeBitmap(
                        from: oriented,
                        dithering: dithering,
                        contrast: contrast,
                        lineWidth: lineWidth
                    )
                    return ImagePipeline.encode(bitmap)
                }.value
            } catch {
                logStore.append("- image processing failed: \(error)")
                return
            }

            if Task.isCancelled {
                logStore.append("- print cancelled")
                return
            }

            let bytesPerRow = lineWidth / 8
            let totalRows = encoded.count / bytesPerRow
            let totalFrames = (encoded.count + (bytesPerRow * model.rowsPerChunk) - 1)
                / (bytesPerRow * model.rowsPerChunk)
            self.totalPrintFrames = totalFrames
            logStore.append("- preparing to print: \(totalRows) rows in \(totalFrames) frames")

            // Frame packing off the main actor.
            let seed = transport.currentCrcSeed
            let prePacked: [Data] = await Task.detached(priority: .userInitiated) {
                PrintPipeline.makeFrameStream(
                    encodedBitmap: encoded,
                    model: model,
                    crcSeed: seed
                )
            }.value
            if Task.isCancelled {
                logStore.append("- print cancelled (during framing)")
                return
            }
            logStore.append("- frame packing done (\(prePacked.count) frames)")

            var framesSent = 0
            for frame in prePacked {
                if Task.isCancelled {
                    logStore.append("- print cancelled (\(framesSent) frames sent)")
                    break
                }
                guard transport.isReadyForPrint else {
                    logStore.append("- link dropped, aborting print")
                    return
                }
                if model != .p2, self.isOverheated {
                    await self.waitWhileOverheated(transport: transport, logStore: logStore)
                    if Task.isCancelled {
                        logStore.append("- print cancelled (\(framesSent) frames sent)")
                        break
                    }
                    guard transport.isReadyForPrint else {
                        logStore.append("- link dropped, aborting print")
                        return
                    }
                }
                await self.sendPrePackedFrame(frame, transport: transport, logStore: logStore)
                framesSent += 1
                self.printedFrames = framesSent
            }

            if framesSent > 0, transport.isReadyForPrint {
                self.scheduleTrailingFeed(
                    cancelled: Task.isCancelled,
                    transport: transport,
                    logStore: logStore
                )
                // Keep progress at 100% briefly before clearing isPrinting.
                try? await Task.sleep(for: .seconds(1))
            } else if framesSent == 0 {
                logStore.append("- print cancelled (no frames sent)")
            }
        }
    }

    func cancel() {
        guard let task = currentPrintTask else { return }
        task.cancel()
        resumePendingContinuations()
    }

    func handlePrintDataAcknowledged() {
        printDataAckSeen = true
    }

    func handleOverheatStatus(_ overheated: Bool) {
        isOverheated = overheated
        if !overheated, let cont = overheatWaiter {
            overheatWaiter = nil
            cont.resume()
        }
    }

    func handleWriteReady() {
        if let cont = bleWriteContinuation {
            bleWriteContinuation = nil
            cont.resume()
        }
    }

    func reset() {
        currentPrintTask?.cancel()
        currentPrintTask = nil
        currentFeedTask?.cancel()
        currentFeedTask = nil
        resumePendingContinuations()
        printDataAckSeen = false
        printedFrames = 0
        totalPrintFrames = 0
        isOverheated = false
    }

    // MARK: - Internal helpers

    private func resumePendingContinuations() {
        if let cont = bleWriteContinuation {
            bleWriteContinuation = nil
            cont.resume()
        }
        if let cont = overheatWaiter {
            overheatWaiter = nil
            cont.resume()
        }
    }

    private func waitWhileOverheated(transport: PrintTransport, logStore: BLELogStore) async {
        guard isOverheated else { return }
        let pauseStart = DispatchTime.now()
        let timeoutNs = UInt64(Self.overheatPauseTimeoutSeconds * 1_000_000_000)
        logStore.append("- overheated, pausing at frame boundary")

        let timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.overheatPauseTimeoutSeconds))
            } catch {
                return
            }
            guard let self, let cont = self.overheatWaiter else { return }
            self.overheatWaiter = nil
            cont.resume()
        }
        defer { timeoutTask.cancel() }

        while isOverheated && !Task.isCancelled && transport.isReadyForPrint {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                overheatWaiter = cont
            }
            let elapsedNs = DispatchTime.now().uptimeNanoseconds - pauseStart.uptimeNanoseconds
            if elapsedNs >= timeoutNs {
                break
            }
        }

        guard !Task.isCancelled && transport.isReadyForPrint else { return }
        let pausedMs = Double(DispatchTime.now().uptimeNanoseconds - pauseStart.uptimeNanoseconds) / 1_000_000
        if isOverheated {
            logStore.append("- overheat pause timed out after \(Int(pausedMs))ms, resuming")
        } else {
            logStore.append("- overheat cleared after \(Int(pausedMs))ms, resuming")
        }
    }

    // Async frame sender with FF03 credit-based flow control and frame-boundary overheat cooldown.
    private func sendPrePackedFrame(
        _ frame: Data,
        transport: PrintTransport,
        logStore: BLELogStore
    ) async {
        guard let writeType = transport.currentWriteType else { return }

        let verbose = AppSettings.isVerboseLoggingEnabled()
        logStore.append("↑ FF02 [\(frame.count)B] printData", payload: verbose ? frame : nil)

        let mtu = transport.currentEffectiveWriteMtu
        guard mtu > 0 else { return }
        var offset = 0
        var stalledMidFrame = false

        while offset < frame.count {
            guard transport.isReadyForPrint else { return }
            if Task.isCancelled { return }

            if !transport.hasSendCredit {
                let waitStart = DispatchTime.now()
                while !transport.hasSendCredit {
                    await transport.waitForSendCredit()
                    guard transport.isReadyForPrint else { return }
                    if Task.isCancelled { return }
                }
                let stallMs = Double(DispatchTime.now().uptimeNanoseconds - waitStart.uptimeNanoseconds) / 1_000_000
                // Right after a long stall (usually overheating) recovers, wait briefly before
                // sending more — but NEVER sleep mid-frame (P1 v1.27 drops partial frames after 500ms).
                if stallMs > Self.overheatStallThresholdMs {
                    if offset == 0 {
                        logStore.append("- ack stalled \(Int(stallMs))ms, suspect overheating")
                        do {
                            try await Task.sleep(for: .seconds(Self.overheatCooldownSeconds))
                        } catch {
                            return
                        }
                        if Task.isCancelled { return }
                    } else {
                        logStore.append("- ack stalled \(Int(stallMs))ms mid-frame, deferring cooldown to frame boundary")
                        stalledMidFrame = true
                    }
                }
            }

            if writeType == .withoutResponse && !transport.canSendWithoutResponse {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    bleWriteContinuation = cont
                }
                guard transport.isReadyForPrint else { return }
                if Task.isCancelled { return }
            }

            let end = min(offset + mtu, frame.count)
            guard transport.writeRawChunk(Data(frame[offset..<end])) else { return }
            offset = end
        }

        if stalledMidFrame && !Task.isCancelled && transport.isReadyForPrint {
            try? await Task.sleep(for: .seconds(Self.overheatCooldownSeconds))
        }
    }

    private func scheduleTrailingFeed(
        cancelled: Bool,
        transport: PrintTransport,
        logStore: BLELogStore
    ) {
        currentFeedTask?.cancel()
        currentFeedTask = Task { @MainActor [weak self, weak transport, weak logStore] in
            guard let self, let transport, let logStore else { return }
            // If cancelled mid-print, wait for the last frame to be acknowledged before
            // issuing the feed command.
            if cancelled {
                let deadline = Date().addingTimeInterval(20)
                while !self.printDataAckSeen, Date() < deadline {
                    if Task.isCancelled || !transport.isReadyForPrint { return }
                    do {
                        try await Task.sleep(for: .milliseconds(50))
                    } catch {
                        return
                    }
                }
            }
            guard !Task.isCancelled, transport.isReadyForPrint else { return }

            let model = transport.connectedModel
            let mm = AppSettings.feedDistanceMm(for: model)
            if mm > 0 {
                let steps = model.feedSteps(distanceMm: mm)
                logStore.append("- trailing feed \(mm)mm → payload \(steps) step")
                transport.sendTrailingFeed(distanceMm: mm)
            } else {
                logStore.append("- trailing feed skipped (0mm)")
            }
            logStore.append(cancelled ? "- feed sent (after cancel)" : "- print complete")
            self.currentFeedTask = nil
        }
    }
}
