import AppKit
import Foundation

if CommandLine.arguments.contains("--self-test") {
    exit(ImageStyler.runSelfTest())
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
