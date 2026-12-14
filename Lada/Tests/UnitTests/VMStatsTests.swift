import XCTest
@testable import Lada

private func makeVM(_ n: Int, state: VMState = .running, cpus: Int = 2, memoryMB: Int = 2048, kind: VMKind = .linux,
                    network: VMNetworkChoice = .nat, access: VMGuestAccess? = VMGuestAccess(user: "lada")) -> VMSummary {
    let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
    let config = VMConfig(id: id, name: "vm\(n)", kind: kind, cpus: cpus, memoryMB: memoryMB, diskGB: 16, shares: [],
                          rosetta: false, clipboard: false, installerPath: nil, displayWidth: 1280, displayHeight: 800,
                          network: network, guestAccess: access)
    return VMSummary(id: id, config: config, bundleURL: URL(fileURLWithPath: "/tmp/\(id).ladavm"), state: state)
}

private func process(_ pid: Int32, at seconds: TimeInterval, responsible: Int32 = 1) -> VMHostProcess {
    VMHostProcess(pid: pid, responsiblePID: responsible, startTime: Date(timeIntervalSince1970: seconds))
}

// MARK: - Mac side

final class VMProcessMapTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()
    private func vm(_ id: UUID, _ seconds: TimeInterval) -> VMProcessMap.RunningVM {
        VMProcessMap.RunningVM(id: id, since: Date(timeIntervalSince1970: seconds))
    }

    func testOneNewProcessGoesToTheOneVMThatStarted() {
        var map = VMProcessMap()
        map.update(processes: [], running: [vm(a, 10)])
        XCTAssertEqual(map.unmatched, [a], "no process yet")
        map.update(processes: [process(100, at: 11)], running: [vm(a, 10)])
        XCTAssertEqual(map.pids, [a: 100])
        // A second VM later gets the second process; the first keeps its own.
        map.update(processes: [process(100, at: 11), process(200, at: 30)], running: [vm(a, 10), vm(b, 29)])
        XCTAssertEqual(map.pids, [a: 100, b: 200])
        XCTAssertTrue(map.unmatched.isEmpty)
    }

    func testVMsThatStartTogetherArePairedOnlyWhenTheOrderIsClear() {
        var clear = VMProcessMap()
        clear.update(processes: [process(300, at: 21), process(200, at: 20)], running: [vm(b, 19), vm(a, 18)])
        XCTAssertEqual(clear.pids, [a: 200, b: 300])

        var tied = VMProcessMap()
        tied.update(processes: [process(200, at: 20), process(300, at: 21)], running: [vm(a, 18), vm(b, 18)])
        XCTAssertTrue(tied.pids.isEmpty, "same start time: can't tell them apart")
        XCTAssertEqual(tied.unmatched, [a, b])

        var counts = VMProcessMap()
        counts.update(processes: [process(200, at: 20)], running: [vm(a, 18), vm(b, 19)])
        XCTAssertTrue(counts.pids.isEmpty, "one process for two VMs: wait")
    }

    func testAStoppedVMsLingeringProcessIsNeverGivenToAnother() {
        var map = VMProcessMap()
        map.update(processes: [process(100, at: 11)], running: [vm(a, 10)])
        // a stops, its process hasn't exited yet, and c starts.
        map.update(processes: [process(100, at: 11)], running: [vm(c, 40)])
        XCTAssertNil(map.pids[c])
        XCTAssertEqual(map.retired, [100])
        map.update(processes: [process(100, at: 11), process(400, at: 41)], running: [vm(c, 40)])
        XCTAssertEqual(map.pids, [c: 400])
        map.update(processes: [process(400, at: 41)], running: [vm(c, 40)])
        XCTAssertTrue(map.retired.isEmpty)
    }

    func testAProcessThatExitsUnmatchesItsVM() {
        var map = VMProcessMap()
        map.update(processes: [process(100, at: 11)], running: [vm(a, 10)])
        map.update(processes: [], running: [vm(a, 10)])
        XCTAssertTrue(map.pids.isEmpty)
        XCTAssertEqual(map.unmatched, [a])
    }

    func testWithRealStartTimesAnOlderProcessIsNeverAVMs() {
        func exact(_ id: UUID, _ seconds: TimeInterval) -> VMProcessMap.RunningVM {
            VMProcessMap.RunningVM(id: id, since: Date(timeIntervalSince1970: seconds), exact: true)
        }
        // a was never matched (it started together with b), then stopped; its process is still exiting when c starts.
        var map = VMProcessMap()
        map.update(processes: [process(100, at: 11)], running: [exact(c, 40)])
        XCTAssertNil(map.pids[c], "a process from before c started isn't c's")
        map.update(processes: [process(100, at: 11), process(400, at: 41)], running: [exact(c, 40)])
        XCTAssertEqual(map.pids, [c: 400])

        // Two VMs started before anyone looked: their start times still tell them apart.
        var early = VMProcessMap()
        early.update(processes: [process(200, at: 21), process(300, at: 31)], running: [exact(a, 20), exact(b, 30)])
        XCTAssertEqual(early.pids, [a: 200, b: 300])
    }

    func testOnlyLadasOwnProcessesCount() {
        let reader = MockVMProcessReader()
        reader.set([process(100, at: 1, responsible: 1), process(200, at: 2, responsible: 999)], usages: [:])
        XCTAssertEqual(reader.ownedProcesses().map(\.pid), [100])
    }
}

final class VMHostRatesTests: XCTestCase {
    private func usage(_ cpuSeconds: Double, footprint: UInt64, read: UInt64, written: UInt64) -> VMProcessUsage {
        VMProcessUsage(cpuNanoseconds: UInt64(cpuSeconds * 1e9), physFootprint: footprint, diskReadBytes: read, diskWrittenBytes: written)
    }

    func testRatesBetweenTwoReadings() throws {
        let start = Date(timeIntervalSince1970: 0), end = Date(timeIntervalSince1970: 2)
        let sample = try XCTUnwrap(VMHostRates.sample(previous: [usage(10, footprint: 1, read: 1000, written: 0)], at: start,
                                                      current: [usage(13, footprint: 512 << 20, read: 5000, written: 2048)], at: end,
                                                      vCPUs: 4, memoryLimitBytes: 1 << 30))
        XCTAssertEqual(sample.cpuCores, 1.5, accuracy: 0.0001)
        XCTAssertEqual(sample.cpuPercent, 37.5, accuracy: 0.0001)
        XCTAssertEqual(sample.memoryBytes, 512 << 20)
        XCTAssertEqual(sample.memoryPercent, 50, accuracy: 0.0001)
        XCTAssertEqual(sample.readBps, 2000)
        XCTAssertEqual(sample.writeBps, 1024)
    }

    func testNoRateWithoutAnEarlierReadingAndNoNegativeRates() {
        let now = Date()
        XCTAssertNil(VMHostRates.sample(previous: [], at: now, current: [usage(1, footprint: 1, read: 1, written: 1)], at: now,
                                        vCPUs: 1, memoryLimitBytes: 1))
        let sample = VMHostRates.sample(previous: [usage(9, footprint: 1, read: 9, written: 9)], at: now,
                                        current: [usage(1, footprint: 1, read: 1, written: 1)], at: now.addingTimeInterval(1),
                                        vCPUs: 1, memoryLimitBytes: 1)
        XCTAssertEqual(sample?.cpuCores, 0)
        XCTAssertEqual(sample?.readBps, 0)
    }

    /// Apple silicon reports rusage CPU times in 24 MHz ticks (measured: 1 s busy = ~24 million).
    func testMachTicksBecomeNanoseconds() {
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        XCTAssertEqual(LiveVMProcessReader.nanoseconds(machTicks: 24_000_000),
                       24_000_000 * UInt64(timebase.numer) / UInt64(timebase.denom))
    }

    /// The live reader runs against this Mac without failing (it may find no VM processes).
    func testLiveReaderReadsItself() {
        let reader = LiveVMProcessReader()
        XCTAssertNotNil(reader.usage(pid: getpid()))
        XCTAssertNotNil(reader.ownResponsiblePID())
        XCTAssertTrue(reader.virtualizationProcesses().allSatisfy { $0.pid > 1 })
    }
}

// MARK: - Guest /proc

