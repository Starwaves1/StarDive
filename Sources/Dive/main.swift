import AppKit
import DiveCore

let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "mcp":
    await MCPCommand.run(Array(arguments.dropFirst()))
case "run":
    await RunCommand.run(Array(arguments.dropFirst()))
case "overlay-test":
    OverlayTestCommand.run(Array(arguments.dropFirst()))
default:
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
