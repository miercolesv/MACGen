import Foundation

/// Output notation.
public enum MACFormat: String, CaseIterable, Sendable, Hashable {
    case colon   // AA:BB:CC:DD:EE:FF
    case dash    // AA-BB-CC-DD-EE-FF
    case dot     // AABB.CCDD.EEFF (Cisco)
    case plain   // AABBCCDDEEFF

    public var length: Int {
        switch self {
        case .colon, .dash: 17
        case .dot: 14
        case .plain: 12
        }
    }

    public var example: String {
        switch self {
        case .colon: "AA:BB:CC:DD:EE:FF"
        case .dash: "AA-BB-CC-DD-EE-FF"
        case .dot: "AABB.CCDD.EEFF"
        case .plain: "AABBCCDDEEFF"
        }
    }
}

public enum LetterCase: String, CaseIterable, Sendable, Hashable {
    case upper, lower
}

/// Writes addresses as ASCII. The hex conversion is branch-free (SWAR): all
/// nibbles are converted at once inside 64-bit words.
public struct MACFormatter: Sendable, Hashable {
    public var format: MACFormat
    public var letterCase: LetterCase

    public init(format: MACFormat = .colon, letterCase: LetterCase = .upper) {
        self.format = format
        self.letterCase = letterCase
    }

    /// Spreads the 8 nibbles of `x` into 8 ASCII hex bytes, most significant
    /// nibble in the lowest byte (so a little-endian store prints it first).
    @inline(__always)
    static func hex8(_ x: UInt32, letterOffset: UInt64) -> UInt64 {
        var v = UInt64(x)
        v = (v | v << 16) & 0x0000_FFFF_0000_FFFF
        v = (v | v << 8) & 0x00FF_00FF_00FF_00FF
        v = (v | v << 4) & 0x0F0F_0F0F_0F0F_0F0F
        v = v.byteSwapped
        // For nibbles > 9 add the gap between '9'+1 and 'A' (7) or 'a' (39).
        let letters = ((v &+ 0x0606_0606_0606_0606) >> 4) & 0x0101_0101_0101_0101
        return v &+ 0x3030_3030_3030_3030 &+ letters &* letterOffset
    }

    /// Writes the address at `p` and returns the number of bytes written (`format.length`).
    @inline(__always)
    public func write(_ address: UInt64, to p: UnsafeMutableRawPointer) -> Int {
        let offset: UInt64 = letterCase == .upper ? 7 : 39
        let high = Self.hex8(UInt32(truncatingIfNeeded: address >> 16), letterOffset: offset)   // 8 chars: AABBCCDD
        let low = Self.hex8(UInt32(truncatingIfNeeded: address & 0xFFFF) << 16, letterOffset: offset) // 4 chars: EEFF
        switch format {
        case .plain:
            p.storeBytes(of: high, as: UInt64.self)
            p.storeBytes(of: UInt32(truncatingIfNeeded: low), toByteOffset: 8, as: UInt32.self)
            return 12
        case .colon, .dash:
            let s = UInt64(format == .colon ? UInt8(ascii: ":") : UInt8(ascii: "-"))
            // Bytes 0...7: A A s B B s C C
            let w0 = (high & 0xFFFF) | s << 16 | ((high >> 16) & 0xFFFF) << 24 | s << 40 | ((high >> 32) & 0xFFFF) << 48
            // Bytes 9...16: D D s E E s F F
            let w1 = ((high >> 48) & 0xFFFF) | s << 16 | (low & 0xFFFF) << 24 | s << 40 | ((low >> 16) & 0xFFFF) << 48
            p.storeBytes(of: w0, as: UInt64.self)
            p.storeBytes(of: UInt8(truncatingIfNeeded: s), toByteOffset: 8, as: UInt8.self)
            p.storeBytes(of: w1, toByteOffset: 9, as: UInt64.self)
            return 17
        case .dot:
            let dot = UInt8(ascii: ".")
            p.storeBytes(of: UInt32(truncatingIfNeeded: high), as: UInt32.self)
            p.storeBytes(of: dot, toByteOffset: 4, as: UInt8.self)
            p.storeBytes(of: UInt32(truncatingIfNeeded: high >> 32), toByteOffset: 5, as: UInt32.self)
            p.storeBytes(of: dot, toByteOffset: 9, as: UInt8.self)
            p.storeBytes(of: UInt32(truncatingIfNeeded: low), toByteOffset: 10, as: UInt32.self)
            return 14
        }
    }

    public func string(_ address: MACAddress) -> String {
        String(unsafeUninitializedCapacity: 17) { buffer in
            write(address.rawValue, to: UnsafeMutableRawPointer(buffer.baseAddress!))
        }
    }
}

/// Encodes generated addresses as text lines into caller-provided byte buffers:
/// `ADDRESS\n`, or `ADDRESS<TAB>Vendor name\n` when `includeVendor` is set.
/// No `String` is created per address.
public struct LineEncoder: Sendable {
    public let formatter: MACFormatter
    public let includeVendor: Bool
    public let registry: Registry

    public init(formatter: MACFormatter, includeVendor: Bool, registry: Registry) {
        self.formatter = formatter
        self.includeVendor = includeVendor
        self.registry = registry
    }

    /// Encodes as many complete lines as fit into `output`.
    /// Returns the number of addresses consumed and bytes written.
    public func encode(addresses: UnsafeBufferPointer<UInt64>,
                       vendorIDs: UnsafeBufferPointer<UInt32>,
                       into output: UnsafeMutableRawBufferPointer) -> (consumed: Int, written: Int) {
        guard let base = output.baseAddress else { return (0, 0) }
        let capacity = output.count
        let fixed = formatter.format.length + 1
        var used = 0
        var i = 0
        let count = addresses.count

        if !includeVendor {
            // The SWAR stores write up to 17 bytes, so keep that much headroom.
            while i < count && used + max(fixed, 18) <= capacity {
                used += formatter.write(addresses[i], to: base + used)
                base.storeBytes(of: UInt8(ascii: "\n"), toByteOffset: used, as: UInt8.self)
                used += 1
                i += 1
            }
            return (i, used)
        }

        registry.withView { view in
            while i < count {
                let name = view.vendorNameBytes(vendorIDs[i])
                guard used + max(fixed, 18) + 1 + name.count <= capacity else { break }
                used += formatter.write(addresses[i], to: base + used)
                base.storeBytes(of: UInt8(ascii: "\t"), toByteOffset: used, as: UInt8.self)
                (base + used + 1).copyMemory(from: name.baseAddress!, byteCount: name.count)
                used += 1 + name.count
                base.storeBytes(of: UInt8(ascii: "\n"), toByteOffset: used, as: UInt8.self)
                used += 1
                i += 1
            }
        }
        return (i, used)
    }

    /// Encodes everything into one `Data` (used for clipboard and file export).
    public func encodeAll(addresses: [UInt64], vendorIDs: [UInt32]) -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 20)
        addresses.withUnsafeBufferPointer { a in
            vendorIDs.withUnsafeBufferPointer { v in
                var start = 0
                while start < a.count {
                    let (consumed, written) = chunk.withUnsafeMutableBytes { out in
                        encode(addresses: UnsafeBufferPointer(rebasing: a[start...]),
                               vendorIDs: UnsafeBufferPointer(rebasing: v[start...]),
                               into: out)
                    }
                    data.append(chunk, count: written)
                    start += consumed
                }
            }
        }
        return data
    }
}
