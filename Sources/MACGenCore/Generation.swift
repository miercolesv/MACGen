import Foundation

/// How addresses are spread over the matching blocks.
public enum Weighting: String, CaseIterable, Sendable, Hashable {
    /// Every matching block (prefix) is equally likely. An MA-S block (4,096
    /// addresses) is picked as often as an MA-L block (16.7 million).
    case perPrefix = "prefix"
    /// Every address in the matching blocks is equally likely, so large blocks
    /// are picked proportionally more often.
    case perAddress = "address"
}

/// Generation filters and modes. All filters combine with AND.
public struct GenerationOptions: Sendable, Hashable {
    /// Registries to draw from.
    public var registries: Set<RegistryKind> = Set(RegistryKind.allCases)
    /// Case-insensitive substring of the IEEE organization name.
    public var vendorFilter: String? = nil
    /// Every address starts with this prefix.
    public var prefix: MACPrefix? = nil
    /// Skip blocks whose organization name is "Private".
    public var excludePrivate = false
    /// Only blocks belonging to a brand in `brands.txt`.
    public var popularOnly = false
    /// Restrict popular brands to these names (implies `popularOnly`).
    public var brands: [String] = []
    /// Restrict popular brands to these categories (implies `popularOnly`).
    public var categories: Set<BrandCategory> = []
    public var weighting: Weighting = .perPrefix
    /// Generate locally administered unicast addresses (U/L bit set) instead of
    /// registry addresses. Only `prefix` applies in this mode.
    public var locallyAdministered = false

    public init() {}

    /// True when the popular-brands catalog is needed.
    public var usesBrands: Bool { popularOnly || !brands.isEmpty || !categories.isEmpty }
}

public enum GenerationError: Error, CustomStringConvertible, Equatable {
    case noMatchingBlocks
    case noRegistries
    case unknownBrand(String, available: [String])
    case brandCatalogRequired
    case localWithFilters
    case localPrefixConflict(MACPrefix)

    public var description: String {
        switch self {
        case .noMatchingBlocks:
            "no registry block matches the filters"
        case .noRegistries:
            "select at least one registry (MA-L, MA-M or MA-S)"
        case .unknownBrand(let name, let available):
            "unknown brand '\(name)'. Available: \(available.joined(separator: ", "))"
        case .brandCatalogRequired:
            "the popular-brands filter needs a brand catalog"
        case .localWithFilters:
            "locally administered addresses have no vendor: vendor, brand and registry filters do not apply"
        case .localPrefixConflict(let prefix):
            "prefix \(prefix) conflicts with locally administered unicast (first octet must have bit 1 set and bit 0 clear, e.g. x2, x6, xA, xE)"
        }
    }
}

/// The set of blocks matching some `GenerationOptions`, prepared for fast sampling.
/// Build it once, then create any number of generators from it.
public struct CandidatePool: Sendable {
    /// One block to draw from: `value | (random & hostMask)`.
    struct Candidate: Sendable {
        var value: UInt64
        var hostMask: UInt64
        var vendorID: UInt32
    }

    /// Candidates with the same host-bit count, used for per-address weighting.
    struct SizeClass: Sendable {
        var start: Int
        var end: Int
        var hostBits: UInt64
        /// Number of addresses in the class: (end - start) << hostBits.
        var weight: UInt64
    }

    let candidates: [Candidate]
    let classes: [SizeClass]
    let totalWeight: UInt64
    public let weighting: Weighting

    /// Number of blocks addresses are drawn from.
    public var blockCount: Int { candidates.count }

    /// Number of distinct addresses that can be generated.
    public var addressCount: UInt64 { totalWeight }

