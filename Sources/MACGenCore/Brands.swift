import Foundation

/// Consumer product categories used by the popular-brands filter.
public enum BrandCategory: String, CaseIterable, Sendable, Hashable, Comparable, CustomStringConvertible {
    case phones
    case computers
    case tvConsoles = "tv-consoles"
    case routers
    case smartHome = "smart-home"
    case wearables

    /// Lenient parsing: `tv`, `consoles`, `TV/Consoles`, `smart home`, `smarthome`, ...
    public init?(name: String) {
        let key = name.lowercased().filter { $0.isLetter }
        switch key {
        case "phones", "phone", "mobile", "mobiles": self = .phones
        case "computers", "computer", "pc", "pcs", "laptops": self = .computers
        case "tvconsoles", "tv", "tvs", "consoles", "console", "tvandconsoles": self = .tvConsoles
        case "routers", "router", "homerouters", "network": self = .routers
        case "smarthome", "home", "iot": self = .smartHome
        case "wearables", "wearable", "watches": self = .wearables
        default: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .phones: "Phones"
        case .computers: "Computers"
        case .tvConsoles: "TV & Consoles"
        case .routers: "Home Routers"
        case .smartHome: "Smart Home"
        case .wearables: "Wearables"
        }
    }

    public var description: String { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// One pattern from `brands.txt`, already normalized.
public struct BrandPattern: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Hashable { case wordPrefix, exact, exclude }

    public let kind: Kind
    public let words: [UInt8]

    /// Matches a name already passed through `BrandCatalog.normalize`.
    @inline(__always)
    func matches(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        guard name.count >= words.count else { return false }
        for i in 0..<words.count where name[i] != words[i] { return false }
        switch kind {
        case .exact: return name.count == words.count
        case .wordPrefix, .exclude: return name.count == words.count || name[words.count] == UInt8(ascii: " ")
        }
    }

    public var description: String {
        let text = String(decoding: words, as: UTF8.self)
        switch kind {
        case .wordPrefix: return text
        case .exact: return "=" + text
        case .exclude: return "!" + text
        }
    }
}

public struct Brand: Hashable, Sendable, Identifiable {
    public let name: String
    public let categories: [BrandCategory]
    public let patterns: [BrandPattern]
    public var id: String { name }

    /// Exclusions first, then any include pattern.
    func matches(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        var included = false
        for pattern in patterns where pattern.matches(name) {
            if pattern.kind == .exclude { return false }
            included = true
        }
        return included
    }
}

public enum BrandCatalogError: Error, CustomStringConvertible {
    case missingResource
    case syntax(line: Int, message: String)

    public var description: String {
        switch self {
        case .missingResource: "brands.txt not found in the MACGenCore bundle"
        case .syntax(let line, let message): "brands.txt line \(line): \(message)"
        }
    }
}

/// The editable list of popular consumer brands (`Resources/brands.txt`).
public struct BrandCatalog: Sendable {
    public let brands: [Brand]

    public static func bundled() throws -> BrandCatalog {
        guard let url = Bundle.module.url(forResource: "brands", withExtension: "txt") else {
            throw BrandCatalogError.missingResource
        }
        return try BrandCatalog(contentsOf: url)
    }

    public init(contentsOf url: URL) throws {
        try self.init(text: String(contentsOf: url, encoding: .utf8))
    }

