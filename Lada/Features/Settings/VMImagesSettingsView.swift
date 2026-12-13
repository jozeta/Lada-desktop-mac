import SwiftUI

/// Settings → VM Images: the same image library as the VM Library page, and the private VM
/// networks.
struct VMImagesSettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VMLibraryView(appState: appState, title: "VM Images")
            QuickInstallCustomImagesCard(appState: appState)
            VMNetworksCard(appState: appState)
        }
    }
}

/// Settings → VM Images → VM Networks: Låda's private VM networks with their subnet, mode and the
/// VMs set to use them; New VM Network… and Delete (refused, naming the VMs, while any VM uses it).
struct VMNetworksCard: View {
    @ObservedObject var appState: AppState
    @State private var showNew = false
    @State private var pendingDelete: VMNetwork?
    @State private var refusal: String?
    @State private var problem: String?

    private var service: any VMNetworkService { appState.vmNetworks }

    var body: some View {
        let availability = VMFormEnvironment.current(appState, excluding: nil, macAddresses: [:]).privateNetworkAvailability
        let networks = service.networks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                NordicSectionHeader(
                    "VM Networks",
                    subtitle: "Stored in ~/Library/Application Support/Lada/VMNetworks.json",
                    info: "Private networks for virtual machines (macOS 26 or later). VMs on the same network reach each other and this Mac; with internet access they also reach the internet through this Mac. Låda creates a network when the first VM on it starts.")
                Spacer()
                Button {
                    showNew = true
                } label: {
                    Label("New VM Network…", systemImage: "plus")
                }
                .controlSize(.small)
                .disabled(availability != .available)
                .accessibilityIdentifier(AccessibilityID.vmNetworksCreate)
            }

            if let reason = availability.reason {
                VMFieldNote(text: reason, tone: .info)
            }

            if networks.isEmpty {
                Text("No VM networks yet. Virtual machines use NAT until you create one and choose it in their settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(networks.enumerated()), id: \.element.id) { index, network in
                        if index > 0 { Divider().overlay(NordicTheme.borderSubtle) }
                        row(network)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.vmNetworksList)
            }

            if let problem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.statusAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.vmNetworksCard)
        .sheet(isPresented: $showNew) {
            VMNetworkEditorSheet(appState: appState) { _ in showNew = false }
        }
        .confirmationDialog("Delete “\(pendingDelete?.name ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { network in
            Button("Delete", role: .destructive) { delete(network) }
        } message: { _ in
            Text("No virtual machine uses it.")
        }
        .alert("Can't Delete This Network", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refusal ?? "")
        }
    }

    private func row(_ network: VMNetwork) -> some View {
        let usedBy = VMNetworksCardModel.usedBy(network.id, machines: appState.virtualMachines.machines)
        let active = service.activeNetworkIDs.contains(network.id)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(network.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                Text(verbatim: [network.subnet, network.gateway.map { "gateway \($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(network.modeName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(active ? NordicTheme.statusGreen : NordicTheme.primaryText)
                Text(usedBy.isEmpty ? "Not used" : "Used by \(usedBy.joined(separator: ", "))")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: 260, alignment: .trailing)
            Button("Delete", role: .destructive) { requestDelete(network) }
                .controlSize(.small)
                .accessibilityIdentifier(AccessibilityID.vmNetworksDelete)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.vmNetworksRow)
    }

    private func requestDelete(_ network: VMNetwork) {
        problem = nil
        switch VMNetworksCardModel.deletion(of: network, machines: appState.virtualMachines.machines) {
        case .inUse(let message): refusal = message
        case .confirm: pendingDelete = network
        }
    }

    private func delete(_ network: VMNetwork) {
        pendingDelete = nil
        do {
            try service.remove(id: network.id, usedBy: VMNetworksCardModel.usedBy(network.id, machines: appState.virtualMachines.machines))
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
