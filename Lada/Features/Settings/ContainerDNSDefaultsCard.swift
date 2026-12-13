import SwiftUI

/// Settings → System & Runtime: default DNS for containers (`[container.dns]` in config.toml,
/// container 1.7.1 or newer).
struct ContainerDNSDefaultsCard: View {
    @ObservedObject var appState: AppState
    @State private var nameservers = ""
    @State private var searchDomains = ""
    @State private var options = ""
    @State private var saved = ContainerDNSDefaults()
    @State private var loaded = false

    private var draft: ContainerDNSDefaults {
        ContainerDNSDefaults(nameservers: ContainerDNSDefaults.list(from: nameservers),
                             searchDomains: ContainerDNSDefaults.list(from: searchDomains),
                             options: ContainerDNSDefaults.list(from: options))
    }

    private var unsupportedReason: String? {
        if case .unsupported(let reason) = appState.capabilities.defaultContainerDNS { return reason }
        return nil
    }

    private var configPathForDisplay: String {
        appState.containerConfigURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NordicSectionHeader(
                "Default DNS for Containers",
                info: "The nameservers, search domains and resolver options containers get when they are created without --dns, --dns-search or --dns-option (container run, container build and the builder). Saved in [container.dns] of \(configPathForDisplay); the domain key there is left as it is. A container's own DNS flags win."
            )
            if let unsupportedReason {
                Label(unsupportedReason, systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AccessibilityID.containerDNSUnsupported)
            }
            Group {
                field("Nameservers", text: $nameservers, prompt: "1.1.1.1, 2606:4700:4700::1111",
                      hint: "IPv4 or IPv6 addresses, separated by commas or spaces.",
                      id: AccessibilityID.containerDNSNameservers)
                field("Search Domains", text: $searchDomains, prompt: "corp.example.com",
                      hint: "Domains tried for short names, such as db → db.corp.example.com.",
                      id: AccessibilityID.containerDNSSearch)
                field("Options", text: $options, prompt: "ndots:2 timeout:1",
                      hint: "Resolver options: a name such as rotate, or name:value such as ndots:2.",
                      id: AccessibilityID.containerDNSOptions)

                VStack(alignment: .leading, spacing: 6) {
                    Text("CONFIG.TOML")
                        .font(NordicTheme.sectionHeaderFont)
                        .tracking(0.6)
                        .foregroundStyle(NordicTheme.secondaryText)
                    Text(ContainerConfigFile.containerDNSSnippet(draft))
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.primaryText)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .nordicChip()
                        .accessibilityIdentifier(AccessibilityID.containerDNSPreview)
                }

                if let problem = draft.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NordicTheme.statusRed)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Text("Applies to containers created after the container services restart. Running containers keep their DNS.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Revert") { show(saved) }
                        .disabled(draft == saved)
                        .accessibilityIdentifier(AccessibilityID.containerDNSRevert)
                    Button("Save") {
                        if appState.saveContainerDNSDefaults(draft) { saved = draft }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft == saved || draft.problem != nil)
                    .accessibilityIdentifier(AccessibilityID.containerDNSSave)
                }
                .controlSize(.small)

                if appState.dnsDefaultNeedsRestart {
                    HStack(spacing: 10) {
                        Label("Saved to \(configPathForDisplay). The container services read it when they start.", systemImage: "info.circle")
                            .font(.system(size: 11.5))
                            .foregroundStyle(NordicTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Restart Runtime Services") {
                            Task {
                                let errorBefore = appState.activeError?.id
                                await appState.restartContainerServices()
                                if appState.activeError == nil || appState.activeError?.id == errorBefore {
                                    appState.dnsDefaultNeedsRestart = false
                                }
                            }
                        }
                        .controlSize(.small)
                        .help("container system stop, then container system start. Running containers stop.")
                        .accessibilityIdentifier(AccessibilityID.containerDNSRestart)
                    }
                }
            }
            .disabled(unsupportedReason != nil)
            .opacity(unsupportedReason != nil ? 0.5 : 1)
        }
        .padding(14)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.containerDNSCard)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            saved = appState.loadContainerDNSDefaults()
            show(saved)
        }
    }

    private func show(_ defaults: ContainerDNSDefaults) {
        nameservers = defaults.nameservers.joined(separator: ", ")
        searchDomains = defaults.searchDomains.joined(separator: ", ")
        options = defaults.options.joined(separator: " ")
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, hint: String, id: String) -> some View {
        NordicFormField(title: title, hint: hint) {
            TextField(title, text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .font(NordicTheme.monoFontSmall)
                .labelsHidden()
                .accessibilityIdentifier(id)
        }
    }
}
