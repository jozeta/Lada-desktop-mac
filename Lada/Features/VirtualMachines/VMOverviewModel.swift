import Foundation

/// What the VM Overview page shows: tiles, what needs attention, one row per VM and recent VM
/// activity. Built only from what the VM service, the image library, this Mac and Activity report;
/// the Virtualization framework doesn't report guest load, so there is no CPU or memory use here.
struct VMOverviewModel: Equatable {
    /// The Activity category VM operations are logged under.
    static let activityCategory = "Virtual Machines"
    static let activityLimit = 6

    struct Tile: Equatable {
        let title: String
        let value: String
        let detail: String
        let icon: LadaIconKind
        let tone: OperationalBadgeTone
    }

    enum AttentionAction: Equatable {
        /// Opens the VM on the Virtual Machines page.
        case show(UUID)
        /// Chooses the missing file of an image library entry again.
        case locate(UUID)
    }

    struct AttentionItem: Equatable, Identifiable {
        let id: String
        let title: String
        let detail: String
        /// 0...1 while a download runs.
        let progress: Double?
        let tone: OperationalBadgeTone
        let action: AttentionAction
    }

    enum RowAction: Equatable {
        case start
        /// Starts a stopped VM from its saved state.
        case restoreSaved
        /// Resumes a paused VM.
        case resume
        case save
        /// Asks the guest to shut down.
        case stop

