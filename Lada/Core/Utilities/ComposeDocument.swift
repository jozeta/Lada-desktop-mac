import Foundation

/// Edits a docker-compose.yml one service at a time, so the Stacks form and the text editor stay
/// in sync: adding, changing or removing a service rewrites only that service's block (and adds
/// missing top-level volumes); the rest of the file, including comments, stays as written.
public enum ComposeDocument {
    // MARK: - Serialization

    /// YAML lines (indented for the `services:` section) for one service, in the subset that
    /// `ComposeParser` reads back, plus the lines it kept as written (`unmodelledLines`, including
    /// long-syntax `ports:`/`volumes:` items, which follow the short ones).
    public static func serviceBlock(_ svc: ComposeServiceSpec, projectName: String) -> String {
        var lines = ["  \(svc.serviceName):"]
        let kept = svc.unmodelledLines
        if let build = svc.buildContext, !build.isEmpty {
            let dockerfile = (svc.dockerfile ?? "").trimmingCharacters(in: .whitespaces)
            if dockerfile.isEmpty && svc.buildArgs.isEmpty && (kept["build"] ?? []).isEmpty {
                lines.append("    build: \(quoted(build))")
            } else {
                lines.append("    build:")
                lines.append("      context: \(quoted(build))")
                if !dockerfile.isEmpty { lines.append("      dockerfile: \(quoted(dockerfile))") }
                if !svc.buildArgs.isEmpty {
                    lines.append("      args:")
                    for arg in svc.buildArgs { lines.append("        \(arg.key): \(quoted(arg.value))") }
                }
                lines += kept["build"] ?? []
            }
        }
        // A built service's generated tag (`<project>-<service>:latest`) isn't written back.
        let generatedTag = "\(projectName)-\(svc.serviceName):latest"
        if !svc.imageReference.isEmpty && !(svc.buildContext != nil && svc.imageReference == generatedTag) {
            lines.append("    image: \(svc.imageReference)")
        }
        if !svc.containerName.isEmpty && svc.containerName != "\(projectName)-\(svc.serviceName)" {
            lines.append("    container_name: \(svc.containerName)")
        }
        if !svc.entrypoint.isEmpty { lines.append("    entrypoint: \(flowList(svc.entrypoint))") }
        let command = svc.commandOverride.trimmingCharacters(in: .whitespaces)
        if !command.isEmpty { lines.append("    command: \(quoted(command))") }
        let user = svc.user.trimmingCharacters(in: .whitespaces)
        if !user.isEmpty { lines.append("    user: \(quoted(user))") }
        if let cpus = svc.cpuLimit { lines.append("    cpus: \(cpus)") }
        if let mb = svc.memoryLimitMB { lines.append("    mem_limit: \(mb % 1024 == 0 ? "\(mb / 1024)g" : "\(mb)m")") }
        let workdir = svc.workingDirectory.trimmingCharacters(in: .whitespaces)
        if !workdir.isEmpty { lines.append("    working_dir: \(quoted(workdir))") }
        if !svc.publishedPorts.isEmpty || !(kept["ports"] ?? []).isEmpty {
            lines.append("    ports:")
            let item = listItemPrefix(kept["ports"])
            for p in svc.publishedPorts {
                let host = p.hostAddress.isEmpty || p.hostAddress == "127.0.0.1" ? "\(p.hostPort)" : "\(p.hostAddress):\(p.hostPort)"
                lines.append("\(item)\"\(host):\(p.containerPort)\(p.proto == "udp" ? "/udp" : "")\"")
            }
            lines += kept["ports"] ?? []
        }
        if !svc.envFiles.isEmpty {
            lines.append("    env_file:")
            for ref in svc.envFiles {
                if ref.required {
                    lines.append("      - \(quoted(ref.path))")
                } else {
                    lines.append("      - path: \(quoted(ref.path))")
                    lines.append("        required: false")
                }
            }
        }
        let env = svc.environment.filter { !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }
        if !env.isEmpty {
            lines.append("    environment:")
            for e in env { lines.append("      \(e.key.trimmingCharacters(in: .whitespaces)): \(quoted(e.value))") }
        }
        if !svc.volumes.isEmpty || !(kept["volumes"] ?? []).isEmpty {
            lines.append("    volumes:")
            let item = listItemPrefix(kept["volumes"])
            for m in svc.volumes {
                let source = m.kind == .volume ? (m.volumeName ?? m.source) : m.source
                lines.append("\(item)\(source):\(m.destination)\(m.readOnly ? ":ro" : "")")
            }
            lines += kept["volumes"] ?? []
        }
        if !svc.labels.isEmpty {
            lines.append("    labels:")
            for label in svc.labels { lines.append("      \(label.key): \(quoted(label.value))") }
        }
        if let hc = svc.healthcheck {
            lines.append("    healthcheck:")
            if hc.test.count == 3, hc.test[0] == "sh", hc.test[1] == "-c" {
                lines.append("      test: \(flowList(["CMD-SHELL", hc.test[2]]))")
            } else {
                lines.append("      test: \(flowList(["CMD"] + hc.test))")
            }
            let defaults = ComposeHealthcheck(test: [])
            if hc.intervalSeconds != defaults.intervalSeconds { lines.append("      interval: \(ComposeDuration.format(hc.intervalSeconds))") }
            if hc.timeoutSeconds != defaults.timeoutSeconds { lines.append("      timeout: \(ComposeDuration.format(hc.timeoutSeconds))") }
            if hc.retries != defaults.retries { lines.append("      retries: \(hc.retries)") }
            if hc.startPeriodSeconds != defaults.startPeriodSeconds { lines.append("      start_period: \(ComposeDuration.format(hc.startPeriodSeconds))") }
            lines += kept["healthcheck"] ?? []
        }
        if !svc.dependsOn.isEmpty {
            lines.append("    depends_on:")
            let longForm = !svc.dependsOnConditions.isEmpty || svc.dependsOn.contains { !(kept["depends_on.\($0)"] ?? []).isEmpty }
            if !longForm {
                for d in svc.dependsOn { lines.append("      - \(d)") }
            } else {
                for d in svc.dependsOn {
                    lines.append("      \(d):")
                    lines.append("        condition: \(svc.condition(for: d).rawValue)")
                    lines += kept["depends_on.\(d)"] ?? []
                }
            }
        }
        if let networks = kept["networks"], !networks.isEmpty {
            // Written as it was: Låda applies only the aliases and doesn't edit networks.
            lines += networks
        } else if !svc.networkAliases.isEmpty {
            lines.append("    networks:")
            lines.append("      default:")
            lines.append("        aliases:")
            for a in svc.networkAliases { lines.append("          - \(a)") }
        }
        lines += kept[""] ?? []
        return lines.joined(separator: "\n")
    }

