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
    /// `==> name <==` before each file), through `/usr/bin/env` with a fixed PATH and locale and
    /// nothing else from the login environment.
    public static let command = ["/usr/bin/env", "-i", "PATH=/usr/bin:/bin", "LC_ALL=C",
                                 "head", "-n", "100000", "/proc/stat", "/proc/meminfo", "/proc/net/dev", "/proc/diskstats"]
    /// The real output is a few KB; anything past this is cut off (and the ssh process killed).
    public static let maxOutputBytes = 1_048_576

    /// Parses `command`'s output; nil when /proc/stat or /proc/meminfo is missing (not Linux), a
    /// line is malformed, or a value overflows. The guest is the untrusted side: its numbers are
    /// never allowed to trap.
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
        let fields = cpu.split(separator: " ").dropFirst()
        let jiffies = fields.map { UInt64($0) }
        guard jiffies.count >= 4, jiffies.allSatisfy({ $0 != nil }) else { return nil }
        // user nice system idle iowait irq softirq steal (guest time is already in user).
        let counted = jiffies.prefix(8).compactMap { $0 }
        guard let cpuTotal = sum(counted), let idle = sum([counted[3], counted.count > 4 ? counted[4] : 0]) else { return nil }
        let cpuCount = stat.filter { $0.hasPrefix("cpu") && $0.dropFirst(3).first?.isNumber == true }.count

        var memory: [String: UInt64] = [:]
        for line in meminfo {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[0].hasSuffix(":"), let value = UInt64(parts[1]) else { continue }
            if parts.count > 2 && parts[2] == "kB" {
                guard let bytes = product(value, 1024) else { return nil }
                memory[String(parts[0].dropLast())] = bytes
            } else {
                memory[String(parts[0].dropLast())] = value
            }
        }
        guard let total = memory["MemTotal"] else { return nil }
        let fallback = sum([memory["MemFree"] ?? 0, memory["Cached"] ?? 0, memory["Buffers"] ?? 0])
        guard let available = memory["MemAvailable"] ?? fallback else { return nil }

        var rx: [UInt64] = [], tx: [UInt64] = []
        for line in sections["/proc/net/dev"] ?? [] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard name != "lo", !name.contains("|") else { continue }
            let numbers = line[line.index(after: colon)...].split(separator: " ").map { UInt64($0) }
            guard numbers.count >= 9 else { continue }
            guard let received = numbers[0], let sent = numbers[8] else { return nil }
            rx.append(received)
            tx.append(sent)
        }

        var disks: [(name: String, read: UInt64, written: UInt64)] = []
        for line in sections["/proc/diskstats"] ?? [] {
            let parts = line.split(separator: " ")
            guard parts.count >= 10 else { continue }
            guard let read = UInt64(parts[5]).flatMap({ product($0, 512) }),
                  let written = UInt64(parts[9]).flatMap({ product($0, 512) }) else { return nil }
            disks.append((String(parts[2]), read, written))
        }
        let names = Set(disks.map(\.name))
        let whole = disks.filter { disk in
            !["loop", "ram", "zram", "sr", "fd", "dm-", "md"].contains { disk.name.hasPrefix($0) }
                && !names.contains { $0 != disk.name && disk.name.hasPrefix($0) }
        }
        guard let rxTotal = sum(rx), let txTotal = sum(tx),
              let readTotal = sum(whole.map(\.read)), let writtenTotal = sum(whole.map(\.written)) else { return nil }
        return VMGuestCounters(cpuTotal: cpuTotal, cpuIdle: idle, cpuCount: max(1, cpuCount),
                               memoryTotalBytes: total, memoryAvailableBytes: min(available, total),
                               networkRxBytes: rxTotal, networkTxBytes: txTotal,
                               diskReadBytes: readTotal, diskWrittenBytes: writtenTotal)
    }

    /// The sum, or nil when it overflows.
    static func sum(_ values: [UInt64]) -> UInt64? {
        var total: UInt64 = 0
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value)
            if overflow { return nil }
            total = next
        }
        return total
    }

    static func product(_ a: UInt64, _ b: UInt64) -> UInt64? {
        let (value, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? nil : value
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
                             memoryUsedBytes: current.memoryTotalBytes - min(current.memoryAvailableBytes, current.memoryTotalBytes),
                             memoryTotalBytes: current.memoryTotalBytes,
                             rxBps: rate(previous.networkRxBytes, current.networkRxBytes),
                             txBps: rate(previous.networkTxBytes, current.networkTxBytes),
                             readBps: rate(previous.diskReadBytes, current.diskReadBytes),
                             writeBps: rate(previous.diskWrittenBytes, current.diskWrittenBytes),
                             totalRxBytes: current.networkRxBytes, totalTxBytes: current.networkTxBytes)
    }
}