final class VMGuestProcTests: XCTestCase {
    /// Real output of `head -n 10000 /proc/stat /proc/meminfo /proc/net/dev /proc/diskstats` in a
    /// Linux guest (Apple container VM, 5 vCPUs, kernel 6.x).
    static let realSample = """
    ==> /proc/stat <==
    cpu  1 0 9 122 4 0 4 0 0 0
    cpu0 0 0 2 24 0 0 3 0 0 0
    cpu1 0 0 1 25 0 0 0 0 0 0
    cpu2 0 0 1 22 2 0 1 0 0 0
    cpu3 0 0 2 23 0 0 0 0 0 0
    cpu4 0 0 1 26 0 0 0 0 0 0
    intr 3047 0 120 1322 0 0 0 0 0 0 0 0 316 0 3 113 56 1050 0 65 2 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    ctxt 3586
    btime 1797166306
    processes 134
    procs_running 2
    procs_blocked 0
    softirq 1399 0 58 1 5 1012 0 1 140 0 182

    ==> /proc/meminfo <==
    MemTotal:        1127716 kB
    MemFree:          892092 kB
    MemAvailable:    1021184 kB
    Buffers:           16748 kB
    Cached:           123124 kB
    SwapCached:            0 kB
    Active:            26908 kB
    Inactive:         116092 kB
    Active(anon):          0 kB
    Inactive(anon):     3224 kB
    Active(file):      26908 kB
    Inactive(file):   112868 kB
    Unevictable:           0 kB
    Mlocked:               0 kB
    SwapTotal:             0 kB
    SwapFree:              0 kB
    Dirty:                 0 kB
    Writeback:             0 kB
    AnonPages:          3224 kB
    Mapped:            24552 kB
    Shmem:                 0 kB
    KReclaimable:       2552 kB
    Slab:              16540 kB
    SReclaimable:       2552 kB
    SUnreclaim:        13988 kB
    KernelStack:        1632 kB
    PageTables:          516 kB
    SecPageTables:         0 kB
    NFS_Unstable:          0 kB
    Bounce:                0 kB
    WritebackTmp:          0 kB
    CommitLimit:      563856 kB
    Committed_AS:      43172 kB
    VmallocTotal:   135288315904 kB
    VmallocUsed:        4088 kB
    VmallocChunk:          0 kB
    Percpu:              740 kB
    Balloon:               0 kB
    HugePages_Total:       0
    HugePages_Free:        0
    HugePages_Rsvd:        0
    HugePages_Surp:        0
    Hugepagesize:       2048 kB
    Hugetlb:               0 kB

    ==> /proc/net/dev <==
    Inter-|   Receive                                                |  Transmit
     face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
        lo:       0       0    0    0    0     0          0         0        0       0    0    0    0     0       0          0
      eth0:     262       3    0    0    0     0          0         0      176       2    0    0    0     0       0          0

    ==> /proc/diskstats <==
       1       0 ram0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       1 ram1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       2 ram2 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       3 ram3 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       4 ram4 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       5 ram5 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       6 ram6 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       7 ram7 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       8 ram8 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1       9 ram9 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1      10 ram10 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1      11 ram11 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1      12 ram12 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1      13 ram13 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1      14 ram14 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       1      15 ram15 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       0 loop0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       1 loop1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       2 loop2 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       3 loop3 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       4 loop4 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       5 loop5 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       6 loop6 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
       7       7 loop7 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
     254       0 vda 76 31 248338 48 0 0 0 0 0 24 48 0 0 0 0 0 0
     254      16 vdb 4091 57 36362 5456 11 23 272 1 0 32 5458 0 0 0 0 7 0
    """

    func testParsesRealProcOutput() throws {
        let counters = try XCTUnwrap(VMGuestProc.parse(Self.realSample))
        XCTAssertEqual(counters.cpuTotal, 1 + 0 + 9 + 122 + 4 + 0 + 4 + 0)
        XCTAssertEqual(counters.cpuIdle, 122 + 4)
        XCTAssertEqual(counters.cpuCount, 5)
        XCTAssertEqual(counters.memoryTotalBytes, 1_127_716 * 1024)
        XCTAssertEqual(counters.memoryAvailableBytes, 1_021_184 * 1024)
        XCTAssertEqual(counters.networkRxBytes, 262, "lo isn't counted")
        XCTAssertEqual(counters.networkTxBytes, 176)
        XCTAssertEqual(counters.diskReadBytes, (248_338 + 36_362) * 512, "vda + vdb; ram and loop devices aren't disks")
        XCTAssertEqual(counters.diskWrittenBytes, 272 * 512)
    }

    func testPartitionsAreNotCountedTwice() throws {
        let text = Self.realSample + "\n 254       1 vda1 70 31 200000 40 0 0 0 0 0 20 40 0 0 0 0 0 0"
            + "\n 259       0 nvme0n1 10 0 100 1 5 0 40 1 0 1 1 0 0 0 0 0 0"
            + "\n 259       1 nvme0n1p1 10 0 100 1 5 0 40 1 0 1 1 0 0 0 0 0 0"
        let counters = try XCTUnwrap(VMGuestProc.parse(text))
        XCTAssertEqual(counters.diskReadBytes, (248_338 + 36_362 + 100) * 512)
        XCTAssertEqual(counters.diskWrittenBytes, (272 + 40) * 512)
    }

    func testNotLinuxGivesNothing() {
        XCTAssertNil(VMGuestProc.parse("head: /proc/stat: No such file or directory\n"))
        XCTAssertNil(VMGuestProc.parse(""))
    }

    func testHugeValuesFromAGuestNeverTrap() throws {
        let max = UInt64.max
        let half = max / 2 + 1
        func withLine(_ find: String, _ replace: String) -> String {
            let text = Self.realSample.replacingOccurrences(of: find, with: replace)
            XCTAssertNotEqual(text, Self.realSample, find)
            return text
        }
        // Every way a guest can overflow: kB * 1024, sectors * 512, sums of interfaces, disks and jiffies.
        XCTAssertNil(VMGuestProc.parse(withLine("MemTotal:        1127716 kB", "MemTotal: \(max) kB")))
        XCTAssertNil(VMGuestProc.parse(Self.realSample + "\n 254 2 vdc 1 0 \(max) 0 1 0 0 0 0 0 0"))
        XCTAssertNil(VMGuestProc.parse(Self.realSample + "\n 254 2 vdc 1 0 0 0 1 0 \(max) 0 0 0 0"))
        XCTAssertNil(VMGuestProc.parse(Self.realSample + "\n 254 2 vdc 1 0 \(half / 512) 0 1 0 0 0 0 0 0"
                                       + "\n 254 3 vdd 1 0 \(half / 512) 0 1 0 0 0 0 0 0"))
        let net = Self.realSample.replacingOccurrences(of: "==> /proc/diskstats <==",
                                                       with: "  ext0: \(max) 0 0 0 0 0 0 0 \(max) 0 0 0 0 0 0 0\n==> /proc/diskstats <==")
        XCTAssertNotEqual(net, Self.realSample)
        XCTAssertNil(VMGuestProc.parse(net))
        XCTAssertNil(VMGuestProc.parse("==> /proc/stat <==\ncpu  \(max) \(max) 1 1\n==> /proc/meminfo <==\nMemTotal: 1 kB\n"))
        // A non-numeric field rejects the line instead of shifting idle into another column.
        XCTAssertNil(VMGuestProc.parse("==> /proc/stat <==\ncpu  1 x 2 3 4\n==> /proc/meminfo <==\nMemTotal: 1 kB\n"))
        // Sums over several VMs and Mac-side counters saturate.
        XCTAssertEqual([max, 1, 2].saturatingSum, max)
        let big = VMGuestSample(timestamp: Date(), cpuPercent: 0, cpuCount: 1, memoryUsedBytes: max, memoryTotalBytes: max,
                                rxBps: 0, txBps: 0, readBps: 0, writeBps: 0, totalRxBytes: max, totalTxBytes: max)
        let summed = VMCharts.summed([[big], [big]])
        XCTAssertEqual(summed.first?.memoryUsedBytes, max)
        XCTAssertEqual(summed.first?.totalRxBytes, max)
        let full = VMProcessUsage(cpuNanoseconds: max, physFootprint: max, diskReadBytes: max, diskWrittenBytes: max)
        let host = VMHostRates.sample(previous: [full, full], at: Date(timeIntervalSince1970: 0),
                                      current: [full, full], at: Date(timeIntervalSince1970: 1), vCPUs: 1, memoryLimitBytes: max)
        XCTAssertEqual(host?.memoryBytes, max)
        XCTAssertEqual(host?.totalReadBytes, max)
        XCTAssertGreaterThan(LiveVMProcessReader.nanoseconds(machTicks: max), 0)
    }

