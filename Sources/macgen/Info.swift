import ArgumentParser
import Foundation
import MACGenCore

struct Brands: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the popular brands and categories from brands.txt.",
        discussion: "Use --matches to review which IEEE organization names each brand pattern selects."
    )

    @Option(name: .long, help: "Only brands in this category.")
    var category: String?

    @Flag(name: .long, help: "Print every IEEE organization name matched by each brand.")
    var matches = false

    @Option(name: .long, help: "Use this brands file instead of the bundled brands.txt.")
    var brandsFile: String?

    func run() throws {
        let registry = try Resources.loadRegistry()
        let index = try Resources.loadBrands(file: brandsFile, registry: registry)
        var filter: BrandCategory? = nil
        if let category {
            guard let parsed = BrandCategory(name: category) else { throw ValidationError("unknown category '\(category)'") }
            filter = parsed
        }

        // Block counts per brand.
        var blocks = [Int](repeating: 0, count: index.catalog.brands.count)
        for kind in RegistryKind.allCases {
            for entry in registry.entries(of: kind) where entry.flags.isGeneratable {
                let b = index.brandOfVendor[Int(entry.vendorID)]
                if b != BrandIndex.none { blocks[Int(b)] += 1 }
            }
        }

        if filter == nil {
            print("Categories: " + BrandCategory.allCases.map(\.rawValue).joined(separator: ", ") + "\n")
        }
        for (i, brand) in index.catalog.brands.enumerated() where filter.map(brand.categories.contains) ?? true {
            let categories = brand.categories.map(\.rawValue).joined(separator: ", ")
            print(pad(brand.name, 14) + pad(String(blocks[i]), -6) + " blocks   " + categories)
            if matches {
                for id in index.vendorIDs(ofBrand: i) { print("    \(registry.vendorName(id))") }
            }
        }
    }
}

struct Vendors: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Search IEEE organization names (to pick a --vendor filter).")

    @Argument(help: "Text to search for (case-insensitive).")
    var text: String

    func run() throws {
        let registry = try Resources.loadRegistry()
        let ids = Set(registry.vendorIDs(containing: text))
        var counts: [UInt32: [Int]] = [:]
        for kind in RegistryKind.allCases {
            for entry in registry.entries(of: kind) where ids.contains(entry.vendorID) {
                counts[entry.vendorID, default: [0, 0, 0]][kind.rawValue] += 1
            }
        }
        print("  MA-L  MA-M  MA-S  Organization")
        for id in ids.sorted(by: { counts[$0]!.reduce(0, +) > counts[$1]!.reduce(0, +) }) {
            let c = counts[id]!
            print(String(format: "%6d%6d%6d  %@", c[0], c[1], c[2], registry.vendorName(id)))
        }
    }
}

struct Bench: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Measure throughput in addresses per second.")

    @Option(name: [.customShort("n"), .long], help: "Addresses per measurement.")
    var count: Int = 20_000_000

    func run() throws {
        let registry = try Resources.loadRegistry()
        let brands = try Resources.loadBrands(file: nil, registry: registry)
        var popular = GenerationOptions(); popular.popularOnly = true
        var perAddress = GenerationOptions(); perAddress.weighting = .perAddress
        let all = try CandidatePool(registry: registry, options: GenerationOptions())
        let popularPool = try CandidatePool(registry: registry, options: popular, brands: brands)
        let perAddressPool = try CandidatePool(registry: registry, options: perAddress)

        let colon = LineEncoder(formatter: MACFormatter(), includeVendor: false, registry: registry)
        let withVendor = LineEncoder(formatter: MACFormatter(), includeVendor: true, registry: registry)

        let results: [Benchmark.Result] = [
            Benchmark.generate(name: "generate, xoshiro256++", count: count, generator: MACGenerator(pool: all, source: .seeded(1))),
            Benchmark.generate(name: "generate, per-address weighting", count: count, generator: MACGenerator(pool: perAddressPool, source: .seeded(1))),
            Benchmark.generate(name: "generate, --secure", count: count / 4, generator: MACGenerator(pool: all, source: .secure)),
            Benchmark.generateAndEncode(name: "generate + format (colon)", count: count, generator: MACGenerator(pool: all, source: .seeded(1)), encoder: colon),
            Benchmark.generateAndEncode(name: "generate + format + vendor", count: count, generator: MACGenerator(pool: all, source: .seeded(1)), encoder: withVendor),
            Benchmark.generateAndEncode(name: "popular + format + vendor", count: count, generator: MACGenerator(pool: popularPool, source: .seeded(1)), encoder: withVendor),
            Benchmark.lookup(name: "lookup (longest-prefix match)", count: count, registry: registry),
        ]
        print("Registry: \(registry.count(of: .maL)) MA-L, \(registry.count(of: .maM)) MA-M, \(registry.count(of: .maS)) MA-S, \(registry.vendorCount) vendors")
        print("Pools: all \(all.blockCount) blocks, popular \(popularPool.blockCount) blocks\n")
        for r in results {
            print(pad(r.name, 34) + pad(formatRate(r.addressesPerSecond), -10) + "addresses/s"
                  + String(format: "  (%d in %.3f s)", r.count, seconds(r.duration)))
        }
    }
}
