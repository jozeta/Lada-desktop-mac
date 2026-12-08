import XCTest
@testable import Lada

final class FileHasherTests: XCTestCase {
    private var file: URL!

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("lada-hash-\(UUID().uuidString).bin")
        try Data("hello world\n".utf8).write(to: file)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: file)
    }

    func testMatchesKnownSHA256() throws {
        XCTAssertTrue(try FileHasher.hash(of: file, algorithm: .sha256("a948904f2f0f479b8f8197694b30184b0d2ed1c1cd2a1ec0fb85d299a192a447")))
    }

    func testMatchesKnownSHA1IgnoringCase() throws {
        XCTAssertTrue(try FileHasher.hash(of: file, algorithm: .sha1("22596363B3DE40B06F981FB85D82312E8C0ED511")))
    }

    func testRejectsOneByteChange() throws {
        try Data("hello world!".utf8).write(to: file)
        XCTAssertFalse(try FileHasher.hash(of: file, algorithm: .sha256("a948904f2f0f479b8f8197694b30184b0d2ed1c1cd2a1ec0fb85d299a192a447")))
        XCTAssertFalse(try FileHasher.hash(of: file, algorithm: .sha1("22596363b3de40b06f981fb85d82312e8c0ed511")))
    }

    func testHashesAcrossChunkBoundaries() throws {
        // Larger than one 1 MB chunk, so the streaming path is exercised.
        try Data(repeating: 0x61, count: 1_048_576 + 3).write(to: file)
        XCTAssertTrue(try FileHasher.hash(of: file, algorithm: .sha256("f5e25b6b994188fdb721357d459785dc479934edfd40f95658a45ab2ce2d8027")))
    }

    func testStopsWhenCancelled() throws {
        try Data(repeating: 0x61, count: 3 * 1_048_576).write(to: file)
        XCTAssertThrowsError(try FileHasher.hash(of: file, algorithm: .sha1(String(repeating: "0", count: 40)), isCancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testMissingFileThrows() {
        XCTAssertThrowsError(try FileHasher.hash(of: file.appendingPathExtension("gone"), algorithm: .sha1(String(repeating: "0", count: 40))))
    }
}
