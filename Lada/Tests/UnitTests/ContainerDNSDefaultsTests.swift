import XCTest
@testable import Lada

/// Default DNS for containers: `[container.dns]` in config.toml (container 1.7.1, apple/container#1614).
final class ContainerDNSDefaultsTests: XCTestCase {
    private let sample = ContainerDNSDefaults(nameservers: ["1.1.1.1", "2606:4700:4700::1111"],
                                              searchDomains: ["corp.local", "lab.corp.local"],
                                              options: ["ndots:2", "rotate"])

    // MARK: Validation

    func testNameserversMustBeIPAddresses() {
        for good in ["1.1.1.1", "192.168.64.1", "2606:4700:4700::1111", "::1", "fe80::1"] {
            XCTAssertTrue(ValidationUtils.isValidIPAddress(good), good)
        }
        for bad in ["", "1.1.1", "256.1.1.1", "dns.google", "1.1.1.1/32", "1.1.1.1 ", "fe80::1%en0", "\"1.1.1.1\""] {
            XCTAssertFalse(ValidationUtils.isValidIPAddress(bad), bad)
        }
    }

    func testSearchDomainsAndOptions() {
        XCTAssertTrue(ValidationUtils.isValidSearchDomain("corp.local"))
        XCTAssertTrue(ValidationUtils.isValidSearchDomain("Lab-1.Example.com"))
        for bad in ["", ".corp", "corp..local", "-corp.local", "corp local", "co\"rp"] {
            XCTAssertFalse(ValidationUtils.isValidSearchDomain(bad), bad)
        }
        for good in ["ndots:2", "timeout:1", "attempts:3", "rotate", "edns0", "single-request", "use-vc"] {
            XCTAssertTrue(ValidationUtils.isValidDNSOption(good), good)
        }
        for bad in ["", "ndots:", ":2", "ndots 2", "ndots:2:3", "a\"b", "ndots=2"] {
            XCTAssertFalse(ValidationUtils.isValidDNSOption(bad), bad)
        }
    }

    func testProblemsNameTheFieldAndValue() {
        var defaults = sample
        XCTAssertNil(defaults.problem)
        defaults.nameservers = ["1.1.1.1", "dns.google"]
        XCTAssertEqual(defaults.problem, "Nameserver 'dns.google' isn't an IPv4 or IPv6 address.")
        defaults = sample
        defaults.searchDomains = ["corp local"]
        XCTAssertEqual(defaults.problem, "Search domain 'corp local' isn't a valid DNS name.")
        defaults = sample
        defaults.options = ["ndots=2"]
        XCTAssertEqual(defaults.problem, "Option 'ndots=2' isn't a resolver option: use a name such as rotate, or name:value such as ndots:2.")
    }

    func testParsesCommaOrSpaceSeparatedFields() {
        XCTAssertEqual(ContainerDNSDefaults.list(from: " 1.1.1.1, 8.8.8.8  9.9.9.9 ,"), ["1.1.1.1", "8.8.8.8", "9.9.9.9"])
        XCTAssertEqual(ContainerDNSDefaults.list(from: ""), [])
    }

    // MARK: config.toml

    func testPreviewIsTheTableLadaWrites() {
        XCTAssertEqual(ContainerConfigFile.containerDNSSnippet(sample), """
        [container.dns]
        nameservers = ["1.1.1.1", "2606:4700:4700::1111"]
        searchDomains = ["corp.local", "lab.corp.local"]
        options = ["ndots:2", "rotate"]
        """)
        XCTAssertEqual(ContainerConfigFile.containerDNSSnippet(ContainerDNSDefaults()), "[container.dns]")
    }

    func testAddsTheTableToAnEmptyOrOtherFile() {
        XCTAssertEqual(ContainerConfigFile.setContainerDNSDefaults(sample, in: ""),
                       ContainerConfigFile.containerDNSSnippet(sample) + "\n")
        let other = "[dns]\ndomain = \"test\"\n"
        XCTAssertEqual(ContainerConfigFile.setContainerDNSDefaults(sample, in: other),
                       other + "\n" + ContainerConfigFile.containerDNSSnippet(sample) + "\n")
        XCTAssertEqual(ContainerConfigFile.setContainerDNSDefaults(ContainerDNSDefaults(), in: other), other,
                       "nothing to set adds no empty table")
    }