    func testRatesBetweenTwoGuestReadings() throws {
        let first = try XCTUnwrap(VMGuestProc.parse(MockVMGuestShell.procText(1)))
        let second = try XCTUnwrap(VMGuestProc.parse(MockVMGuestShell.procText(2)))
        let sample = try XCTUnwrap(VMGuestProc.sample(previous: first, at: Date(timeIntervalSince1970: 0),
                                                      current: second, at: Date(timeIntervalSince1970: 2)))
        // busy 40 + 10 jiffies, idle 160: 50 of 210.
        XCTAssertEqual(sample.cpuPercent, 50.0 / 210.0 * 100, accuracy: 0.001)
        XCTAssertEqual(sample.cpuCount, 2)
        XCTAssertEqual(sample.memoryUsedBytes, (4_027_716 - 3_021_184) * 1024)
        XCTAssertEqual(sample.rxBps, 131_000)
        XCTAssertEqual(sample.txBps, 38_000)
        XCTAssertEqual(sample.readBps, 2_000 * 512 / 2)
        XCTAssertEqual(sample.writeBps, 800 * 512 / 2)
        // A restarted guest (counters back to small numbers) gives 0, not a negative rate.
        let restarted = try XCTUnwrap(VMGuestProc.sample(previous: second, at: Date(timeIntervalSince1970: 0),
                                                         current: first, at: Date(timeIntervalSince1970: 2)))
        XCTAssertEqual(restarted.rxBps, 0)
        XCTAssertEqual(restarted.cpuPercent, 0)
    }
}

// MARK: - SSH

final class VMSSHCommandTests: XCTestCase {
    private let id = UUID(uuidString: "6C1B7E2A-0000-4000-8000-00000000BEEF")!
    private var endpoint: VMSSHEndpoint {
        VMSSHEndpoint(vmID: id, host: "192.168.64.7", port: 22, user: "lada",
                      privateKeyPath: "/Users/me/Library/Application Support/Lada/SSH/id_ed25519",
                      knownHostsPath: "/Users/me/Library/Application Support/Lada/SSH/known_hosts")
    }

    func testTheCommandGoesToShOnStdinNotThroughTheLoginShell() async throws {
        let args = try VMSSHCommand.run(endpoint)
        XCTAssertEqual(args.suffix(4), ["-T", "lada@192.168.64.7", "--", "/bin/sh -s"])
        // A name that breaks fish's quoting (backslash before a quote) and shell syntax.
        let weird = "/home/lada/my files/it's\\';rm -rf ~ $(id) `id`\nline"
        let script = VMSSHCommand.script(["printf", "%s|", "-la", weird])
        XCTAssertEqual(String(decoding: script, as: UTF8.self).suffix(12), " </dev/null\n")
        // POSIX sh reads it back word for word (here the Mac's /bin/sh stands in for the guest's).
        let result = try await CommandRunner().execute(executablePath: "/bin/sh", arguments: ["-s"], environment: nil,
                                                       stdinData: script, timeoutSeconds: 10)
        XCTAssertEqual(result.stdout, "-la|\(weird)|")
        // Låda's key only, no agent or user config, never a password prompt, Låda's known_hosts by VM id.
        for option in ["IdentitiesOnly=yes", "IdentityAgent=none", "BatchMode=yes", "StrictHostKeyChecking=accept-new",
                       "UserKnownHostsFile=\"/Users/me/Library/Application Support/Lada/SSH/known_hosts\"",
                       "GlobalKnownHostsFile=/dev/null", "HostKeyAlias=lada-vm-6c1b7e2a-0000-4000-8000-00000000beef",
                       "ConnectTimeout=5"] {
            XCTAssertTrue(zip(args, args.dropFirst()).contains { $0 == "-o" && $1 == option }, option)
        }
        XCTAssertEqual(Array(args.prefix(4)), ["-F", "/dev/null", "-i", endpoint.privateKeyPath])
        XCTAssertFalse(args.contains { $0.hasPrefix("ControlMaster") }, "no shared connection without a control path")
    }

    func testOneSharedConnectionPerVM() throws {
        let folder = URL(fileURLWithPath: "/Users/me/Library/Application Support/Lada/SSH/c")
        let control = try XCTUnwrap(VMSSHCommand.controlPath(in: folder, vmID: id))
        // The whole id (base64url, 22 characters): two VMs never share a socket.
        XCTAssertEqual(control, "/Users/me/Library/Application Support/Lada/SSH/c/bBt-KgAAQACAAAAAAAC-7w")
        let sibling = UUID(uuidString: "6C1B7E2A-0000-4000-8000-00000000BEEE")!
        XCTAssertNotEqual(VMSSHCommand.controlPath(in: folder, vmID: sibling), control)
        XCTAssertNil(VMSSHCommand.controlPath(in: URL(fileURLWithPath: "/" + String(repeating: "x", count: 90)), vmID: id),
                     "socket paths are limited to 104 bytes")
        let shared = VMSSHEndpoint(vmID: id, host: "192.168.64.7", port: 22, user: "lada", privateKeyPath: endpoint.privateKeyPath,
                                   knownHostsPath: endpoint.knownHostsPath, controlPath: control)
        let args = try VMSSHCommand.run(shared)
        for option in ["ControlMaster=auto", "ControlPath=\"\(control)\"", "ControlPersist=30",
                       "ServerAliveInterval=5", "ServerAliveCountMax=2"] {
            XCTAssertTrue(zip(args, args.dropFirst()).contains { $0 == "-o" && $1 == option }, option)
        }
        XCTAssertFalse(try VMSSHCommand.terminal(shared).contains("ControlMaster=auto"), "the Terminal tab has its own connection")
        XCTAssertEqual(try VMSSHCommand.closeShared(controlPath: control),
                       ["-F", "/dev/null", "-o", "ControlPath=\"\(control)\"", "-O", "exit", "lada-vm"])
        XCTAssertThrowsError(try VMSSHCommand.closeShared(controlPath: "/a%h"))
    }

