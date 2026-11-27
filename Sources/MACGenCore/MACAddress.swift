import Foundation

/// A 48-bit IEEE 802 MAC address stored in the low 48 bits of a `UInt64`.
public struct MACAddress: Hashable, Comparable, Sendable, CustomStringConvertible {
    public static let bitMask: UInt64 = 0xFFFF_FFFF_FFFF

    /// I/G bit: least significant bit of the first octet.
    public static let multicastBit: UInt64 = 1 << 40
    /// U/L bit: second least significant bit of the first octet.
    public static let localBit: UInt64 = 1 << 41

    public var rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue & Self.bitMask
    }

    /// Parses `AA:BB:CC:DD:EE:FF`, `AA-BB-CC-DD-EE-FF`, `AABB.CCDD.EEFF`, `AABBCCDDEEFF`
    /// (any case, surrounding whitespace allowed).
    public init?(_ string: some StringProtocol) {
        var utf8 = Array(string.utf8)
        guard let address = utf8.withUnsafeMutableBytes({ Self.parse(UnsafeRawBufferPointer($0)) }) else { return nil }
        self = address
    }

    /// Byte-level parser used by bulk lookup. Accepts exactly 12 hex digits; the
    /// separators `:`, `-`, `.` and surrounding spaces/tabs/CR are ignored.
    public static func parse(_ bytes: UnsafeRawBufferPointer) -> MACAddress? {
        var value: UInt64 = 0
        var digits = 0
        for byte in bytes {
            if let nibble = hexValue(byte) {
                guard digits < 12 else { return nil }
                value = value << 4 | UInt64(nibble)
                digits += 1
            } else if byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".")
                        || byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r") {
                continue
            } else {
                return nil
            }
        }
        return digits == 12 ? MACAddress(rawValue: value) : nil
    }

    @inline(__always)
    static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte &- UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte &- UInt8(ascii: "a") &+ 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte &- UInt8(ascii: "A") &+ 10
        default: return nil
        }
    }

    public var isMulticast: Bool { rawValue & Self.multicastBit != 0 }
    public var isLocallyAdministered: Bool { rawValue & Self.localBit != 0 }

    public var description: String { MACFormatter().string(self) }

    public static func < (lhs: MACAddress, rhs: MACAddress) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A prefix of 0...48 bits, stored left-aligned in 48 bits (unused low bits are zero).
public struct MACPrefix: Hashable, Sendable, CustomStringConvertible {
    public let value: UInt64
    public let bitCount: Int

    public init(value: UInt64, bitCount: Int) {
        precondition((0...48).contains(bitCount))
        self.bitCount = bitCount
        self.value = value & Self.mask(bitCount)
    }

    /// Parses hex digits with optional separators, e.g. `00:1A:2B`, `001A2B3`, `70-B3-D5-7`.
    /// An optional `/bits` suffix narrows the length: `02:00/7`.
    public init?(_ string: some StringProtocol) {
        let parts = string.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        var value: UInt64 = 0
        var digits = 0
        for byte in parts[0].utf8 {
            if let nibble = MACAddress.hexValue(byte) {
                guard digits < 12 else { return nil }
                value = value << 4 | UInt64(nibble)
                digits += 1
            } else if byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".")
                        || byte == UInt8(ascii: " ") {
                continue
            } else {
                return nil
            }
        }
        guard digits > 0 else { return nil }
        var bits = digits * 4
        if parts.count == 2 {
            guard let explicit = Int(parts[1]), (1...bits).contains(explicit) else { return nil }
            bits = explicit
        }
        self.init(value: value << UInt64(48 - digits * 4), bitCount: bits)
    }

    @inline(__always)
    public static func mask(_ bits: Int) -> UInt64 {
        bits == 0 ? 0 : (MACAddress.bitMask << UInt64(48 - bits)) & MACAddress.bitMask
    }

    public var mask: UInt64 { Self.mask(bitCount) }

    /// Number of addresses covered by the prefix.
    public var addressCount: UInt64 { 1 << UInt64(48 - bitCount) }

    public func contains(_ address: MACAddress) -> Bool {
        address.rawValue & mask == value
    }

    /// True if either prefix contains the other.
    public func overlaps(_ other: MACPrefix) -> Bool {
        (value ^ other.value) & Self.mask(min(bitCount, other.bitCount)) == 0
    }

    /// Hex digits covering the prefix, colon separated per octet, plus `/bits`.
    /// Example: `70:B3:D5:7/28`.
    public var description: String {
        let digits = (bitCount + 3) / 4
        let hex = String(value, radix: 16, uppercase: true)
        let padded = String(repeating: "0", count: 12 - hex.count) + hex
        var out = ""
        for (i, c) in padded.prefix(digits).enumerated() {
            if i > 0 && i % 2 == 0 { out.append(":") }
            out.append(c)
        }
        return "\(out)/\(bitCount)"
    }
}
