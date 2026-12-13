import SwiftUI

/// The Snapshot Manager: the fork tree on top, the selected node's details and actions below.
struct VMSnapshotManagerSheet: View {
    typealias Kind = VMSnapshotTree.LayoutNode.Kind

    @ObservedObject var appState: AppState
    let id: UUID
    var initialSelection: Kind?
    var onClose: () -> Void

    @State private var selection: Kind?
    @State private var sizes: [UUID: VMStorageSize] = [:]
    @State private var showTake = false
    @State private var renaming: VMSnapshot?
    @State private var cloning: VMSnapshot?
    @State private var reverting: VMSnapshot?
    @State private var deleting: VMSnapshot?

    private var service: any VirtualMachineService { appState.virtualMachines }
    private var accent: Color { NordicTheme.accent(for: appState.preferences.accentThemeChoice) }

    var body: some View {
        let vm = service.machine(id)
        NordicSheet(icon: .virtualMachines, title: "Snapshots of “\(vm?.name ?? "VM")”",
                    subtitle: "Each snapshot follows the one it was taken after; a fork appears after reverting to an older snapshot and changing the VM.",
                    primaryTitle: "Done", problem: nil, primaryID: AccessibilityID.vmSnapshotManagerDone,
                    width: 980, cancelTitle: nil, minHeight: 560, idealHeight: 640,
                    onCancel: onClose, onPrimary: onClose) {
            if let vm {
                content(vm)
            } else {
                Text("That virtual machine no longer exists.").font(.system(size: 12))
            }
        }
        .accessibilityIdentifier(AccessibilityID.vmSnapshotManager)
        .onAppear { selection = initialSelection ?? .current }
        .task(id: vm?.snapshots) { sizes = await service.snapshotSizes(id: id) }
        .sheet(isPresented: $showTake) {
            if let vm { VMTakeSnapshotSheet(appState: appState, vm: vm, onClose: { showTake = false }) }
        }
        .sheet(item: $renaming) { snapshot in
            VMRenameSnapshotSheet(appState: appState, vmID: id, snapshot: snapshot, onClose: { renaming = nil })
        }
        .sheet(item: $cloning) { snapshot in
            VMCloneSnapshotSheet(appState: appState, vmID: id, snapshot: snapshot, size: sizes[snapshot.id],
                                 onClose: { cloned in
                                     cloning = nil
                                     if cloned { onClose() }
                                 })
        }
        .vmRevertDialog(appState: appState, vmID: id, snapshot: $reverting)
        .confirmationDialog(deleting.map { "Delete snapshot “\($0.name)”?" } ?? "", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { snapshot in
            Button("Delete Snapshot", role: .destructive) {
                selection = snapshot.parentID.map { .snapshot($0) } ?? .base
                Task { await VMSnapshotActions.delete(appState: appState, id: id, snapshotID: snapshot.id) }
            }
            .accessibilityIdentifier(AccessibilityID.vmSnapshotDeleteConfirm)
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text(vm.map { VMSnapshotManagerText.deleteMessage(snapshot, in: $0.snapshots) } ?? "")
        }
    }

    @ViewBuilder
    private func content(_ vm: VMSummary) -> some View {
        let geometry = VMSnapshotTreeGeometry(tree: vm.snapshots)
        if vm.interruptedRevertID != nil {
            VMInterruptedRevertNotice(appState: appState, vm: vm)
        }
        VMSnapshotTreeView(vm: vm, selection: $selection, accent: accent, focusOnAppear: true, onOpen: { kind in
            if case .snapshot(let snapshotID) = kind, let snapshot = vm.snapshots.snapshot(snapshotID) { renaming = snapshot }
        })
        .frame(height: max(150, min(geometry.size.height, 300)))
        .nordicChip()
        actionBar(vm)
        details(vm)
    }

    private func actionBar(_ vm: VMSummary) -> some View {
        let actions = VMSnapshotManagerText.availability(selection: selection, vm: vm)
        let snapshot = selectedSnapshot(vm)
        return HStack(spacing: 8) {
            Button { showTake = true } label: { Label("Take Snapshot…", systemImage: "camera") }
                .disabled(actions.take != nil)
                .help(actions.take ?? "Keep the current state; it's added after “You are here”'s parent")
                .accessibilityIdentifier(AccessibilityID.vmSnapshotManagerTake)
            Button { reverting = snapshot } label: { Label("Revert to…", systemImage: "clock.arrow.circlepath") }
                .disabled(actions.revert != nil)
                .help(actions.revert ?? "Put the VM back to this snapshot")
                .accessibilityIdentifier(AccessibilityID.vmSnapshotRevert)
            Button { cloning = snapshot } label: { Label("Clone to New VM…", systemImage: "plus.square.on.square") }
                .disabled(actions.clone != nil)
                .help(actions.clone ?? "A new VM from this snapshot, sharing its disk blocks")
                .accessibilityIdentifier(AccessibilityID.vmSnapshotClone)
            Spacer()
            Button { renaming = snapshot } label: { Label("Rename & Note…", systemImage: "pencil") }
                .disabled(actions.rename != nil)
                .help(actions.rename ?? "Change the snapshot's name and note")
                .accessibilityIdentifier(AccessibilityID.vmSnapshotRename)
            Button(role: .destructive) { deleting = snapshot } label: { Label("Delete…", systemImage: "trash") }
                .disabled(actions.delete != nil)
                .help(actions.delete ?? "Delete this snapshot; the snapshots after it are kept")
                .accessibilityIdentifier(AccessibilityID.vmSnapshotDelete)
        }
    }

    private func selectedSnapshot(_ vm: VMSummary) -> VMSnapshot? {
        guard case .snapshot(let snapshotID) = selection else { return nil }
        return vm.snapshots.snapshot(snapshotID)
    }

    @ViewBuilder
    private func details(_ vm: VMSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch selection ?? .current {
            case .base:
                detailTitle("Base", icon: "square.stack.3d.up")
                Text("The virtual machine as it was before its first snapshot. It isn't a snapshot of its own, so there is nothing to revert to here.")
                    .font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            case .current:
                detailTitle("You are here", icon: "location.fill")
                Text(currentText(vm)).font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            case .snapshot(let snapshotID):
                if let snapshot = vm.snapshots.snapshot(snapshotID) {
                    detailTitle(snapshot.name, icon: snapshot.hasState ? "camera.badge.clock" : "camera")
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        row("Taken", VMSnapshotManagerText.date(snapshot.createdAt))
                        row("Kind", snapshot.hasState ? "Disk and memory: reverting resumes from that moment"
                                                      : "Disk only (taken while shut down)")
                        row("After", snapshot.parentID.flatMap { vm.snapshots.snapshot($0)?.name } ?? "Base")
                        let children = vm.snapshots.children(of: snapshot.id).count
                        row("Followed by", children == 0 ? "No other snapshots" : "\(children) snapshot\(children == 1 ? "" : "s")")
                        row("Space", VMSnapshotManagerText.size(sizes[snapshot.id]) ?? "Not measured yet")
                    }
                    .font(.system(size: 12))
                    Text(snapshot.note.isEmpty ? "No note." : snapshot.note)
                        .font(.system(size: 12))
                        .foregroundStyle(snapshot.note.isEmpty ? NordicTheme.secondaryText : NordicTheme.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .nordicChip()
                } else {
                    Text("That snapshot no longer exists.").font(.system(size: 12))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nordicSurface()
    }

    private func currentText(_ vm: VMSummary) -> String {
        let parent = vm.snapshots.currentParentID.flatMap { vm.snapshots.snapshot($0)?.name }.map { "“\($0)”" } ?? "Base"
        let state = vm.hasSavedState && vm.state == .stopped ? "stopped with a saved state" : vm.state.displayName.lowercased()
        return "The virtual machine now (\(state)), with the changes made since \(parent). Take Snapshot keeps it; a revert replaces it unless you keep it first."
    }

    private func detailTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(NordicTheme.secondaryText)
            Text(value).textSelection(.enabled)
        }
    }
}

// MARK: - Take, rename, clone

/// Takes a snapshot: name, note and what it will hold.
struct VMTakeSnapshotSheet: View {
    @ObservedObject var appState: AppState
    let vm: VMSummary
    var onClose: () -> Void
    @State private var name = ""
    @State private var note = ""