    func testTheControlFolderIsPrivate() throws {
        let ssh = FileManager.default.temporaryDirectory.appendingPathComponent("lada-c-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ssh) }
        let folder = try XCTUnwrap(VMSSHCommand.controlFolder(in: ssh))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
        XCTAssertNotNil(VMSSHCommand.controlFolder(in: ssh), "there already")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertNil(VMSSHCommand.controlFolder(in: ssh), "readable by others: not used")
    }

    func testTerminalAndCopies() throws {
        let terminal = try VMSSHCommand.terminal(endpoint)
        XCTAssertEqual(terminal.suffix(4), ["-p", "22", "-t", "lada@192.168.64.7"])
        let down = try VMSSHCommand.download(endpoint, remotePath: "/home/lada/a b.txt", to: "/tmp/x/payload")
        XCTAssertEqual(Array(down.suffix(7)), ["-P", "22", "-q", "-r", "--", "lada@192.168.64.7:/home/lada/a b.txt", "/tmp/x/payload"])
        let up = try VMSSHCommand.upload(endpoint, localPath: "/tmp/x/payload", to: "/home/lada/a b.txt")
        XCTAssertEqual(up.suffix(3), ["--", "/tmp/x/payload", "lada@192.168.64.7:/home/lada/a b.txt"])
    }

    func testUnsafeValuesAreRefused() {
        func with(host: String = "192.168.64.7", user: String = "lada", port: Int = 22, key: String = "/k") -> VMSSHEndpoint {
            VMSSHEndpoint(vmID: id, host: host, port: port, user: user, privateKeyPath: key, knownHostsPath: "/kh")
        }
        XCTAssertNil(VMSSHCommand.problem(with()))
        XCTAssertNotNil(VMSSHCommand.problem(with(user: "-oProxyCommand=x")))
        XCTAssertNotNil(VMSSHCommand.problem(with(user: "")))
        XCTAssertNotNil(VMSSHCommand.problem(with(host: "-oProxyCommand=x")))
        XCTAssertNotNil(VMSSHCommand.problem(with(host: "evil.example.com")))
        XCTAssertNotNil(VMSSHCommand.problem(with(port: 0)))
        XCTAssertNotNil(VMSSHCommand.problem(with(key: "/a\"b")))
        XCTAssertNotNil(VMSSHCommand.problem(with(key: "/a%d")))
        XCTAssertThrowsError(try VMSSHCommand.run(with(user: "Root User")))
        XCTAssertThrowsError(try VMSSHCommand.download(endpoint, remotePath: "/home/*", to: "/tmp/x"))
        XCTAssertThrowsError(try VMSSHCommand.download(endpoint, remotePath: "relative", to: "/tmp/x"))
    }

    /// OpenSSH itself reads the options as meant (`ssh -G` prints the resulting configuration).
    func testOpenSSHAcceptsTheOptions() throws {
        guard FileManager.default.isExecutableFile(atPath: VMSSHCommand.sshPath) else { throw XCTSkip("no ssh") }
        let shared = VMSSHEndpoint(vmID: id, host: "192.168.64.7", port: 22, user: "lada", privateKeyPath: endpoint.privateKeyPath,
                                   knownHostsPath: endpoint.knownHostsPath,
                                   controlPath: "/Users/me/Library/Application Support/Lada/SSH/c/bBt-KgAAQACAAAAAAAC-7w")
        var args = try VMSSHCommand.run(shared)
        args.insert("-G", at: 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: VMSSHCommand.sshPath)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let config = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(config.contains("userknownhostsfile /Users/me/Library/Application Support/Lada/SSH/known_hosts\n"), config)
        XCTAssertTrue(config.contains("hostkeyalias lada-vm-6c1b7e2a-0000-4000-8000-00000000beef\n"))
        XCTAssertTrue(config.contains("batchmode yes\n"))
        XCTAssertTrue(config.contains("user lada\n"))
        XCTAssertTrue(config.contains("controlpath /Users/me/Library/Application Support/Lada/SSH/c/bBt-KgAAQACAAAAAAAC-7w\n"), config)
        XCTAssertTrue(config.contains("controlmaster auto\n"))
        XCTAssertTrue(config.contains("controlpersist 30\n"))
    }

    func testFailuresInPlainWords() {
        XCTAssertEqual(VMSSHFailure.classify(exitStatus: 255, stderr: "lada@192.168.64.7: Permission denied (publickey).").kind, .keyRefused)
        XCTAssertEqual(VMSSHFailure.classify(exitStatus: 255, stderr: "ssh: connect to host 192.168.64.7 port 22: Connection refused").kind, .refused)
        XCTAssertEqual(VMSSHFailure.classify(exitStatus: 255, stderr: "ssh: connect to host 192.168.64.7 port 22: Operation timed out").kind, .unreachable)
        XCTAssertEqual(VMSSHFailure.classify(exitStatus: 255, stderr: """
        @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
        @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
        Host key verification failed.
        """).kind, .hostKeyChanged)
        XCTAssertEqual(VMSSHFailure.classify(exitStatus: 255, stderr: "scp: Connection closed\nsubsystem request failed on channel 0").kind,
                       .noFileTransfer)
        let other = VMSSHFailure.classify(exitStatus: 255, stderr: "kex_exchange_identification: read: Connection reset by peer")
        XCTAssertEqual(other.kind, .other)
        XCTAssertTrue(other.message.contains("Connection reset by peer"))
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ item: String) { lock.withLock { items.append(item) } }
    var values: [String] { lock.withLock { items } }
}

private final class LockedCaps: @unchecked Sendable {
    private let lock = NSLock()
    private var caps: [Int] = []
    func append(_ cap: Int) { lock.withLock { caps.append(cap) } }
    var values: [Int] { lock.withLock { caps } }
}

final class GuestOutputCapTests: XCTestCase {
    private var pidFolder: URL?

    /// Where a test's shell writes the pid of a child it leaves running.
    private func pidFile(_ name: String) -> URL {
        if pidFolder == nil {
            pidFolder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-pids-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: pidFolder!, withIntermediateDirectories: true)
        }
        return pidFolder!.appendingPathComponent(name)
    }

    /// The children those commands left behind are stopped, not left to run out.
    override func tearDown() {
        if let pidFolder, let names = try? FileManager.default.contentsOfDirectory(atPath: pidFolder.path) {
            for name in names {
                let text = (try? String(contentsOf: pidFolder.appendingPathComponent(name), encoding: .utf8)) ?? ""
                if let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 { kill(pid, SIGKILL) }
            }
            try? FileManager.default.removeItem(at: pidFolder)
        }
        super.tearDown()
    }

    /// A command that writes without end is stopped at the cap instead of filling memory.
    func testOutputPastTheCapStopsTheCommand() async throws {
        let start = Date()
        do {
            _ = try await CommandRunner(maxOutputBytes: 65_536).execute(executablePath: "/usr/bin/yes", arguments: [], environment: nil,
                                                                        stdinData: nil, timeoutSeconds: 20)
            XCTFail("expected the cap to stop it")
        } catch let error as LadaError {
            XCTAssertTrue(error.explanation.contains("65536 bytes"), error.explanation)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "killed at the cap, not at the timeout")
        let small = try await CommandRunner(maxOutputBytes: 65_536).execute(executablePath: "/bin/echo", arguments: ["ok"], environment: nil,
                                                                            stdinData: nil, timeoutSeconds: 10)
        XCTAssertEqual(small.stdout, "ok\n")
    }

    /// Streamed commands (logs, builds) use the same reader: every line arrives, in order, and a
    /// child left holding the output doesn't keep the stream open.
    func testStreamedLinesUseTheSafeReader() async throws {
        for round in 0..<20 {
            let lines = LockedStrings()
            let start = Date()
            let result = try await CommandRunner().stream(
                executablePath: "/bin/sh",
                arguments: ["-c", "sleep 20 & echo $! > \"$0\"; printf 'one\\ntwo\\nthree'", pidFile("streamsleep\(round)").path],
                environment: nil, onStdoutLine: { lines.append($0) }, onStderrLine: { _ in })
            // Every line was delivered before `stream` returned, in order.
            XCTAssertEqual(lines.values, ["one", "two", "three"], "round \(round)")
            XCTAssertEqual(result.stdout, "one\ntwo\nthree")
            XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        }
    }

    func testManyStreamedLinesArriveInOrderBeforeTheStreamEnds() async throws {
        let expected = (1...3000).map(String.init)
        for round in 0..<20 {
            let lines = LockedStrings()
            _ = try await CommandRunner().stream(executablePath: "/usr/bin/seq", arguments: ["1", "3000"], environment: nil,
                                                 onStdoutLine: { lines.append($0) }, onStderrLine: { _ in })
            let delivered = lines.values
            XCTAssertEqual(delivered.count, expected.count, "round \(round)")
            XCTAssertTrue(delivered == expected, "round \(round): out of order")
        }
    }

