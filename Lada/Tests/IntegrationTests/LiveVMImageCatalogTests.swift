import XCTest
@testable import Lada

/// Opt-in: resolves the VM Library catalog against the publishers' servers (checksum files,
/// folder listings and HEAD requests for sizes; no image is downloaded). Skipped unless
/// `LADA_LIVE_VM_CATALOG` is set:
///
///     LADA_LIVE_VM_CATALOG=1 swift test --filter LiveVMImageCatalogTests
final class LiveVMImageCatalogTests: XCTestCase {
    func testEveryLinuxSourceResolvesWithAMeasuredSize() async throws {
        guard ProcessInfo.processInfo.environment["LADA_LIVE_VM_CATALOG"] != nil else {
            throw XCTSkip("Set LADA_LIVE_VM_CATALOG=1 to resolve the catalog online.")
        }
        let fetch = try await VMImageCatalogLoader.fetch()
        var lines: [String] = []
        for source in LinuxImageSource.all {
            guard let entry = fetch.linux.first(where: { $0.id == source.id }) else {
                XCTFail("\(source.id) didn't resolve")
                continue
            }
            XCTAssertTrue(VMImageNetworkPolicy.allows(entry.downloadURL), entry.downloadURL.absoluteString)
            XCTAssertNotNil(entry.sizeBytes, "\(source.id): no Content-Length")
            lines.append("CATALOG \(entry.id) \(entry.version) \(entry.downloadURL.absoluteString) \(entry.sizeBytes.map(String.init) ?? "?") \(entry.checksum)")
        }
        print(lines.joined(separator: "\n"))
    }
}
