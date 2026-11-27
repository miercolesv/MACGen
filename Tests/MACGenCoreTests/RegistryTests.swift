import Foundation
import Testing
@testable import MACGenCore

@Suite("Registry")
struct RegistryTests {
    let registry = Fixtures.registry

    @Test func countsMatchTheCSVFiles() {
        let rows = Fixtures.csvRows
        #expect(registry.count(of: .maL) == rows.filter { $0.registry == "MA-L" }.count)
        #expect(registry.count(of: .maM) == rows.filter { $0.registry == "MA-M" }.count)
        #expect(registry.count(of: .maS) == rows.filter { $0.registry == "MA-S" }.count)
        #expect(registry.entryCount > 50_000)
    }

    @Test func everyCSVRowLooksUpToItsOwnName() throws {
        var failures: [String] = []
        for row in Fixtures.csvRows {
            let prefix = try #require(MACPrefix(row.assignment))
            guard let entry = registry.lookup(prefix: prefix) else { failures.append("\(row.assignment): no match"); continue }
            let name = registry.vendorName(entry.vendorID)
            if entry.prefix != prefix || entry.kind.description != row.registry || name != row.name {
                failures.append("\(row.assignment): got \(entry.kind) \(entry.prefix) \(name), expected \(row.name)")
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(10))")
    }

    @Test func sortedPrefixesPerRegistry() {
        for kind in RegistryKind.allCases {
            let prefixes = registry.entries(of: kind).map(\.prefix.value)
            #expect(zip(prefixes, prefixes.dropFirst()).allSatisfy { $0 < $1 }, "\(kind) not strictly sorted")
        }
    }

    @Test func longestPrefixMatchPrefersNestedBlocks() throws {
        // Any MA-M / MA-S block sits inside an IEEE parent; lookups must return the longer block.
        for kind in [RegistryKind.maM, .maS] {
            let entry = try #require(registry.entries(of: kind).first { !$0.flags.contains(.privateEntry) })
            let address = MACAddress(rawValue: entry.prefix.value | 0x1)
            #expect(registry.lookup(address)?.kind == kind)
            #expect(registry.lookup(address)?.vendorID == entry.vendorID)
        }
    }

    @Test func parentBlocksAndMulticastOUIsAreFlagged() {
        let ieee = registry.vendorIDs(containing: "IEEE Registration Authority")
        let entries = registry.entries(of: .maL)
        for entry in entries where ieee.contains(entry.vendorID) {
            #expect(entry.flags.contains(.parentBlock))
        }
        for entry in entries where entry.prefix.value & MACAddress.multicastBit != 0 {
            #expect(entry.flags.contains(.multicast))
            #expect(!entry.flags.isGeneratable)
        }
        // Every MA-M / MA-S block's containing MA-L block (if registered) is a parent.
        let byPrefix = Dictionary(uniqueKeysWithValues: entries.map { ($0.prefix.value, $0) })
        for kind in [RegistryKind.maM, .maS] {
            for child in registry.entries(of: kind) {
                if let parent = byPrefix[child.prefix.value & MACPrefix.mask(24)] {
                    #expect(parent.flags.contains(.parentBlock))
                }
            }
        }
    }

    @Test func knownVendors() throws {
        #expect(registry.vendorName(try #require(registry.lookup(MACAddress("3C:22:FB:12:34:56")!)).vendorID) == "Apple, Inc.")
        #expect(registry.vendorName(try #require(registry.lookup(MACAddress("00:00:0C:00:00:01")!)).vendorID) == "Cisco Systems, Inc")
        #expect(registry.lookup(MACAddress("02:00:00:00:00:00")!) == nil)
    }

    @Test func partialPrefixLookup() throws {
        let entry = try #require(registry.lookup(prefix: MACPrefix("3C:22:FB")!))
        #expect(entry.kind == .maL)
        #expect(registry.lookup(prefix: MACPrefix("3C:22")!) == nil)
    }

    @Test func rejectsCorruptData() {
        #expect(throws: RegistryError.self) { try Registry(data: Data(repeating: 0, count: 64)) }
        #expect(throws: RegistryError.self) { try Registry(data: Data()) }
    }
}