    /// A command whose task was cancelled before it launched never runs.
    func testACancelledCommandNeverStarts() async throws {
        let marker = pidFile("never")
        // Each task waits at a gate that opens only after it was cancelled, so it reaches the
        // runner already cancelled.
        let (gate, open) = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate { break }
            return try await CommandRunner().execute(executablePath: "/bin/sh", arguments: ["-c", "echo started > \"$0\"; sleep 20", marker.path],
                                                     environment: nil, stdinData: nil, timeoutSeconds: 30)
        }
        task.cancel()
        open.finish()
        let start = Date()
        do {
            _ = try await task.value
            XCTFail("a cancelled command throws")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "never launched")
        let (streamGate, openStream) = AsyncStream<Void>.makeStream()
        let streamed = Task {
            for await _ in streamGate { break }
            try await CommandRunner().stream(executablePath: "/bin/sh", arguments: ["-c", "echo started > \"$0\"; sleep 20", marker.path],
                                             environment: nil, onStdoutLine: { _ in }, onStderrLine: { _ in })
        }
        streamed.cancel()
        openStream.finish()
        do {
            try await streamed.value
            XCTFail("a cancelled stream throws")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "never launched")
    }

    /// A command that ignores SIGTERM and keeps writing is stopped reading at the cap and killed.
    func testACommandThatIgnoresTermIsKilledAtTheCap() async throws {
        let start = Date()
        do {
            _ = try await CommandRunner(maxOutputBytes: 65_536).execute(
                executablePath: "/bin/sh", arguments: ["-c", "trap '' TERM; exec /usr/bin/yes"], environment: nil, stdinData: nil,
                timeoutSeconds: 30)
            XCTFail("expected the cap to stop it")
        } catch let error as LadaError {
            XCTAssertTrue(error.explanation.contains("65536 bytes"), error.explanation)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 8, "killed about a second after the cap, not left running")
    }

    /// Once one stream passed the cap, the accumulator reads nothing more from it.
    func testNothingIsReadPastTheCap() throws {
        let pipe = Pipe()
        let accumulator = StreamAccumulator()
        try pipe.fileHandleForWriting.write(contentsOf: Data(count: 2_000))
        _ = accumulator.readChunk(.stdout, pipe.fileHandleForReading, cap: 1_000)
        let after = accumulator.byteCount
        try pipe.fileHandleForWriting.write(contentsOf: Data(count: 2_000))
        _ = accumulator.readChunk(.stdout, pipe.fileHandleForReading, cap: 1_000)
        XCTAssertEqual(accumulator.byteCount, after, "stopped at the cap")
        let fd = pipe.fileHandleForReading.fileDescriptor
        accumulator.finish(.stdout, pipe.fileHandleForReading, limit: 1_000_000)
        XCTAssertEqual(accumulator.byteCount, after, "the exit drain doesn't read a capped stream either")
        XCTAssertEqual(fcntl(fd, F_GETFD), -1, "but it still closes the pipe")
    }

    /// A readability callback that runs after the exit drain finished (and closed the pipe) does
    /// nothing: it must not touch the closed handle.
    func testALateReadabilityCallbackAfterTheDrainIsHarmless() throws {
        let pipe = Pipe()
        let accumulator = StreamAccumulator()
        try pipe.fileHandleForWriting.write(contentsOf: Data("last words\n".utf8))
        XCTAssertEqual(accumulator.readChunk(.stdout, pipe.fileHandleForReading), ["last words"])
        try pipe.fileHandleForWriting.write(contentsOf: Data("more".utf8))
        accumulator.finish(.stdout, pipe.fileHandleForReading, limit: 1_000)
        XCTAssertEqual(accumulator.snapshot().0, "last words\nmore")
        // The pipe is closed now; a callback that was already queued runs late.
        XCTAssertEqual(accumulator.readChunk(.stdout, pipe.fileHandleForReading), [])
        accumulator.finish(.stdout, pipe.fileHandleForReading, limit: 1_000)
        XCTAssertEqual(accumulator.snapshot().0, "last words\nmore")
        // Nothing to read right now (the writer is still open) is an empty read, not a wait.
        let open = Pipe()
        XCTAssertEqual(accumulator.readChunk(.stderr, open.fileHandleForReading), [])
    }

    /// Many short commands that write right before they exit: the last read races the readability
    /// handler, and neither may crash, lose output or read a closed handle.
    func testManyShortCommandsKeepAllTheirOutput() async throws {
        let text = String(repeating: "0123456789abcdef", count: 512) // 8 KiB, written as the command exits
        for capped in [true, false] {
            try await withThrowingTaskGroup(of: String.self) { group in
                for _ in 0..<150 {
                    group.addTask {
                        let runner = capped ? CommandRunner(maxOutputBytes: 1_048_576) : CommandRunner()
                        return try await runner.execute(executablePath: "/usr/bin/printf", arguments: ["%s", text],
                                                        environment: nil, stdinData: nil, timeoutSeconds: 30).stdout
                    }
                }
                for try await output in group { XCTAssertEqual(output, text) }
            }
        }
    }

    /// ssh with a shared connection leaves its pipes with the master: a command that exits while
    /// something else still holds its output must not hang Låda, nor read past the cap.
    func testAnExitedCommandNeverWaitsForWhoeverStillHoldsItsOutput() async throws {
        let start = Date()
        let result = try await CommandRunner(maxOutputBytes: 65_536).execute(
            executablePath: "/bin/sh", arguments: ["-c", "sleep 20 & echo $! > \"$0\"; echo hi", pidFile("sleep").path],
            environment: nil, stdinData: nil, timeoutSeconds: 15)
        XCTAssertEqual(result.stdout, "hi\n")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)

        let flood = Date()
        let streamed = try? await CommandRunner(maxOutputBytes: 65_536).execute(
            executablePath: "/bin/sh", arguments: ["-c", "/usr/bin/yes & echo $! > \"$0\"; exit 0", pidFile("yes").path],
            environment: nil, stdinData: nil, timeoutSeconds: 15)
        XCTAssertLessThanOrEqual(streamed?.stdout.utf8.count ?? 0, 65_536 * 2)
        XCTAssertLessThan(Date().timeIntervalSince(flood), 5)

        // A plain command still gets all of its output.
        let big = try await CommandRunner().execute(executablePath: "/usr/bin/head", arguments: ["-c", "300000", "/dev/zero"],
                                                    environment: nil, stdinData: nil, timeoutSeconds: 15)
        XCTAssertEqual(big.stdout.utf8.count, 300_000)
    }

    func testTheLiveShellCapsAndFeedsTheScript() async throws {
        final class Recorder: CommandExecuting, @unchecked Sendable {
            var calls: [(String, [String], Data?)] = []
            func execute(executablePath: String, arguments: [String], environment: [String: String]?, stdinData: Data?,
                         timeoutSeconds: TimeInterval?) async throws -> CommandExecutionResult {
                calls.append((executablePath, arguments, stdinData))
                return CommandExecutionResult(executablePath: executablePath, redactedCommand: "", exitStatus: 0, stdout: "", stderr: "", durationMs: 0)
            }
            func stream(executablePath: String, arguments: [String], environment: [String: String]?,
                        onStdoutLine: @escaping @Sendable (String) -> Void, onStderrLine: @escaping @Sendable (String) -> Void) async throws -> CommandExecutionResult {
                fatalError("unused")
            }
        }
        let recorder = Recorder()
        let caps = LockedCaps()
        let shell = LiveVMGuestShell(executor: recorder, cappedExecutor: { caps.append($0); return recorder })
        let endpoint = VMSSHEndpoint(vmID: UUID(), host: "192.168.64.7", port: 22, user: "lada", privateKeyPath: "/k/id", knownHostsPath: "/k/kh")
        _ = try await shell.run(endpoint, ["ls", "/"], timeoutSeconds: 5, maxOutputBytes: 1234)
        XCTAssertEqual(caps.values, [1234])
        XCTAssertEqual(recorder.calls.first?.1.last, "/bin/sh -s")
        XCTAssertEqual(recorder.calls.first?.2, VMSSHCommand.script(["ls", "/"]))
        let calls = recorder.calls.count
        await shell.closeShared(controlPath: "/k/c/abc")
        XCTAssertEqual(recorder.calls.count, calls, "no socket there: no master to close")
        let socketFolder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-s-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: socketFolder) }
        let socket = socketFolder.appendingPathComponent("m").path
        FileManager.default.createFile(atPath: socket, contents: nil)
        await shell.closeShared(controlPath: socket)
        XCTAssertEqual(recorder.calls.last?.1.suffix(3), ["-O", "exit", "lada-vm"])
    }
}

final class VMKnownHostsTests: XCTestCase {
    private let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    func testForgetsOnlyThatVMsKeys() throws {
        let aliasA = VMSSHCommand.hostKeyAlias(a), aliasB = VMSSHCommand.hostKeyAlias(b)
        let text = """
        # Låda
        \(aliasA) ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAA
        [\(aliasA)]:2222 ecdsa-sha2-nistp256 AAAAE2VjZHNh
        \(aliasB) ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBB
        \(aliasA)x ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICCC

        """
        XCTAssertEqual(VMKnownHosts.removing(vmID: a, from: text), """
        # Låda
        \(aliasB) ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBB
        \(aliasA)x ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICCC

        """)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lada-kh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("known_hosts")
        try VMKnownHosts.forget(vmID: a, at: file) // no file yet: nothing to do
        try text.write(to: file, atomically: true, encoding: .utf8)
        try VMKnownHosts.forget(vmID: a, at: file)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("AAAAIAAA"))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }
}

// MARK: - Guest access and states

