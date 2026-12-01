import AppKit
import SwiftUI

/// Module: live CPU / RAM / temperature in its own menu bar item, with a popover (inspired by Stats).
final class SystemMonitorModule: WinLifeModule {
    let id = "systemMonitor"
    var title: String { L("Monitor di sistema") }
    let symbol = "gauge.with.dots.needle.33percent"
    var summary: String { L("CPU, RAM e temperatura in tempo reale nella barra dei menu.") }
    let inspiredBy = "Stats"

    static let history = 60

    private let model = SystemMonitorModel()
    func popoverPreview() -> AnyView? { AnyView(SystemMonitorPopoverView(model: model)) }
    private let thermal = ThermalSensor()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var timer: Timer?
    private var timerInterval: Double = 0
    private var defaultsObserver: NSObjectProtocol?
    private var prevTicks: CPUTicks?
    private var processBusy = false

    private var defaults: UserDefaults { .standard }
    private var interval: Double {
        let v = defaults.double(forKey: "systemMonitor.interval")
        return [1.0, 2.0, 5.0].contains(v) ? v : 2.0
    }
    private func flag(_ k: String) -> Bool { defaults.object(forKey: k) as? Bool ?? true }

    func start() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.winLifeItem("systemMonitor", length: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        statusItem = item
        prevTicks = SystemSampler.cpuTicks()
        defaultsObserver = NotificationCenter.default.addMainObserver(forName: UserDefaults.didChangeNotification) { [weak self] _ in
            guard let self, self.statusItem != nil else { return }
            if self.interval != self.timerInterval { self.restartTimer() }
            self.updateTitle()
        }
        sample()
        restartTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        timerInterval = 0
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        popover?.close()
        popover = nil
        model.popoverOpen = false
        if let statusItem { NSStatusBar.removeWinLifeItem(statusItem) }
        statusItem = nil
        prevTicks = nil
    }

    func settingsView() -> AnyView { AnyView(SystemMonitorSettingsView()) }

    // MARK: Sampling

    private func restartTimer() {
        timer?.invalidate()
        timerInterval = interval
        timer = Timer.mainRepeating(every: timerInterval, tolerance: timerInterval * 0.1) { [weak self] in self?.sample() }
    }

    private func sample() {
        if let cur = SystemSampler.cpuTicks() {
            if let prev = prevTicks { model.pushCPU(.between(prev, cur)) }
            prevTicks = cur
        }
        if let mem = SystemSampler.memory() { model.memory = mem }
        model.temperature = thermal.read()
        updateTitle()
        if model.popoverOpen { refreshProcesses() }
    }

    private func updateTitle() {
        let text = MonitorFormat.statusText(cpu: model.cpu.total, ram: model.memory.percent, temp: model.temperature,
                                            showCPU: flag("systemMonitor.showCPU"), showRAM: flag("systemMonitor.showRAM"),
                                            showTemp: flag("systemMonitor.showTemp"))
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusItem?.button?.attributedTitle = NSAttributedString(string: text, attributes: [.font: font])
    }

    /// `ps` runs on a GCD queue (it blocks); the result hops back to main.
    private func refreshProcesses() {
        guard !processBusy else { return }
        processBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let rows = SystemSampler.topProcesses(limit: 5)
            DispatchQueue.main.async {
                self?.processBusy = false
                self?.model.processes = rows
            }
        }
    }

    // MARK: Popover

    @objc private func togglePopover(_ sender: Any?) {
        if let popover, popover.isShown { popover.performClose(sender); return }
        guard let button = statusItem?.button else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSHostingController(rootView: SystemMonitorPopoverView(model: model))
        p.delegate = popoverDelegate
        popover = p
        model.popoverOpen = true
        refreshProcesses()
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Active window: tinted glass and controls look (and respond) as active from the first click.
        NSApp.activate(ignoringOtherApps: true)
        p.contentViewController?.view.window?.makeKey()
    }

    private lazy var popoverDelegate = PopoverCloseDelegate { [weak self] in
        self?.model.popoverOpen = false
    }
}

/// Tells the module when the popover is dismissed so process polling stops.
final class PopoverCloseDelegate: NSObject, NSPopoverDelegate {
    private let onClose: @MainActor () -> Void
    init(onClose: @escaping @MainActor () -> Void) { self.onClose = onClose }
    func popoverDidClose(_ notification: Notification) { onClose() }
}

