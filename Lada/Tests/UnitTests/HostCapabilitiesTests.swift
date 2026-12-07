import XCTest
@testable import Lada

final class HostCapabilitiesTests: XCTestCase {
    private func sample(
        appleSilicon: Bool = true,
        virtualization: Bool = true,
        entitlement: Bool = true,
        nested: Bool = true,
        rosetta: RosettaStatus = .installed,
        runtime: String? = "1.6.1"
    ) -> HostCapabilities {
        HostCapabilities(
            chip: "Apple M3 Pro",
            isAppleSilicon: appleSilicon,
            macOSMajor: 26, macOSMinor: 2, macOSPatch: 0,
            processorCount: 12,
            physicalMemoryBytes: 36 * 1_073_741_824,
            virtualizationSupported: virtualization,
            hasVirtualizationEntitlement: entitlement,
            nestedVirtualizationSupported: nested,
            rosetta: rosetta,
            maxVMCPUs: 12,
            maxVMMemoryBytes: 32 * 1_073_741_824,
            runtimeVersion: runtime
        )
    }

    func testFormatting() {
        let caps = sample()
        XCTAssertEqual(caps.macOSVersionText, "macOS 26.2")
        XCTAssertEqual(caps.memoryText, "36 GB")
        XCTAssertEqual(caps.cpuText, "12 cores")
        XCTAssertEqual(caps.vmLimitsText, "Up to 12 vCPUs and 32 GB per VM")
        XCTAssertEqual(caps.runtimeText, "container 1.6.1")
        XCTAssertEqual(sample(runtime: nil).runtimeText, "Not installed")

        var patched = sample()
        patched.macOSPatch = 1
        XCTAssertEqual(patched.macOSVersionText, "macOS 26.2.1")
        XCTAssertEqual(HostCapabilities.gigabytes(1_610_612_736), "1.5 GB")
    }

    func testEverythingAvailableOnASupportedMac() {
        let caps = sample()
        XCTAssertTrue(caps.features.allSatisfy(\.isAvailable), caps.features.filter { !$0.isAvailable }.map(\.title).joined())
        XCTAssertNil(caps.vmBlocker)
    }

    func testUnavailableFeaturesAreExplained() {
        let caps = sample(nested: false, rosetta: .notInstalled)
        let nested = try? XCTUnwrap(caps.feature("nested"))
        XCTAssertEqual(nested?.isAvailable, false)
        XCTAssertTrue(nested?.detail.contains("M3") ?? false)
        let rosetta = try? XCTUnwrap(caps.feature("rosetta"))
        XCTAssertEqual(rosetta?.isAvailable, false)
        XCTAssertTrue(rosetta?.detail.contains("isn't installed") ?? false)
        XCTAssertTrue(caps.feature("linuxGuests")?.isAvailable ?? false)
    }

    func testMissingEntitlementNamesTheScript() {
        let caps = sample(entitlement: false)
        XCTAssertEqual(caps.feature("entitlement")?.isAvailable, false)
        XCTAssertEqual(caps.vmBlocker, "This build isn't signed for virtualization. Run Scripts/sign-debug.sh or use the release app.")
    }

    /// A neutral heading: the status icon and the detail say whether it's signed, so the heading
    /// neither contradicts the warning nor doubles the icon's "Not available" for VoiceOver.
    func testEntitlementHeadingIsNeutral() {
        XCTAssertEqual(sample(entitlement: false).feature("entitlement")?.title, "Virtualization signing")
        XCTAssertEqual(sample(entitlement: true).feature("entitlement")?.title, "Virtualization signing")
        XCTAssertEqual(sample(entitlement: true).feature("entitlement")?.detail, "Låda may start virtual machines.")
    }

    func testIntelMacCannotRunMacOSGuests() {
        let caps = sample(appleSilicon: false, nested: false, rosetta: .notSupported)
        XCTAssertEqual(caps.feature("macOSGuests")?.isAvailable, false)
        XCTAssertTrue(caps.feature("macOSGuests")?.detail.contains("Apple silicon") ?? false)
        XCTAssertTrue(caps.feature("rosetta")?.detail.contains("Apple silicon") ?? false)
    }

    func testNoVirtualizationBlocksEverything() {
        let caps = sample(virtualization: false)
        XCTAssertEqual(caps.feature("linuxGuests")?.isAvailable, false)
        XCTAssertEqual(caps.feature("macOSGuests")?.isAvailable, false)
        XCTAssertNotNil(caps.vmBlocker)
    }
}
