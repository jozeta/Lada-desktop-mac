import XCTest
@testable import Lada

final class VMWizardModelTests: XCTestCase {
    private func caps(entitled: Bool = true, rosetta: RosettaStatus = .installed) -> HostCapabilities {
        HostCapabilities(
            chip: "Apple M2", isAppleSilicon: true, macOSMajor: 26, macOSMinor: 2, macOSPatch: 0,
            processorCount: 8, physicalMemoryBytes: 16 * 1_073_741_824,
            virtualizationSupported: true, hasVirtualizationEntitlement: entitled,
            nestedVirtualizationSupported: false, rosetta: rosetta,
            maxVMCPUs: 8, maxVMMemoryBytes: 12 * 1_073_741_824, runtimeVersion: nil)
    }

    private func ready(_ kind: VMKind = .linux) -> VMWizardModel {
        var model = VMWizardModel()
        model.kind = kind
        model.name = "dev"
        model.image = .catalog(kind == .linux ? "ubuntu-26.04-desktop" : "macos-15.6.1-24G90")
        return model
    }

    private func catalogEntry(id: String, kind: VMKind, size: Int64?) -> VMImageCatalogEntry {
        VMImageCatalogEntry(
            id: id, kind: kind, displayName: id, version: "1", build: nil,
            // swiftlint:disable:next force_unwrapping
            downloadURL: URL(string: "https://cdimage.ubuntu.com/\(id).iso")!, fileName: "\(id).iso",
            sizeBytes: size, checksum: .sha256(String(repeating: "0", count: 64)))
    }

    // MARK: System step

    func testNoImageIsTheSystemProblem() {
        var model = ready()
        model.image = nil
        XCTAssertEqual(model.problem(for: .system, caps: caps(), existingNames: []), "Choose an installer image.")
        XCTAssertFalse(model.canAdvance(caps: caps(), existingNames: []))
    }

    func testEmptyAndDuplicateNames() {
        var model = ready()
        model.name = "   "
        XCTAssertEqual(model.problem(for: .system, caps: caps(), existingNames: []), "Give the virtual machine a name.")
        model.name = "Dev"
        XCTAssertEqual(model.problem(for: .system, caps: caps(), existingNames: ["dev"]), "A virtual machine called Dev already exists.")
        model.name = "other"
        XCTAssertNil(model.problem(for: .system, caps: caps(), existingNames: ["dev"]))
        XCTAssertTrue(model.canAdvance(caps: caps(), existingNames: ["dev"]))
    }

    func testKindChangeClearsTheImageOfTheOtherKind() {
        var model = ready(.linux)
        model.kind = .linux
        XCTAssertEqual(model.image, .catalog("ubuntu-26.04-desktop"), "same kind keeps the image")
        model.kind = .macOS
        XCTAssertNil(model.image)
        XCTAssertGreaterThanOrEqual(model.memoryGB, 8, "macOS starts from a usable amount of memory")
        XCTAssertGreaterThanOrEqual(model.diskGB, 80)
    }

    // MARK: Navigation

    func testCannotJumpAheadFromSystem() {
        var model = ready()
        model.goTo(.review)
        XCTAssertEqual(model.step, .system)
        model.goTo(.sharing)
        XCTAssertEqual(model.step, .system)
        model.goTo(.resources)
        XCTAssertEqual(model.step, .resources, "the next step is allowed")
    }

    func testCanGoBackToCompletedStepsAndReturn() {
        var model = ready()
        model.goTo(.resources)
        model.goTo(.network)
        model.goTo(.sharing)
        model.goTo(.system)
        XCTAssertEqual(model.step, .system)
        XCTAssertTrue(model.isCompleted(.resources))
        model.goTo(.sharing)
        XCTAssertEqual(model.step, .sharing, "a step reached before can be reached again")
        model.goTo(.options)
        model.goTo(.review)
        XCTAssertEqual(model.step, .review)
        model.goTo(.resources)
        XCTAssertEqual(model.step, .resources)
    }

    func testReviewProblemIsTheFirstProblemOfAnyStep() {
        var model = ready()
        for step in VMWizardModel.Step.allCases { model.goTo(step) }
        XCTAssertEqual(model.step, .review)
        XCTAssertNil(model.problem(for: .review, caps: caps(), existingNames: []))
        model.name = ""
        XCTAssertEqual(model.problem(for: .review, caps: caps(), existingNames: []), "Give the virtual machine a name.")
    }

    // MARK: Resources and sharing

    func testResourceLimitsComeFromTheMac() {
        var model = ready()
        model.cpus = 9
        XCTAssertEqual(model.problem(for: .resources, caps: caps(), existingNames: []), "This Mac allows at most 8 vCPUs per virtual machine.")
        model.cpus = 4
        model.memoryGB = 13
        XCTAssertEqual(model.problem(for: .resources, caps: caps(), existingNames: []), "This Mac allows at most 12 GB of memory per virtual machine.")
        model.memoryGB = 4
        XCTAssertNil(model.problem(for: .resources, caps: caps(), existingNames: []))
    }