    var body: some View {
        let current = appState.virtualMachines.machine(vm.id) ?? vm
        let problem = VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note) ?? VMSnapshotRules.takeProblem(current)
        NordicSheet(icon: .virtualMachines, title: "Take Snapshot of “\(current.name)”",
                    subtitle: "Keep the current state so you can return to it or clone it later.",
                    primaryTitle: "Take Snapshot", problem: problem, primaryID: AccessibilityID.vmSnapshotTakeConfirm,
                    width: 520, minHeight: 360, idealHeight: 420, onCancel: onClose) {
            let chosen = name
            let chosenNote = note
            onClose()
            Task { await VMSnapshotActions.take(appState: appState, id: vm.id, name: chosen, note: chosenNote) }
        } content: {
            NordicFormField(title: "Name") {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.vmSnapshotName)
            }
            NordicFormField(title: "Note", hint: "Optional: what this state is, so you recognise it later.") {
                TextField("Note", text: $note, axis: .vertical).lineLimit(3...6).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.vmSnapshotNote)
            }
            Text(Self.summary(current))
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if name.isEmpty { name = VMSnapshotManagerText.suggestedSnapshotName(vm.snapshots) } }
    }

    static func summary(_ vm: VMSummary) -> String {
        switch vm.state {
        case .running, .paused:
            return "Låda pauses “\(vm.name)” for a moment, saves its memory into the snapshot and clones its disk, then lets it carry on. Reverting later resumes it from this moment."
        default:
            return vm.hasSavedState
                ? "The disk, boot storage, settings and the saved state are cloned (APFS), so the snapshot takes space only as the VM changes afterwards."
                : "The disk, boot storage and settings are cloned (APFS), so the snapshot takes space only as the VM changes afterwards."
        }
    }
}

