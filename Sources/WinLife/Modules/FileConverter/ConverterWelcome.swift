import AppKit
import SwiftUI

// MARK: - Welcome

struct WelcomeView: View {
    var openSettings: () -> Void
    var close: () -> Void
    @ObservedObject var practice: PracticeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("WinLife").font(.system(size: 26, weight: .bold))
                    Text(L("Il convertitore di file offline, a portata di trascinamento.")).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                step("1", L("Inizia a trascinare un file"), L("Dal Finder, dalla Scrivania o da qualsiasi app."))
                step("2", L("Premi un tasto mentre trascini"), L("Compare una ruota attorno al cursore. Puoi lasciare il tasto."))
                step("3", L("Rilascia sullo spicchio"), L("Il risultato viene salvato come nuova copia. Al centro = annulla."))
            }
            PracticeCard(model: practice)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                keyRow(.convert, L("formati: immagini, audio, video, PDF, documenti, tabelle, sottotitoli, archivi"))
                keyRow(.tools, L("comprimi, ridimensiona, ruota, scontorna, unisci/dividi PDF, info…"))
                keyRow(.actions, L("AirDrop, Float, copia, sposta, percorso, Terminale"))
            }
            Text(L("Senza trascinare: seleziona i file nel Finder e premi ⌃⌥R. Usa le frecce, Tab per cambiare ruota, Invio per confermare."))
                .font(.callout).foregroundStyle(.secondary)
            if Shell.ffmpeg == nil {
                HStack {
                    Label(L("Per tutti i formati audio e video serve ffmpeg."), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button(L("Installa…")) { FFmpegInstaller.shared.show() }.controlSize(.small)
                }
            }
            HStack {
                Button(L("Impostazioni…"), action: openSettings)
                Spacer()
                Button(L("Inizia"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func step(_ n: String, _ title: String, _ sub: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(n).font(.system(size: 13, weight: .bold)).frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(sub).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func keyRow(_ kind: WheelKind, _ desc: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Prefs.key(for: kind).glyph).font(.system(size: 15, weight: .bold, design: .rounded))
                .frame(width: 30, height: 24).background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
            Text(kind.title).fontWeight(.semibold).frame(width: 80, alignment: .leading)
            Text(desc).font(.callout).foregroundStyle(.secondary)
        }
    }
}
