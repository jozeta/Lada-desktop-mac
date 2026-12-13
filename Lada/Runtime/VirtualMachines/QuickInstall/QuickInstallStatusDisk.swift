import Foundation

/// How Låda learns that a Quick Install really finished, without SSH: a tiny raw disk
/// (`VMBundle.quickInstallStatusURL`) attached writable next to the read-only seed. It starts with
/// `LADA-QI-WAITING`. The installer's last step (autoinstall `late-commands`, a kickstart
/// `%post --nochroot` after every other section) finds that disk by its first bytes and writes
/// `LADA-QI-DONE-<vm id>` over them. An installer that failed, was cancelled or never ran writes
/// nothing, so a guest power-off without the marker keeps the installer and the seed attached.
///
/// The disk holds no secret; Låda only compares its first bytes with the exact marker.
public enum QuickInstallStatusDisk {
    /// 1 MiB: small enough that no installer picks it as the system disk.
    public static let size = 1 << 20
    static let waiting = "LADA-QI-WAITING"

    static func marker(vmID: UUID) -> String { "LADA-QI-DONE-\(vmID.uuidString.lowercased())" }

    /// The guest's command (POSIX sh, one line, no single quotes so it fits a YAML single-quoted
    /// string): every block device whose first bytes say `LADA-QI-WAITING` gets the marker.
    public static func guestCommand(vmID: UUID) -> String {
        "for b in /sys/block/*; do d=/dev/${b##*/}; [ -b \"$d\" ] || continue; "
            + "if [ \"$(dd if=\"$d\" bs=\(waiting.count) count=1 2>/dev/null)\" = \(waiting) ]; then "
            + "echo \(marker(vmID: vmID)) | dd of=\"$d\" conv=notrunc,fsync 2>/dev/null; sync; fi; done; true"
    }

    /// Makes the disk (0600, `LADA-QI-WAITING` then zeros) unless a regular file of the right size
    /// is already there; a link or anything else in its place is replaced.
    public static func prepare(at url: URL) throws {
        let fm = FileManager.default
        if let attributes = try? fm.attributesOfItem(atPath: url.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           (attributes[.size] as? NSNumber)?.intValue == size {
            return
        }
        var data = Data("\(waiting)\n".utf8)
        data.append(Data(count: size - data.count))
        let staged = url.deletingLastPathComponent().appendingPathComponent(".status-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw QuickInstallProblem("Låda couldn't write the Quick Install status disk into the VM's folder.")
        }
        guard rename(staged.path, url.path) == 0 else {
            let code = errno
            try? fm.removeItem(at: staged)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Makes the disk afresh (`LADA-QI-WAITING`), whatever was written to it before: a fresh start
    /// of the installer must not find an old marker.
    public static func reset(at url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try prepare(at: url)
    }

    /// Whether the installer of `vmID` wrote its marker (false when the disk is missing or unreadable).
    public static func isFinished(at url: URL, vmID: UUID) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let expected = Data("\(marker(vmID: vmID))\n".utf8)
        guard let head = try? handle.read(upToCount: expected.count) else { return false }
        return head == expected
    }
}
