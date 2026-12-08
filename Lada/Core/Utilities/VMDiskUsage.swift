import Foundation

/// What virtual machine bundles really take on disk: allocated blocks, so a sparse disk image
/// counts what the guest wrote, not its full size.
public enum VMDiskUsage {
    /// The allocated bytes of every file in the bundles that exist; nil when none of them exists
    /// (nothing measured is not zero). Reads file metadata only; call it off the main actor.
    public static func allocatedBytes(ofBundles bundles: [URL]) -> Int64? {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        var total: Int64 = 0
        var measured = false
        for bundle in bundles {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: bundle.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            measured = true
            guard let files = manager.enumerator(at: bundle, includingPropertiesForKeys: keys) else { continue }
            for case let file as URL in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
        }
        return measured ? total : nil
    }
}
