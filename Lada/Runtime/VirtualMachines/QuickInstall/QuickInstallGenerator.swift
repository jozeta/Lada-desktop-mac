import Foundation

/// What a Quick Install seed is made from. Holds the password only as its SHA-512 crypt hash.
public struct QuickInstallRequest: Equatable, Sendable {
    public var vmID: UUID
    public var vmName: String
    public var username: String
    public var passwordHash: String
    /// Låda's own key (`LadaSSHKey.publicKeyLine`), always authorized.
    public var ladaPublicKey: String
    public var profile: QuickInstallProfile
}

/// The files of a seed volume and its label.
public struct QuickInstallSeed: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let name: String
        public let contents: String
    }

    public let label: String
    public let files: [File]
}

public struct QuickInstallProblem: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The rules for every value that ends up in a generated file. Values are refused, not escaped:
/// each one has to fit a strict pattern, so nothing a user types can end a quoted string, start a
/// new line or open a kickstart section.
public enum QuickInstallValidation {
    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "^\(pattern)$", options: .regularExpression) != nil && !value.contains("\n")
    }

    /// Line breaks other than `\n` (CR, VT, FF, NEL, U+2028, U+2029, …), U+FEFF and other control
    /// characters: YAML and kickstart readers may start a new line on them where Låda's checks,
    /// which split on `\n` only, don't. `allowTab`: kickstart extra config may use tabs.
    static func hiddenCharacterProblem(_ text: String, field: String, allowTab: Bool = false) -> String? {
        for character in text where character != "\n" {
            if character.isNewline {
                return "\(field) has a line break other than a plain new line (such as a carriage return or a Unicode line separator)."
            }
        }
        for scalar in text.unicodeScalars where scalar != "\n" && !(allowTab && scalar == "\t") {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse:
                return scalar == "\t"
                    ? "\(field) has a tab; YAML is indented with spaces."
                    : "\(field) has an invisible or control character (U+\(String(format: "%04X", scalar.value)))."
            default:
                continue
            }
        }
        return nil
    }

    public static func usernameProblem(_ username: String) -> String? {
        if let problem = hiddenCharacterProblem(username, field: "The username") { return problem }
        if username.isEmpty { return "Enter a username." }
        if username == "root" { return "Choose a username other than root." }
        guard matches(username, "[a-z_][a-z0-9_-]{0,31}") else {
            return "A username starts with a lowercase letter or _, and has up to 32 lowercase letters, digits, - or _."
        }
        if QuickInstallReservedNames.contains(username) { return "“\(username)” is reserved for the system; choose another username." }
        return nil
    }

    public static func passwordProblem(_ password: String, confirm: String) -> String? {
        if password.count < 8 { return "The password needs at least 8 characters." }
        if password != confirm { return "The two passwords don't match." }
        return nil
    }

    /// The VM's hostname from a profile's pattern (`{name}` = the VM's name, made into letters,
    /// digits and hyphens).
    public static func hostname(pattern: String, vmName: String) throws -> String {
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespaces).lowercased()
        guard matches(trimmedPattern.replacingOccurrences(of: "{name}", with: "x"), "[a-z0-9-]{1,63}") else {
            throw QuickInstallProblem("A hostname pattern has only letters, digits, - and {name}.")
        }
        let slug = vmName.lowercased().unicodeScalars
            .map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? String($0) : "-" }
            .joined()
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        let host = String(trimmedPattern.replacingOccurrences(of: "{name}", with: slug).prefix(63))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard matches(host, "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?") else {
            throw QuickInstallProblem("The VM's name gives no usable hostname. Use letters or digits in the name, or set a hostname pattern.")
        }
        return host
    }

    static let keyPattern = "(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\\.com|sk-ecdsa-sha2-nistp256@openssh\\.com) [A-Za-z0-9+/]{16,}={0,3}( [A-Za-z0-9@._+-]{1,100})?"
    static let packagePattern = "[A-Za-z0-9][A-Za-z0-9._+:-]{0,127}"
    /// Kickstart also takes groups (`@core`) and environments (`@^minimal-environment`); apt doesn't.
    static let kickstartPackagePattern = "(@\\^?)?" + packagePattern

    /// Autoinstall keys Låda writes itself (an extra config can't set them again) and the ones it may add.
    static let generatedAutoinstallKeys: Set<String> = [
        "version", "shutdown", "locale", "keyboard", "timezone", "identity", "ssh", "storage", "updates",
        "packages", "interactive-sections"
    ]
    static let extraAutoinstallKeys: Set<String> = [
        "early-commands", "late-commands", "error-commands", "apt", "snaps", "drivers", "kernel", "codecs", "oem",
        "debconf-selections", "network", "proxy", "source", "user-data", "refresh-installer", "reporting",
        "active-directory", "ubuntu-pro", "zdevs"
    ]

    /// Why a profile can't be saved or used, or nil.
    public static func profileProblem(_ profile: QuickInstallProfile) -> String? {
        let texts: [(String, String)] = [(profile.name, "The profile name"), (profile.hostnamePattern, "The hostname"),
                                         (profile.timeZone ?? "", "The time zone"), (profile.locale ?? "", "The locale"),
                                         (profile.keyboard ?? "", "The keyboard layout")]
            + profile.authorizedKeys.map { ($0, "An authorized SSH key") }
            + profile.extraPackages.map { ($0, "A package name") }
        for (text, field) in texts {
            if let problem = hiddenCharacterProblem(text, field: field) { return problem }
        }
        if let problem = hiddenCharacterProblem(profile.extraConfig, field: "The extra config", allowTab: profile.type == .kickstart) {
            return problem
        }
        if profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the profile a name." }
        if profile.name.count > 64 || profile.name.contains("\n") { return "Keep the profile name to one line of up to 64 characters." }
        do { _ = try hostname(pattern: profile.hostnamePattern, vmName: "vm") } catch { return error.localizedDescription }
        if let zone = profile.timeZone, !matches(zone, "[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+){0,2}") {
            return "“\(zone)” isn't a time zone name such as Europe/Stockholm."
        }
        if let locale = profile.locale, !matches(locale, "[a-z]{2,3}(_[A-Z]{2})?(\\.[A-Za-z0-9-]+)?(@[a-z]+)?") {
            return "“\(locale)” isn't a locale such as en_US.UTF-8."
        }
        if let keyboard = profile.keyboard, !matches(keyboard, "[a-z]{2,8}([-_][a-z0-9]{1,16})?") {
            return "“\(keyboard)” isn't a keyboard layout such as us or se."
        }
        for key in profile.authorizedKeys where !matches(key, keyPattern) {
            return "“\(key.prefix(40))” isn't one line of an authorized_keys file (type, key and an optional plain comment)."
        }
        let packages = profile.type == .kickstart ? kickstartPackagePattern : packagePattern
        for package in profile.extraPackages where !matches(package, packages) {
            return "“\(package.prefix(40))” isn't a package name."
        }
        return extraConfigProblem(profile.extraConfig, type: profile.type)
    }

    /// One of Låda's own autoinstall keys at the start of a line's content (plain, quoted, explicit
    /// `? key` or a list item `- key:`), or nil.
    static func generatedKey(in content: String) -> String? {
        var rest = Substring(content)
        while let first = rest.first, ["-", "?", " ", "{", "[", "\"", "'"].contains(first) { rest = rest.dropFirst() }
        let key = rest.prefix { $0.isLetter || $0 == "-" || $0 == "_" }
        let after = rest.dropFirst(key.count).drop { $0 == "\"" || $0 == "'" || $0 == " " }
        guard generatedAutoinstallKeys.contains(String(key).lowercased()), after.first == ":" || after.isEmpty && content.hasPrefix("?") else {
            return nil
        }
        return String(key)
    }

    static let lateCommandsListProblem = "Write late-commands as a list, one “- command” per line (Låda adds its own last)."

    /// Autoinstall: YAML mapping keys under `autoinstall:` (no tabs, no documents, no keys Låda
    /// writes). Kickstart: plain lines, sections closed with %end.
    static func extraConfigProblem(_ text: String, type: QuickInstallType) -> String? {
        if let problem = hiddenCharacterProblem(text, field: "The extra config", allowTab: type == .kickstart) { return problem }
        let lines = text.components(separatedBy: "\n")
        switch type {
        case .autoinstall:
            var seen = Set<String>()
            var sawKey = false
            var expectLateCommandItem = false
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if line.hasPrefix("---") || line.hasPrefix("...") { return "The extra config can't start a new YAML document." }
                if line.first == " " {
                    if !sawKey { return "The extra config starts indented; start with an autoinstall key such as late-commands:." }
                    if expectLateCommandItem {
                        guard trimmed.hasPrefix("-") else { return lateCommandsListProblem }
                        expectLateCommandItem = false
                    }
                    // Låda's own keys are refused at every depth, so no YAML trick (a flow
                    // mapping, a quoted or explicit key) can put one next to Låda's.
                    if let key = generatedKey(in: trimmed) {
                        return "Låda writes “\(key)” itself; it can't appear in the extra config, even indented."
                    }
                    continue
                }
                guard let match = line.range(of: "^[a-z][a-z-]*:( .*)?$", options: .regularExpression) else {
                    return "“\(line.prefix(40))” isn't an autoinstall key (key: value)."
                }
                let key = String(line[match].prefix { $0 != ":" })
                // A new top-level key ends the previous one (an empty late-commands gets Låda's item).
                expectLateCommandItem = false
                if generatedAutoinstallKeys.contains(key) { return "Låda writes “\(key)” itself; set it in the profile's fields instead." }
                guard extraAutoinstallKeys.contains(key) else { return "“\(key)” isn't an autoinstall key Låda passes on." }
                guard seen.insert(key).inserted else { return "“\(key)” is set twice in the extra config." }
                sawKey = true
                // Låda adds its completion marker as the last late command, so they must be a block list.
                if key == "late-commands" {
                    let inline = line.dropFirst("late-commands:".count).trimmingCharacters(in: .whitespaces)
                    if !inline.isEmpty && !inline.hasPrefix("#") { return lateCommandsListProblem }
                    expectLateCommandItem = true
                }
                continue
            }
        case .kickstart:
            var open: String?
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("%") && !trimmed.hasPrefix("%end") && !trimmed.hasPrefix("%include") {
                    if let open { return "\(open) isn't closed with %end before \(trimmed.prefix(20))." }
                    open = String(trimmed.prefix { $0 != " " })
                } else if trimmed == "%end" {
                    guard open != nil else { return "%end without a section." }
                    open = nil
                }
            }
            if let open { return "\(open) isn't closed with %end." }
        }
        return nil
    }
}

