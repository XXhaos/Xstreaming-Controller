import AppKit

let app = NSApplication.shared
let delegate = ControllerApp()
#if QA
app.setActivationPolicy(.accessory)
#else
app.setActivationPolicy(.regular)
#endif
app.delegate = delegate
app.run()
