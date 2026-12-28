#if os(macOS)
import Foundation

/// What was read of files, kept for as long as each file stays as it was:
/// the host looks at the agents' files every few seconds, and nearly all of
/// them have not changed since (PERF-22).
final class FileCache<Value>: @unchecked Sendable {
    /// What tells that a file changed: when it was written, to the
    /// nanosecond, and its size. Asked of the file system each time, not of
    /// what a URL remembers.
    private static func stamp(of path: String) -> [Int]? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, Int(info.st_size)]
    }

    /// Past this many files all are forgotten and read once more: more than
    /// one listing reads of an agent.
    private static var most: Int { 2000 }

    private let lock = NSLock()
    private var kept: [String: (stamp: [Int], value: Value)] = [:]

    /// What `read` made of the file when it was last as it is now. The
    /// stamp is taken first: a file written meanwhile is read again.
    func value(of path: String, read: () -> Value) -> Value {
        guard let stamp = Self.stamp(of: path) else { return read() }
        lock.lock()
        let known = kept[path]
        lock.unlock()
        if let known, known.stamp == stamp { return known.value }
        let value = read()
        lock.lock()
        if kept.count >= Self.most { kept.removeAll() }
        kept[path] = (stamp, value)
        lock.unlock()
        return value
    }
}
#endif
