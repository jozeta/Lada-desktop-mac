import SwiftUI

/// The wizard's Quick Install fields (System step): a switch, then a username, a password and the
/// profile. Greyed out with the reason when the chosen image can't set itself up.
struct VMQuickInstallFields: View {
    @Binding var draft: QuickInstallDraft
    let support: QuickInstallSupport
    let profiles: [QuickInstallProfile]
    let defaultProfileID: UUID?
    /// Where this Mac's language or keyboard falls back to en_US.UTF-8 / us, and why.
    var notes: [String] = []

    private var supported: Bool { support.type != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: NordicTheme.Spacing.s) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick Install").font(.system(size: 12.5, weight: .semibold))
                    Text(supported
                         ? "Enter a username and password; the rest comes from a Quick Install profile (Settings → Quick Install). Låda's SSH key and the SSH server are set up too."
                         : (support.reason ?? "Not available for this image."))
                        .font(.system(size: 11))
                        .foregroundStyle(NordicTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("Quick Install", isOn: Binding(get: { supported && draft.enabled }, set: { draft.enabled = $0 }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!supported)
                    .accessibilityIdentifier(AccessibilityID.vmCreateQuickInstall)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .opacity(supported ? 1 : 0.6)

            if supported && draft.enabled {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Username").font(.system(size: 12))
                        TextField("zeta", text: $draft.username)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                            .accessibilityIdentifier(AccessibilityID.vmCreateQuickInstallUsername)
                    }
                    GridRow {
                        Text("Password").font(.system(size: 12))
                        SecureField("At least 8 characters", text: $draft.password)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                            .accessibilityIdentifier(AccessibilityID.vmCreateQuickInstallPassword)
                    }
                    GridRow {
                        Text("Confirm").font(.system(size: 12))
                        SecureField("Password again", text: $draft.confirm)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                            .accessibilityIdentifier(AccessibilityID.vmCreateQuickInstallConfirm)
                    }
                    GridRow {
                        Text("Profile").font(.system(size: 12))
                        Picker("Profile", selection: Binding(get: { draft.profileID ?? defaultProfileID }, set: { draft.profileID = $0 })) {
                            ForEach(profiles) { profile in
                                Text(profile.id == defaultProfileID ? "\(profile.name) (default)" : profile.name).tag(Optional(profile.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 300)
                        .accessibilityIdentifier(AccessibilityID.vmCreateQuickInstallProfile)
                    }
                }
                VMFieldNote(text: "The password is stored only as a SHA-512 crypt hash, on a volume in the VM's folder that is deleted when the installation finishes.",
                            tone: .info)
                if let note = support.note { VMFieldNote(text: note, tone: .info) }
                ForEach(notes, id: \.self) { VMFieldNote(text: $0, tone: .info) }
            }
        }
    }
}
