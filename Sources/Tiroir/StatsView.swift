import Darwin
import SwiftUI

struct StatsView: View {
    @State private var cpu: Double?
    @State private var memory: Usage?
    @State private var storage: Usage?
    private let french = Locale(identifier: "fr_FR")

    var body: some View {
        HStack(spacing: 12) {
            reading("Processeur", "cpu", cpu?.formatted(.percent.precision(.fractionLength(0)).locale(french)))
            Divider()
            reading("Mémoire", "memorychip", memory.map { size($0.used, .memory) })
                .help("Mémoire active, câblée et compressée")
            Divider()
            reading("Disque libre", "internaldrive", storage.map { size($0.total - $0.used, .file) })
                .help("Espace disponible sur le volume personnel")
        }
        .frame(height: 48)
        .task {
            cpu = nil
            var previous = StatsSample.cpuTicks()
            var tick = 0
            while !Task.isCancelled {
                memory = StatsSample.memory()
                if tick.isMultiple(of: 10) { storage = StatsSample.storage() }
                tick += 1
                do {
                    try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100))
                } catch {
                    return
                }
                let current = StatsSample.cpuTicks()
                cpu = current.flatMap { sample in
                    previous.flatMap { sample.load(since: $0) }
                }
                previous = current
            }
        }
    }

    private func size(_ bytes: Int64, _ style: ByteCountFormatStyle.Style) -> String {
        bytes.formatted(.byteCount(style: style, allowedUnits: .gb).locale(french))
    }

    private func reading(_ title: String, _ icon: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            Text(value ?? "…").font(.headline).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct Usage {
    let used: Int64
    let total: Int64
}

private struct CPUTicks {
    let user: UInt32
    let system: UInt32
    let nice: UInt32
    let idle: UInt32

    func load(since previous: Self) -> Double? {
        let busy = UInt64(user &- previous.user)
            + UInt64(system &- previous.system)
            + UInt64(nice &- previous.nice)
        let total = busy + UInt64(idle &- previous.idle)
        guard total > 0 else { return nil }
        return Double(busy) / Double(total)
    }
}

private enum StatsSample {
    static func cpuTicks() -> CPUTicks? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks = stats.cpu_ticks
        return CPUTicks(user: ticks.0, system: ticks.1, nice: ticks.3, idle: ticks.2)
    }

    static func memory() -> Usage? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let pages = Int64(stats.active_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        return Usage(used: min(pages * Int64(vm_kernel_page_size), total), total: total)
    }

    static func storage() -> Usage? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let volume = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = volume.volumeTotalCapacity, total > 0,
              let free = volume.volumeAvailableCapacity else { return nil }
        return Usage(used: Int64(total - min(free, total)), total: Int64(total))
    }
}
