import Foundation
import Combine
import Observation
import SwiftUI
import AppKit
@preconcurrency import UserNotifications

@MainActor
public final class AppState: ObservableObject {
    // MARK: - Dependencies

    @Published public var preferences: AppPreferences
    public let healthService: RuntimeHealthService
    private let liveService: ContainerCLIClient
    private let mockService: MockContainerRuntimeService

    public var runtimeService: ContainerRuntimeService {
        if preferences.useSimulationWhenCLIMissing && !installation.isInstalled {
            return mockService
        }
        return currentInjectedService ?? liveService
    }

    private var currentInjectedService: ContainerRuntimeService?

    /// The built-in Mock Sandbox (no CLI installed): privileged commands change the mock instead
    /// of opening Terminal.
    var sandboxMock: MockContainerRuntimeService? {
        (runtimeService as? MockContainerRuntimeService).flatMap { $0 === mockService || injectedMockActsAsSandbox ? $0 : nil }
    }

    /// Tests: an injected mock runtime behaves as the built-in Mock Sandbox (which needs a missing
    /// CLI and the user's own activity log to reach otherwise).
    var injectedMockActsAsSandbox = false

    // MARK: - Navigation & Global UI State

    @Published public var selectedSection: NavigationSection = .overview
    /// The toolbar's universal search text.
    @Published public var globalSearchQuery: String = ""
    /// A search for the Image Library to run when it next appears (set by universal search).
    @Published public var pendingLibrarySearch: String?
    /// The New VM wizard's kind and image, set by "Use for New VM…" on the VM Library page and
    /// opened by Virtual Machines when it next appears.
    @Published var pendingNewVM: PendingNewVM?
    /// Bumped by a user refresh (toolbar, ⌘R) so open views also reload what they fetched
    /// themselves: logs, a folder listing, stack logs.
    @Published public private(set) var refreshGeneration = 0
    @Published public private(set) var isUserRefreshing = false
    @Published public var showSetupWizard: Bool = false
    @Published public var showCreateContainerSheet: Bool = false
    /// The Inspect sheet (container, network, volume or image JSON) and the Save as Image sheet.
    @Published public var inspectTarget: InspectTarget?
    @Published public var saveAsImageContainerID: String?
    @Published public var createContainerInitialRequest: ContainerCreateRequest?
    /// The Create sheet's request is an intentionally vulnerable image: it starts only on an internal network.
    @Published var createContainerRequiresInternalNetwork = false
    /// Shown in the Create sheet when it opens (why a lab can't start yet).
    @Published var createContainerProblem: String?
    @Published public var editorDraftDockerfileText: String?
    @Published public var editorDraftSourceURL: URL?
    @Published public var editorDraftComposeYAML: String?
    @Published public var editorDraftComposeURL: URL?
    @Published public var showPullImageSheet: Bool = false
    @Published public var showBuildImageSheet: Bool = false
    /// The Reclaim Space wizard (Overview's disk card, Settings, the palette).
    @Published public var showReclaimSheet = false
    /// The ⌘K command palette.
    @Published public var showCommandPalette = false
    @Published public var activeError: LadaError?
    @Published public var statusFeedbackMessage: String?
    @Published public var startingContainerIDs: Set<String> = []
    /// Not published: it flips twice per poll and no view shows it, so publishing it only
    /// re-rendered the whole window.
    public private(set) var isRefreshing: Bool = false
    /// Counts changes Låda made to the runtime. A refresh that started before a change drops its
    /// lists (they may still hold what the change removed); see `refreshAfterChange`.
    private(set) var runtimeChangeCount = 0

    // MARK: - Runtime & Prerequisite State

