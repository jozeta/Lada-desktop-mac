import Foundation

/// Runs async operations one at a time per key (a VM's USB attach, detach, unplug handling and
/// Save State's unplugging), in the order they arrive; different keys don't wait for each other.
/// An operation's error goes to its caller only: the next one still runs.
@MainActor
final class SerialGate<Key: Hashable & Sendable> {
    private var tails: [Key: Task<Void, Never>] = [:]

    /// An operation for `key` is running or waiting.
    func isBusy(_ key: Key) -> Bool { tails[key] != nil }

    func run<T: Sendable>(_ key: Key, _ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tails[key]
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            return try await body()
        }
        let tail = Task { @MainActor in _ = await task.result }
        tails[key] = tail
        let result = await task.result
        if tails[key] == tail { tails[key] = nil }
        return try result.get()
    }
}

/// The check after every await in a USB operation: it writes state only while the VM is still the
/// instance it started with (not stopped and released, not started again) and, for a device,
/// while the device is still listed with it. Otherwise the operation stops without writing.
enum VMUSBGuard {
    static func mayWrite(startedWith started: AnyObject, current: AnyObject?, deviceListed: Bool = true) -> Bool {
        guard let current, current === started else { return false }
        return deviceListed
    }
}

/// A device on a VM, for the set of devices whose leaving is being handled.
struct VMUSBDeviceKey: Hashable, Sendable {
    let vm: UUID
    let device: UInt64
}

/// Devices that left Låda's list while their VM was paused (a paused VM can't detach): handled
/// when the VM resumes, forgotten when it stops (the VM lets go of them then).
struct VMUSBPendingLeaves {
    private var keys: Set<VMUSBDeviceKey> = []

    /// Returns whether it was new.
    @discardableResult
    mutating func `defer`(_ key: VMUSBDeviceKey) -> Bool { keys.insert(key).inserted }

    /// The VM's devices, removed from the set.
    mutating func take(vm: UUID) -> [UInt64] {
        let mine = keys.filter { $0.vm == vm }
        keys.subtract(mine)
        return mine.map(\.device)
    }

    mutating func forget(vm: UUID) { _ = take(vm: vm) }
}
