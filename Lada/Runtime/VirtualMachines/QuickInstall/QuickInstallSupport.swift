import Foundation

/// Whether an installer image can run Quick Install: unattended setup from a config volume Låda
/// attaches next to it, with no boot option (Låda can't edit an ISO's boot menu). Decided per
/// distribution from its vendor documentation.
public struct QuickInstallSupport: Equatable, Sendable {
    /// The config format it reads; nil = Quick Install is off (greyed) for this image.
    public let type: QuickInstallType?
    /// Why it's greyed, in one line.
    public let reason: String?
    /// Something the user still does during the install (Ubuntu's one confirmation).
    public let note: String?

    static func supported(_ type: QuickInstallType, note: String? = nil) -> QuickInstallSupport {
        QuickInstallSupport(type: type, reason: nil, note: note)
    }

    static func unsupported(_ reason: String) -> QuickInstallSupport {
        QuickInstallSupport(type: nil, reason: reason, note: nil)
    }

    /// Subiquity asks before it uses an autoinstall config it found on a volume; only the
    /// `autoinstall` boot option skips that.
    public static let ubuntuConfirmation = "Ubuntu asks once on the VM's screen: “Continue with autoinstall? (yes|no)”. Type yes and press Return."

    // swiftlint:disable:next cyclomatic_complexity
    public static func support(forCatalogID id: String) -> QuickInstallSupport {
        switch id {
        case let id where id.hasPrefix("ubuntu-") && id.hasSuffix("-server"):
            // Subiquity autoinstall via cloud-init NoCloud: a volume labelled CIDATA with user-data and meta-data.
            return .supported(.autoinstall, note: ubuntuConfirmation)
        case let id where id.hasPrefix("ubuntu-"):
            return .unsupported("Ubuntu Desktop's installer doesn't read an install config from an attached volume.")
        case "fedora-server-45", "rocky-10-minimal", "almalinux-10-minimal":
            // Anaconda loads /ks.cfg from a volume labelled OEMDRV when no inst.ks boot option is given.
            return .supported(.kickstart)
        case let id where id.hasPrefix("fedora-server"):
            return .supported(.kickstart)
        case let id where id.hasPrefix("fedora-workstation"):
            return .unsupported("Fedora Workstation is a live image, and its installer doesn't take kickstart files.")
        case let id where id.hasPrefix("debian-"):
            return .unsupported("Debian's installer needs a boot option Låda can't set to read its install config.")
        case let id where id.hasPrefix("kali-"):
            return .unsupported("Kali's installer (Debian's) needs a boot option Låda can't set to read its install config.")
        case let id where id.hasPrefix("opensuse-"):
            return .unsupported("openSUSE's installer (Agama) needs the inst.auto boot option, which Låda can't set.")
        case let id where id.hasPrefix("alpine-"):
            return .unsupported("Alpine is set up by hand with setup-alpine; its ISO reads no install config.")
        case let id where id.hasPrefix("nixos-"):
            return .unsupported("NixOS is installed by hand with nixos-install; its ISO reads no install config.")
        case let id where id.hasPrefix("macos-"):
            return .unsupported(macOSReason)
        default:
            return .unsupported("Låda doesn't know whether this installer can set itself up.")
        }
    }

    static let macOSReason = "macOS always runs Setup Assistant."
    static let customReason = "Custom ISO: give it a Quick Install type in Settings → VM Images to enable."

    /// The support for the image the wizard has chosen (`customTypes`: types given to custom ISOs).
    public static func support(for choice: VMImageChoice?, kind: VMKind, library: [VMImageLibraryEntry],
                               customTypes: [UUID: QuickInstallType]) -> QuickInstallSupport {
        if kind == .macOS { return .unsupported(macOSReason) }
        switch choice {
        case .none:
            return .unsupported("Choose an installer image first.")
        case .catalog(let id):
            return support(forCatalogID: id)
        case .library(let id):
            guard let entry = library.first(where: { $0.id == id }) else { return .unsupported("Choose an installer image first.") }
            if let catalogID = entry.catalogID { return support(forCatalogID: catalogID) }
            if let type = customTypes[id] {
                return .supported(type, note: type == .autoinstall ? ubuntuConfirmation : nil)
            }
            return .unsupported(customReason)
        }
    }
}

/// Stand-ins for the mock runtime (tests, snapshots): never this Mac's key.
enum QuickInstallSample {
    static let hostDefaults = QuickInstallHostDefaults(timeZone: "Europe/Stockholm", locale: "sv_SE.UTF-8", keyboard: "se")
    static let publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExhZGFTYW1wbGVLZXlOb3RBUmVhbEtleUZvckRlbW8 lada@sample" // secret-scan:allow
    /// Paths only: the mock guest shell never reads them.
    static let key = LadaSSHKey(privateKeyURL: URL(fileURLWithPath: "/private/tmp/lada-sandbox/SSH/id_ed25519"),
                                publicKeyURL: URL(fileURLWithPath: "/private/tmp/lada-sandbox/SSH/id_ed25519.pub"),
                                publicKeyLine: publicKey)
}
