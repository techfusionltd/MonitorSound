import Foundation
import IOKit

// Private IOKit calls for DDC on Apple Silicon (also used by MonitorControl and m1ddc).
@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(_ service: CFTypeRef, _ chip: UInt32, _ offset: UInt32,
                                _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chip: UInt32, _ offset: UInt32,
                                 _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn

/// An external display reachable over DDC/CI.
/// Not thread-safe: callers must serialize I2C traffic (the app uses one serial queue).
public final class ExternalMonitor {
    public let productName: String
    /// EDID alphanumeric serial (falls back to the numeric one). Stable across reconnects.
    public let serial: String
    /// Link type from the Mac's side, e.g. "HDMI" or "DisplayPort" (USB-C).
    public let connection: String
    /// Matches the UID of this monitor's audio output device in Core Audio.
    public let edidUUID: String

    private let service: CFTypeRef
    private let chipAddress: UInt32

    public var displayName: String { "\(productName) · \(connection)" }

    private init(productName: String, serial: String, connection: String, edidUUID: String,
                 service: CFTypeRef, chipAddress: UInt32) {
        self.productName = productName
        self.serial = serial
        self.connection = connection
        self.edidUUID = edidUUID
        self.service = service
        self.chipAddress = chipAddress
    }

    /// Finds external monitors by walking the IOService plane in order: each AppleCLCD2
    /// (which carries the EDID UUID and product info) is followed by the DCPAVServiceProxy
    /// that talks to the same display.
    public static func discover() -> [ExternalMonitor] {
        var iter = io_iterator_t()
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane,
                                       IOOptionBits(kIORegistryIterateRecursively), &iter) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iter) }

        var pending: (uuid: String, product: [String: Any], connection: String)?
        var monitors: [ExternalMonitor] = []
        while case let entry = IOIteratorNext(iter), entry != 0 {
            defer { IOObjectRelease(entry) }
            switch registryName(entry) {
            case "AppleCLCD2":
                pending = nil
                guard let uuid = property(entry, "EDID UUID") as? String else { break }
                let attributes = property(entry, "DisplayAttributes") as? [String: Any]
                let downstream = (property(entry, "Transport") as? [String: Any])?["Downstream"] as? String
                pending = (uuid, attributes?["ProductAttributes"] as? [String: Any] ?? [:],
                           downstream == "DP" ? "DisplayPort" : downstream ?? "Unknown")
            case "DCPAVServiceProxy":
                guard let display = pending, property(entry, "Location") as? String == "External",
                      let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue()
                else { break }
                pending = nil
                let product = display.product
                monitors.append(ExternalMonitor(
                    productName: product["ProductName"] as? String ?? "External Display",
                    serial: product["AlphanumericSerialNumber"] as? String
                        ?? (product["SerialNumber"] as? Int).map(String.init) ?? display.uuid,
                    connection: display.connection,
                    edidUUID: display.uuid,
                    service: service,
                    // The MCDP29xx HDMI bridge in M1 Pro/Max MacBook Pros forwards DDC on 0xB7, not 0x37.
                    // (Found by m1ddc: https://github.com/waydabber/m1ddc)
                    chipAddress: isBehindMCDP29XX(entry) ? 0xB7 : 0x37))
            default:
                break
            }
        }
        return monitors
    }

    /// Reads a VCP value; nil if the monitor doesn't answer or doesn't support the code.
    public func read(_ code: UInt8) -> (current: Int, max: Int)? {
        for _ in 0..<4 {
            var request = DDCPacket.getVCP(code)
            usleep(10_000)
            guard IOAVServiceWriteI2C(service, chipAddress, UInt32(DDCPacket.hostAddress),
                                      &request, UInt32(request.count)) == KERN_SUCCESS else { continue }
            usleep(50_000) // DDC/CI asks for at least 40 ms before reading the reply
            var reply = [UInt8](repeating: 0, count: 12)
            guard IOAVServiceReadI2C(service, chipAddress, UInt32(DDCPacket.hostAddress),
                                     &reply, UInt32(reply.count)) == KERN_SUCCESS else { continue }
            switch DDCPacket.parseReply(reply, code: code) {
            case let .value(current, max): return (Int(current), Int(max))
            case .unsupported: return nil
            case .invalid: continue
            }
        }
        return nil
    }

    @discardableResult
    public func write(_ code: UInt8, _ value: Int) -> Bool {
        var packet = DDCPacket.setVCP(code, UInt16(clamping: value))
        var ok = false
        for _ in 0..<2 { // some monitors drop a single write
            usleep(10_000)
            if IOAVServiceWriteI2C(service, chipAddress, UInt32(DDCPacket.hostAddress),
                                   &packet, UInt32(packet.count)) == KERN_SUCCESS { ok = true }
        }
        return ok
    }

    private static func isBehindMCDP29XX(_ proxy: io_registry_entry_t) -> Bool {
        var parent = io_registry_entry_t()
        guard IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        return property(parent, "EPICProviderClass") as? String == "AppleDCPMCDP29XX"
    }

    private static func registryName(_ entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        IORegistryEntryGetName(entry, &buffer)
        return String(cString: buffer)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
