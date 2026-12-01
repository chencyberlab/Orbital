import Darwin
import Foundation

/// Answers "could touching this path block for a long time?" without touching the path.
///
/// File-system calls on a network share (SMB, AFP, NFS, WebDAV) or an automount whose server has gone away can
/// block the calling thread for tens of seconds. This reads the kernel's cached mount table with
/// `getfsstat(MNT_NOWAIT)` — which never waits on a server — and checks the volume that holds the path.
public enum VolumeInfo {
    struct Mount: Equatable {
        let path: String
        let isSlow: Bool
    }

    /// Mount table snapshot, refreshed at most every couple of seconds (volumes come and go rarely).
    private final class MountTableCache: @unchecked Sendable {
        private let lock = NSLock()
        private var snapshot: (mounts: [Mount], takenAt: Date)?

        func mounts() -> [Mount] {
            lock.lock()
            defer { lock.unlock() }
            if let snapshot, Date().timeIntervalSince(snapshot.takenAt) < 2 {
                return snapshot.mounts
            }
            let fresh = VolumeInfo.readMountTable()
            snapshot = (fresh, Date())
            return fresh
        }
    }

    private static let cache = MountTableCache()

    /// True when `path` lives on a network volume or an automount, where file-system calls may hang.
    /// Paths on local disks — and paths whose volume is not mounted at all — return false, because checking
    /// those is fast.
    public static func isOnSlowVolume(_ path: String) -> Bool {
        mount(containing: path, in: cache.mounts())?.isSlow ?? false
    }

    /// Mount point of the volume holding `path`, from the cached mount table (no file-system access).
    public static func mountPoint(containing path: String) -> String? {
        mount(containing: path, in: cache.mounts())?.path
    }

    /// The most specific mount whose mount point contains `path` (pure string matching, no file-system access).
    static func mount(containing path: String, in mounts: [Mount]) -> Mount? {
        var best: Mount?
        for mount in mounts {
            let contains = mount.path == "/" || path == mount.path || path.hasPrefix(mount.path + "/")
            if contains, mount.path.count > (best?.path.count ?? -1) {
                best = mount
            }
        }
        return best
    }

    private static func readMountTable() -> [Mount] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        // A little slack in case a volume is mounted between the two calls. (`statfs` is a plain C struct that
        // `getfsstat` fills in; only the entries it reports as filled are read.)
        let capacity = Int(count) + 8
        let buffer = UnsafeMutablePointer<statfs>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        let filled = getfsstat(buffer, Int32(MemoryLayout<statfs>.stride * capacity), MNT_NOWAIT)
        guard filled > 0 else { return [] }

        return UnsafeBufferPointer(start: buffer, count: Int(min(filled, Int32(capacity)))).map { fs in
            let mountPoint = withUnsafeBytes(of: fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let fsType = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let isLocal = (fs.f_flags & UInt32(MNT_LOCAL)) != 0
            return Mount(path: mountPoint, isSlow: !isLocal || fsType == "autofs")
        }
    }
}
