import Foundation
import CryptoKit
import AppKit
import CoreGraphics

/// Outcome of a single capture poll.
enum CaptureResult {
    case noRegion
    case permissionDenied
    /// A frame was captured. `changed` is true only when its content differs from
    /// the previous frame — preview always refreshes, OCR/submit only on change.
    case captured(path: String, changed: Bool)
}

@Observable
final class RegionMonitor {
    private var pollingTask: Task<Void, Never>?
    private var lastHash: String?
    private(set) var isRunning = false
    var pollingInterval: TimeInterval = 2.0

    /// Called once per poll with the capture outcome.
    var onCapture: ((CaptureResult) async -> Void)?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastHash = nil
        // Read polling interval from UserDefaults (set by AppState via SettingsView)
        let saved = UserDefaults.screensage.double(forKey: "pollingInterval")
        if saved >= 1.0 { pollingInterval = saved }

        // Async polling loop. Using Task.sleep instead of Timer avoids the run-loop
        // trap: a Timer rescheduled from an async continuation lands on a thread whose
        // run loop isn't spinning, so it would fire only once. The loop re-reads the
        // region each pass, so a freshly selected region is picked up automatically.
        pollingTask = Task { [weak self] in
            await self?.captureAndCompare(isInitial: true)
            while self?.isRunning == true {
                let interval = self?.pollingInterval ?? 2.0
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                guard self?.isRunning == true else { break }
                await self?.captureAndCompare()
            }
        }
    }

    func stop() {
        isRunning = false
        pollingTask?.cancel()
        pollingTask = nil
    }

    private var permissionAlertShown = false

    private func captureAndCompare(isInitial: Bool = false) async {
        guard let regionStr = UserDefaults.screensage.string(forKey: "selectedRegion"),
              !regionStr.isEmpty else {
            await onCapture?(.noRegion)
            return
        }

        // Real permission check. `screencapture -x` still writes a (black/desktop-only)
        // PNG without screen-recording access, so file-existence can't detect denial —
        // CGPreflightScreenCaptureAccess can. On first denial, request access (shows the
        // system prompt and adds the app to the Privacy list).
        guard CGPreflightScreenCaptureAccess() else {
            if !permissionAlertShown {
                permissionAlertShown = true
                CGRequestScreenCaptureAccess()
                await onCapture?(.permissionDenied)
            }
            return
        }
        permissionAlertShown = false

        let path = "/tmp/screensage_capture.png"
        // Clean previous capture to reliably detect failure
        try? FileManager.default.removeItem(atPath: path)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-R", regionStr, "-x", path]
        try? task.run()
        task.waitUntilExit()

        guard FileManager.default.fileExists(atPath: path) else { return }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        let hash = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()

        let changed = hash != lastHash
        lastHash = hash
        // Deliver every poll so the live preview refreshes; `changed` gates OCR/submit.
        await onCapture?(.captured(path: path, changed: changed))
    }

    /// Convert a normalized CGRect (0...1 in each axis, AppKit coordinate origin bottom-left)
    /// to a screencapture -R string: "x,y,w,h" in pixel coordinates.
    /// `screen` defaults to the main display; pass another to capture a secondary one.
    static func regionString(from normalized: CGRect, screen: NSScreen? = nil) -> String? {
        guard let screen = screen ?? NSScreen.main else { return nil }
        let frame = screen.frame
        // screencapture -R uses global coordinates with origin at the top-left of the
        // main display, so offset by this screen's origin (which can be negative).
        guard let mainFrame = NSScreen.screens.first?.frame else { return nil }
        let localX = normalized.origin.x * frame.width
        let localYTop = (1.0 - normalized.origin.y - normalized.height) * frame.height
        let globalX = frame.origin.x + localX
        // Flip Y into top-left-origin global space relative to the main display.
        let globalY = (mainFrame.origin.y + mainFrame.height) - (frame.origin.y + frame.height) + localYTop
        let w = normalized.width * frame.width
        let h = normalized.height * frame.height
        return "\(Int(globalX)),\(Int(globalY)),\(Int(w)),\(Int(h))"
    }
}
