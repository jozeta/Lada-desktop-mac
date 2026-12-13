import Foundation

// MARK: - Local DNS domains, the default domain and failure fixes

extension AppState {
    /// `sudo container system dns create <name>` in Terminal.app, then polls `system dns list`
    /// until the domain appears (every `pollInterval` seconds, up to `timeout`). True when it did.
    @discardableResult
    public func createDNSDomain(named name: String, pollInterval: TimeInterval = 2, timeout: TimeInterval = 90) async -> Bool {
        await changeDNSDomain(create: true, name: name, pollInterval: pollInterval, timeout: timeout)
    }

    /// `sudo container system dns delete <name>` in Terminal.app, then polls until it's gone.
    @discardableResult
    public func deleteDNSDomain(named name: String, pollInterval: TimeInterval = 2, timeout: TimeInterval = 90) async -> Bool {
        await changeDNSDomain(create: false, name: name, pollInterval: pollInterval, timeout: timeout)
    }

    private func changeDNSDomain(create: Bool, name: String, pollInterval: TimeInterval, timeout: TimeInterval) async -> Bool {
        let verb = create ? "Create" : "Delete"
        let title = "\(verb) DNS Domain '\(name)'"
        guard let arguments = create ? DNSDomainCommand.createArguments(name) : DNSDomainCommand.deleteArguments(name) else {
            activeError = LadaError(
                category: .invalidConfiguration,
                explanation: "'\(name)' isn't a valid DNS domain name.",
                suggestedRemediation: "Use lowercase letters, digits and hyphens, with dots between parts, for example test or lada.local.",
                isRetryable: false
            )
            return false
        }
        let preview = "sudo " + SecretRedactor.formatCommandPreview(executable: "container", arguments: arguments)
        // One privileged change at a time: one Terminal window, one poll loop.
        guard dnsChangeInFlight == nil else {
            statusFeedbackMessage = "Finish the DNS domain change in Terminal first."
            return false
        }
        dnsChangeInFlight = name
        defer { dnsChangeInFlight = nil }

        if let mock = sandboxMock {
            await performOperation(category: "Runtime", title: title, redactedCommand: preview) {
                try mock.simulateDNSDomainChange(create: create, name: name)
                return "Mock Sandbox: DNS domain '\(name)' \(create ? "created" : "deleted")."
            }
            return dnsDomains.contains(name) == create
        }

        // Already done (a second click, or a stale sheet): nothing to run, and no script to remove
        // before Terminal has opened it.
        if let current = try? await runtimeService.listDNSDomains(), current.contains(name) == create {
            if dnsDomains != current { dnsDomains = current }
            return true
        }

        let executable = URL(fileURLWithPath: installation.executablePath ?? "/usr/local/bin/container")
        let scriptURL: URL
        do {
            scriptURL = try PrivilegedCommandScript.make(executable: executable, arguments: arguments)
        } catch {
            activeError = LadaError(
                category: .internalError,
                explanation: "Couldn't prepare the Terminal script: \(error.localizedDescription)",
                suggestedRemediation: "Run `\(preview)` in Terminal yourself.",
                isRetryable: true
            )
            return false
        }
        defer { try? FileManager.default.removeItem(at: scriptURL.deletingLastPathComponent()) }
        privilegedScriptLauncher(scriptURL)
        recordActivity(category: "Runtime", title: "\(title): waiting for Terminal",
                       detail: "Type your Mac password in the Terminal window. Låda checks `container system dns list` every \(Int(pollInterval)) s.",
                       redactedCommand: preview, outcome: .running)

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let domains = try? await runtimeService.listDNSDomains() {
                if dnsDomains != domains { dnsDomains = domains }
                if domains.contains(name) == create {
                    // A poll that read the list before the change must not put the old one back.
                    noteRuntimeChanged()
                    recordActivity(category: "Runtime", title: title,
                                   detail: "DNS domain '\(name)' \(create ? "created" : "deleted").",
                                   redactedCommand: preview, outcome: .success)
                    return true
                }
            }
            if Date() >= deadline || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            if Task.isCancelled { break }
        }
        if Task.isCancelled {
            recordActivity(category: "Runtime", title: title, detail: "Stopped waiting for Terminal.",
                           redactedCommand: preview, outcome: .warning)
            return false
        }
        recordActivity(category: "Runtime", title: title,
                       detail: "No change after \(Int(timeout)) s. If the password was refused or the Terminal window was closed, try again.",
                       redactedCommand: preview, outcome: .warning)
        return false
    }

    /// Sets (or with nil removes) `[dns] domain` in the user's `config.toml`, changing only that
    /// line. Afterwards the services need a restart (`dnsDefaultNeedsRestart`).
    @discardableResult
    public func setDefaultDNSDomain(_ name: String?) -> Bool {
        if let name, !ValidationUtils.isValidDNSDomainName(name) {
            activeError = LadaError(
                category: .invalidConfiguration,
                explanation: "'\(name)' isn't a valid DNS domain name.",
                suggestedRemediation: "Use lowercase letters, digits and hyphens, with dots between parts.",
                isRetryable: false
            )
            return false
        }
        let url = containerConfigURL
        let displayPath = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let fm = FileManager.default
        // A symlinked config.toml (dotfile managers) is edited in place at its target, keeping
        // the link and the file's permissions.
        let target = url.resolvingSymlinksInPath()
        do {
            let exists = fm.fileExists(atPath: target.path)
            let existing = exists ? try String(contentsOf: target, encoding: .utf8) : ""
            if let reason = ContainerConfigFile.unsupportedDNSLayout(in: existing) {
                activeError = LadaError(
                    category: .invalidConfiguration,
                    explanation: "Låda didn't change \(displayPath): \(reason), so an automatic edit could leave the runtime unable to read it.",
                    suggestedRemediation: ContainerConfigFile.manualInstruction(domain: name) + "\nThen restart the container services.",
                    isRetryable: false
                )
                return false
            }
            let updated = ContainerConfigFile.setDNSDomain(name, in: existing)
            if updated != existing {
                let mode = exists ? (try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int) : nil
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try updated.write(to: target, atomically: true, encoding: .utf8)
                if let mode {
                    try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
                }
            }
            dnsDefaultNeedsRestart = true
            recordActivity(category: "Runtime",
                           title: name.map { "Default DNS Domain '\($0)'" } ?? "Removed Default DNS Domain",
                           detail: "Updated [dns] domain in \(displayPath). Restart the container services to apply it.")
            return true
        } catch {
            activeError = LadaError(
                category: .permissionError,
                explanation: "Couldn't update \(displayPath): \(error.localizedDescription)",
                suggestedRemediation: ContainerConfigFile.manualInstruction(domain: name) + "\nThen restart the container services.",
                isRetryable: true
            )
            return false
        }
    }

    /// The `[container.dns]` defaults in the user's config.toml (empty when it has none or can't be read).
    public func loadContainerDNSDefaults() -> ContainerDNSDefaults {
        let target = containerConfigURL.resolvingSymlinksInPath()
        guard let toml = try? String(contentsOf: target, encoding: .utf8) else { return ContainerDNSDefaults() }
        return ContainerConfigFile.containerDNSDefaults(in: toml)
    }

    /// Writes the default DNS for containers to `[container.dns]` in config.toml, changing only
    /// its nameservers, searchDomains and options lines. Containers created after the container
    /// services restart get them (`dnsDefaultNeedsRestart`).
    @discardableResult
    public func saveContainerDNSDefaults(_ defaults: ContainerDNSDefaults) -> Bool {
        if let problem = defaults.problem {
            activeError = LadaError(category: .invalidConfiguration, explanation: problem,
                                    suggestedRemediation: "Correct the value, then save again.", isRetryable: false)
            return false
        }
        let url = containerConfigURL
        let displayPath = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let manual = "Put this in \(displayPath) by hand:\n" + ContainerConfigFile.containerDNSSnippet(defaults)
            + "\nThen restart the container services."
        let fm = FileManager.default
        let target = url.resolvingSymlinksInPath()
        do {
            let exists = fm.fileExists(atPath: target.path)
            let existing = exists ? try String(contentsOf: target, encoding: .utf8) : ""
            if let reason = ContainerConfigFile.unsupportedContainerDNSLayout(in: existing) {
                activeError = LadaError(
                    category: .invalidConfiguration,
                    explanation: "Låda didn't change \(displayPath): \(reason), so an automatic edit could leave the runtime unable to read it.",
                    suggestedRemediation: manual, isRetryable: false)
                return false
            }
            let updated = ContainerConfigFile.setContainerDNSDefaults(defaults, in: existing)
            if updated != existing {
                let mode = exists ? (try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int) : nil
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try updated.write(to: target, atomically: true, encoding: .utf8)
                if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path) }
            }
            dnsDefaultNeedsRestart = true
            recordActivity(category: "Runtime", title: "Default DNS for Containers Saved",
                           detail: (defaults.isEmpty ? "Removed the default DNS for containers" : "Updated [container.dns]")
                               + " in \(displayPath). Restart the container services; containers created afterwards use it.",
                           redactedCommand: ContainerConfigFile.containerDNSSnippet(defaults))
            return true
        } catch {
            activeError = LadaError(category: .permissionError,
                                    explanation: "Couldn't update \(displayPath): \(error.localizedDescription)",
                                    suggestedRemediation: manual, isRetryable: true)
            return false
        }
    }

    public func presentCreateDNSDomain(suggested: String = "") {
        dnsDomainCreateDraft = suggested
    }

    /// Runs a fix from `FailureExplainer`. The error it fixes is dismissed first; a fix that fails
    /// reports its own error.
    public func perform(_ fix: FixAction) async {
        activeError = nil
        switch fix {
        case .createDNSDomain(let name):
            presentCreateDNSDomain(suggested: ValidationUtils.isValidDNSDomainName(name) ? name : "")
        case .setDefaultDNSDomain(let name):
            setDefaultDNSDomain(name)
        case .startRuntime:
            await startContainerSystem()
        case .startBuilder:
            await startBuilderFromCard()
        case .pullImage(let reference):
            guard ValidationUtils.validateImageReference(reference) == nil else { return }
            let request = ImagePullRequest(reference: reference)
            await performOperation(category: "Images", title: "Pull Image \(reference)",
                                   redactedCommand: SecretRedactor.formatCommandPreview(executable: "container", arguments: request.buildCLIArguments())) {
                try await self.runtimeService.pullImage(request: request) { _ in }
                return "Pulled image '\(reference)'."
            }
        case .openSettings:
            selectedSection = .settings
        case .chooseOtherPort(let port):
            await suggestFreePort(above: port)
        }
    }

    /// Looks for the next host port above `port` that no container publishes and nothing on this
    /// Mac answers on, and says which one in the status bar.
    private func suggestFreePort(above port: Int) async {
        let published = Set(containers.flatMap { $0.configuration.publishedPorts.map { Int($0.hostPort) } })
        var candidate = port + 1
        while candidate <= min(port + 200, 65535) {
            if !published.contains(candidate) {
                let probe = await PortHealthProber.probe(port: UInt16(candidate))
                if probe.state == .unreachable {
                    statusFeedbackMessage = "Host port \(port) is taken. Port \(candidate) is free on this Mac: publish the container on \(candidate) instead."
                    return
                }
            }
            candidate += 1
        }
        statusFeedbackMessage = "Host port \(port) is taken, and no free port was found up to \(min(port + 200, 65535))."
    }
}
