import Foundation
import Testing
@testable import MACGenCore

/// Named option sets for parameterized tests.
struct Scenario: CustomTestStringConvertible, Sendable {
    let name: String
    let options: GenerationOptions
    var testDescription: String { name }

    static let all: [Scenario] = {
        func make(_ name: String, _ configure: (inout GenerationOptions) -> Void) -> Scenario {
            var options = GenerationOptions()
            configure(&options)
            return Scenario(name: name, options: options)
        }
        return [
            make("default") { _ in },
            make("per-address") { $0.weighting = .perAddress },
            make("MA-L only") { $0.registries = [.maL] },
            make("MA-M only") { $0.registries = [.maM] },
            make("MA-S only") { $0.registries = [.maS] },
            make("exclude private") { $0.excludePrivate = true },
            make("vendor filter") { $0.vendorFilter = "cisco" },
            make("prefix inside MA-L") { $0.prefix = MACPrefix("00:00:0C:A") },
            make("prefix spanning MA-S blocks") { $0.prefix = MACPrefix("70:B3:D5") },
            make("popular") { $0.popularOnly = true },
            make("popular per-address") { $0.popularOnly = true; $0.weighting = .perAddress },
            make("category phones") { $0.categories = [.phones] },
            make("brand Apple + Sonos") { $0.brands = ["apple", "Sonos"] },
        ]
    }()
}

@Suite("Generation")
struct GenerationTests {
    let registry = Fixtures.registry

    @Test("Every generated MAC looks up to its own vendor and is unicast", arguments: Scenario.all)
    func generatedAddressesAreValid(_ scenario: Scenario) throws {
        let (addresses, vendors) = try Fixtures.generate(scenario.options, count: 50_000)
        let options = scenario.options
        let selectedBrands = options.usesBrands
            ? try CandidatePool.selectedBrands(options: options, catalog: Fixtures.catalog) : []
        var failures: [String] = []

        registry.withView { view in
            for (address, vendor) in zip(addresses, vendors) {
                let mac = MACAddress(rawValue: address)
                guard let index = view.longestMatch(address) else { failures.append("\(mac): no match"); continue }
                let entry = view.entry(at: index)
                if address & MACAddress.multicastBit != 0 { failures.append("\(mac): multicast") }
                if entry.vendorID != vendor { failures.append("\(mac): vendor \(entry.vendorID) != \(vendor)") }
                if !entry.flags.isGeneratable { failures.append("\(mac): from a parent/multicast block") }
                if !options.registries.contains(entry.kind) { failures.append("\(mac): registry \(entry.kind)") }
                if options.excludePrivate && entry.flags.contains(.privateEntry) { failures.append("\(mac): private") }
                if let prefix = options.prefix, !prefix.contains(mac) { failures.append("\(mac): outside prefix") }
                if let text = options.vendorFilter,
                   !String(decoding: view.vendorNameBytes(vendor), as: UTF8.self).localizedCaseInsensitiveContains(text) {
                    failures.append("\(mac): vendor filter")
                }
                if options.usesBrands {
                    let brand = Fixtures.brandIndex.brandOfVendor[Int(vendor)]
                    if brand == BrandIndex.none || !selectedBrands.contains(Int(brand)) { failures.append("\(mac): brand") }
                }
                if failures.count > 10 { break }
            }
        }
        #expect(failures.isEmpty, "\(failures)")
    }

    @Test func sameSeedSameOutput() throws {
        for scenario in Scenario.all {
            let a = try Fixtures.generate(scenario.options, count: 1_000, seed: 42)
            let b = try Fixtures.generate(scenario.options, count: 1_000, seed: 42)
            let c = try Fixtures.generate(scenario.options, count: 1_000, seed: 43)
            #expect(a.addresses == b.addresses, "\(scenario.name)")
            #expect(a.vendors == b.vendors, "\(scenario.name)")
            #expect(a.addresses != c.addresses, "\(scenario.name)")
        }
    }

    @Test func seededOutputIsStableAcrossChunking() throws {
        let pool = try CandidatePool(registry: registry, options: GenerationOptions())
        var one = MACGenerator(pool: pool, source: .seeded(7))
        var chunked = MACGenerator(pool: pool, source: .seeded(7))
        var a = [UInt64](repeating: 0, count: 1000), va = [UInt32](repeating: 0, count: 1000)
        one.fill(addresses: &a, vendorIDs: &va, count: 1000)
        var b: [UInt64] = []
        for _ in 0..<1000 { b.append(chunked.next().address.rawValue) }
        #expect(a == b)
    }

