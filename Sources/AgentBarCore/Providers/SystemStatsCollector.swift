import Darwin
import Foundation

/// Native macOS Mach-kernel CPU & Memory collector (zero subprocess overhead, <0.1ms per call).
public final class SystemStatsCollector {
    private var prevUser: UInt64 = 0
    private var prevSys: UInt64 = 0
    private var prevIdle: UInt64 = 0
    private var prevNice: UInt64 = 0
    private var hasPrevCPU = false
    private let totalMemBytes: UInt64

    public init() {
        self.totalMemBytes = ProcessInfo.processInfo.physicalMemory
    }

    private func sampleCPU() -> Double {
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        var loadInfo = host_cpu_load_info()
        let kr = withUnsafeMutablePointer(to: &loadInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }

        let u = UInt64(loadInfo.cpu_ticks.0)
        let s = UInt64(loadInfo.cpu_ticks.1)
        let i = UInt64(loadInfo.cpu_ticks.2)
        let n = UInt64(loadInfo.cpu_ticks.3)

        defer {
            prevUser = u; prevSys = s; prevIdle = i; prevNice = n
            hasPrevCPU = true
        }
        guard hasPrevCPU else { return 0 }

        let du = u &- prevUser
        let ds = s &- prevSys
        let di = i &- prevIdle
        let dn = n &- prevNice
        let total = du + ds + di + dn
        guard total > 0 else { return 0 }
        return min(100.0, max(0.0, Double(du + ds + dn) / Double(total) * 100.0))
    }

    private func sampleMemory() -> (usedGB: Double, totalGB: Double, pct: Double) {
        let totalGB = Double(totalMemBytes) / 1_073_741_824.0
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vm = vm_statistics64()
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, totalGB, 0) }

        // Exact macOS Activity Monitor / iStat Menus "Memory Used" formula:
        // App Memory (internal - purgeable) + Wired Memory + Compressed Memory
        let internalPages = UInt64(vm.internal_page_count)
        let purgeablePages = UInt64(vm.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let usedPages = appPages + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
        let usedBytes = usedPages * UInt64(pageSize)
        let usedGB = Double(usedBytes) / 1_073_741_824.0
        let pct = totalMemBytes > 0 ? min(100.0, max(0.0, Double(usedBytes) / Double(totalMemBytes) * 100.0)) : 0
        return (usedGB, totalGB, pct)
    }

    public func collect() -> SystemStats {
        let cpu = sampleCPU()
        let mem = sampleMemory()
        var loads = [Double](repeating: 0, count: 3)
        _ = getloadavg(&loads, 3)
        return SystemStats(
            cpuPercent: cpu,
            memUsedGB: mem.usedGB,
            memTotalGB: mem.totalGB,
            memPercent: mem.pct,
            load1m: loads[0]
        )
    }
}
