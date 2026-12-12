import AppKit
import DockFlipCore

MainActor.assumeIsolated {
    // Allow an installed binary to verify bundle loading without starting a second listener.
    if CommandLine.arguments.dropFirst().elementsEqual(["--version"]) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        print("\(L10n.string("app.name")) \(version)")
        return
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