    func testRosettaNeedsToBeInstalled() {
        var model = ready()
        model.rosetta = true
        XCTAssertEqual(model.problem(for: .sharing, caps: caps(rosetta: .notInstalled), existingNames: []),
                       "Install Rosetta in the This Mac panel first, or turn Rosetta off.")
        XCTAssertNil(model.problem(for: .sharing, caps: caps(), existingNames: []))
    }

    // MARK: Blocker

    func testMissingEntitlementIsEveryStepsProblem() {
        let model = ready()
        for step in VMWizardModel.Step.allCases {
            XCTAssertEqual(model.problem(for: step, caps: caps(entitled: false), existingNames: []),
                           HostCapabilities.missingEntitlementMessage, "\(step)")
        }
        XCTAssertFalse(model.canAdvance(caps: caps(entitled: false), existingNames: []))
    }

    // MARK: Config

    func testMacOSConfigHasNoRosettaClipboardOrInstaller() {
        var model = ready(.macOS)
        model.rosetta = true
        model.clipboard = true
        model.memoryGB = 8
        let id = UUID()
        let config = model.config(id: id, installerPath: "/tmp/x.ipsw")
        XCTAssertEqual(config.id, id)
        XCTAssertEqual(config.kind, .macOS)
        XCTAssertFalse(config.rosetta)
        XCTAssertFalse(config.clipboard)
        XCTAssertNil(config.installerPath)
        XCTAssertEqual(config.memoryMB, 8 * 1024)
    }

    func testLinuxConfigKeepsItsChoices() {
        var model = ready(.linux)
        model.name = "  dev  "
        model.rosetta = true
        model.clipboard = true
        model.memoryGB = 6
        model.options.choosePreset("2560 × 1600")
        let config = model.config(id: UUID(), installerPath: "/images/u.iso")
        XCTAssertEqual(config.name, "dev")
        XCTAssertTrue(config.rosetta)
        XCTAssertTrue(config.clipboard)
        XCTAssertEqual(config.installerPath, "/images/u.iso")
        XCTAssertEqual(config.memoryMB, 6144)
        XCTAssertEqual(config.displayWidth, 2560)
        XCTAssertEqual(config.displayHeight, 1600)
    }

    // MARK: Download note

    func testDownloadNoteUsesTheReportedSizeOnly() {
        var model = ready(.macOS)
        model.image = .catalog("mac")
        let sized = [catalogEntry(id: "mac", kind: .macOS, size: 17_800_000_000)]
        XCTAssertEqual(model.downloadNote(catalog: sized, library: [], isMissing: { _ in false }), "Downloads 17.8 GB first, then installs macOS")
        let unknown = [catalogEntry(id: "mac", kind: .macOS, size: nil)]
        XCTAssertEqual(model.downloadNote(catalog: unknown, library: [], isMissing: { _ in false }), "Downloads the image first, then installs macOS")
    }

    func testDownloadNoteForLinuxAndForImagesAlreadyHere() {
        var model = ready(.linux)
        model.image = .catalog("ubuntu")
        let catalog = [catalogEntry(id: "ubuntu", kind: .linux, size: 2_900_000_000)]
        XCTAssertEqual(model.downloadNote(catalog: catalog, library: [], isMissing: { _ in false }), "Downloads 2.9 GB first, then starts the installer")
        let downloaded = VMImageLibraryEntry(
            id: UUID(), catalogID: "ubuntu", kind: .linux, displayName: "Ubuntu", version: nil, fileName: "u.iso",
            customPath: nil, checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: false)
        XCTAssertNil(model.downloadNote(catalog: catalog, library: [downloaded], isMissing: { _ in false }))
        model.image = .library(downloaded.id)
        XCTAssertNil(model.downloadNote(catalog: catalog, library: [downloaded], isMissing: { _ in false }))
    }

