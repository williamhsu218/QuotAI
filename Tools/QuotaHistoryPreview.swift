import AppKit
import SwiftUI

/// Isolated native history acceptance surface. Uses only synthetic samples and
/// its own bundle preferences; never starts provider queries or the live ledger.
@main
struct QuotaHistoryPreview {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let arguments = CommandLine.arguments
        if arguments.contains("--dark") || arguments.contains("dark") {
            app.appearance = NSAppearance(named: .darkAqua)
        } else if arguments.contains("light") {
            app.appearance = NSAppearance(named: .aqua)
        }
        let model = QuotAIAppModel.preview(
            history: arguments.contains("--empty")
                ? [] : QuotaHistoryFixtures.points(minutesApart: arguments.contains("--dense") ? 5 : 20))
        model.refreshHistory()
        model.historyWindow.show()
        if arguments.contains("--minimum-size") {
            app.windows.first?.setContentSize(NSSize(width: 720, height: 600))
        }

        // Capture actual window frames during CUA pointer, selection, scrolling,
        // filter and resize checks. Intentional user resizes form new epochs.
        let output = arguments.first { $0.hasPrefix("--evidence=") }
            .map { URL(fileURLWithPath: String($0.dropFirst("--evidence=".count))) }
        let frameLog = FrameLog(output: output)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                frameLog.capture()
            }
        }
        withExtendedLifetime((model, frameLog, timer)) { app.run() }
    }
}

@MainActor
private final class FrameLog {
    let output: URL?
    private var observations: [[String: Any]] = []

    init(output: URL?) { self.output = output }

    func capture() {
        guard let output,
            let window = NSApp.windows.first(where: {
                $0.isVisible && $0.title == L10n.text("history.title", fallback: "Quota History")
            })
        else { return }
        let frame = window.frame
        var observation: [String: Any] = [
            "time": Date().timeIntervalSince1970,
            "x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height
        ]
        if let table = findTable(in: window.contentView) {
            observation["tableRows"] = table.numberOfRows
            observation["tableViewportHeight"] = table.visibleRect.height
        }
        observations.append(observation)
        if observations.count > 6_000 { observations.removeFirst(1_000) }
        if let data = try? JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys]) {
            try? data.write(to: output, options: .atomic)
        }
    }

    private func findTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { self.findTable(in: $0) }.first
    }
}