/// Writes the files Quick Install puts on its seed volume. Pure: same input, same output.
public enum QuickInstallGenerator {
    /// `defaults`: this Mac's time zone, locale and keyboard, used where the profile has none.
    public static func seed(for request: QuickInstallRequest, defaults: QuickInstallHostDefaults) throws -> QuickInstallSeed {
        let profile = request.profile
        if let problem = QuickInstallValidation.usernameProblem(request.username) { throw QuickInstallProblem(problem) }
        if let problem = QuickInstallValidation.profileProblem(profile) { throw QuickInstallProblem(problem) }
        guard QuickInstallValidation.matches(request.passwordHash, "\\$6\\$(rounds=[0-9]+\\$)?[./A-Za-z0-9]{1,16}\\$[./A-Za-z0-9]{86}") else {
            throw QuickInstallProblem("The password hash isn't a SHA-512 crypt hash.")
        }
        guard QuickInstallValidation.matches(request.ladaPublicKey, QuickInstallValidation.keyPattern) else {
            throw QuickInstallProblem("Låda's SSH public key is damaged.")
        }
        let hostname = try QuickInstallValidation.hostname(pattern: profile.hostnamePattern, vmName: request.vmName)
        let zone = profile.timeZone ?? defaults.timeZone
        var resolved = profile
        resolved.locale = profile.locale ?? defaults.locale
        resolved.keyboard = profile.keyboard ?? defaults.keyboard
        if let problem = QuickInstallValidation.profileProblem(resolved) {
            throw QuickInstallProblem("This Mac's language or keyboard can't be used (\(problem)); set them in the profile.")
        }
        var request = request
        request.profile = resolved
        guard QuickInstallValidation.matches(zone, "[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+){0,2}") else {
            throw QuickInstallProblem("This Mac's time zone “\(zone)” can't be used; set one in the profile.")
        }
        let keys = [request.ladaPublicKey] + profile.authorizedKeys
        switch profile.type {
        case .autoinstall:
            return QuickInstallSeed(label: "CIDATA", files: [
                .init(name: "user-data", contents: autoinstall(request, hostname: hostname, zone: zone, keys: keys)),
                .init(name: "meta-data", contents: "instance-id: lada-\(request.vmID.uuidString.lowercased())\nlocal-hostname: \(hostname)\n")
            ])
        case .kickstart:
            return QuickInstallSeed(label: "OEMDRV", files: [
                .init(name: "ks.cfg", contents: kickstart(request, hostname: hostname, zone: zone, keys: keys))
            ])
        }
    }

