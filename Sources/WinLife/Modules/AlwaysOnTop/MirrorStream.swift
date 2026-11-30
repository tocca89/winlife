import AppKit
import CoreMedia
import os
import ScreenCaptureKit

/// One captured frame. `CMSampleBuffer` and `IOSurfaceRef` aren't declared `Sendable`, but a frame is complete
/// and never written again once ScreenCaptureKit delivers it: the capture queue hands it to the main actor and
/// drops its own reference, so only one thread ever uses it. Keeping `buffer` alive keeps the surface out of
/// ScreenCaptureKit's reuse pool while it's on screen (no tearing).
nonisolated struct MirrorFrame: @unchecked Sendable {
    let buffer: CMSampleBuffer
    let surface: IOSurfaceRef
}

/// `SCShareableContent` is an immutable snapshot (ScreenCaptureKit never mutates it or its `SCWindow`s after
/// creating it), so moving it from the completion-handler queue to the main actor is safe.
nonisolated struct ShareableSnapshot: @unchecked Sendable {
    let content: SCShareableContent
}

enum ShareableWindows {
    /// On-screen windows, delivered on the main actor (nil when Screen Recording is denied or the call fails).
    static func load(_ completion: @escaping @MainActor @Sendable (SCShareableContent?) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            if let error { Log.write("SCShareableContent: \(error.localizedDescription)") }
            let snapshot = content.map(ShareableSnapshot.init)
            DispatchQueue.main.async { completion(snapshot?.content) }
        }
    }

    /// Windows worth offering in the picker: normal layer, visible size, not WinLife's own.
    static func pickable(_ content: SCShareableContent) -> [SCWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter { w in
            guard let app = w.owningApplication, app.processID != me else { return false }
            return w.windowLayer == 0 && w.isOnScreen && w.frame.width >= 60 && w.frame.height >= 60
        }
    }

    /// The SCWindow of `pid` closest to an AX frame (SCWindow.frame uses the same top-left coordinates).
    static func match(pid: pid_t, axFrame: CGRect, in content: SCShareableContent) -> SCWindow? {
        func score(_ f: CGRect) -> CGFloat {
            abs(f.minX - axFrame.minX) + abs(f.minY - axFrame.minY) + abs(f.width - axFrame.width) + abs(f.height - axFrame.height)
        }
        return content.windows
            .filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
            .min { score($0.frame) < score($1.frame) }
    }
}

/// Receives frames on ScreenCaptureKit's sample queue and forwards only the latest one to the main actor:
/// if the main thread falls behind, intermediate frames are dropped instead of piling up.
nonisolated final class MirrorSink: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private struct State: Sendable {
        var latest: MirrorFrame?
        var hopPending = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onFrame: @MainActor @Sendable (MirrorFrame) -> Void
    private let onStop: @MainActor @Sendable () -> Void

    init(onFrame: @escaping @MainActor @Sendable (MirrorFrame) -> Void, onStop: @escaping @MainActor @Sendable () -> Void) {
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                  as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete, // .idle frames repeat the last one and carry no image
              let pixelBuffer = sampleBuffer.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else { return }
        let frame = MirrorFrame(buffer: sampleBuffer, surface: surface)
        let needsHop = state.withLock { s -> Bool in
            s.latest = frame
            if s.hopPending { return false }
            s.hopPending = true
            return true
        }
        guard needsHop else { return }
        DispatchQueue.main.async { [self] in
            let latest = state.withLock { s -> MirrorFrame? in
                s.hopPending = false
                defer { s.latest = nil }
                return s.latest
            }
            if let latest { onFrame(latest) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Log.write("SCStream fermato: \(error.localizedDescription)")
        DispatchQueue.main.async { [self] in onStop() }
    }
}
