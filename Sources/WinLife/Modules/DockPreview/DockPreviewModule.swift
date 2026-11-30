import AppKit
import SwiftUI

/// Window previews from the Dock, modeled on DockDoor: hover an app's Dock icon to see its windows as thumbnails,
/// click one to switch to it, close or minimize it from its buttons.
final class DockPreviewModule: WinLifeModule {
    let id = "dockPreview"
    var title: String { L("Anteprime Dock") }
    let symbol = "dock.rectangle"
    var summary: String { L("Passa il puntatore su un'icona del Dock per vedere le finestre dell'app e sceglierne una.") }
    let inspiredBy = "DockDoor"
    var permissions: [Permission] { [.accessibility, .screenRecording] }

    private let watcher = DockWatcher()
    private let controller = DockPreviewController()
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        WindowActivity.shared.retain(id)
        watcher.onChange = { [weak self] item in self?.controller.hovered(item) }
        watcher.start()
    }

    func stop() {
        guard running else { return }
        running = false
        watcher.stop()
        controller.hide()
        WindowActivity.shared.release(id)
    }

    func settingsView() -> AnyView { AnyView(DockPreviewSettingsView()) }
}

// MARK: - Preferences

enum DockPreviewPrefs {
    static let delayKey = "dockPreview.delay"
    static let showMinimizedKey = "dockPreview.showMinimized"
    static let thumbnailSizeKey = "dockPreview.thumbnailSize"
    static let defaultDelay = 0.25

    /// Seconds before the panel appears, 0.1–1.
    static var delay: Double {
        let v = UserDefaults.standard.object(forKey: delayKey) as? Double ?? defaultDelay
        return min(1, max(0.1, v))
    }

    static var showMinimized: Bool { UserDefaults.standard.object(forKey: showMinimizedKey) as? Bool ?? true }

    static var thumbnailSize: ThumbnailSizePreset {
        UserDefaults.standard.string(forKey: thumbnailSizeKey).flatMap(ThumbnailSizePreset.init) ?? .medium
    }
}

// MARK: - Settings page

struct DockPreviewSettingsView: View {
    @AppStorage(DockPreviewPrefs.delayKey) private var delay = DockPreviewPrefs.defaultDelay
    @AppStorage(DockPreviewPrefs.showMinimizedKey) private var showMinimized = true
    @AppStorage(DockPreviewPrefs.thumbnailSizeKey) private var size = ThumbnailSizePreset.medium.rawValue

    var body: some View {
        Section {
            LabeledContent(L("Ritardo")) {
                HStack(spacing: 8) {
                    Slider(value: $delay, in: 0.1...1).frame(width: 180)
                    Text(String(format: "%.2f s", delay)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            LabeledContent(L("Dimensione anteprime")) {
                Picker("", selection: $size) {
                    ForEach(ThumbnailSizePreset.allCases) { p in Text(p.label).tag(p.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            LabeledContent(L("Finestre")) {
                Toggle(L("Mostra finestre ridotte a icona e di app nascoste"), isOn: $showMinimized)
            }
        } footer: {
            Text(L("Clic su un'anteprima per passare alla finestra; i pulsanti sull'anteprima la chiudono o la riducono a icona. Le app senza finestre non mostrano nulla."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

}
