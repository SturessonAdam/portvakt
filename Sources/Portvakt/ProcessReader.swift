import Darwin
import Foundation

/// Identifies one process instance: a PID plus its start time, so a reused PID is never mistaken for the original.
nonisolated struct ProcessStamp: Sendable, Hashable {
    let pid: pid_t
    let seconds: UInt64
    let micros: UInt64

    var date: Date { Date(timeIntervalSince1970: Double(seconds) + Double(micros) / 1_000_000) }
}

/// A process owned by the current user, as the kernel reports it.
nonisolated struct ProcessRecord: Sendable {
    let pid: pid_t
    let ppid: pid_t
    let stamp: ProcessStamp
    let name: String
    let path: String
    let arguments: [String]
    let residentBytes: UInt64

    var start: Date { stamp.date }

    /// The executable's file name, falling back to the kernel's short name.
    var executable: String {
        let base = (path as NSString).lastPathComponent
        return base.isEmpty ? name : base
    }
}

nonisolated struct ProcessSnapshot: Sendable {
    let takenAt: Date
    let processes: [pid_t: ProcessRecord]
    let children: [pid_t: [pid_t]]
    let listeningPorts: [pid_t: [Int]]
    let workingDirectories: [pid_t: String]
}

/// Reads the current user's processes through libproc. No subprocesses and no root needed.
nonisolated enum ProcessReader {
    static func snapshot() -> ProcessSnapshot {
        var argumentBuffer = [UInt8](repeating: 0, count: argumentMax())
        var processes: [pid_t: ProcessRecord] = [:]
        var children: [pid_t: [pid_t]] = [:]
        var ports: [pid_t: [Int]] = [:]
        var directories: [pid_t: String] = [:]

        for pid in pids(ownedBy: getuid()) {
            guard let record = record(for: pid, argumentBuffer: &argumentBuffer) else { continue }
            processes[pid] = record
            children[record.ppid, default: []].append(pid)
            let listening = listeningPorts(of: pid)
            if !listening.isEmpty { ports[pid] = listening }
            if let directory = workingDirectory(of: pid) { directories[pid] = directory }
        }
        return ProcessSnapshot(
            takenAt: .now,
            processes: processes,
            children: children,
            listeningPorts: ports,
            workingDirectories: directories
        )
    }

    /// Whether the stamped process is still running (and not a zombie waiting to be reaped).
    static func isAlive(_ stamp: ProcessStamp) -> Bool {
        guard let info = bsdInfo(stamp.pid) else { return false }
        return info.pbi_start_tvsec == stamp.seconds
            && info.pbi_start_tvusec == stamp.micros
            && info.pbi_status != zombieStatus
    }

    // MARK: - libproc

    /// `SZOMB` in <sys/proc.h>.
    private static let zombieStatus: UInt32 = 5

    private static func pids(ownedBy uid: uid_t) -> [pid_t] {
        let needed = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.stride + 32)
        let written = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(UInt32(PROC_UID_ONLY), uid, buffer.baseAddress, Int32(buffer.count))
        }
        guard written > 0 else { return [] }
        return pids.prefix(Int(written) / MemoryLayout<pid_t>.stride).filter { $0 > 0 }
    }

    private static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func record(for pid: pid_t, argumentBuffer: inout [UInt8]) -> ProcessRecord? {
        guard let info = bsdInfo(pid), info.pbi_status != zombieStatus else { return nil }
        let shortName = withUnsafeBytes(of: info.pbi_name) { string(fromCBytes: $0) }
        let commandName = withUnsafeBytes(of: info.pbi_comm) { string(fromCBytes: $0) }

        var pathBuffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathLength = pathBuffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        let path = pathLength > 0 ? String(decoding: pathBuffer.prefix(Int(pathLength)), as: UTF8.self) : ""

        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        let resident = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize ? task.pti_resident_size : 0

        return ProcessRecord(
            pid: pid,
            ppid: pid_t(bitPattern: info.pbi_ppid),
            stamp: ProcessStamp(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec),
            name: shortName.isEmpty ? commandName : shortName,
            path: path,
            arguments: arguments(of: pid, buffer: &argumentBuffer),
            residentBytes: resident
        )
    }

    private static func argumentMax() -> Int {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctl(&mib, 2, &value, &size, nil, 0) == 0 && value > 0 ? Int(value) : 1 << 20
    }

    /// argv as the kernel holds it (`KERN_PROCARGS2`: argc, exec path, padding, then argv strings).
    private static func arguments(of pid: pid_t, buffer: inout [UInt8]) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        let status = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard status == 0, size > MemoryLayout<Int32>.size else { return [] }

        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }  // executable path
        while index < size, buffer[index] == 0 { index += 1 }  // padding

        var result: [String] = []
        result.reserveCapacity(max(argc, 0))
        while result.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { string(fromCBytes: $0) }
        return path.isEmpty ? nil : path
    }

    /// TCP ports the process is listening on (IPv4 and IPv6, deduplicated).
    private static func listeningPorts(of pid: pid_t) -> [Int] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let written = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard written > 0 else { return [] }

        var ports = Set<Int>()
        for descriptor in descriptors.prefix(Int(written) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_kind == SOCKINFO_TCP
            else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            // The port is stored in network byte order in the low 16 bits.
            let networkOrder = UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)
            ports.insert(Int(UInt16(bigEndian: networkOrder)))
        }
        return ports.sorted()
    }

    private static func string(fromCBytes bytes: UnsafeRawBufferPointer) -> String {
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        return String(decoding: bytes[..<end], as: UTF8.self)
    }
}
