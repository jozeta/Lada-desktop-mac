import XCTest
@testable import Lada

/// What the Compose Stacks and VM Library cards show: title, description, one meta line, a badge
/// and the actions, derived from templates, recent files and the VM image rows.
final class LibraryCardModelTests: XCTestCase {
    // MARK: Compose Stacks

    private func template(_ yaml: String, title: String = "Web + DB") -> ComposeStackTemplate {
        ComposeStackTemplate(id: "t", title: title, subtitle: "A web server with its database",
                             projectName: "demo", yamlContent: yaml)
    }

    func testTemplateCardCountsServicesAndListsHostPorts() {
        let yaml = """
        services:
          db:
            image: postgres:17
            ports:
              - "5432:5432"
          web:
            image: nginx
            ports:
              - "8080:80"
              - "8443:443"
        """
        let card = StackLibraryCardModel(template: template(yaml))
        XCTAssertEqual(card.title, "Web + DB")
        XCTAssertEqual(card.description, "A web server with its database")
        XCTAssertEqual(card.metaLine, "2 services · :5432 :8080 :8443")
        XCTAssertEqual(card.source, .template("t"))
    }

    func testTemplateCardWithoutPortsAndOneService() {
        let yaml = """
        services:
          vault:
            image: hashicorp/vault
        """
        XCTAssertEqual(StackLibraryCardModel(template: template(yaml)).metaLine, "1 service")
    }

    func testRepeatedHostPortIsListedOnce() {
        XCTAssertEqual(StackLibraryCardModel.metaLine(serviceCount: 3, hostPorts: [80, 5432, 80]), "3 services · :80 :5432")
    }

    func testEveryBundledTemplateHasAMetaLineWithItsServiceCount() {
        for template in ComposeStackTemplate.allTemplates {
            let count = ComposeParser.parse(yaml: template.yamlContent).services.count
            XCTAssertTrue(StackLibraryCardModel(template: template).metaLine.hasPrefix("\(count) service"), template.id)
        }
    }

    func testRecentFileCardShowsFolderPathAndFileName() {
        let url = URL(fileURLWithPath: "/Users/demo/Projects/shop/docker-compose.yml")
        let card = StackLibraryCardModel(recent: url, homeDirectory: "/Users/demo")
        XCTAssertEqual(card.title, "shop")
        XCTAssertEqual(card.description, "~/Projects/shop/docker-compose.yml")
        XCTAssertEqual(card.metaLine, "docker-compose.yml")
        XCTAssertEqual(card.source, .recent(url))
    }

    func testStackFilterAndSearch() {
        let yaml = "services:\n  db:\n    image: postgres\n"
        let card = StackLibraryCardModel(template: template(yaml, title: "PostgreSQL + Adminer"))
        let recent = StackLibraryCardModel(recent: URL(fileURLWithPath: "/tmp/shop/compose.yml"), homeDirectory: "/Users/demo")
        XCTAssertEqual(StackLibraryFilter.allCases.map(\.rawValue), ["All", "Templates", "Recent"])
        XCTAssertTrue(card.matches(query: "", filter: .all))
        XCTAssertTrue(card.matches(query: "postgres", filter: .templates))
        XCTAssertTrue(card.matches(query: "DATABASE", filter: .all), "the description is searched too")
        XCTAssertFalse(card.matches(query: "", filter: .recent))
        XCTAssertFalse(card.matches(query: "redis", filter: .all))
        XCTAssertTrue(recent.matches(query: "shop", filter: .recent))
        XCTAssertFalse(recent.matches(query: "", filter: .templates))
    }

    // MARK: VM Library

    private func catalogEntry(_ id: String, kind: VMKind = .linux, name: String, version: String = "26.04", size: Int64?) -> VMImageCatalogEntry {
        VMImageCatalogEntry(
            id: id, kind: kind, displayName: name, version: version, build: kind == .macOS ? "24G90" : nil,
            downloadURL: URL(string: "https://example.invalid/\(id).iso")!, fileName: "\(id).iso", sizeBytes: size, // swiftlint:disable:this force_unwrapping
            checksum: .sha256(String(repeating: "0", count: 64)))
    }

