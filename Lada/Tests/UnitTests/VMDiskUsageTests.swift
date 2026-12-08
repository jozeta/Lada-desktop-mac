import XCTest
@testable import Lada

/// The VM Overview's disk tile: what VM bundles really take on disk.
final class VMDiskUsageTests: XCTestCase {
    func testMeasuresAllocatedBytesOfExistingBundlesOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vm-disk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("a.ladavm", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 200_000).write(to: bundle.appendingPathComponent("disk.img"))
        try Data(repeating: 1, count: 50_000).write(to: bundle.appendingPathComponent("nested/aux.img"))
        let gone = root.appendingPathComponent("missing.ladavm", isDirectory: true)

        let bytes = try XCTUnwrap(VMDiskUsage.allocatedBytes(ofBundles: [bundle, gone]))
        XCTAssertGreaterThanOrEqual(bytes, 250_000, "both files count")
        XCTAssertLessThan(bytes, 1_000_000)
        XCTAssertNil(VMDiskUsage.allocatedBytes(ofBundles: [gone]), "nothing on disk is not measured, not zero")
        XCTAssertNil(VMDiskUsage.allocatedBytes(ofBundles: []))
    }

    func testSparseDiskCountsWhatIsAllocatedNotItsSize() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vm-sparse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let disk = root.appendingPathComponent("disk.img")
        FileManager.default.createFile(atPath: disk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: disk)
        try handle.truncate(atOffset: 10_000_000_000)
        try handle.close()
        let bytes = try XCTUnwrap(VMDiskUsage.allocatedBytes(ofBundles: [root]))
        XCTAssertLessThan(bytes, 10_000_000, "an empty 10 GB sparse disk takes almost nothing")
    }
}
