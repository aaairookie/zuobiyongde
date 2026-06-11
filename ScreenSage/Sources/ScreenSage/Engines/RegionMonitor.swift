import Foundation
import CryptoKit
import AppKit

@Observable
final class RegionMonitor {
    private var timer: Timer?
    private var lastHash: String?
    private var debounceWorkItem: DispatchWorkItem?
    private(set) var isRunning = false
    var pollingInterval: TimeInterval = 2.0

    /// Called when screen content changes. Parameter: path to screenshot PNG
    var onContentChanged: ((String) async -> Void)?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        // Read polling interval from UserDefaults (set by AppState via SettingsView)
        let saved = UserDefaults.screensage.double(forKey: "pollingInterval")
        if saved >= 1.0 { pollingInterval = saved }
        // Capture immediately on start (ignore debounce)
        Task { [weak self] in
            await self?.captureAndCompare(isInitial: true)
        }
        scheduleNext()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
    }

    private func scheduleNext() {
        timer = Timer.scheduledTimer(withTimeInterval: pollingInterval, repeats: false) { [weak self] _ in
            Task { [weak self] in
                await self?.captureAndCompare()
                if self?.isRunning == true {
                    self?.scheduleNext()
                }
            }
        }
    }

    private var permissionAlertShown = false

    private func captureAndCompare(isInitial: Bool = false) async {
        guard let regionStr = UserDefaults.screensage.string(forKey: "selectedRegion"),
              !regionStr.isEmpty else {
            await onContentChanged?("__NO_REGION__")
            return
        }

        let path = "/tmp/screensage_capture.png"
        // Clean previous capture to reliably detect failure
        try? FileManager.default.removeItem(atPath: path)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-R", regionStr, "-x", path]
        try? task.run()
        task.waitUntilExit()

        guard FileManager.default.fileExists(atPath: path) else {
            if !permissionAlertShown {
                permissionAlertShown = true
                await onContentChanged?("__PERMISSION_DENIED__")
            }
            return
        }
        permissionAlertShown = false
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        let hash = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()

        if hash != lastHash {
            lastHash = hash
            debounceWorkItem?.cancel()
            if isInitial {
                // Fire immediately on first capture
                await onContentChanged?(path)
            } else {
                let workItem = DispatchWorkItem { [weak self] in
                    Task {
                        await self?.onContentChanged?(path)
                    }
                }
                debounceWorkItem = workItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
            }
        }
    }

    /// Convert a normalized CGRect (0...1 in each axis, AppKit coordinate origin bottom-left)
    /// to a screencapture -R string: "x,y,w,h" in pixel coordinates.
    static func regionString(from normalized: CGRect) -> String? {
        guard let screen = NSScreen.main else { return nil }
        let frame = screen.frame
        let x = Int(normalized.origin.x * frame.width)
        let y = Int((1.0 - normalized.origin.y - normalized.height) * frame.height)
        let w = Int(normalized.width * frame.width)
        let h = Int(normalized.height * frame.height)
        return "\(x),\(y),\(w),\(h)"
    }
}