final class VMGuestAccessTests: XCTestCase {
    func testAccessIsCheckedAndStoredWithTheVM() throws {
        XCTAssertNil(VMGuestAccess(user: "lada").problem)
        XCTAssertNil(VMGuestAccess(user: "").problem, "empty = not set up, not wrong")
        XCTAssertNotNil(VMGuestAccess(user: "Lada").problem)
        XCTAssertNotNil(VMGuestAccess(user: "-x").problem)
        XCTAssertNotNil(VMGuestAccess(user: "lada", port: 70_000).problem)
        let vm = makeVM(1, access: VMGuestAccess(user: "lada", port: 2222, authorizedKey: QuickInstallSample.publicKey))
        let config = try XCTUnwrap(vm.config)
        let decoded = try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.guestAccess, config.guestAccess)
        // Configure's copy never overwrites guest access (it has its own save).
        var stale = config
        stale.guestAccess = nil
        XCTAssertEqual(stale.keepingManagedFields(of: config).guestAccess, config.guestAccess)
    }

    @MainActor
    func testGuestAccessChangesWhileTheVMRuns() async throws {
        let service = MockVirtualMachineService()
        let vm = makeVM(1, state: .stopped, access: nil)
        var config = try XCTUnwrap(vm.config)
        config.installerPath = "/tmp/installer.iso"
        try await service.create(config)
        XCTAssertNil(service.machine(vm.id)?.startedAt)
        let before = Date()
        try await service.start(id: vm.id)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(service.machine(vm.id)?.startedAt), before, "the service records when it started the VM")
        try await service.updateGuestAccess(id: vm.id, access: VMGuestAccess(user: "ubuntu", port: 22))
        XCTAssertEqual(service.machine(vm.id)?.config?.guestAccess?.user, "ubuntu")
        do {
            try await service.updateGuestAccess(id: vm.id, access: VMGuestAccess(user: "Not Valid"))
            XCTFail("an invalid user is refused")
        } catch {}
    }

    func testWhatBlocksSSHInPlainWords() {
        XCTAssertEqual(VMGuestState.blocker(vm: makeVM(1, state: .stopped), address: "192.168.64.2", keyProblem: nil), .notRunning)
        XCTAssertEqual(VMGuestState.blocker(vm: makeVM(1, state: .paused), address: "192.168.64.2", keyProblem: nil), .notRunning)
        XCTAssertEqual(VMGuestState.blocker(vm: makeVM(1, network: .none), address: nil, keyProblem: nil), .noNetwork)
        XCTAssertEqual(VMGuestState.blocker(vm: makeVM(1, access: nil), address: "192.168.64.2", keyProblem: nil), .noUser)
        if case .setupProblem = VMGuestState.blocker(vm: makeVM(1, access: VMGuestAccess(user: "Bad User")), address: "192.168.64.2", keyProblem: nil) {
        } else { XCTFail("a bad user is a setup problem") }
        XCTAssertEqual(VMGuestState.blocker(vm: makeVM(1), address: nil, keyProblem: nil), .waitingForAddress)
        XCTAssertEqual(VMGuestState.blocker(vm: makeVM(1), address: "192.168.64.2", keyProblem: "damaged"), .keyProblem("damaged"))
        XCTAssertNil(VMGuestState.blocker(vm: makeVM(1), address: "192.168.64.2", keyProblem: nil))
        for state: VMGuestState in [.notRunning, .noNetwork, .noUser, .waitingForAddress, .connecting, .connected, .noProcStats,
                                    .failed(VMSSHFailure.classify(exitStatus: 255, stderr: "Connection refused"))] {
            XCTAssertFalse(state.title.isEmpty)
            XCTAssertFalse(state.detail.isEmpty)
        }
    }
}

@MainActor
final class VMTelemetryTests: XCTestCase {
    private var vms: [VMSummary] = []
    private var addresses: [UUID: String] = [:]
    private let reader = MockVMProcessReader()
    private let shell = MockVMGuestShell()

    private func makeTelemetry(key: Result<(privateKey: String, knownHosts: String), VMSSHError> = .success(("/k/id_ed25519", "/k/known_hosts"))) -> VMTelemetry {
        VMTelemetry(reader: reader, shell: shell, machines: { [unowned self] in self.vms },
                    addresses: { [unowned self] in self.addresses }, sshKey: { key })
    }

    private func usage(_ cpuSeconds: Double, footprint: UInt64) -> VMProcessUsage {
        VMProcessUsage(cpuNanoseconds: UInt64(cpuSeconds * 1e9), physFootprint: footprint, diskReadBytes: 0, diskWrittenBytes: 0)
    }

    func testMacSideNumbersPerVMAndInTotal() async {
        let one = makeVM(1, cpus: 2), two = makeVM(2, cpus: 2)
        vms = [one]
        let telemetry = makeTelemetry()
        let t0 = Date(timeIntervalSince1970: 1000)
        reader.set([process(100, at: 999)], usages: [100: usage(10, footprint: 1 << 30)])
        await telemetry.tick(now: t0)
        reader.set([process(100, at: 999)], usages: [100: usage(12, footprint: 1 << 30)])
        await telemetry.tick(now: t0.addingTimeInterval(2))
        XCTAssertEqual(telemetry.host[one.id]?.last?.cpuPercent ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(telemetry.total.last?.cpuCores ?? -1, 1, accuracy: 0.001)

        // A second VM starts: its process is matched on the next reading.
        vms = [one, two]
        reader.set([process(100, at: 999), process(200, at: 1003)], usages: [100: usage(14, footprint: 1 << 30), 200: usage(1, footprint: 1 << 29)])
        await telemetry.tick(now: t0.addingTimeInterval(4))
        reader.set([process(100, at: 999), process(200, at: 1003)], usages: [100: usage(16, footprint: 1 << 30), 200: usage(2, footprint: 1 << 29)])
        await telemetry.tick(now: t0.addingTimeInterval(6))
        XCTAssertEqual(telemetry.host[two.id]?.last?.cpuPercent ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(telemetry.total.last?.cpuPercent ?? -1, 37.5, accuracy: 0.001, "1.5 cores of 4 vCPUs")
        XCTAssertEqual(telemetry.total.last?.memoryBytes, (1 << 30) + (1 << 29))
        XCTAssertTrue(telemetry.unmatched.isEmpty)

        // Both stop: their histories go.
        vms = []
        reader.set([], usages: [:])
        await telemetry.tick(now: t0.addingTimeInterval(8))
        XCTAssertTrue(telemetry.host.isEmpty)
        XCTAssertTrue(telemetry.total.isEmpty)
    }

    func testGuestStatesFromWaitingToConnected() async {
        let vm = makeVM(1)
        vms = [vm]
        let telemetry = makeTelemetry()
        XCTAssertEqual(telemetry.guestState(for: vm.id), .waitingForAddress)
        addresses = [vm.id: "192.168.64.9"]
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connecting)
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connected)
        XCTAssertNil(telemetry.guest[vm.id], "one reading: no rate yet")
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(telemetry.guest[vm.id]?.count, 1)
        XCTAssertEqual(shell.commands.last, VMGuestProc.command)
        if case .success(let endpoint) = telemetry.endpoint(for: vm.id) {
            XCTAssertEqual(endpoint.user, "lada")
            XCTAssertEqual(endpoint.host, "192.168.64.9")
        } else { XCTFail("endpoint") }
    }