    func testReplacesOnlyItsKeysAndKeepsDomainCommentsAndOtherTables() {
        let input = """
        # mine
        [container]
        cpus = 4

        [container.dns]
        domain = "corp.local"   # stays
        nameservers = ["8.8.8.8"]
        options = ["ndots:5"]

        [dns]
        domain = "test"
        """
        var defaults = ContainerDNSDefaults(nameservers: ["1.1.1.1"], searchDomains: ["corp.local"], options: [])
        let out = ContainerConfigFile.setContainerDNSDefaults(defaults, in: input)
        XCTAssertEqual(out, """
        # mine
        [container]
        cpus = 4

        [container.dns]
        searchDomains = ["corp.local"]
        domain = "corp.local"   # stays
        nameservers = ["1.1.1.1"]

        [dns]
        domain = "test"
        """)
        XCTAssertEqual(ContainerConfigFile.containerDNSDefaults(in: out), defaults)
        defaults = ContainerDNSDefaults()
        let cleared = ContainerConfigFile.setContainerDNSDefaults(defaults, in: out)
        XCTAssertFalse(cleared.contains("nameservers"))
        XCTAssertFalse(cleared.contains("searchDomains"))
        XCTAssertTrue(cleared.contains("domain = \"corp.local\"   # stays"))
        XCTAssertTrue(cleared.contains("[dns]\ndomain = \"test\""))
    }

    func testSpacedAndQuotedSpellingsAreEditedInPlaceNeverDuplicated() {
        let spaced = "[ container . dns ]\nnameservers = [\"8.8.8.8\"]\n"
        let defaults = ContainerDNSDefaults(nameservers: ["1.1.1.1"])
        XCTAssertNil(ContainerConfigFile.unsupportedContainerDNSLayout(in: spaced))
        XCTAssertEqual(ContainerConfigFile.setContainerDNSDefaults(defaults, in: spaced),
                       "[ container . dns ]\nnameservers = [\"1.1.1.1\"]\n")
        XCTAssertEqual(ContainerConfigFile.containerDNSDefaults(in: spaced).nameservers, ["8.8.8.8"])

        let literalKey = "[container.dns]\n'nameservers' = ['8.8.8.8']\n\"options\" = [\"rotate\"]\n"
        XCTAssertEqual(ContainerConfigFile.setContainerDNSDefaults(defaults, in: literalKey),
                       "[container.dns]\nnameservers = [\"1.1.1.1\"]\n")
        XCTAssertEqual(ContainerConfigFile.containerDNSDefaults(in: literalKey),
                       ContainerDNSDefaults(nameservers: ["8.8.8.8"], options: ["rotate"]))

        for toml in ["'container'.dns.nameservers = [\"8.8.8.8\"]\n",
                     "[container]\n\"dns\" . nameservers = [\"8.8.8.8\"]\n",
                     "[container.dns]\nnameservers = []\n[ container.dns ]\n"] {
            XCTAssertNotNil(ContainerConfigFile.unsupportedContainerDNSLayout(in: toml), toml)
        }
    }

    func testAReplacedLineKeepsItsTrailingComment() {
        let toml = "[container.dns]\nnameservers = [\"8.8.8.8\"]  # office [main] resolver\noptions = [\"a#b\"]\n"
        let updated = ContainerConfigFile.setContainerDNSDefaults(
            ContainerDNSDefaults(nameservers: ["1.1.1.1"], options: ["rotate"]), in: toml)
        XCTAssertEqual(updated, "[container.dns]\nnameservers = [\"1.1.1.1\"]  # office [main] resolver\noptions = [\"rotate\"]\n")
    }

    func testControlCharactersAreNeverAccepted() {
        XCTAssertFalse(ValidationUtils.isValidIPAddress("1.1.1.1\u{0}\"]\n[x]"))
        XCTAssertFalse(ValidationUtils.isValidIPAddress("1.1.1.1\u{7}"))
        XCTAssertNotNil(ContainerDNSDefaults(nameservers: ["1.1.1.1\u{0}x"]).problem)
        XCTAssertNotNil(ContainerDNSDefaults(searchDomains: ["corp\u{0}.example"]).problem)
        XCTAssertNotNil(ContainerDNSDefaults(options: ["ndots:2\u{0}"]).problem)
    }

