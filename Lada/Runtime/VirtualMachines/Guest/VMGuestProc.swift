import Foundation

/// The guest's own counters, read from Linux's /proc over SSH.
public struct VMGuestCounters: Equatable, Sendable {
    /// Jiffies from the `cpu` line of /proc/stat: all of them, and idle + iowait.
    public var cpuTotal: UInt64
    public var cpuIdle: UInt64
    public var cpuCount: Int
    public var memoryTotalBytes: UInt64
    public var memoryAvailableBytes: UInt64
    /// /proc/net/dev, every interface but `lo`.
    public var networkRxBytes: UInt64
    public var networkTxBytes: UInt64
    /// /proc/diskstats, whole disks only (no partitions, loop, ram or zram devices).
    public var diskReadBytes: UInt64
    public var diskWrittenBytes: UInt64
}

/// One guest measurement: rates between two readings.
public struct VMGuestSample: Equatable, Sendable {
    public let timestamp: Date
    public let cpuPercent: Double
    public let cpuCount: Int
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let rxBps: Double
    public let txBps: Double
    public let readBps: Double
    public let writeBps: Double
    public let totalRxBytes: UInt64
    public let totalTxBytes: UInt64

    public var memoryPercent: Double {
        memoryTotalBytes == 0 ? 0 : Double(memoryUsedBytes) / Double(memoryTotalBytes) * 100
    }

    public init(timestamp: Date, cpuPercent: Double, cpuCount: Int, memoryUsedBytes: UInt64, memoryTotalBytes: UInt64,
                rxBps: Double, txBps: Double, readBps: Double, writeBps: Double, totalRxBytes: UInt64, totalTxBytes: UInt64) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.cpuCount = cpuCount
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.rxBps = rxBps
        self.txBps = txBps
        self.readBps = readBps
        self.writeBps = writeBps
        self.totalRxBytes = totalRxBytes
        self.totalTxBytes = totalTxBytes
    }
}

public enum VMGuestProc {
    /// The command run in the guest: one `head` over the four files (GNU and BusyBox both print
    /// `==> name <==` before each file).
    public static let command = ["head", "-n", "100000", "/proc/stat", "/proc/meminfo", "/proc/net/dev", "/proc/diskstats"]

    /// Parses `command`'s output; nil when /proc/stat or /proc/meminfo is missing (not Linux).
    public static func parse(_ output: String) -> VMGuestCounters? {
        var sections: [String: [Substring]] = [:]
        var current: String?
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("==> "), trimmed.hasSuffix(" <==") {
                current = String(trimmed.dropFirst(4).dropLast(4))
                continue
            }
            if let current { sections[current, default: []].append(line) }
        }
        guard let stat = sections["/proc/stat"], let meminfo = sections["/proc/meminfo"] else { return nil }
        guard let cpu = stat.first(where: { $0.hasPrefix("cpu ") }) else { return nil }
        let jiffies = cpu.split(separator: " ").dropFirst().compactMap { UInt64($0) }
        guard jiffies.count >= 4 else { return nil }
        // user nice system idle iowait irq softirq steal (guest time is already in user).
        let counted = Array(jiffies.prefix(8))
        let idle = counted[3] + (counted.count > 4 ? counted[4] : 0)
        let cpuCount = stat.filter { $0.hasPrefix("cpu") && $0.dropFirst(3).first?.isNumber == true }.count

        var memory: [String: UInt64] = [:]
        for line in meminfo {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[0].hasSuffix(":"), let value = UInt64(parts[1]) else { continue }
            memory[String(parts[0].dropLast())] = parts.count > 2 && parts[2] == "kB" ? value * 1024 : value
        }
        guard let total = memory["MemTotal"] else { return nil }
        let available = memory["MemAvailable"] ?? (memory["MemFree"] ?? 0) + (memory["Cached"] ?? 0) + (memory["Buffers"] ?? 0)

        var rx: UInt64 = 0, tx: UInt64 = 0
        for line in sections["/proc/net/dev"] ?? [] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let fields = line[line.index(after: colon)...].split(separator: " ").compactMap { UInt64($0) }
            guard name != "lo", !name.contains("|"), fields.count >= 9 else { continue }
            rx += fields[0]
            tx += fields[8]
        }

        let disks: [(name: String, read: UInt64, written: UInt64)] = (sections["/proc/diskstats"] ?? []).compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count >= 10, let read = UInt64(parts[5]), let written = UInt64(parts[9]) else { return nil }
            return (String(parts[2]), read * 512, written * 512)
        }
        let names = Set(disks.map(\.name))
        let whole = disks.filter { disk in
            !["loop", "ram", "zram", "sr", "fd", "dm-", "md"].contains { disk.name.hasPrefix($0) }
                && !names.contains { $0 != disk.name && disk.name.hasPrefix($0) }
        }
        return VMGuestCounters(cpuTotal: counted.reduce(0, +), cpuIdle: idle, cpuCount: max(1, cpuCount),
                               memoryTotalBytes: total, memoryAvailableBytes: min(available, total),
                               networkRxBytes: rx, networkTxBytes: tx,
                               diskReadBytes: whole.reduce(0) { $0 + $1.read }, diskWrittenBytes: whole.reduce(0) { $0 + $1.written })
    }

    /// Rates between two readings; nil without time passing. Counters that went down (the guest
    /// restarted) give 0.
    public static func sample(previous: VMGuestCounters, at start: Date, current: VMGuestCounters, at end: Date) -> VMGuestSample? {
        let interval = end.timeIntervalSince(start)
        guard interval > 0 else { return nil }
        func rate(_ old: UInt64, _ new: UInt64) -> Double { new >= old ? Double(new - old) / interval : 0 }
        let total = current.cpuTotal >= previous.cpuTotal ? current.cpuTotal - previous.cpuTotal : 0
        let idle = current.cpuIdle >= previous.cpuIdle ? current.cpuIdle - previous.cpuIdle : 0
        let busy = total == 0 ? 0 : max(0, min(100, Double(total - min(idle, total)) / Double(total) * 100))
        return VMGuestSample(timestamp: end, cpuPercent: busy, cpuCount: current.cpuCount,
                             memoryUsedBytes: current.memoryTotalBytes - current.memoryAvailableBytes,
                             memoryTotalBytes: current.memoryTotalBytes,
                             rxBps: rate(previous.networkRxBytes, current.networkRxBytes),
                             txBps: rate(previous.networkTxBytes, current.networkTxBytes),
                             readBps: rate(previous.diskReadBytes, current.diskReadBytes),
                             writeBps: rate(previous.diskWrittenBytes, current.diskWrittenBytes),
                             totalRxBytes: current.networkRxBytes, totalTxBytes: current.networkTxBytes)
    }
}
