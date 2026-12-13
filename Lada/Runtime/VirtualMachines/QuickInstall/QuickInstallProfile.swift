import Foundation
import Observation

/// The installer configuration format a Quick Install profile writes.
public enum QuickInstallType: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Ubuntu's Subiquity autoinstall, read by cloud-init from a `CIDATA` volume (NoCloud).
    case autoinstall
    /// Anaconda kickstart (`ks.cfg`), read from a volume labelled `OEMDRV`.
    case kickstart

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .autoinstall: return "Ubuntu autoinstall"
        case .kickstart: return "Kickstart (Fedora, Rocky, AlmaLinux)"
        }
    }

    public var fileNames: String {
        switch self {
        case .autoinstall: return "user-data and meta-data on a CIDATA volume"
        case .kickstart: return "ks.cfg on an OEMDRV volume"
        }
    }
}

public enum QuickInstallDiskLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case lvm, direct
    public var id: String { rawValue }
    public var title: String { self == .lvm ? "LVM (whole disk)" : "Plain partitions (whole disk)" }
}

/// The settings Quick Install writes besides the username and password. Copied into the
/// generated files when a VM is created, so editing a profile never changes existing VMs.
public struct QuickInstallProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var type: QuickInstallType
    public var isBuiltIn: Bool
    /// `{name}` is replaced by the VM's name, made into a valid hostname.
    public var hostnamePattern: String = "{name}"
    /// IANA time zone; nil = this Mac's time zone when the VM is created.
    public var timeZone: String?
    /// nil = the installer's default (en_US.UTF-8).
    public var locale: String?
    /// Console keyboard layout; nil = the installer's default (us).
    public var keyboard: String?
    /// Password login over SSH. Låda's own key and the keys below always work.
    public var allowPasswordSSH = false
    /// Extra `authorized_keys` lines for the new user.
    public var authorizedKeys: [String] = []
    public var extraPackages: [String] = []
    public var installUpdates = true
    public var diskLayout: QuickInstallDiskLayout = .lvm
    /// Appended to the generated file: autoinstall keys (YAML, under `autoinstall:`) or kickstart lines.
    public var extraConfig = ""

    // swiftlint:disable force_unwrapping
    public static let ubuntuID = UUID(uuidString: "6C0A0000-0000-4000-8000-000000000001")!
    public static let kickstartID = UUID(uuidString: "6C0A0000-0000-4000-8000-000000000002")!
    // swiftlint:enable force_unwrapping

    public static func builtIn(_ type: QuickInstallType) -> QuickInstallProfile {
        switch type {
        case .autoinstall:
            return QuickInstallProfile(id: ubuntuID, name: "Ubuntu (autoinstall)", type: .autoinstall, isBuiltIn: true)
        case .kickstart:
            return QuickInstallProfile(id: kickstartID, name: "Fedora, Rocky and AlmaLinux (kickstart)", type: .kickstart, isBuiltIn: true)
        }
    }
}

/// Install profiles in `~/Library/Application Support/Lada/QuickInstallProfiles.json` (0600):
/// the two built-ins (editable, resettable), custom ones, the default per type and the Quick
/// Install type given to custom ISOs.
@Observable
public final class QuickInstallProfileStore {
    public struct StoreProblem: LocalizedError {
        public let errorDescription: String?
    }

    private struct Stored: Codable {
        var profiles: [QuickInstallProfile]
        var defaults: [QuickInstallType: UUID]
        var customImageTypes: [UUID: QuickInstallType]
    }

    public private(set) var profiles: [QuickInstallProfile]
    public private(set) var defaults: [QuickInstallType: UUID]
    public private(set) var customImageTypes: [UUID: QuickInstallType]
    @ObservationIgnored private let fileURL: URL?
    /// Why the stored profiles couldn't be read (the file was kept aside), or nil.
    public private(set) var loadProblem: String?

