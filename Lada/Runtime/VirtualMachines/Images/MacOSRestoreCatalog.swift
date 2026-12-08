import Foundation

/// macOS restore images (`.ipsw`): Apple's current catalog plus a built-in list of older releases.
enum MacOSRestoreCatalog {
    private static let allowedHost = "updates.cdn-apple.com"

    private static func builtInEntry(
        _ version: String, _ build: String, _ size: Int64, _ sha1: String, _ url: String
    ) -> VMImageCatalogEntry {
        // swiftlint:disable:next force_unwrapping
        let downloadURL = URL(string: url)!
        return VMImageCatalogEntry(
            id: "macos-\(version)-\(build)", kind: .macOS, displayName: "macOS \(version)",
            version: version, build: build, downloadURL: downloadURL,
            fileName: downloadURL.lastPathComponent, sizeBytes: size, checksum: .sha1(sha1))
    }

    /// The last full restore Apple published for each older major version.
    static let builtIn: [VMImageCatalogEntry] = [
        builtInEntry("26.6.2", "25G83", 19_772_231_540, "4833c12d9d8d330d47216edbcaaf8cb4b926c99a",
                     "https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-75212/A2A24B94-1FC1-45A3-93F7-C51B02AF1F4D/UniversalMac_26.6.2_25G83_Restore.ipsw"),
        builtInEntry("15.6.1", "24G90", 16_814_137_790, "a19ba56bb931769580060647a466c5b2d09da761",
                     "https://updates.cdn-apple.com/2025SummerFCS/fullrestores/093-10809/CFD6DD38-DAF0-40DA-854F-31AAD1294C6F/UniversalMac_15.6.1_24G90_Restore.ipsw"),
        builtInEntry("14.6.1", "23G93", 14_790_601_661, "eb53bb5843675c4ab86765353322841941926c90",
                     "https://updates.cdn-apple.com/2024SummerFCS/fullrestores/062-52859/932E0A8F-6644-4759-82DA-F8FA8DEA806A/UniversalMac_14.6.1_23G93_Restore.ipsw"),
        builtInEntry("13.6", "22G120", 12_893_555_341, "a1675f2c8412122a5e796981571b0269a966708e",
                     "https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-55833/C0830847-A2F8-458F-B680-967991820931/UniversalMac_13.6_22G120_Restore.ipsw"),
        builtInEntry("12.6", "21G115", 14_081_739_387, "3bae26d997c8ad246bb6ca4bd85bb8498f0680e9",
                     "https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-40537/0EC7C669-13E9-49FB-BD64-9EECC1D174B2/UniversalMac_12.6_21G115_Restore.ipsw")
    ]

    /// Reads Apple's `com_apple_macOSIPSW.xml` and returns one entry per build. Restore records
    /// without a SHA-1, without an HTTPS URL on Apple's CDN, or with other missing fields are skipped.
    static func parseMesu(_ data: Data) -> [VMImageCatalogEntry] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [] }
        var byBuild: [String: VMImageCatalogEntry] = [:]
        collect(root, into: &byBuild)
        return byBuild.values.sorted { newer($0, $1) }
    }

    private static func collect(_ node: Any, into found: inout [String: VMImageCatalogEntry]) {
        if let dict = node as? [String: Any] {
            if let entry = entry(from: dict), found[entry.build ?? ""] == nil {
                found[entry.build ?? ""] = entry
            }
            for value in dict.values { collect(value, into: &found) }
        } else if let array = node as? [Any] {
            for value in array { collect(value, into: &found) }
        }
    }

    private static func entry(from dict: [String: Any]) -> VMImageCatalogEntry? {
        guard let build = dict["BuildVersion"] as? String, !build.isEmpty,
              let version = dict["ProductVersion"] as? String, !version.isEmpty,
              let sha1 = dict["FirmwareSHA1"] as? String,
              sha1.range(of: "^[0-9a-fA-F]{40}$", options: .regularExpression) != nil,
              let urlString = dict["FirmwareURL"] as? String,
              let url = URL(string: urlString),
              url.scheme == "https", url.host == allowedHost,
              !url.lastPathComponent.isEmpty else { return nil }
        return VMImageCatalogEntry(
            id: "macos-\(version)-\(build)", kind: .macOS, displayName: "macOS \(version)",
            version: version, build: build, downloadURL: url,
            fileName: url.lastPathComponent, sizeBytes: nil, checksum: .sha1(sha1.lowercased()))
    }

    /// Entries the host can run: current and built-in merged (current wins per build), major at most
    /// the host's, newest first.
    static func offered(
        current: [VMImageCatalogEntry], builtIn: [VMImageCatalogEntry], hostMajor: Int
    ) -> [VMImageCatalogEntry] {
        var seen = Set<String>()
        let merged = (current + builtIn).filter { entry in
            guard major(of: entry) <= hostMajor else { return false }
            return seen.insert(entry.build ?? entry.id).inserted
        }
        return merged.sorted { newer($0, $1) }
    }

    private static func major(of entry: VMImageCatalogEntry) -> Int {
        LinuxCatalogResolver.numbers(in: entry.version).first ?? Int.max
    }

    private static func newer(_ lhs: VMImageCatalogEntry, _ rhs: VMImageCatalogEntry) -> Bool {
        let left = LinuxCatalogResolver.numbers(in: lhs.version)
        let right = LinuxCatalogResolver.numbers(in: rhs.version)
        if left != right { return LinuxCatalogResolver.compare(right, left) }
        return (lhs.build ?? "") > (rhs.build ?? "")
    }
}