    @Published public var hostEnvironment: HostEnvironmentInfo
    @Published public var installation: RuntimeInstallation
    @Published public var capabilities: RuntimeCapabilities
    @Published public var systemStatus: RuntimeSystemStatus
    @Published public var prerequisites: [PrerequisiteItem] = []
    @Published public var diskUsage: DiskUsageSummary = .init()
    /// Capacity of the drive holding the runtime's data (for the dashboard's disk donut).
    @Published public var hostDiskSpace: DiskSpaceSnapshot?
    /// Each container's root filesystem image: used on the Mac and room left (per-container donut).
    @Published public var containerDisks: [String: ContainerDiskSnapshot] = [:]
    @Published public var systemProperties: SystemProperties = .init()
    @Published public var dnsDomains: [String] = []
    /// The Create DNS Domain sheet, with this name filled in, while non-nil.
    @Published public var dnsDomainCreateDraft: String?
    /// Set after Låda wrote `[dns] domain` to `config.toml`: the services only read it on start.
    @Published public var dnsDefaultNeedsRestart = false
    /// The DNS domain being created or deleted in Terminal, while Låda waits for it.
    @Published public internal(set) var dnsChangeInFlight: String?
    /// A Settings tab to show the next time Settings appears (fix buttons, banners).
    @Published public var requestedSettingsTab: String?
    /// Opens a privileged `.command` script; Terminal.app runs it. Replaced in tests.
    public var privilegedScriptLauncher: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The runtime's user `config.toml` (see `ContainerConfigFile`). Replaced in tests.
    public var containerConfigURL: URL = ContainerConfigFile.userConfigURL()
    /// The config.toml the Mock Sandbox reads and writes instead: a file in a private temporary
    /// folder, so the sandbox never changes the real runtime's settings. Replaced in tests.
    public var mockSandboxConfigURL: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("Lada-MockSandbox-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("config.toml")
    /// The config.toml Låda reads and edits: the user's, or the Mock Sandbox's own.
    public var effectiveContainerConfigURL: URL { sandboxMock == nil ? containerConfigURL : mockSandboxConfigURL }
    @Published public var latestReleaseInfo: ReleaseAssetInfo?

    // MARK: - Resource Inventories

    @Published public var containers: [ContainerModel] = [] {
        didSet {
            workspaces.reconcile(with: containers)
            pruneTelemetry()
            superviseRestarts(previous: oldValue)
        }
    }
    @Published public var selectedContainerID: String?
    /// Per-container inspector state (tab, terminal session, files, logs) that survives switching
    /// containers and leaving the Containers section.
    public let workspaces = ContainerWorkspaceStore()
    /// The Stacks screen's compose file, activity and tab (survives leaving the screen).
    public let stacks = StackWorkspace()
    /// Stack groups the user collapsed in the Containers list (expanded by default).
    @Published public var collapsedContainerStacks: Set<String> = []
    @Published public var containerStats: [String: ContainerStatsModel] = [:]
    @Published public var containerTelemetryHistory: [String: [ContainerPerformanceSample]] = [:]
    @Published public var systemTelemetryHistory: [ContainerPerformanceSample] = []
    @Published public var portHealthMap: [UInt16: PortProbeResult] = [:]
    private var previousStatsTimestamp: [String: Date] = [:]

    @Published public var images: [ImageModel] = []
    @Published public var selectedImageID: String?

    @Published public var builderStatus: BuilderStatusModel = BuilderStatusModel(isRunning: false)
    @Published public var buildHistory: [BuildRecord] = []

    @Published public var networks: [NetworkModel] = []
    @Published public var selectedNetworkID: String?

    @Published public var volumes: [VolumeModel] = []
    @Published public var selectedVolumeID: String?

    @Published public var machines: [MachineModel] = [] {
        didSet {
            machineWorkspaces.reconcile(with: machines)
            pruneTelemetry()
        }
    }
    /// Per-machine inspector state (tab, terminal session, files, logs).
    public let machineWorkspaces = MachineWorkspaceStore()
    /// Node Graph layout, filters and zoom (kept while you visit other pages).
    public let nodeGraph = NodeGraphState()
    @Published public var selectedMachineID: String?

    @Published public var registries: [RegistryModel] = []
    /// This session's events, newest first: the Activity page's live tail, the Dashboard and VM
    /// Overview. The full history is `activityLog`.
    @Published public var activityEvents: [ActivityEvent] = []
    /// The persistent, hash-chained audit log (in memory under an injected runtime).
    public let activityLog: ActivityAuditLog

    // MARK: - Restart supervisor (see AppState+RestartSupervisor)

    /// Per-container restart policies (`restart-policies.json`).
    public let restartPolicyStore: RestartPolicyStore
    /// Stops (and kills, restarts) requested in Låda, by container, when requested.
    var userStopRequests: [String: Date] = [:]
    /// Låda's automatic restarts per container, for the backoff and crash-loop cap.
    var restartHistory: [String: [Date]] = [:]
    /// Restarts waiting out their backoff.
    var scheduledRestartIDs: Set<String> = []
    /// Containers Låda just restarted (or tried to): the next refresh treats them as having been
    /// running, so a container that dies again at once still counts as a crash.
    var supervisorRestartedIDs: Set<String> = []
    /// The decisions from the latest refresh (for tests).
    var lastRestartDecisions: [RestartDecision] = []
    /// Tests turn this off to check decisions without starting anything.
    var supervisorStartsRestarts = true
    /// Multiplies the backoff waits (tests shorten them).
    var supervisorBackoffScale: Double = 1
    /// Supervised starts still running (a poll during one isn't a new crash).
    var supervisedStartsInFlight: Set<String> = []
    /// True while Låda stops or restarts the container system: containers stopping with it are
    /// not crashes.
    var supervisionSuspended = false
    /// Auto-start waits for the container system when it wasn't running at launch.
    var autoStartPending = false
    /// Keeps App Nap from slowing the background poll and backoff timers while restart policies
    /// apply (see `updateRestartActivity`).
    var restartActivityToken: NSObjectProtocol?
    /// The CLI version whose `run --help` was last checked for `--restart`, and the answer.
    var restartFlagProbe: (version: SemanticVersion?, path: String?, advertised: Bool)?

    /// Registry passwords saved at login, for "Log In Again".
    private let credentialStore: CredentialStore

    /// Linux and macOS virtual machines on Apple's Virtualization framework (in-process; not the
    /// `container` CLI). Observable: views reading `machines` update on their own.
    public let virtualMachines: any VirtualMachineService
    /// Låda's private VM networks (vmnet, macOS 26).
    public let vmNetworks: any VMNetworkService
    /// Physical USB devices the user allowed for Låda, for passthrough into VMs (AccessoryAccess,
    /// macOS 27; none under the mock runtime unless a test adds them).
    public let usbAccessories: any USBAccessorySource
    /// Folders in the Virtual Machines list (in memory under the mock runtime).
    public let vmFolders: VMFolderModel
    /// Folders in the Containers list (their own file, never mixed with the VM folders; in memory
    /// under the mock runtime).
    public let containerFolders: ContainerFolderModel
    /// Installer images for VMs: catalog, library and downloads (owned here so VMs can wait on them).
    public let vmImages: any VMImageService
    /// Quick Install profiles (Settings → Quick Install) and the types given to custom ISOs.
    public let quickInstallProfiles: QuickInstallProfileStore
    /// Writes Quick Install seed volumes (hdiutil; recorded only under the mock runtime).
    let seedVolumeBuilder: any SeedVolumeBuilding
    /// Låda's SSH key (`LadaSSHKey`), given the public key blobs VMs were given (so a damaged key
    /// they use is reported, not replaced); a fixed sample under the mock runtime.
    let sshKeyProvider: (Set<String>) throws -> LadaSSHKey
    /// Reads Låda's VM processes on this Mac (libproc; a fixed set under the mock runtime).
    let vmProcessReader: any VMProcessReading
    /// SSH into VM guests (`/usr/bin/ssh`, `scp`; scripted under the mock runtime).
    let vmGuestShell: any VMGuestShell
    private var cachedSSHKey: LadaSSHKey?
    /// Each VM page's tab, SSH shell and Files state.
    public let vmWorkspaces = VMWorkspaceStore()
    /// Live VM numbers (VM Overview, the VM page).
    public lazy var vmTelemetry: VMTelemetry = VMTelemetry(
        reader: vmProcessReader, shell: vmGuestShell,
        machines: { [unowned self] in self.virtualMachines.machines },
        addresses: { [unowned self] in self.vmNetworkAddresses },
        sshKey: { [unowned self] in
            do {
                let key = try self.ladaSSHKey()
                return .success((key.privateKeyURL.path,
                                 key.privateKeyURL.deletingLastPathComponent().appendingPathComponent("known_hosts").path))
            } catch {
                return .failure(VMSSHError(message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        },
        controlFolder: { [unowned self] in self.vmGuestShell is LiveVMGuestShell ? VMSSHCommand.controlFolder() : nil })
    /// This Mac's time zone, locale and keyboard for Quick Install profiles that leave them empty
    /// (a fixed sample under the mock runtime).
    let quickInstallHostDefaults: @MainActor () -> QuickInstallHostDefaults
    /// Opens a VM's display window; set by the main window (only views can open windows).
    var openVMDisplay: ((UUID) -> Void)?
    /// Creates VMs from installer images, including ones still downloading.
    lazy var vmCreation: VMCreationCoordinator = {
        let coordinator = VMCreationCoordinator(vms: virtualMachines, images: vmImages, seedBuilder: seedVolumeBuilder) { [weak self] id in
            self?.openVMDisplay?(id)
        }
        coordinator.onFailure = { [weak self] name, error in
            self?.recordActivity(category: "Virtual Machines", title: "Set Up VM \(name)",
                                 detail: VMImageErrors.message(for: error), outcome: .failure)
        }
        return coordinator
    }()
    @Published public var selectedVirtualMachineID: UUID?
    /// Running VMs' addresses on macOS's NAT, from its DHCP leases (Network Map).
    @Published public internal(set) var vmNetworkAddresses: [UUID: String] = [:]
    /// Allocated bytes of the VM bundles on disk, measured on each full refresh (nil until a
    /// bundle exists to measure).
    @Published public internal(set) var vmBundleDiskBytes: Int64?
    /// The VM image library's size and missing files, read off the main actor whenever the
    /// library changes and on each full refresh (VM Overview).
    @Published public internal(set) var vmImageLibraryStats = VMImageLibraryStats()
    /// The last full refresh listed containers, networks and container machines without an error
    /// (the Network Map forgets saved positions of items that are gone only then).
    public internal(set) var lastInventoryComplete = false
    /// How `refreshVMDiskUsage()` measures the bundles (snapshots swap in a fixed sample, as the
    /// mock's bundles don't exist on disk).
    var vmBundleDiskProbe: @Sendable ([URL]) async -> Int64? = { bundles in
        await Task.detached(priority: .utility) { VMDiskUsage.allocatedBytes(ofBundles: bundles) }.value
    }
    /// The Network Map's drags, zoom and pan.
    public let networkMap: NetworkMapState

    /// Låda's own updates from GitHub Releases (`MockUpdateService` with the mock runtime injected).
    public let updateService: any UpdateService
    public let updates: UpdateController
    /// Set once the running VMs were saved or stopped for an update, so the relaunch's quit
    /// doesn't ask again.
    public internal(set) var virtualMachinesSettledForQuit = false
    /// The Save / Stop / Cancel question before an update restarts Låda; false is Cancel. A seam
    /// for tests (the real one shows an alert).
    var activeMachinesQuestion: @MainActor (any VirtualMachineService) async -> Bool = { service in
        await AppDelegate.prepareActiveMachinesForUpdate(service)
    }
    /// Why a VM can't start while an update is being installed.
    static let updateInstallingVMMessage = "Låda is installing an update; start the VM after it restarts."
    private var updateStateObserver: AnyCancellable?
    /// What this Mac reports about virtualization (`refreshHostCapabilities()`).
    @Published public private(set) var hostCapabilities: HostCapabilities?

    private var pollingTask: Task<Void, Never>?
    private var preferencesObserver: AnyCancellable?
    private var appActivityObserversInstalled: Bool = false
    private var adaptivePollTickCount: Int = 0

    // MARK: - Initialization

    public init(
        preferences: AppPreferences? = nil,
        injectedService: ContainerRuntimeService? = nil,
        healthService: RuntimeHealthService = RuntimeHealthService(),
        credentialStore: CredentialStore = KeychainCredentialStore(),
        restartPolicyStore: RestartPolicyStore? = nil,
        virtualMachineService: (any VirtualMachineService)? = nil,
        vmImageService: (any VMImageService)? = nil,
        vmNetworkService: (any VMNetworkService)? = nil,
        usbAccessorySource: (any USBAccessorySource)? = nil
    ) {
        self.credentialStore = credentialStore
        let resolvedPreferences = preferences ?? AppPreferences()
        // An injected runtime (tests, previews) gets a throwaway store, never the user's file.
        let policyStore = restartPolicyStore ?? RestartPolicyStore(
            fileURL: injectedService == nil
                ? resolvedPreferences.ladaDataDirectoryURL.appendingPathComponent("restart-policies.json")
                : FileManager.default.temporaryDirectory.appendingPathComponent("lada-restart-\(UUID().uuidString).json"))
        self.restartPolicyStore = policyStore
        // An injected runtime (tests, snapshots) logs in memory under the mock's user, so nothing
        // of this Mac shows.
        let activityLog = injectedService == nil
            ? ActivityAuditLog(storage: FileActivityLogStorage(folder: FileActivityLogStorage.defaultFolder()))
            : ActivityAuditLog(storage: MemoryActivityLogStorage(), user: "demo")
        self.activityLog = activityLog
        self.userStopRequests = Dictionary(uniqueKeysWithValues: policyStore.userStopped.map { ($0, Date.distantPast) })
        self.preferences = resolvedPreferences
        self.currentInjectedService = injectedService
        self.healthService = healthService
        self.liveService = ContainerCLIClient()
        self.mockService = MockContainerRuntimeService()
        // With the mock runtime injected (tests, snapshots) the VM section shows mock VMs too.
        let networks = vmNetworkService
            ?? (injectedService is MockContainerRuntimeService ? MockVMNetworkService() : LiveVMNetworkService())
        self.vmNetworks = networks
        self.vmFolders = VMFolderModel(store: injectedService is MockContainerRuntimeService ? nil : VMFolderStore())
        self.containerFolders = ContainerFolderModel(
            store: injectedService is MockContainerRuntimeService ? nil : ContainerFolderStore())
        self.virtualMachines = virtualMachineService
            ?? (injectedService is MockContainerRuntimeService
                ? MockVirtualMachineService.withSampleMachines(networks: networks)
                : LiveVirtualMachineService(networks: networks))
        self.usbAccessories = usbAccessorySource
            ?? (injectedService is MockContainerRuntimeService ? MockUSBAccessorySource() : LiveUSBAccessorySource())
        // Tests and snapshots neither read nor save the user's map arrangement.
        self.networkMap = NetworkMapState(defaults: injectedService == nil ? .standard : nil)
        let usesMockUpdates = injectedService is MockContainerRuntimeService
        let updater: any UpdateService = usesMockUpdates ? MockUpdateService() : LiveUpdateService()
        if !usesMockUpdates {
            // Update copies left by earlier sessions; folders this session creates are newer.
            let launch = Date()
            Task.detached(priority: .utility) { LiveUpdateService.removeStaleWorkFolders(createdBefore: launch) }
        }
        self.updateService = updater
        self.updates = UpdateController(
            service: updater,
            // The mock runtime (tests, snapshots) keeps no check time, so none leaks into a snapshot.
            lastChecked: usesMockUpdates ? nil : resolvedPreferences.lastUpdateCheck,
            installability: {
                // The mock installs nothing, so a stand-in location is enough.
                usesMockUpdates
                    ? .installable(bundleURL: URL(fileURLWithPath: "/Applications/Lada.app"))
                    : LiveUpdateService.installabilityOfRunningApp()
            },
            isStartupCheckEnabled: { resolvedPreferences.checkForUpdatesAtStartup },
            confirmQuit: { true }
        )
        self.vmImages = vmImageService
            ?? (injectedService is MockContainerRuntimeService ? MockVMImageService() : LiveVMImageService())
        // Tests and snapshots never read or write the user's profiles or SSH key.
        if injectedService is MockContainerRuntimeService {
            self.quickInstallProfiles = QuickInstallProfileStore(fileURL: nil)
            self.seedVolumeBuilder = MockSeedVolumeBuilder()
            self.sshKeyProvider = { _ in QuickInstallSample.key }
            self.vmProcessReader = MockVMProcessReader()
            self.vmGuestShell = MockVMGuestShell()
            self.quickInstallHostDefaults = { QuickInstallSample.hostDefaults }
        } else {
            self.quickInstallProfiles = QuickInstallProfileStore()
            self.seedVolumeBuilder = LiveSeedVolumeBuilder()
            // Quick Install files a Låda that stopped mid-build left behind (they hold a password hash).
            LiveSeedVolumeBuilder.sweepStaleStaging()
            self.sshKeyProvider = { try LadaSSHKey.ensure(keysGivenToVMs: $0) }
            self.vmProcessReader = LiveVMProcessReader()
            self.vmGuestShell = LiveVMGuestShell()
            self.quickInstallHostDefaults = { QuickInstallHostDefaults.current() }
        }

        let initialService = injectedService ?? liveService
        let detectedHost = initialService.detectHostEnvironment()
        let initialInstall = RuntimeInstallation(isInstalled: false, executablePath: nil)
        self.hostEnvironment = detectedHost
        self.installation = initialInstall
        self.capabilities = initialService.getCapabilities(installation: initialInstall, host: detectedHost)
        self.systemStatus = RuntimeSystemStatus(state: .missingCLI)
        self.selectedSection = resolvedPreferences.defaultLandingSection

        // Settings changes (accent, density, appearance) re-render every view, not only Settings.
        preferencesObserver = resolvedPreferences.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        vmFolders.knownVMs = { [weak self] in Set(self?.virtualMachines.machines.map(\.id) ?? []) }
        containerFolders.knownItems = { [weak self] in self?.containerFolderItems ?? [] }
        reconcileVMWorkspacesOnChange()
        // A device unplugged from the Mac leaves the VM that had it.
        usbAccessories.onDisconnect = { [weak self] deviceID in
            self?.virtualMachines.usbAccessoryDisconnected(deviceID)
        }
        (virtualMachines as? LiveVirtualMachineService)?.isAccessoryListed = { [weak self] deviceID in
            self?.usbAccessories.accessories.contains { $0.id == deviceID } == true
        }
        virtualMachines.onNetworkLost = { [weak self] id, message in
            let name = self?.virtualMachines.machine(id)?.name ?? "VM"
            self?.recordActivity(category: "Virtual Machines", title: "VM \(name) Lost Its Network", detail: message, outcome: .failure)
        }

        if !usesMockUpdates {
            updates.onChecked = { resolvedPreferences.lastUpdateCheck = $0 }
        }
        updates.onActivity = { [weak self] title, detail, outcome in
            self?.recordActivity(category: "Updates", title: title, detail: detail, outcome: outcome)
        }
        updates.confirmQuit = { [weak self] in
            guard let self else { return false }
            guard await self.activeMachinesQuestion(self.virtualMachines) else { return false }
            self.virtualMachinesSettledForQuit = true
            return true
        }
        // A VM started while the install ran would be ended by the restart without asking.
        updates.confirmRelaunch = { [weak self] in
            guard let self else { return false }
            guard !self.virtualMachines.activeMachines.isEmpty else { return true }
            self.virtualMachinesSettledForQuit = false
            guard await self.activeMachinesQuestion(self.virtualMachines) else { return false }
            self.virtualMachinesSettledForQuit = true
            return true
        }
        // No VM starts while the update is installed and Låda restarts.
        updateStateObserver = updates.$state.sink { [weak self] state in
            guard let self else { return }
            if case .installing = state {
                self.virtualMachines.startBlockedReason = Self.updateInstallingVMMessage
            } else {
                self.virtualMachines.startBlockedReason = nil
            }
        }
        // Låda stays open: VMs started from now on must be asked about at Quit again.
        updates.onInstallAborted = { [weak self] in self?.virtualMachinesSettledForQuit = false }

        loadPersistedBuildHistory()
        policyStore.onSaveFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.recordActivity(category: "Containers", title: "Restart Policies Not Saved", detail: message, outcome: .failure)
            }
        }
        self.prerequisites = healthService.evaluatePrerequisites(
            host: detectedHost,
            installation: initialInstall,
            systemStatus: self.systemStatus
        )
        observeVirtualMachineStates()
        observeVMImageLibrary()
        Task { await refreshVMImageLibraryStats() }
    }

    // MARK: - Virtual machines

    /// How `refreshHostCapabilities()` reads this Mac (snapshots swap in a fixed sample, so README
    /// images never show the machine they were taken on).
    var hostCapabilitiesProbe: (String?) -> HostCapabilities = { HostCapabilities.probe(runtimeVersion: $0) }

    public func refreshHostCapabilities() {
        hostCapabilities = hostCapabilitiesProbe(installation.cliVersion?.description)
    }

    /// The start of the VMs marked "Start when Låda opens", while it runs (tests await it).
    private(set) var vmLaunchStartTask: Task<Void, Never>?

    /// Starts the VMs marked "Start when Låda opens" (Apple's two-macOS limit and a blocked start
    /// respected); each one that can't start is recorded in Activity with the reason.
    func startVirtualMachinesAtLaunch() async {
        let selection = VMLaunchSelection.make(machines: virtualMachines.machines, blockedReason: virtualMachines.startBlockedReason)
        for skipped in selection.skipped {
            recordActivity(category: "Virtual Machines", title: "VM \(skipped.name) Not Started at Launch",
                           detail: skipped.reason, outcome: .warning)
        }
        for id in selection.start {
            let name = virtualMachines.machine(id)?.name ?? id.uuidString
            do {
                try await virtualMachines.start(id: id)
                recordActivity(category: "Virtual Machines", title: "Started VM \(name) at Launch",
                               detail: "“\(name)” is set to start when Låda opens.", outcome: .success)
            } catch {
                recordActivity(category: "Virtual Machines", title: "VM \(name) Not Started at Launch",
                               detail: VMImageErrors.message(for: error), outcome: .failure)
            }
        }
    }

    // MARK: - Lifecycle & Discovery

    /// The VM part of start-up ran: the bootstrap runs again whenever the main window reopens, and
    /// VMs the user stopped since must stay stopped.
    private var vmLaunchWorkDone = false

    /// Deletes monthly Activity files older than the retention setting (once per launch).
    private var activityPruned = false
    func pruneActivityLog(now: Date = Date()) async {
        guard !activityPruned else { return }
        activityPruned = true
        let retention = preferences.activityRetention
        let deleted = await activityLog.prune(retention: retention, now: now)
        guard !deleted.isEmpty else { return }
        recordActivity(category: "Activity", title: "Old Activity Deleted",
                       detail: "Deleted the activity of \(deleted.joined(separator: ", ")): older than \(retention.title) (Settings → General).")
    }

    /// Settings → Delete Log…: deletes every saved entry, then logs that it did.
    public func deleteActivityLog() async {
        do {
            try await activityLog.deleteAll()
            recordActivity(category: "Activity", title: "Activity Log Deleted",
                           detail: "Every saved activity entry was deleted from Settings → General.", outcome: .warning)
        } catch let error as LadaError {
            activeError = error
        } catch {
            activeError = LadaError(category: .internalError, explanation: error.localizedDescription,
                                    suggestedRemediation: "Try again.")
        }
    }

    public func performInitialBootstrap() async {
        await pruneActivityLog()
        if let problem = restartPolicyStore.loadProblem {
            recordActivity(category: "Containers", title: "Restart Policies Reset", detail: problem, outcome: .warning)
        }
        if let problem = (vmImages as? LiveVMImageService)?.loadProblem {
            recordActivity(category: "Virtual Machines", title: "VM Image Library Rebuilt", detail: problem, outcome: .warning)
        }
        await refreshAll(isUserInitiated: false)
        await autoStartContainersAtLaunch()
        let firstVMLaunch = !vmLaunchWorkDone
        vmLaunchWorkDone = true
        if firstVMLaunch, let problem = vmNetworks.loadProblem {
            recordActivity(category: "Virtual Machines", title: "VM Networks Reset", detail: problem, outcome: .warning)
        }
        if firstVMLaunch, let problem = vmFolders.loadProblem {
            recordActivity(category: "Virtual Machines", title: "VM Folders Reset", detail: problem, outcome: .warning)
        }
        if firstVMLaunch, let problem = containerFolders.loadProblem {
            recordActivity(category: "Containers", title: "Container Folders Reset", detail: problem, outcome: .warning)
        }
        virtualMachines.refresh()
        vmCreation.resumePendingAtLaunch()
        if !preferences.hasCompletedFirstLaunchSetup || !installation.isInstalled || !hostEnvironment.isAppleSilicon || !hostEnvironment.isSupportedMacOS {
            if !preferences.hasCompletedFirstLaunchSetup {
                showSetupWizard = true
            }
        }
        installAppActivityObserversIfNeeded()
        startBackgroundRefreshLoop()
        // VM starts (a macOS restore can take many seconds) run on their own, so set-up, polling and
        // the update check never wait for them.
        if firstVMLaunch {
            vmLaunchStartTask = Task { [weak self] in await self?.startVirtualMachinesAtLaunch() }
        }
        // After the first refresh, so the check never slows start-up.
        // The controller skips it when the preference is off.
        Task { [updates] in await updates.check(userInitiated: false) }
    }

    private func installAppActivityObserversIfNeeded() {
        guard !appActivityObserversInstalled else { return }
        appActivityObserversInstalled = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshFastWorkloadState()
            }
        }
    }

