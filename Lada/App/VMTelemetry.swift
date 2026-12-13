import Foundation

/// Why Låda can or can't reach a VM's guest over SSH, in plain words.
public enum VMGuestState: Equatable, Sendable {
    case notRunning
    case noNetwork
    case noUser
    case setupProblem(String)
    case waitingForAddress
    case keyProblem(String)
    case connecting
    case connected
    /// SSH works, but the guest has no Linux /proc (a macOS guest): no guest numbers.
    case noProcStats
    case failed(VMSSHFailure)

    /// What blocks SSH before any connection is tried, or nil when Låda can try.
    public static func blocker(vm: VMSummary, address: String?, keyProblem: String?) -> VMGuestState? {
        guard vm.state == .running, let config = vm.config else { return .notRunning }
        if config.network == .none { return .noNetwork }
        let access = config.guestAccess ?? VMGuestAccess()
        if access.user.isEmpty { return .noUser }
        if let problem = access.problem { return .setupProblem(problem) }
        guard let address, !address.isEmpty else { return .waitingForAddress }
        if let keyProblem { return .keyProblem(keyProblem) }
        return nil
    }

    public var isConnected: Bool { self == .connected || self == .noProcStats }

    public var title: String {
        switch self {
        case .notRunning: return "Not Running"
        case .noNetwork: return "No Network"
        case .noUser: return "No Guest User Set"
        case .setupProblem: return "Guest Access Needs a Fix"
        case .waitingForAddress: return "Waiting for an Address"
        case .keyProblem: return "Låda's SSH Key Is Unusable"
        case .connecting: return "Connecting over SSH…"
        case .connected: return "Connected over SSH"
        case .noProcStats: return "No Guest Numbers"
        case .failed(let failure):
            switch failure.kind {
            case .keyRefused: return "The Guest Refused Låda's Key"
            case .refused: return "No SSH Server in the Guest"
            case .unreachable: return "The Guest Doesn't Answer"
            case .hostKeyChanged: return "The Guest's Host Key Changed"
            case .noFileTransfer: return "No SFTP Server in the Guest"
            case .other: return "SSH Failed"
            }
        }
    }

    public var detail: String {
        switch self {
        case .notRunning: return "Start the VM to reach it over SSH."
        case .noNetwork: return "This VM has no network (Configure → Network), so Låda can't reach it over SSH."
        case .noUser: return "Set the guest user in Configure → Guest Access. Quick Install sets it for you; for a manual install, add Låda's public key to that user's ~/.ssh/authorized_keys."
        case .setupProblem(let problem): return problem + " Change it in Configure → Guest Access."
        case .waitingForAddress: return "Låda reads the VM's address from macOS's NAT leases once the guest asks for one. It shows when the guest's network is up."
        case .keyProblem(let problem): return problem
        case .connecting: return "Låda is logging in with its own SSH key."
        case .connected: return "Guest numbers come from Linux's /proc, read over SSH every 2 seconds."
        case .noProcStats: return "SSH works, but the guest has no Linux /proc to read CPU, memory, network and disk from. Terminal and Files work."
        case .failed(let failure): return failure.message
        }
    }
}

/// Live numbers for the virtual machines, every 2 seconds for the last 5 minutes:
/// - on the Mac: each VM's `com.apple.Virtualization.VirtualMachine` process (CPU, memory
///   footprint, disk I/O) through libproc (`VMProcessMap` says which process is which VM);
/// - in the guest: Linux's /proc over SSH, with Låda's key (`VMGuestProc`).
@MainActor
public final class VMTelemetry: ObservableObject {
    public static let historyLength = 150
    nonisolated public static let interval: Duration = .seconds(2)
    /// `interval` in seconds, fractions included.
    nonisolated static var intervalSeconds: TimeInterval {
        TimeInterval(interval.components.seconds) + TimeInterval(interval.components.attoseconds) / 1e18
    }
    /// After a failed SSH connection, the next try waits this long.
    static let retryAfterFailure: TimeInterval = 15