    /// A read cancelled because sampling stopped isn't a failed connection: no error shown and
    /// no wait before the next try.
    func testACancelledReadIsNotAFailure() async throws {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        shell.thrown = CancellationError()
        let telemetry = makeTelemetry()
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connecting)
        let tries = shell.commands.count
        shell.thrown = nil
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        XCTAssertGreaterThan(shell.commands.count, tries, "no retry delay")
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connected)
    }

    /// Sampling stopped while a read was under way: its late answer isn't recorded either.
    func testAReadCancelledMidFlightIsNotRecorded() async throws {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        shell.failure = "lada@192.168.64.9: Permission denied (publickey)."
        shell.delay = .seconds(5)
        let telemetry = makeTelemetry()
        let tick = Task { await telemetry.tick(now: Date(timeIntervalSince1970: 0)) }
        for _ in 0..<10_000 where shell.commands.isEmpty { await Task.yield() }
        XCTAssertFalse(shell.commands.isEmpty, "the read started")
        tick.cancel()
        await tick.value
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connecting, "no failure recorded")
        shell.failure = nil
        shell.delay = nil
        let tries = shell.commands.count
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        XCTAssertGreaterThan(shell.commands.count, tries, "no retry delay")
    }

    func testAFailedConnectionSaysWhyAndWaitsBeforeTryingAgain() async throws {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        shell.failure = "lada@192.168.64.9: Permission denied (publickey)."
        let telemetry = makeTelemetry()
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        guard case .failed(let failure) = telemetry.guestState(for: vm.id) else { return XCTFail("failed state") }
        XCTAssertEqual(failure.kind, .keyRefused)
        let tries = shell.commands.count
        shell.failure = nil
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(shell.commands.count, tries, "waits before the next try")
        telemetry.retryNow(vm.id)
        await telemetry.tick(now: Date(timeIntervalSince1970: 4))
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connected)
    }

    func testAMacOSGuestHasNoProcNumbers() async {
        let vm = makeVM(1, kind: .macOS)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        shell.procOverride = "head: /proc/stat: No such file or directory\n"
        let telemetry = makeTelemetry()
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(telemetry.guestState(for: vm.id), .noProcStats)
        XCTAssertTrue(telemetry.guestState(for: vm.id).isConnected)
        if case .success(let endpoint) = telemetry.endpoint(for: vm.id) {
            XCTAssertEqual(endpoint.homeFolder, "/Users/lada", "Files offers a Mac's home folder")
        } else { XCTFail("endpoint") }
    }

    func testTheKeyIsLoadedBySamplingNotByViewsAndAFailureWaitsForRetry() async {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        var loads = 0
        var key: Result<(privateKey: String, knownHosts: String), VMSSHError> = .failure(VMSSHError(message: "Låda's SSH private key is damaged"))
        let telemetry = VMTelemetry(reader: reader, shell: shell, machines: { [unowned self] in self.vms },
                                    addresses: { [unowned self] in self.addresses }, sshKey: { loads += 1; return key })
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connecting)
        _ = telemetry.endpoint(for: vm.id)
        XCTAssertEqual(loads, 0, "showing the state doesn't load or make the key")
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(telemetry.guestState(for: vm.id), .keyProblem("Låda's SSH private key is damaged"))
        XCTAssertEqual(loads, 1, "a failure isn't retried every reading")
        key = .success(("/k/id_ed25519", "/k/known_hosts"))
        telemetry.retryNow(vm.id)
        await telemetry.tick(now: Date(timeIntervalSince1970: 4))
        XCTAssertEqual(loads, 2)
        XCTAssertEqual(telemetry.guestState(for: vm.id), .connected)
    }

    func testSwitchingVMPagesKeepsSamplingAndConnections() async {
        let telemetry = makeTelemetry()
        telemetry.stopGrace = .seconds(60)
        telemetry.attach()
        telemetry.detach() // the old page goes…
        XCTAssertTrue(telemetry.isSampling, "…and the next one comes within the grace time")
        telemetry.attach()
        XCTAssertTrue(telemetry.isSampling)
        telemetry.stopGrace = .zero
        telemetry.detach()
        XCTAssertFalse(telemetry.isSampling)
    }

    func testAViewWatchesForExactlyAsLongAsItsTaskRuns() async {
        let telemetry = makeTelemetry()
        telemetry.stopGrace = .zero
        let first = Task { await telemetry.watch() }
        let second = Task { await telemetry.watch() }
        for _ in 0..<50 where !telemetry.isSampling { await Task.yield() }
        XCTAssertTrue(telemetry.isSampling)
        first.cancel()
        await first.value
        XCTAssertTrue(telemetry.isSampling, "the other view still watches")
        second.cancel()
        await second.value
        XCTAssertFalse(telemetry.isSampling)
    }

    func testTheSocketFolderIsTriedAgainUntilItExists() async {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        var folder: URL?
        let telemetry = VMTelemetry(reader: reader, shell: shell, machines: { [unowned self] in self.vms },
                                    addresses: { [unowned self] in self.addresses }, sshKey: { .success(("/k/id_ed25519", "/k/known_hosts")) },
                                    controlFolder: { folder })
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        if case .success(let endpoint) = telemetry.endpoint(for: vm.id) { XCTAssertNil(endpoint.controlPath) }
        folder = URL(fileURLWithPath: "/k/c")
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        if case .success(let endpoint) = telemetry.endpoint(for: vm.id) { XCTAssertNotNil(endpoint.controlPath) } else { XCTFail("endpoint") }
    }

    func testSamplingRunsOnlyWhileAViewShowsIt() {
        let telemetry = makeTelemetry()
        telemetry.stopGrace = .zero
        XCTAssertFalse(telemetry.isSampling)
        telemetry.attach()
        telemetry.attach()
        XCTAssertTrue(telemetry.isSampling)
        telemetry.detach()
        XCTAssertTrue(telemetry.isSampling, "another view still shows the numbers")
        telemetry.detach()
        XCTAssertFalse(telemetry.isSampling)
        telemetry.detach()
        telemetry.attach()
        XCTAssertTrue(telemetry.isSampling, "an extra detach doesn't go below zero")
        telemetry.detach()
    }

    func testTheGuestReadIsCappedAndSharesOneConnectionUntilTheVMStops() async throws {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        let telemetry = VMTelemetry(reader: reader, shell: shell, machines: { [unowned self] in self.vms },
                                    addresses: { [unowned self] in self.addresses }, sshKey: { .success(("/k/id_ed25519", "/k/known_hosts")) },
                                    controlFolder: { URL(fileURLWithPath: "/k/c") })
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(shell.caps, [VMGuestProc.maxOutputBytes])
        XCTAssertEqual(VMGuestProc.maxOutputBytes, 1_048_576)
        guard case .success(let endpoint) = telemetry.endpoint(for: vm.id) else { return XCTFail("endpoint") }
        XCTAssertEqual(endpoint.controlPath, VMSSHCommand.controlPath(in: URL(fileURLWithPath: "/k/c"), vmID: vm.id))
        vms = [makeVM(1, state: .stopped)]
        await telemetry.tick(now: Date(timeIntervalSince1970: 2))
        for _ in 0..<50 where shell.closed.isEmpty { await Task.yield() }
        XCTAssertEqual(shell.closed, [endpoint.controlPath].compactMap { $0 }, "the VM stopped: its connection closes")
    }

    func testVMsAlreadyRunningArePairedByTheirStartTimes() async {
        var one = makeVM(1), two = makeVM(2)
        one.startedAt = Date(timeIntervalSince1970: 100)
        two.startedAt = Date(timeIntervalSince1970: 200)
        vms = [one, two]
        reader.set([process(10, at: 101), process(20, at: 201)], usages: [10: usage(1, footprint: 1), 20: usage(1, footprint: 2)])
        let telemetry = makeTelemetry()
        // Sampling begins long after both started.
        await telemetry.tick(now: Date(timeIntervalSince1970: 1000))
        XCTAssertTrue(telemetry.unmatched.isEmpty)
    }

    func testAnUnusableKeyIsShown() async {
        let vm = makeVM(1)
        vms = [vm]
        addresses = [vm.id: "192.168.64.9"]
        let telemetry = makeTelemetry(key: .failure(VMSSHError(message: "Låda's SSH private key is damaged")))
        await telemetry.tick(now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(telemetry.guestState(for: vm.id), .keyProblem("Låda's SSH private key is damaged"))
    }
}

/// The Files tab over SSH runs argv commands through `ssh` and copies through `scp`.
@MainActor
final class VMWorkspaceLifetimeTests: XCTestCase {
    func testShellsEndOnlyWhenTheVMReallyStops() {
        XCTAssertFalse(VMWorkspaceStore.endsShell(.paused), "a paused VM resumes with its shell")
        XCTAssertFalse(VMWorkspaceStore.endsShell(.saving), "a snapshot saves and goes on")
        XCTAssertFalse(VMWorkspaceStore.endsShell(.running))
        XCTAssertTrue(VMWorkspaceStore.endsShell(.stopped))
    }

    func testOnlyAChangeOfVMsOrStatesReconciles() {
        let store = VMWorkspaceStore()
        var vm = makeVM(3)
        store.reconcile(with: [vm])
        XCTAssertEqual(store.reconciles, 1)
        vm.progress = 0.5
        store.reconcile(with: [vm])
        XCTAssertEqual(store.reconciles, 1, "a progress tick changes nothing that matters")
        vm.state = .paused
        store.reconcile(with: [vm])
        XCTAssertEqual(store.reconciles, 2)
        store.reconcile(with: [])
        XCTAssertEqual(store.reconciles, 3)
    }

