import SwiftUI
@preconcurrency import Virtualization

/// "This Mac": the chip, macOS, the runtime and what Apple's Virtualization framework allows here,
/// with a plain-words reason for every feature that isn't available. Used in Settings and at the
/// top of the Virtual Machines section.
struct ThisMacCard: View {
    @ObservedObject var appState: AppState
    /// Compact: one summary line plus only the unavailable features.
    var compact = false
    @State private var installingRosetta = false
    @State private var rosettaError: String?

    var body: some View {
        Group {
            if let caps = appState.hostCapabilities {
                content(caps)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.thisMacCard)
        .onAppear { appState.refreshHostCapabilities() }
    }

    @ViewBuilder
    private func content(_ caps: HostCapabilities) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer")
                    .foregroundStyle(NordicTheme.accent(for: appState.preferences.accentThemeChoice))
                Text("This Mac").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(verbatim: "\(caps.chip) · \(caps.cpuText) · \(caps.memoryText) · \(caps.macOSVersionText)")
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
                    .textSelection(.enabled)
            }
            if !compact {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    row("Container runtime", caps.runtimeText)
                    row("Virtual machine limits", caps.vmLimitsText)
                }
                .font(.system(size: 12))
                Divider()
            }
            let shown = compact ? caps.features.filter { !$0.isAvailable } : caps.features
            ForEach(shown) { feature in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: feature.isAvailable ? "checkmark.circle.fill" : "minus.circle")
                        .foregroundStyle(feature.isAvailable ? NordicTheme.statusGreen : NordicTheme.statusAmber)
                        .accessibilityLabel(feature.isAvailable ? "Available" : "Not available")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(feature.title).font(.system(size: 12, weight: .semibold))
                        Text(feature.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(NordicTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if feature.id == "rosetta" && caps.rosetta == .notInstalled {
                        Button(installingRosetta ? "Installing…" : "Install Rosetta") { installRosetta() }
                            .controlSize(.small)
                            .disabled(installingRosetta)
                            .accessibilityIdentifier(AccessibilityID.thisMacInstallRosetta)
                    }
                }
            }
            if let rosettaError {
                Text(rosettaError).font(.system(size: 11)).foregroundStyle(NordicTheme.statusRed)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(NordicTheme.secondaryText)
            Text(value).font(NordicTheme.monoFontSmall).textSelection(.enabled)
        }
    }

    /// Apple's own installer (it asks the user to accept the licence); no shell involved.
    private func installRosetta() {
        installingRosetta = true
        rosettaError = nil
        Task {
            do {
                try await VZLinuxRosettaDirectoryShare.installRosetta()
            } catch {
                rosettaError = "Rosetta wasn't installed: \(error.localizedDescription)"
            }
            installingRosetta = false
            appState.refreshHostCapabilities()
        }
    }
}