    /// All of Låda's VM processes together.
    @Published public internal(set) var total: [VMHostSample] = []
    @Published public internal(set) var host: [UUID: [VMHostSample]] = [:]
    @Published public internal(set) var guest: [UUID: [VMGuestSample]] = [:]
    @Published public internal(set) var guestStates: [UUID: VMGuestState] = [:]
    /// Running VMs whose process Låda can't tell apart (they started together).
    @Published public internal(set) var unmatched: Set<UUID> = []
    /// Låda's VM processes found in the last reading.
    @Published public internal(set) var processCount = 0
    /// False when macOS doesn't say which app a VM process belongs to (no Mac-side numbers then).
    @Published public internal(set) var ownershipKnown = true

    let reader: any VMProcessReading
    let shell: any VMGuestShell
    /// The VMs, their addresses, and Låda's SSH key paths (or why the key is unusable).
    let machines: @MainActor () -> [VMSummary]
    let addresses: @MainActor () -> [UUID: String]
    let sshKey: @MainActor () -> Result<(privateKey: String, knownHosts: String), VMSSHError>
    /// A private (0700) folder for the shared-connection sockets, or nil to connect every time.
    let controlFolder: @MainActor () -> URL?

    private var map = VMProcessMap()
    private var since: [UUID: Date] = [:]
    private var lastUsage: [Int32: VMProcessUsage] = [:]
    private var lastReading: Date?
    private var lastCounters: [UUID: (VMGuestCounters, Date)] = [:]
    private var retryAt: [UUID: Date] = [:]
    private var guestInFlight: Set<UUID> = []
    private var loop: Task<Void, Never>?
    /// Views showing the numbers; sampling stops when the last one goes.
    private var viewers = 0
    /// How long sampling (and the shared connections) outlive the last view, so switching from
    /// one VM page to the next doesn't close and reopen everything.
    var stopGrace: Duration = .seconds(3)
    private var pendingStop: Task<Void, Never>?
    /// Låda's key, loaded (or made) by the sampling loop, never by a view; a failure stays until
    /// Retry.
    private var key: Result<(privateKey: String, knownHosts: String), VMSSHError>?
    /// Retried every reading until it exists (Låda's SSH folder may not be there yet).
    private var controlFolderURL: URL?
    /// VMs with a shared SSH connection that may still be open, by control path.
    private var shared: [UUID: String] = [:]
    /// Off in snapshot tests, which feed readings themselves.
    var startsSampling = true

    init(reader: any VMProcessReading, shell: any VMGuestShell,
         machines: @escaping @MainActor () -> [VMSummary], addresses: @escaping @MainActor () -> [UUID: String],
         sshKey: @escaping @MainActor () -> Result<(privateKey: String, knownHosts: String), VMSSHError>,
         controlFolder: @escaping @MainActor () -> URL? = { nil }) {
        self.reader = reader
        self.shell = shell
        self.machines = machines
        self.addresses = addresses
        self.sshKey = sshKey
        self.controlFolder = controlFolder
    }

    /// A view that shows the numbers appeared: sampling runs while at least one is on screen.
    public func attach() {
        viewers += 1
        pendingStop?.cancel()
        pendingStop = nil
        start()
    }

