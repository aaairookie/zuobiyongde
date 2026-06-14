import SwiftUI
import AppKit

struct RegionSelector: View {
    @Environment(AppState.self) private var appState
    /// The screen this overlay covers — needed for correct multi-display coordinates.
    var screen: NSScreen?
    @State private var startPoint: CGPoint?
    @State private var currentRect: CGRect?
    @State private var isDragging = false

    var body: some View {
        ZStack {
            // Semi-transparent overlay
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            // Canvas for drawing selection rectangle
            Canvas { context, size in
                if let rect = currentRect {
                    // Draw selection border
                    context.stroke(
                        Path(rect),
                        with: .color(.blue),
                        lineWidth: 2
                    )
                    // Dashed border
                    context.stroke(
                        Path(rect),
                        with: .color(.white.opacity(0.5)),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                }

                // Crosshair lines
                if !isDragging, let pt = startPoint {
                    context.stroke(
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: pt.y))
                            path.addLine(to: CGPoint(x: size.width, y: pt.y))
                        },
                        with: .color(.blue.opacity(0.3)),
                        lineWidth: 0.5
                    )
                    context.stroke(
                        Path { path in
                            path.move(to: CGPoint(x: pt.x, y: 0))
                            path.addLine(to: CGPoint(x: pt.x, y: size.height))
                        },
                        with: .color(.blue.opacity(0.3)),
                        lineWidth: 0.5
                    )
                }
            }

            // Instructions at bottom
            VStack {
                Spacer()
                Text(currentRect != nil
                     ? "松开以确认选区 • 按 ESC 取消"
                     : "拖拽选取屏幕区域 • 按 ESC 取消")
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 16)
                    .background(.ultraThinMaterial)
                    .cornerRadius(8)
                    .padding(.bottom, 40)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        startPoint = value.startLocation
                    }
                    let origin = CGPoint(
                        x: min(value.startLocation.x, value.location.x),
                        y: min(value.startLocation.y, value.location.y)
                    )
                    let size = CGSize(
                        width: abs(value.location.x - value.startLocation.x),
                        height: abs(value.location.y - value.startLocation.y)
                    )
                    currentRect = CGRect(origin: origin, size: size)
                }
                .onEnded { _ in
                    if let rect = currentRect, rect.width > 20, rect.height > 20 {
                        let targetScreen = screen ?? NSScreen.main
                        if let targetScreen {
                            let frame = targetScreen.frame
                            // Normalize to [0,1] within THIS screen — Y flipped for CG coordinates
                            let normalized = CGRect(
                                x: rect.origin.x / frame.width,
                                y: 1.0 - (rect.origin.y + rect.height) / frame.height,
                                width: rect.width / frame.width,
                                height: rect.height / frame.height
                            )
                            appState.selectedRegion = normalized
                            // Sync to UserDefaults for RegionMonitor (with screen offset)
                            if let regionStr = RegionMonitor.regionString(from: normalized, screen: targetScreen) {
                                UserDefaults.screensage.set(regionStr, forKey: "selectedRegion")
                            }
                            // Feedback: confirm the region and its pixel size.
                            let w = Int(rect.width), h = Int(rect.height)
                            appState.statusText = appState.isMonitoring
                                ? "✅ 已更新区域 (\(w)×\(h))，监控中"
                                : "✅ 已选取区域 (\(w)×\(h))，点「开始监控」"
                        }
                    }
                    closeOverlay()
                }
        )
        .onKeyPress(.escape) {
            closeOverlay()
            return .handled
        }
    }

    private func closeOverlay() {
        // Find and close the overlay window
        for window in NSApp.windows {
            if window is RegionSelectorWindow {
                window.close()
            }
        }
    }
}

final class RegionSelectorWindow: NSWindow {
    convenience init(appState: AppState, screen: NSScreen) {
        self.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isMovableByWindowBackground = false
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.isReleasedWhenClosed = false
        self.setFrame(screen.frame, display: true)

        self.contentView = NSHostingView(
            rootView: RegionSelector(screen: screen).environment(appState)
        )
    }

    // Borderless windows can't become key by default; required for the ESC keypress.
    override var canBecomeKey: Bool { true }

    override func close() {
        // Order out instead of releasing
        self.orderOut(nil)
    }
}
