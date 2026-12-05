import Cocoa
import MonitorSoundCore

// Command-line helpers for troubleshooting without the menu:
//   MonitorSound --list                   audio outputs, plus monitors and their DDC volume
//   MonitorSound --set-volume <serial> N  set a monitor's speaker volume over DDC
//   MonitorSound --reconnect              re-open the current audio output
let args = CommandLine.arguments
if args.contains("--list") {
    let current = AudioOutput.current()
    print("Audio outputs:")
    for device in AudioOutput.allOutputs() {
        print("  \(device == current ? "*" : " ") \(device.name) (\(device.connection))  uid=\(device.uid)")
    }
    print("Monitors (DDC):")
    let monitors = ExternalMonitor.discover()
    if monitors.isEmpty { print("  none found") }
    for monitor in monitors {
        let volume = monitor.read(DDCPacket.VCP.volume).map { "\($0.current)/\($0.max)" } ?? "no DDC response"
        print("  \(monitor.productName) (\(monitor.connection))  serial=\(monitor.serial)  volume=\(volume)")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--set-volume"), i + 2 < args.count, let value = Int(args[i + 2]) {
    guard let monitor = ExternalMonitor.discover().first(where: { $0.serial == args[i + 1] }) else {
        print("No monitor with serial \(args[i + 1]). Run --list to see serials.")
        exit(1)
    }
    exit(monitor.write(DDCPacket.VCP.volume, value) ? 0 : 1)
}
if args.contains("--reconnect") {
    guard let current = AudioOutput.current(), AudioOutput.restore(uid: current.uid, timeout: 0) else {
        print("Nothing to reconnect.")
        exit(1)
    }
    print("Reconnected \(current.name) (\(current.connection)).")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
