import AudioToolbox
import CoreAudio
import Foundation

public struct AudioDevice: Equatable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transport: UInt32

    /// Audio that travels over the display cable; these outputs often go silent after wake.
    public var isDisplayAudio: Bool {
        transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort
    }

    /// Connection type as System Settings shows it.
    public var connection: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeAggregate: return "Aggregate"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        default: return "Other"
        }
    }
}

/// System output devices, the default output and software volume (Core Audio).
public enum AudioOutput {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    public static func current() -> AudioDevice? {
        var id = AudioDeviceID()
        guard get(system, kAudioHardwarePropertyDefaultOutputDevice, &id) else { return nil }
        return device(id)
    }

    /// Visible output devices, in the order Core Audio reports them.
    public static func allOutputs() -> [AudioDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { hasOutputStreams($0) && canBeDefault($0) && !isHidden($0) }.compactMap(device)
    }

    @discardableResult
    public static func setCurrent(_ device: AudioDevice) -> Bool {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = device.id
        return AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    /// Makes the device with `uid` the output again, waiting up to `timeout` seconds for it to
    /// reappear after wake. Blocks; call it off the main thread.
    @discardableResult
    public static func restore(uid: String, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var target = allOutputs().first { $0.uid == uid }
        while target == nil, Date() < deadline {
            sleep(1)
            target = allOutputs().first { $0.uid == uid }
        }
        guard let target else { return false }
        return select(target)
    }

    /// Makes `device` the output, reviving it first if it's stuck display audio: an app that
    /// opens a stuck device (Chrome, for one) stalls and doesn't recover when it's revived later.
    /// Blocks for up to about a second; call it off the main thread.
    @discardableResult
    public static func select(_ device: AudioDevice) -> Bool {
        let playing = !device.isDisplayAudio || revive(device)
        return (current() == device || setCurrent(device)) && playing
    }

    /// HDMI/DisplayPort audio sometimes gets stuck: the device is listed and can be selected,
    /// but it refuses to start (kAudioHardwareNotRunningError), so apps play silence and
    /// videos freeze waiting for the audio clock. Switching to another output and back doesn't
    /// help; changing the device's sample rate and back makes the driver set the link up again.
    /// Returns whether the device processes audio afterwards. Blocks for up to `timeout` seconds.
    @discardableResult
    public static func revive(_ device: AudioDevice, timeout: TimeInterval = 3) -> Bool {
        if isProcessing(device) { return true }
        guard let rate = nominalRate(device),
              let other = availableRates(device).first(where: { $0 != rate }) else { return false }
        setRate(device, other)
        setRate(device, rate)
        // The driver re-trains the link (0.6–0.8 s measured on LG UltraFine); poll rather than
        // guess, so sound starts as soon as the device does.
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isProcessing(device, timeout: 0.15) { return true }
            usleep(20_000)
        }
        return false
    }

