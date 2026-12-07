import SwiftUI
import AppKit

/// Settings → Resources & DNS: the local DNS domains (`container system dns list`), Create and
/// Delete (run with sudo in Terminal.app) and the default domain (`[dns] domain` in config.toml).
struct DNSDomainsCard: View {
    @ObservedObject var appState: AppState
    @State private var pendingDelete: String?

    private var defaultDomain: String? {
        let domain = appState.systemProperties.dns.domain ?? ""
        return domain.isEmpty ? nil : domain
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NordicSectionHeader(
                    "DNS Domains",
                    info: "Local DNS domains let containers be reached by name, such as db.test, from this Mac and from other containers. Creating or deleting one needs your Mac password: Låda opens Terminal, which runs the command with sudo. The default domain is added to single-word names such as db; it lives in [dns] domain of \(configPathForDisplay). Låda uses XDG_CONFIG_HOME only when it is set for Låda itself; a value set only in your shell profile doesn't reach an app opened from the Dock."
                )
                Spacer()
                Button {
                    appState.presentCreateDNSDomain()
                } label: {
                    Label("Create…", systemImage: "plus")
                }
                .controlSize(.small)
                .disabled(appState.dnsChangeInFlight != nil)
                .accessibilityIdentifier(AccessibilityID.dnsDomainCreateButton)
            }

            if appState.dnsDomains.isEmpty {
                Text("No local DNS domains. Create one (for example test) so containers are reachable as name.test.")
                    .font(.system(size: 12))
                    .foregroundStyle(NordicTheme.secondaryText)
            } else {
                ForEach(appState.dnsDomains, id: \.self) { domain in
                    row(domain)
                }
            }

            if let defaultDomain, !appState.dnsDomains.contains(defaultDomain) {
                Label("The default domain '\(defaultDomain)' isn't a local DNS domain on this Mac, so this Mac can't resolve its names. Create it, or clear the default.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NordicTheme.statusAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Text(verbatim: "Default: \(defaultDomain ?? "none")")
                    .font(NordicTheme.monoFontSmall)
                    .foregroundStyle(NordicTheme.secondaryText)
                if defaultDomain != nil {
                    Button("Clear Default") { appState.setDefaultDNSDomain(nil) }
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityID.dnsDomainClearDefault)
                }
                Spacer()
            }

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
                            // Only the restart's own failure keeps the note up.
                            if appState.activeError == nil || appState.activeError?.id == errorBefore {
                                appState.dnsDefaultNeedsRestart = false
                            }
                        }
                    }
                    .controlSize(.small)
                    .help("container system stop, then container system start. Running containers stop.")
                    .accessibilityIdentifier(AccessibilityID.dnsRestartServices)
                }
            }
        }
        .padding(14)
        .nordicSurface()
        .accessibilityIdentifier(AccessibilityID.dnsDomainsCard)
        .confirmationDialog(
            "Delete DNS domain '\(pendingDelete ?? "")'?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete in Terminal", role: .destructive) {
                guard let name = pendingDelete else { return }
                pendingDelete = nil
                Task { await appState.deleteDNSDomain(named: name) }
            }
            .accessibilityIdentifier(AccessibilityID.dnsDomainConfirmDelete)
        } message: {
            Text("Terminal opens and asks for your Mac password. Containers stop resolving names under this domain from this Mac.")
        }
    }

    private var configPathForDisplay: String {
        appState.containerConfigURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func row(_ domain: String) -> some View {
        HStack(spacing: 10) {
            Text(domain)
                .font(NordicTheme.monoFontSmall)
                .foregroundStyle(NordicTheme.primaryText)
                .textSelection(.enabled)
            if domain == defaultDomain {
                NordicStatusBadge(label: "Default", tone: .positive)
            }
            if appState.dnsChangeInFlight == domain {
                ProgressView().controlSize(.small)
                Text("Waiting for Terminal…")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            Spacer()
            if domain != defaultDomain {
                Button("Make Default") { appState.setDefaultDNSDomain(domain) }
                    .controlSize(.small)
                    .accessibilityIdentifier(AccessibilityID.dnsDomainMakeDefault(domain))
            }
            Button(role: .destructive) {
                pendingDelete = domain
            } label: {
                Text("Delete")
            }
            .controlSize(.small)
            .disabled(appState.dnsChangeInFlight != nil)
            .accessibilityIdentifier(AccessibilityID.dnsDomainDelete(domain))
        }
    }
}

/// Create a local DNS domain: `sudo container system dns create <name>` in Terminal.app.
struct CreateDNSDomainSheet: View {
    @ObservedObject var appState: AppState
    @State private var name: String
    @State private var makeDefault: Bool
    let onClose: () -> Void

    init(appState: AppState, suggested: String, onClose: @escaping () -> Void) {
        self.appState = appState
        self.onClose = onClose
        _name = State(initialValue: suggested)
        // Offer to make it the default only when no default is set yet.
        _makeDefault = State(initialValue: (appState.systemProperties.dns.domain ?? "").isEmpty)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    private var problem: String? {
        if trimmed.isEmpty { return "Enter a domain name, for example test." }
        if !ValidationUtils.isValidDNSDomainName(trimmed) {
            return "Use lowercase letters, digits and hyphens, with dots between parts (no spaces, no leading dot)."
        }
        if appState.dnsDomains.contains(trimmed) { return "'\(trimmed)' already exists." }
        return nil
    }

    var body: some View {
        NordicSheet(
            icon: .networks,
            title: "Create DNS Domain",
            subtitle: "Containers become reachable from this Mac as name.domain.",
            primaryTitle: "Open in Terminal",
            problem: problem,
            width: 520,
            onCancel: onClose,
            onPrimary: create
        ) {
            NordicFormField(
                title: "Domain name",
                hint: "A short name such as test or lada.local. Avoid real top-level domains such as .com.",
                info: "macOS sends lookups for names under this domain to the container runtime's DNS service."
            ) {
                TextField("test", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(NordicTheme.monoFontSmall)
                    .accessibilityIdentifier(AccessibilityID.dnsCreateName)
            }
            NordicFormField(
                title: "Default domain",
                hint: "Written to [dns] domain in \(appState.containerConfigURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")). Restart the runtime services afterwards to apply it."
            ) {
                Toggle("Make it the default domain, so single-word names such as db work", isOn: $makeDefault)
                    .accessibilityIdentifier(AccessibilityID.dnsCreateMakeDefault)
            }
            Text("This needs administrator rights. Låda opens Terminal, which runs the command below with sudo: type your Mac password there. Låda then checks the domain list every 2 seconds for up to 90 seconds.")
                .font(.system(size: 11.5))
                .foregroundStyle(NordicTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            NordicCommandPreview(arguments: DNSDomainCommand.createArguments(trimmed) ?? ["system", "dns", "create", "<domain>"], withSudoInTerminal: true)
        }
        .accessibilityIdentifier(AccessibilityID.dnsCreateSheet)
    }

    private func create() {
        guard problem == nil else { return }
        let domain = trimmed
        let setDefault = makeDefault
        onClose()
        Task {
            let created = await appState.createDNSDomain(named: domain)
            if created && setDefault {
                appState.setDefaultDNSDomain(domain)
            }
        }
    }
}

/// Identifiable wrapper so the Create sheet can be driven by `AppState.dnsDomainCreateDraft`.
struct DNSDomainDraft: Identifiable {
    let name: String
    var id: String { "dns-create" }
}
