import SwiftUI
import AppKit

/// What the Inspect sheet shows.
public struct InspectTarget: Identifiable, Equatable, Sendable {
    public let kind: InspectKind
    public let resourceID: String
    public var id: String { "\(kind.title):\(resourceID)" }
    public init(kind: InspectKind, resourceID: String) {
        self.kind = kind
        self.resourceID = resourceID
    }
}

/// The runtime's own `inspect` JSON for a container, network, volume or image: monospaced,
/// selectable, with a Copy button.
struct InspectSheet: View {
    @ObservedObject var appState: AppState
    let target: InspectTarget
    let onClose: () -> Void

    @State private var text: String?
    @State private var failure: String?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: NordicTheme.Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Inspect \(target.kind.title.lowercased())")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NordicTheme.primaryText)
                    Text(target.resourceID)
                        .font(NordicTheme.monoFontSmall)
                        .foregroundStyle(NordicTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button {
                    guard let text else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(text == nil)
                .accessibilityIdentifier(AccessibilityID.inspectCopyButton)
                Button("Close", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.inspectCloseButton)
            }
            .padding(NordicTheme.Spacing.l)
            Divider().overlay(NordicTheme.borderSubtle)

            Group {
                if let text {
                    ScrollView([.vertical, .horizontal]) {
                        Text(text)
                            .font(NordicTheme.monoFontSmall)
                            .foregroundStyle(NordicTheme.primaryText)
                            .textSelection(.enabled)
                            .padding(NordicTheme.Spacing.l)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityIdentifier(AccessibilityID.inspectText)
                } else if let failure {
                    Text(failure)
                        .font(.system(size: 12))
                        .foregroundStyle(NordicTheme.statusAmber)
                        .padding(NordicTheme.Spacing.l)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: 640, height: 560)
        .nordicPageBackground()
        .accessibilityIdentifier(AccessibilityID.inspectSheet)
        .task(id: target.id) {
            do {
                text = try await appState.runtimeService.inspectRaw(kind: target.kind, id: target.resourceID)
            } catch let error as LadaError {
                failure = error.explanation
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// "Save as Image…" (`container commit`): names the new image and shows the command.
struct SaveAsImageSheet: View {
    @ObservedObject var appState: AppState
    let containerID: String
    let onClose: () -> Void

    @State private var reference: String

    init(appState: AppState, containerID: String, onClose: @escaping () -> Void) {
        self.appState = appState
        self.containerID = containerID
        self.onClose = onClose
        _reference = State(initialValue: "local/\(containerID):snapshot")
    }

    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var problem: String? {
        if let message = ValidationUtils.validateImageReference(trimmed) { return message }
        if appState.images.contains(where: { $0.fullReference == trimmed }) {
            return "An image called \(trimmed) already exists; saving would replace it."
        }
        if case .unsupported(let reason) = appState.capabilities.containerCommit { return reason }
        return nil
    }

    var body: some View {
        NordicSheet(
            icon: .images,
            title: "Save as Image",
            subtitle: "Saves the files of \(containerID) as a new image you can run or push. Running processes aren't part of it.",
            primaryTitle: "Save Image",
            problem: problem,
            width: 520,
            onCancel: onClose,
            onPrimary: {
                let id = containerID
                let target = trimmed
                onClose()
                Task { await appState.commitContainer(id: id, reference: target) }
            }
        ) {
            NordicFormField(title: "Image name", hint: "Like local/my-app:snapshot. Without a tag, the runtime uses latest.",
                            info: "The name and tag the new image gets in your local image list.") {
                TextField("local/my-app:snapshot", text: $reference)
                    .textFieldStyle(.roundedBorder)
                    .font(NordicTheme.monoFontRegular)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier(AccessibilityID.saveAsImageReference)
            }
            NordicCommandPreview(arguments: ContainerCommit.cliArguments(id: containerID, reference: trimmed.isEmpty ? "<name>" : trimmed))
        }
        .accessibilityIdentifier(AccessibilityID.saveAsImageSheet)
    }
}

/// The Kill submenu: TERM is the default, the other signals follow, and KILL is a separate
/// destructive item.
struct KillSignalMenuItems: View {
    let onSend: (KillSignal) -> Void

    var body: some View {
        Button("Send \(KillSignal.menuDefault.rawValue): \(KillSignal.menuDefault.explanation)") { onSend(.menuDefault) }
            .accessibilityIdentifier(AccessibilityID.killSignal(.menuDefault))
        ForEach(KillSignal.others) { signal in
            Button("Send \(signal.rawValue): \(signal.explanation)") { onSend(signal) }
                .accessibilityIdentifier(AccessibilityID.killSignal(signal))
        }
        Divider()
        Button("Kill (\(KillSignal.destructive.rawValue)): \(KillSignal.destructive.explanation)", role: .destructive) { onSend(.destructive) }
            .accessibilityIdentifier(AccessibilityID.killSignal(.destructive))
    }
}
