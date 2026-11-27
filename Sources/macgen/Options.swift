import ArgumentParser
import Foundation
import MACGenCore

enum FormatOption: String, CaseIterable, ExpressibleByArgument {
    case colon, dash, dot, plain
    case cisco   // alias for dot

    var format: MACFormat {
        switch self {
        case .colon: .colon
        case .dash: .dash
        case .dot, .cisco: .dot
        case .plain: .plain
        }
    }
}

/// Output formatting options shared by `generate` and `lookup`.
struct FormatOptions: ParsableArguments {
    @Option(name: [.short, .long], help: "Address notation: colon (AA:BB:..), dash (AA-BB-..), dot/cisco (AABB.CCDD.EEFF), plain (AABBCCDDEEFF).")
    var format: FormatOption = .colon

    @Flag(name: .long, help: "Lower-case hex digits (default: upper case).")
    var lower = false

    var formatter: MACFormatter {
        MACFormatter(format: format.format, letterCase: lower ? .lower : .upper)
    }
}

/// Loads the registry and (when needed) the brand catalog.
struct Resources {
    let registry: Registry

    static func loadRegistry() throws -> Registry {
        do { return try Registry.bundled() } catch { throw ValidationError("\(error)") }
    }

    static func loadBrands(file: String?, registry: Registry) throws -> BrandIndex {
        do {
            let catalog = try file.map { try BrandCatalog(contentsOf: URL(fileURLWithPath: $0)) } ?? BrandCatalog.bundled()
            return BrandIndex(registry: registry, catalog: catalog)
        } catch {
            throw ValidationError("\(error)")
        }
    }
}

/// Parses `L`, `M`, `S`, `MA-L`, `L,M`, `LMS`, ...
func parseRegistries(_ values: [String]) throws -> Set<RegistryKind> {
    var result = Set<RegistryKind>()
    for value in values {
        for token in value.split(whereSeparator: { $0 == "," || $0 == " " }) {
            if let kind = RegistryKind(name: String(token)) {
                result.insert(kind)
            } else if token.allSatisfy({ "LMSlms".contains($0) }) {
                for c in token { result.insert(RegistryKind(name: String(c))!) }
            } else {
                throw ValidationError("unknown registry '\(token)' (use L, M, S, MA-L, MA-M or MA-S)")
            }
        }
    }
    return result
}

func formatRate(_ perSecond: Double) -> String {
    switch perSecond {
    case 1e9...: String(format: "%.2f G", perSecond / 1e9)
    case 1e6...: String(format: "%.1f M", perSecond / 1e6)
    case 1e3...: String(format: "%.1f K", perSecond / 1e3)
    default: String(format: "%.0f ", perSecond)
    }
}

func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

/// Pads to `width` characters: left-aligned for positive widths, right-aligned for negative.
func pad(_ text: String, _ width: Int) -> String {
    let fill = String(repeating: " ", count: max(0, abs(width) - text.count))
    return width >= 0 ? text + fill + " " : fill + text
}
