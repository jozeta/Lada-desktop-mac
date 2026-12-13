import SwiftUI

/// Shown after Låda changed config.toml (DNS Domains, Default DNS for Containers): the runtime
/// reads it only when its services start, so this offers the restart.
struct ConfigRestartBanner: View {
    @ObservedObject var appState: AppState
    let identifier: String

    var body: some View {
        if appState.dnsDefaultNeedsRestart {
            HStack(spacing: 10) {
                Label("Saved to \(appState.containerConfigPathForDisplay). The container services read it when they start.",
                      systemImage: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Restart Runtime Services") {
                    Task {
                        let errorBefore = appState.activeError?.id
                        await appState.restartContainerServices()
                        // Only the restart's own failure keeps the note up.
                        if appState.activeError == nil || appState.activeError?.id == errorBefore {
                            appState.dnsDefaultNeedsRestart = false
                        }
                    }
                }
                .controlSize(.small)
                .help("container system stop, then container system start. Running containers stop.")
                .accessibilityIdentifier(identifier)
            }
        }
    }
}