    public func startBackgroundRefreshLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                let fastInterval = Self.pollIntervalSeconds
                try? await Task.sleep(for: .seconds(fastInterval))
                guard !Task.isCancelled, let self else { break }
                // In the background, keep only the container list going, and only while a listed
                // container has a restart policy Låda applies.
                let isActive = NSApplication.shared.isActive
                guard isActive || self.hasSupervisedContainers, !self.isRefreshing else { continue }
                guard isActive else {
                    await self.refreshContainerListForSupervisor()
                    continue
                }
                self.adaptivePollTickCount += 1
                let fullRefreshCadenceTicks = max(2, (self.preferences.autoRefreshIntervalSeconds * 2) / fastInterval)
                if self.adaptivePollTickCount % fullRefreshCadenceTicks == 0 {
                    await self.refreshAll(isUserInitiated: false)
                } else {
                    await self.refreshFastWorkloadState()
                }
            }
        }
    }

    /// Refresh from the toolbar or ⌘R: waits for a poll in progress instead of being skipped by
    /// it, refreshes everything, then tells open views to reload their own data.
    public func userRefresh() async {
        guard !isUserRefreshing else { return }
        isUserRefreshing = true
        defer { isUserRefreshing = false }
        for _ in 0..<50 where isRefreshing {
            try? await Task.sleep(for: .milliseconds(100))
        }
        await refreshAll(isUserInitiated: true)
        refreshGeneration += 1
    }

    // MARK: - Universal search

    public var searchInputs: UniversalSearch.Inputs {
        var inputs = UniversalSearch.Inputs()
        inputs.containers = containers
        inputs.images = images
        inputs.machines = machines
        inputs.volumes = volumes
        inputs.networks = networks
        inputs.registries = registries
        inputs.catalog = DockerHubService.curatedCatalog
        return inputs
    }

    // MARK: - Command palette and Reclaim Space

    private static let recentPaletteKey = "lada.palette.recentActions"

    public var paletteContext: PaletteContext {
        PaletteContext(selectedContainerID: selectedSection == .containers ? selectedContainerID : nil,
                       recentActionIDs: UserDefaults.standard.stringArray(forKey: Self.recentPaletteKey) ?? [])
    }

    /// Runs a palette action and remembers it (newest first, ten kept). Bulk actions only run once
    /// the palette has asked the user (`confirmed: true`); without that they do nothing.
    public func perform(_ action: PaletteAction, confirmed: Bool = false) {
        if action.needsConfirmation && !confirmed { return }
        var recent = (UserDefaults.standard.stringArray(forKey: Self.recentPaletteKey) ?? []).filter { $0 != action.id }
        recent.insert(action.id, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(10)), forKey: Self.recentPaletteKey)
        switch action {
        case .newContainer:
            presentCreateContainer(with: nil)
        case .pullImage:
            selectedSection = .images
            showPullImageSheet = true
        case .reclaimSpace: showReclaimSheet = true
        case .startAll:
            let ids = containers.filter { $0.state != .running && !$0.isRuntimeManaged }.map(\.id)
            Task { await startContainers(ids: ids) }
        case .stopAll:
            let ids = containers.filter { $0.state == .running && !$0.isRuntimeManaged }.map(\.id)
            Task { await stopContainers(ids: ids) }
        case .buildImage: selectedSection = .dockerfileEditor
        case .newStack:
            selectedSection = .stacks
            if stacks.isEmpty { stacks.newStack(named: "my-stack") }
        case .settings: selectedSection = .settings
        case .start(let id): Task { await startContainerWithVerification(id: id) }
        case .stop(let id): Task { await stopContainers(ids: [id]) }
        case .restart(let id):
            Task {
                await performOperation(category: "Containers", title: "Restart Container \(id)",
                                       redactedCommand: "container restart \(id)") {
                    try await self.restartContainer(id: id)
                    return "Restarted '\(id)'."
                }
            }
        case .openTerminal(let id): openExternalTerminalForContainer(id: id)
        }
    }

    /// The reclaim plan for what Låda currently lists, plus the runtime's own containers.
    public func reclaimPlan(includeAllUnusedImages: Bool, runtimeManaged: [ContainerModel] = []) -> ReclaimPlan {
        ReclaimPlan.make(containers: containers + runtimeManaged, images: images, volumes: volumes, networks: networks,
                         includeAllUnusedImages: includeAllUnusedImages,
                         protectedImageReferences: [systemProperties.build.image, systemProperties.vminit.image, preferences.scannerImageReference],
                         protectedVolumeNames: [ImageScanCommands.cacheVolume])
    }

    /// What a Reclaim Space run did.
    public struct ReclaimOutcome: Sendable {
        public var removed: [ReclaimItem] = []
        /// Confirmed items that are no longer unused (or could not be re-checked): not deleted.
        public var skipped: [ReclaimItem] = []
        public var failed: [(item: ReclaimItem, reason: String)] = []
        /// `system df` read straight from the runtime; nil when it could not be read.
        public var before: DiskUsageSummary?
        public var after: DiskUsageSummary?
    }

    /// Deletes exactly the confirmed items, one command each. Before deleting, the lists are read
    /// again and an item that is no longer listed as unused is skipped and reported. If the lists
    /// cannot be re-read, nothing is deleted.
    public func reclaimSpace(confirmed: [ReclaimItem], allUnusedImages: Bool) async -> ReclaimOutcome {
        var outcome = ReclaimOutcome()
        let service = runtimeService
        outcome.before = try? await service.getSystemDiskUsage()
        if let c = try? await service.listContainers(includeStopped: true),
           let managed = try? await service.listRuntimeManagedContainers(),
           let i = try? await service.listImages(),
           let v = try? await service.listVolumes(),
           let n = try? await service.listNetworks() {
            let props = (try? await service.getSystemProperties()) ?? systemProperties
            let fresh = ReclaimPlan.make(containers: c + managed, images: i, volumes: v, networks: n,
                                         includeAllUnusedImages: allUnusedImages,
                                         protectedImageReferences: [props.build.image, props.vminit.image, preferences.scannerImageReference],
                                         protectedVolumeNames: [ImageScanCommands.cacheVolume])
            let split = ReclaimPlan.recheck(confirmed: confirmed, fresh: fresh)
            outcome.skipped = split.skipped
            for item in split.delete {
                let started = Date()
                do {
                    switch item.step {
                    case .images: try await service.deleteImage(reference: item.target, force: false)
                    case .volumes: try await service.deleteVolume(name: item.target)
                    case .networks: try await service.deleteNetwork(name: item.target)
                    // Through the supervisor's choke point: the policy goes with the container.
                    case .containers: try await deleteContainer(id: item.target, force: false, checkStack: false)
                    }
                    outcome.removed.append(item)
                    recordActivity(category: item.step.category, title: item.step.title, detail: "Deleted '\(item.label)'.",
                                   redactedCommand: "container " + item.step.arguments(targets: [item.target]).joined(separator: " "),
                                   outcome: .success, durationMs: Int(Date().timeIntervalSince(started) * 1000), startedAt: started)
                } catch {
                    let reason = (error as? LadaError)?.explanation ?? error.localizedDescription
                    outcome.failed.append((item, reason))
                    recordActivity(category: item.step.category, title: item.step.title, detail: "'\(item.label)': \(reason)",
                                   redactedCommand: "container " + item.step.arguments(targets: [item.target]).joined(separator: " "),
                                   outcome: .failure, durationMs: Int(Date().timeIntervalSince(started) * 1000), startedAt: started)
                }
            }
            // One list for the whole run: a stack whose containers are all gone leaves its folder.
            let removedContainers = Set(outcome.removed.filter { $0.step == .containers }.map(\.target))
            await forgetFolderItemsGone((c + managed).filter { removedContainers.contains($0.id) && $0.composeProject != nil })
        } else {
            outcome.skipped = confirmed
        }
        outcome.after = try? await service.getSystemDiskUsage()
        await refreshAfterChange()
        return outcome
    }

    /// Goes to a search result's page and selects it.
    public func open(_ destination: UniversalSearchResult.Destination) {
        switch destination {
        case .container(let id):
            if let project = containers.first(where: { $0.id == id })?.composeProject {
                collapsedContainerStacks.remove(project)
            }
            selectedSection = .containers
            selectedContainerID = id
        case .stack(let name):
            collapsedContainerStacks.remove(name)
            selectedSection = .containers
            selectedContainerID = ContainerListRow.stackPrefix + name
        case .image(let id):
            selectedSection = .images
            selectedImageID = id
        case .machine(let id):
            selectedSection = .machines
            selectedMachineID = id
        case .volume(let id):
            selectedSection = .volumes
            selectedVolumeID = id
        case .network(let id):
            // The map has no selection: show the network in the list, with its details.
            if preferences.networksShowMap { preferences.networksShowMap = false }
            selectedSection = .networks
            selectedNetworkID = id
        case .registry:
            selectedSection = .registries
        case .libraryImage(let name):
            pendingLibrarySearch = name
            selectedSection = .imageLibrary
        case .virtualMachine(let id):
            selectedSection = .virtualMachines
            selectedVirtualMachineID = id
        case .section(let section):
            selectedSection = section
        }
    }

    /// One poll cadence for the container list and telemetry. Charts keep
    /// `telemetryHistoryLength` points of this interval; views no longer run their own stats loops.
    static let pollIntervalSeconds = 2

    /// Assigns only when the value changed, so an unchanged poll result doesn't publish (each
    /// publish re-renders every view observing `AppState`).
    func assignIfChanged<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppState, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// Lightweight adaptive poll that refreshes only containers, single-call batched stats, and live port health probes.
    public func refreshFastWorkloadState() async {
        guard !isRefreshing, installation.isInstalled, systemStatus.state == .running else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let changesAtStart = runtimeChangeCount

        let active = runtimeService
        async let containersTask = try? active.listContainers(includeStopped: true)
        async let statsTask = try? active.getContainerStats(ids: [])

        if let c = await containersTask, changesAtStart == runtimeChangeCount {
            assignIfChanged(\.containers, c)
        }
        if let stats = await statsTask, !stats.isEmpty {
            ingestStatsSnapshot(stats)
        }
        await probeAllPublishedPorts()
    }

    public func probeAllPublishedPorts() async {
        let runningPorts: [(host: String, port: UInt16)] = containers
            .filter { $0.state == .running }
            .flatMap { $0.configuration.publishedPorts }
            .map { ($0.hostAddress, $0.hostPort) }

        guard !runningPorts.isEmpty else {
            if !portHealthMap.isEmpty {
                portHealthMap.removeAll()
            }
            return
        }

        var updated: [UInt16: PortProbeResult] = [:]
        await withTaskGroup(of: PortProbeResult.self) { group in
            for item in runningPorts {
                group.addTask {
                    await PortHealthProber.probe(host: item.host, port: item.port)
                }
            }
            for await result in group {
                updated[result.hostPort] = result
            }
        }
        assignIfChanged(\.portHealthMap, updated)
    }

    /// Låda's SSH key, made the first time (kept once loaded).
    func ladaSSHKey() throws -> LadaSSHKey {
        if let cachedSSHKey { return cachedSSHKey }
        let given = Set(virtualMachines.machines.compactMap { $0.config?.guestAccess?.authorizedKey.flatMap(LadaSSHKey.blob(ofLine:)) })
        let key = try sshKeyProvider(given)
        cachedSSHKey = key
        return key
    }

    /// Ends the SSH shells of VMs that stopped and forgets deleted VMs' workspaces whenever the
    /// VM list changes, whether or not a VM page is open (like containers and machines).
    private func reconcileVMWorkspacesOnChange() {
        withObservationTracking {
            _ = virtualMachines.machines
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.vmWorkspaces.reconcile(with: self.virtualMachines.machines)
                self.reconcileVMWorkspacesOnChange()
            }
        }
    }

    /// Låda's SSH public key line (Quick Install, Configure → Guest Access).
    func quickInstallPublicKey() throws -> String {
        try ladaSSHKey().publicKeyLine
    }

    /// Re-reads the running VMs' NAT addresses (a small file read; never fails).
    public func refreshVMNetworkAddresses() async {
        assignIfChanged(\.vmNetworkAddresses, await vmAddressReader())
    }

    /// How the VM addresses are read (tests count and script the answers).
    lazy var vmAddressReader: @MainActor () async -> [UUID: String] = { [unowned self] in
        await self.virtualMachines.networkAddresses()
    }
    /// macOS writes a VM's DHCP lease a few seconds after it boots: after a VM becomes active its
    /// address is read again after these waits, until it is found or the VM stops.
    static let vmAddressRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(20)]
    /// The wait between those reads (tests skip it).
    var vmAddressSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// One address watch per VM that became active.
    private(set) var vmAddressWatchers: [UUID: Task<Void, Never>] = [:]
    private var activeVirtualMachineIDs: Set<UUID> = []

    /// Follows the VMs' states: a VM that becomes active is watched until its address shows; one
    /// that stops loses its address at once.
    private func observeVirtualMachineStates() {
        let active = withObservationTracking {
            Set(virtualMachines.machines.filter { $0.state.isActive }.map(\.id))
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeVirtualMachineStates() }
        }
        let started = active.subtracting(activeVirtualMachineIDs)
        let stopped = !activeVirtualMachineIDs.subtracting(active).isEmpty
        activeVirtualMachineIDs = active
        for id in started { watchVMAddress(id) }
        if stopped { Task { await refreshVMNetworkAddresses() } }
    }

    private func watchVMAddress(_ id: UUID) {
        guard vmAddressWatchers[id] == nil else { return }
        vmAddressWatchers[id] = Task { [weak self] in
            await self?.refreshVMNetworkAddresses()
            for delay in Self.vmAddressRetryDelays {
                guard let self, self.vmNetworkAddresses[id] == nil,
                      self.virtualMachines.machine(id)?.state.isActive == true else { break }
                await self.vmAddressSleep(delay)
                await self.refreshVMNetworkAddresses()
            }
            self?.vmAddressWatchers[id] = nil
        }
    }

    public func refreshVMImageLibraryStats() async {
        assignIfChanged(\.vmImageLibraryStats, await vmImages.libraryStats())
    }

    /// Re-reads the library stats when the library's entries change.
    private func observeVMImageLibrary() {
        _ = withObservationTracking {
            vmImages.library
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeVMImageLibrary()
                await self.refreshVMImageLibraryStats()
            }
        }
    }

    /// Re-measures what the VM bundles take on disk (off the main actor; file metadata only).
    public func refreshVMDiskUsage() async {
        vmDiskProbeCount += 1
        let mine = vmDiskProbeCount
        let bundles = virtualMachines.machines.map(\.bundleURL)
        let bytes = await vmBundleDiskProbe(bundles)
        // A newer measurement (after a VM was added or deleted) started meanwhile: it wins.
        guard mine == vmDiskProbeCount else { return }
        assignIfChanged(\.vmBundleDiskBytes, bytes)
    }
    private var vmDiskProbeCount = 0

    /// Marks that Låda just changed the runtime, so refreshes already in flight drop their lists.
    func noteRuntimeChanged() {
        runtimeChangeCount += 1
    }

    /// Refreshes after a change Låda made, so it shows at once: refreshes already in flight drop
    /// their (older) lists, and the lists are read again now. It doesn't wait for a refresh in
    /// flight, which may be the one that made the change (outage recovery, auto-start).
    public func refreshAfterChange() async {
        noteRuntimeChanged()
        if isRefreshing {
            await refreshInventoryLists()
        } else {
            await refreshAll(isUserInitiated: false)
        }
    }

    /// After a change to the runtime itself (container system start, stop, restart, kernel
    /// install): waits for a refresh in flight, as a user refresh does, then refreshes everything,
    /// so the status, setup checks and lists all follow. Never called from inside a refresh.
    public func refreshAfterRuntimeChange() async {
        noteRuntimeChanged()
        for _ in 0..<50 where isRefreshing {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if isRefreshing {
            await refreshInventoryLists()
        } else {
            await refreshAll(isUserInitiated: false)
        }
    }

    /// The lists a change can touch and the system status, outside the refresh guard (see
    /// `refreshAfterChange`).
    private func refreshInventoryLists() async {
        let changesAtStart = runtimeChangeCount
        let active = runtimeService
        async let statusTask = try? active.getSystemStatus()
        async let containersTask = try? active.listContainers(includeStopped: true)
        async let imagesTask = try? active.listImages()
        async let networksTask = try? active.listNetworks()
        async let volumesTask = try? active.listVolumes()
        async let machinesTask = try? active.listMachines()
        async let registriesTask = try? active.listRegistries()
        async let dfTask = try? active.getSystemDiskUsage()
        async let builderTask = try? active.getBuilderStatus()
        let lists = (await containersTask, await imagesTask, await networksTask,
                     await volumesTask, await machinesTask, await registriesTask)
        let (df, builder, status) = (await dfTask, await builderTask, await statusTask)
        guard changesAtStart == runtimeChangeCount else { return }
        // Only towards stopped: the runtime coming up is left to refreshAll, which clears
        // supervisionSuspended and runs outage recovery when it sees that change.
        if let status, status.state != .running || systemStatus.state == .running {
            assignIfChanged(\.systemStatus, status)
        }
        if let c = lists.0 { assignIfChanged(\.containers, c) }
        if let i = lists.1 { assignIfChanged(\.images, i) }
        if let n = lists.2 { assignIfChanged(\.networks, n) }
        if let v = lists.3 { assignIfChanged(\.volumes, v) }
        if let m = lists.4 { assignIfChanged(\.machines, m) }
        if let r = lists.5 { assignIfChanged(\.registries, r) }
        if let df { assignIfChanged(\.diskUsage, df) }
        if let builder { assignIfChanged(\.builderStatus, builder) }
    }

    public func refreshAll(isUserInitiated: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let changesAtStart = runtimeChangeCount

        let customPath = preferences.customCLIExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        liveService.setCustomExecutablePath(customPath.isEmpty ? nil : customPath)

        // Always check real installation first unless an explicit mock was injected for tests
        let discoveryTarget: ContainerRuntimeService = currentInjectedService ?? liveService
        let detectedHost = discoveryTarget.detectHostEnvironment()
        self.hostEnvironment = detectedHost

        let discoveredInstall = (try? await discoveryTarget.discoverRuntime(
            customExecutablePath: customPath.isEmpty ? nil : customPath
        )) ?? RuntimeInstallation(isInstalled: false, executablePath: nil)

        if preferences.useSimulationWhenCLIMissing && !discoveredInstall.isInstalled && currentInjectedService == nil {
            assignIfChanged(\.installation, (try? await mockService.discoverRuntime()) ?? discoveredInstall)
        } else {
            assignIfChanged(\.installation, discoveredInstall)
        }

        let active = runtimeService
        assignIfChanged(\.capabilities, active.getCapabilities(installation: self.installation, host: detectedHost)
            .withRestartFlag(advertised: await restartFlagAdvertised(by: active)))

        let status = (try? await active.getSystemStatus()) ?? RuntimeSystemStatus(
            state: self.installation.isInstalled ? .stopped : .missingCLI
        )
        // The container system just came (back) up: the list Låda still holds is from before it
        // went down, so its containers stopping now are not crashes.
        let runtimeCameUp = systemStatus.state != .running && status.state == .running
        assignIfChanged(\.systemStatus, status)
        assignIfChanged(\.prerequisites, healthService.evaluatePrerequisites(
            host: detectedHost,
            installation: self.installation,
            systemStatus: status
        ))

        await refreshVMNetworkAddresses()
        await refreshVMDiskUsage()
        await refreshVMImageLibraryStats()

        guard self.installation.isInstalled else {
            if isUserInitiated {
                recordActivity(
                    category: "Runtime",
                    title: "Runtime Discovery",
                    detail: "Apple `container` CLI is not installed on this system.",
                    outcome: .warning
                )
            }
            return
        }

        // Load inventories concurrently when CLI is installed
        if status.state == .running {
            async let containersTask = try? active.listContainers(includeStopped: true)
            async let imagesTask = try? active.listImages()
            async let networksTask = try? active.listNetworks()
            async let volumesTask = try? active.listVolumes()
            async let machinesTask = try? active.listMachines()
            async let registriesTask = try? active.listRegistries()
            async let dfTask = try? active.getSystemDiskUsage()
            async let propsTask = try? active.getSystemProperties()
            async let builderTask = try? active.getBuilderStatus()
            async let statsTask = try? active.getContainerStats(ids: [])
            async let dnsTask = try? active.listDNSDomains()

            let listedContainers = await containersTask
            let listedImages = await imagesTask
            let listedNetworks = await networksTask
            let listedVolumes = await volumesTask
            let listedMachines = await machinesTask
            let listedRegistries = await registriesTask
            let listedDiskUsage = await dfTask
            let listedDNS = await dnsTask
            // Lists read before a change Låda made may still hold what it removed: they are
            // dropped, and the refresh that change triggers assigns fresh ones. The rest (disk
            // space, properties, stats, ports) still updates. A runtime that just came back up
            // still gets its container list, or its outage recovery would be missed.
            let listsCurrent = changesAtStart == runtimeChangeCount
            if listsCurrent {
                lastInventoryComplete = listedContainers != nil && listedNetworks != nil && listedMachines != nil
            }
            if let c = listedContainers, listsCurrent || runtimeCameUp {
                if runtimeCameUp || supervisionSuspended {
                    // An outage Låda didn't cause: the runtime went down on its own.
                    let unplanned = runtimeCameUp && !supervisionSuspended
                    let before = containers
                    assignWithoutSupervision(c)
                    // A system stop from Låda ends once the system is seen running again.
                    if runtimeCameUp { supervisionSuspended = false }
                    if unplanned { await recoverFromRuntimeOutage(previous: before) }
                } else {
                    assignIfChanged(\.containers, c)
                }
            }
            // Checked again: outage recovery above may itself have changed the runtime.
            let otherListsCurrent = changesAtStart == runtimeChangeCount
            if otherListsCurrent {
                if let i = listedImages { assignIfChanged(\.images, i) }
                if let n = listedNetworks { assignIfChanged(\.networks, n) }
                if let v = listedVolumes { assignIfChanged(\.volumes, v) }
                if let m = listedMachines { assignIfChanged(\.machines, m) }
                if let r = listedRegistries { assignIfChanged(\.registries, r) }
                if let df = listedDiskUsage { assignIfChanged(\.diskUsage, df) }
                if let dns = listedDNS { assignIfChanged(\.dnsDomains, dns) }
            }
            let dataRoot = installation.appRootPath ?? (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/com.apple.container")
            assignIfChanged(\.hostDiskSpace, DiskSpaceSnapshot.read(path: dataRoot))
            assignIfChanged(\.containerDisks, Self.readContainerDisks(ids: containers.map(\.id), dataRoot: dataRoot, hostAvailable: hostDiskSpace?.availableBytes ?? 0))
            if let p = await propsTask { assignIfChanged(\.systemProperties, p) }
            if let b = await builderTask, otherListsCurrent { assignIfChanged(\.builderStatus, b) }
            if let stats = await statsTask {
                ingestStatsSnapshot(stats)
            }
            await probeAllPublishedPorts()
            if runtimeCameUp && autoStartPending {
                await autoStartContainersAtLaunch()
            }
        } else {
            lastInventoryComplete = false
            // Even when API server is stopped, registry list and system properties work offline
            if let r = try? await active.listRegistries() { assignIfChanged(\.registries, r) }
            if let p = try? await active.getSystemProperties() { assignIfChanged(\.systemProperties, p) }
        }
    }

    /// One `stat` per container image; no CLI call.
    nonisolated static func readContainerDisks(ids: [String], dataRoot: String, hostAvailable: Int64) -> [String: ContainerDiskSnapshot] {
        var result: [String: ContainerDiskSnapshot] = [:]
        // IDs come from CLI output and become part of a file path: only plain names, no "../".
        for id in ids where ValidationUtils.isValidContainerName(id) {
            let path = ContainerDiskSnapshot.rootfsPath(dataRoot: dataRoot, containerID: id)
            if let disk = ContainerDiskSnapshot.read(rootfsPath: path, hostAvailableBytes: hostAvailable) {
                result[id] = disk
            }
        }
        return result
    }

    public func sampleContainerTelemetry(for containerID: String) async {
        guard systemStatus.state == .running else { return }
        if let stats = try? await runtimeService.getContainerStats(ids: [containerID]), !stats.isEmpty {
            ingestStatsSnapshot(stats, onlyUpdateIDs: Set([containerID]))
        }
        await probeAllPublishedPorts()
    }

    public func sampleAllRunningContainersTelemetry() async {
        guard systemStatus.state == .running else { return }
        let hasRunning = containers.contains { $0.state == .running }
        guard hasRunning else { return }
        // Single batched CLI call (`container stats --format json --no-stream`) for all running containers
        if let stats = try? await runtimeService.getContainerStats(ids: []), !stats.isEmpty {
            ingestStatsSnapshot(stats)
        }
        await probeAllPublishedPorts()
    }

    private func ingestStatsSnapshot(_ statsList: [ContainerStatsModel], onlyUpdateIDs: Set<String>? = nil) {
        let now = Date()
        var updatedStatsMap = onlyUpdateIDs == nil ? [String: ContainerStatsModel]() : self.containerStats
        // Mutated locally and published once, not once per container.
        var historyMap = self.containerTelemetryHistory

        for s in statsList {
            let prevStat = self.containerStats[s.id]
            let prevTime = self.previousStatsTimestamp[s.id]
            updatedStatsMap[s.id] = s
            self.previousStatsTimestamp[s.id] = now

            // `container stats` reports cumulative counters, so a rate needs two samples. The first
            // snapshot (or one after a counter reset, e.g. a restart) is only stored as a baseline;
            // nothing is estimated or back-filled, so charts show measured values only.
            guard let prev = prevStat, let prevTime,
                  s.cpuUsageUsec >= prev.cpuUsageUsec,
                  s.networkRxBytes >= prev.networkRxBytes, s.networkTxBytes >= prev.networkTxBytes,
                  s.blockReadBytes >= prev.blockReadBytes, s.blockWriteBytes >= prev.blockWriteBytes,
                  let containerCPUs = Self.allocatedCPUs(forStatsID: s.id, containers: containers, machines: machines)
            else { continue }

            let dt = now.timeIntervalSince(prevTime)
            guard dt > 0 else { continue }
            let rates = Self.telemetryRates(current: s, previous: prev, interval: dt, cpus: containerCPUs)

            let sample = ContainerPerformanceSample(
                timestamp: now,
                cpuPercent: rates.cpuPercent,
                memoryUsageBytes: s.memoryUsageBytes,
                memoryLimitBytes: s.memoryLimitBytes,
                memoryPercent: s.memoryPercentage,
                networkRxRateBps: rates.rxBps,
                networkTxRateBps: rates.txBps,
                totalNetworkRxBytes: s.networkRxBytes,
                totalNetworkTxBytes: s.networkTxBytes,
                diskReadRateBps: rates.readBps,
                diskWriteRateBps: rates.writeBps,
                totalDiskReadBytes: s.blockReadBytes,
                totalDiskWriteBytes: s.blockWriteBytes,
                numProcesses: s.numProcesses,
                cpuCoresUsed: rates.cpuCoresUsed,
                allocatedCPUs: containerCPUs
            )

            var history = historyMap[s.id] ?? []
            history.append(sample)
            if history.count > Self.telemetryHistoryLength {
                history.removeFirst(history.count - Self.telemetryHistoryLength)
            }
            historyMap[s.id] = history
        }

        assignIfChanged(\.containerTelemetryHistory, historyMap)
        assignIfChanged(\.containerStats, updatedStatsMap)
        // A single-container refresh (inspector) must not produce a system point mixing one fresh
        // value with stale ones.
        if onlyUpdateIDs == nil {
            recordAggregateSystemTelemetrySample(at: now)
        }
    }

    /// Drops stats and chart history of containers that no longer exist (machines report stats under
    /// their container ID, so those stay), so a new container with an old name starts a fresh chart.
    private func pruneTelemetry() {
        let live = Set(containers.map(\.id)).union(machines.compactMap(\.containerID))
        let isGone: (String) -> Bool = { !live.contains($0) }
        if containerTelemetryHistory.keys.contains(where: isGone) {
            containerTelemetryHistory = containerTelemetryHistory.filter { live.contains($0.key) }
        }
        if containerStats.keys.contains(where: isGone) {
            containerStats = containerStats.filter { live.contains($0.key) }
        }
        previousStatsTimestamp = previousStatsTimestamp.filter { live.contains($0.key) }
    }

    /// vCPUs behind a `container stats` row: a container's, or a machine's (machines report stats
    /// under their underlying container ID).
    nonisolated static func allocatedCPUs(forStatsID id: String, containers: [ContainerModel], machines: [MachineModel]) -> Int? {
        if let c = containers.first(where: { $0.id == id }) { return c.configuration.cpus }
        if let m = machines.first(where: { $0.containerID == id }), m.cpus > 0 { return m.cpus }
        return nil
    }

    /// Telemetry points kept per container and for the dashboard: 5 minutes at the 2 s sample rate.
    static let telemetryHistoryLength = 150

    struct TelemetryRates: Equatable {
        let cpuPercent: Double
        let cpuCoresUsed: Double
        let rxBps: Double
        let txBps: Double
        let readBps: Double
        let writeBps: Double
    }

    /// Rates between two cumulative `container stats` snapshots taken `interval` seconds apart.
    /// CPU is a share of the container's allotted vCPUs, clamped to 0–100 %.
    static func telemetryRates(current s: ContainerStatsModel, previous p: ContainerStatsModel, interval: TimeInterval, cpus: Int) -> TelemetryRates {
        let allotted = Double(max(1, cpus))
        let usedUsec = Double(s.cpuUsageUsec) - Double(p.cpuUsageUsec)
        // A runtime that reports its own CPU use (1.7.1+) is believed over our usec arithmetic.
        // Its `cpuUtilization` is cores used, not a percentage: "a fraction of one core. `1.0` is
        // one fully utilized core, `2.5` is two and a half" (apple/container docs/resource-usage.md,
        // added by https://github.com/apple/container/pull/2146), so it is shared over the
        // container's allotted CPUs here.
        let coresUsed = s.cpuUtilization ?? (usedUsec / (interval * 1_000_000))
        let cpuPercent = min(100, max(0, coresUsed / allotted * 100))
        return TelemetryRates(
            cpuPercent: cpuPercent,
            cpuCoresUsed: max(0, coresUsed),
            rxBps: Double(s.networkRxBytes - p.networkRxBytes) / interval,
            txBps: Double(s.networkTxBytes - p.networkTxBytes) / interval,
            readBps: Double(s.blockReadBytes - p.blockReadBytes) / interval,
            writeBps: Double(s.blockWriteBytes - p.blockWriteBytes) / interval
        )
    }

    private func recordAggregateSystemTelemetrySample(at now: Date) {
        let runningIDs = containers.filter { $0.state == .running }.map(\.id)
        // Only containers measured in this round, so every point covers the same interval.
        let activeSamples: [ContainerPerformanceSample] = runningIDs.compactMap { id in
            containerTelemetryHistory[id]?.last.flatMap { $0.timestamp == now ? $0 : nil }
        }
        let aggregate = Self.aggregateSample(activeSamples, at: now)
        guard !activeSamples.isEmpty else { return }
        var sysHistory = self.systemTelemetryHistory
        sysHistory.append(aggregate)
        if sysHistory.count > Self.telemetryHistoryLength {
            sysHistory.removeFirst(sysHistory.count - Self.telemetryHistoryLength)
        }
        self.systemTelemetryHistory = sysHistory
    }

    /// Combines per-container samples. CPU is weighted by allotted vCPUs (total cores used ÷ total
    /// vCPUs), so a busy 4-vCPU container and an idle 1-vCPU one read 80 %, not the 50 % a plain
    /// average of percentages would give.
    static func aggregateSample(_ activeSamples: [ContainerPerformanceSample], at now: Date) -> ContainerPerformanceSample {
        let totalCores = activeSamples.reduce(0.0) { $0 + $1.cpuCoresUsed }
        let totalAllocated = activeSamples.reduce(0) { $0 + $1.allocatedCPUs }
        let avgCPU = totalAllocated > 0 ? min(100.0, totalCores / Double(totalAllocated) * 100) : 0
        let totalMemUsed = activeSamples.reduce(UInt64(0)) { $0 + $1.memoryUsageBytes }
        let totalMemLimit = max(1, activeSamples.reduce(UInt64(0)) { $0 + $1.memoryLimitBytes })
        let memPct = min(100.0, (Double(totalMemUsed) / Double(totalMemLimit)) * 100.0)
        let totalRxRate = activeSamples.reduce(0.0) { $0 + $1.networkRxRateBps }
        let totalTxRate = activeSamples.reduce(0.0) { $0 + $1.networkTxRateBps }
        let totalRxBytes = activeSamples.reduce(UInt64(0)) { $0 + $1.totalNetworkRxBytes }
        let totalTxBytes = activeSamples.reduce(UInt64(0)) { $0 + $1.totalNetworkTxBytes }
        let totalDiskRRate = activeSamples.reduce(0.0) { $0 + $1.diskReadRateBps }
        let totalDiskWRate = activeSamples.reduce(0.0) { $0 + $1.diskWriteRateBps }
        let totalDiskRBytes = activeSamples.reduce(UInt64(0)) { $0 + $1.totalDiskReadBytes }
        let totalDiskWBytes = activeSamples.reduce(UInt64(0)) { $0 + $1.totalDiskWriteBytes }
        let totalProcs = activeSamples.reduce(0) { $0 + $1.numProcesses }

        return ContainerPerformanceSample(
            timestamp: now,
            cpuPercent: avgCPU,
            memoryUsageBytes: totalMemUsed,
            memoryLimitBytes: totalMemLimit,
            memoryPercent: memPct,
            networkRxRateBps: totalRxRate,
            networkTxRateBps: totalTxRate,
            totalNetworkRxBytes: totalRxBytes,
            totalNetworkTxBytes: totalTxBytes,
            diskReadRateBps: totalDiskRRate,
            diskWriteRateBps: totalDiskWRate,
            totalDiskReadBytes: totalDiskRBytes,
            totalDiskWriteBytes: totalDiskWBytes,
            numProcesses: totalProcs,
            cpuCoresUsed: totalCores,
            allocatedCPUs: totalAllocated
        )
    }

    // MARK: - Activity & Notifications

    public func recordActivity(
        category: String,
        title: String,
        detail: String,
        redactedCommand: String? = nil,
        outcome: ActivityOutcome = .success,
        durationMs: Int? = nil,
        startedAt: Date? = nil
    ) {
        let event = ActivityEvent(
            category: category,
            title: title,
            detail: SecretRedactor.redact(detail),
            redactedCommand: redactedCommand.map { SecretRedactor.redact($0) },
            outcome: outcome,
            durationMs: durationMs,
            startedAt: startedAt
        )
        // A "running" note is only the live tail; the finished operation is its own entry.
        if outcome != .running { activityLog.append(event) }
        activityEvents.insert(event, at: 0)
        if activityEvents.count > 250 {
            activityEvents.removeLast(activityEvents.count - 250)
        }
        StructuredLogger.shared.log(
            outcome == .failure ? .error : (outcome == .warning ? .warning : .info),
            subsystem: category,
            correlationID: event.correlationID,
            "\(title): \(detail)"
        )
    }

    /// Restarts the container services so the API server runs the installed CLI's release
    /// (`container system stop`, then `container system start`).
    public func restartContainerServices() async {
        await performOperation(
            category: "Runtime",
            title: "Restart Container Services",
            redactedCommand: "container system stop && container system start",
            changesRuntime: true
        ) {
            supervisionSuspended = true
            defer { supervisionSuspended = false }
            try await runtimeService.stopSystemService()
            try await runtimeService.startSystemService(enableKernelInstall: false)
            if let fresh = try? await runtimeService.listContainers(includeStopped: true) {
                assignWithoutSupervision(fresh)
            }
            return "Container services restarted."
        }
    }

    /// `container system start` (Dashboard, Settings, Setup, error fixes).
    public func startContainerSystem(enableKernelInstall: Bool = true) async {
        await performOperation(category: "Runtime", title: "Start Container System",
                               redactedCommand: "container system start\(enableKernelInstall ? " --enable-kernel-install" : "")",
                               changesRuntime: true) {
            try await self.runtimeService.startSystemService(enableKernelInstall: enableKernelInstall)
            return "Started Apple container API server."
        }
    }

    /// `container system stop` from Settings. Containers stop with the system; that is not a
    /// crash, and they are not restarted when the system comes back.
    public func stopContainerSystem() async {
        supervisionSuspended = true
        await performOperation(category: "Runtime", title: "Stop Container System", redactedCommand: "container system stop",
                               changesRuntime: true) {
            try await self.runtimeService.stopSystemService()
            return "Stopped Apple container API server."
        }
        // Stays suspended until the system is seen running again (see `refreshAll`), unless the
        // stop failed and it never went down.
        if systemStatus.state == .running && activeError != nil { supervisionSuspended = false }
    }

    public func performOperation(
        category: String,
        title: String,
        redactedCommand: String? = nil,
        refreshAfter: Bool = true,
        changesRuntime: Bool = false,
        operation: () async throws -> String
    ) async {
        let start = Date()
        do {
            let detail = try await operation()
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            recordActivity(
                category: category,
                title: title,
                detail: detail,
                redactedCommand: redactedCommand,
                outcome: .success,
                durationMs: elapsed,
                startedAt: start
            )
        } catch let warning as ActivityWarning {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            activeError = LadaError(category: .unsupportedOperation, explanation: warning.warningMessage,
                                    suggestedRemediation: warning.warningRemedy, isRetryable: false, documentationURL: nil)
            recordActivity(
                category: category,
                title: title,
                detail: warning.warningMessage,
                redactedCommand: redactedCommand,
                outcome: .warning,
                durationMs: elapsed,
                startedAt: start
            )
        } catch let ladaErr as LadaError {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            activeError = ladaErr
            recordActivity(
                category: category,
                title: title,
                detail: ladaErr.explanation,
                redactedCommand: redactedCommand,
                outcome: .failure,
                durationMs: elapsed,
                startedAt: start
            )
            if preferences.notifyContainerFailures {
                sendUserNotification(title: "\(title) Failed", body: ladaErr.explanation)
            }
        } catch {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let wrapped = LadaError(
                category: .internalError,
                explanation: error.localizedDescription,
                suggestedRemediation: "Inspect the Diagnostics log for details.",
                isRetryable: true
            )
            activeError = wrapped
            recordActivity(
                category: category,
                title: title,
                detail: wrapped.explanation,
                redactedCommand: redactedCommand,
                outcome: .failure,
                durationMs: elapsed,
                startedAt: start
            )
        }
        // After a failure too: a batch that failed part-way, or a command that failed after it
        // changed something, has still changed what the lists should show.
        if changesRuntime {
            await refreshAfterRuntimeChange()
        } else if refreshAfter {
            await refreshAfterChange()
        }
    }

    public func sendUserNotification(title: String, body: String) {
        // UNUserNotificationCenter needs a real app bundle; it raises an exception in a bare
        // executable (`swift run`) or a test process.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { @Sendable granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = SecretRedactor.redact(body)
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(req)
        }
    }

    // MARK: - Build History Persistence

    public func appendBuildRecord(_ record: BuildRecord) {
        if let idx = buildHistory.firstIndex(where: { $0.id == record.id }) {
            buildHistory[idx] = record
        } else {
            buildHistory.insert(record, at: 0)
        }
        if buildHistory.count > 50 {
            buildHistory.removeLast(buildHistory.count - 50)
        }
        savePersistedBuildHistory()
    }

    private var buildHistoryFileURL: URL {
        preferences.ladaDataDirectoryURL.appendingPathComponent("build-history.json")
    }

    private func loadPersistedBuildHistory() {
        let url = buildHistoryFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([BuildRecord].self, from: data) else {
            return
        }
        self.buildHistory = decoded
    }

    private func savePersistedBuildHistory() {
        let dir = preferences.ladaDataDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(buildHistory) {
            try? data.write(to: buildHistoryFileURL, options: .atomic)
        }
    }

    // MARK: - Diagnostics Export

    public func generateRedactedDiagnosticReport() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var lines: [String] = []
        lines.append("=== LADA DIAGNOSTIC REPORT ===")
        lines.append("Generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("Host Architecture: \(hostEnvironment.cpuArchitecture) (\(hostEnvironment.cpuBrandString))")
        lines.append("macOS Version: \(hostEnvironment.macOSVersionString) [Build \(hostEnvironment.macOSBuildString)]")
        lines.append("Physical Memory: \(NordicFormat.bytes(fromByteCount: Int64(hostEnvironment.physicalMemoryBytes), countStyle: .memory))")
        lines.append("Hypervisor Available: \(hostEnvironment.hypervisorFrameworkAvailable)")
        lines.append("")
        lines.append("=== RUNTIME INSTALLATION ===")
        lines.append("CLI Installed: \(installation.isInstalled)")
        lines.append("Executable Path: \((installation.executablePath ?? "none").replacingOccurrences(of: home, with: "~"))")
        lines.append("CLI Version: \(installation.cliVersion?.description ?? "none")")
        lines.append("API Server State: \(systemStatus.state.rawValue)")
        lines.append("Server Version: \(systemStatus.serverVersion?.version ?? "none")")
        lines.append("")
        lines.append("=== PREREQUISITES ===")
        for item in prerequisites {
            lines.append("- [\(item.status.rawValue)] \(item.name): \(item.detectedStatusText)")
        }
        lines.append("")
        lines.append("=== RECENT STRUCTURED LOGS ===")
        lines.append(StructuredLogger.shared.exportRedactedLogText())
        return SecretRedactor.redact(lines.joined(separator: "\n"))
    }

    // MARK: - Conflict Resolution & External Terminal

    public func hasContainerNameConflict(_ candidateName: String) -> Bool {
        let trimmed = candidateName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return containers.contains { $0.id.lowercased() == trimmed }
    }

    public func nextAvailableContainerName(basedOn baseName: String) -> String {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "container-app" : trimmed
        if !hasContainerNameConflict(base) {
            return base
        }
        var suffix = 2
        while hasContainerNameConflict("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    public var allocatedHostPortsInUse: Set<UInt16> {
        var used = Set<UInt16>()
        for c in containers {
            for p in c.configuration.publishedPorts {
                used.insert(p.hostPort)
            }
        }
        return used
    }

    public func conflictingHostPorts(for ports: [PortMapping]) -> Set<UInt16> {
        let inUse = allocatedHostPortsInUse
        var conflicts = Set<UInt16>()
        for p in ports where inUse.contains(p.hostPort) {
            conflicts.insert(p.hostPort)
        }
        return conflicts
    }

    public func nextAvailableHostPort(startingAt preferredPort: UInt16, additionallyReserved: Set<UInt16> = []) -> UInt16 {
        let inUse = allocatedHostPortsInUse.union(additionallyReserved)
        var candidate = max(1, preferredPort)
        while inUse.contains(candidate) && candidate < 65535 {
            candidate += 1
        }
        return candidate
    }

    public func resolveCreateRequestConflicts(_ request: ContainerCreateRequest) -> ContainerCreateRequest {
        var resolved = request
        if !resolved.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolved.name = nextAvailableContainerName(basedOn: resolved.name)
        }
        var reservedPorts = Set<UInt16>()
        resolved.publishedPorts = resolved.publishedPorts.map { mapping in
            let freeHostPort = nextAvailableHostPort(startingAt: mapping.hostPort, additionallyReserved: reservedPorts)
            reservedPorts.insert(freeHostPort)
            return PortMapping(
                id: mapping.id,
                hostAddress: mapping.hostAddress,
                hostPort: freeHostPort,
                containerPort: mapping.containerPort,
                proto: mapping.proto,
                count: mapping.count
            )
        }
        return resolved
    }

    /// Launches a real native macOS `Terminal.app` window connected to `container exec -it <id>` via an interactive shell script.
    public func openExternalTerminalForContainer(id: String, preferredShell: String? = nil) {
        guard ValidationUtils.isValidContainerName(id) else { return }
        let execPath = installation.executablePath ?? "/usr/local/bin/container"
        let shellArgs: [String]
        if let preferredShell, !preferredShell.isEmpty {
            shellArgs = [preferredShell]
        } else {
            shellArgs = ["/bin/sh", "-c", "if [ -x /bin/bash ]; then exec /bin/bash; elif [ -x /bin/ash ]; then exec /bin/ash; else exec /bin/sh; fi"]
        }
        launchExternalTerminal(
            name: "shell-\(id)",
            heading: "Connected to Apple Container '\(id)'",
            command: [execPath, "exec", "-it", id] + shellArgs,
            activityDetail: "Launched macOS Terminal session connected to container '\(id)'."
        )
    }

    /// Opens the machine's login shell (`container machine run -i -t -n <id>`) in Terminal.app.
    public func openExternalTerminalForMachine(id: String) {
        guard ValidationUtils.isValidMachineName(id) else { return }
        let execPath = installation.executablePath ?? "/usr/local/bin/container"
        launchExternalTerminal(
            name: "machine-\(id)",
            heading: "Connected to container machine '\(id)'",
            command: [execPath, "machine", "run", "-i", "-t", "-n", id],
            activityDetail: "Launched macOS Terminal session in machine '\(id)'."
        )
    }

    private func launchExternalTerminal(name: String, heading: String, command: [String], activityDetail: String) {
        let sanitized = name.replacingOccurrences(of: "[^a-zA-Z0-9_.-]", with: "-", options: .regularExpression)
        let scriptURL = FileManager.default.temporaryDirectory.appendingPathComponent("lada-\(sanitized).command")
        do {
            try ExternalTerminalScript.make(heading: heading, command: command).write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            NSWorkspace.shared.open(scriptURL)
            recordActivity(category: "Terminal", title: "Opened Terminal (\(name))", detail: activityDetail)
        } catch {
            activeError = LadaError(
                category: .internalError,
                explanation: "Failed to open Terminal.app: \(error.localizedDescription)",
                suggestedRemediation: "Ensure Terminal.app is available or use the built-in Terminal tab.",
                isRetryable: true
            )
        }
    }

    // MARK: - Dockerfile Drag-and-Drop & One-Click Build + Deploy

    /// Opens the New VM wizard on Virtual Machines with an image from the VM Library chosen.
    func presentNewVM(kind: VMKind, image: VMImageChoice) {
        pendingNewVM = PendingNewVM(kind: kind, image: image)
        selectedSection = .virtualMachines
    }

    /// Opens the New VM wizard on Virtual Machines with nothing chosen yet (VM Overview).
    func presentNewVMWizard() {
        pendingNewVM = PendingNewVM(kind: .linux, image: nil)
        selectedSection = .virtualMachines
    }

    /// The internal network a vulnerable lab joins (`lada-lab`, created when missing), checked
    /// against the runtime's current list. `problem` is set when it can't be ensured: the lab must
    /// not start then (the Create sheet shows it and refuses).
    func prepareVulnerableLabNetwork() async -> (name: String, problem: String?) {
        // Two Deploys at once share one check, so the network is created once.
        if let labNetworkTask { return await labNetworkTask.value }
        let task = Task { await self.prepareVulnerableLabNetworkNow() }
        labNetworkTask = task
        let result = await task.value
        labNetworkTask = nil
        return result
    }

    private var labNetworkTask: Task<(name: String, problem: String?), Never>?

    private func prepareVulnerableLabNetworkNow() async -> (name: String, problem: String?) {
        let current = try? await runtimeService.listNetworks()
        if let current { networks = current }
        switch VulnerableLab.networkPlan(existing: current, networksSupported: capabilities.networkManagement.isEnabledByDefault) {
        case .use(let name):
            return (name, nil)
        case .refuse(let reason):
            recordActivity(category: "Networks", title: "Vulnerable lab not started", detail: reason)
            return (VulnerableLab.networkName, reason)
        case .create(let request):
            do {
                try await runtimeService.createNetwork(request: request)
                recordActivity(category: "Networks", title: "Created internal lab network",
                               detail: "Created the internal network '\(request.name)' for intentionally vulnerable images.")
                if let updated = try? await runtimeService.listNetworks() { networks = updated }
                return (request.name, nil)
            } catch {
                // Created meanwhile (another Deploy, another Låda): fine when it is internal.
                if let updated = try? await runtimeService.listNetworks() {
                    networks = updated
                    if case .use(let name) = VulnerableLab.networkPlan(existing: updated, networksSupported: true) {
                        return (name, nil)
                    }
                }
                let reason = "Låda couldn't create the internal network '\(request.name)': "
                    + SecretRedactor.redact(error.localizedDescription)
                recordActivity(category: "Networks", title: "Vulnerable lab not started", detail: reason)
                return (request.name, reason)
            }
        }
    }

    /// Every way into the Create sheet comes here. An intentionally vulnerable image (known from
    /// its reference) is put on the internal lab network first, and the sheet then refuses any
    /// other network; everything else opens with no such rule (nothing left over from a lab).
    @discardableResult
    public func presentCreateContainer(with request: ContainerCreateRequest? = nil) -> Task<Void, Never>? {
        guard let request, VulnerableLab.isVulnerable(imageReference: request.imageReference) else {
            showCreateContainer(request, requiresInternalNetwork: false, problem: nil)
            return nil
        }
        return Task {
            let lab = await prepareVulnerableLabNetwork()
            var labRequest = request
            labRequest.networkName = lab.name
            showCreateContainer(labRequest, requiresInternalNetwork: true, problem: lab.problem)
        }
    }

    private func showCreateContainer(_ request: ContainerCreateRequest?, requiresInternalNetwork: Bool, problem: String?) {
        createContainerRequiresInternalNetwork = requiresInternalNetwork
        createContainerProblem = problem
        createContainerInitialRequest = request
        showCreateContainerSheet = true
    }

    /// The Create sheet closed: its lab rule and problem don't carry over.
    func createContainerSheetDismissed() {
        createContainerRequiresInternalNetwork = false
        createContainerProblem = nil
    }

    @discardableResult
    public func handleDroppedDockerfile(url: URL) -> Bool {
        var resolvedFileURL = url
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let composeCandidates = ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"]
            if let foundCompose = composeCandidates
                .map({ url.appendingPathComponent($0) })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                resolvedFileURL = foundCompose
            } else {
                let candidates = ["Dockerfile", "Containerfile", "dockerfile", "containerfile"]
                if let found = candidates
                    .map({ url.appendingPathComponent($0) })
                    .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    resolvedFileURL = found
                } else {
                    return false
                }
            }
        }

        guard let content = try? String(contentsOf: resolvedFileURL, encoding: .utf8),
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        if ComposeParser.isComposeFile(url: resolvedFileURL) || ComposeParser.isComposeContent(content) {
            editorDraftComposeYAML = content
            editorDraftComposeURL = resolvedFileURL
            selectedSection = .stacks
            recordActivity(
                category: "Stacks",
                title: "Compose Stack Loaded",
                detail: "Loaded multi-container stack from \(resolvedFileURL.lastPathComponent)."
            )
            return true
        }

        editorDraftDockerfileText = content
        editorDraftSourceURL = resolvedFileURL

        let req = DockerfileParser.buildContainerCreateRequest(
            content: content,
            sourceFileURL: resolvedFileURL,
            defaultCPUs: preferences.defaultContainerCPUs,
            defaultMemoryMB: preferences.defaultContainerMemoryMB
        )
        recordActivity(
            category: "Containers",
            title: "Dockerfile Loaded",
            detail: "Pre-populated container configuration from \(resolvedFileURL.lastPathComponent)."
        )
        presentCreateContainer(with: req)
        return true
    }

    public func handleDroppedDockerfileText(_ text: String, sourceURL: URL? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if ComposeParser.isComposeContent(trimmed) {
            editorDraftComposeYAML = trimmed
            editorDraftComposeURL = sourceURL
            selectedSection = .stacks
            return
        }

        editorDraftDockerfileText = trimmed
        editorDraftSourceURL = sourceURL

        let req = DockerfileParser.buildContainerCreateRequest(
            content: trimmed,
            sourceFileURL: sourceURL,
            defaultCPUs: preferences.defaultContainerCPUs,
            defaultMemoryMB: preferences.defaultContainerMemoryMB
        )
        presentCreateContainer(with: req)
    }

    public func buildAndDeployContainer(
        request: ContainerCreateRequest,
        buildOptions: BuildAdvancedOptions = BuildAdvancedOptions(),
        onProgressLine: @escaping @Sendable (String) -> Void,
        onComplete: (@Sendable () -> Void)? = nil
    ) async {
        var effectiveRequest = request

        // Step 1: If a Dockerfile is attached and buildFromDockerfileBeforeRun is enabled, build the image first
        if request.hasAttachedDockerfile && request.buildFromDockerfileBeforeRun {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("com.lada.dockerfile-build-\(UUID().uuidString.prefix(8))", isDirectory: true)

            let contextDir: String
            let containerfilePath: String

            if let existingPath = request.dockerfileSourcePath,
               FileManager.default.fileExists(atPath: existingPath) {
                let parentDir = URL(fileURLWithPath: existingPath).deletingLastPathComponent().path
                let desktopPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").path
                let rawText = (request.dockerfileContent ?? (try? String(contentsOfFile: existingPath, encoding: .utf8)) ?? "")
                let needsBuildContextFiles = rawText.uppercased().contains("\nCOPY ") || rawText.uppercased().contains("\nADD ")

                let resolvedContextDir: String
                if let explicitContext = request.dockerfileContextDirectory, explicitContext != desktopPath {
                    resolvedContextDir = explicitContext
                } else if parentDir == desktopPath && !needsBuildContextFiles {
                    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    resolvedContextDir = tempDir.path
                } else {
                    resolvedContextDir = request.dockerfileContextDirectory ?? parentDir
                }

                if let editedContent = request.dockerfileContent,
                   let diskContent = try? String(contentsOfFile: existingPath, encoding: .utf8),
                   editedContent != diskContent {
                    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    let tempFile = tempDir.appendingPathComponent("Containerfile")
                    try? editedContent.write(to: tempFile, atomically: true, encoding: .utf8)
                    containerfilePath = tempFile.path
                    contextDir = resolvedContextDir
                } else {
                    containerfilePath = existingPath
                    contextDir = resolvedContextDir
                }
            } else {
                try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                let tempFile = tempDir.appendingPathComponent("Containerfile")
                try? (request.dockerfileContent ?? "FROM alpine:latest\n").write(to: tempFile, atomically: true, encoding: .utf8)
                containerfilePath = tempFile.path
                contextDir = request.dockerfileContextDirectory ?? tempDir.path
            }

            let targetTag: String = {
                let trimmedRef = request.imageReference.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedRef.isEmpty {
                    return trimmedRef
                }
                let baseName = request.name.isEmpty ? "dockerfile-app" : request.name
                return "local/\(baseName):latest"
            }()
            effectiveRequest.imageReference = targetTag

            var buildReq = ImageBuildRequest(
                contextDirectory: contextDir,
                containerfilePath: containerfilePath,
                tags: [targetTag],
                platform: request.platform,
                cpus: max(1, request.cpus),
                memoryMB: max(512, request.memoryMB)
            )
            buildOptions.apply(to: &buildReq)

            onProgressLine("==> Building OCI image '\(targetTag)' from \(URL(fileURLWithPath: containerfilePath).lastPathComponent)…")

            var buildSucceeded = false
            let buildStart = Date()
            var collectedLog = ""

            await performOperation(
                category: "Builds",
                title: "Build Dockerfile Image (\(targetTag))",
                redactedCommand: SecretRedactor.formatCommandPreview(
                    executable: installation.executablePath ?? "container",
                    arguments: buildReq.buildCLIArguments()
                ),
                refreshAfter: false
            ) {
                let res = try await runtimeService.buildImage(request: buildReq) { line in
                    onProgressLine(line)
                }
                collectedLog = res.combinedOutput
                buildSucceeded = true
                return "Built image \(targetTag) for container deployment."
            }

            appendBuildRecord(
                BuildRecord(
                    tags: [targetTag],
                    contextDirectory: contextDir,
                    containerfilePath: containerfilePath,
                    startedAt: buildStart,
                    finishedAt: Date(),
                    status: buildSucceeded ? .succeeded : .failed,
                    exitCode: buildSucceeded ? 0 : 1,
                    logOutput: collectedLog
                )
            )

            try? FileManager.default.removeItem(at: tempDir)

            guard buildSucceeded else {
                onProgressLine("==> Image build failed. Aborting container launch.")
                onComplete?()
                return
            }
        } else if request.hasAttachedDockerfile && !request.buildFromDockerfileBeforeRun {
            // Use the base image directly if user unchecked "Build Dockerfile Before Deploying"
            if let base = request.dockerfileBaseImage, !base.isEmpty,
               effectiveRequest.imageReference.hasPrefix("local/") {
                effectiveRequest.imageReference = base
            }
        }

        // Step 2: Create or Run the Container. An intentionally vulnerable image never starts on a
        // network that isn't internal (checked against the runtime's list). Only images Låda knows by
        // their reference: a retag, a local build or a mirror of one isn't recognised.
        if VulnerableLab.isVulnerable(imageReference: effectiveRequest.imageReference) {
            let current = (try? await runtimeService.listNetworks()) ?? networks
            if let problem = VulnerableLab.createProblem(request: effectiveRequest, networks: current) {
                onProgressLine("==> Not started: \(problem)")
                recordActivity(category: "Containers", title: "Vulnerable image not started", detail: problem, outcome: .failure)
                activeError = LadaError(category: .invalidConfiguration, explanation: problem,
                                        suggestedRemediation: "Choose the internal network '\(VulnerableLab.networkName)'.",
                                        isRetryable: false)
                onComplete?()
                return
            }
        }
        onProgressLine("==> Launching container from '\(effectiveRequest.imageReference)'…")
        let preview = SecretRedactor.formatCommandPreview(
            executable: installation.executablePath ?? "container",
            arguments: effectiveRequest.buildCLIArguments()
        )

        let reqToRun = effectiveRequest
        var createdContainerID: String?
        await performOperation(
            category: "Containers",
            title: reqToRun.startImmediately ? "Run Container" : "Create Container",
            redactedCommand: preview
        ) {
            let id = try await self.runtimeService.createOrRunContainer(request: reqToRun)
            createdContainerID = id
            onProgressLine("==> Container '\(id)' deployed (\(reqToRun.startImmediately ? "running" : "created")).")
            await MainActor.run {
                self.selectedContainerID = id
                self.selectedSection = .containers
            }
            return "Container '\(id)' \(reqToRun.startImmediately ? "started" : "created") from \(reqToRun.imageReference)."
        }

        if let cid = createdContainerID {
            restartPolicyStore.setPolicy(reqToRun.restartPolicy, for: cid,
                                         handledByRuntime: reqToRun.passRestartFlag)
        }

        if reqToRun.startImmediately, let cid = createdContainerID, activeError == nil {
            await verifyContainerRunningOrDiagnoseExit(id: cid)
        }

        onComplete?()
    }

    public func startContainerWithVerification(id: String) async {
        noteStartRequested(id: id)
        activeError = nil
        startingContainerIDs.insert(id)
        statusFeedbackMessage = "Starting container '\(id)'…"
        defer {
            startingContainerIDs.remove(id)
        }

        await performOperation(
            category: "Containers",
            title: "Start Container \(id)",
            redactedCommand: "container start \(id)"
        ) {
            try await self.runtimeService.startContainer(id: id)
            return "Started '\(id)'."
        }

        guard activeError == nil else {
            statusFeedbackMessage = nil
            return
        }

        await verifyContainerRunningOrDiagnoseExit(id: id)
    }

    // MARK: - Bulk actions (multi-selection in Containers and Images)

    /// Starts each container in turn, dependencies first (`StackStartOrder`), with the same exit
    /// diagnosis as a single start. Each start clears the error banner, so failures are collected and
    /// shown together at the end instead of the next start hiding them.
    public func startContainers(ids: [String]) async {
        let wanted = Set(ids)
        let ordered = StackStartOrder.order(containers.filter { wanted.contains($0.id) }).map(\.id)
            + ids.filter { id in !containers.contains { $0.id == id } }
        var failures: [BulkSelection.Failure] = []
        for id in ordered {
            await startContainerWithVerification(id: id)
            if let error = activeError { failures.append(BulkSelection.Failure(item: id, reason: error.explanation)) }
        }
        guard !failures.isEmpty else { return }
        if ordered.count == 1 { return }   // a single start already shows its own detailed error
        let failedIDs = Set(failures.map(\.item))
        let outcome = BulkSelection.Outcome(succeeded: ordered.filter { !failedIDs.contains($0) }, failed: failures)
        activeError = LadaError(
            category: .containerLifecycleFailure,
            explanation: outcome.summary(verb: "Started", noun: "container"),
            suggestedRemediation: "Open a failed container's Logs tab, or Activity, for its output."
        )
    }

    public func stopContainers(ids: [String]) async {
        await bulkOperation(category: "Containers", verb: "Stopped", title: "Stop", noun: "container", items: ids,
                            command: { "container stop \($0)" }) { id in
            try await self.stopContainer(id: id)
        }
    }

    /// Sends a signal to each container (`container kill --signal`), one Activity entry for the batch.
    public func killContainers(ids: [String], signal: String) async {
        await bulkOperation(category: "Containers", verb: "Sent \(signal) to", title: "Send \(signal) to", noun: "container", items: ids,
                            command: { "container kill --signal \(signal) \($0)" }) { id in
            try await self.killContainer(id: id, signal: signal)
        }
    }

    /// Saves a container's filesystem as an image, then refreshes the image list.
    public func commitContainer(id: String, reference: String) async {
        let target = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        await performOperation(category: "Containers", title: "Save \(id) as Image \(target)",
                               redactedCommand: "container commit \(id) \(target)") {
            try await self.runtimeService.commitContainer(id: id, reference: target)
            return "Saved '\(id)' as image '\(target)'."
        }
    }

    // MARK: - BuildKit builder

    public func startBuilderFromCard() async {
        // Pass CPUs and memory only when the runtime reported them for an existing builder;
        // otherwise the runtime applies its own configuration (config.toml [build]).
        let reported = builderStatus.resourcesReported
        let cpus: Int? = reported ? builderStatus.cpus : nil
        let memoryMB: Int? = reported ? Int(builderStatus.memoryBytes / (1024 * 1024)) : nil
        await performOperation(category: "Builds", title: "Start Builder",
                               redactedCommand: (["container"] + BuilderStart.cliArguments(cpus: cpus, memoryMB: memoryMB)).joined(separator: " ")) {
            try await self.runtimeService.startBuilder(cpus: cpus, memoryMB: memoryMB)
            return "Builder started."
        }
    }

    public func stopBuilderFromCard() async {
        await performOperation(category: "Builds", title: "Stop Builder", redactedCommand: "container builder stop") {
            try await self.runtimeService.stopBuilder()
            return "Builder stopped."
        }
    }

    public func deleteBuilderFromCard() async {
        await performOperation(category: "Builds", title: "Delete Builder", redactedCommand: "container builder delete --force") {
            try await self.runtimeService.deleteBuilder(force: true)
            return "Builder deleted."
        }
    }

    // MARK: - Registries

    public enum LogInAgainResult: Equatable, Sendable { case loggedIn, needsPassword }

    /// Logs in again with the password saved in the Keychain at the last login. With none saved,
    /// returns `.needsPassword` so the caller can open the login sheet prefilled.
    public func logInAgain(to registry: RegistryModel) async -> LogInAgainResult {
        guard !registry.username.isEmpty,
              let saved = try? credentialStore.loadPassword(for: registry.hostname, account: registry.username),
              !saved.isEmpty else { return .needsPassword }
        let scheme = registry.scheme.isEmpty ? "https" : registry.scheme
        await performOperation(
            category: "Registries",
            title: "Login Registry \(registry.hostname)",
            redactedCommand: "container registry login --username \(registry.username) --password-stdin --scheme \(scheme) \(registry.hostname)"
        ) {
            let note = try await self.runtimeService.loginRegistry(server: registry.hostname, username: registry.username, password: saved, scheme: scheme)
            return "Authenticated with '\(registry.hostname)' as '\(registry.username)'." + (note.map { " \($0)" } ?? "")
        }
        return .loggedIn
    }

    /// Deletes containers; running ones are force-deleted (the confirmation says so).
    public func deleteContainers(ids: [String]) async {
        let running = Set(containers.filter { $0.state == .running }.map(\.id))
        let stackMembers = containers.filter { ids.contains($0.id) && $0.composeProject != nil }
        await bulkOperation(category: "Containers", verb: "Deleted", title: "Delete", noun: "container", items: ids,
                            command: { "container delete \(running.contains($0) ? "--force " : "")\($0)" }) { id in
            try await self.deleteContainer(id: id, force: running.contains(id), checkStack: false)
        }
        // One list for the whole batch: a stack whose containers are all gone leaves its folder.
        await forgetFolderItemsGone(stackMembers)
        if let selected = selectedContainerID, ids.contains(selected) { selectedContainerID = nil }
    }

    /// Deletes images by reference; `forced` are the ones containers still use.
    public func deleteImages(references: [String], forced: Set<String>) async {
        await bulkOperation(category: "Images", verb: "Deleted", title: "Delete", noun: "image", items: references,
                            command: { "container image delete \(forced.contains($0) ? "--force " : "")\($0)" }) { reference in
            try await self.runtimeService.deleteImage(reference: reference, force: forced.contains(reference))
        }
        if let selected = selectedImageID, !images.contains(where: { $0.id == selected }) { selectedImageID = nil }
    }

    /// One Activity entry for the whole batch. Every item is attempted; if some fail, the entry
    /// (and the error banner) lists which ones and why.
    private func bulkOperation(category: String, verb: String, title: String, noun: String, items: [String],
                               command: (String) -> String, perform: (String) async throws -> Void) async {
        guard !items.isEmpty else { return }
        await performOperation(
            category: category,
            title: "\(title) \(items.count) \(items.count == 1 ? noun : noun + "s")",
            redactedCommand: items.map(command).joined(separator: "\n")
        ) {
            let outcome = await BulkSelection.run(items, perform: perform)
            let summary = outcome.summary(verb: verb, noun: noun)
            guard outcome.failed.isEmpty else {
                throw LadaError(category: .containerLifecycleFailure, explanation: summary,
                                suggestedRemediation: "The other \(noun)s were done. Check the failed ones in Activity, then try again.")
            }
            return summary
        }
    }

    public func verifyContainerRunningOrDiagnoseExit(id: String) async {
        // Directly query container state when talking to the live CLI daemon, bypassing refreshAll's isRefreshing guard
        if currentInjectedService == nil {
            let pollDelaysMs = [450, 500, 600]
            for delayMs in pollDelaysMs {
                try? await Task.sleep(for: .milliseconds(delayMs))
                if let fresh = try? await runtimeService.listContainers(includeStopped: true) {
                    self.containers = fresh
                    if fresh.first(where: { $0.id == id })?.state == .running {
                        break
                    }
                }
            }
        }

        guard var container = containers.first(where: { $0.id == id }) else {
            statusFeedbackMessage = nil
            return
        }

        if container.state == .running {
            markContainerVerifiedRunning(id: id)
            return
        }

        // Fetch logs to inspect whether the process actually exited or is still booting
        let appLogs = (try? await runtimeService.fetchContainerLogs(id: id, bootLogs: false, tailLines: 40))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bootLogs = (try? await runtimeService.fetchContainerLogs(id: id, bootLogs: true, tailLines: 25))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Re-check live container list and boot log events to guard against background refresh races
        if currentInjectedService == nil {
            let lastStartRange = bootLogs.range(of: "started managed process", options: .backwards)
            let lastExitRange = bootLogs.range(of: "managed process exit", options: .backwards)
            let bootLogShowsProcessStillAlive: Bool = {
                guard let startPos = lastStartRange else { return false }
                if let exitPos = lastExitRange {
                    return startPos.lowerBound > exitPos.lowerBound
                }
                return true
            }()

            if bootLogShowsProcessStillAlive {
                try? await Task.sleep(for: .milliseconds(500))
            }
            if let fresh = try? await runtimeService.listContainers(includeStopped: true) {
                self.containers = fresh
                if let updated = fresh.first(where: { $0.id == id }) {
                    container = updated
                }
            }
            if container.state == .running || bootLogShowsProcessStillAlive {
                markContainerVerifiedRunning(id: id)
                return
            }
        }

        // The container started and immediately exited/stopped! Report accurate diagnostics.
        statusFeedbackMessage = nil
        var diagSections: [String] = []
        let cmdPreview = ([container.configuration.executable] + container.configuration.arguments).joined(separator: " ")
        diagSections.append("Configured Command: \(cmdPreview)")
        if !appLogs.isEmpty {
            diagSections.append("--- Container Stdout / Stderr (`container logs \(id)`) ---\n\(appLogs)")
        }
        if !bootLogs.isEmpty {
            diagSections.append("--- VM Init / Boot Log (`container logs --boot \(id)`) ---\n\(bootLogs)")
        }
        let combinedDiag = diagSections.joined(separator: "\n\n")

        let firstLogHint: String = {
            if let firstNonEmpty = appLogs.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                return " Process output: \"\(firstNonEmpty.prefix(120))\""
            }
            return ""
        }()

        let crashError = LadaError(
            category: .containerLifecycleFailure,
            explanation: "Container '\(id)' started, but its main process exited immediately (state: \(container.rawState)).\(firstLogHint)",
            diagnosticOutput: combinedDiag,
            suggestedRemediation: "Check the container's command/arguments, entrypoint, or port configuration. See Technical Details below for the container's error output.",
            isRetryable: false
        )
        self.activeError = crashError
        recordActivity(
            category: "Containers",
            title: "Container Exited on Start (\(id))",
            detail: crashError.explanation,
            outcome: .failure
        )
    }

    private func markContainerVerifiedRunning(id: String) {
        statusFeedbackMessage = "Container '\(id)' is running."
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if self.statusFeedbackMessage == "Container '\(id)' is running." {
                self.statusFeedbackMessage = nil
            }
        }
    }
}

/// A New VM wizard waiting to open with this kind and image (see `AppState.presentNewVM`).
struct PendingNewVM: Equatable {
    let kind: VMKind
    /// Nil opens the wizard with no image chosen.
    let image: VMImageChoice?
}
