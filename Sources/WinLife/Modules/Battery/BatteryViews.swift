import SwiftUI
import WinLifeBatteryCore

private func caption(_ s: String) -> some View {
    Text(s).font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
}

private func degrees(_ t: Double?) -> String { t.map { String(format: "%.1f °C", $0) } ?? "—" }

// MARK: - Popover (like AlDente's)

struct BatteryPopoverView: View {
    let module: BatteryModule
    @AppStorage(BatteryPrefs.limit) private var limit = 80
    @AppStorage(BatteryPrefs.sailing) private var sailing = true
    @AppStorage(BatteryPrefs.heat) private var heat = false
    @AppStorage(BatteryPrefs.discharge) private var discharge = false

    var body: some View {
        let m = module.model
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            GlassHeader(symbol: Self.symbol(m.info), tint: m.info.pluggedIn ? .green : .accentColor,
                        title: m.controlling ? (m.decision?.activity ?? .onBattery).title : L("Controllo sospeso"),
                        subtitle: m.info.pluggedIn ? L("Alimentatore collegato") : L("A batteria")) {
                Text("\(m.info.soc)%").font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            BatteryWarnings(model: m)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    GlassSectionLabel(L("Limite di carica"))
                    Spacer()
                    Text("\(limit) %").font(.callout.weight(.semibold)).monospacedDigit()
                }
                Slider(value: Binding(get: { Double(limit) }, set: { limit = Int($0.rounded()) }),
                       in: Double(BatterySettings.limitRange.lowerBound)...Double(BatterySettings.limitRange.upperBound))
                    .controlSize(.small)
            }
            .glassCard()

            VStack(spacing: 8) {
                GlassToggleRow(title: L("Sailing Mode"), symbol: "sailboat", isOn: $sailing)
                GlassToggleRow(title: L("Protezione calore"), symbol: "thermometer.medium", isOn: $heat)
                GlassToggleRow(title: L("Scarica fino al limite"), symbol: "arrow.down.to.line", isOn: $discharge)
            }
            .glassCard()

            GlassGroup {
                HStack(spacing: 8) {
                    if m.state.topUp {
                        Button(L("Annulla carica al 100 %")) { module.setTopUp(false) }.glassButton()
                    } else {
                        Button(L("Carica al 100 % adesso")) { module.setTopUp(true) }.glassButton(prominent: true, tint: .green)
                    }
                    if m.state.calibration != nil {
                        Button(L("Annulla calibrazione")) { module.cancelCalibration() }.glassButton()
                    }
                    Spacer(minLength: 0)
                }
            }

            BatteryHealthGrid(info: m.info).glassCard()

