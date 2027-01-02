#if os(macOS)
import Darwin
import Foundation

/// The TCP ports that programs started from some processes listen on: the
/// web servers a session runs, and not the user's databases.
enum ListeningPorts {
    static func of(descendantsOf roots: [pid_t]) -> Set<Int> {
        var ports: Set<Int> = []
        for pid in descendants(of: roots) { ports.formUnion(listening(pid)) }
        return ports
    }

    private static func descendants(of roots: [pid_t]) -> Set<pid_t> {
        var children: [pid_t: [pid_t]] = [:]
        for pid in all() {
            if let parent = ProcessNames.parent(of: pid) { children[parent, default: []].append(pid) }
        }
        var found = Set(roots), next = roots
        while let pid = next.popLast() {
            for child in children[pid] ?? [] where found.insert(child).inserted { next.append(child) }
        }
        return found
    }

    private static func all() -> [pid_t] {
        // Some more than there are now: others may start meanwhile.
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return Array(pids.prefix(Int(max(count, 0))))
    }

    private static func listening(_ pid: pid_t) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, size)
        return files.prefix(Int(max(filled, 0)) / MemoryLayout<proc_fdinfo>.stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size, info.psi.soi_kind == Int32(SOCKINFO_TCP),
                info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
            else { return nil }
            return Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)))
        }
    }
}
#endif
