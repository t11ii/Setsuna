// Launch the packaged app via Launch Services and check its own window only.
import AppKit
import CoreGraphics
import Darwin

let appURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let documentURL = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
let config = NSWorkspace.OpenConfiguration()
config.createsNewApplicationInstance = true
config.activates = false
config.arguments = ["-RestoreTabs", "NO"]
var application: NSRunningApplication?
var launchError: Error?
NSWorkspace.shared.open([documentURL], withApplicationAt: appURL, configuration: config) { app, error in
    application = app
    launchError = error
}
let deadline = Date().addingTimeInterval(15)
while Date() < deadline && launchError == nil {
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    guard let app = application, !app.isTerminated else { continue }
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { continue }
    let window = windows.first { info in
        guard (info[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier,
              (info[kCGWindowLayer as String] as? Int) == 0,
              let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
        return (bounds["Width"] ?? 0) >= 400 && (bounds["Height"] ?? 0) >= 300
    }
    if let window {
        if let title = window[kCGWindowName as String] as? String, !title.isEmpty, title != documentURL.lastPathComponent {
            continue
        }
        print("Launch Services opened \(app.localizedName ?? "") with a visible PDF window (pid \(app.processIdentifier)).")
        _ = app.terminate()
        exit(0)
    }
}
fputs("Could not verify the packaged PDF window: \(launchError?.localizedDescription ?? "timed out")\n", stderr)
_ = application?.terminate()
exit(1)