            HStack {
                Spacer()
                Button { module.openSettings() } label: { Label(L("Impostazioni…"), systemImage: "gearshape") }
                    .glassButton()
            }
        }
        .padding(GlassMetrics.popoverPadding)
        .frame(width: 310)
    }

    static func symbol(_ info: BatteryInfo) -> String {
        if info.pluggedIn { return "bolt.fill" }
        switch info.soc {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

/// Conflict, helper and capability warnings (popover and settings).
struct BatteryWarnings: View {
    let model: BatteryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !model.conflicts.isEmpty {
                Label(model.controlling
                      ? L("%@ è in esecuzione: conflitto ignorato.", model.conflicts.joined(separator: ", "))
                      : L("%@ è in esecuzione: WinLife non invia comandi.", model.conflicts.joined(separator: ", ")),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            ForEach(model.notices, id: \.self) { n in
                Label(n, systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if let e = model.lastError {
                Label(e, systemImage: "xmark.octagon").foregroundStyle(.red)
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct BatteryHealthGrid: View {
    let info: BatteryInfo

    var body: some View {
        VStack(spacing: 5) {
            GlassValueRow(label: L("Cicli"), value: info.cycleCount.map(String.init) ?? "—")
            GlassValueRow(label: L("Capacità massima"), value: info.maxCapacityPercent.map { "\($0) %" } ?? "—")
            GlassValueRow(label: L("Temperatura"), value: degrees(info.temperature))
            GlassValueRow(label: L("Alimentatore"), value: info.pluggedIn ? (info.adapterWatts.map { "\($0) W" } ?? "—") : "—")
        }
    }
}

// MARK: - Settings page

struct BatterySettingsView: View {
    let module: BatteryModule
    @AppStorage(BatteryPrefs.limit) private var limit = 80
    @AppStorage(BatteryPrefs.sailing) private var sailing = true
    @AppStorage(BatteryPrefs.sailingDelta) private var sailingDelta = 5
    @AppStorage(BatteryPrefs.heat) private var heat = false
    @AppStorage(BatteryPrefs.heatThreshold) private var heatThreshold = 35.0
    @AppStorage(BatteryPrefs.discharge) private var discharge = false
    @AppStorage(BatteryPrefs.led) private var led = true
    @AppStorage(BatteryPrefs.ignoreConflict) private var ignoreConflict = false
    @AppStorage(BatteryPrefs.showPercent) private var showPercent = true

    private var method: String {
        let m = module.model
        if m.hasSMCInhibit && m.helperStatus == .enabled { return L("Chiavi SMC tramite helper") }
        if m.native?.supported == true { return L("Limite di carica nativo di macOS (80–100 %)") }
        return L("Nessuno disponibile")
    }

    var body: some View {
        let m = module.model
        Section {
            LabeledContent(L("Helper")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(m.helperStatus.title).foregroundStyle(m.helperStatus == .enabled ? .green : .secondary)
                        switch m.helperStatus {
                        case .enabled:
                            Button(L("Rimuovi helper")) { module.removeHelper() }
                        case .requiresApproval:
                            Button(L("Apri Impostazioni")) { module.helper.openLoginItems() }
                            Button(L("Rimuovi helper")) { module.removeHelper() }
                        case .notRegistered, .notFound:
                            Button(L("Installa helper")) { module.installHelper() }
                        }
                    }
                    if let e = m.helperError { Text(e).font(.caption).foregroundStyle(.red) }
                }
            }
        } footer: {
            caption(L("L'helper è un piccolo servizio di sistema che scrive le chiavi di ricarica nell'SMC: serve per la scarica, il LED MagSafe e, sui Mac che lo permettono, i limiti sotto l'80 %. Dopo l'installazione approvalo in Impostazioni di Sistema › Elementi di login. Se l'app si chiude o l'helper viene rimosso, la ricarica viene sempre riattivata."))
        }
        if !m.conflicts.isEmpty {
            Section {
                LabeledContent(L("Conflitto")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("%@ è in esecuzione: WinLife non invia comandi.", m.conflicts.joined(separator: ", ")))
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Toggle(L("Ignora"), isOn: $ignoreConflict)
                    }
                }
            } footer: {
                caption(L("Due app che controllano la ricarica insieme si contraddicono: chiudi l'altra o scegli Ignora a tuo rischio."))
            }
        }
        Section {
            LabeledContent(L("Limite di carica")) {
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { Double(limit) }, set: { limit = Int($0.rounded()) }),
                           in: Double(BatterySettings.limitRange.lowerBound)...Double(BatterySettings.limitRange.upperBound), step: 1)
                        .frame(width: 220)
                    Text("\(limit) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            LabeledContent(L("Sailing Mode")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Lascia scendere la carica prima di ricaricare"), isOn: $sailing)
                    Stepper(L("Ricarica a %d %% sotto il limite", sailingDelta), value: $sailingDelta, in: BatterySettings.deltaRange)
                        .disabled(!sailing)
                }
            }
            LabeledContent(L("Protezione calore")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Metti in pausa la ricarica quando la batteria è calda"), isOn: $heat)
                    Stepper(L("Soglia: %d °C", Int(heatThreshold)), value: $heatThreshold, in: BatterySettings.heatRange, step: 1)
                        .disabled(!heat)
                }
            }
            LabeledContent(L("Scarica")) {
                Toggle(L("Scarica fino al limite con l'alimentatore collegato"), isOn: $discharge)
            }
        } footer: {
            caption(L("La scarica scollega l'alimentatore finché la batteria scende al limite, e si ferma da sola quando chiudi il coperchio o il Mac va in stop. La temperatura attuale è %@.", degrees(m.info.temperature)))
        }
        Section {
            LabeledContent(L("Carica completa")) {
                if m.state.topUp {
                    Button(L("Annulla carica al 100 %")) { module.setTopUp(false) }
                } else {
                    Button(L("Carica al 100 % adesso")) { module.setTopUp(true) }
                }
            }
            LabeledContent(L("Calibrazione")) {
                VStack(alignment: .leading, spacing: 4) {
                    if let p = m.state.calibration {
                        Text(BatteryActivity.calibrating(p).title).foregroundStyle(.secondary)
                        Button(L("Annulla calibrazione")) { module.cancelCalibration() }
                    } else {
                        Button(L("Avvia calibrazione")) { module.startCalibration() }
                    }
                }
            }
        } footer: {
            caption(L("La calibrazione scarica la batteria al 15 %, la ricarica al 100 %, la tiene piena per un'ora e poi la riporta al limite. Lascia il Mac collegato e acceso."))
        }
        Section {
            LabeledContent(L("LED MagSafe")) {
                Toggle(L("Verde al limite, arancione in carica"), isOn: $led).disabled(!m.hasLED)
            }
            LabeledContent(L("Barra dei menu")) {
                Toggle(L("Mostra la percentuale"), isOn: $showPercent)
            }
        }
        Section {
            LabeledContent(L("Metodo")) { Text(method).foregroundStyle(.secondary) }
            if let n = m.native, n.supported {
                LabeledContent(L("Limite di macOS")) {
                    Text(n.enabled ? "\(n.limit) %" : L("Disattivato")).foregroundStyle(.secondary)
                }
            }
            LabeledContent(L("Chiavi SMC")) {
                Text(m.smcKeys.isEmpty ? "—" : m.smcKeys.sorted().joined(separator: " ")).foregroundStyle(.secondary).textSelection(.enabled)
            }
            LabeledContent(L("Salute")) { BatteryHealthGrid(info: m.info) }
        } footer: {
            BatteryWarnings(model: m).frame(maxWidth: 360, alignment: .leading)
        }
        .onAppear { module.refreshHelper() }
    }
}
