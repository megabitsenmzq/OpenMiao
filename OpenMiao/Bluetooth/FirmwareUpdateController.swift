//
//  FirmwareUpdateController.swift
//  OpenMiao
//
//  Created by megabits on 2026/12/29.
//

import CoreBluetooth
import Foundation
import Observation
import PaperangKit
#if os(iOS)
import UIKit
#endif

@Observable
@MainActor
final class FirmwareUpdateController {
    enum State: Equatable {
        case idle
        case uploading(sent: Int, total: Int)
        case rebooting
        case failed(LocalizedStringResource)
    }

    static let frameAckTimeoutSeconds: Double = 10.0
    static let finalFrameAckTimeoutSeconds: Double = 30.0

    private(set) var state: State = .idle {
        didSet {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = isUpdating
            #endif
        }
    }

    var isUpdating: Bool {
        if case .uploading = state { return true }
        return false
    }

    var isActive: Bool {
        switch state {
        case .uploading, .rebooting: true
        case .idle, .failed: false
        }
    }

    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored private var bleWriteContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var frameAckWaiter: CheckedContinuation<UInt8?, Never>?

    func startUpdate(
        image: P1FirmwareImage,
        transport: PrintTransport,
        logStore: BLELogStore
    ) {
        guard !isUpdating, transport.connectedModel == .p1, transport.isReadyForPrint else { return }

        let frames = image.makeFrames(crcSeed: transport.currentCrcSeed)
        guard !frames.isEmpty else { return }

        state = .uploading(sent: 0, total: frames.count)
        let crcHex = String(format: "%08x", image.crc32)
        logStore.append("- firmware OTA start: \(image.data.count)B in \(frames.count) frames (crc=0x\(crcHex))")

        currentTask = Task { [weak self, weak transport, weak logStore] in
            guard let self, let transport, let logStore else { return }
            defer { self.currentTask = nil }

            for (index, frame) in frames.enumerated() {
                guard !Task.isCancelled, transport.isReadyForPrint else {
                    if case .uploading = self.state {
                        self.state = .failed("Upload interrupted at frame \(index + 1)/\(frames.count). Power-cycle printer before retrying.")
                    }
                    return
                }

                let sent = await self.sendFrame(frame, transport: transport)
                guard sent, !Task.isCancelled, transport.isReadyForPrint else {
                    if case .uploading = self.state {
                        self.state = .failed("Upload interrupted at frame \(index + 1)/\(frames.count). Power-cycle printer before retrying.")
                    }
                    return
                }

                let ackStatus = await self.waitForFrameAck(
                    timeoutSeconds: index == frames.count - 1 ? Self.finalFrameAckTimeoutSeconds : Self.frameAckTimeoutSeconds,
                    transport: transport
                )
                guard let ackStatus else {
                    logStore.append("- firmware OTA timeout/disconnect at frame \(index + 1)/\(frames.count)")
                    if case .uploading = self.state {
                        self.state = .failed("Upload interrupted at frame \(index + 1)/\(frames.count). Power-cycle printer before retrying.")
                    }
                    return
                }
                guard ackStatus == 0 else {
                    logStore.append("- firmware OTA rejected at frame \(index + 1)/\(frames.count) (err=\(ackStatus))")
                    self.state = .failed("Device rejected frame \(index + 1)/\(frames.count) (err=\(Int(ackStatus))). Power-cycle printer before retrying.")
                    return
                }

                self.state = .uploading(sent: index + 1, total: frames.count)
            }

            logStore.append("- firmware OTA verified by printer, rebooting to apply update")
            self.state = .rebooting
        }
    }

    func handleFirmwareAck(status: UInt8) {
        if let cont = frameAckWaiter {
            frameAckWaiter = nil
            cont.resume(returning: status)
        }
    }

    func handleWriteReady() {
        if let cont = bleWriteContinuation {
            bleWriteContinuation = nil
            cont.resume()
        }
    }

    func handleDisconnected() {
        currentTask?.cancel()
        currentTask = nil
        resumePendingContinuations()
        if case .uploading = state {
            state = .failed("Connection lost during upload. Power-cycle printer before retrying.")
        }
    }

    func clearStatus() {
        if !isUpdating {
            state = .idle
        }
    }

    // MARK: - Internal helpers

    private func resumePendingContinuations() {
        if let cont = bleWriteContinuation {
            bleWriteContinuation = nil
            cont.resume()
        }
        if let cont = frameAckWaiter {
            frameAckWaiter = nil
            cont.resume(returning: nil)
        }
    }

    private func sendFrame(_ frame: Data, transport: PrintTransport) async -> Bool {
        guard let writeType = transport.currentWriteType else { return false }
        let mtu = transport.currentEffectiveWriteMtu
        guard mtu > 0 else { return false }
        var offset = 0

        while offset < frame.count {
            guard transport.isReadyForPrint, !Task.isCancelled else { return false }

            while !transport.hasSendCredit {
                await transport.waitForSendCredit()
                guard transport.isReadyForPrint, !Task.isCancelled else { return false }
            }

            if writeType == .withoutResponse && !transport.canSendWithoutResponse {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    bleWriteContinuation = cont
                }
                guard transport.isReadyForPrint, !Task.isCancelled else { return false }
            }

            let end = min(offset + mtu, frame.count)
            guard transport.writeRawChunk(Data(frame[offset..<end])) else { return false }
            offset = end
        }
        return true
    }

    private func waitForFrameAck(timeoutSeconds: Double, transport: PrintTransport) async -> UInt8? {
        guard transport.isReadyForPrint, !Task.isCancelled else { return nil }

        let timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(timeoutSeconds))
            } catch {
                return
            }
            guard let self, let cont = self.frameAckWaiter else { return }
            self.frameAckWaiter = nil
            cont.resume(returning: nil)
        }
        defer { timeoutTask.cancel() }

        return await withCheckedContinuation { (cont: CheckedContinuation<UInt8?, Never>) in
            frameAckWaiter = cont
        }
    }
}