    /// An index rebuilt from the folder lost its catalog ids; the file name still ties the entry to
    /// its catalog image. One whose file is gone still needs a download.
    func testDownloadNoteMatchesRebuiltEntriesAndChecksTheFile() {
        var model = ready(.linux)
        model.image = .catalog("ubuntu")
        let catalog = [catalogEntry(id: "ubuntu", kind: .linux, size: 2_900_000_000)]
        let rebuilt = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .linux, displayName: "ubuntu.iso", version: nil, fileName: "ubuntu.iso",
            customPath: nil, checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: false)
        XCTAssertNil(model.downloadNote(catalog: catalog, library: [rebuilt], isMissing: { _ in false }))
        XCTAssertEqual(model.downloadNote(catalog: catalog, library: [rebuilt], isMissing: { _ in true }),
                       "Downloads 2.9 GB first, then starts the installer")
    }

    func testImageRowsShowARebuiltEntryAsDownloaded() {
        let ubuntu = catalogEntry(id: "ubuntu-26.04-desktop", kind: .linux, size: 2_900_000_000)
        let rebuilt = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .linux, displayName: "ubuntu-26.04-desktop.iso", version: nil,
            fileName: "ubuntu-26.04-desktop.iso", customPath: nil, checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: false)
        let rows = VMWizardImageRow.rows(kind: .linux, catalog: [ubuntu], library: [rebuilt], downloads: [:], isMissing: { _ in false })
        XCTAssertEqual(rows.first { $0.catalogID == ubuntu.id }?.status, .downloaded)
        XCTAssertEqual(rows.first { $0.catalogID == ubuntu.id }?.libraryEntry, rebuilt)
        XCTAssertFalse(rows.contains { $0.id == "library:\(rebuilt.id.uuidString)" }, "listed once, as the catalog image")
    }

    // MARK: Image list rows

    func testImageRowsShowStatusPerImage() {
        let ubuntu = catalogEntry(id: "ubuntu-26.04-desktop", kind: .linux, size: 2_900_000_000)
        let debian = catalogEntry(id: "debian-13-netinst", kind: .linux, size: nil)
        let fedora = catalogEntry(id: "fedora-workstation-43", kind: .linux, size: 2_600_000_000)
        let mac = catalogEntry(id: "mac", kind: .macOS, size: 1)
        let downloaded = VMImageLibraryEntry(
            id: UUID(), catalogID: "ubuntu-26.04-desktop", kind: .linux, displayName: "Ubuntu", version: nil, fileName: "u.iso",
            customPath: nil, checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: false)
        let custom = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .linux, displayName: "mine.iso", version: nil, fileName: nil,
            customPath: "/x/mine.iso", checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: true)
        let gone = VMImageLibraryEntry(
            id: UUID(), catalogID: nil, kind: .linux, displayName: "gone.iso", version: nil, fileName: nil,
            customPath: "/x/gone.iso", checksum: nil, sizeBytes: nil, addedAt: Date(), isCustom: true)
        let rows = VMWizardImageRow.rows(
            kind: .linux, catalog: [ubuntu, debian, fedora, mac], library: [downloaded, custom, gone],
            downloads: ["fedora-workstation-43": .running(progress: 0.25, bytes: 1, total: 4)],
            isMissing: { $0.id == gone.id })
        let byName = Dictionary(uniqueKeysWithValues: rows.map { ($0.title, $0) })
        XCTAssertNil(byName["mac"], "only the chosen kind's images")
        XCTAssertEqual(byName["ubuntu-26.04-desktop"]?.status, .downloaded)
        XCTAssertEqual(byName["ubuntu-26.04-desktop"]?.choice, .catalog("ubuntu-26.04-desktop"))
        XCTAssertEqual(byName["debian-13-netinst"]?.status, .download(sizeBytes: nil))
        XCTAssertEqual(byName["fedora-workstation-43"]?.status, .downloading(progress: 0.25))
        XCTAssertEqual(byName["mine.iso"]?.status, .inLibrary)
        XCTAssertEqual(byName["mine.iso"]?.choice, .library(custom.id))
        XCTAssertEqual(byName["gone.iso"]?.status, .missing(path: "/x/gone.iso"))
        XCTAssertNil(byName["gone.iso"]?.choice, "a missing file can't be chosen")
        // The two Ubuntu sources the catalog didn't resolve show as unavailable.
        XCTAssertEqual(byName["Ubuntu 26.04 LTS Server"]?.status, .unavailable)
        XCTAssertNil(byName["Ubuntu 26.04 LTS Server"]?.choice)
    }

    func testRowStatusTexts() {
        XCTAssertEqual(VMWizardImageRow.Status.downloaded.text, "Downloaded")
        XCTAssertEqual(VMWizardImageRow.Status.inLibrary.text, "In library")
        XCTAssertEqual(VMWizardImageRow.Status.download(sizeBytes: 2_900_000_000).text, "Download · 2.9 GB")
        XCTAssertEqual(VMWizardImageRow.Status.download(sizeBytes: nil).text, "Download · size unknown")
        XCTAssertEqual(VMWizardImageRow.Status.downloading(progress: 0.34).text, "Downloading 34%")
        XCTAssertEqual(VMWizardImageRow.Status.missing(path: "/a/b.iso").text, "Missing: /a/b.iso")
        XCTAssertEqual(VMWizardImageRow.Status.unavailable.text, "Not available right now")
    }
}