// MARK: - Model

@Observable
final class SystemMonitorModel {
    var cpu: CPUUsage = .zero
    var memory = MemoryUsage(used: 0, total: ProcessInfo.processInfo.physicalMemory)
    var temperature: Double?
    var processes: [ProcessRow] = []
    var popoverOpen = false
    private(set) var cpuHistory = RingBuffer<Double>(capacity: SystemMonitorModule.history)

    func pushCPU(_ u: CPUUsage) {
        cpu = u
        cpuHistory.append(u.total)
    }
}

// MARK: - Views

struct SystemMonitorPopoverView: View {
    let model: SystemMonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            GlassHeader(symbol: "cpu", tint: .blue, title: "CPU",
                        subtitle: L("Utente %@ · Sistema %@", MonitorFormat.percent(model.cpu.user), MonitorFormat.percent(model.cpu.system))) {
                Text(MonitorFormat.percent(model.cpu.total))
                    .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            HistoryGraph(values: model.cpuHistory.items, capacity: SystemMonitorModule.history)
                .frame(height: 56)
                .glassCard(padding: 8)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("RAM", systemImage: "memorychip").font(.callout.weight(.semibold))
                    Spacer()
                    Text(MonitorFormat.percent(model.memory.percent)).font(.callout.weight(.semibold)).monospacedDigit()
                }
                GlassMeter(fraction: model.memory.percent / 100,
                           tint: model.memory.percent > 85 ? .red : model.memory.percent > 70 ? .orange : .green)
                Text("\(MonitorFormat.gigabytes(model.memory.used)) / \(MonitorFormat.gigabytes(model.memory.total))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .glassCard()

            HStack {
                Label(L("Temperatura"), systemImage: "thermometer.medium").font(.callout.weight(.semibold))
                Spacer()
                Text(model.temperature.map { String(format: "%.0f °C", $0) } ?? "—").font(.callout).monospacedDigit()
            }
            .glassCard()

            if !model.processes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    GlassSectionLabel(L("Processi principali"))
                    ForEach(model.processes) { p in
                        HStack {
                            Text(p.name).lineLimit(1).truncationMode(.tail)
                            Spacer()
                            Text(String(format: "%.1f%%", p.cpu)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
                .glassCard()
            }
        }
        .padding(GlassMetrics.popoverPadding)
        .frame(width: 290)
    }
}

struct HistoryGraph: View {
    let values: [Double]
    let capacity: Int

    var body: some View {
        Canvas { ctx, size in
            let bg = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10)
            ctx.fill(bg, with: .color(.secondary.opacity(0.08)))
            ctx.clip(to: bg)
            guard values.count > 1 else { return }
            let step = size.width / CGFloat(capacity - 1)
            let x0 = size.width - step * CGFloat(values.count - 1)
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: x0 + step * CGFloat(i), y: size.height * (1 - CGFloat(min(100, max(0, values[i])) / 100)))
            }
            var line = Path()
            line.move(to: point(0))
            for i in 1..<values.count { line.addLine(to: point(i)) }
            var area = line
            area.addLine(to: CGPoint(x: point(values.count - 1).x, y: size.height))
            area.addLine(to: CGPoint(x: x0, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .color(.accentColor.opacity(0.25)))
            ctx.stroke(line, with: .color(.accentColor), lineWidth: 1.5)
        }
    }
}

struct SystemMonitorSettingsView: View {
    @AppStorage("systemMonitor.interval") private var interval = 2.0
    @AppStorage("systemMonitor.showCPU") private var showCPU = true
    @AppStorage("systemMonitor.showRAM") private var showRAM = true
    @AppStorage("systemMonitor.showTemp") private var showTemp = true

    var body: some View {
        LabeledContent(L("Barra dei menu")) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("CPU", isOn: $showCPU)
                Toggle("RAM", isOn: $showRAM)
                Toggle(L("Temperatura"), isOn: $showTemp)
            }
        }
        Section {
            LabeledContent(L("Intervallo")) {
                Picker("", selection: $interval) {
                    Text(L("1 secondo")).tag(1.0)
                    Text(L("2 secondi")).tag(2.0)
                    Text(L("5 secondi")).tag(5.0)
                }
                .labelsHidden().fixedSize()
            }
        } footer: {
            Text(L("Clic sull'icona per aprire il dettaglio con grafico e processi principali."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

}