    func testKeepsCRLFLineEndings() {
        let input = "[container.dns]\r\ndomain = \"x\"\r\n"
        let out = ContainerConfigFile.setContainerDNSDefaults(ContainerDNSDefaults(nameservers: ["1.1.1.1"]), in: input)
        XCTAssertEqual(out, "[container.dns]\r\nnameservers = [\"1.1.1.1\"]\r\ndomain = \"x\"\r\n")
    }

    func testReadsTheCurrentValues() {
        XCTAssertEqual(ContainerConfigFile.containerDNSDefaults(in: ""), ContainerDNSDefaults())
        let toml = "[container.dns]\nnameservers = [ \"1.1.1.1\" , '8.8.8.8' ]\nsearchDomains = []\noptions = [\"ndots:2\"] # tuned\n"
        XCTAssertEqual(ContainerConfigFile.containerDNSDefaults(in: toml),
                       ContainerDNSDefaults(nameservers: ["1.1.1.1", "8.8.8.8"], searchDomains: [], options: ["ndots:2"]))
    }

    func testLayoutsLadaDoesNotEditAreRefused() {
        let refused = [
            "[container.dns]\nnameservers = [\n  \"1.1.1.1\",\n]\n",
            "[container]\ndns.nameservers = [\"1.1.1.1\"]\n",
            "[container]\ndns = { nameservers = [\"1.1.1.1\"] }\n",
            "container.dns.nameservers = [\"1.1.1.1\"]\n",
            "container = { cpus = 4 }\n",
            "[\"container\".dns]\nnameservers = []\n",
            "[container.dns]\noptions = []\n[container.dns]\nnameservers = []\n",
            "[container.dns]\nx = \"\"\"\nmulti\n\"\"\"\n",
            "[container.dns]\r\nnameservers = []\n"
        ]
        for toml in refused {
            XCTAssertNotNil(ContainerConfigFile.unsupportedContainerDNSLayout(in: toml), toml.debugDescription)
        }
        for safe in ["", "[container]\ncpus = 4\n", "[container.dns]\ndomain = \"x\"\n", "[dns]\ndomain = \"x\"\n",
                     "[kernel]\ndns.x = 1\n", "[container.dns]\nnameservers = [\"1.1.1.1\"]\n"] {
            XCTAssertNil(ContainerConfigFile.unsupportedContainerDNSLayout(in: safe), safe.debugDescription)
        }
    }

    // MARK: Capability

    func testOfferedFromContainer171() {
        let host = MockContainerRuntimeService().simulatedHost
        let old = RuntimeCapabilities(detectedVersion: SemanticVersion(major: 1, minor: 7, patch: 0), hostEnvironment: host)
        guard case .unsupported(let reason) = old.defaultContainerDNS else { return XCTFail("\(old.defaultContainerDNS)") }
        XCTAssertEqual(reason, "Default DNS for containers needs container 1.7.1 or newer (this Mac has 1.7.0).")
        let new = RuntimeCapabilities(detectedVersion: SemanticVersion(major: 1, minor: 7, patch: 1), hostEnvironment: host)
        XCTAssertEqual(new.defaultContainerDNS, .supported)
        let unknown = RuntimeCapabilities(detectedVersion: nil, hostEnvironment: host)
        XCTAssertFalse(unknown.defaultContainerDNS.isEnabledByDefault)
    }
}

@MainActor
final class ContainerDNSDefaultsAppStateTests: XCTestCase {
    private func makeState() -> AppState {
        AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
    }

    private func tempConfig(_ contents: String?) throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-cfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("container/config.toml")
        if let contents {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        return (dir, url)
    }

    func testSaveWritesTheTableAndAsksForARestart() throws {
        let (dir, url) = try tempConfig(nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = makeState()
        state.containerConfigURL = url
        let defaults = ContainerDNSDefaults(nameservers: ["1.1.1.1"], searchDomains: [], options: ["ndots:2"])
        XCTAssertTrue(state.saveContainerDNSDefaults(defaults))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       "[container.dns]\nnameservers = [\"1.1.1.1\"]\noptions = [\"ndots:2\"]\n")
        XCTAssertTrue(state.dnsDefaultNeedsRestart)
        XCTAssertEqual(state.loadContainerDNSDefaults(), defaults)
        XCTAssertEqual(state.activityEvents.first?.title, "Default DNS for Containers Saved")
    }

