import Darwin
import Foundation
import os

/// Замер холодного старта: от запуска процесса до первой миниатюры в сетке (галерея интерактивна).
/// Пишется в журнал (`log stream --predicate 'subsystem == "com.alfapine.divecolorcorrector"'`)
/// и в stdout при `AQUA_TIMING=1`.
@MainActor
enum LaunchMetrics {
    private static var reported = false
    static let log = Logger(subsystem: "com.alfapine.divecolorcorrector", category: "launch")

    /// Время с момента запуска процесса (sysctl `kp_proc.p_starttime`), с.
    static func secondsSinceProcessStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return Date().timeIntervalSince1970 - started
    }

    /// Промежуточная отметка (только при `AQUA_TIMING=1`).
    static func mark(_ name: String) {
        guard ProcessInfo.processInfo.environment["AQUA_TIMING"] != nil, let seconds = secondsSinceProcessStart() else { return }
        print(String(format: "[timing] %@ %.3f s", name, seconds))
    }

    static func firstThumbnailShown() {
        guard !reported, let seconds = secondsSinceProcessStart() else { return }
        reported = true
        log.info("cold start → first thumbnail: \(seconds, format: .fixed(precision: 3)) s")
        if ProcessInfo.processInfo.environment["AQUA_TIMING"] != nil {
            print(String(format: "[timing] cold start → first thumbnail %.3f s", seconds))
        }
    }

    /// Память процесса (`phys_footprint`, как в Xcode и `footprint`), МБ.
    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Отметка памяти в журнал (замер открытия и закрытия редактора видео), при `AQUA_TIMING=1` — и в stdout.
    static func logFootprint(_ event: String) {
        let mb = footprintMB()
        log.info("footprint \(event, privacy: .public): \(mb, format: .fixed(precision: 1)) MB")
        if ProcessInfo.processInfo.environment["AQUA_TIMING"] != nil {
            print(String(format: "[timing] footprint %@ %.1f MB", event, mb))
        }
    }
}