    @Test func secureSourceProducesValidAddresses() throws {
        let pool = try CandidatePool(registry: registry, options: GenerationOptions())
        var generator = MACGenerator(pool: pool, source: .secure)
        for _ in 0..<1000 {
            let (address, vendor) = generator.next()
            #expect(!address.isMulticast)
            #expect(registry.lookup(address)?.vendorID == vendor)
        }
    }

    @Test(arguments: [nil, "02", "0A:BC", "F6:00:00:00:01", "2"])
    func locallyAdministered(prefixText: String?) throws {
        var options = GenerationOptions()
        options.locallyAdministered = true
        options.prefix = prefixText.flatMap { MACPrefix($0) }
        let (addresses, vendors) = try Fixtures.generate(options, count: 20_000)
        for (address, vendor) in zip(addresses, vendors) {
            let mac = MACAddress(rawValue: address)
            #expect(mac.isLocallyAdministered && !mac.isMulticast)
            #expect(vendor == VendorID.locallyAdministered)
            if let prefix = options.prefix { #expect(prefix.contains(mac)) }
        }
        // Without a prefix, all 46 free bits vary.
        if prefixText == nil {
            let varying = addresses.reduce(0) { $0 | ($1 ^ addresses[0]) }
            #expect(varying == MACAddress.bitMask & ~(MACAddress.localBit | MACAddress.multicastBit))
        }
    }

    @Test func locallyAdministeredRejectsConflicts() {
        var options = GenerationOptions()
        options.locallyAdministered = true
        options.prefix = MACPrefix("00:11")      // U/L bit clear
        #expect(throws: GenerationError.self) { try CandidatePool(registry: registry, options: options) }
        options.prefix = MACPrefix("03")         // multicast bit set
        #expect(throws: GenerationError.self) { try CandidatePool(registry: registry, options: options) }
        options.prefix = nil
        options.vendorFilter = "Apple"
        #expect(throws: GenerationError.localWithFilters) { try CandidatePool(registry: registry, options: options) }
    }

    @Test func impossibleFiltersThrow() {
        var options = GenerationOptions()
        options.vendorFilter = "no vendor has this name 12345"
        #expect(throws: GenerationError.noMatchingBlocks) { try CandidatePool(registry: registry, options: options) }
        options = GenerationOptions()
        options.brands = ["Not A Brand"]
        #expect(throws: GenerationError.self) { try CandidatePool(registry: registry, options: options, brands: Fixtures.brandIndex) }
        options = GenerationOptions()
        options.registries = []
        #expect(throws: GenerationError.noRegistries) { try CandidatePool(registry: registry, options: options) }
    }

    /// MA-S blocks hold 4,096 addresses vs 16.7 M for MA-L. Per-prefix sampling picks
    /// them by count (~15 %); per-address sampling by size (~0.004 %).
    @Test func weightingModes() throws {
        var options = GenerationOptions()
        options.registries = [.maL, .maS]
        let pool = try CandidatePool(registry: registry, options: options)
        let maS = registry.entries(of: .maS).filter(\.flags.isGeneratable).count
        let expectedShare = Double(maS) / Double(pool.blockCount)

        func shareOfMAS(_ weighting: Weighting) throws -> Double {
            options.weighting = weighting
            let (addresses, _) = try Fixtures.generate(options, count: 200_000)
            let count = registry.withView { view in
                addresses.filter { view.longestMatch($0).map { view.entry(at: $0).kind == .maS } ?? false }.count
            }
            return Double(count) / Double(addresses.count)
        }
        let perPrefix = try shareOfMAS(.perPrefix)
        let perAddress = try shareOfMAS(.perAddress)
        #expect(abs(perPrefix - expectedShare) < 0.01)
        #expect(perAddress < 0.001)
    }

    @Test func xoshiroMatchesReferenceImplementation() {
        // Reference: xoshiro256plusplus.c seeded with splitmix64(42).
        var rng = Xoshiro256PlusPlus(seed: 42)
        #expect(rng.next() == 0xD076_4D4F_4476_689F)
        #expect(rng.next() == 0x519E_4174_576F_3791)
        #expect(rng.next() == 0xFBE0_7CFB_0C24_ED8C)
        #expect(rng.next() == 0xB37D_9F60_0CD8_35B8)
    }

    @Test func batchGenerationSupportsCancellation() async throws {
        let pool = try CandidatePool(registry: registry, options: GenerationOptions())
        let task = Task {
            try await MACBatch.generate(count: 50_000_000, generator: MACGenerator(pool: pool, source: .seeded(1)), chunkSize: 1 << 12) { done in
                if done >= 1 << 14 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }

        let batch = try await MACBatch.generate(count: 10_000, generator: MACGenerator(pool: pool, source: .seeded(1)))
        #expect(batch.count == 10_000)
        #expect(batch.addresses == (try Fixtures.generate(GenerationOptions(), count: 10_000).addresses))
    }
}
