import AppKit

let arguments = CommandLine.arguments
if arguments.contains("--smoke-test") {
    exit(SmokeTest.run())
}
if arguments.contains("--ui-snapshot") {
    exit(UISnapshot.run(arguments: arguments))
}
if arguments.contains("--ui-selftest") {
    exit(UISelfTest.run(arguments: arguments))
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
