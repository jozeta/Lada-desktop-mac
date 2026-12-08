import XCTest
@testable import Lada

final class DHCPLeasesParserTests: XCTestCase {
    /// Before every lease in the samples, so none has expired.
    private let past = Date(timeIntervalSince1970: 0)

    /// The format macOS writes to `/var/db/dhcpd_leases` (bootpd): unpadded hex octets after a
    /// `1,` hardware type, newest lease first.
    private let sample = """
    {
    \tname=ubuntu-dev
    \tip_address=192.168.64.7
    \thw_address=1,a2:b:3c:d4:5:e6
    \tidentifier=1,a2:b:3c:d4:5:e6
    \tlease=0x6756c1a2
    }
    {
    \tname=macos-test
    \tip_address=192.168.64.8
    \thw_address=1,de:ad:be:ef:0:1
    \tidentifier=ff,0:1:2:3
    \tlease=0x6756c000
    }
    """

    func testParsesMacOSLeaseFormat() {
        let map = DHCPLeasesParser.addresses(from: sample, now: past)
        XCTAssertEqual(map["a2:0b:3c:d4:05:e6"], "192.168.64.7")
        XCTAssertEqual(map["de:ad:be:ef:00:01"], "192.168.64.8")
        XCTAssertEqual(map.count, 2)
    }

    func testNormalisesMACAddresses() {
        XCTAssertEqual(DHCPLeasesParser.normalizedMAC("A2:B:3C:D4:5:E6"), "a2:0b:3c:d4:05:e6")
        XCTAssertEqual(DHCPLeasesParser.normalizedMAC("1,a2:b:3c:d4:5:e6"), "a2:0b:3c:d4:05:e6")
        XCTAssertNil(DHCPLeasesParser.normalizedMAC("a2:b:3c"))
        XCTAssertNil(DHCPLeasesParser.normalizedMAC("zz:0b:3c:d4:05:e6"))
        XCTAssertNil(DHCPLeasesParser.normalizedMAC("a2:0b:3c:d4:05:e6:77"))
        XCTAssertNil(DHCPLeasesParser.normalizedMAC("a2:0b:3c:d4:05:1e6"))
    }

    func testNewestLeaseWinsForTheSameMAC() {
        let text = """
        {
        \tip_address=192.168.64.20
        \thw_address=1,a2:b:3c:d4:5:e6
        \tlease=0x60000000
        }
        {
        \tip_address=192.168.64.21
        \thw_address=1,a2:b:3c:d4:5:e6
        \tlease=0x70000000
        }
        """
        XCTAssertEqual(DHCPLeasesParser.addresses(from: text, now: past)["a2:0b:3c:d4:05:e6"], "192.168.64.21")
    }

    func testMalformedBlocksAreIgnored() {
        let text = """
        garbage before
        {
        \tip_address=not-an-ip
        \thw_address=1,a2:b:3c:d4:5:e6
        }
        {
        \tip_address=192.168.64.300
        \thw_address=1,a2:b:3c:d4:5:e7
        }
        {
        \tip_address=192.168.64.9
        }
        {
        \thw_address=1,a2:b:3c:d4:5:e8
        }
        {
        \tip_address=192.168.64.10
        \thw_address=1,a2:b:3c:d4:5:e9
        {
        \tip_address=192.168.64.11
        \thw_address=1,a2:b:3c:d4:5:ea
        }
        }}}
        """
        let map = DHCPLeasesParser.addresses(from: text, now: past)
        // Only the last block is whole: an unclosed block is dropped when the next one opens.
        XCTAssertEqual(map, ["a2:0b:3c:d4:05:ea": "192.168.64.11"])
        XCTAssertEqual(DHCPLeasesParser.addresses(from: "", now: past), [:])
        XCTAssertEqual(DHCPLeasesParser.addresses(from: "{", now: past), [:])
    }

    func testOversizeInputIsCapped() {
        let block = "{\n\tip_address=192.168.64.7\n\thw_address=1,a2:b:3c:d4:5:e6\n}\n"
        let late = "{\n\tip_address=192.168.64.99\n\thw_address=1,a2:b:3c:d4:5:ff\n}\n"
        let filler = String(repeating: "x", count: DHCPLeasesParser.maximumBytes)
        let map = DHCPLeasesParser.addresses(from: block + filler + late, now: past)
        XCTAssertEqual(map["a2:0b:3c:d4:05:e6"], "192.168.64.7")
        XCTAssertNil(map["a2:0b:3c:d4:05:ff"], "text past the cap is not read")
    }

