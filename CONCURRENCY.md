# WinLife: Swift 6 rules

Read this before writing a module. Following these patterns keeps the build at **zero concurrency errors and warnings**: don't silence the compiler, use the pattern that matches your case.

## The default

`Package.swift` sets `.defaultIsolation(MainActor.self)`: **every type and function runs on the main actor unless you say otherwise.** Window management, AppKit, SwiftUI and menus need nothing extra.

Opt out only for work that really belongs in the background: file conversion, ffmpeg, OCR, SMC reads, CPU sampling, image encoding.

## Patterns

| Case | Do this |
|---|---|
| Pure logic or background helpers (`enum` with static funcs, value types) | Declare the type `nonisolated` (see `ImageOps`, `Shell`, `Log`, `L()`). |
| Blocking work (`Process.waitUntilExit`, large file I/O, IOKit loops) | Run it on GCD with `Engine.runBlocking`, or the same `withCheckedContinuation` + `DispatchQueue.global` shape. **Never block Swift's cooperative pool** (`Task {}` / `@concurrent`) with blocking calls. |
| Async, non-blocking work (ScreenCaptureKit, Vision with `perform` in a continuation, URLSession async) | `@concurrent func …() async` returning a `Sendable` value, called from the main actor with `await`. |
| Polling (clipboard `changeCount`, metrics, drag state) | `Timer.mainRepeating(every:)` (Core/Support.swift), or a `Task { while !Task.isCancelled { …; try? await Task.sleep(for:) } }` kept in a property and cancelled in `stop()`. |
| `NotificationCenter` observers | `NotificationCenter.default.addMainObserver(forName:) { … }` instead of `addObserver(queue: .main)`. |
| C callbacks (AXObserver, CGEventTap, Carbon, IOKit) | Inside the C callback do the minimum, then `DispatchQueue.main.async { … }` to reach main-actor state (see `HotkeyManager`). If the callback is documented to run on the main run loop (AXObserver source added to `CFRunLoopGetMain()`, event tap on the main run loop), you may use `MainActor.assumeIsolated { … }` with a comment saying why. |
| Mutable state shared with a background thread | `OSAllocatedUnfairLock(initialState:)` (`import os`). |
| A reference that crosses threads but is only mutated on main | `final class X: @unchecked Sendable`, **only** with a comment explaining why it's safe (see `Jobs.Job`). |
| `deinit` needs a stored non-Sendable property | `nonisolated(unsafe) private var …` + comment ("written only in init, read only in deinit"). |
| Wheel/menu action that needs AppKit | `WheelItem.onMain(…)`; conversions use the plain `WheelItem(…)` initializer (background). |

`nonisolated(unsafe)` and `@unchecked Sendable` are **always** paired with a comment explaining why they are safe. No exceptions.

## SwiftUI without Xcode

WinLife builds with the **Command Line Tools**. SwiftUI macros (`@State`, `@Entry`, `#Preview`) need Xcode's plugin and **don't compile** here.
- View state: an `@Observable final class` (singleton or owned by the module) read by the view, or `@AppStorage` for preferences.
- `@Observable`, `@Bindable`, `@AppStorage`, `@Environment` work fine.

## Module checklist

1. Folder `Sources/WinLife/Modules/<Name>/`, a class that implements `WinLifeModule` (Core/Module.swift).
2. One line in `ModuleRegistry.all`. It's the only shared file you touch.
3. `start()` and `stop()` are idempotent. `stop()` removes **everything**: timers, `NSEvent` monitors, event taps, AX observers, windows, hot keys (`HotkeyManager.shared.unregisterAll(owner: id)`).
4. Global shortcuts **only** through `HotkeyManager.shared.register(…)`. Check the result: if it isn't `nil`, the combination is already taken.
5. Declare the permissions in `permissions`. The registry asks for them when the user turns the module on, and starts the module only once they are granted.
6. UI strings in Italian with `L("…")`. Translations go in `Core/Localization.swift` (Phase 4).
7. Persistent files in `~/Library/Application Support/WinLife/<module>/`: create the folder before writing.
8. Unit tests for the pure logic in `Tests/WinLifeTests/` (Swift Testing: `@Test`, `#expect`).

## Build

```bash
# from the WinLife folder: build in a folder outside ~/Documents (iCloud breaks the build database)
swift build --scratch-path "${TMPDIR:-/tmp}/winlife-build"
# The explicit plugin path works around the CLT failing to find the Swift Testing macros
# ("plugin for module 'TestingMacros' not found")
swift test  --scratch-path "${TMPDIR:-/tmp}/winlife-build" \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
./build.sh          # dist/WinLife.app, signed with the Apple Development certificate
open dist/WinLife.app --args --open-settings <module-id>
```

Debug log: `defaults write app.winlife.WinLife debugLog -bool true`, then `~/Library/Logs/WinLife.log`.