    public init(registry: Registry, options: GenerationOptions, brands: BrandIndex? = nil) throws {
        weighting = options.weighting

        if options.locallyAdministered {
            guard options.vendorFilter == nil, !options.usesBrands, !options.excludePrivate,
                  options.registries == Set(RegistryKind.allCases) else {
                throw GenerationError.localWithFilters
            }
            let candidate = try Self.locallyAdministered(prefix: options.prefix)
            candidates = [candidate]
            let hostBits = UInt64(candidate.hostMask.nonzeroBitCount)
            classes = [SizeClass(start: 0, end: 1, hostBits: hostBits, weight: 1 << hostBits)]
            totalWeight = 1 << hostBits
            return
        }

        guard !options.registries.isEmpty else { throw GenerationError.noRegistries }

        // Vendor allow-list from the name filter and the brand filter.
        var allowed: [Bool]? = nil
        if let text = options.vendorFilter, !text.isEmpty {
            var mask = [Bool](repeating: false, count: registry.vendorCount)
            for id in registry.vendorIDs(containing: text) { mask[Int(id)] = true }
            allowed = mask
        }
        if options.usesBrands {
            guard let brands else { throw GenerationError.brandCatalogRequired }
            let selected = try Self.selectedBrands(options: options, catalog: brands.catalog)
            var mask = allowed ?? [Bool](repeating: true, count: registry.vendorCount)
            for id in mask.indices where mask[id] {
                let brand = brands.brandOfVendor[id]
                mask[id] = brand != BrandIndex.none && selected.contains(Int(brand))
            }
            allowed = mask
        }

        var collected: [Candidate] = []
        registry.withView { view in
            for kind in options.registries.sorted() {
                let blockBits = kind.prefixBits
                for index in view.indices(of: kind) {
                    let info = view.info(at: index)
                    let flags = EntryFlags(rawValue: info >> 24)
                    guard flags.isGeneratable else { continue }
                    if options.excludePrivate && flags.contains(.privateEntry) { continue }
                    let vendorID = info & 0x00FF_FFFF
                    if let allowed, !allowed[Int(vendorID)] { continue }

                    var block = MACPrefix(value: view.prefix(at: index), bitCount: blockBits)
                    if let fixed = options.prefix {
                        guard block.overlaps(fixed) else { continue }
                        if fixed.bitCount > block.bitCount { block = fixed }
                    }
                    collected.append(Candidate(value: block.value, hostMask: ~block.mask & MACAddress.bitMask, vendorID: vendorID))
                }
            }
        }
        guard !collected.isEmpty else { throw GenerationError.noMatchingBlocks }

        // Group by block size (stable) so per-address sampling can pick a size class first.
        collected.sort { $0.hostMask.nonzeroBitCount > $1.hostMask.nonzeroBitCount }
        var classes: [SizeClass] = []
        var total: UInt64 = 0
        var start = 0
        while start < collected.count {
            let hostBits = collected[start].hostMask.nonzeroBitCount
            var end = start
            while end < collected.count && collected[end].hostMask.nonzeroBitCount == hostBits { end += 1 }
            let weight = UInt64(end - start) << UInt64(hostBits)
            classes.append(SizeClass(start: start, end: end, hostBits: UInt64(hostBits), weight: weight))
            total += weight
            start = end
        }
        self.candidates = collected
        self.classes = classes
        self.totalWeight = total
    }

    static func selectedBrands(options: GenerationOptions, catalog: BrandCatalog) throws -> Set<Int> {
        var selected = Set(catalog.brands.indices)
        if !options.brands.isEmpty {
            var named = Set<Int>()
            for name in options.brands {
                guard let index = catalog.brandIndex(named: name) else {
                    throw GenerationError.unknownBrand(name, available: catalog.brands.map(\.name))
                }
                named.insert(index)
            }
            selected.formIntersection(named)
        }
        if !options.categories.isEmpty {
            selected = selected.filter { !options.categories.isDisjoint(with: catalog.brands[$0].categories) }
        }
        return selected
    }

    /// Unicast, locally administered: bit 41 set, bit 40 clear, the rest random
    /// except for the bits fixed by `prefix`.
    static func locallyAdministered(prefix: MACPrefix?) throws -> Candidate {
        let prefix = prefix ?? MACPrefix(value: 0, bitCount: 0)
        let fixedMask = prefix.mask | MACAddress.localBit | MACAddress.multicastBit
        // If the prefix covers bit 41 or bit 40, it must agree with the required values.
        if prefix.mask & MACAddress.localBit != 0 && prefix.value & MACAddress.localBit == 0 {
            throw GenerationError.localPrefixConflict(prefix)
        }
        if prefix.mask & MACAddress.multicastBit != 0 && prefix.value & MACAddress.multicastBit != 0 {
            throw GenerationError.localPrefixConflict(prefix)
        }
        return Candidate(
            value: (prefix.value | MACAddress.localBit) & ~MACAddress.multicastBit,
            hostMask: ~fixedMask & MACAddress.bitMask,
            vendorID: VendorID.locallyAdministered
        )
    }
}

