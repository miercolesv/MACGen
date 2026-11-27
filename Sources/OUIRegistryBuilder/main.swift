// Converts the IEEE MA-L / MA-M / MA-S CSV files into the binary registry
// format read by MACGenCore (see RegistryFormat.swift in MACGenCore).
//
// Usage: OUIRegistryBuilder <output> <oui.csv> <mam.csv> <oui36.csv>
//
// File layout (all integers little-endian, every section naturally aligned):
//
//   Header, 32 bytes:
//     magic "MACG", version (UInt32),
//     entry counts for MA-L, MA-M, MA-S (3 x UInt32),
//     vendor count (UInt32), name blob size (UInt32), reserved (UInt32)
//   Prefixes:  [UInt64] for MA-L, then MA-M, then MA-S. Sorted ascending.
//              Each prefix is left-aligned in 48 bits (low bits zero).
//   Info:      [UInt32] parallel to prefixes: vendor ID (low 24 bits) | flags << 24
//   Offsets:   [UInt32] x (vendor count + 1) into the name blob
//   Names:     UTF-8 vendor names, sorted, deduplicated, no terminators

import Foundation

let magic: UInt32 = 0x4743_414D // "MACG"
let formatVersion: UInt32 = 1

enum Flag {
    static let parentBlock: UInt32 = 1 << 0   // IEEE parent block or block containing others
    static let multicast: UInt32 = 1 << 1     // I/G bit set in the first octet
    static let privateEntry: UInt32 = 1 << 2  // Organization name is "Private"
}

struct Row {
    var prefix: UInt64      // left-aligned in 48 bits
    var bits: Int           // 24, 28 or 36
    var name: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("OUIRegistryBuilder: error: \(message)\n".utf8))
    exit(1)
}

/// Minimal RFC 4180 parser: handles quoted fields, doubled quotes and newlines in quotes.
func parseCSV(_ text: String) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var inQuotes = false
    var iterator = text.unicodeScalars.makeIterator()
    var pending: Unicode.Scalar? = nil

    func next() -> Unicode.Scalar? {
        if let p = pending { pending = nil; return p }
        return iterator.next()
    }

    while let c = next() {
        if inQuotes {
            if c == "\"" {
                if let n = next() {
                    if n == "\"" { field.unicodeScalars.append("\"") } else { inQuotes = false; pending = n }
                } else {
                    inQuotes = false
                }
            } else {
                field.unicodeScalars.append(c)
            }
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

func cleanName(_ raw: String) -> String {
    var name = raw
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
    // Collapse internal whitespace runs and trim.
    name = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return name.isEmpty ? "(unnamed)" : name
}

func load(_ path: String, registry: String, digits: Int) -> [Row] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
    let rows = parseCSV(text)
    guard let header = rows.first, header.count >= 3, header[0] == "Registry", header[1] == "Assignment" else {
        fail("\(path): unexpected header")
    }
    var result: [Row] = []
    result.reserveCapacity(rows.count)
    for (index, columns) in rows.dropFirst().enumerated() where columns.count >= 3 {
        guard columns[0] == registry else { fail("\(path):\(index + 2): expected registry \(registry), got \(columns[0])") }
        let assignment = columns[1]
        guard assignment.count == digits, let value = UInt64(assignment, radix: 16) else {
            fail("\(path):\(index + 2): bad assignment '\(assignment)'")
        }
        let bits = digits * 4
        result.append(Row(prefix: value << UInt64(48 - bits), bits: bits, name: cleanName(columns[2])))
    }
    return result
}

let arguments = CommandLine.arguments
guard arguments.count == 5 else { fail("usage: OUIRegistryBuilder <output> <oui.csv> <mam.csv> <oui36.csv>") }

var tables: [[Row]] = [
    load(arguments[2], registry: "MA-L", digits: 6),
    load(arguments[3], registry: "MA-M", digits: 7),
    load(arguments[4], registry: "MA-S", digits: 9),
]

// Sort and drop duplicate assignments (the IEEE file lists a few twice; keep the first).
for t in tables.indices {
    var seen = Set<UInt64>()
    tables[t] = tables[t].filter { seen.insert($0.prefix).inserted }
    tables[t].sort { $0.prefix < $1.prefix }
}

// A block that contains a longer registered block is a parent block (in practice the
// IEEE Registration Authority's MA-M/MA-S/IAB containers). Never generate from those.
func mask(_ bits: Int) -> UInt64 { ((1 << UInt64(bits)) - 1) << UInt64(48 - bits) }
let tableBits = [24, 28, 36]
var parents: [Set<UInt64>] = [[], [], []]
for child in 1..<3 {
    for row in tables[child] {
        for parent in 0..<child {
            parents[parent].insert(row.prefix & mask(tableBits[parent]))
        }
    }
}

// Vendor names: unique, sorted by UTF-8 bytes, IDs are indices.
let names = Array(Set(tables.joined().map(\.name))).sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
guard names.count < (1 << 24) else { fail("too many vendor names") }
var vendorID: [String: UInt32] = [:]
for (i, n) in names.enumerated() { vendorID[n] = UInt32(i) }

var out = Data()
@MainActor func append<T: FixedWidthInteger>(_ value: T) {
    withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
}

var blob = Data()
var offsets: [UInt32] = []
for n in names {
    offsets.append(UInt32(blob.count))
    blob.append(contentsOf: Array(n.utf8))
}
offsets.append(UInt32(blob.count))

append(magic)
append(formatVersion)
for t in tables { append(UInt32(t.count)) }
append(UInt32(names.count))
append(UInt32(blob.count))
append(UInt32(0))

for t in tables { for row in t { append(row.prefix) } }
for (t, table) in tables.enumerated() {
    for row in table {
        var flags: UInt32 = 0
        if parents[t].contains(row.prefix) || row.name.caseInsensitiveCompare("IEEE Registration Authority") == .orderedSame {
            flags |= Flag.parentBlock
        }
        if (row.prefix >> 40) & 1 == 1 { flags |= Flag.multicast }
        if row.name == "Private" { flags |= Flag.privateEntry }
        append(vendorID[row.name]! | (flags << 24))
    }
}
for o in offsets { append(o) }
out.append(blob)

do {
    let url = URL(fileURLWithPath: arguments[1])
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try out.write(to: url, options: .atomic)
} catch {
    fail("cannot write \(arguments[1]): \(error)")
}
print("OUIRegistryBuilder: \(tables[0].count) MA-L, \(tables[1].count) MA-M, \(tables[2].count) MA-S, \(names.count) vendors, \(out.count) bytes")
