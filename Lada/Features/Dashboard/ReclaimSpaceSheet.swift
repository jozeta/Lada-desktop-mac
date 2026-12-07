import SwiftUI

/// Reclaim Space: shows what the prunes would remove (worked out locally, because the runtime has
/// no dry run), lets you choose the kinds, runs them and shows `system df` before and after.
struct ReclaimSpaceSheet: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @State private var allUnusedImages = false
    @State private var skipped: Set<ReclaimStep> = []
    @State private var isRunning = false
    @State private var result: (before: DiskUsageSummary, after: DiskUsageSummary)?

    private var plan: ReclaimPlan { appState.reclaimPlan(includeAllUnusedImages: allUnusedImages) }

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
            onCancel: onClose,
            onPrimary: {
                if result != nil { onClose(); return }
                guard !isRunning else { return }
                isRunning = true
                Task {
                    result = await appState.reclaimSpace(steps, allUnusedImages: allUnusedImages)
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
                Text("Everything is removed for good. A stopped container still holds its image, volumes and networks, so those are kept this time; run Reclaim space again afterwards to free them too.")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if !steps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(ReclaimStep.allCases.filter { steps.contains($0) }, id: \.self) { step in
                            NordicCommandPreview(arguments: step.arguments(allUnusedImages: allUnusedImages))
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.reclaimSheet)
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
    private func resultView(_ result: (before: DiskUsageSummary, after: DiskUsageSummary)) -> some View {
        let freed = result.before.totalBytes > result.after.totalBytes ? result.before.totalBytes - result.after.totalBytes : 0
        NordicFormSection(title: "Disk used by the runtime (`container system df`)") {
            usageRow("Images", result.before.images.sizeInBytes, result.after.images.sizeInBytes)
            usageRow("Containers", result.before.containers.sizeInBytes, result.after.containers.sizeInBytes)
            usageRow("Volumes", result.before.volumes.sizeInBytes, result.after.volumes.sizeInBytes)
            Divider().overlay(NordicTheme.borderSubtle)
            usageRow("Total", result.before.totalBytes, result.after.totalBytes)
            Text("Freed \(NordicFormat.bytes(fromByteCount: Int64(freed), countStyle: .file)).")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(NordicTheme.primaryText)
                .accessibilityIdentifier(AccessibilityID.reclaimFreed)
        }
        if let error = appState.activeError {
            Label(error.explanation, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11.5))
                .foregroundStyle(NordicTheme.statusAmber)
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
