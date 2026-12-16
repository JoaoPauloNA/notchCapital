import SwiftUI
import Darwin
import IOKit
import IOKit.ps

/// Telemetria básica do Mac por APIs públicas: CPU, memória, disco,
/// estado térmico e bateria. Só lê enquanto a aba Sistema está aberta.
/// Temperatura em °C não tem API pública no Apple Silicon: mostramos o
/// estado térmico do macOS (Normal / Morno / Quente / Crítico).
@MainActor
final class SystemStats: ObservableObject {
    static let shared = SystemStats()
    @Published var cpu: Double = 0           // 0…1
    /// Uso da GPU (0…1) e núcleos, pelo IOAccelerator. nil se o Mac não expõe.
    @Published var gpu: Double?
    @Published var gpuCores: Int?
    @Published var memUsed: Double = 0       // bytes
    @Published var memTotal = Double(ProcessInfo.processInfo.physicalMemory)
    @Published var diskUsed: Double = 0
    @Published var diskTotal: Double = 0
    @Published var thermal: ProcessInfo.ThermalState = .nominal
    @Published var battery: (level: Int, charging: Bool)?
    @Published var uptime: TimeInterval = 0
    /// Na tomada: potência do carregador (W) e quanto entra na bateria agora (W).
    @Published var power: (adapterW: Int, chargeW: Double?)?

    private var timer: Timer?
    private var lastTicks: [UInt32]?

    func start() {
        guard timer == nil else { return }
        read()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil; lastTicks = nil }

    private func read() {
        cpu = readCPU() ?? cpu
        readGPU()
        readMemory()
        readDisk()
        thermal = ProcessInfo.processInfo.thermalState
        battery = readBattery()
        power = readPower()
        uptime = ProcessInfo.processInfo.systemUptime
    }

    /// Uso de CPU somando todos os núcleos (diferença entre duas leituras).
    private func readCPU() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        // Por núcleo: user, system, idle, nice.
        var ticks: [UInt32] = []
        for i in 0..<Int(count) {
            for s in 0..<Int(CPU_STATE_MAX) { ticks.append(UInt32(bitPattern: info[i * Int(CPU_STATE_MAX) + s])) }
        }
        defer { lastTicks = ticks }
        guard let old = lastTicks, old.count == ticks.count else { return nil }
        var busy: Double = 0, total: Double = 0
        for i in stride(from: 0, to: ticks.count, by: Int(CPU_STATE_MAX)) {
            let d = (0..<Int(CPU_STATE_MAX)).map { Double(ticks[i + $0] &- old[i + $0]) }
            busy += d[Int(CPU_STATE_USER)] + d[Int(CPU_STATE_SYSTEM)] + d[Int(CPU_STATE_NICE)]
            total += d.reduce(0, +)
        }
        return total > 0 ? busy / total : nil
    }

    /// "Device Utilization %" de PerformanceStatistics no IOAccelerator
    /// (o mesmo número do Monitor de Atividade), sem permissão especial.
    private func readGPU() {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { gpu = nil; return }
        defer { IOObjectRelease(it) }
        var best: Double?
        var cores: Int?
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            if let st = IORegistryEntryCreateCFProperty(svc, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
               let u = (st["Device Utilization %"] as? NSNumber)?.doubleValue {
                best = max(best ?? 0, min(100, max(0, u)) / 100)
            }
            if cores == nil, let n = IORegistryEntryCreateCFProperty(svc, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber { cores = n.intValue }
        }
        gpu = best
        gpuCores = cores
    }

    /// "Usada" como no Monitor de Atividade: ativa + fixa + comprimida.
    private func readMemory() {
        var stats = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) }
        }
        guard r == KERN_SUCCESS else { return }
        let page = Double(vm_kernel_page_size)
        let appMem = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        memUsed = (appMem + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
    }

    private func readDisk() {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage else { return }
        diskTotal = Double(total)
        diskUsed = Double(total) - Double(free)
    }

    /// Carregador pela API pública IOPS; potência de carga = tensão × corrente
    /// da bateria (AppleSmartBattery no registro do IOKit). Sem tomada: nil.
    private func readPower() -> (Int, Double?)? {
        guard let a = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let w = a[kIOPSPowerAdapterWattsKey] as? Int else { return nil }
        var charge: Double?
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if svc != 0 {
            defer { IOObjectRelease(svc) }
            func num(_ k: String) -> Double? {
                (IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.doubleValue
            }
            if let mv = num("Voltage"), let ma = num("Amperage") ?? num("InstantAmperage"), ma > 0 {
                charge = mv * ma / 1_000_000
            }
        }
        return (w, charge)
    }

    private func readBattery() -> (Int, Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            return (Int((Double(cur) / Double(max) * 100).rounded()), charging)
        }
        return nil
    }
}

