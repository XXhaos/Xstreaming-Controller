import AppKit

MainActor.assumeIsolated {
    if CommandLine.arguments.dropFirst().elementsEqual([InputRestorer.flag]) {
        exit(InputRestorer.run())
    }

    let app = NSApplication.shared
    let delegate = ControllerApp()
    #if QA
    app.setActivationPolicy(.accessory)
    #else
    app.setActivationPolicy(.regular)
    #endif
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