    /// A workspace opened after the last reconcile (for a VM that's gone) is still checked.
    func testANewWorkspaceIsCheckedEvenIfNoStateChanged() {
        let store = VMWorkspaceStore()
        let vm = makeVM(5)
        store.reconcile(with: [vm])
        let gone = UUID()
        _ = store.workspace(for: gone)
        store.reconcile(with: [vm])
        XCTAssertFalse(store.ids.contains(gone))
    }

    /// A VM deleted in Låda loses its workspace at once, and a page still drawn for it afterwards
    /// doesn't keep a new one; the same id listed again (put back from the Trash) gets one.
    func testADeletedVMsWorkspaceIsNotKept() {
        let store = VMWorkspaceStore()
        let vm = makeVM(6)
        store.reconcile(with: [vm])
        _ = store.workspace(for: vm.id)
        store.forgetDeleted(vm.id)
        XCTAssertFalse(store.ids.contains(vm.id))
        _ = store.workspace(for: vm.id)
        XCTAssertFalse(store.ids.contains(vm.id), "drawn after the delete: not kept")
        let orphan = store.workspace(for: vm.id)
        store.reconcile(with: [makeVM(8)])
        XCTAssertTrue(store.workspace(for: vm.id) === orphan, "another VM's change keeps it")
        let other = UUID()
        store.forgetDeleted(other)
        _ = store.workspace(for: other)
        XCTAssertFalse(store.workspace(for: vm.id) === orphan, "only the last deleted VM's page keeps one")
        store.reconcile(with: [vm])
        _ = store.workspace(for: vm.id)
        XCTAssertTrue(store.ids.contains(vm.id), "listed again: kept")
    }

    /// The VM page needn't be open: AppState reconciles the shells whenever the VM list changes.
    func testAGoneVMsWorkspaceGoesWithoutItsPageOpen() async throws {
        let state = AppState(preferences: AppPreferences(), injectedService: MockContainerRuntimeService())
        let service = try XCTUnwrap(state.virtualMachines as? MockVirtualMachineService)
        var config = try XCTUnwrap(makeVM(7, state: .stopped, access: nil).config)
        config.installerPath = "/tmp/installer.iso"
        try await service.create(config)
        _ = state.vmWorkspaces.workspace(for: config.id)
        XCTAssertTrue(state.vmWorkspaces.ids.contains(config.id))
        try await service.delete(id: config.id)
        for _ in 0..<100 where state.vmWorkspaces.ids.contains(config.id) { await Task.yield() }
        XCTAssertFalse(state.vmWorkspaces.ids.contains(config.id))
    }
}

final class VMChartsSumTests: XCTestCase {
    private func sample(_ t: TimeInterval, _ memory: UInt64) -> VMGuestSample {
        VMGuestSample(timestamp: Date(timeIntervalSince1970: t), cpuPercent: 0, cpuCount: 1, memoryUsedBytes: memory, memoryTotalBytes: 100,
                      rxBps: Double(memory), txBps: 0, readBps: 0, writeBps: 0, totalRxBytes: memory, totalTxBytes: 0)
    }

    /// A VM whose reading came late at one tick keeps counting (its last value), so the total
    /// doesn't dip; a VM counts only from its first reading on.
    func testAMissedReadingDoesNotDipTheTotal() {
        let a = [sample(0, 10), sample(2, 10), sample(4, 10)]
        let b = [sample(0, 5), sample(4, 5)]      // missed the reading at 2
        let c = [sample(2, 1), sample(4, 1)]      // started later
        let summed = VMCharts.summed([a, b, c])
        XCTAssertEqual(summed.map(\.memoryUsedBytes), [15, 16, 16])
        XCTAssertEqual(summed.map(\.rxBps), [15, 16, 16])
    }

    /// How long a reading may stand in comes from that VM's own spacing (median × 1.5), not a
    /// fixed 2 s: a VM read every 5 s isn't dropped between its readings.
    func testTheToleranceFollowsEachVMsOwnSpacing() {
        let a = stride(from: 0.0, through: 20, by: 2).map { sample($0, 10) }
        let b = [sample(0, 5), sample(5, 5), sample(10, 5), sample(20, 5)] // every 5 s, then a gap
        let summed = VMCharts.summed([a, b])
        let at = Dictionary(uniqueKeysWithValues: summed.map { ($0.timestamp.timeIntervalSince1970, $0.memoryUsedBytes) })
        XCTAssertEqual(at[2], 15, "2 s after b's reading, within its 6 s (7.5 s, capped)")
        XCTAssertEqual(at[16], 15, "6 s after")
        XCTAssertEqual(at[18], 10, "8 s after: more than one of b's readings missed")
    }

    /// Only one missing reading is bridged: after that, the VM's old numbers aren't shown as now.
    func testALongGapIsNotFilledWithOldNumbers() {
        let a = stride(from: 0.0, through: 10, by: 2).map { sample($0, 10) }
        let b = [sample(0, 5), sample(2, 5), sample(4, 5), sample(10, 5)] // every 2 s, then missed 6 and 8
        let summed = VMCharts.summed([a, b])
        XCTAssertEqual(summed.map(\.memoryUsedBytes), [15, 15, 15, 15, 10, 15], "6 bridged (one missed), 8 not")
    }

    /// A VM read only every 30 s (its readings kept failing) isn't stretched over 45 s: the
    /// stand-in is capped at 3 sampling intervals (6 s).
    func testASlowVMIsNotBridgedForLong() {
        let a = stride(from: 0.0, through: 60, by: 2).map { sample($0, 10) }
        let b = [sample(0, 5), sample(30, 5), sample(60, 5)]
        let summed = VMCharts.summed([a, b])
        let at = Dictionary(uniqueKeysWithValues: summed.map { ($0.timestamp.timeIntervalSince1970, $0.memoryUsedBytes) })
        XCTAssertEqual(at[6], 15, "within 6 s")
        XCTAssertEqual(at[8], 10, "8 s after: not current any more")
        XCTAssertEqual(at[28], 10)
        XCTAssertEqual(at[30], 15)
    }
}

final class VMHomeFolderTests: XCTestCase {
    func testRootsHomeIsSlashRoot() {
        XCTAssertEqual(VMSSHEndpoint.homeFolder(user: "root"), "/root")
        XCTAssertEqual(VMSSHEndpoint.homeFolder(user: "lada"), "/home/lada")
        XCTAssertEqual(VMSSHEndpoint.homeFolder(user: "lada", macOS: true), "/Users/lada")
        XCTAssertEqual(VMSSHEndpoint.homeFolder(user: "root", macOS: true), "/var/root")
    }

    func testTheHomeFolderFollowsTheGuestKind() {
        let mac = VMSSHEndpoint(vmID: UUID(), host: "192.168.64.4", port: 22, user: "lada", privateKeyPath: "/k/id",
                                knownHostsPath: "/k/kh", macOSGuest: true)
        XCTAssertEqual(mac.homeFolder, "/Users/lada")
        let linux = VMSSHEndpoint(vmID: UUID(), host: "192.168.64.5", port: 22, user: "lada", privateKeyPath: "/k/id", knownHostsPath: "/k/kh")
        XCTAssertEqual(linux.homeFolder, "/home/lada")
    }
}

final class VMSSHFileTransportTests: XCTestCase {
    func testListingAndFailures() async throws {
        let shell = MockVMGuestShell()
        let endpoint = VMSSHEndpoint(vmID: UUID(), host: "192.168.64.9", port: 22, user: "lada", privateKeyPath: "/k", knownHostsPath: "/kh")
        let ops = ContainerFileOperations(transport: VMSSHFileTransport(shell: shell, endpoint: endpoint))
        let entries = try await ops.listDirectory("/home/lada")
        XCTAssertEqual(shell.commands.last, ["ls", "-la", "/home/lada"])
        XCTAssertTrue(entries.contains { $0.name == "projects" && $0.isDirectory })
        let data = try await ops.readData("/home/lada/.bashrc")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "Sandbox file /home/lada/.bashrc\n")
        shell.failure = "ssh: connect to host 192.168.64.9 port 22: Connection refused"
        do {
            _ = try await ops.listDirectory("/")
            XCTFail("ssh failure is an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("SSH server"), error.localizedDescription)
        }
    }
}
