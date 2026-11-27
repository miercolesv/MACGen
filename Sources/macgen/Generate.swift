import ArgumentParser
import Foundation
import MACGenCore

struct Generate: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Generate random MAC addresses (default command).",
        discussion: """
        Addresses come from IEEE-assigned blocks. IEEE parent blocks and OUIs with the
        multicast bit set are never used. Filters combine with AND.

        Examples:
          macgen -n 10 --popular --category phones --show-vendor
          macgen -n 1000000 --registry L --exclude-private --seed 42 > macs.txt
          macgen --brand Apple --brand Samsung -f dot --lower
          macgen --local --prefix 02:00
        """
    )

    @Option(name: [.customShort("n"), .long], help: "Number of addresses.")
    var count: Int = 1

    @Option(name: .long, help: "Only vendors whose IEEE organization name contains this text (case-insensitive).")
    var vendor: String?

    @Option(name: .long, help: "Fixed prefix, e.g. 00:1A:2B, 70B3D57, or 02:00/12 for an exact bit length.")
    var prefix: String?

    @Option(name: [.customShort("r"), .long], help: "Registries to use: L (MA-L), M (MA-M), S (MA-S). Repeat or combine: -r L -r M, -r LM. Default: all.")
    var registry: [String] = []

    @Flag(name: .long, help: "Skip blocks registered as \"Private\".")
    var excludePrivate = false

    @Flag(name: .long, help: "Only well-known consumer brands (see brands.txt).")
    var popular = false

    @Option(name: .long, help: "Only this popular brand (repeatable, implies --popular). See `macgen brands`.")
    var brand: [String] = []

    @Option(name: .long, help: "Only popular brands in this category (repeatable, implies --popular): phones, computers, tv-consoles, routers, smart-home, wearables.")
    var category: [String] = []

    @Flag(name: .long, help: "Make every address equally likely (default: every prefix/block equally likely).")
    var perAddress = false

    @Option(name: .long, help: "Seed for reproducible output (xoshiro256++).")
    var seed: UInt64?

    @Flag(name: .long, help: "Use the system's cryptographically secure generator instead of xoshiro256++.")
    var secure = false

    @Flag(name: .long, help: "Generate locally administered unicast addresses (no vendor). Only --prefix applies.")
    var local = false

    @OptionGroup var output: FormatOptions

    @Flag(name: [.customShort("V"), .long], help: "Append a tab and the vendor name.")
    var showVendor = false

    @Flag(name: .long, help: "Print count, time and throughput to stderr.")
    var stats = false

    @Option(name: .long, help: "Use this brands file instead of the bundled brands.txt.")
    var brandsFile: String?

    func validate() throws {
        guard count >= 0 else { throw ValidationError("--count must not be negative") }
        if secure && seed != nil { throw ValidationError("--seed and --secure are mutually exclusive") }
    }

    func makeOptions() throws -> GenerationOptions {
        var options = GenerationOptions()
        if !registry.isEmpty { options.registries = try parseRegistries(registry) }
        options.vendorFilter = vendor
        if let prefix {
            guard let parsed = MACPrefix(prefix) else { throw ValidationError("invalid prefix '\(prefix)'") }
            options.prefix = parsed
        }
        options.excludePrivate = excludePrivate
        options.popularOnly = popular
        options.brands = brand
        options.categories = Set(try category.map { name in
            guard let category = BrandCategory(name: name) else {
                throw ValidationError("unknown category '\(name)'. Use: \(BrandCategory.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return category
        })
        options.weighting = perAddress ? .perAddress : .perPrefix
        options.locallyAdministered = local
        return options
    }

    func run() throws {
        let options = try makeOptions()
        let registry = try Resources.loadRegistry()
        let brands = options.usesBrands ? try Resources.loadBrands(file: brandsFile, registry: registry) : nil

        let pool: CandidatePool
        do { pool = try CandidatePool(registry: registry, options: options, brands: brands) }
        catch let error as GenerationError { throw ValidationError(error.description) }

        let source: RandomSource = secure ? .secure : seed.map { .seeded($0) } ?? .fast
        var generator = MACGenerator(pool: pool, source: source)
        let encoder = LineEncoder(formatter: output.formatter, includeVendor: showVendor, registry: registry)

        // Hot path: generate a chunk, encode it straight into the 64 KB buffer, fwrite when full.
        let chunk = 4096
        var addresses = [UInt64](repeating: 0, count: chunk)
        var vendorIDs = [UInt32](repeating: 0, count: chunk)
        var out = OutputBuffer()
        let clock = ContinuousClock()
        let start = clock.now

        var remaining = count
        while remaining > 0 {
            let n = min(chunk, remaining)
            generator.fill(addresses: &addresses, vendorIDs: &vendorIDs, count: n)
            var done = 0
            while done < n {
                let used = out.used
                let (consumed, written) = addresses.withUnsafeBufferPointer { a in
                    vendorIDs.withUnsafeBufferPointer { v in
                        out.bytes.withUnsafeMutableBytes { bytes in
                            encoder.encode(addresses: UnsafeBufferPointer(rebasing: a[done..<n]),
                                           vendorIDs: UnsafeBufferPointer(rebasing: v[done..<n]),
                                           into: UnsafeMutableRawBufferPointer(rebasing: bytes[used...]))
                        }
                    }
                }
                out.used += written
                done += consumed
                if done < n { out.flush() }
            }
            remaining -= n
        }
        out.flush()

        if stats {
            let elapsed = clock.now - start
            let rate = count > 0 ? Double(count) / max(seconds(elapsed), 1e-9) : 0
            printError(String(format: "macgen: %d addresses in %.3f s (%@addresses/s) from %d blocks, %@",
                              count, seconds(elapsed), formatRate(rate), pool.blockCount,
                              secure ? "SystemRandomNumberGenerator" : "xoshiro256++"))
        }
    }
}
