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

    /// Makes the device with `uid` the output again and, for HDMI/DisplayPort, re-opens its
    /// stream by switching to another output for a moment first (the manual fix for silent
    /// display audio). Waits up to `timeout` seconds for the device to reappear after wake.
    /// Blocks; call it off the main thread.
    @discardableResult
    public static func restore(uid: String, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var target = allOutputs().first { $0.uid == uid }
        while target == nil, Date() < deadline {
            sleep(1)
            target = allOutputs().first { $0.uid == uid }
        }
        guard let target else { return false }
        guard target.isDisplayAudio else { return current() == target || setCurrent(target) }

        let outputs = allOutputs()
        if let detour = outputs.first(where: { $0.transport == kAudioDeviceTransportTypeBuiltIn && $0 != target })
            ?? outputs.first(where: { $0 != target }) {
            setCurrent(detour)
            usleep(500_000) // tuning knob: shorter can leave the stream silent on some monitors
        }
        // The device may have been re-created with a new ID, so look it up again by UID.
        guard let fresh = allOutputs().first(where: { $0.uid == uid }) else { return false }
        return setCurrent(fresh)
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
