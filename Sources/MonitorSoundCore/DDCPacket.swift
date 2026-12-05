/// DDC/CI packet encoding and decoding (VESA MCCS "Get/Set VCP Feature").
public enum DDCPacket {
    /// Sub-address the host writes to; part of every checksum.
    public static let hostAddress: UInt8 = 0x51
    static let displayAddress: UInt8 = 0x6E

    public enum VCP {
        public static let volume: UInt8 = 0x62
        public static let mute: UInt8 = 0x8D // 1 = muted, 2 = unmuted
    }

    public enum Reply: Equatable {
        case value(current: UInt16, max: UInt16)
        case unsupported
        case invalid
    }

    /// Bytes for IOAVServiceWriteI2C that set `code` to `value`.
    public static func setVCP(_ code: UInt8, _ value: UInt16) -> [UInt8] {
        withChecksum([0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// Bytes for IOAVServiceWriteI2C that ask the display for the value of `code`.
    public static func getVCP(_ code: UInt8) -> [UInt8] {
        withChecksum([0x82, 0x01, code])
    }

    /// Decodes a "Get VCP Feature Reply":
    /// [0x6E, 0x88, 0x02, result, code, type, maxHi, maxLo, curHi, curLo, checksum].
    /// Monitors that ignore the request send a null message (6E 80 BE), which is `.invalid`.
    public static func parseReply(_ bytes: [UInt8], code: UInt8) -> Reply {
        guard bytes.count >= 11, bytes[0] == displayAddress, bytes[1] == 0x88,
              bytes[2] == 0x02, bytes[4] == code,
              bytes[0..<10].reduce(0x50, ^) == bytes[10] else { return .invalid }
        switch bytes[3] {
        case 0x00:
            return .value(current: UInt16(bytes[8]) << 8 | UInt16(bytes[9]),
                          max: UInt16(bytes[6]) << 8 | UInt16(bytes[7]))
        case 0x01:
            return .unsupported
        default:
            return .invalid
        }
    }

    private static func withChecksum(_ body: [UInt8]) -> [UInt8] {
        body + [body.reduce(displayAddress ^ hostAddress, ^)]
    }
}
