import Darwin
import Foundation

/// Guarantees a single running Orbital per configuration directory.
///
/// Two instances sharing one `config.json` would overwrite each other's edits, both register the global shortcut,
/// and show two menu bar icons. The lock is an advisory `flock` on `<configDirectory>/.orbital.lock`; the kernel
/// releases it automatically when the process exits (including crashes), so a stale lock can never block startup.
public final class SingleInstanceLock {
    public static let lockFilename = ".orbital.lock"
    /// Posted (with the configuration directory path as object) to ask the running instance to open its launcher.
    public static let activateRunningInstanceNotification = Notification.Name("local.orbital.launcher.activate-running-instance")

    private let fileDescriptor: Int32
    public let lockFileURL: URL

    private init(fileDescriptor: Int32, lockFileURL: URL) {
        self.fileDescriptor = fileDescriptor
        self.lockFileURL = lockFileURL
    }

    deinit {
        flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
    }

    /// Takes the lock for `configDirectory`, creating the directory if needed.
    /// - Returns: The held lock (keep it alive for the life of the app), or `nil` if another process holds it.
    public static func acquire(configDirectory: URL) -> SingleInstanceLock? {
        try? FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let lockURL = configDirectory.appendingPathComponent(lockFilename, isDirectory: false)
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            // If the lock file can't be created (e.g. read-only location), don't block startup.
            return SingleInstanceLock(fileDescriptor: open("/dev/null", O_RDONLY), lockFileURL: lockURL)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        // Record the owner for diagnostics (`cat .orbital.lock`); the lock itself is the flock, not this content.
        let owner = "\(ProcessInfo.processInfo.processIdentifier)\n"
        ftruncate(descriptor, 0)
        _ = owner.withCString { write(descriptor, $0, strlen($0)) }
        return SingleInstanceLock(fileDescriptor: descriptor, lockFileURL: lockURL)
    }

    /// Asks the instance that owns `configDirectory` to open its launcher (so launching Orbital again still does
    /// something visible) before this duplicate exits.
    public static func notifyRunningInstance(configDirectory: URL) {
        DistributedNotificationCenter.default().postNotificationName(
            activateRunningInstanceNotification,
            object: configDirectory.standardizedFileURL.path,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