    /// Whether the device actually runs: starts a silent IO callback and waits for the first cycle.
    public static func isProcessing(_ device: AudioDevice, timeout: TimeInterval = 0.3) -> Bool {
        let firstCycle = DispatchSemaphore(value: 0)
        let checked = DispatchSemaphore(value: 0)
        var signaled = false // only touched on the IO thread
        var procID: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, device.id, nil, { _, _, _, _, _ in
            if !signaled { signaled = true; firstCycle.signal() }
        }) == noErr, let procID else { return false }
        // On a stuck device AudioDeviceStart can block for ~10 s before failing, so start it on
        // another thread and give up after `timeout`; that thread cleans up when Start returns.
        DispatchQueue.global().async {
            let started = AudioDeviceStart(device.id, procID) == noErr
            checked.wait()
            if started { AudioDeviceStop(device.id, procID) }
            AudioDeviceDestroyIOProcID(device.id, procID)
        }
        let running = firstCycle.wait(timeout: .now() + timeout) == .success
        checked.signal()
        return running
    }

    private static func nominalRate(_ device: AudioDevice) -> Float64? {
        var rate: Float64 = 0
        return get(device.id, kAudioDevicePropertyNominalSampleRate, &rate) ? rate : nil
    }

    private static func availableRates(_ device: AudioDevice) -> [Float64] {
        var addr = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device.id, &addr, 0, nil, &size) == noErr else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device.id, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        return ranges.map(\.mMinimum)
    }

    private static func setRate(_ device: AudioDevice, _ rate: Float64) {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate = rate
        AudioObjectSetPropertyData(device.id, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &rate)
    }

    /// Calls `handler` on the main queue whenever the default output changes.
    public static func observeCurrent(_ handler: @escaping () -> Void) {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(system, &addr, .main) { _, _ in handler() }
    }

    // MARK: Software volume (devices that macOS can control directly)

    /// 0...1, or nil when macOS has no volume control for the device (HDMI/DisplayPort usually).
    public static func volume(_ device: AudioDevice) -> Float? {
        var value: Float32 = 0
        return isSettable(device.id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            && get(device.id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, &value, scope: kAudioObjectPropertyScopeOutput)
            ? value : nil
    }

    public static func setVolume(_ device: AudioDevice, _ value: Float) {
        set(device.id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(min(max(value, 0), 1)))
    }

    public static func isMuted(_ device: AudioDevice) -> Bool? {
        var value: UInt32 = 0
        return isSettable(device.id, kAudioDevicePropertyMute)
            && get(device.id, kAudioDevicePropertyMute, &value, scope: kAudioObjectPropertyScopeOutput)
            ? value != 0 : nil
    }

    public static func setMuted(_ device: AudioDevice, _ muted: Bool) {
        set(device.id, kAudioDevicePropertyMute, UInt32(muted ? 1 : 0))
    }

    /// Headphones get the headphones glyph in the macOS Sound menu: Bluetooth audio, or a
    /// built-in output whose current data source is the headphone jack ('hdpn').
    public static func isHeadphones(_ device: AudioDevice) -> Bool {
        if device.transport == kAudioDeviceTransportTypeBluetooth
            || device.transport == kAudioDeviceTransportTypeBluetoothLE { return true }
        var source: UInt32 = 0
        return get(device.id, kAudioDevicePropertyDataSource, &source, scope: kAudioObjectPropertyScopeOutput)
            && source == 0x6864_706E // 'hdpn'
    }

    // MARK: Helpers

    private static func device(_ id: AudioDeviceID) -> AudioDevice? {
        var uid: Unmanaged<CFString>?
        var name: Unmanaged<CFString>?
        var transport: UInt32 = 0
        guard get(id, kAudioDevicePropertyDeviceUID, &uid), let uid,
              get(id, kAudioObjectPropertyName, &name), let name else { return nil }
        _ = get(id, kAudioDevicePropertyTransportType, &transport)
        return AudioDevice(id: id, uid: uid.takeRetainedValue() as String,
                           name: name.takeRetainedValue() as String, transport: transport)
    }

    private static func hasOutputStreams(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    /// Devices like Zoom's virtual speaker can't be picked as the system output; System Settings hides them too.
    private static func canBeDefault(_ id: AudioDeviceID) -> Bool {
        var value: UInt32 = 0
        return get(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, &value, scope: kAudioObjectPropertyScopeOutput) && value != 0
    }

    private static func isHidden(_ id: AudioDeviceID) -> Bool {
        var hidden: UInt32 = 0
        return get(id, kAudioDevicePropertyIsHidden, &hidden) && hidden != 0
    }

    private static func isSettable(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var addr = address(selector, scope: kAudioObjectPropertyScopeOutput)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(id, &addr)
            && AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    private static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer.baseAddress!)
        } == noErr
    }

    private static func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) {
        var addr = address(selector, scope: kAudioObjectPropertyScopeOutput)
        withUnsafeBytes(of: value) { buffer in
            _ = AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(buffer.count), buffer.baseAddress!)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
