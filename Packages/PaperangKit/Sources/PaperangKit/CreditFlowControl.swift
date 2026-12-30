import Foundation

/// Tracks BLE credit-based flow control over FF03 (`[0x01, NN]` credit grants).
///
/// Conservation invariant: every FF02 GATT write debits `availableCredits` by 1 and every
/// FF03 `[0x01, NN]` notification adds `NN`. Once net credits become positive, exact
/// credit accounting takes over; until then, flow-controlled writes fall back to a
/// bounded sliding window if FF03 is present.
public struct CreditFlowControl: Sendable, Equatable {
    public private(set) var availableCredits: Int = 0
    public private(set) var isCreditModeActive: Bool = false
    public private(set) var hasControlChannel: Bool = false
    public private(set) var fallbackUnackedChunks: Int = 0

    public init() {}

    public mutating func setControlChannelAvailable(_ available: Bool) {
        hasControlChannel = available
    }

    public mutating func grantCredits(_ delta: Int) {
        guard delta > 0 else { return }
        availableCredits += delta
        if availableCredits > 0 {
            isCreditModeActive = true
            fallbackUnackedChunks = 0
        } else {
            fallbackUnackedChunks = max(0, fallbackUnackedChunks - delta)
        }
    }

    public mutating func recordWrite(isFlowControlled: Bool) {
        availableCredits -= 1
        if !isCreditModeActive && isFlowControlled {
            fallbackUnackedChunks += 1
        }
    }

    public func canSend(fallbackWindow: Int) -> Bool {
        if !hasControlChannel {
            return true
        }
        if isCreditModeActive {
            return availableCredits > 0
        }
        return fallbackUnackedChunks < max(1, fallbackWindow)
    }

    public mutating func reset() {
        availableCredits = 0
        isCreditModeActive = false
        hasControlChannel = false
        fallbackUnackedChunks = 0
    }
}
