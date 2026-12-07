import SwiftUI

/// The "Advanced" disclosure of the Dockerfile editor's build: build args, target stage, cache and
/// pull behaviour, labels, secrets, SSH forwarding and the output type. Nothing here is filled in
/// by default; an untouched disclosure builds exactly as before.
struct BuildAdvancedOptionsView: View {
    @Binding var options: BuildAdvancedOptions
    /// Stage names from the Dockerfile's `FROM … AS name` lines.
    let stages: [String]

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: NordicTheme.Spacing.m) {
                NordicKeyValueEditor(title: "Build arguments", keyPlaceholder: "ARG", valuePlaceholder: "value", entries: $options.buildArgs)
                    .accessibilityIdentifier(AccessibilityID.buildArgsEditor)

                NordicFormField(title: "Target stage", hint: stages.isEmpty ? "This Dockerfile has no named stages; the last stage is built." : nil) {
                    Picker("Target stage", selection: $options.targetStage) {
                        Text("Last stage (default)").tag("")
                        ForEach(stages, id: \.self) { Text($0).tag($0) }
                        // A stage that was removed from the Dockerfile stays visible until changed.
                        if !options.targetStage.isEmpty, !stages.contains(options.targetStage) {
                            Text("\(options.targetStage) (not in this Dockerfile)").tag(options.targetStage)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier(AccessibilityID.buildTargetStage)
                }

                Toggle("Don't use the build cache (--no-cache)", isOn: $options.noCache)
                    .accessibilityIdentifier(AccessibilityID.buildNoCache)
                Toggle("Pull newer base images (--pull)", isOn: $options.pullLatest)
                    .accessibilityIdentifier(AccessibilityID.buildPull)
                Toggle("Forward the SSH agent (--ssh default)", isOn: $options.forwardSSH)
                    .accessibilityIdentifier(AccessibilityID.buildSSH)

                NordicKeyValueEditor(title: "Labels", keyPlaceholder: "label", valuePlaceholder: "value", entries: $options.labels)
                    .accessibilityIdentifier(AccessibilityID.buildLabelsEditor)

                secretsEditor

                NordicFormField(title: "Output",
                                hint: "Optional, e.g. type=tar,dest=/path/out.tar. Leave empty to keep the image in the local store; a custom output may leave nothing to run afterwards.") {
                    TextField("default (local image store)", text: $options.outputSpec)
                        .textFieldStyle(.roundedBorder)
                        .font(NordicTheme.monoFontSmall)
                        .accessibilityIdentifier(AccessibilityID.buildOutput)
                }
            }
            .controlSize(.small)
            .padding(.top, NordicTheme.Spacing.s)
        } label: {
            HStack(spacing: 6) {
                Text("Advanced build options")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                if !options.isDefault {
                    Text("customised")
                        .font(.system(size: 10))
                        .foregroundStyle(NordicTheme.secondaryText)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.buildAdvanced)
    }

    private var secretsEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Secrets")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                NordicInfoTip("Build secrets are mounted for a RUN step with --mount=type=secret,id=… and never stored in the image. Name a file on this Mac, or an environment variable of Låda's process.", title: "Secrets")
                Spacer()
                Button { options.secrets.append(BuildSecretSpec()) } label: { Label("Add", systemImage: "plus") }
                    .accessibilityIdentifier(AccessibilityID.buildSecretAdd)
            }
            ForEach($options.secrets) { $secret in
                HStack(spacing: 6) {
                    TextField("id", text: $secret.secretID)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .accessibilityIdentifier(AccessibilityID.buildSecretID)
                    Picker("Source", selection: $secret.sourceType) {
                        Text("File").tag(BuildSecretSpec.SourceType.file)
                        Text("Env").tag(BuildSecretSpec.SourceType.environmentVariable)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier(AccessibilityID.buildSecretSource)
                    TextField(secret.sourceType == .file ? "/path/to/file" : "VARIABLE", text: $secret.sourceValue)
                        .textFieldStyle(.roundedBorder)
                        .font(NordicTheme.monoFontSmall)
                        .accessibilityIdentifier(AccessibilityID.buildSecretValue)
                    Button(role: .destructive) {
                        options.secrets.removeAll { $0.id == secret.id }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this secret")
                    .accessibilityIdentifier(AccessibilityID.buildSecretRemove)
                }
            }
        }
    }
}
