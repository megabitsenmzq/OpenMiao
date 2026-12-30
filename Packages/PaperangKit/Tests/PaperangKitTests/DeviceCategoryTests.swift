import Foundation
import Testing
@testable import PaperangKit

@Suite struct DeviceCategoryTests {
    // MARK: - classicPaperang

    @Test func ff00_short_isClassic() {
        #expect(DeviceCategory.classify(serviceUUIDs: ["FF00"]) == .classicPaperang)
    }

    @Test func ff00_long128bit_isClassic() {
        // On some macOS / iOS versions CBUUID.uuidString returns the full 128-bit form.
        #expect(DeviceCategory.classify(serviceUUIDs: ["0000FF00-0000-1000-8000-00805F9B34FB"]) == .classicPaperang)
    }

    @Test func ff00_lowercase_caseInsensitive() {
        // Defensive: the source isn't guaranteed to be uppercase.
        #expect(DeviceCategory.classify(serviceUUIDs: ["ff00"]) == .classicPaperang)
    }

    @Test func ff00_alongsideStandardDeviceInfo() {
        // Real list observed on P2: 180A (Device Info) + FF00 + ISSC vendor.
        let real = ["180A", "FF00", "49535343-FE7D-4AE5-8FA9-9FAFD205E455"]
        #expect(DeviceCategory.classify(serviceUUIDs: real) == .classicPaperang)
    }
    // MARK: - unknown

    @Test func emptyList_isUnknown() {
        #expect(DeviceCategory.classify(serviceUUIDs: []) == .unknown)
    }

    @Test func onlyStandardServices_isUnknown() {
        // Only standard BLE services, no known Paperang UUID → don't know what this device is.
        let svcs = ["180A", "180F", "1800"]
        #expect(DeviceCategory.classify(serviceUUIDs: svcs) == .unknown)
    }

    @Test func randomVendorService_isUnknown() {
        // Vendor UUID from some other manufacturer.
        #expect(DeviceCategory.classify(serviceUUIDs: ["DEADBEEF-1234-5678-9ABC-DEF012345678"]) == .unknown)
    }
}
