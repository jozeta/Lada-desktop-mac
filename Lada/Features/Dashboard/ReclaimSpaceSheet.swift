import SwiftUI

/// Reclaim Space: shows what the prunes would remove (worked out locally, because the runtime has
/// no dry run), lets you choose the kinds, runs them and shows `system df` before and after.
struct ReclaimSpaceSheet: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @State private var allUnusedImages = false
    @State private var skipped: Set<ReclaimStep> = []
    @State private var isRunning = false
    @State private var result: AppState.ReclaimOutcome?
    @State private var runtimeManaged: [ContainerModel] = []

    private var plan: ReclaimPlan { appState.reclaimPlan(includeAllUnusedImages: allUnusedImages, runtimeManaged: runtimeManaged) }

    private func hasItems(_ step: ReclaimStep, in plan: ReclaimPlan) -> Bool {
        switch step {
        case .images: return !plan.images.isEmpty
        case .volumes: return !plan.volumes.isEmpty
        case .networks: return !plan.networks.isEmpty
        case .containers: return !plan.stoppedContainers.isEmpty
        }
    }

    private func chosen(_ plan: ReclaimPlan) -> Set<ReclaimStep> {
        Set(ReclaimStep.allCases.filter { hasItems($0, in: plan) && !skipped.contains($0) })
    }

    var body: some View {
        let plan = plan
        let steps = chosen(plan)
        NordicSheet(
            icon: .overview, title: "Reclaim space",
            subtitle: "Remove what nothing uses: stopped containers, unused images, volumes and networks.",
            primaryTitle: result == nil ? (isRunning ? "Cleaning…" : "Reclaim space") : "Done",
            problem: result != nil ? nil : (isRunning ? "Running the prunes…" : (steps.isEmpty ? "Nothing to remove right now." : nil)),
            width: 620,
            onCancel: { if !isRunning { onClose() } },
            onPrimary: {
                if result != nil { onClose(); return }
                guard !isRunning else { return }
                isRunning = true
                Task {
                    result = await appState.reclaimSpace(confirmed: plan.items(for: steps), allUnusedImages: allUnusedImages)
                    isRunning = false
                }
            }
        ) {
            if let result {
                resultView(result)
            } else {
                NordicFormSection(title: "What will be removed") {
                    stepRow(.containers, "Stopped containers", plan.stoppedContainers.map(\.id), plan: plan)
                    stepRow(.images, allUnusedImages ? "Images no container uses" : "Dangling images (no tag)",
                            plan.images.map { $0.fullReference }, plan: plan)
                    stepRow(.volumes, "Volumes no container mounts", plan.volumes.map(\.name), plan: plan)
                    stepRow(.networks, "Networks no container uses", plan.networks.map(\.name), plan: plan)
                }
                NordicFormField(title: "Images",
                                hint: "Off removes only images without a tag. On removes every image no container uses, including tagged ones you may pull again later.") {
                    Toggle("Remove all unused images", isOn: $allUnusedImages)
                        .accessibilityIdentifier(AccessibilityID.reclaimAllImages)
                }
                if plan.volumeInfoIncomplete {
                    Label("The runtime did not report mounts for some containers, so Låda treats every volume as in use and lists none.",
                          systemImage: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NordicTheme.statusAmber)
                }
                Text("Exactly the items listed are deleted, one by one, for good; anything that stopped being unused in the meantime is skipped. Container machines and the builder are never touched. A stopped container still holds its image, volumes and networks, so those are kept this time; run Reclaim space again afterwards to free them too.")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if !steps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("One command per item, for example:")
                            .font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
                        ForEach(ReclaimStep.allCases.filter { steps.contains($0) }, id: \.self) { step in
                            NordicCommandPreview(arguments: step.arguments(targets: [plan.items(for: [step]).first?.target ?? "<name>"]))
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.reclaimSheet)
        .task { runtimeManaged = (try? await appState.runtimeService.listRuntimeManagedContainers()) ?? [] }
    }

    private func stepRow(_ step: ReclaimStep, _ title: String, _ names: [String], plan: ReclaimPlan) -> some View {
        let enabled = !names.isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { enabled && !skipped.contains(step) },
                                 set: { if $0 { skipped.remove(step) } else { skipped.insert(step) } })) {
                HStack {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text("\(names.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(NordicTheme.secondaryText)
                }
            }
            .disabled(!enabled || isRunning)
            .accessibilityIdentifier(AccessibilityID.reclaimStep(step.category.lowercased()))
            if enabled {
                Text(names.prefix(6).joined(separator: ", ") + (names.count > 6 ? " and \(names.count - 6) more" : ""))
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
                    .lineLimit(2)
                    .padding(.leading, 20)
            }
        }
    }

    @ViewBuilder
    private func resultView(_ result: AppState.ReclaimOutcome) -> some View {
        NordicFormSection(title: "Result") {
            Text("Deleted \(result.removed.count) item(s).")
                .font(.system(size: 12.5, weight: .semibold))
                .accessibilityIdentifier(AccessibilityID.reclaimFreed)
            if !result.skipped.isEmpty {
                Text("Skipped \(result.skipped.count), no longer unused or not re-checkable: " + result.skipped.map(\.label).joined(separator: ", "))
                    .font(.system(size: 11.5)).foregroundStyle(NordicTheme.statusAmber)
            }
            ForEach(Array(result.failed.enumerated()), id: \.offset) { _, f in
                Label("\(f.item.label): \(f.reason)", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5)).foregroundStyle(NordicTheme.statusAmber)
            }
        }
        NordicFormSection(title: "Disk used by the runtime (`container system df`)") {
            if let before = result.before, let after = result.after {
                usageRow("Images", before.images.sizeInBytes, after.images.sizeInBytes)
                usageRow("Containers", before.containers.sizeInBytes, after.containers.sizeInBytes)
                usageRow("Volumes", before.volumes.sizeInBytes, after.volumes.sizeInBytes)
                Divider().overlay(NordicTheme.borderSubtle)
                usageRow("Total", before.totalBytes, after.totalBytes)
                let freed = before.totalBytes > after.totalBytes ? before.totalBytes - after.totalBytes : 0
                Text("Freed \(NordicFormat.bytes(fromByteCount: Int64(freed), countStyle: .file)).")
                    .font(.system(size: 12.5, weight: .semibold))
            } else {
                Text("Disk usage is not available: the runtime did not report it.")
                    .font(.system(size: 12)).foregroundStyle(NordicTheme.secondaryText)
            }
        }
    }

    private func usageRow(_ label: String, _ before: UInt64, _ after: UInt64) -> some View {
        HStack {
            Text(label).font(.system(size: 12.5))
            Spacer()
            Text("\(NordicFormat.bytes(fromByteCount: Int64(before), countStyle: .file))  →  \(NordicFormat.bytes(fromByteCount: Int64(after), countStyle: .file))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(NordicTheme.secondaryText)
        }
    }
}
