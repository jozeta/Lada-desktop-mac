import Foundation

/// Makes the Quick Install seed volume: an ISO 9660 + Joliet image with the seed's label
/// (`CIDATA` or `OEMDRV`) and files, readable only by this user.
public protocol SeedVolumeBuilding: Sendable {
    func build(_ seed: QuickInstallSeed, to output: URL) async throws
}

/// Builds the volume with `hdiutil makehybrid` through `CommandRunner` (no shell). The files are
/// written into a 0700 staging folder in this user's private temporary folder (never in the VM's
/// bundle, which Delete trashes and Duplicate copies), mode 0600, and the folder is removed
/// whatever happens; the image is moved into place only once it is 0600.
public struct LiveSeedVolumeBuilder: SeedVolumeBuilding {
    public static let hdiutil = "/usr/bin/hdiutil"
    private let runner: any CommandExecuting

    public init(runner: any CommandExecuting = CommandRunner.shared) {
        self.runner = runner
    }

    static let stagingPrefix = "lada-quick-install-"

    /// Removes staging folders a Låda that stopped mid-build left in the temporary folder. Only
    /// ones older than an hour: another Låda may be building one right now.
    static func sweepStaleStaging(in folder: URL = FileManager.default.temporaryDirectory, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(stagingPrefix) {
            let url = folder.appendingPathComponent(name)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  let modified = attributes[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > 3600 else { continue }
            try? fm.removeItem(at: url)
        }
    }

    public static func arguments(label: String, source: URL, output: URL) -> [String] {
        ["makehybrid", "-iso", "-joliet", "-default-volume-name", label, "-o", output.path, source.path]
    }

    public func build(_ seed: QuickInstallSeed, to output: URL) async throws {
        guard ["CIDATA", "OEMDRV"].contains(seed.label),
              !seed.files.isEmpty,
              seed.files.allSatisfy({ QuickInstallValidation.matches($0.name, "[a-z][a-z.-]{0,31}") && !$0.name.contains("..") }) else {
            throw QuickInstallProblem("The Quick Install volume has an unexpected label or file name.")
        }
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("\(Self.stagingPrefix)\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let source = staging.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for file in seed.files {
            let url = source.appendingPathComponent(file.name)
            guard fm.createFile(atPath: url.path, contents: Data(file.contents.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw QuickInstallProblem("Låda couldn't write the Quick Install files into the VM's folder.")
            }
        }
        let image = staging.appendingPathComponent("seed.iso")
        let result = try await runner.execute(executablePath: Self.hdiutil,
                                              arguments: Self.arguments(label: seed.label, source: source, output: image),
                                              environment: nil, stdinData: nil, timeoutSeconds: 60)
        guard result.exitStatus == 0, fm.fileExists(atPath: image.path) else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw QuickInstallProblem("hdiutil couldn't make the Quick Install volume\(detail.isEmpty ? "" : ": \(detail)").")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path)
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: image, to: output)
    }
}

/// Records what it would build (mock runtime, tests); writes nothing.
public final class MockSeedVolumeBuilder: SeedVolumeBuilding, @unchecked Sendable {
    public struct Build: Equatable {
        public let seed: QuickInstallSeed
        public let output: URL
    }

    private let lock = NSLock()
    private var recorded: [Build] = []
    public var failure: Error?

    public init() {}

    public var builds: [Build] { lock.withLock { recorded } }

    public func build(_ seed: QuickInstallSeed, to output: URL) async throws {
        if let failure { throw failure }
        lock.withLock { recorded.append(Build(seed: seed, output: output)) }
    }
}

/// Turns what the wizard collected into a seed: the password is hashed here and goes no further.
public enum QuickInstallPlanner {
    public static func seed(vmID: UUID, vmName: String, username: String, password: String, profile: QuickInstallProfile,
                            publicKey: String, defaults: QuickInstallHostDefaults) throws -> QuickInstallSeed {
        let request = QuickInstallRequest(vmID: vmID, vmName: vmName, username: username,
                                          passwordHash: try SHA512Crypt.hash(password), ladaPublicKey: publicKey, profile: profile)
        return try QuickInstallGenerator.seed(for: request, defaults: defaults)
    }
}
