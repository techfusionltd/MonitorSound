import Cocoa
import MonitorSoundCore

// Command-line helpers for troubleshooting without the menu:
//   MonitorSound --list                   audio outputs, plus monitors and their DDC volume
//   MonitorSound --set-volume <serial> N  set a monitor's speaker volume over DDC
//   MonitorSound --select <uid|connection> switch output (e.g. --select HDMI), reviving it first
//   MonitorSound --check                  check the current output plays; revive it if stuck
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
if let i = args.firstIndex(of: "--select"), i + 1 < args.count {
    let key = args[i + 1].lowercased()
    guard let device = AudioOutput.allOutputs().first(where: { $0.uid.lowercased() == key || $0.connection.lowercased() == key }) else {
        print("No output \(args[i + 1]). Run --list to see outputs.")
        exit(1)
    }
    exit(AudioOutput.select(device) ? 0 : 1)
}
if args.contains("--check") {
    guard let current = AudioOutput.current() else { print("No audio output."); exit(1) }
    let label = "\(current.name) (\(current.connection))"
    if AudioOutput.isProcessing(current) { print("\(label) is playing normally."); exit(0) }
    print("\(label) is stuck; reviving…")
    let ok = AudioOutput.revive(current)
    print(ok ? "Revived." : "Still stuck.")
    exit(ok ? 0 : 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
