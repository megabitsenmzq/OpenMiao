import Testing
@testable import PaperangKit

@Suite struct CreditFlowControlTests {
    @Test func p1HandshakeSequence_activatesExactFourCreditWindow() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)

        // setCrcKey, getModel, getStatus
        fc.recordWrite(isFlowControlled: false)
        fc.recordWrite(isFlowControlled: false)
        fc.recordWrite(isFlowControlled: false)
        #expect(fc.availableCredits == -3)
        #expect(!fc.isCreditModeActive)

        // Initial 01 04 grant brings net credits to +1 and activates credit mode.
        fc.grantCredits(4)
        #expect(fc.availableCredits == 1)
        #expect(fc.isCreditModeActive)
        #expect(fc.fallbackUnackedChunks == 0)

        // Three 01 01 grants for the three handshake commands restore full window of 4.
        fc.grantCredits(1)
        fc.grantCredits(1)
        fc.grantCredits(1)
        #expect(fc.availableCredits == 4)
        #expect(fc.canSend(fallbackWindow: 4))

        // 4 flow-controlled chunks drain credits to 0 and block further sends.
        for _ in 0..<4 {
            #expect(fc.canSend(fallbackWindow: 4))
            fc.recordWrite(isFlowControlled: true)
        }
        #expect(fc.availableCredits == 0)
        #expect(!fc.canSend(fallbackWindow: 4))

        // Returning 1 credit unblocks sending immediately.
        fc.grantCredits(1)
        #expect(fc.availableCredits == 1)
        #expect(fc.canSend(fallbackWindow: 4))
    }

    @Test func p2SixCreditGrant_adaptsWithoutHardcodedWindow() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)
        fc.grantCredits(6)

        #expect(fc.isCreditModeActive)
        #expect(fc.availableCredits == 6)

        for _ in 0..<6 {
            #expect(fc.canSend(fallbackWindow: 4))
            fc.recordWrite(isFlowControlled: true)
        }
        #expect(fc.availableCredits == 0)
        #expect(!fc.canSend(fallbackWindow: 4))
    }

    @Test func initialGrantBeforeHandshakeWrites_endsAtSameNetCredits() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)

        fc.grantCredits(4)
        fc.recordWrite(isFlowControlled: false)
        fc.recordWrite(isFlowControlled: false)
        fc.recordWrite(isFlowControlled: false)
        fc.grantCredits(1)
        fc.grantCredits(1)
        fc.grantCredits(1)

        #expect(fc.availableCredits == 4)
        #expect(fc.isCreditModeActive)
    }

    @Test func printBeforeInitialGrant_usesFallbackThenPromotesCleanly() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)

        // Two print chunks sent before 01 04 arrives.
        fc.recordWrite(isFlowControlled: true)
        fc.recordWrite(isFlowControlled: true)
        #expect(!fc.isCreditModeActive)
        #expect(fc.fallbackUnackedChunks == 2)
        #expect(fc.canSend(fallbackWindow: 4))

        // 01 04 arrives: net credits = +2, switches cleanly to credit mode with no drift.
        fc.grantCredits(4)
        #expect(fc.isCreditModeActive)
        #expect(fc.availableCredits == 2)
        #expect(fc.fallbackUnackedChunks == 0)

        fc.recordWrite(isFlowControlled: true)
        fc.recordWrite(isFlowControlled: true)
        #expect(!fc.canSend(fallbackWindow: 4))
    }

    @Test func midFlightCommand_debitsOneCreditAndRecovers() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)
        fc.grantCredits(4)

        fc.recordWrite(isFlowControlled: true)
        fc.recordWrite(isFlowControlled: true)
        fc.recordWrite(isFlowControlled: true)
        // Mid-flight command (e.g. feedLine) also consumes 1 credit on FF02.
        fc.recordWrite(isFlowControlled: false)
        #expect(fc.availableCredits == 0)
        #expect(!fc.canSend(fallbackWindow: 4))

        fc.grantCredits(1)
        #expect(fc.availableCredits == 1)
        #expect(fc.canSend(fallbackWindow: 4))
    }

    @Test func missingControlChannel_alwaysAllowsSending() {
        var fc = CreditFlowControl()
        #expect(!fc.hasControlChannel)
        for _ in 0..<20 {
            #expect(fc.canSend(fallbackWindow: 4))
            fc.recordWrite(isFlowControlled: true)
        }
        #expect(fc.canSend(fallbackWindow: 4))
    }

    @Test func controlChannelWithoutInitialBurst_usesFallbackWindowWithoutDeadlock() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)

        // Firmware never sent initial 01 04, only returns 01 01 per chunk.
        for _ in 0..<4 {
            #expect(fc.canSend(fallbackWindow: 4))
            fc.recordWrite(isFlowControlled: true)
        }
        #expect(!fc.canSend(fallbackWindow: 4))
        #expect(!fc.isCreditModeActive)

        fc.grantCredits(1)
        #expect(!fc.isCreditModeActive)
        #expect(fc.fallbackUnackedChunks == 3)
        #expect(fc.canSend(fallbackWindow: 4))
    }

    @Test func nonPositiveGrantsIgnored_andResetClearsState() {
        var fc = CreditFlowControl()
        fc.setControlChannelAvailable(true)
        fc.grantCredits(0)
        fc.grantCredits(-3)
        #expect(fc.availableCredits == 0)
        #expect(!fc.isCreditModeActive)

        fc.grantCredits(4)
        fc.recordWrite(isFlowControlled: true)
        fc.reset()

        #expect(fc == CreditFlowControl())
    }
}