/// Generates addresses from a `CandidatePool`. A value type: copy it to fork the
/// random state, and keep one per thread.
public struct MACGenerator: Sendable {
    public let pool: CandidatePool
    var fast: Xoshiro256PlusPlus
    let secure: Bool

    public init(pool: CandidatePool, source: RandomSource = .fast) {
        self.pool = pool
        switch source {
        case .fast: fast = Xoshiro256PlusPlus(); secure = false
        case .seeded(let seed): fast = Xoshiro256PlusPlus(seed: seed); secure = false
        case .secure: fast = Xoshiro256PlusPlus(seed: 0); secure = true
        }
    }

    /// Fills both buffers (which must have the same count) with addresses and their vendor IDs.
    public mutating func fill(addresses: UnsafeMutableBufferPointer<UInt64>, vendorIDs: UnsafeMutableBufferPointer<UInt32>) {
        precondition(addresses.count == vendorIDs.count)
        if secure {
            var system = SystemRandomNumberGenerator()
            fill(addresses, vendorIDs, using: &system)
        } else {
            var rng = fast
            fill(addresses, vendorIDs, using: &rng)
            fast = rng
        }
    }

    /// Convenience wrapper: fills the first `count` elements of the arrays.
    public mutating func fill(addresses: inout [UInt64], vendorIDs: inout [UInt32], count: Int) {
        addresses.withUnsafeMutableBufferPointer { a in
            vendorIDs.withUnsafeMutableBufferPointer { v in
                fill(addresses: UnsafeMutableBufferPointer(rebasing: a[0..<count]),
                     vendorIDs: UnsafeMutableBufferPointer(rebasing: v[0..<count]))
            }
        }
    }

    /// Generates a single address with its vendor ID.
    public mutating func next() -> (address: MACAddress, vendorID: UInt32) {
        var address: UInt64 = 0
        var vendor: UInt32 = 0
        withUnsafeMutablePointer(to: &address) { a in
            withUnsafeMutablePointer(to: &vendor) { v in
                fill(addresses: UnsafeMutableBufferPointer(start: a, count: 1),
                     vendorIDs: UnsafeMutableBufferPointer(start: v, count: 1))
            }
        }
        return (MACAddress(rawValue: address), vendor)
    }

    /// The hot loop, specialized for each generator type.
    @inline(__always)
    private func fill<R: RandomNumberGenerator>(_ addresses: UnsafeMutableBufferPointer<UInt64>,
                                                _ vendorIDs: UnsafeMutableBufferPointer<UInt32>,
                                                using rng: inout R) {
        let out = addresses.baseAddress!
        let vendors = vendorIDs.baseAddress!
        let count = addresses.count
        pool.candidates.withUnsafeBufferPointer { candidates in
            let c = candidates.baseAddress!
            if pool.weighting == .perPrefix || pool.classes.count == 1 && candidates.count == 1 {
                // Uniform over blocks: one draw for the block, one for the host bits.
                let n = UInt64(candidates.count)
                for i in 0..<count {
                    let k = c[Int(truncatingIfNeeded: rng.next(upperBound: n))]
                    out[i] = k.value | (rng.next() & k.hostMask)
                    vendors[i] = k.vendorID
                }
            } else {
                // Uniform over addresses: a single draw r in [0, total) selects the
                // size class, the block (r >> hostBits) and the host bits (r & mask).
                pool.classes.withUnsafeBufferPointer { classes in
                    let total = pool.totalWeight
                    for i in 0..<count {
                        var r = rng.next(upperBound: total)
                        var j = 0
                        while r >= classes[j].weight { r &-= classes[j].weight; j &+= 1 }
                        let cls = classes[j]
                        let k = c[cls.start &+ Int(truncatingIfNeeded: r >> cls.hostBits)]
                        out[i] = k.value | (r & k.hostMask)
                        vendors[i] = k.vendorID
                    }
                }
            }
        }
    }
}