    /// `- ` at the indent the file's kept items of this list use (YAML lets a list sit at its key's
    /// indent), so short and kept items line up; `      - ` when nothing was kept.
    static func listItemPrefix(_ keptLines: [String]?) -> String {
        guard let first = keptLines?.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("-") }) else { return "      - " }
        return String(repeating: " ", count: first.prefix { $0 == " " }.count) + "- "
    }

    /// A YAML flow sequence with every item double-quoted (`["a", "b c"]`), as `ShellWords.flowList` reads it.
    static func flowList(_ items: [String]) -> String {
        let quotedItems = items.map { item in
            "\"" + item.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "[" + quotedItems.joined(separator: ", ") + "]"
    }

    /// Keys in the file that Låda doesn't apply when it starts the stack (`services.web.privileged`,
    /// `secrets`, …), for the stack preview.
    public static func unsupportedKeys(in yaml: String) -> [String] {
        ComposeParser.parse(yaml: yaml).unsupportedKeys
    }

    /// Quotes a scalar when YAML (or the parser) could misread it; otherwise leaves it bare.
    static func quoted(_ value: String) -> String {
        let needsQuotes = value.isEmpty || value.first == " " || value.last == " "
            || value.contains(": ") || value.contains(" #") || value.hasPrefix("-") || value.hasPrefix("{")
            || value.hasPrefix("[") || ["true", "false", "yes", "no", "null", "~"].contains(value.lowercased())
            || Double(value) != nil
        guard needsQuotes else { return value }
        if !value.contains("\"") { return "\"\(value)\"" }
        if !value.contains("'") { return "'\(value)'" }
        return value
    }

    // MARK: - Editing

    /// Adds the service, or replaces it if one with the same name exists (`replacing` lets a
    /// rename replace the old block).
    public static func upsert(_ svc: ComposeServiceSpec, replacing oldName: String? = nil, in yaml: String) -> String {
        let project = ComposeParser.parse(yaml: yaml).projectName
        let block = serviceBlock(svc, projectName: project).components(separatedBy: "\n")
        var lines = yaml.components(separatedBy: "\n")

        if let range = blockRange(of: oldName ?? svc.serviceName, in: lines) ?? (oldName != nil ? blockRange(of: svc.serviceName, in: lines) : nil) {
            lines.replaceSubrange(range, with: block)
        } else if let servicesIndex = lines.firstIndex(where: { isTopLevelKey($0, "services") }) {
            // End of the services section: before the next top-level key, without trailing blanks.
            var end = lines.indices.dropFirst(servicesIndex + 1).first(where: { isTopLevel(lines[$0]) }) ?? lines.count
            while end > servicesIndex + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            let separator = end > servicesIndex + 1 ? [""] : []
            lines.insert(contentsOf: separator + block, at: end)
        } else {
            if let last = lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("") }
            lines.append("services:")
            lines.append(contentsOf: block)
        }
        return ensureNamedVolumes(for: svc, in: lines.joined(separator: "\n"))
    }

    /// Removes a service's block and drops it from other services' `depends_on`.
    public static func remove(service name: String, from yaml: String) -> String {
        var lines = yaml.components(separatedBy: "\n")
        guard let range = blockRange(of: name, in: lines) else { return yaml }
        var removeEnd = range.upperBound
        // Also drop one blank separator line that followed the block.
        if removeEnd < lines.count, lines[removeEnd].trimmingCharacters(in: .whitespaces).isEmpty { removeEnd += 1 }
        lines.removeSubrange(range.lowerBound..<removeEnd)
        // Remove "- name" entries under depends_on.
        var result: [String] = []
        var inDependsOn = false
        /// Indent of a removed long-form entry (`name:`); its nested `condition:` lines go with it.
        var removedEntryIndent: Int?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " }.count
            if let entryIndent = removedEntryIndent, !trimmed.isEmpty {
                if indent > entryIndent { continue }
                removedEntryIndent = nil
            }
            if trimmed.hasPrefix("depends_on:") { inDependsOn = true; result.append(line); continue }
            if inDependsOn && indent <= 4 && !trimmed.isEmpty { inDependsOn = false }
            if inDependsOn && (trimmed == "- \(name)" || trimmed == "- \"\(name)\"") { continue }
            if inDependsOn && (trimmed == "\(name):" || trimmed == "\"\(name)\":") { removedEntryIndent = indent; continue }
            result.append(line)
        }
        // A `depends_on:` left without entries would confuse readers; drop it.
        var cleaned: [String] = []
        for (i, line) in result.enumerated() {
            if line.trimmingCharacters(in: .whitespaces) == "depends_on:" {
                let next = result.dropFirst(i + 1).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if next.map({ $0.prefix { $0 == " " }.count <= line.prefix { $0 == " " }.count }) ?? true { continue }
            }
            cleaned.append(line)
        }
        return cleaned.joined(separator: "\n")
    }

    /// Sets the top-level `name:` (the stack/project name), adding it at the top if missing.
    public static func setProjectName(_ name: String, in yaml: String) -> String {
        var lines = yaml.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { isTopLevelKey($0, "name") }) {
            lines[i] = "name: \(name)"
        } else {
            lines.insert(contentsOf: ["name: \(name)", ""], at: 0)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func isTopLevel(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return first != " " && first != "\t" && first != "#"
    }

    private static func isTopLevelKey(_ line: String, _ key: String) -> Bool {
        isTopLevel(line) && line.trimmingCharacters(in: .whitespaces).hasPrefix("\(key):")
    }

    /// Lines of `name`'s block inside `services:` (the `  name:` line through its last nested line).
    static func blockRange(of name: String, in lines: [String]) -> Range<Int>? {
        guard let servicesIndex = lines.firstIndex(where: { isTopLevelKey($0, "services") }) else { return nil }
        var i = servicesIndex + 1
        while i < lines.count, !isTopLevel(lines[i]) {
            let line = lines[i]
            let indent = line.prefix { $0 == " " }.count
            let key = line.trimmingCharacters(in: .whitespaces)
            if indent == 2, key == "\(name):" || key == "\"\(name)\":" || key == "'\(name)':" {
                var end = i + 1
                while end < lines.count {
                    let l = lines[end]
                    if isTopLevel(l) { break }
                    let ind = l.prefix { $0 == " " }.count
                    if !l.trimmingCharacters(in: .whitespaces).isEmpty && ind <= 2 { break }
                    end += 1
                }
                // Trailing blank lines belong between blocks, not to this block.
                while end > i + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
                return i..<end
            }
            i += 1
        }
        return nil
    }

    /// Adds `name:` entries under a top-level `volumes:` for named volumes the service uses.
    private static func ensureNamedVolumes(for svc: ComposeServiceSpec, in yaml: String) -> String {
        let names = svc.volumes.filter { $0.kind == .volume }.map { $0.volumeName ?? $0.source }
        guard !names.isEmpty else { return yaml }
        let declared = Set(ComposeParser.parse(yaml: yaml).declaredVolumes)
        let missing = names.filter { !declared.contains($0) }
        guard !missing.isEmpty else { return yaml }
        var lines = yaml.components(separatedBy: "\n")
        if let volumesIndex = lines.firstIndex(where: { isTopLevelKey($0, "volumes") }) {
            var end = lines.indices.dropFirst(volumesIndex + 1).first(where: { isTopLevel(lines[$0]) }) ?? lines.count
            while end > volumesIndex + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            lines.insert(contentsOf: missing.map { "  \($0):" }, at: end)
        } else {
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            lines.append("")
            lines.append("volumes:")
            lines.append(contentsOf: missing.map { "  \($0):" })
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
