import Foundation
import Observation

/// The installer a new virtual machine gets: an image already in the library, or a catalog image
/// that may still have to be downloaded.
public enum VMImageChoice: Equatable, Sendable {
    case library(UUID)
    case catalog(String)
}

/// Creates virtual machines from installer images, including images still downloading: the VM is
/// written first with its `pendingImageID`, shows the download's progress, and is installed
/// (macOS) or started with the image attached (Linux) once the image is in the library. A VM never
/// boots without its image; when the download stops it waits, with Retry.
@MainActor
final class VMCreationCoordinator {
    private let vms: any VirtualMachineService
    private let images: any VMImageService
    private let openDisplay: (UUID) -> Void
    private let seedBuilder: any SeedVolumeBuilding
    /// VMs whose image this coordinator is waiting for right now.
    private(set) var inProgress: Set<UUID> = []
    /// Reports a failure no caller can be thrown to (Retry): the VM's name and the error.
    var onFailure: ((String, Error) -> Void)?
    /// One progress subscription per catalog image; a stale one stops when its generation is gone.
    private var progressGenerations: [String: UUID] = [:]

    init(vms: any VirtualMachineService, images: any VMImageService, seedBuilder: any SeedVolumeBuilding = MockSeedVolumeBuilder(),
         openDisplay: @escaping (UUID) -> Void) {
        self.vms = vms
        self.images = images
        self.seedBuilder = seedBuilder
        self.openDisplay = openDisplay
    }

    /// Creates the VM, then installs or starts it from its image (downloading the image first when
    /// needed). Throws when the VM can't be created, or the download, install or start fails; a
    /// cancelled download isn't an error (the VM waits for its image). `startAfterCreate` (the
    /// wizard's option, stored as `startWhenImageReady`) off leaves a Linux VM stopped once its image is attached.
    /// `quickInstall`: the Quick Install files, written to a volume in the new VM's bundle and
    /// attached next to its installer; when that fails the new VM is deleted again.
    func create(_ config: VMConfig, image: VMImageChoice, startAfterCreate: Bool = true,
                quickInstall: QuickInstallSeed? = nil) async throws {
        var config = config
        // Stored with the VM (macOS always installs), so Retry after a relaunch does the same.
        config.startWhenImageReady = config.kind == .macOS || startAfterCreate
        config.quickInstallSeed = config.kind == .linux && quickInstall != nil
        try await createAndContinue(config, image: image, quickInstall: config.quickInstallSeed ? quickInstall : nil)
    }

    /// The failed creation's own error, with the warning that its Quick Install volume stayed in
    /// the Trash added, as a VM error (`VMErrors.failure`: no container docs link or category;
    /// not retryable, the VM is gone) that keeps a command error's exit status and output (a new
    /// id: some VM errors have fixed ids that checks match on). A cancellation becomes just the warning (cancelling isn't a failure).
    nonisolated static func adding(_ leftover: VMDeletedWithLeftover, to error: Error) -> Error {
        if error is CancellationError { return leftover }
        let base = VMErrors.failure("\(LiveVirtualMachineService.sentence(error.localizedDescription)) \(leftover.warningMessage)",
                                    remedy: leftover.warningRemedy)
        let lada = error as? LadaError
        return LadaError(category: base.category, explanation: base.explanation,
                         exitStatus: lada?.exitStatus, diagnosticOutput: lada?.diagnosticOutput,
                         suggestedRemediation: base.suggestedRemediation, isRetryable: false, documentationURL: nil)
    }

    /// The failed creation's own error, with a note that its half-made VM couldn't be removed
    /// (`reason`), so the user deletes it (a cancellation keeps only the note).
    nonisolated static func adding(cleanupFailure reason: String, vmName: String, to error: Error) -> Error {
        // The reason may be several sentences (a failed move to the Trash says what it left behind).
        let said = LiveVirtualMachineService.sentence(reason.trimmingCharacters(in: .whitespacesAndNewlines))
        let note = said.isEmpty ? "The half-made “\(vmName)” couldn't be removed. Delete it from the list."
            : "The half-made “\(vmName)” couldn't be removed: \(said) Delete it from the list."
        let text = error is CancellationError ? note : "\(LiveVirtualMachineService.sentence(error.localizedDescription)) \(note)"
        let base = VMErrors.failure(text, remedy: "Select it in Virtual Machines and delete it.")
        let lada = error as? LadaError
        return LadaError(category: base.category, explanation: base.explanation,
                         exitStatus: lada?.exitStatus, diagnosticOutput: lada?.diagnosticOutput,
                         suggestedRemediation: base.suggestedRemediation, isRetryable: false, documentationURL: nil)
    }

