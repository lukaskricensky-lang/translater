#if os(macOS)
import AppKit

let delegate = AppDelegate()
let application = NSApplication.shared
application.delegate = delegate
application.run()
#else
print("TranslaterMac runs on macOS only.")
#endif