    func testReadingAMissingFileGivesNoAddresses() {
        XCTAssertEqual(DHCPLeasesParser.read(from: URL(fileURLWithPath: "/nonexistent/lada/dhcpd_leases")), [:])
    }

    func testReadsAFileFromDisk() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lada-leases-\(UUID().uuidString)")
        try sample.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(DHCPLeasesParser.read(from: url, now: past)["a2:0b:3c:d4:05:e6"], "192.168.64.7")
    }

    func testMatchesVMMACFilesToLeases() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-macs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let known = UUID(), unknown = UUID(), junk = UUID(), missing = UUID()
        try "a2:0b:3c:d4:05:e6\n".write(to: dir.appendingPathComponent("a"), atomically: true, encoding: .utf8)
        try "11:22:33:44:55:66".write(to: dir.appendingPathComponent("b"), atomically: true, encoding: .utf8)
        try "not a mac".write(to: dir.appendingPathComponent("c"), atomically: true, encoding: .utf8)
        let map = DHCPLeasesParser.addresses(
            forMACFiles: [(known, dir.appendingPathComponent("a")), (unknown, dir.appendingPathComponent("b")),
                          (junk, dir.appendingPathComponent("c")), (missing, dir.appendingPathComponent("none"))],
            leases: DHCPLeasesParser.addresses(from: sample, now: past))
        XCTAssertEqual(map, [known: "192.168.64.7"])
    }

    /// vmnet's DHCP (private VM networks) drops leading zeros per octet too; the VM's MAC file
    /// keeps them. Both sides are normalized before matching.
    func testPrivateNetworkLeaseMatchesAZeroPaddedMACFile() throws {
        let lease = "{\n\tname=lab-vm\n\tip_address=192.168.70.2\n\thw_address=1,36:37:1:75:90:23\n\tlease=0x6756c1a2\n}\n"
        let leases = DHCPLeasesParser.addresses(from: lease, now: past)
        XCTAssertEqual(leases["36:37:01:75:90:23"], "192.168.70.2")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lada-mac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try "36:37:01:75:90:23".write(to: file, atomically: true, encoding: .utf8)
        let id = UUID()
        XCTAssertEqual(DHCPLeasesParser.addresses(forMACFiles: [(id, file)], leases: leases), [id: "192.168.70.2"])
        XCTAssertEqual(DHCPLeasesParser.normalizedMAC("36:37:1:75:90:23"), DHCPLeasesParser.normalizedMAC("36:37:01:75:90:23"))
    }

    @MainActor
    func testMockReportsTheSampleLinuxVMAddressOnlyWhileItRuns() async throws {
        let service = MockVirtualMachineService.withSampleMachines()
        let linux = MockVirtualMachineService.sampleLinuxAddress
        var addresses = await service.networkAddresses()
        XCTAssertEqual(addresses, [linux.id: linux.ip])
        try await service.forceStop(id: linux.id)
        addresses = await service.networkAddresses()
        XCTAssertEqual(addresses, [:])
    }

    func testExpiredLeasesAreSkipped() {
        let text = """
        {
        \tip_address=192.168.64.30
        \thw_address=1,a2:b:3c:d4:5:e6
        \tlease=0x60000000
        }
        {
        \tip_address=192.168.64.31
        \thw_address=1,a2:b:3c:d4:5:e7
        \tlease=0x70000000
        }
        """
        let now = Date(timeIntervalSince1970: Double(0x68000000))
        XCTAssertEqual(DHCPLeasesParser.addresses(from: text, now: now), ["a2:0b:3c:d4:05:e7": "192.168.64.31"])
    }

    func testReadRefusesAFileThatIsNotARegularFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lada-fifo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("leases")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        // Would block forever if opened for reading.
        XCTAssertEqual(DHCPLeasesParser.read(from: fifo), [:])
        XCTAssertEqual(DHCPLeasesParser.read(from: dir), [:])
    }
}