    /// Creates the VM's bundle, then writes its Quick Install volume into it.
    private func createBundle(_ config: VMConfig, quickInstall: QuickInstallSeed?) async throws {
        try await vms.create(config)
        guard let quickInstall else { return }
        do {
            guard let vm = vms.machine(config.id) else { throw VMErrors.failure("The new virtual machine disappeared.") }
            try await seedBuilder.build(quickInstall, to: VMBundle(url: vm.bundleURL).quickInstallSeedURL)
            // A scan expects the seed only once it is there (a crash before leaves a plain installer VM).
            vms.refresh()
        } catch {
            // Never listed: nothing to remove.
            guard vms.machine(config.id) != nil else { throw error }
            do {
                try await vms.delete(id: config.id)
            } catch let leftover as VMDeletedWithLeftover {
                throw Self.adding(leftover, to: error)
            } catch let cleanup {
                let reason = LiveVirtualMachineService.sentence((cleanup as? LadaError)?.explanation ?? cleanup.localizedDescription)
                throw Self.adding(cleanupFailure: reason, vmName: config.name, to: error)
            }
            throw error
        }
    }

    private func createAndContinue(_ config: VMConfig, image: VMImageChoice, quickInstall: QuickInstallSeed? = nil) async throws {
        var config = config
        switch image {
        case .library(let libraryID):
            guard let entry = images.library.first(where: { $0.id == libraryID }) else {
                throw VMErrors.failure("That image is no longer in the image library.", remedy: "Choose another image.")
            }
            try Self.checkKind(entry.kind, for: config)
            guard !images.isMissing(entry) else {
                throw VMErrors.failure("The file of “\(entry.displayName)” is missing.", remedy: "Download it again, or choose another image.")
            }
            config.pendingImageID = nil
            if config.kind == .linux { config.installerPath = images.fileURL(for: entry).path }
            try await createBundle(config, quickInstall: quickInstall)
            try await continueWithImage(config.id, entry)
        case .catalog(let catalogID):
            if let entry = images.libraryEntry(forCatalogID: catalogID), !images.isMissing(entry) {
                try await createAndContinue(config, image: .library(entry.id), quickInstall: quickInstall)
                return
            }
            guard let catalogEntry = images.catalog.first(where: { $0.id == catalogID }) else {
                throw VMImageErrors.unknownCatalogID(catalogID)
            }
            try Self.checkKind(catalogEntry.kind, for: config)
            config.pendingImageID = catalogID
            if config.kind == .linux { config.installerPath = nil }
            // The pending image is in config.json before the download starts, so a quit mid-way
            // leaves a VM that waits instead of one that looks startable.
            try await createBundle(config, quickInstall: quickInstall)
            try await fetchImage(config.id, catalogID: catalogID)
        }
    }

    /// Downloads a waiting VM's image again (joining a download already running) and continues.
    /// When the image left the catalog (Apple's current macOS build moved on), a macOS VM waits for
    /// the catalog's image of the same major version, else the current macOS; otherwise it keeps
    /// waiting with a message to create it again.
    func retry(id: UUID) async {
        guard let vm = vms.machine(id), var catalogID = vm.pendingImageID else { return }
        do {
            if !isObtainable(catalogID) {
                await images.refreshCatalog()
            }
            if !isObtainable(catalogID) {
                guard let replacement = vm.kind.flatMap({ Self.replacementCatalogID(for: catalogID, kind: $0, in: images.catalog) }) else {
                    vms.markWaiting(id: id, reason: VMImageErrors.message(for: VMImageErrors.noLongerOffered))
                    throw VMImageErrors.noLongerOffered
                }
                try await vms.replacePendingImage(id: id, with: replacement)
                catalogID = replacement
            }
            try await fetchImage(id, catalogID: catalogID)
        } catch {
            onFailure?(vm.name, error)
        }
    }

    /// In the library with its file still on disk, or offered by the catalog.
    private func isObtainable(_ catalogID: String) -> Bool {
        if let entry = images.libraryEntry(forCatalogID: catalogID), !images.isMissing(entry) { return true }
        return images.catalog.contains { $0.id == catalogID }
    }

    /// The catalog image that stands in for a macOS image that is no longer offered: the newest of
    /// the same major version, else the newest macOS. Linux ids name a release line, so a vanished
    /// one has no stand-in.
    static func replacementCatalogID(for catalogID: String, kind: VMKind, in catalog: [VMImageCatalogEntry]) -> String? {
        guard kind == .macOS else { return nil }
        let offered = catalog.filter { $0.kind == .macOS }
        let major = catalogID.split(separator: "-").dropFirst().first?.split(separator: ".").first.map(String.init)
        let sameMajor = offered.filter { $0.version.split(separator: ".").first.map(String.init) == major }
        let pool = sameMajor.isEmpty ? offered : sameMajor
        return VMImageCatalogComposer.currentMacOS(from: pool, latestSupportedBuild: nil)?.id
    }

