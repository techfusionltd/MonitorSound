import Cocoa
import MonitorSoundCore

/// Control Center–style volume row for the selected output: a mute button, a slider and a
/// loud-speaker glyph, with a caption when the output can't be controlled. Monitor speakers on
/// HDMI/DisplayPort are driven over DDC/CI; anything macOS can control itself uses Core Audio.
final class VolumeSection: NSObject {
    private enum Backend {
        case ddc(ExternalMonitor)
        case system(AudioDevice)
        case none
    }

    let item = NSMenuItem()
    /// Called with the volume as 0...1 (nil when unknown) and the mute state.
    var onLevelChange: ((Double?, Bool) -> Void)?

    private static let width: CGFloat = 300
    private let container = NSView()
    private let muteButton = NSButton()
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let loudIcon = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private let ddcQueue: DispatchQueue
    private var backend = Backend.none
    private var muted = false
    private var generation = 0 // ignores late reads from a previous selection
    private var pendingValue: Int?

    init(ddcQueue: DispatchQueue) {
        self.ddcQueue = ddcQueue
        super.init()

        muteButton.isBordered = false
        muteButton.imagePosition = .imageOnly
        muteButton.contentTintColor = .secondaryLabelColor
        muteButton.target = self
        muteButton.action = #selector(toggleMute)
        muteButton.setAccessibilityLabel("Mute")

        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.setAccessibilityLabel("Output volume")

        loudIcon.image = Self.symbol("speaker.wave.3.fill")
        loudIcon.contentTintColor = .secondaryLabelColor

        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .secondaryLabelColor
        caption.lineBreakMode = .byTruncatingTail

        [muteButton, slider, loudIcon, caption].forEach(container.addSubview)
        item.view = container
        layout(caption: nil)
        updateMuteButton()
    }

    /// Points the controls at `device` and loads its current volume.
    func show(_ device: AudioDevice?, monitor: ExternalMonitor?) {
        generation += 1
        pendingValue = nil
        setEnabled(false)
        guard let device else { return unavailable(nil) }

        if device.isDisplayAudio, let monitor {
            backend = .ddc(monitor)
            let token = generation
            ddcQueue.async { [weak self] in
                let volume = monitor.read(DDCPacket.VCP.volume)
                let mute = monitor.read(DDCPacket.VCP.mute)
                DispatchQueue.main.async {
                    guard let self, token == self.generation else { return }
                    guard let volume else {
                        return self.unavailable("No DDC response. Turn on DDC/CI in the monitor's menu.")
                    }
                    self.load(value: volume.current, max: volume.max, muted: mute.map { $0.current == 1 })
                }
            }
        } else if let volume = AudioOutput.volume(device) {
            backend = .system(device)
            load(value: Int((volume * 100).rounded()), max: 100, muted: AudioOutput.isMuted(device))
        } else {
            unavailable("Use the volume control on \(device.name).")
        }
    }

    private func load(value: Int, max: Int, muted: Bool?) {
        slider.maxValue = Double(Swift.max(max, 1))
        slider.integerValue = value
        self.muted = muted ?? false
        layout(caption: nil)
        setEnabled(true)
        muteButton.isEnabled = muted != nil // monitor has no DDC mute
        updateMuteButton()
        reportLevel()
    }

    private func unavailable(_ message: String?) {
        backend = .none
        slider.integerValue = 0
        muted = false
        updateMuteButton()
        layout(caption: message)
        onLevelChange?(nil, false)
    }

    private func setEnabled(_ enabled: Bool) {
        slider.isEnabled = enabled
        muteButton.isEnabled = enabled
    }

    private func layout(caption message: String?) {
        let captionHeight: CGFloat = message == nil ? 0 : 18
        container.frame = NSRect(x: 0, y: 0, width: Self.width, height: 32 + captionHeight)
        let rowY = captionHeight + 5
        muteButton.frame = NSRect(x: 16, y: rowY, width: 22, height: 22)
        slider.frame = NSRect(x: 44, y: rowY, width: Self.width - 44 - 46, height: 22)
        loudIcon.frame = NSRect(x: Self.width - 40, y: rowY, width: 24, height: 22)
        caption.isHidden = message == nil
        caption.stringValue = message ?? ""
        caption.frame = NSRect(x: 18, y: 4, width: Self.width - 36, height: 16)
    }

    private func updateMuteButton() {
        muteButton.image = Self.symbol(muted ? "speaker.slash.fill" : "speaker.fill")
        muteButton.setAccessibilityLabel(muted ? "Unmute" : "Mute")
    }

    private func reportLevel() {
        onLevelChange?(slider.doubleValue / slider.maxValue, muted)
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    @objc private func sliderMoved() {
        switch backend {
        case let .ddc(monitor): sendDDCVolume(slider.integerValue, to: monitor)
        case let .system(device): AudioOutput.setVolume(device, Float(slider.integerValue) / 100)
        case .none: break
        }
        reportLevel()
    }

    @objc private func toggleMute() {
        muted.toggle()
        let mute = muted
        switch backend {
        case let .ddc(monitor): ddcQueue.async { monitor.write(DDCPacket.VCP.mute, mute ? 1 : 2) }
        case let .system(device): AudioOutput.setMuted(device, mute)
        case .none: break
        }
        updateMuteButton()
        reportLevel()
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
