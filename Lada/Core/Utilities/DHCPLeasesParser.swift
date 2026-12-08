import Foundation

/// Reads the addresses macOS handed out to virtual machines on its shared NAT, from bootpd's
/// `/var/db/dhcpd_leases`. The file is someone else's text: it is read with a size cap, every
/// value is checked, and anything that doesn't parse is skipped (never an error).
public enum DHCPLeasesParser {
    public static let defaultURL = URL(fileURLWithPath: "/var/db/dhcpd_leases")
    /// More than any real leases file (a few hundred bytes per lease); text past it is not read.
    public static let maximumBytes = 1_048_576

    /// MAC address (lowercase, two digits per octet) → IPv4 address. When a MAC has several
    /// leases, the one that runs out last wins.
    public static func addresses(from text: String) -> [String: String] {
        let capped = text.utf8.count > maximumBytes ? String(decoding: text.utf8.prefix(maximumBytes), as: UTF8.self) : text
        var result: [String: (ip: String, lease: UInt64)] = [:]
        var block: [String: String]?
        for rawLine in capped.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "{" {
                block = [:]   // an unclosed block before this one is dropped
            } else if line == "}" {
                if let fields = block, let ipText = fields["ip_address"], IPv4.value(ipText) != nil,
                   let macText = fields["hw_address"], let mac = normalizedMAC(macText) {
                    let lease = fields["lease"].flatMap(leaseValue) ?? 0
                    if let existing = result[mac], existing.lease >= lease { block = nil; continue }
                    result[mac] = (ipText, lease)
                }
                block = nil
            } else if block != nil, let eq = line.firstIndex(of: "=") {
                let key = String(line[..<eq]), value = String(line[line.index(after: eq)...])
                if block?[key] == nil { block?[key] = value }
            }
        }
        return result.mapValues(\.ip)
    }

    /// Reads and parses a leases file; a missing or unreadable file gives no addresses.
    public static func read(from url: URL = defaultURL) -> [String: String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes), !data.isEmpty else { return [:] }
        return addresses(from: String(decoding: data, as: UTF8.self))
    }

    /// VM → address, for VMs whose MAC address file (one line, as Virtualization writes it) has
    /// a lease. Unreadable or odd MAC files are skipped.
    public static func addresses(forMACFiles files: [(UUID, URL)], leases: [String: String]) -> [UUID: String] {
        guard !leases.isEmpty else { return [:] }
        var result: [UUID: String] = [:]
        for (id, url) in files {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            let data = try? handle.read(upToCount: 64)
            try? handle.close()
            guard let data, let mac = normalizedMAC(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
                  let ip = leases[mac] else { continue }
            result[id] = ip
        }
        return result
    }

    /// `a2:0b:3c:d4:05:e6` for `1,a2:b:3c:d4:5:e6` (bootpd's form, with the hardware type) or
    /// `A2:0B:…`; nil unless it is six hex octets.
    public static func normalizedMAC(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespaces)
        if let comma = value.firstIndex(of: ",") { value = String(value[value.index(after: comma)...]) }
        let octets = value.split(separator: ":", omittingEmptySubsequences: false)
        guard octets.count == 6 else { return nil }
        var parts: [String] = []
        for octet in octets {
            guard (1...2).contains(octet.count), octet.allSatisfy(\.isHexDigit), let byte = UInt8(octet, radix: 16) else { return nil }
            parts.append(String(format: "%02x", byte))
        }
        return parts.joined(separator: ":")
    }

    private static func leaseValue(_ text: String) -> UInt64? {
        text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
    }
}