    public init(text: String) throws {
        var brands: [Brand] = []
        var seen = Set<String>()
        for (number, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let lineNumber = number + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 3 else {
                throw BrandCatalogError.syntax(line: lineNumber, message: "expected 'Brand | categories | patterns'")
            }
            let name = fields[0]
            guard !name.isEmpty else { throw BrandCatalogError.syntax(line: lineNumber, message: "empty brand name") }
            guard seen.insert(name.lowercased()).inserted else {
                throw BrandCatalogError.syntax(line: lineNumber, message: "duplicate brand '\(name)'")
            }

            var categories: [BrandCategory] = []
            for item in fields[1].split(separator: ",") {
                let text = item.trimmingCharacters(in: .whitespaces)
                guard let category = BrandCategory(name: text) else {
                    throw BrandCatalogError.syntax(line: lineNumber, message: "unknown category '\(text)'")
                }
                categories.append(category)
            }
            guard !categories.isEmpty else { throw BrandCatalogError.syntax(line: lineNumber, message: "no categories") }

            var patterns: [BrandPattern] = []
            for item in fields[2].split(separator: ";") {
                var text = Substring(item.trimmingCharacters(in: .whitespaces))
                guard !text.isEmpty else { continue }
                var kind = BrandPattern.Kind.wordPrefix
                if text.hasPrefix("=") { kind = .exact; text = text.dropFirst() }
                else if text.hasPrefix("!") { kind = .exclude; text = text.dropFirst() }
                let words = Self.normalize(Array(text.utf8))
                guard !words.isEmpty else { throw BrandCatalogError.syntax(line: lineNumber, message: "empty pattern") }
                patterns.append(BrandPattern(kind: kind, words: words))
            }
            guard patterns.contains(where: { $0.kind != .exclude }) else {
                throw BrandCatalogError.syntax(line: lineNumber, message: "no include patterns")
            }
            brands.append(Brand(name: name, categories: categories, patterns: patterns))
        }
        self.brands = brands
    }

    /// Lower-case ASCII letters and digits; every other run of bytes becomes one space.
    /// `"Samsung Electronics Co.,Ltd"` -> `"samsung electronics co ltd"`.
    public static func normalize(_ bytes: some Sequence<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        normalize(bytes, into: &out)
        return out
    }

    static func normalize(_ bytes: some Sequence<UInt8>, into out: inout [UInt8]) {
        out.removeAll(keepingCapacity: true)
        var pendingSpace = false
        for byte in bytes {
            let lower = asciiLowercased(byte)
            if (lower >= UInt8(ascii: "a") && lower <= UInt8(ascii: "z")) || (lower >= UInt8(ascii: "0") && lower <= UInt8(ascii: "9")) {
                if pendingSpace && !out.isEmpty { out.append(UInt8(ascii: " ")) }
                pendingSpace = false
                out.append(lower)
            } else {
                pendingSpace = true
            }
        }
    }

    /// Index of the first brand matching an IEEE organization name, if any.
    public func brandIndex(forOrganization name: String) -> Int? {
        let normalized = Self.normalize(Array(name.utf8))
        return normalized.withUnsafeBufferPointer { buffer in brands.firstIndex { $0.matches(buffer) } }
    }

    /// Case-insensitive brand lookup by name.
    public func brandIndex(named name: String) -> Int? {
        brands.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? brands.firstIndex { Self.normalize(Array($0.name.utf8)) == Self.normalize(Array(name.utf8)) }
    }

    public func brands(in category: BrandCategory) -> [Brand] {
        brands.filter { $0.categories.contains(category) }
    }
}

/// Maps every registry vendor ID to the brand it belongs to (computed once).
public struct BrandIndex: Sendable {
    public static let none: UInt16 = .max

    public let catalog: BrandCatalog
    /// `brandOfVendor[vendorID]` is a brand index or `BrandIndex.none`.
    public let brandOfVendor: [UInt16]

    public init(registry: Registry, catalog: BrandCatalog) {
        self.catalog = catalog
        var result = [UInt16](repeating: Self.none, count: registry.vendorCount)
        registry.withView { view in
            var buffer: [UInt8] = []
            buffer.reserveCapacity(256)
            for id in 0..<result.count {
                BrandCatalog.normalize(view.vendorNameBytes(UInt32(id)), into: &buffer)
                buffer.withUnsafeBufferPointer { name in
                    if let index = catalog.brands.firstIndex(where: { $0.matches(name) }) {
                        result[id] = UInt16(index)
                    }
                }
            }
        }
        self.brandOfVendor = result
    }

    /// Brand for a vendor ID, if it belongs to one.
    public func brand(forVendor id: UInt32) -> Brand? {
        guard Int(id) < brandOfVendor.count else { return nil }
        let index = brandOfVendor[Int(id)]
        return index == Self.none ? nil : catalog.brands[Int(index)]
    }

    /// Vendor IDs that belong to the brand at `brandIndex`.
    public func vendorIDs(ofBrand brandIndex: Int) -> [UInt32] {
        brandOfVendor.indices.compactMap { brandOfVendor[$0] == UInt16(brandIndex) ? UInt32($0) : nil }
    }
}
