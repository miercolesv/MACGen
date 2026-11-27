import AppKit
import MACGenCore
import Observation

/// UI state. All generation, lookup and formatting logic lives in MACGenCore;
/// this type only collects input, runs work off the main actor and keeps results.
@MainActor
@Observable
final class AppModel {
    static let maxCount = 10_000_000
    /// Rows shown in the table; copy and export always include the whole batch.
    static let maxDisplayedRows = 100_000

    // Loaded resources
    private(set) var registry: Registry?
    private(set) var brandIndex: BrandIndex?
    private(set) var loadError: String?

    // Filters
    var popularOnly = false
    var category: BrandCategory? = nil
    var brandName: String? = nil
    var registries: Set<RegistryKind> = Set(RegistryKind.allCases)
    var vendorFilter = ""
    var prefixText = ""
    var excludePrivate = false
    var perAddress = false
    var locallyAdministered = false
    var seedText = ""
    var secure = false

    // Output
    var count = 100
    var format: MACFormat = .colon
    var lowercase = false

    // Results
    private(set) var batch = MACBatch()
    private(set) var isGenerating = false
    private(set) var progress = 0.0
    private(set) var status = ""

    var lookupText = ""

    private var generationTask: Task<MACBatch, Error>?
    private var generationID = 0

    var formatter: MACFormatter { MACFormatter(format: format, letterCase: lowercase ? .lower : .upper) }

    /// Brands available for the current category.
    var availableBrands: [Brand] {
        guard let catalog = brandIndex?.catalog else { return [] }
        return category.map(catalog.brands(in:)) ?? catalog.brands
    }

    func load() async {
        guard registry == nil else { return }
        do {
            let (registry, index) = try await Task.detached(priority: .userInitiated) {
                let registry = try Registry.bundled()
                return (registry, BrandIndex(registry: registry, catalog: try BrandCatalog.bundled()))
            }.value
            self.registry = registry
            self.brandIndex = index
            status = "\(registry.entryCount.formatted()) registry blocks, \(registry.vendorCount.formatted()) vendors"
        } catch {
            loadError = String(describing: error)
        }
    }

    func makeOptions() throws -> GenerationOptions {
        var options = GenerationOptions()
        options.registries = registries
        options.vendorFilter = vendorFilter.isEmpty ? nil : vendorFilter
        if !prefixText.isEmpty {
            guard let prefix = MACPrefix(prefixText) else { throw AppError("Invalid prefix “\(prefixText)”.") }
            options.prefix = prefix
        }
        options.excludePrivate = excludePrivate
        options.popularOnly = popularOnly
        if popularOnly {
            if let category { options.categories = [category] }
            if let brandName { options.brands = [brandName] }
        }
        options.weighting = perAddress ? .perAddress : .perPrefix
        options.locallyAdministered = locallyAdministered
        return options
    }

    func makeSource() throws -> RandomSource {
        if secure { return .secure }
        let trimmed = seedText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .fast }
        guard let seed = UInt64(trimmed) else { throw AppError("The seed must be a whole number between 0 and \(UInt64.max).") }
        return .seeded(seed)
    }

    func generate() {
        guard let registry, !isGenerating else { return }
        let options: GenerationOptions
        let source: RandomSource
        do {
            options = try makeOptions()
            source = try makeSource()
        } catch {
            status = String(describing: error)
            return
        }
        let count = min(max(count, 1), Self.maxCount)
        let brands = brandIndex

        generationID += 1
        let id = generationID
        isGenerating = true
        progress = 0
        status = "Generating…"

        // CPU-bound work runs on a background executor; progress hops back to the main actor.
        let report: @Sendable (Int) async -> Void = { [weak self] done in
            await self?.updateProgress(Double(done) / Double(count), id: id)
        }
        let task = Task.detached(priority: .userInitiated) {
            let pool = try CandidatePool(registry: registry, options: options, brands: brands)
            return try await MACBatch.generate(count: count, generator: MACGenerator(pool: pool, source: source), progress: report)
        }
        generationTask = task

        Task {
            do {
                let result = try await task.value
                guard id == generationID else { return }
                batch = result
                status = "\(result.count.formatted()) addresses in \(result.duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))) (\(Int(result.addressesPerSecond).formatted()) addresses/s)"
            } catch is CancellationError {
                if id == generationID { status = "Cancelled." }
            } catch {
                if id == generationID { status = String(describing: error) }
            }
            if id == generationID { isGenerating = false }
        }
    }

    private func updateProgress(_ value: Double, id: Int) {
        if id == generationID { progress = value }
    }

    func cancel() {
        generationTask?.cancel()
    }

    // MARK: - Results

    func vendorName(_ id: UInt32) -> String { registry?.vendorName(id) ?? "" }

    func addressString(_ address: UInt64) -> String { formatter.string(MACAddress(rawValue: address)) }

    /// Text for the whole batch (or selected rows), encoded off the main actor.
    func text(rows: Set<Int>? = nil) async -> Data {
        guard let registry else { return Data() }
        let encoder = LineEncoder(formatter: formatter, includeVendor: true, registry: registry)
        var addresses = batch.addresses
        var vendors = batch.vendorIDs
        if let rows {
            let sorted = rows.sorted()
            addresses = sorted.map { batch.addresses[$0] }
            vendors = sorted.map { batch.vendorIDs[$0] }
        }
        return await Task.detached(priority: .userInitiated) { [addresses, vendors] in
            encoder.encodeAll(addresses: addresses, vendorIDs: vendors)
        }.value
    }

    func copyToClipboard(rows: Set<Int>? = nil) async {
        let data = await text(rows: rows)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(String(decoding: data, as: UTF8.self), forType: .string)
        status = "Copied \((rows?.count ?? batch.count).formatted()) addresses."
    }

    // MARK: - Lookup

    /// Vendor for the lookup field, updated on every keystroke. Accepts full
    /// addresses and partial prefixes such as `3C:22:F`.
    var lookupResult: String {
        let text = lookupText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let registry else { return "" }
        if let address = MACAddress(text) {
            guard let entry = registry.lookup(address) else {
                return address.isLocallyAdministered ? "Locally administered (no vendor)" : "Unknown vendor"
            }
            return "\(registry.vendorName(entry.vendorID))  ·  \(entry.kind) \(entry.prefix)"
        }
        guard let prefix = MACPrefix(text) else { return "Not a MAC address" }
        guard let entry = registry.lookup(prefix: prefix) else {
            return prefix.bitCount < 24 ? "Keep typing…" : "Unknown vendor"
        }
        return "\(registry.vendorName(entry.vendorID))  ·  \(entry.kind) \(entry.prefix)"
    }
}

struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
