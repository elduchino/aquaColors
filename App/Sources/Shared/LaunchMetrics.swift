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
}