    /// What Activity records once `create` returned: a VM deleted while its image downloaded,
    /// one still waiting for its image (a cancelled download), or one installed or started.
    func activitySummary(for config: VMConfig) -> String {
        guard let vm = vms.machine(config.id) else {
            return "“\(config.name)” was deleted before its installer image finished downloading."
        }
        if vm.pendingImageID != nil {
            return "Created “\(config.name)”; it waits for its installer image."
        }
        let quick = vm.config?.quickInstallSeed == true ? " with Quick Install" : ""
        if config.kind == .linux, !vm.state.isActive {
            return "Created “\(config.name)”\(quick); its installer is attached."
        }
        if config.kind == .linux, !quick.isEmpty {
            return "Created “\(config.name)” and started its installer with Quick Install."
        }
        return config.kind == .macOS
            ? "Created “\(config.name)” and installed macOS."
            : "Created “\(config.name)” and started its installer."
    }

    /// At launch no download is running: every VM with a pending image waits, with Retry.
    func resumePendingAtLaunch() {
        for vm in vms.machines where vm.pendingImageID != nil && !inProgress.contains(vm.id) {
            vms.markWaiting(id: vm.id, reason: VMPendingReason.downloadInterrupted)
        }
    }

    /// Other VMs whose download of `catalogID` a Cancel would stop too.
    static func othersWaiting(on catalogID: String, besides id: UUID, in machines: [VMSummary]) -> Int {
        machines.filter { $0.id != id && $0.pendingImageID == catalogID && $0.state == .downloading }.count
    }

    // MARK: Steps

    private func fetchImage(_ id: UUID, catalogID: String) async throws {
        guard !inProgress.contains(id) else { return }
        inProgress.insert(id)
        defer {
            inProgress.remove(id)
            stopWatchingIfIdle(catalogID)
        }
        vms.markDownloading(id: id, progress: Self.progress(images.downloads[catalogID]) ?? 0)
        watchProgress(catalogID)
        let entry: VMImageLibraryEntry
        do {
            entry = try await images.download(catalogID: catalogID)
        } catch {
            if Self.isCancellation(error) {
                vms.markWaiting(id: id, reason: VMPendingReason.imageNotDownloaded)
                return
            }
            vms.markWaiting(id: id, reason: VMImageErrors.message(for: error))
            throw error
        }
        // Deleted while it waited: the image stays in the library, nothing else to do.
        guard vms.machine(id) != nil else { return }
        try await continueWithImage(id, entry)
    }

    private func continueWithImage(_ id: UUID, _ entry: VMImageLibraryEntry) async throws {
        guard let config = vms.machine(id)?.config else { return }
        let file = images.fileURL(for: entry)
        switch config.kind {
        case .linux:
            try await vms.clearPendingImage(id: id, installerPath: file.path)
            if !config.startWhenImageReady { return }
            try await vms.start(id: id)
            // An installer nobody can see looks like nothing happened.
            openDisplay(id)
        case .macOS:
            try await vms.clearPendingImage(id: id, installerPath: nil)
            try await vms.installMacOS(id: id, ipsw: file) { _ in }
        }
    }

    // MARK: Progress

    /// Mirrors the image download's progress onto the VMs waiting for it, for as long as any wait.
    private func watchProgress(_ catalogID: String) {
        guard progressGenerations[catalogID] == nil else { return }
        let generation = UUID()
        progressGenerations[catalogID] = generation
        track(catalogID, generation: generation)
    }

    private func stopWatchingIfIdle(_ catalogID: String) {
        let stillWaiting = vms.machines.contains { inProgress.contains($0.id) && $0.pendingImageID == catalogID }
        if !stillWaiting { progressGenerations[catalogID] = nil }
    }

    private func track(_ catalogID: String, generation: UUID) {
        guard progressGenerations[catalogID] == generation else { return }
        let waiting = vms.machines.filter { inProgress.contains($0.id) && $0.pendingImageID == catalogID }
        guard !waiting.isEmpty else {
            progressGenerations[catalogID] = nil
            return
        }
        let state = withObservationTracking {
            images.downloads[catalogID]
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track(catalogID, generation: generation) }
        }
        if let progress = Self.progress(state) {
            for vm in waiting { vms.markDownloading(id: vm.id, progress: progress) }
        }
    }

    private static func progress(_ state: VMImageDownloadState?) -> Double? {
        if case .running(let progress, _, _) = state { return progress }
        return nil
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func checkKind(_ kind: VMKind, for config: VMConfig) throws {
        guard kind == config.kind else {
            throw VMErrors.failure("That image installs \(kind.displayName), not \(config.kind.displayName).",
                                   remedy: "Choose a \(config.kind.displayName) image.")
        }
    }
}
