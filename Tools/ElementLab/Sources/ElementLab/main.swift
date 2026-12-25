import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let lab = Lab()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "ShotSnap Lab"
        window.contentView = NSHostingView(rootView: LabView(lab: lab))
        window.contentMinSize = NSSize(width: 750, height: 510)
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Завершить ShotSnap Lab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = appMenu
        menu.addItem(item)
        NSApp.mainMenu = menu
        if lab.urls.isEmpty {
            let urls = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            lab.open(urls.map { URL(fileURLWithPath: $0) })
        }
        show()
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        lab.open(urls)
        show()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

if CommandLine.arguments.dropFirst().first == "--batch" {
    guard CommandLine.arguments.count >= 4 else {
        print("ElementLab --batch OUTPUT_DIR FILES...")
        exit(2)
    }
    do {
        try ImageFiles.batch(Array(CommandLine.arguments.dropFirst(3)), directory: URL(fileURLWithPath: CommandLine.arguments[2]))
    } catch { exit(1) }
} else {
    let delegate = AppDelegate()
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
