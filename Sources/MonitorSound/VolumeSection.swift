import Cocoa
import MonitorSoundCore

/// Volume slider and mute toggle for the selected output. Monitor speakers on HDMI/DisplayPort
/// are driven over DDC/CI; anything macOS can control itself uses Core Audio.
final class VolumeSection: NSObject {
    private enum Backend {
        case ddc(ExternalMonitor)
        case system(AudioDevice)
        case none
    }

    let items: [NSMenuItem]

    private let header = NSMenuItem(title: "Volume", action: nil, keyEquivalent: "")
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let valueLabel = NSTextField(labelWithString: "")
    private let muteItem = NSMenuItem(title: "Mute", action: nil, keyEquivalent: "")
    private let ddcQueue: DispatchQueue
    private var backend = Backend.none
    private var generation = 0 // ignores late reads from a previous selection
    private var pendingValue: Int?

    init(ddcQueue: DispatchQueue) {
        self.ddcQueue = ddcQueue
        header.isEnabled = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 30))
        slider.frame = NSRect(x: 20, y: 4, width: 210, height: 22)
        slider.isContinuous = true
        valueLabel.frame = NSRect(x: 236, y: 7, width: 36, height: 16)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        container.addSubview(slider)
        container.addSubview(valueLabel)
        let sliderItem = NSMenuItem()
        sliderItem.view = container
        items = [header, sliderItem, muteItem]
        super.init()

        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.setAccessibilityLabel("Output volume")
        muteItem.target = self
        muteItem.action = #selector(toggleMute)
    }

    /// Points the controls at `device` and loads its current volume.
    func show(_ device: AudioDevice?, monitor: ExternalMonitor?) {
        generation += 1
        pendingValue = nil
        setControls(enabled: false, title: device.map { "Volume · \($0.name) (\($0.connection))" } ?? "Volume")
        guard let device else { backend = .none; return }

        if device.isDisplayAudio, let monitor {
            backend = .ddc(monitor)
            let token = generation
            ddcQueue.async { [weak self] in
                let volume = monitor.read(DDCPacket.VCP.volume)
                let mute = monitor.read(DDCPacket.VCP.mute)
                DispatchQueue.main.async {
                    guard let self, token == self.generation else { return }
                    guard let volume else {
                        return self.setControls(enabled: false, title: "\(device.name) (\(device.connection)): no DDC response")
                    }
                    self.load(value: volume.current, max: volume.max, muted: mute.map { $0.current == 1 })
                }
            }
        } else if let volume = AudioOutput.volume(device) {
            backend = .system(device)
            load(value: Int((volume * 100).rounded()), max: 100, muted: AudioOutput.isMuted(device))
        } else {
            backend = .none
            setControls(enabled: false, title: "\(device.name): use the device's own volume")
        }
    }

    private func load(value: Int, max: Int, muted: Bool?) {
        slider.maxValue = Double(Swift.max(max, 1))
        slider.integerValue = value
        valueLabel.stringValue = "\(value)"
        muteItem.state = muted == true ? .on : .off
        muteItem.isHidden = muted == nil
        slider.isEnabled = true
        muteItem.isEnabled = true
    }

    private func setControls(enabled: Bool, title: String) {
        header.title = title
        slider.isEnabled = enabled
        muteItem.isEnabled = enabled
        if !enabled { valueLabel.stringValue = "" }
    }

    @objc private func sliderMoved() {
        valueLabel.stringValue = "\(slider.integerValue)"
        switch backend {
        case let .ddc(monitor): sendDDCVolume(slider.integerValue, to: monitor)
        case let .system(device): AudioOutput.setVolume(device, Float(slider.integerValue) / 100)
        case .none: break
        }
    }

    @objc private func toggleMute() {
        let mute = muteItem.state == .off
        muteItem.state = mute ? .on : .off
        switch backend {
        case let .ddc(monitor): ddcQueue.async { monitor.write(DDCPacket.VCP.mute, mute ? 1 : 2) }
        case let .system(device): AudioOutput.setMuted(device, mute)
        case .none: break
        }
    }

    /// DDC writes are slow, so slider drags are coalesced: only the latest value is sent
    /// once the previous write finishes.
    private func sendDDCVolume(_ value: Int, to monitor: ExternalMonitor) {
        let idle = pendingValue == nil
        pendingValue = value
        guard idle else { return }
        ddcQueue.async { [weak self] in
            var next: Int? = DispatchQueue.main.sync { self?.pendingValue }
            while let value = next {
                monitor.write(DDCPacket.VCP.volume, value)
                next = DispatchQueue.main.sync { () -> Int? in
                    guard let self else { return nil }
                    if self.pendingValue == value { self.pendingValue = nil }
                    return self.pendingValue
                }
            }
        }
    }
}