/// Aba Sistema: anéis no vidro (CPU, GPU, Memória, Disco, Temperatura)
/// e uma linha com bateria e tempo ligado.
struct SystemView: View {
    @ObservedObject var s = SystemStats.shared
    @ObservedObject var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tr("Seu Mac", "Your Mac")).font(.system(size: 22, weight: .semibold, design: .serif))
                Text(Host.current().localizedName ?? "").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            .padding(.trailing, 40)
            HStack(spacing: 10) {
                gauge(tr("Processador", "CPU"), s.cpu, pct(s.cpu), nil, "cpu")
                if let g = s.gpu {
                    gauge("GPU", g, pct(g), s.gpuCores.map { tr("\($0) núcleos", "\($0) cores") }, "cube.transparent")
                }
                gauge(tr("Memória", "Memory"), ratio(s.memUsed, s.memTotal), gb(s.memUsed, base: 1_073_741_824), tr("de ", "of ") + gb(s.memTotal, base: 1_073_741_824), "memorychip")
                gauge(tr("Armazenamento", "Storage"), ratio(s.diskUsed, s.diskTotal), gb(s.diskUsed), tr("de ", "of ") + gb(s.diskTotal), "internaldrive")
                gauge(tr("Temperatura", "Temperature"), thermalLevel, thermalText, nil, "thermometer.medium", color: thermalColor)
            }
            HStack(spacing: 14) {
                if let b = s.battery {
                    Label("\(b.level)%" + (b.charging ? tr(" · carregando", " · charging") : ""),
                          systemImage: b.charging ? "battery.100.bolt" : "battery.75")
                }
                if let p = s.power {
                    Label(tr("Na tomada · ", "Plugged in · ") + "\(p.adapterW) W"
                          + (p.chargeW.map { tr(" · carregando a ", " · charging at ") + String(format: "%.0f W", $0) } ?? ""),
                          systemImage: "powerplug.fill")
                        .foregroundStyle(.green.opacity(0.9))
                }
                Label(tr("Ligado há ", "Up ") + uptimeText, systemImage: "clock")
                Spacer()
            }
            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
        }
        .onAppear { s.start() }
        .onDisappear { s.stop() }
    }

    private func gauge(_ title: String, _ v: Double, _ value: String, _ sub: String?, _ icon: String, color: Color? = nil) -> some View {
        let c = color ?? (v > 0.85 ? .orange : .green)
        return VStack(spacing: 6) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 6)
                Circle().trim(from: 0, to: max(0.02, min(1, v)))
                    .stroke(c, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.6), value: v)
                VStack(spacing: 0) {
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold)).opacity(0.7)
                    Text(value).font(.system(size: 12.5, weight: .bold).monospacedDigit()).minimumScaleFactor(0.7).lineLimit(1)
                }
                .padding(.horizontal, 6)
            }
            .frame(width: 70, height: 70)
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            Text(sub ?? " ").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.white.opacity(0.09)) }
    }

    private func ratio(_ a: Double, _ b: Double) -> Double { b > 0 ? a / b : 0 }
    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    /// Memória em GiB (16 GB de RAM aparece como 16); disco em GB decimal, como o Finder.
    private func gb(_ bytes: Double, base: Double = 1_000_000_000) -> String {
        let g = bytes / base
        return g >= 1000 ? String(format: "%.1f TB", g / 1000) : String(format: g >= 100 ? "%.0f GB" : "%.1f GB", g)
    }

    private var thermalLevel: Double {
        switch s.thermal { case .nominal: 0.25; case .fair: 0.5; case .serious: 0.75; case .critical: 1; @unknown default: 0.25 }
    }
    private var thermalText: String {
        switch s.thermal {
        case .nominal: tr("Normal", "Normal")
        case .fair: tr("Morno", "Warm")
        case .serious: tr("Quente", "Hot")
        case .critical: tr("Crítico", "Critical")
        @unknown default: "—"
        }
    }
    private var thermalColor: Color {
        switch s.thermal { case .nominal: .green; case .fair: .yellow; case .serious: .orange; default: .red }
    }
    private var uptimeText: String {
        let m = Int(s.uptime / 60), d = m / 1440, h = (m % 1440) / 60
        return d > 0 ? "\(d)d \(h)h" : "\(h)h \(m % 60)min"
    }
}
