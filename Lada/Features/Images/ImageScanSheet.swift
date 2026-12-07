import SwiftUI

/// Scans one image with Trivy and shows the findings: severity chips, a filterable table and the
/// version that fixes each one.
struct ImageScanSheet: View {
    @ObservedObject var appState: AppState
    let image: ImageModel
    let onClose: () -> Void

    private enum Stage: Equatable {
        case idle
        case running(ImageScanPhase)
        case done
        case failed(String)
    }

    @State private var stage: Stage = .idle
    @State private var report: TrivyReport?
    @State private var enabledSeverities = Set(TrivySeverity.allCases)
    @State private var filterText = ""
    @State private var scanTask: Task<Void, Never>?

    private var scanner: String { appState.preferences.scannerImageReference.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var offline: Bool { appState.preferences.scannerOffline }
    private var isRunning: Bool { if case .running = stage { return true } else { return false } }

    private var problem: String? {
        if isRunning { return "A scan is running." }
        return ImageScanCommands.validate(scanner: scanner)
    }

    var body: some View {
        NordicSheet(
            icon: .images,
            title: "Scan for Vulnerabilities",
            subtitle: "Checks \(image.fullReference) for known security problems with Trivy.",
            primaryTitle: report == nil ? "Scan" : "Scan Again",
            problem: problem,
            width: 760,
            onCancel: close,
            onPrimary: start
        ) {
            if !appState.preferences.vulnerabilityScanningEnabled {
                Text("Vulnerability scanning is off. Turn it on in Settings → Advanced.")
                    .foregroundStyle(NordicTheme.secondaryText)
            }
            statusView
            if let report { results(report) }
            NordicCommandPreview(arguments: ImageScanCommands.saveArguments(reference: image.fullReference, tarPath: "<temp>/image.tar"))
            NordicCommandPreview(arguments: ImageScanCommands.scanArguments(containerName: "lada-scan-…", scanDirectory: "<temp>", scanner: scanner, offline: offline))
        }
        .accessibilityIdentifier(AccessibilityID.imageScanSheet)
        .onDisappear { scanTask?.cancel() }
    }

    private func close() {
        scanTask?.cancel()
        onClose()
    }

    private func start() {
        report = nil
        stage = .running(.saving)
        let reference = image.fullReference
        let scanner = scanner
        let offline = offline
        let service = appState.runtimeService
        scanTask = Task {
            do {
                let json = try await service.scanImage(reference: reference, scanner: scanner, offline: offline) { phase in
                    Task { @MainActor in
                        if case .running = stage { stage = .running(phase) }
                    }
                }
                let parsed = try TrivyReport.parse(json: json)
                report = parsed
                stage = .done
            } catch is CancellationError {
                stage = .idle
            } catch {
                stage = .failed((error as? LadaError)?.explanation ?? error.localizedDescription)
            }
        }
    }

    @ViewBuilder private var statusView: some View {
        switch stage {
        case .idle:
            Text(offline
                 ? "Offline: the scan uses the database already downloaded. The scanner image is pulled the first time if it isn't on this Mac."
                 : "The first scan pulls the scanner image and its vulnerability database from the internet. Large images take a while to save.")
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.secondaryText)
        case .running(let phase):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(phase.label).font(.system(size: 12.5))
            }
            .accessibilityIdentifier(AccessibilityID.imageScanProgress)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon")
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.statusRed)
                .textSelection(.enabled)
        case .done:
            EmptyView()
        }
    }

    @ViewBuilder private func results(_ report: TrivyReport) -> some View {
        HStack(spacing: 8) {
            ForEach(TrivySeverity.allCases) { severity in
                chip(severity, count: report.count(for: severity))
            }
        }
        if report.findings.isEmpty {
            Text("No known vulnerabilities found.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NordicTheme.statusGreen)
        } else {
            TextField("Filter by CVE, package or text", text: $filterText)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(AccessibilityID.imageScanFilter)
            let rows = report.filtered(severities: enabledSeverities, text: filterText)
            Text("\(rows.count) of \(report.findings.count) findings")
                .font(.system(size: 11.5))
                .foregroundStyle(NordicTheme.secondaryText)
            Table(rows) {
                TableColumn("Severity") { finding in
                    NordicStatusBadge(label: finding.severity.displayName, tone: tone(finding.severity), showDot: false)
                }
                .width(80)
                TableColumn("CVE") { finding in
                    Text(finding.vulnerabilityID).font(NordicTheme.monoFontSmall).textSelection(.enabled)
                }
                .width(min: 110, ideal: 130)
                TableColumn("Package") { finding in
                    Text(finding.packageName).font(NordicTheme.monoFontSmall)
                }
                .width(min: 90, ideal: 110)
                TableColumn("Installed") { finding in
                    Text(finding.installedVersion).font(NordicTheme.monoFontSmall)
                }
                .width(min: 70, ideal: 90)
                TableColumn("Fixed in") { finding in
                    if let fixed = finding.fixedVersion {
                        Text(fixed)
                            .font(NordicTheme.monoFontSmall.weight(.semibold))
                            .foregroundStyle(NordicTheme.statusGreen)
                    } else {
                        Text("No fix yet").font(.system(size: 11)).foregroundStyle(NordicTheme.secondaryText)
                    }
                }
                .width(min: 80, ideal: 100)
                TableColumn("Title") { finding in
                    Text(finding.title).font(.system(size: 11.5)).lineLimit(2).help(finding.title)
                }
            }
            .nordicTransparentTable()
            .frame(minHeight: 240)
            .accessibilityIdentifier(AccessibilityID.imageScanTable)
        }
    }

    private func chip(_ severity: TrivySeverity, count: Int) -> some View {
        let on = enabledSeverities.contains(severity)
        return Button {
            if on { enabledSeverities.remove(severity) } else { enabledSeverities.insert(severity) }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(color(severity)).frame(width: 8, height: 8)
                Text("\(severity.displayName) \(count)").font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .nordicChip()
            .opacity(on ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(severity.displayName): \(count)")
        .accessibilityValue(on ? "shown" : "hidden")
        .accessibilityIdentifier(AccessibilityID.imageScanChip(severity.rawValue))
    }

    private func tone(_ severity: TrivySeverity) -> OperationalBadgeTone {
        switch severity {
        case .critical, .high: return .critical
        case .medium: return .warning
        case .low, .unknown: return .neutral
        }
    }

    private func color(_ severity: TrivySeverity) -> Color {
        switch severity {
        case .critical, .high: return NordicTheme.statusRed
        case .medium: return NordicTheme.statusAmber
        case .low, .unknown: return NordicTheme.secondaryText
        }
    }
}