struct VMRenameSnapshotSheet: View {
    @ObservedObject var appState: AppState
    let vmID: UUID
    let snapshot: VMSnapshot
    var onClose: () -> Void
    @State private var name = ""
    @State private var note = ""

    var body: some View {
        NordicSheet(icon: .virtualMachines, title: "Rename Snapshot", subtitle: "Taken \(VMSnapshotManagerText.date(snapshot.createdAt)).",
                    primaryTitle: "Save", problem: VMSnapshotRules.nameProblem(name) ?? VMSnapshotRules.noteProblem(note),
                    primaryID: AccessibilityID.vmSnapshotRenameConfirm, width: 520, minHeight: 320, idealHeight: 380, onCancel: onClose) {
            let chosen = name
            let chosenNote = note
            onClose()
            Task { await VMSnapshotActions.rename(appState: appState, id: vmID, snapshotID: snapshot.id, name: chosen, note: chosenNote) }
        } content: {
            NordicFormField(title: "Name") {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.vmSnapshotName)
            }
            NordicFormField(title: "Note") {
                TextField("Note", text: $note, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.vmSnapshotNote)
            }
        }
        .onAppear {
            name = snapshot.name
            note = snapshot.note
        }
    }
}

/// Clone to New VM: the name and how space is shared. A volume without APFS clones turns the
/// button into an explicit full copy, with the reason.
struct VMCloneSnapshotSheet: View {
    @ObservedObject var appState: AppState
    let vmID: UUID
    let snapshot: VMSnapshot
    let size: VMStorageSize?
    /// True when a VM was made.
    var onClose: (Bool) -> Void
    @State private var name = ""
    @State private var fullCopyReason: String?
    @State private var working = false

