import Foundation

/// Which VM process belongs to which running VM. macOS doesn't say: Låda's VM processes are told
/// apart only by when they appear. A process that appears while exactly one VM is waiting for one
/// is that VM's. When several VMs start in the same interval, they are paired in start order only
/// if both orders are unambiguous; otherwise those VMs stay unmatched (their numbers count in the
/// total). With the VM service's start times (`RunningVM.exact`), a process older than a VM is
/// never given to it, so a stopped VM's exiting process isn't either.
public struct VMProcessMap: Equatable, Sendable {
    public struct RunningVM: Equatable, Sendable {
        public let id: UUID
        /// When it started (from the VM service), or when Låda first saw it running.
        public let since: Date
        /// `since` is the real start: a process that began before it can't be this VM's (it is a
        /// stopped VM's, still exiting).
        public let exact: Bool

        public init(id: UUID, since: Date, exact: Bool = false) {
            self.id = id
            self.since = since
            self.exact = exact
        }

        /// Clock slack between Låda's start time and the process's.
        static let slack: TimeInterval = 1

        func couldOwn(_ process: VMHostProcess) -> Bool {
            !exact || process.startTime >= since.addingTimeInterval(-Self.slack)
        }
    }

    public private(set) var pids: [UUID: Int32] = [:]
    /// Processes whose VM stopped before they exited: never given to another VM.
    public private(set) var retired: Set<Int32> = []
    /// Running VMs without a process of their own.
    public private(set) var unmatched: Set<UUID> = []

    public init() {}

    /// `processes`: Låda's VM processes now; `running`: the VMs that are active now.
    public mutating func update(processes: [VMHostProcess], running: [RunningVM]) {
        let alive = Set(processes.map(\.pid))
        let runningIDs = Set(running.map(\.id))
        for (id, pid) in pids where !runningIDs.contains(id) || !alive.contains(pid) {
            pids[id] = nil
            if alive.contains(pid) { retired.insert(pid) }
        }
        retired.formIntersection(alive)
        let taken = Set(pids.values).union(retired)
        let waiting = running.filter { pids[$0.id] == nil }.sorted { $0.since < $1.since }
        // Only processes that one of the waiting VMs could own (not a stopped VM's, still exiting).
        let free = processes.filter { process in !taken.contains(process.pid) && waiting.contains { $0.couldOwn(process) } }
            .sorted { $0.startTime < $1.startTime }
        if !waiting.isEmpty, free.count == waiting.count, zip(waiting, free).allSatisfy({ $0.couldOwn($1) }),
           waiting.count == 1 || (Self.strictlyIncreasing(free.map(\.startTime)) && Self.strictlyIncreasing(waiting.map(\.since))) {
            for (vm, process) in zip(waiting, free) { pids[vm.id] = process.pid }
        }
        unmatched = Set(running.filter { pids[$0.id] == nil }.map(\.id))
    }

    private static func strictlyIncreasing(_ dates: [Date]) -> Bool {
        zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 }
    }
}

/// One measurement of a VM's process on this Mac (or of all of Låda's VM processes together).
public struct VMHostSample: Equatable, Sendable {
    public let timestamp: Date
    /// CPU time per second of wall time, in cores.
    public let cpuCores: Double
    /// `cpuCores` as a share of the VM's vCPUs (capped at 100; device emulation runs on extra threads).
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    /// The VM's memory setting (all running VMs' for the total).
    public let memoryLimitBytes: UInt64
    public let readBps: Double
    public let writeBps: Double
    public let totalReadBytes: UInt64
    public let totalWrittenBytes: UInt64

    public var memoryPercent: Double {
        memoryLimitBytes == 0 ? 0 : min(100, Double(memoryBytes) / Double(memoryLimitBytes) * 100)
    }

    public init(timestamp: Date, cpuCores: Double, cpuPercent: Double, memoryBytes: UInt64, memoryLimitBytes: UInt64,
                readBps: Double, writeBps: Double, totalReadBytes: UInt64, totalWrittenBytes: UInt64) {
        self.timestamp = timestamp
        self.cpuCores = cpuCores
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.memoryLimitBytes = memoryLimitBytes
        self.readBps = readBps
        self.writeBps = writeBps
        self.totalReadBytes = totalReadBytes
        self.totalWrittenBytes = totalWrittenBytes
    }
}

public enum VMHostRates {
    /// The rates between two readings of the same processes; nil when there is no earlier reading
    /// or no time passed. Counters that went down (a process replaced) give 0, not a negative rate.
    public static func sample(previous: [VMProcessUsage], at start: Date, current: [VMProcessUsage], at end: Date,
                              vCPUs: Int, memoryLimitBytes: UInt64) -> VMHostSample? {
        let interval = end.timeIntervalSince(start)
        guard !previous.isEmpty, previous.count == current.count, interval > 0 else { return nil }
        func delta(_ path: KeyPath<VMProcessUsage, UInt64>) -> Double {
            zip(previous, current).reduce(0.0) { sum, pair in
                let (old, new) = (pair.0[keyPath: path], pair.1[keyPath: path])
                return sum + (new >= old ? Double(new - old) : 0)
            }
        }
        let cores = delta(\.cpuNanoseconds) / (interval * 1_000_000_000)
        return VMHostSample(timestamp: end, cpuCores: cores,
                            cpuPercent: vCPUs > 0 ? min(100, cores / Double(vCPUs) * 100) : 0,
                            memoryBytes: current.map(\.physFootprint).saturatingSum, memoryLimitBytes: memoryLimitBytes,
                            readBps: delta(\.diskReadBytes) / interval, writeBps: delta(\.diskWrittenBytes) / interval,
                            totalReadBytes: current.map(\.diskReadBytes).saturatingSum,
                            totalWrittenBytes: current.map(\.diskWrittenBytes).saturatingSum)
    }
}

extension Sequence where Element == UInt64 {
    /// The sum, stopping at `UInt64.max` instead of trapping (counters can come from a guest).
    public var saturatingSum: UInt64 {
        reduce(0) { total, value in
            let (sum, overflow) = total.addingReportingOverflow(value)
            return overflow ? .max : sum
        }
    }
}
