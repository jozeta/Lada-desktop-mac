import XCTest
@testable import Lada

final class VMImageCatalogTests: XCTestCase {
    // MARK: Checksum lists

    func testGNULinesParse() {
        let text = """
        c9aa567e6560b2eddae3af03fc686002e35b6fee96f97fd5df3271e846439fdd *ubuntu-26.04-live-server-arm64.iso
        f4e05f67b5c74e3ff7b24c2a8f889960f9eb31fe0c1ac8513d27d5656958b6b3  debian-13.8.0-arm64-netinst.iso
        not a checksum line
        """
        let parsed = ChecksumListParser.parse(text)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].fileName, "ubuntu-26.04-live-server-arm64.iso")
        XCTAssertEqual(parsed[0].hash, "c9aa567e6560b2eddae3af03fc686002e35b6fee96f97fd5df3271e846439fdd")
        XCTAssertEqual(parsed[1].fileName, "debian-13.8.0-arm64-netinst.iso")
        XCTAssertEqual(parsed[1].hash, "f4e05f67b5c74e3ff7b24c2a8f889960f9eb31fe0c1ac8513d27d5656958b6b3")
    }

    func testBSDLineParses() {
        let text = """
        -----BEGIN PGP SIGNED MESSAGE-----
        Hash: SHA256

        # Fedora-Workstation-Live-43-1.6.aarch64.iso: 2487345152 bytes
        SHA256 (Fedora-Workstation-Live-43-1.6.aarch64.iso) = 73e91eb64022b59ed0b19fb706dc2053034dc0abbaec03f59fc7754a29777cfb
        """
        let parsed = ChecksumListParser.parse(text)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].fileName, "Fedora-Workstation-Live-43-1.6.aarch64.iso")
        XCTAssertEqual(parsed[0].hash, "73e91eb64022b59ed0b19fb706dc2053034dc0abbaec03f59fc7754a29777cfb")
    }

    func testPathInNameRejected() {
        let hash = String(repeating: "a", count: 64)
        let text = "\(hash) *../evil.iso\n\(hash)  sub/dir.iso\nSHA256 (x/y.iso) = \(hash)\n"
        XCTAssertTrue(ChecksumListParser.parse(text).isEmpty)
    }

    // MARK: Linux resolution

    private func list(_ names: [String]) -> [(fileName: String, hash: String)] {
        names.map { ($0, String(repeating: "b", count: 64)) }
    }

    func testNewestPointReleaseWins() throws {
        let pattern = LinuxImageSource.all.first { $0.id == "ubuntu-24.04-server" }!.filePattern
        let picked = LinuxCatalogResolver.newest(in: list([
            "ubuntu-24.04.3-live-server-arm64.iso",
            "ubuntu-24.04.5-live-server-arm64.iso",
            "ubuntu-24.04.4-live-server-arm64.iso"
        ]), matching: pattern)
        XCTAssertEqual(picked?.fileName, "ubuntu-24.04.5-live-server-arm64.iso")
    }

    func testPlainVersionParses() {
        let pattern = LinuxImageSource.all.first { $0.id == "ubuntu-26.04-desktop" }!.filePattern
        let picked = LinuxCatalogResolver.newest(in: list(["ubuntu-26.04-desktop-arm64.iso"]), matching: pattern)
        XCTAssertEqual(picked?.fileName, "ubuntu-26.04-desktop-arm64.iso")
    }

    func testPlainAndPointReleaseCompare() {
        let pattern = LinuxImageSource.all.first { $0.id == "ubuntu-26.04-desktop" }!.filePattern
        let picked = LinuxCatalogResolver.newest(in: list([
            "ubuntu-26.04-desktop-arm64.iso", "ubuntu-26.04.1-desktop-arm64.iso"
        ]), matching: pattern)
        XCTAssertEqual(picked?.fileName, "ubuntu-26.04.1-desktop-arm64.iso")
    }

    func testLargememVariantNotMatched() {
        let pattern = LinuxImageSource.all.first { $0.id == "ubuntu-26.04-server" }!.filePattern
        let picked = LinuxCatalogResolver.newest(in: list([
            "ubuntu-26.04-live-server-arm64+largemem.iso"
        ]), matching: pattern)
        XCTAssertNil(picked)
    }

    func testFedoraMinorVersionsCompareNumerically() {
        let pattern = LinuxImageSource.all.first { $0.id == "fedora-workstation-43" }!.filePattern
        let picked = LinuxCatalogResolver.newest(in: list([
            "Fedora-Workstation-Live-43-1.6.aarch64.iso", "Fedora-Workstation-Live-43-1.10.aarch64.iso"
        ]), matching: pattern)
        XCTAssertEqual(picked?.fileName, "Fedora-Workstation-Live-43-1.10.aarch64.iso")
    }

    func testLinuxSourcesTable() {
        XCTAssertEqual(LinuxImageSource.all.map(\.id), [
            "ubuntu-26.04-desktop", "ubuntu-26.04-server", "ubuntu-24.04-server",
            "fedora-workstation-43", "fedora-server-45", "debian-13-netinst",
            "rocky-10-minimal", "almalinux-10-minimal", "opensuse-leap-16.1", "opensuse-tumbleweed",
            "alpine-virt", "kali-installer", "nixos-26.11-minimal"
        ])
        let fedora = LinuxImageSource.all.first { $0.id == "fedora-workstation-43" }
        XCTAssertNil(fedora?.checksumListURL)
        for source in LinuxImageSource.all {
            XCTAssertEqual(source.folderURL.scheme, "https")
            if let url = source.checksumListURL { XCTAssertEqual(url.scheme, "https") }
        }
        XCTAssertEqual(
            LinuxImageSource.all.first { $0.id == "debian-13-netinst" }?.checksumListURL?.absoluteString,
            "https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/SHA256SUMS")
    }

    // MARK: macOS

    func testMesuParsesThreeBuildsWithSHA1() {
        let entries = MacOSRestoreCatalog.parseMesu(Data(Self.mesuFixture.utf8))
        XCTAssertEqual(Set(entries.map(\.build)), ["26B131", "26B7131", "26B8132"])
        XCTAssertEqual(entries.count, 3)
        for entry in entries {
            XCTAssertEqual(entry.kind, .macOS)
            XCTAssertEqual(entry.version, "27.2.1")
            XCTAssertEqual(entry.downloadURL.host, "updates.cdn-apple.com")
            XCTAssertNil(entry.sizeBytes)
        }
        let first = entries.first { $0.build == "26B131" }
        XCTAssertEqual(first?.checksum, .sha1("834e8fd6d68520b2cabf0dc66cea28c2fc1462df"))
        XCTAssertEqual(first?.id, "macos-27.2.1-26B131")
        XCTAssertEqual(first?.fileName, "UniversalMac_27.2.1_26B131_Restore.ipsw")
    }

    func testMesuGarbageGivesNoEntries() {
        XCTAssertTrue(MacOSRestoreCatalog.parseMesu(Data("nope".utf8)).isEmpty)
    }

    func testHostFilterHidesNewerMajors() {
        let current = MacOSRestoreCatalog.parseMesu(Data(Self.mesuFixture.utf8))
        let offered = MacOSRestoreCatalog.offered(current: current, builtIn: MacOSRestoreCatalog.builtIn, hostMajor: 15)
        XCTAssertEqual(offered.map(\.version), ["15.6.1", "14.6.1", "13.6", "12.6"])
        let all = MacOSRestoreCatalog.offered(current: current, builtIn: MacOSRestoreCatalog.builtIn, hostMajor: 27)
        XCTAssertEqual(all.count, 8)
        XCTAssertEqual(all.first?.version, "27.2.1")
        XCTAssertEqual(Set(all.map(\.build)).count, all.count)
    }

    func testBuiltInTableIsVerbatim() throws {
        XCTAssertEqual(MacOSRestoreCatalog.builtIn.map(\.version), ["26.6.2", "15.6.1", "14.6.1", "13.6", "12.6"])
        let entry = try XCTUnwrap(MacOSRestoreCatalog.builtIn.first { $0.version == "14.6.1" })
        XCTAssertEqual(entry.build, "23G93")
        XCTAssertEqual(entry.sizeBytes, 14_790_601_661)
        XCTAssertEqual(entry.checksum, .sha1("eb53bb5843675c4ab86765353322841941926c90"))
        XCTAssertEqual(entry.downloadURL.absoluteString, "https://updates.cdn-apple.com/2024SummerFCS/fullrestores/062-52859/932E0A8F-6644-4759-82DA-F8FA8DEA806A/UniversalMac_14.6.1_23G93_Restore.ipsw")
        XCTAssertEqual(entry.id, "macos-14.6.1-23G93")
        for item in MacOSRestoreCatalog.builtIn {
            XCTAssertEqual(item.downloadURL.host, "updates.cdn-apple.com")
            XCTAssertEqual(item.fileName, item.downloadURL.lastPathComponent)
        }
    }

    // Trimmed copy of Apple's public VM restore catalog (three 27.2.1 builds; the first entry has no hash).
    private static let mesuFixture = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>MobileDeviceSoftwareVersionsByVersion</key>
  <dict>
    <key>1</key>
    <dict>
      <key>MobileDeviceSoftwareVersions</key>
      <dict>
        <key>VirtualMac2,1</key>
        <dict>
          <key>26B131</key>
          <dict>
            <key>Restore</key>
            <dict>
              <key>BuildVersion</key>
              <string>26B131</string>
              <key>DocumentationURL</key>
              <string></string>
              <key>FirmwareURL</key>
              <string>https://updates.cdn-apple.com/2026FallFCS/c202a724-db7e-4d56-917b-110aa0226507/UniversalMac_27.2.1_26B131_Restore.ipsw</string>
              <key>ProductVersion</key>
              <string>27.2.1</string>
            </dict>
          </dict>
        </dict>
        <key>Macmini9,1</key>
        <dict>
          <key>26B131</key>
          <dict>
            <key>Restore</key>
            <dict>
              <key>BuildVersion</key>
              <string>26B131</string>
              <key>DocumentationURL</key>
              <string></string>
              <key>FirmwareSHA1</key>
              <string>834e8fd6d68520b2cabf0dc66cea28c2fc1462df</string>
              <key>FirmwareURL</key>
              <string>https://updates.cdn-apple.com/2026FallFCS/c202a724-db7e-4d56-917b-110aa0226507/UniversalMac_27.2.1_26B131_Restore.ipsw</string>
              <key>ProductVersion</key>
              <string>27.2.1</string>
            </dict>
          </dict>
        </dict>
        <key>Mac18,1</key>
        <dict>
          <key>26B7131</key>
          <dict>
            <key>Restore</key>
            <dict>
              <key>BuildVersion</key>
              <string>26B7131</string>
              <key>DocumentationURL</key>
              <string></string>
              <key>FirmwareSHA1</key>
              <string>9f70a928d8f5bd17bcf5a2e238174e5565fc5b36</string>
              <key>FirmwareURL</key>
              <string>https://updates.cdn-apple.com/2026FallFCS/d3822605-65a8-438c-bc83-82f1ec77e9ca/UniversalMac_27.2.1_26B7131_Restore.ipsw</string>
              <key>ProductVersion</key>
              <string>27.2.1</string>
            </dict>
          </dict>
        </dict>
        <key>Mac17,10</key>
        <dict>
          <key>26B8132</key>
          <dict>
            <key>Restore</key>
            <dict>
              <key>BuildVersion</key>
              <string>26B8132</string>
              <key>DocumentationURL</key>
              <string></string>
              <key>FirmwareSHA1</key>
              <string>fbd55ffa2531fa3dccb7b7666fd8baa2fd1d1d50</string>
              <key>FirmwareURL</key>
              <string>https://updates.cdn-apple.com/2026FallFCS/ca5a1489-416d-4d75-a33a-0214da765fd7/UniversalMac_27.2.1_26B8132_Restore.ipsw</string>
              <key>ProductVersion</key>
              <string>27.2.1</string>
            </dict>
          </dict>
        </dict>
      </dict>
    </dict>
  </dict>
