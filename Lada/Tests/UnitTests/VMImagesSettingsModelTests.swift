import XCTest
@testable import Lada

/// The VM image list in Settings → VM Images and the VM Library page: one row per image, with its
/// status, size and the actions it offers.
final class VMImagesSettingsModelTests: XCTestCase {
    private func catalogEntry(_ id: String, kind: VMKind = .linux, name: String? = nil, size: Int64?, build: String? = nil) -> VMImageCatalogEntry {
        VMImageCatalogEntry(
            id: id, kind: kind, displayName: name ?? id, version: "1", build: build,
            downloadURL: URL(fileURLWithPath: "/x/\(id)"), fileName: "\(id).iso", sizeBytes: size,
            checksum: .sha256(String(repeating: "0", count: 64)))
    }

    private func libraryEntry(
        catalogID: String? = nil, kind: VMKind = .linux, name: String, fileName: String? = nil, customPath: String? = nil,
        size: Int64? = nil, custom: Bool = false
    ) -> VMImageLibraryEntry {
        VMImageLibraryEntry(
            id: UUID(), catalogID: catalogID, kind: kind, displayName: name, version: nil, fileName: fileName,
            customPath: customPath, checksum: nil, sizeBytes: size, addedAt: Date(), isCustom: custom)
    }

    private func rows(
        catalog: [VMImageCatalogEntry], library: [VMImageLibraryEntry] = [],
        downloads: [String: VMImageDownloadState] = [:], missing: Set<UUID> = []
    ) -> [String: VMLibraryRow] {
        let list = VMLibraryModel.rows(catalog: catalog, library: library, downloads: downloads,
                                       isMissing: { missing.contains($0.id) })
        return Dictionary(list.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func testDownloadedImageOffersDelete() {
        let ubuntu = catalogEntry("ubuntu-26.04-desktop", name: "Ubuntu", size: 2_900_000_000)
        let stored = libraryEntry(catalogID: ubuntu.id, name: "Ubuntu", fileName: "u.iso", size: 2_900_000_000)
        let row = rows(catalog: [ubuntu], library: [stored])["Ubuntu"]
        XCTAssertEqual(row?.statusText, "Downloaded")
        XCTAssertEqual(row?.detail, "Linux · 2.9 GB")
        XCTAssertEqual(row?.actions, [.delete(stored.id)])
        XCTAssertEqual(row?.actions.first?.title, "Delete")
    }

    func testImageNotDownloadedOffersDownloadWithItsSizeOrSizeUnknown() {
        let sized = catalogEntry("ubuntu-26.04-desktop", name: "Ubuntu", size: 2_900_000_000)
        let unsized = catalogEntry("debian-13-netinst", name: "Debian", size: nil)
        let list = rows(catalog: [sized, unsized])
        XCTAssertEqual(list["Ubuntu"]?.statusText, "Not downloaded")
        XCTAssertEqual(list["Ubuntu"]?.detail, "Linux · 2.9 GB")
        XCTAssertEqual(list["Ubuntu"]?.actions, [.download(sized.id)])
        XCTAssertEqual(list["Ubuntu"]?.actions.first?.title, "Download")
        XCTAssertEqual(list["Debian"]?.detail, "Linux · size unknown")
        XCTAssertEqual(list["Debian"]?.actions, [.download(unsized.id)])
    }

    func testRunningDownloadOffersCancelWithPercent() {
        let mac = catalogEntry("macos-14.6.1-23G93", kind: .macOS, name: "macOS 14.6.1", size: 14_800_000_000, build: "23G93")
        let row = rows(catalog: [mac], downloads: [mac.id: .running(progress: 0.34, bytes: 5, total: 15)])["macOS 14.6.1"]
        XCTAssertEqual(row?.statusText, "Downloading 34%")
        XCTAssertEqual(row?.progress, 0.34)
        XCTAssertEqual(row?.actions, [.cancel(mac.id)])
        XCTAssertEqual(row?.actions.first?.title, "Cancel")
    }

    func testFailedDownloadOffersRetry() {
        let ubuntu = catalogEntry("ubuntu-26.04-desktop", name: "Ubuntu", size: 1)
        let row = rows(catalog: [ubuntu], downloads: [ubuntu.id: .failed("The server answered 500.")])["Ubuntu"]
        XCTAssertEqual(row?.statusText, "Download failed: The server answered 500.")
        XCTAssertEqual(row?.actions, [.retry(ubuntu.id)])
        XCTAssertEqual(row?.actions.first?.title, "Retry")
    }

    func testCustomImageOffersRemove() {
        let mine = libraryEntry(name: "My custom.iso", customPath: "/x/My custom.iso", size: 1_100_000_000, custom: true)
        let row = rows(catalog: [], library: [mine])["My custom.iso"]
        XCTAssertEqual(row?.statusText, "In library")
        XCTAssertEqual(row?.detail, "Added by you · 1.1 GB")
        XCTAssertEqual(row?.actions, [.remove(mine.id)])
        XCTAssertEqual(row?.actions.first?.title, "Remove")
    }

    func testMissingCustomImageOffersLocateAndRemove() {
        let gone = libraryEntry(name: "gone.iso", customPath: "/x/gone.iso", custom: true)
        let row = rows(catalog: [], library: [gone], missing: [gone.id])["gone.iso"]
        XCTAssertEqual(row?.statusText, "Missing: /x/gone.iso")
        XCTAssertEqual(row?.actions, [.locate(gone.id), .remove(gone.id)])
        XCTAssertEqual(row?.actions.map(\.title), ["Locate…", "Remove"])
    }

    func testUnresolvedDistributionShowsUnavailableWithoutActions() {
        let row = rows(catalog: [])["Fedora Workstation 43"]
        XCTAssertEqual(row?.statusText, "Not available right now")
        XCTAssertEqual(row?.actions, [])
    }

    /// Offline, with no catalog, a downloaded Linux image shows once, as downloaded.
    func testDownloadedImageOfAnUnresolvedDistributionShowsOnce() {
        let stored = libraryEntry(catalogID: "ubuntu-24.04-server", name: "Ubuntu 24.04 LTS Server",
                                  fileName: "ubuntu-24.04.3-live-server-arm64.iso", size: 3_000_000_000)
        let list = VMLibraryModel.rows(catalog: [], library: [stored], downloads: [:], isMissing: { _ in false })
        let matching = list.filter { $0.title == "Ubuntu 24.04 LTS Server" }
        XCTAssertEqual(matching.count, 1)
        XCTAssertEqual(matching.first?.statusText, "Downloaded")
        XCTAssertEqual(matching.first?.actions, [.delete(stored.id)])
        // The wizard list merges it the same way, and the image can be picked.
        let wizard = VMWizardImageRow.rows(kind: .linux, catalog: [], library: [stored], downloads: [:], isMissing: { _ in false })
            .filter { $0.title == "Ubuntu 24.04 LTS Server" }
        XCTAssertEqual(wizard.count, 1)
        XCTAssertEqual(wizard.first?.status, .downloaded)
        XCTAssertEqual(wizard.first?.choice, .library(stored.id))
    }

    func testAdoptedRestoreImageWithTheSameBuildAsADownloadIsADuplicate() {
        let mac = catalogEntry("macos-15.6.1-24G90", kind: .macOS, name: "macOS 15.6.1", size: 16_800_000_000, build: "24G90")
        let downloaded = libraryEntry(catalogID: mac.id, kind: .macOS, name: "macOS 15.6.1 (24G90)",
                                      fileName: "UniversalMac_15.6.1_24G90_Restore.ipsw", size: 16_800_000_000)
        let adopted = libraryEntry(kind: .macOS, name: "macOS 15.6.1 (24G90)",
                                   customPath: "/old/RestoreImages/UniversalMac_15.6.1_24G90_Restore.ipsw", size: 16_800_000_000)
        let other = libraryEntry(kind: .macOS, name: "macOS 14.6.1 (23G93)",
                                 customPath: "/old/RestoreImages/UniversalMac_14.6.1_23G93_Restore.ipsw")
        XCTAssertEqual(VMLibraryModel.duplicateIDs(in: [downloaded, adopted, other]), [adopted.id])
        let list = VMLibraryModel.rows(catalog: [mac], library: [downloaded, adopted, other], downloads: [:], isMissing: { _ in false })
        let adoptedRow = list.first { $0.libraryID == adopted.id }
        XCTAssertEqual(adoptedRow?.statusText, "Duplicate of a downloaded image")
        XCTAssertEqual(adoptedRow?.actions, [.deleteDuplicate(adopted.id)])
        XCTAssertEqual(adoptedRow?.actions.first?.title, "Delete Duplicate")
        let otherRow = list.first { $0.libraryID == other.id }
        XCTAssertEqual(otherRow?.statusText, "In library")
        XCTAssertEqual(otherRow?.actions, [.delete(other.id)])
        XCTAssertEqual(otherRow?.detail, "macOS · downloaded earlier · size unknown")
    }

    func testDeletingAnImageInUseWarnsWithTheVMNames() {
        func machine(_ name: String, installer: String?) -> VMSummary {
            let config = VMConfig(id: UUID(), name: name, kind: .linux, cpus: 2, memoryMB: 2048, diskGB: 32, shares: [],
                                  rosetta: false, clipboard: false, installerPath: installer, displayWidth: 1920, displayHeight: 1200)
            return VMSummary(id: config.id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(name).ladavm"))
        }
        let path = "/lib/ubuntu.iso"
        XCTAssertEqual(VMLibraryModel.inUseWarning(path: path, kind: .linux, machines: [machine("ubuntu-dev", installer: path)]),
                       "ubuntu-dev still uses this ISO as its installer.")
        XCTAssertEqual(
            VMLibraryModel.inUseWarning(path: path, kind: .linux,
                                        machines: [machine("web", installer: path), machine("ubuntu-dev", installer: path), machine("other", installer: "/x.iso")]),
            "ubuntu-dev and web still use this ISO as their installer.")
        XCTAssertNil(VMLibraryModel.inUseWarning(path: path, kind: .linux, machines: [machine("other", installer: nil)]))
    }

    func testUsedSpaceAndServersNote() {
        XCTAssertEqual(VMLibraryModel.usedText(19_800_000_000), "19.8 GB used")
        XCTAssertEqual(VMLibraryModel.usedText(0), "Nothing downloaded yet")
        for host in ["mesu.apple.com", "updates.cdn-apple.com", "cdimage.ubuntu.com", "download.fedoraproject.org", "cdimage.debian.org"] {
            XCTAssertTrue(VMLibraryModel.serversNote.contains(host), host)
        }
    }

    @MainActor
    func testMockCatalogResolvesEveryLinuxDistributionWithASize() {
        let catalog = MockVMImageService().catalog
        for source in LinuxImageSource.all {
            let entry = catalog.first { $0.id == source.id }
            XCTAssertNotNil(entry?.sizeBytes, source.id)
        }
        XCTAssertEqual(catalog.first?.id, "ubuntu-26.04-desktop")
    }
}