    private func libraryEntry(catalogID: String? = nil, kind: VMKind = .linux, name: String, version: String? = nil,
                              customPath: String? = nil, size: Int64? = nil, custom: Bool = false) -> VMImageLibraryEntry {
        VMImageLibraryEntry(
            id: UUID(), catalogID: catalogID, kind: kind, displayName: name, version: version,
            fileName: custom ? nil : "\(name).iso", customPath: customPath, checksum: nil, sizeBytes: size,
            addedAt: Date(), isCustom: custom)
    }

    private func cards(catalog: [VMImageCatalogEntry], library: [VMImageLibraryEntry] = [],
                       downloads: [String: VMImageDownloadState] = [:], missing: Set<UUID> = []) -> [String: VMLibraryCardModel] {
        let rows = VMLibraryModel.rows(catalog: catalog, library: library, downloads: downloads,
                                       isMissing: { missing.contains($0.id) })
        return Dictionary(rows.map { ($0.title, VMLibraryCardModel(row: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    func testNotDownloadedImageOffersDownloadAndCopyURL() {
        let ubuntu = catalogEntry("ubuntu-26.04-desktop", name: "Ubuntu", size: 6_300_000_000)
        let card = cards(catalog: [ubuntu])["Ubuntu"]
        XCTAssertNil(card?.badge)
        XCTAssertEqual(card?.metaLine, "26.04 · 6.3 GB · arm64")
        XCTAssertEqual(card?.description, "ubuntu-26.04-desktop.iso")
        XCTAssertEqual(card?.primary, .library(.download(ubuntu.id)))
        XCTAssertEqual(card?.primary?.title, "Download")
        XCTAssertEqual(card?.secondary, [.copyURL(ubuntu.downloadURL)])
        XCTAssertEqual(card?.group, .linux)
    }

    func testUnknownSizeIsSaidAndNeverGuessed() {
        let debian = catalogEntry("debian-13-netinst", name: "Debian", version: "13", size: nil)
        XCTAssertEqual(cards(catalog: [debian])["Debian"]?.metaLine, "13 · size unknown · arm64")
    }

    func testDownloadedImageIsUsedForANewVMWithDeleteFinderAndCopyURLInTheMenu() {
        let mac = catalogEntry("macos-15.6.1-24G90", kind: .macOS, name: "macOS 15.6.1", version: "15.6.1", size: 16_800_000_000)
        let stored = libraryEntry(catalogID: mac.id, kind: .macOS, name: "macOS 15.6.1", size: 16_800_000_000)
        let card = cards(catalog: [mac], library: [stored])["macOS 15.6.1"]
        XCTAssertEqual(card?.badge, .downloaded)
        XCTAssertEqual(card?.badge?.title, "Downloaded")
        XCTAssertEqual(card?.metaLine, "15.6.1 · 16.8 GB · arm64")
        XCTAssertEqual(card?.description, "Build 24G90")
        XCTAssertEqual(card?.primary, .useForNewVM(.catalog(mac.id)))
        XCTAssertEqual(card?.primary?.title, "Use for New VM…")
        XCTAssertEqual(card?.secondary, [.library(.delete(stored.id)), .showInFinder(stored.id), .copyURL(mac.downloadURL)])
        XCTAssertEqual(card?.secondary.map(\.title), ["Delete", "Show in Finder", "Copy URL"])
        XCTAssertEqual(card?.group, .macOS)
    }

    func testDownloadingImageShowsPercentAndProgressAndOffersCancel() {
        let ubuntu = catalogEntry("ubuntu-26.04-desktop", name: "Ubuntu", size: 6_300_000_000)
        let card = cards(catalog: [ubuntu], downloads: [ubuntu.id: .running(progress: 0.42, bytes: 1, total: 2)])["Ubuntu"]
        XCTAssertEqual(card?.badge, .downloading(0.42))
        XCTAssertEqual(card?.badge?.title, "Downloading 42%")
        XCTAssertEqual(card?.progress, 0.42)
        XCTAssertEqual(card?.primary, .library(.cancel(ubuntu.id)))
        XCTAssertEqual(card?.primary?.title, "Cancel")
    }

    func testFailedDownloadShowsItsReasonAndOffersRetry() {
        let ubuntu = catalogEntry("ubuntu-26.04-desktop", name: "Ubuntu", size: 1)
        let card = cards(catalog: [ubuntu], downloads: [ubuntu.id: .failed("The server answered 500.")])["Ubuntu"]
        XCTAssertEqual(card?.badge?.title, "Download failed")
        XCTAssertEqual(card?.description, "The server answered 500.")
        XCTAssertEqual(card?.primary, .library(.retry(ubuntu.id)))
    }

    func testUnavailableDistributionHasNoActionsAndIsDimmed() {
        let card = cards(catalog: [])["Fedora Workstation 43"]
        XCTAssertEqual(card?.badge, .unavailable)
        XCTAssertEqual(card?.badge?.title, "Not available right now")
        XCTAssertNil(card?.primary)
        XCTAssertEqual(card?.secondary, [])
        XCTAssertEqual(card?.metaLine, "", "nothing measured, nothing shown")
        XCTAssertEqual(card?.isDimmed, true)
    }

    func testCustomImageIsGroupedUnderCustomWithoutAClaimedArchitecture() {
        let alpine = libraryEntry(name: "alpine-3.21-aarch64.iso", customPath: "/Users/demo/alpine.iso", custom: true)
        let card = cards(catalog: [], library: [alpine])["alpine-3.21-aarch64.iso"]
        XCTAssertEqual(card?.group, .custom)
        XCTAssertEqual(card?.badge?.title, "In library")
        XCTAssertEqual(card?.metaLine, "size unknown")
        XCTAssertEqual(card?.description, "Added by you")
        XCTAssertEqual(card?.primary, .useForNewVM(.library(alpine.id)))
        XCTAssertEqual(card?.secondary, [.library(.remove(alpine.id)), .showInFinder(alpine.id)])
    }

    func testMissingCustomImageOffersLocateAndRemove() {
        let alpine = libraryEntry(name: "alpine.iso", customPath: "/Volumes/USB/alpine.iso", custom: true)
        let card = cards(catalog: [], library: [alpine], missing: [alpine.id])["alpine.iso"]
        XCTAssertEqual(card?.badge?.title, "Missing")
        XCTAssertEqual(card?.description, "Missing: /Volumes/USB/alpine.iso")
        XCTAssertEqual(card?.primary, .library(.locate(alpine.id)))
        XCTAssertEqual(card?.secondary, [.library(.remove(alpine.id))])
    }

    func testCardsAreGroupedMacOSLinuxCustomAndEmptyGroupsAreLeftOut() {
        let mac = catalogEntry("macos-15.6.1-24G90", kind: .macOS, name: "macOS 15.6.1", size: 1)
        let rows = VMLibraryModel.rows(catalog: [mac], library: [], downloads: [:], isMissing: { _ in false })
        let groups = VMLibraryCardModel.groups(rows.map(VMLibraryCardModel.init(row:)))
        XCTAssertEqual(groups.map(\.group), [.macOS, .linux])
        XCTAssertEqual(groups.first?.cards.map(\.title), ["macOS 15.6.1"])
        XCTAssertEqual(VMLibraryCardModel.Group.allCases.map(\.title), ["macOS", "Linux", "Custom"])
    }
}

/// "Use for New VM…" on a VM Library card opens the New VM wizard on Virtual Machines with the image chosen.
@MainActor
final class UseImageForNewVMTests: XCTestCase {
    func testUseForNewVMOpensVirtualMachinesWithKindAndImageChosen() {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        state.selectedSection = .vmLibrary
        state.presentNewVM(kind: .macOS, image: .catalog("macos-15.6.1-24G90"))
        XCTAssertEqual(state.selectedSection, .virtualMachines)
        XCTAssertEqual(state.pendingNewVM?.kind, .macOS)
        XCTAssertEqual(state.pendingNewVM?.image, .catalog("macos-15.6.1-24G90"))
    }
}