</dict>
</plist>
"""

    // MARK: More distributions (1.32)

    private func source(_ id: String) throws -> LinuxImageSource {
        try XCTUnwrap(LinuxImageSource.all.first { $0.id == id }, id)
    }

    private func picks(_ id: String, _ names: [String]) throws -> String? {
        LinuxCatalogResolver.newest(in: list(names), matching: try source(id).filePattern)?.fileName
    }

    /// File names as each publisher's checksum file or folder lists them (checked 2026-12-13).
    func testEachNewSourcePicksItsInstaller() throws {
        XCTAssertEqual(try picks("fedora-server-45", [
            "Fedora-Server-dvd-aarch64-45-1.4.iso", "Fedora-Server-netinst-aarch64-45-1.4.iso"
        ]), "Fedora-Server-netinst-aarch64-45-1.4.iso")
        XCTAssertEqual(try picks("rocky-10-minimal", [
            "Rocky-10.3-20261113.0-aarch64-minimal.iso", "Rocky-10.3-aarch64-minimal.iso",
            "Rocky-10-latest-aarch64-minimal.iso", "Rocky-10.3-aarch64-dvd1.iso", "Rocky-10.2-aarch64-minimal.iso"
        ]), "Rocky-10.3-aarch64-minimal.iso")
        XCTAssertEqual(try picks("almalinux-10-minimal", [
            "AlmaLinux-10.3-aarch64-minimal.iso", "AlmaLinux-10-latest-aarch64-minimal.iso", "AlmaLinux-10.3-aarch64-boot.iso"
        ]), "AlmaLinux-10.3-aarch64-minimal.iso")
        XCTAssertEqual(try picks("opensuse-leap-16.1", [
            "Leap-16.1-offline-installer-aarch64.install.iso", "Leap-16.1-online-installer-aarch64.install.iso"
        ]), "Leap-16.1-offline-installer-aarch64.install.iso")
        XCTAssertEqual(try picks("opensuse-tumbleweed", [
            "openSUSE-Tumbleweed-NET-aarch64-Snapshot20261207-Media.iso", "openSUSE-MicroOS-DVD-aarch64-Snapshot20261207-Media.iso"
        ]), "openSUSE-Tumbleweed-NET-aarch64-Snapshot20261207-Media.iso")
        XCTAssertEqual(try picks("alpine-virt", [
            "alpine-virt-3.25.0-aarch64.iso", "alpine-virt-3.25.0_rc2-aarch64.iso", "alpine-standard-3.25.0-aarch64.iso",
            "alpine-virt-3.24.4-aarch64.iso"
        ]), "alpine-virt-3.25.0-aarch64.iso")
        XCTAssertEqual(try picks("kali-installer", [
            "kali-linux-2026.3-installer-arm64.iso", "kali-linux-2026.3-installer-netinst-arm64.iso",
            "kali-linux-2026.3-live-arm64.iso", "kali-linux-2026.3-installer-arm64.iso.torrent"
        ]), "kali-linux-2026.3-installer-arm64.iso")
        XCTAssertEqual(try picks("nixos-26.11-minimal", [
            "nixos-minimal-26.11.2320.ff8c1669a92f-aarch64-linux.iso", "nixos-minimal-26.11.2320.ff8c1669a92f-x86_64-linux.iso"
        ]), "nixos-minimal-26.11.2320.ff8c1669a92f-aarch64-linux.iso")
    }

    func testEveryNewSourceIsOnTheAllowlist() throws {
        for source in LinuxImageSource.all {
            XCTAssertTrue(VMImageNetworkPolicy.allows(source.folderURL), source.id)
            if let url = source.checksumListURL { XCTAssertTrue(VMImageNetworkPolicy.allows(url), source.id) }
        }
        XCTAssertEqual(try source("opensuse-leap-16.1").algorithm, .sha512)
        XCTAssertEqual(try source("alpine-virt").checksum, .perFile(suffix: ".sha256"))
        XCTAssertEqual(try source("fedora-server-45").checksum, .folderChecksumFile)
        XCTAssertEqual(try source("nixos-26.11-minimal").checksumListURL?.absoluteString,
                       "https://channels.nixos.org/nixos-26.11/latest-nixos-minimal-aarch64-linux.iso.sha256")
    }

    func testSHA512ListsParse() {
        let hash = String(repeating: "3f", count: 64)
        let parsed = ChecksumListParser.parse("\(hash)  Leap-16.1-offline-installer-aarch64.install.iso\n", algorithm: .sha512)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.hash, hash)
        let bsd = ChecksumListParser.parse("SHA512 (a.iso) = \(hash.uppercased())\n", algorithm: .sha512)
        XCTAssertEqual(bsd.first?.fileName, "a.iso")
        XCTAssertEqual(bsd.first?.hash, hash)
        // A SHA-256 line isn't read as SHA-512, nor the other way round.
        XCTAssertTrue(ChecksumListParser.parse("\(String(repeating: "a", count: 64))  a.iso", algorithm: .sha512).isEmpty)
        XCTAssertTrue(ChecksumListParser.parse("\(hash)  a.iso").isEmpty)
    }

    func testSHA512FileHash() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lada-sha512-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let abc = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
        XCTAssertTrue(try FileHasher.hash(of: url, algorithm: .sha512(abc.uppercased())))
        XCTAssertFalse(try FileHasher.hash(of: url, algorithm: .sha512(String(repeating: "0", count: 128))))
    }

    func testNewestFileInAFolderListing() {
        let html = """
        <a href="alpine-virt-3.24.4-aarch64.iso">x</a>
        <a href="./alpine-virt-3.25.0-aarch64.iso">x</a>
        <a href="alpine-virt-3.25.0-aarch64.iso.sha256">x</a>
        <a href="alpine-virt-3.25.0_rc2-aarch64.iso">x</a>
        <a href="../evil/alpine-virt-9.9.9-aarch64.iso">x</a>
        """
        XCTAssertEqual(VMImageCatalogComposer.newestFile(inFolderListing: html, matching: #"alpine-virt-\d+\.\d+\.\d+-aarch64\.iso"#),
                       "alpine-virt-3.25.0-aarch64.iso")
        XCTAssertNil(VMImageCatalogComposer.newestFile(inFolderListing: "<html></html>", matching: ".*"))
    }

    /// NixOS's channel hands the checksum out from its release folder: the image is downloaded from there.
    func testEntryUsesTheFolderTheChecksumCameFrom() throws {
        let folder = URL(string: "https://releases.nixos.org/nixos/26.11/nixos-26.11.2320.ff8c1669a92f/")!
        let name = "nixos-minimal-26.11.2320.ff8c1669a92f-aarch64-linux.iso"
        let entry = VMImageCatalogComposer.linuxEntry(source: try source("nixos-26.11-minimal"), fileName: name,
                                                      hash: String(repeating: "e", count: 64), folder: folder)
        XCTAssertEqual(entry.downloadURL.absoluteString, folder.absoluteString + name)
        XCTAssertEqual(entry.version, "26.11.2320")
        let leap = VMImageCatalogComposer.linuxEntry(source: try source("opensuse-leap-16.1"),
                                                     fileName: "Leap-16.1-offline-installer-aarch64.install.iso",
                                                     hash: String(repeating: "f", count: 128))
        XCTAssertEqual(leap.checksum, .sha512(String(repeating: "f", count: 128)))
        XCTAssertEqual(leap.version, "16.1")
    }

    func testOnlyPublisherRedirectsAreFollowedForChecksums() {
        func redirect(_ from: String, _ to: String) -> Bool {
            VMImageNetworkPolicy.allowsRedirect(from: URL(string: from), to: URL(string: to), purpose: .trustAnchor)
        }
        XCTAssertTrue(redirect("https://channels.nixos.org/nixos-26.11/latest-nixos-minimal-aarch64-linux.iso.sha256",
                               "https://releases.nixos.org/nixos/26.11/nixos-26.11.2320.ff8c1669a92f/x.iso.sha256"))
        XCTAssertTrue(redirect("https://download.opensuse.org/ports/aarch64/tumbleweed/iso/openSUSE-Tumbleweed-NET-aarch64-Current.iso.sha256",
                               "https://download.opensuse.org/ports/aarch64/tumbleweed/iso/x-Media.iso.sha256"))
        XCTAssertFalse(redirect("https://download.opensuse.org/a.sha256", "https://mirror.example.org/a.sha256"))
        XCTAssertFalse(redirect("https://channels.nixos.org/a.sha256", "http://releases.nixos.org/a.sha256"))
        XCTAssertFalse(redirect("https://channels.nixos.org/a.sha256", "https://evil.example.com/a.sha256"))
        XCTAssertFalse(redirect("https://cdimage.debian.org/SHA256SUMS", "https://cdimage.debian.org/other/SHA256SUMS"))
        // Images from openSUSE's download host go to its HTTPS mirrors, as Debian's do.
        XCTAssertTrue(VMImageNetworkPolicy.allowsRedirect(
            from: URL(string: "https://download.opensuse.org/distribution/leap/16.1/offline/x.iso"),
            to: URL(string: "https://ftp.acc.umu.se/mirror/opensuse.org/x.iso"), purpose: .image))
    }

    // MARK: Windows

    func testWindowsIsListedAsUnsupportedWithItsReason() {
        let windows = VMUnsupportedSystem.windows11
        XCTAssertEqual(windows.title, "Windows 11 on Arm")
        XCTAssertTrue(windows.reason.contains("Apple's Virtualization framework doesn't support Windows"), windows.reason)
        XCTAssertTrue(windows.reason.contains("TPM 2.0"), windows.reason)
        XCTAssertLessThanOrEqual(windows.summary.count, 110, "fits the card's two lines")
        XCTAssertEqual(windows.linkURL.host, "www.microsoft.com")
        XCTAssertEqual(windows.linkURL.scheme, "https")
        XCTAssertEqual(VMUnsupportedSystem.all, [windows])
    }
}