    func testSaveFollowsASymlinkAndKeepsTheFileMode() throws {
        let (dir, url) = try tempConfig(nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("dotfiles/config.toml")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[dns]\ndomain = \"test\"\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: real)
        let state = makeState()
        state.containerConfigURL = url
        XCTAssertTrue(state.saveContainerDNSDefaults(ContainerDNSDefaults(nameservers: ["1.1.1.1"])))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: url.path), real.path)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8),
                       "[dns]\ndomain = \"test\"\n\n[container.dns]\nnameservers = [\"1.1.1.1\"]\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int, 0o640)
    }

    func testInvalidValuesAndRefusedLayoutsAreNotWritten() throws {
        let original = "[container]\ndns.options = [\"x\"]\n"
        let (dir, url) = try tempConfig(original)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = makeState()
        state.containerConfigURL = url
        XCTAssertFalse(state.saveContainerDNSDefaults(ContainerDNSDefaults(nameservers: ["dns.google"])))
        XCTAssertEqual(state.activeError?.explanation, "Nameserver 'dns.google' isn't an IPv4 or IPv6 address.")
        XCTAssertFalse(state.saveContainerDNSDefaults(ContainerDNSDefaults(nameservers: ["1.1.1.1"])))
        XCTAssertTrue(state.activeError?.suggestedRemediation.contains("[container.dns]\nnameservers = [\"1.1.1.1\"]") ?? false)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original)
        XCTAssertFalse(state.dnsDefaultNeedsRestart)
    }
}

/// Output captured from container 1.7.1 on this project's test Mac.
final class RealOutput171Tests: XCTestCase {
    static let systemVersion = #"[{"appName":"container","buildType":"release","commit":"a15b46097aa4c2325da13c1fb5192b9274aab083","version":"1.7.1"},{"appName":"container-apiserver","buildType":"release","commit":"a15b46097aa4c2325da13c1fb5192b9274aab083","version":"1.7.1"}]"#
    static let systemProperties = #"{"build":{"cpus":2,"image":"ghcr.io/apple/container-builder-shim/builder:0.13.3","memory":"2048mb","rosetta":true},"container":{"cpus":4,"memory":"1gb"},"dns":{},"kernel":{"binaryPath":"opt/kata/share/kata-containers/vmlinux-6.18.56-208-debug","digest":"sha256:2c5bf7cde334ad5307d482f45cceda496f91c9b6b96f5278c47f4f4eac1bbae6","url":"https://github.com/kata-containers/kata-containers/releases/download/4.3.1/kata-static-4.3.1-arm64.tar.zst"},"machine":{"cpus":9,"homeMount":"rw","memory":"32gb","virtualization":false},"network":{},"registry":{"domain":"docker.io"},"vminit":{"image":"ghcr.io/apple/containerization/vminit:0.54.0"}}"#

    func testSystemVersionAndProperties() throws {
        let versions = try ContainerOutputParser.parseSystemVersions(jsonString: Self.systemVersion)
        XCTAssertEqual(versions.map(\.version), ["1.7.1", "1.7.1"])
        let version = try XCTUnwrap(SemanticVersion(parsing: "container CLI version 1.7.1 (build: release, commit: a15b460)"))
        XCTAssertEqual(version, SemanticVersion(major: 1, minor: 7, patch: 1))
        let props = try ContainerOutputParser.parseSystemProperties(jsonString: Self.systemProperties)
        XCTAssertEqual(props.build.image, "ghcr.io/apple/container-builder-shim/builder:0.13.3")
        XCTAssertEqual(props.kernel.binaryPath, "opt/kata/share/kata-containers/vmlinux-6.18.56-208-debug")
        XCTAssertEqual(props.vminit.image, "ghcr.io/apple/containerization/vminit:0.54.0")
        XCTAssertEqual(props.machine.cpus, 9)
    }
}
