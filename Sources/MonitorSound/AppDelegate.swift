import Cocoa
import CoreAudio
import MonitorSoundCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Key {
        static let lastChosenOutput = "LastChosenOutputUID"
        static let restoreAfterWake = "RestoreAfterWake"
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let ddcQueue = DispatchQueue(label: "MonitorSound.ddc") // all I2C traffic goes through here
    private let audioQueue = DispatchQueue(label: "MonitorSound.audio") // output switching and revives
    private lazy var volume = VolumeSection(ddcQueue: ddcQueue)
    private var monitors: [ExternalMonitor] = []

    private var currentUID: String?
    /// True from sleep until the post-wake restore finishes: output changes in that window are
    /// macOS reacting to displays going away, not the user's choice.
    private var sleeping = false
    private var wakeWork: DispatchWorkItem?

    private var lastChosenUID: String? {
        get { UserDefaults.standard.string(forKey: Key.lastChosenOutput) }
        set { UserDefaults.standard.set(newValue, forKey: Key.lastChosenOutput) }
    }

    private var restoreAfterWake: Bool {
        get { UserDefaults.standard.object(forKey: Key.restoreAfterWake) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.restoreAfterWake) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        updateStatusIcon(level: nil, muted: false)
        volume.onLevelChange = { [weak self] level, muted in self?.updateStatusIcon(level: level, muted: muted) }
        menu.delegate = self
        statusItem.menu = menu

        currentUID = AudioOutput.current()?.uid
        if lastChosenUID == nil { lastChosenUID = currentUID }
        AudioOutput.observeCurrent { [weak self] in self?.outputChanged() }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(willSleep), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(didWake), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(rediscoverMonitors),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        rediscoverMonitors()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = AudioOutput.current()

        menu.addItem(Self.sectionHeader("Sound"))
        showVolume(for: current)
        menu.addItem(volume.item)

        menu.addItem(.separator())
        menu.addItem(Self.sectionHeader("Output"))
        let outputs = AudioOutput.allOutputs()
        // Get the other monitors ready while the menu is open, so the one you pick plays at once.
        for device in outputs where device.isDisplayAudio && device != current {
            reviveIfNeeded(device)
        }
        for device in outputs {
            let item = NSMenuItem(title: device.name, action: #selector(selectOutput(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: Self.symbolName(for: device), accessibilityDescription: nil)
            if #available(macOS 14.4, *) {
                item.subtitle = device.connection
            } else {
                item.attributedTitle = Self.twoColumnTitle(device.name, device.connection)
            }
            item.setAccessibilityLabel("\(device.name), \(device.connection)")
            item.representedObject = device.uid
            item.state = device == current ? .on : .off
            item.target = self
            menu.addItem(item)
        }

        menu.addItem(.separator())
        addItem("Restore Output After Wake", #selector(toggleRestoreAfterWake)).state = restoreAfterWake ? .on : .off
        addItem("Launch at Login", #selector(toggleLaunchAtLogin)).state =
            SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MonitorSound", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private static func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14, *) { return .sectionHeader(title: title) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func symbolName(for device: AudioDevice) -> String {
        switch device.transport {
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "hifispeaker"
        }
    }

    /// Menu bar icon follows the selected output's volume, like the macOS Sound icon.
    private func updateStatusIcon(level: Double?, muted: Bool) {
        let image: NSImage?
        if muted {
            image = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: "MonitorSound, muted")
        } else if let level {
            image = NSImage(systemSymbolName: "speaker.wave.3.fill", variableValue: level,
                            accessibilityDescription: "MonitorSound, volume \(Int(level * 100))%")
        } else {
            image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "MonitorSound")
        }
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    private func showVolume(for device: AudioDevice?) {
        volume.show(device, monitor: device.flatMap(monitor(for:)))
    }

    /// "LG ULTRAFINE        HDMI", with the connection right-aligned and dimmed (before macOS 14.4).
    private static func twoColumnTitle(_ name: String, _ connection: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 260)]
        let title = NSMutableAttributedString(string: "\(name)\t", attributes: [.paragraphStyle: style, .font: NSFont.menuFont(ofSize: 0)])
        title.append(NSAttributedString(string: connection, attributes: [
            .paragraphStyle: style,
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return title
    }

    @discardableResult
    private func addItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func monitor(for device: AudioDevice) -> ExternalMonitor? {
        // macOS gives a monitor's audio device the same UID as the display's EDID UUID.
        monitors.first { $0.edidUUID == device.uid }
    }

    @objc private func rediscoverMonitors() {
        ddcQueue.async {
            let found = ExternalMonitor.discover()
            DispatchQueue.main.async {
                self.monitors = found
                self.showVolume(for: AudioOutput.current()) // refresh the menu bar icon
            }
        }
    }

    // MARK: Actions

    @objc private func selectOutput(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String,
              let device = AudioOutput.allOutputs().first(where: { $0.uid == uid }) else { return }
        lastChosenUID = uid
        // Revive before switching, so apps never open a stuck monitor; re-picking the current
        // output fixes it too.
        audioQueue.async { AudioOutput.select(device) }
    }

    /// Display audio can be selected yet stuck silent; check it and kick it if so.
    private func reviveIfNeeded(_ device: AudioDevice) {
        guard device.isDisplayAudio else { return }
        audioQueue.async { AudioOutput.revive(device) }
    }

    @objc private func toggleRestoreAfterWake(_ sender: NSMenuItem) {
        restoreAfterWake.toggle()
        sender.state = restoreAfterWake ? .on : .off
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
        sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: Remembering the chosen output across sleep

    /// Records output changes made anywhere (this menu, System Settings, the Sound menu) as the
    /// user's choice, unless macOS made them because the previous device went away.
    private func outputChanged() {
        let previous = currentUID
        let current = AudioOutput.current()
        currentUID = current?.uid
        showVolume(for: current)
        guard !sleeping, let current, current.uid != previous else { return }
        reviveIfNeeded(current) // covers switches made here, in System Settings or the Sound menu
        let previousDevice = previous.flatMap { uid in AudioOutput.allOutputs().first { $0.uid == uid } }
        if previous == nil || previousDevice != nil { lastChosenUID = current.uid }
        // A monitor gets stuck within a few seconds of apps leaving it; fix it after that, so a
        // switch back from System Settings or the Sound menu plays straight away too.
        if let previousDevice, previousDevice.isDisplayAudio {
            audioQueue.asyncAfter(deadline: .now() + 5) { AudioOutput.revive(previousDevice) }
        }
    }

    @objc private func willSleep() {
        sleeping = true
        wakeWork?.cancel()
    }

    /// System wake and display wake both fire; collapse them into one restore, a few seconds
    /// later so the display link is back up.
    @objc private func didWake() {
        wakeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rediscoverMonitors()
            guard self.restoreAfterWake, let uid = self.lastChosenUID else {
                self.sleeping = false
                if let current = AudioOutput.current() { self.reviveIfNeeded(current) }
                return
            }
            self.audioQueue.async {
                AudioOutput.restore(uid: uid)
                DispatchQueue.main.async {
                    self.currentUID = AudioOutput.current()?.uid
                    self.sleeping = false
                }
            }
        }
        wakeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}