    /// A seed's files for display, with the password hash replaced.
    public static func preview(_ seed: QuickInstallSeed) -> String {
        seed.files.map { "# \($0.name) (on the \(seed.label) volume)\n" + SecretRedactor.redact($0.contents) }
            .joined(separator: "\n")
    }

    private static func autoinstall(_ request: QuickInstallRequest, hostname: String, zone: String, keys: [String]) -> String {
        let profile = request.profile
        var lines = [
            "#cloud-config",
            "# Written by Låda for Quick Install.",
            "autoinstall:",
            "  version: 1",
            "  shutdown: poweroff",
            "  locale: \"\(profile.locale ?? QuickInstallHostDefaults.fallbackLocale)\"",
            "  keyboard:",
            "    layout: \"\(profile.keyboard ?? QuickInstallHostDefaults.fallbackKeyboard)\"",
            "  timezone: \"\(zone)\"",
            "  identity:",
            "    hostname: \"\(hostname)\"",
            "    username: \"\(request.username)\"",
            "    realname: \"\(request.username)\"",
            "    password: \"\(request.passwordHash)\"",
            "  ssh:",
            "    install-server: true",
            "    allow-pw: \(profile.allowPasswordSSH)",
            "    authorized-keys:"
        ]
        lines += keys.map { "      - \"\($0)\"" }
        lines += [
            "  storage:",
            "    layout:",
            "      name: \(profile.diskLayout.rawValue)",
            "      match:",
            "        size: largest",
            "  updates: \(profile.installUpdates ? "all" : "security")"
        ]
        if !profile.extraPackages.isEmpty {
            lines.append("  packages:")
            lines += profile.extraPackages.map { "    - \"\($0)\"" }
        }
        lines += withCompletionMarker(extraLines(profile.extraConfig), vmID: request.vmID).map { $0.isEmpty ? "" : "  " + $0 }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func kickstart(_ request: QuickInstallRequest, hostname: String, zone: String, keys: [String]) -> String {
        let profile = request.profile
        var lines = [
            "# Written by Låda for Quick Install.",
            "text",
            "lang \(profile.locale ?? QuickInstallHostDefaults.fallbackLocale)",
            // An X11 layout: Anaconda derives the console keymap from it.
            "keyboard --xlayouts=\(profile.keyboard ?? QuickInstallHostDefaults.fallbackKeyboard)",
            "timezone \(zone) --utc",
            "network --bootproto=dhcp --activate --hostname=\(hostname)",
            "rootpw --lock",
            "user --name=\(request.username) --groups=wheel --iscrypted --password=\(request.passwordHash)"
        ]
        lines += keys.map { "sshkey --username=\(request.username) \"\($0)\"" }
        lines += [
            "services --enabled=sshd",
            // The system disk is the VM's first virtio disk; the installer and this seed are USB drives.
            "ignoredisk --only-use=vda",
            "zerombr",
            "clearpart --all --initlabel --drives=vda",
            "autopart --type=\(profile.diskLayout == .lvm ? "lvm" : "plain")",
            "firstboot --disable",
            "poweroff",
            "%packages",
            "@^minimal-environment",
            "openssh-server"
        ]
        lines += profile.extraPackages
        lines.append("%end")
        var post: [String] = []
        if !profile.allowPasswordSSH {
            post.append("printf 'PasswordAuthentication no\\n' > /etc/ssh/sshd_config.d/50-lada.conf")
        }
        if profile.installUpdates { post.append("dnf -y upgrade") }
        if !post.isEmpty {
            lines.append("%post --log=/root/lada-quick-install.log")
            lines += post
            lines.append("%end")
        }
        lines += extraLines(profile.extraConfig)
        // Last, after the profile's own sections: only an installation that got this far is finished.
        lines += ["%post --nochroot", QuickInstallStatusDisk.guestCommand(vmID: request.vmID), "%end"]
        return lines.joined(separator: "\n") + "\n"
    }

    /// The autoinstall extra config with Låda's completion marker as the last late command: added
    /// to the profile's own `late-commands` list (validated as a block list), or as a new key.
    static func withCompletionMarker(_ extra: [String], vmID: UUID) -> [String] {
        let item = "- '\(QuickInstallStatusDisk.guestCommand(vmID: vmID))'"
        guard let start = extra.firstIndex(where: { $0.hasPrefix("late-commands:") }) else {
            return extra + ["late-commands:", "  " + item]
        }
        var end = start + 1
        var indent: String?
        var index = start + 1
        // The list runs on over indented lines, blank lines and comments, up to the next key.
        while index < extra.count, extra[index].isEmpty || extra[index].first == " " || extra[index].hasPrefix("#") {
            if extra[index].first == " " {
                end = index + 1
                if indent == nil, extra[index].trimmingCharacters(in: .whitespaces).hasPrefix("-") {
                    indent = String(extra[index].prefix { $0 == " " })
                }
            }
            index += 1
        }
        var lines = extra
        lines.insert((indent ?? "  ") + item, at: end)
        return lines
    }

    private static func extraLines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines
    }
}
