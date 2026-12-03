import Cocoa
import SwiftUI

@main
struct RefraxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("Refrax") {
            BrowserView()
                .frame(minWidth: 800, minHeight: 500)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        RefraxCEF.startEngine()
    }

    func applicationWillTerminate(_ notification: Notification) {
        RefraxCEF.stopEngine()
    }
}

// Hosts one CEF browser view inside the SwiftUI window.
struct BrowserView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        return RefraxCEF.createBrowserView(withURL: "https://www.google.com")
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
