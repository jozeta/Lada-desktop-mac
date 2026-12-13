import Darwin
import Foundation

/// One `com.apple.Virtualization.VirtualMachine` XPC process. The Virtualization framework runs
/// every started VM in a process of its own: launchd starts it (its parent is 1) when the VM
/// starts and it exits when the VM stops. macOS records the app that asked for it as the process's
/// "responsible" process, which is how Låda tells its own VMs from another app's (Docker, UTM…).
public struct VMHostProcess: Equatable, Sendable {
    public let pid: Int32
    public let responsiblePID: Int32
    public let startTime: Date

    public init(pid: Int32, responsiblePID: Int32, startTime: Date) {
        self.pid = pid
        self.responsiblePID = responsiblePID
        self.startTime = startTime
    }
}

/// What `proc_pid_rusage` reports for a process, in plain units.
public struct VMProcessUsage: Equatable, Sendable {
    public var cpuNanoseconds: UInt64
    /// Memory the process is charged for (Activity Monitor's "Memory"), guest RAM it touched included.
    public var physFootprint: UInt64
    public var diskReadBytes: UInt64
    public var diskWrittenBytes: UInt64

    public init(cpuNanoseconds: UInt64, physFootprint: UInt64, diskReadBytes: UInt64, diskWrittenBytes: UInt64) {
        self.cpuNanoseconds = cpuNanoseconds
        self.physFootprint = physFootprint
        self.diskReadBytes = diskReadBytes
        self.diskWrittenBytes = diskWrittenBytes
    }
}

/// Reads the VM processes on this Mac (live: libproc; mock: a fixed set).
public protocol VMProcessReading: Sendable {
    /// Låda's own responsible process (Låda, or the terminal that launched a debug build); nil when
    /// macOS doesn't say.
    func ownResponsiblePID() -> Int32?
    func virtualizationProcesses() -> [VMHostProcess]
    func usage(pid: Int32) -> VMProcessUsage?
}

extension VMProcessReading {
    /// The VM processes started for this Låda.
    public func ownedProcesses() -> [VMHostProcess] {
        guard let own = ownResponsiblePID() else { return [] }
        return virtualizationProcesses().filter { $0.responsiblePID == own }
    }
}

/// libproc, no shell: `proc_listallpids`, `proc_pidpath`, `proc_pidinfo` and `proc_pid_rusage`.
public struct LiveVMProcessReader: VMProcessReading {
    static let executableSuffix = "/com.apple.Virtualization.VirtualMachine"
    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t

    public init() {}

    /// `responsibility_get_pid_responsible_for_pid` (libsystem; not in the SDK headers).
    private static func responsible(_ pid: pid_t) -> pid_t? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        let function = unsafeBitCast(symbol, to: ResponsibleFunction.self)
        let result = function(pid)
        return result > 0 ? result : nil
    }

    public func ownResponsiblePID() -> Int32? { Self.responsible(getpid()) }

    public func virtualizationProcesses() -> [VMHostProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return pids.prefix(Int(filled)).compactMap { pid -> VMHostProcess? in
            guard pid > 0, proc_pidpath(pid, &path, UInt32(path.count)) > 0,
                  String(cString: path).hasSuffix(Self.executableSuffix) else { return nil }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
            return VMHostProcess(pid: pid, responsiblePID: Self.responsible(pid) ?? -1, startTime: start)
        }
    }

    public func usage(pid: Int32) -> VMProcessUsage? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return nil }
        return VMProcessUsage(cpuNanoseconds: Self.nanoseconds(machTicks: [info.ri_user_time, info.ri_system_time].saturatingSum),
                              physFootprint: info.ri_phys_footprint,
                              diskReadBytes: info.ri_diskio_bytesread, diskWrittenBytes: info.ri_diskio_byteswritten)
    }

    /// `ri_user_time`/`ri_system_time` are Mach ticks on Apple silicon (24 MHz: 1 s of CPU reads
    /// about 24 million), not nanoseconds as the header says.
    static func nanoseconds(machTicks: UInt64) -> UInt64 {
        var timebase = mach_timebase_info()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else { return machTicks }
        let product = machTicks.multipliedFullWidth(by: UInt64(timebase.numer))
        // 128-bit product, then divide; a result past UInt64 saturates instead of trapping.
        guard product.high < UInt64(timebase.denom) else { return .max }
        return UInt64(timebase.denom).dividingFullWidth((product.high, product.low)).quotient
    }
}

/// Mock runtime: one process per running VM, numbers that grow at a steady rate (Sandbox only).
public final class MockVMProcessReader: VMProcessReading, @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [VMHostProcess] = []
    private var usages: [Int32: VMProcessUsage] = [:]

    public init() {}

    public func set(_ processes: [VMHostProcess], usages: [Int32: VMProcessUsage]) {
        lock.lock(); defer { lock.unlock() }
        self.processes = processes
        self.usages = usages
    }

    public func ownResponsiblePID() -> Int32? { 1 }

    public func virtualizationProcesses() -> [VMHostProcess] {
        lock.lock(); defer { lock.unlock() }
        return processes
    }

    public func usage(pid: Int32) -> VMProcessUsage? {
        lock.lock(); defer { lock.unlock() }
        return usages[pid]
    }
}