    /// That view went away; the last one stops sampling (the history stays for when it returns).
    public func detach() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        pendingStop?.cancel()
        guard stopGrace > .zero else {
            stop()
            return
        }
        let grace = stopGrace
        pendingStop = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self, self.viewers == 0 else { return }
            self.pendingStop = nil
            self.stop()
        }
    }

    /// For a view's `.task`: watches until the task is cancelled (the view went away), so every
    /// attach is paired with exactly one detach.
    public func watch() async {
        attach()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        detach()
    }

    var isSampling: Bool { loop != nil }

    /// Starts sampling (once).
    func start() {
        guard loop == nil, startsSampling else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        closeShared(Set(shared.keys))
        // The next reading starts afresh: rates over the gap would be averages, not live numbers.
        lastReading = nil
        lastCounters = [:]
    }

    /// Closes the shared SSH connections of these VMs.
    private func closeShared(_ ids: Set<UUID>) {
        let paths = ids.compactMap { shared.removeValue(forKey: $0) }
        guard !paths.isEmpty else { return }
        let shell = shell
        Task { for path in paths { await shell.closeShared(controlPath: path) } }
    }

    // MARK: SSH

    /// How to reach this VM over SSH, or why Låda can't.
    public func endpoint(for id: UUID) -> Result<VMSSHEndpoint, VMGuestStateError> {
        guard let vm = machines().first(where: { $0.id == id }) else { return .failure(VMGuestStateError(state: .notRunning)) }
        let address = addresses()[id]
        var keyProblem: String?
        if case .failure(let error) = key { keyProblem = error.message }
        if let blocker = VMGuestState.blocker(vm: vm, address: address, keyProblem: keyProblem) {
            return .failure(VMGuestStateError(state: blocker))
        }
        // The key isn't loaded until the first reading.
        guard let key else { return .failure(VMGuestStateError(state: .connecting)) }
        guard case .success(let paths) = key, let address, let access = vm.config?.guestAccess else {
            return .failure(VMGuestStateError(state: .notRunning))
        }
        let endpoint = VMSSHEndpoint(vmID: id, host: address, port: access.port, user: access.user,
                                     privateKeyPath: paths.privateKey, knownHostsPath: paths.knownHosts,
                                     controlPath: controlFolderURL.flatMap { VMSSHCommand.controlPath(in: $0, vmID: id) },
                                     macOSGuest: vm.kind == .macOS)
        if let problem = VMSSHCommand.problem(endpoint) { return .failure(VMGuestStateError(state: .setupProblem(problem))) }
        return .success(endpoint)
    }

    /// The guest state shown for a VM: a blocker, or what the last connection said.
    public func guestState(for id: UUID) -> VMGuestState {
        switch endpoint(for: id) {
        case .failure(let error): return error.state
        case .success: return guestStates[id] ?? .connecting
        }
    }

    /// Forgets the VM's stored host key and tries again at once.
    public func forgetHostKey(_ id: UUID) throws {
        if case .success(let paths) = key ?? sshKey() {
            try VMKnownHosts.forget(vmID: id, at: URL(fileURLWithPath: paths.knownHosts))
        }
        // The shared connection still trusts the old key.
        closeShared([id])
        retryAt[id] = nil
        guestStates[id] = .connecting
    }

    /// Tries the guest again on the next reading (after Configure → Guest Access changed).
    public func retryNow(_ id: UUID) {
        if case .failure = key { key = nil }
        closeShared([id])
        retryAt[id] = nil
        guestStates[id] = nil
    }

    // MARK: Sampling

    /// One reading of the Mac-side processes and the guests (tests call it directly).
    func tick(now: Date = Date()) async {
        let vms = machines()
        let active = vms.filter { $0.state.isActive }
        // When the VM service started it (so VMs started before sampling began still pair up),
        // else when it was first seen.
        for vm in active { since[vm.id] = vm.startedAt ?? since[vm.id] ?? now }
        since = since.filter { id, _ in active.contains { $0.id == id } }
        let running = vms.filter { $0.state == .running }
        closeShared(Set(shared.keys).subtracting(running.map(\.id)))
        if key == nil, running.contains(where: { !($0.config?.guestAccess?.user ?? "").isEmpty }) {
            key = sshKey()
        }
        if controlFolderURL == nil { controlFolderURL = controlFolder() }
        readHost(active: active, now: now)
        await readGuests(running, now: now)
        let activeIDs = Set(active.map(\.id))
        host = host.filter { activeIDs.contains($0.key) }
        guest = guest.filter { activeIDs.contains($0.key) }
        lastCounters = lastCounters.filter { activeIDs.contains($0.key) }
        guestStates = guestStates.filter { activeIDs.contains($0.key) }
    }

    private func readHost(active: [VMSummary], now: Date) {
        ownershipKnown = reader.ownResponsiblePID() != nil
        let processes = reader.ownedProcesses()
        processCount = processes.count
        map.update(processes: processes, running: active.map { VMProcessMap.RunningVM(id: $0.id, since: since[$0.id] ?? now, exact: $0.startedAt != nil) })
        if unmatched != map.unmatched { unmatched = map.unmatched }
        var usage: [Int32: VMProcessUsage] = [:]
        for process in processes { usage[process.pid] = reader.usage(pid: process.pid) }
        if let start = lastReading {
            for vm in active {
                guard let pid = map.pids[vm.id], let old = lastUsage[pid], let new = usage[pid], let config = vm.config,
                      let sample = VMHostRates.sample(previous: [old], at: start, current: [new], at: now, vCPUs: config.cpus,
                                                      memoryLimitBytes: UInt64(config.memoryMB) * 1_048_576) else { continue }
                append(sample, to: &host[vm.id, default: []])
            }
            let both = usage.keys.filter { lastUsage[$0] != nil }.sorted()
            if !both.isEmpty,
               let sample = VMHostRates.sample(previous: both.compactMap { lastUsage[$0] }, at: start, current: both.compactMap { usage[$0] },
                                               at: now, vCPUs: active.reduce(0) { $0 + ($1.config?.cpus ?? 0) },
                                               memoryLimitBytes: active.reduce(0) { $0 + UInt64($1.config?.memoryMB ?? 0) * 1_048_576 }) {
                var history = total
                append(sample, to: &history)
                total = history
            }
        }
        if active.isEmpty && !total.isEmpty { total = [] }
        lastUsage = usage
        lastReading = now
    }

    private func readGuests(_ running: [VMSummary], now: Date) async {
        var endpoints: [(UUID, VMSSHEndpoint)] = []
        for vm in running where !guestInFlight.contains(vm.id) && (retryAt[vm.id].map { now >= $0 } ?? true) {
            if case .success(let endpoint) = endpoint(for: vm.id) {
                endpoints.append((vm.id, endpoint))
                if let control = endpoint.controlPath { shared[vm.id] = control }
                if guestStates[vm.id] == nil { guestStates[vm.id] = .connecting }
            }
        }
        guard !endpoints.isEmpty else { return }
        guestInFlight.formUnion(endpoints.map(\.0))
        let shell = shell
        let results = await withTaskGroup(of: (UUID, Result<CommandExecutionResult, Error>).self) { group in
            for (id, endpoint) in endpoints {
                group.addTask {
                    do {
                        return (id, .success(try await shell.run(endpoint, VMGuestProc.command, timeoutSeconds: 10,
                                                                         maxOutputBytes: VMGuestProc.maxOutputBytes)))
                    } catch {
                        return (id, .failure(error))
                    }
                }
            }
            var collected: [(UUID, Result<CommandExecutionResult, Error>)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        guestInFlight.subtract(endpoints.map(\.0))
        // Sampling stopped while reading: whatever came back isn't recorded (no state, no wait).
        guard !Task.isCancelled else { return }
        for (id, result) in results { record(id, result, now: now) }
    }

    private func record(_ id: UUID, _ result: Result<CommandExecutionResult, Error>, now: Date) {
        switch result {
        case .failure(let error) where error is CancellationError:
            return // sampling stopped: not a failed connection, and no wait before the next read
        case .failure(let error):
            guestStates[id] = .failed(VMSSHFailure(kind: .other, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            retryAt[id] = now.addingTimeInterval(Self.retryAfterFailure)
        case .success(let output) where output.exitStatus == 255:
            guestStates[id] = .failed(VMSSHFailure.classify(exitStatus: output.exitStatus, stderr: output.stderr))
            retryAt[id] = now.addingTimeInterval(Self.retryAfterFailure)
            lastCounters[id] = nil
        case .success(let output):
            retryAt[id] = nil
            guard let counters = VMGuestProc.parse(output.stdout) else {
                guestStates[id] = .noProcStats
                // Nothing to read: ask again only now and then.
                retryAt[id] = now.addingTimeInterval(60)
                return
            }
            guestStates[id] = .connected
            if let (previous, start) = lastCounters[id],
               let sample = VMGuestProc.sample(previous: previous, at: start, current: counters, at: now) {
                append(sample, to: &guest[id, default: []])
            }
            lastCounters[id] = (counters, now)
        }
    }

    private func append<T>(_ sample: T, to history: inout [T]) {
        history.append(sample)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }
}

public struct VMGuestStateError: Error, Equatable {
    public let state: VMGuestState
}
