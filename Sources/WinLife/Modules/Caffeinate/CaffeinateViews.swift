import AppKit
import SwiftUI

// MARK: - Popover

struct CaffeinatePopoverView: View {
    @Bindable var controller: CaffeinateController
    var close: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            GlassHeader(symbol: controller.isActive ? "cup.and.saucer.fill" : "cup.and.saucer", tint: .orange,
                        title: controller.title,
                        subtitle: controller.remainingText.map { L("Rimangono %@", $0) } ?? controller.detail,
                        active: controller.isActive, action: { controller.toggleIndefinite() })
                .help(controller.isActive ? L("Disattiva") : L("Attiva senza limite di tempo"))

            VStack(alignment: .leading, spacing: 8) {
                GlassSectionLabel(L("Per quanto tempo"))
                GlassGroup(spacing: 6) {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(SessionPlanner.presets, id: \.self) { s in
                            Button { start(.duration(s)) } label: {
                                Text(SessionPlanner.shortLabel(s)).frame(maxWidth: .infinity)
                            }
                            .glassButton()
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("", value: $controller.customAmount, format: .number)
                        .textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.trailing).frame(width: 56)
                    Picker("", selection: $controller.customInHours) {
                        Text(L("minuti")).tag(false)
                        Text(L("ore")).tag(true)
                    }
                    .labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                    Button(L("Avvia")) {
                        let n = max(1, min(controller.customAmount, 10_000))
                        start(.duration(TimeInterval(n) * (controller.customInHours ? 3600 : 60)))
                    }
                    .glassButton(prominent: true, tint: .orange)
                }
            }
            .glassCard()

            VStack(alignment: .leading, spacing: 8) {
                GlassSectionLabel(L("Fino alle…"))
                HStack(spacing: 6) {
                    DatePicker("", selection: $controller.untilTime, displayedComponents: .hourAndMinute).labelsHidden()
                    Spacer(minLength: 0)
                    Button(L("Avvia")) {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: controller.untilTime)
                        start(.untilTime(hour: c.hour ?? 0, minute: c.minute ?? 0))
                    }
                    .glassButton(prominent: true, tint: .orange)
                }
            }
            .glassCard()

            HStack {
                GlassSectionLabel(L("Finché è aperta un'app…"))
                Spacer(minLength: 6)
                Menu(L("Scegli app")) {
                    let apps = CaffeinateController.runningApps()
                    ForEach(apps, id: \.bundleID) { a in
                        Button(a.name) { start(.whileRunning(bundleID: a.bundleID, name: a.name)) }
                    }
                }
                .fixedSize()
            }
            .glassCard()

            VStack(alignment: .leading, spacing: 6) {
                GlassToggleRow(title: L("Lascia spegnere lo schermo"), symbol: "display", isOn: $controller.allowDisplaySleep)
                Text(L("Clic sull'icona con ⌥ per attivare o disattivare subito."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .glassCard()
        }
        .padding(GlassMetrics.popoverPadding)
        .frame(width: 310)
    }

    private func start(_ kind: SessionKind) {
        controller.begin(kind)
        close()
    }
}

// MARK: - Settings

struct CaffeinateSettingsView: View {
    @Bindable var controller: CaffeinateController

    var body: some View {
        Section {
            LabeledContent(L("Schermo")) {
                Toggle(L("Lascia spegnere lo schermo"), isOn: $controller.allowDisplaySleep)
            }
            LabeledContent(L("Scorciatoia globale")) {
                VStack(alignment: .leading, spacing: 2) {
                    ShortcutRecorder(combo: controller.hotkey, onChange: { controller.setHotkey($0) },
                                     onRecordingChange: { controller.setRecording($0) })
                        .frame(width: 150, height: 24)
                        // An NSView has no text baseline: give it one at its middle so the left label lines up.
                        .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
                    if let e = controller.hotkeyError { Text(e).font(.caption).foregroundStyle(.orange) }
                }
            }
        } footer: {
            Text(L("Con lo schermo libero di spegnersi il Mac resta comunque sveglio. La scorciatoia attiva o disattiva una sessione senza limite di tempo; ⌥-clic sull'icona fa lo stesso."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            LabeledContent(L("Automatismi")) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L("Attiva quando è collegato l'alimentatore"), isOn: $controller.triggerAC)
                    Toggle(L("Attiva all'avvio di WinLife"), isOn: $controller.triggerLaunch)
                    Toggle(L("Disattiva sotto una soglia di batteria"), isOn: $controller.triggerBattery)
                }
            }
            if controller.triggerBattery {
                LabeledContent(L("Soglia batteria")) {
                    HStack(spacing: 8) {
                        TextField("", value: $controller.batteryThreshold, format: .number)
                            .textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.trailing).frame(width: 56)
                        Stepper("", value: $controller.batteryThreshold, in: 5...95, step: 5).labelsHidden()
                        Text("%").foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            Text(L("Con l'alimentatore la sessione dura finché lo scolleghi. La soglia vale solo a batteria."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }
}
