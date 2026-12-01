import AppKit
import SwiftUI

/// Keeps the Mac awake, modeled on Amphetamine (sessions, triggers, popover) and KeepingYouAwake (power assertions).
final class CaffeinateModule: WinLifeModule {
    let id = "caffeinate"
    var title: String { L("Mantieni sveglio") }
    let symbol = "cup.and.saucer"
    var summary: String { L("Impedisce al Mac di dormire: a tempo, fino a un'ora, finché un'app è aperta. Clic sull'icona per le opzioni.") }
    let inspiredBy = "Amphetamine"

    private let controller = CaffeinateController()
    func popoverPreview() -> AnyView? { AnyView(CaffeinatePopoverView(controller: controller, close: {})) }

    func start() { controller.activate() }
    func stop() { controller.deactivate() }

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if controller.isActive {
            let remaining = controller.remainingText.map { " (\($0))" } ?? ""
            items.append(MenuAction.item(L("Disattiva «Mantieni sveglio»") + remaining) { [controller] in controller.stopSession() })
        } else {
            items.append(MenuAction.item(L("Mantieni sveglio")) { [controller] in controller.begin(.indefinite) })
        }
        let sub = NSMenu()
        for s in SessionPlanner.presets {
            sub.addItem(MenuAction.item(SessionPlanner.shortLabel(s)) { [controller] in controller.begin(.duration(s)) })
        }
        let parent = NSMenuItem(title: L("Mantieni sveglio per…"), action: nil, keyEquivalent: "")
        parent.submenu = sub
        items.append(parent)
        return items
    }

    func settingsView() -> AnyView { AnyView(CaffeinateSettingsView(controller: controller)) }
}
