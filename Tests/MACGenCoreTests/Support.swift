import Foundation
@testable import MACGenCore

/// Shared fixtures, loaded once per test process.
enum Fixtures {
    static let registry: Registry = try! Registry.bundled()
    static let catalog: BrandCatalog = try! BrandCatalog.bundled()
    static let brandIndex = BrandIndex(registry: registry, catalog: catalog)

    /// Package root, derived from this file's location.
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct CSVRow { let registry: String; let assignment: String; let name: String }

    /// The source CSV rows (first occurrence of each assignment), parsed independently
    /// of the build plugin.
    static let csvRows: [CSVRow] = {
        var rows: [CSVRow] = []
        var seen = Set<String>()
        for file in ["oui.csv", "mam.csv", "oui36.csv"] {
            let text = try! String(contentsOf: packageRoot.appending(path: "Registry/\(file)"), encoding: .utf8)
            for fields in parseCSV(text).dropFirst() where fields.count >= 3 {
                guard seen.insert(fields[0] + fields[1]).inserted else { continue }
                rows.append(CSVRow(registry: fields[0], assignment: fields[1], name: clean(fields[2])))
            }
        }
        return rows
    }()

    static func clean(_ raw: String) -> String {
        let name = raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return name.isEmpty ? "(unnamed)" : name
    }

    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var inQuotes = false
        var scalars = Array(text.unicodeScalars)[...]
        while let c = scalars.popFirst() {
            if inQuotes {
                if c == "\"" {
                    if scalars.first == "\"" { field.unicodeScalars.append("\""); scalars.removeFirst() } else { inQuotes = false }
                } else { field.unicodeScalars.append(c) }
            } else {
                switch c {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\r": break
                case "\n": row.append(field); field = ""; rows.append(row); row = []
                default: field.unicodeScalars.append(c)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    /// Generates `count` addresses for `options`.
    static func generate(_ options: GenerationOptions, count: Int, seed: UInt64 = 1) throws -> (addresses: [UInt64], vendors: [UInt32]) {
        let pool = try CandidatePool(registry: registry, options: options, brands: brandIndex)
        var generator = MACGenerator(pool: pool, source: .seeded(seed))
        var addresses = [UInt64](repeating: 0, count: count)
        var vendors = [UInt32](repeating: 0, count: count)
        generator.fill(addresses: &addresses, vendorIDs: &vendors, count: count)
        return (addresses, vendors)
    }
}
