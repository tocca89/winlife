import AppKit
import ApplicationServices
import SwiftUI

/// ⌘X / ⌘V in Finder move files (modeled on Command X). Active CGEventTap on the main run loop.
final class FinderCutModule: WinLifeModule {
    let id = "finderCut"
    var title: String { L("Taglia e incolla nel Finder") }
    let symbol = "scissors"
    var summary: String { L("In Finder, ⌘X e ⌘V spostano i file invece di copiarli.") }
    let inspiredBy = "Command X"
    let permissions: [Permission] = [.accessibility]

    static let showHUDKey = "finderCut.showHUD"
    /// Marks events we post so our own tap skips them.
    static let magic: Int64 = 0x57494E4C // "WINL"
    static let finderID = "com.apple.finder"

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var machine = FinderCutMachine()

    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: finderCutTapCallback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.write("finderCut: impossibile creare l'event tap (permesso Accessibilità?)")
            return
        }
        let s = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        source = s
        machine.clear()
    }

    func stop() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
        }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
        machine.clear()
    }

    func settingsView() -> AnyView { AnyView(FinderCutSettingsView()) }

    // MARK: Tap (main thread)

    /// Returns true when the event must be swallowed.
    fileprivate func handleKey(_ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == Self.magic { return false }
        let f = event.flags
        let key = CutKeyMap.classify(keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                                     command: f.contains(.maskCommand), option: f.contains(.maskAlternate),
                                     shift: f.contains(.maskShift), control: f.contains(.maskControl))
        let front = NSWorkspace.shared.frontmostApplication
        let inFinder = front?.bundleIdentifier == Self.finderID
        // Only ask Accessibility (it can be slow) when the key matters.
        let needsFocus = inFinder && (key == .cmdX || key == .cmdV)
        let textFocused = needsFocus && front.map { Self.textFieldFocused(pid: $0.processIdentifier) } ?? false
        let action = machine.handle(key, finderFrontmost: inFinder, textFieldFocused: textFocused,
                                    pasteboardChangeCount: NSPasteboard.general.changeCount)
        switch action {
        case .passthrough:
            return false
        case .copyForCut:
            Self.post(keyCode: CutKeyMap.keyC, flags: .maskCommand)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.copyFinished() }
            return true
        case .moveHere:
            Self.post(keyCode: CutKeyMap.keyV, flags: [.maskCommand, .maskAlternate])
            return true
        }
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private func copyFinished() {
        let pb = NSPasteboard.general
        guard machine.copyFinished(pasteboardChangeCount: pb.changeCount) else { return }
        guard UserDefaults.standard.object(forKey: Self.showHUDKey) as? Bool ?? true else { return }
        let n = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []).count
        HUD.shared.success(n == 1 ? L("Pronto per spostare 1 elemento") : L("Pronto per spostare %d elementi", n), urls: [])
    }

    private static func textFieldFocused(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        guard let el = AXAttr.element(app, "AXFocusedUIElement") else { return false }
        return FinderCutMachine.isTextRole(AXAttr.string(el, AXAttr.role))
    }

    private static func post(keyCode: Int, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: magic)
            e.post(tap: .cghidEventTap)
        }
    }
}

/// CGEventTap callback. The tap's source is on the main run loop (see `start`), so this runs on the main thread:
/// `assumeIsolated` is valid. `nonisolated` because a C function pointer can't be main-actor isolated.
nonisolated private func finderCutTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                              _ userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let rawInfo = userInfo else { return Unmanaged.passUnretained(event) }
    // Same thread (see above), so handing the non-Sendable CGEvent/pointer into the main-actor closure is safe.
    nonisolated(unsafe) let ev = event
    nonisolated(unsafe) let info = rawInfo
    let swallow: Bool = MainActor.assumeIsolated {
        let module = Unmanaged<FinderCutModule>.fromOpaque(info).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            module.reenable()
            return false
        case .keyDown:
            return module.handleKey(ev)
        default:
            return false
        }
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

struct FinderCutSettingsView: View {
    @AppStorage(FinderCutModule.showHUDKey) private var showHUD = true

    var body: some View {
        Section {
            LabeledContent(L("Avviso")) {
                Toggle(L("Mostra l'avviso «Pronto per spostare»"), isOn: $showHUD)
            }
        } footer: {
            Text(L("In Finder, ⌘X segna i file selezionati e ⌘V li sposta nella cartella aperta. Esc annulla. Non agisce mentre scrivi in un campo di testo."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

}
