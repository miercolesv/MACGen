import Foundation
import Testing
@testable import MACGenCore

@Suite("Formatting and parsing")
struct FormatTests {
    let address = MACAddress(rawValue: 0x0A1B_2C3D_4E5F)

    @Test func formats() {
        #expect(MACFormatter(format: .colon).string(address) == "0A:1B:2C:3D:4E:5F")
        #expect(MACFormatter(format: .dash).string(address) == "0A-1B-2C-3D-4E-5F")
        #expect(MACFormatter(format: .dot).string(address) == "0A1B.2C3D.4E5F")
        #expect(MACFormatter(format: .plain).string(address) == "0A1B2C3D4E5F")
        #expect(MACFormatter(format: .colon, letterCase: .lower).string(address) == "0a:1b:2c:3d:4e:5f")
        #expect(MACFormatter(format: .plain, letterCase: .lower).string(MACAddress(rawValue: 0xFFFF_FFFF_FFFF)) == "ffffffffffff")
        #expect(MACFormatter(format: .colon).string(MACAddress(rawValue: 0)) == "00:00:00:00:00:00")
    }

    @Test(arguments: MACFormat.allCases, LetterCase.allCases)
    func roundTripMatchesReference(format: MACFormat, letterCase: LetterCase) {
        let formatter = MACFormatter(format: format, letterCase: letterCase)
        var rng = Xoshiro256PlusPlus(seed: 9)
        for _ in 0..<10_000 {
            let mac = MACAddress(rawValue: rng.next())
            let text = formatter.string(mac)
            #expect(text == reference(mac.rawValue, format, letterCase))
            #expect(MACAddress(text) == mac)
        }
    }

    /// Straightforward formatter to check the SWAR implementation against.
    func reference(_ value: UInt64, _ format: MACFormat, _ letterCase: LetterCase) -> String {
        var hex = String(value, radix: 16, uppercase: letterCase == .upper)
        hex = String(repeating: "0", count: 12 - hex.count) + hex
        let chars = Array(hex)
        func groups(_ size: Int) -> [String] { stride(from: 0, to: 12, by: size).map { String(chars[$0..<$0 + size]) } }
        switch format {
        case .colon: return groups(2).joined(separator: ":")
        case .dash: return groups(2).joined(separator: "-")
        case .dot: return groups(4).joined(separator: ".")
        case .plain: return hex
        }
    }

    @Test func parsing() {
        #expect(MACAddress("0a:1b:2c:3d:4e:5f") == address)
        #expect(MACAddress(" 0A1B.2C3D.4E5F\r") == address)
        #expect(MACAddress("0A-1B-2C-3D-4E-5F") == address)
        #expect(MACAddress("0A:1B:2C:3D:4E") == nil)
        #expect(MACAddress("0A:1B:2C:3D:4E:5F:00") == nil)
        #expect(MACAddress("0G:1B:2C:3D:4E:5F") == nil)
        #expect(MACPrefix("70:B3:D5:7")?.bitCount == 28)
        #expect(MACPrefix("02:00/7")?.bitCount == 7)
        #expect(MACPrefix("02/9") == nil)
        #expect(MACPrefix("")  == nil)
        #expect(MACPrefix("70B3D57")?.description == "70:B3:D5:7/28")
    }

    @Test(arguments: [false, true])
    func lineEncoderMatchesStrings(includeVendor: Bool) throws {
        let registry = Fixtures.registry
        let (addresses, vendors) = try Fixtures.generate(GenerationOptions(), count: 5_000)
        let formatter = MACFormatter(format: .dash, letterCase: .lower)
        let encoder = LineEncoder(formatter: formatter, includeVendor: includeVendor, registry: registry)

        // Small output buffers force many partial encodes.
        var text = Data()
        var buffer = [UInt8](repeating: 0, count: 300)
        var start = 0
        while start < addresses.count {
            let (consumed, written) = addresses.withUnsafeBufferPointer { a in
                vendors.withUnsafeBufferPointer { v in
                    buffer.withUnsafeMutableBytes { out in
                        encoder.encode(addresses: UnsafeBufferPointer(rebasing: a[start...]),
                                       vendorIDs: UnsafeBufferPointer(rebasing: v[start...]), into: out)
                    }
                }
            }
            #expect(consumed > 0)
            text.append(contentsOf: buffer[0..<written])
            start += consumed
        }
        let expected = zip(addresses, vendors).map { address, vendor in
            formatter.string(MACAddress(rawValue: address)) + (includeVendor ? "\t" + registry.vendorName(vendor) : "") + "\n"
        }.joined()
        #expect(String(decoding: text, as: UTF8.self) == expected)
        #expect(encoder.encodeAll(addresses: addresses, vendorIDs: vendors) == Data(expected.utf8))
    }
}