    public static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lada/QuickInstallProfiles.json")
    }

    /// `fileURL` nil keeps everything in memory (the mock runtime: tests, snapshots).
    public init(fileURL: URL? = QuickInstallProfileStore.defaultFileURL) {
        self.fileURL = fileURL
        var stored: Stored?
        var problem: String?
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            do {
                stored = try JSONDecoder().decode(Stored.self, from: data)
            } catch {
                // Kept aside, never overwritten: the custom profiles in it can be recovered by hand.
                let aside = fileURL.deletingPathExtension()
                    .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: fileURL, to: aside)
                problem = "Låda couldn't read its Quick Install profiles and kept the file as \(aside.lastPathComponent); the built-in profiles are shown."
            }
        }
        self.loadProblem = problem
        var profiles = stored?.profiles ?? []
        // Built-ins are always there, first, in their fixed order.
        for type in QuickInstallType.allCases.reversed() where !profiles.contains(where: { $0.id == QuickInstallProfile.builtIn(type).id }) {
            profiles.insert(QuickInstallProfile.builtIn(type), at: 0)
        }
        let builtIns = QuickInstallType.allCases.compactMap { type in profiles.first { $0.id == QuickInstallProfile.builtIn(type).id } }
        self.profiles = builtIns + profiles.filter { !$0.isBuiltIn }
        self.defaults = stored?.defaults ?? [:]
        self.customImageTypes = stored?.customImageTypes ?? [:]
    }

    public func profile(_ id: UUID) -> QuickInstallProfile? { profiles.first { $0.id == id } }

    public func profiles(of type: QuickInstallType) -> [QuickInstallProfile] { profiles.filter { $0.type == type } }

    /// The chosen default for `type`, else its built-in.
    public func defaultProfile(for type: QuickInstallType) -> QuickInstallProfile {
        if let id = defaults[type], let chosen = profile(id), chosen.type == type { return chosen }
        return profile(QuickInstallProfile.builtIn(type).id) ?? QuickInstallProfile.builtIn(type)
    }

    public func save(_ profile: QuickInstallProfile) throws {
        if let problem = QuickInstallValidation.profileProblem(profile) { throw StoreProblem(errorDescription: problem) }
        var changed = profile
        changed.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        try changing {
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                changed.isBuiltIn = profiles[index].isBuiltIn
                changed.type = profiles[index].type
                profiles[index] = changed
            } else {
                changed.isBuiltIn = false
                profiles.append(changed)
            }
        }
    }

    @discardableResult
    public func add(name: String, type: QuickInstallType) throws -> QuickInstallProfile {
        var profile = QuickInstallProfile.builtIn(type)
        profile.id = UUID()
        profile.name = name
        profile.isBuiltIn = false
        try save(profile)
        return profile
    }

    /// `using`: the profile's fields as edited (not saved yet), copied instead of the saved ones.
    @discardableResult
    public func duplicate(_ id: UUID, using edited: QuickInstallProfile? = nil) throws -> QuickInstallProfile {
        guard let saved = profile(id) else { throw StoreProblem(errorDescription: "That profile no longer exists.") }
        var copy = edited ?? saved
        copy.type = saved.type
        copy.id = UUID()
        copy.isBuiltIn = false
        var name = "\(copy.name) copy"
        var number = 2
        while profiles.contains(where: { $0.name == name }) {
            name = "\(copy.name) copy \(number)"
            number += 1
        }
        copy.name = name
        try save(copy)
        return copy
    }

    /// Puts a built-in back to Låda's settings.
    public func reset(_ id: UUID) throws {
        guard let type = QuickInstallType.allCases.first(where: { QuickInstallProfile.builtIn($0).id == id }),
              let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw StoreProblem(errorDescription: "Only built-in profiles can be reset.")
        }
        try changing { profiles[index] = QuickInstallProfile.builtIn(type) }
    }

    public func delete(_ id: UUID) throws {
        guard let profile = profile(id) else { return }
        guard !profile.isBuiltIn else { throw StoreProblem(errorDescription: "Built-in profiles can't be deleted; reset them instead.") }
        try changing {
            profiles.removeAll { $0.id == id }
            for (type, chosen) in defaults where chosen == id { defaults[type] = nil }
        }
    }

    public func setDefault(_ id: UUID, for type: QuickInstallType) throws {
        guard profile(id)?.type == type else { return }
        let previous = defaults[type]
        defaults[type] = id
        do { try write() } catch { defaults[type] = previous; throw error }
    }

    /// Enables Quick Install for a custom ISO (nil turns it off again).
    public func setType(_ type: QuickInstallType?, forCustomImage id: UUID) throws {
        let previous = customImageTypes[id]
        customImageTypes[id] = type
        do { try write() } catch { customImageTypes[id] = previous; throw error }
    }

    /// Applies `change` and writes; when the write fails, everything is put back as it was.
    private func changing(_ change: () -> Void) throws {
        let saved = (profiles, defaults, customImageTypes)
        change()
        do { try write() } catch {
            (profiles, defaults, customImageTypes) = saved
            throw error
        }
    }

    private func write() throws {
        guard let fileURL else { return }
        let stored = Stored(profiles: profiles, defaults: defaults, customImageTypes: customImageTypes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(stored)
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