    var body: some View {
        let service = appState.virtualMachines
        let vmName = service.machine(vmID)?.name ?? "VM"
        let problem = VMConfigurationBuilder.nameProblem(name, existingNames: service.machines.map(\.name))
        NordicSheet(icon: .virtualMachines, title: "Clone “\(snapshot.name)” to a New VM",
                    subtitle: "Like a linked clone: the new VM starts from this snapshot and shares its disk blocks.",
                    primaryTitle: fullCopyReason == nil ? "Clone" : "Make a Full Copy", problem: problem,
                    progress: working ? "Cloning…" : nil, primaryID: AccessibilityID.vmSnapshotCloneConfirm,
                    width: 560, minHeight: 380, idealHeight: 460, onCancel: { onClose(false) }) {
            clone()
        } content: {
            NordicFormField(title: "Name of the new VM") {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.vmSnapshotCloneName)
            }
            Text(VMSnapshotManagerText.cloneSummary(snapshot, vmName: vmName, size: size))
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let fullCopyReason {
                VStack(alignment: .leading, spacing: 4) {
                    Label("A space-saving clone isn't possible here", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NordicTheme.statusAmber)
                    Text("\(fullCopyReason) A full copy makes a separate copy of the snapshot's disk: it uses as much space as the disk holds, up to its full size.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nordicChip()
            }
        }
        .onAppear {
            if name.isEmpty {
                name = VMSnapshotManagerText.suggestedCloneName(vm: vmName, snapshot: snapshot.name, existingNames: service.machines.map(\.name))
            }
        }
    }

    private func clone() {
        let chosen = name
        let fullCopy = fullCopyReason != nil
        working = true
        Task {
            let outcome = await VMSnapshotActions.clone(appState: appState, id: vmID, snapshotID: snapshot.id,
                                                        newName: chosen, allowFullCopy: fullCopy)
            working = false
            switch outcome {
            case .done: onClose(true)
            case .needsFullCopy(let reason): fullCopyReason = reason
            case .failed: break
            }
        }
    }
}

// MARK: - Revert and the shared Take Snapshot prompt

extension View {
    /// Asks how to revert to `snapshot`: keep the current state as a snapshot first, or discard it.
    func vmRevertDialog(appState: AppState, vmID: UUID, snapshot: Binding<VMSnapshot?>) -> some View {
        let vm = appState.virtualMachines.machine(vmID)
        return confirmationDialog(snapshot.wrappedValue.map { "Revert “\(vm?.name ?? "VM")” to “\($0.name)”?" } ?? "",
                                  isPresented: Binding(get: { snapshot.wrappedValue != nil }, set: { if !$0 { snapshot.wrappedValue = nil } }),
                                  presenting: snapshot.wrappedValue) { target in
            // After an interrupted revert the files may be mixed: they are never kept as a snapshot.
            if vm?.interruptedRevertID == nil {
                Button("Take Snapshot, Then Revert") {
                    let keep = "Before reverting to \(target.name)"
                    Task { await VMSnapshotActions.revert(appState: appState, id: vmID, snapshotID: target.id,
                                                          current: .snapshotFirst(name: String(keep.prefix(VMSnapshotRules.maximumNameLength)), note: "")) }
                }
                .accessibilityIdentifier(AccessibilityID.vmSnapshotRevertKeep)
            }
            Button(vm?.interruptedRevertID == nil ? "Revert and Discard Changes" : "Revert Again", role: .destructive) {
                Task { await VMSnapshotActions.revert(appState: appState, id: vmID, snapshotID: target.id, current: .discard) }
            }
            .accessibilityIdentifier(AccessibilityID.vmSnapshotRevertDiscard)
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text((vm.map { VMSnapshotRules.revertLoses($0) } ?? "")
                 + (target.hasState ? " “\(target.name)” was taken while the VM ran: Start resumes it from that moment." : ""))
        }
    }

    /// The Take Snapshot sheet for the VM whose id is set (the list's context menu, the VM page's
    /// menu, the display window's toolbar).
    func vmTakeSnapshotPrompt(appState: AppState, id: Binding<UUID?>) -> some View {
        sheet(isPresented: Binding(get: { id.wrappedValue != nil }, set: { if !$0 { id.wrappedValue = nil } })) {
            if let vmID = id.wrappedValue, let vm = appState.virtualMachines.machine(vmID) {
                VMTakeSnapshotSheet(appState: appState, vm: vm, onClose: { id.wrappedValue = nil })
            }
        }
    }
}