        /// Refused while `startBlockedReason` is set.
        var startsTheVM: Bool {
            switch self {
            case .start, .restoreSaved, .resume: return true
            case .save, .stop: return false
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let id: UUID
        let name: String
        let os: String
        let stateText: String
        let tone: OperationalBadgeTone
        let cpus: Int?
        let memory: String?
        /// The NAT address from the DHCP leases, only while the VM runs.
        let address: String?
        let actions: [RowAction]
        let startBlockedReason: String?
        /// Set for a stopped macOS VM while macOS already runs as many macOS VMs as it allows.
        let macOSLimitReason: String?

        /// Why the button for `action` is disabled, or nil when it can be used.
        func blockedReason(for action: RowAction) -> String? {
            switch action {
            case .start, .restoreSaved: return startBlockedReason ?? macOSLimitReason
            case .resume: return startBlockedReason
            case .save, .stop: return nil
            }
        }
    }

    static let macOSLimitMessage = "macOS allows at most two macOS VMs at the same time."

    struct Inputs {
        var machines: [VMSummary]
        var addresses: [UUID: String]
        var host: HostCapabilities?
        /// Measured allocated bytes of the VM bundles; nil when not measured.
        var bundleBytes: Int64?
        /// Bytes of the VM image library's own files.
        var libraryBytes: Int64
        /// Catalog image names by catalog id.
        var imageNames: [String: String]
        /// Image library entries whose file is gone.
        var missingImages: [VMImageLibraryEntry]
        /// Newest first, as Activity keeps them.
        var activity: [ActivityEvent]
        var startBlockedReason: String?
    }

    let tiles: [Tile]
    let attention: [AttentionItem]
    let rows: [Row]
    let activity: [ActivityEvent]
    /// Running or paused VMs.
    let activeCount: Int

    var isEmpty: Bool { rows.isEmpty }

    static func build(_ inputs: Inputs) -> VMOverviewModel {
        let macsAtLimit = inputs.machines.filter { $0.kind == .macOS && $0.state.isActive }.count >= VMLimits.runningMacOS
        return VMOverviewModel(
            tiles: tiles(inputs),
            attention: attention(inputs),
            rows: inputs.machines.map { row($0, inputs, macsAtLimit: macsAtLimit) },
            activity: Array(inputs.activity.filter { $0.category == activityCategory }.prefix(activityLimit)),
            activeCount: inputs.machines.filter { $0.state.isActive }.count)
    }

    // MARK: Tiles

    private static func tiles(_ inputs: Inputs) -> [Tile] {
        let machines = inputs.machines
        let active = machines.filter { $0.state.isActive }
        let saved = machines.filter { $0.state == .stopped && $0.hasSavedState }.count
        let macs = machines.filter { $0.kind == .macOS }
        let activeMacs = macs.filter { $0.state.isActive }.count
        let cpus = active.compactMap(\.config?.cpus).reduce(0, +)
        let memoryBytes = active.compactMap(\.config?.memoryMB).reduce(UInt64(0)) { $0 + UInt64($1) * 1_048_576 }
        let overcommitted = inputs.host.map { cpus > $0.processorCount || memoryBytes > $0.physicalMemoryBytes } ?? false
        let format = { NordicFormat.bytes(fromByteCount: $0, countStyle: .file) }
        let library = format(inputs.libraryBytes)

        return [
            Tile(title: "Running", value: "\(active.count) / \(machines.count)",
                 detail: "\(active.count) running, \(saved) saved",
                 icon: .virtualMachines, tone: active.isEmpty ? .neutral : .positive),
            Tile(title: "macOS VMs", value: "\(activeMacs) / \(VMLimits.runningMacOS)",
                 detail: "\(macs.count) macOS VM\(macs.count == 1 ? "" : "s") · at most \(VMLimits.runningMacOS) run at once",
                 icon: .virtualMachines,
                 tone: activeMacs >= VMLimits.runningMacOS ? .warning : (activeMacs > 0 ? .positive : .neutral)),
            Tile(title: "Allocated", value: "\(cpus) vCPU · \(HostCapabilities.gigabytes(memoryBytes))",
                 detail: inputs.host.map { "of \($0.cpuText) · \($0.memoryText) on this Mac" } ?? "This Mac not read yet",
                 icon: .runtimeHealth,
                 tone: overcommitted ? .warning : (active.isEmpty ? .neutral : .accent)),
            diskTile(inputs, library: library, format: format)
        ]
    }

    /// With no VMs there is nothing to measure (0); VMs that couldn't be measured show "—", not
    /// the library's size passed off as the total.
    private static func diskTile(_ inputs: Inputs, library: String, format: (Int64) -> String) -> Tile {
        let bundles = inputs.machines.isEmpty ? 0 : inputs.bundleBytes
        guard let bundles else {
            return Tile(title: "VM Disk Use", value: "—", detail: "VMs not measured · images \(library)", icon: .volumes, tone: .neutral)
        }
        return Tile(title: "VM Disk Use", value: format(bundles + inputs.libraryBytes),
                    detail: "VMs \(format(bundles)) · images \(library)", icon: .volumes, tone: .accent)
    }

    // MARK: Needs attention

    private static func attention(_ inputs: Inputs) -> [AttentionItem] {
        var items: [AttentionItem] = []
        for vm in inputs.machines {
            if let reason = vm.damageReason {
                items.append(AttentionItem(id: "damaged-\(vm.id)", title: "\(vm.name) is damaged", detail: reason,
                                           progress: nil, tone: .critical, action: .show(vm.id)))
            }
        }
        for vm in inputs.machines where !vm.isDamaged {
            guard let catalogID = vm.pendingImageID else { continue }
            let image = inputs.imageNames[catalogID] ?? catalogID
            switch vm.state {
            case .downloading:
                let progress = vm.progress ?? 0
                items.append(AttentionItem(id: "pending-\(vm.id)", title: "\(vm.name) is downloading its image",
                                           detail: "\(image) · \(Int((progress * 100).rounded()))%",
                                           progress: progress, tone: .accent, action: .show(vm.id)))
            case .waitingForImage(let reason):
                items.append(AttentionItem(id: "pending-\(vm.id)", title: "\(vm.name) is waiting for its image",
                                           detail: "\(image): \(reason)", progress: nil, tone: .warning, action: .show(vm.id)))
            default:
                continue
            }
        }
        for entry in inputs.missingImages {
            items.append(AttentionItem(id: "missing-\(entry.id)", title: "\(entry.displayName) is missing",
                                       detail: "Its file was moved or deleted. Locate it to use it for new VMs again.",
                                       progress: nil, tone: .warning, action: .locate(entry.id)))
        }
        return items
    }

    // MARK: Rows

    private static func row(_ vm: VMSummary, _ inputs: Inputs, macsAtLimit: Bool) -> Row {
        let stateText: String
        let tone: OperationalBadgeTone
        if vm.isDamaged {
            stateText = "Damaged"
            tone = .critical
        } else if vm.state == .stopped && vm.needsInstall && vm.pendingImageID == nil {
            stateText = "Needs install"
            tone = .warning
        } else if vm.state == .stopped && vm.hasSavedState {
            stateText = "Saved"
            tone = .accent
        } else {
            stateText = VirtualMachinesView.stateLabel(vm)
            tone = VirtualMachinesView.tone(vm.state)
        }
        return Row(
            id: vm.id, name: vm.name, os: vm.kind?.displayName ?? "Unknown", stateText: stateText, tone: tone,
            cpus: vm.config?.cpus,
            memory: vm.config.map { HostCapabilities.gigabytes(UInt64($0.memoryMB) * 1_048_576) },
            address: vm.state.isActive ? inputs.addresses[vm.id] : nil,
            actions: actions(vm), startBlockedReason: inputs.startBlockedReason,
            macOSLimitReason: vm.kind == .macOS && !vm.state.isActive && macsAtLimit ? macOSLimitMessage : nil)
    }

    private static func actions(_ vm: VMSummary) -> [RowAction] {
        guard !vm.isDamaged, vm.config != nil else { return [] }
        switch vm.state {
        case .stopped:
            guard vm.pendingImageID == nil, !vm.needsInstall else { return [] }
            return [vm.hasSavedState ? .restoreSaved : .start]
        case .running: return [.save, .stop]
        case .paused: return [.resume, .save, .stop]
        default: return []
        }
    }
}
