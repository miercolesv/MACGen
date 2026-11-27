import ArgumentParser
import Darwin
import MACGenCore

struct Lookup: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Look up the vendor of MAC addresses (longest-prefix match over MA-S, MA-M, MA-L).",
        discussion: """
        With arguments, prints a detailed match for each address or partial prefix.
        Without arguments (or with "-"), reads one address per line from stdin and
        prints "ADDRESS<TAB>Vendor" per line; unparsable lines get "(invalid)".

        Examples:
          macgen lookup 3C:22:FB:12:34:56 70B3D57
          macgen -n 100000 | macgen lookup > vendors.tsv
        """
    )

    @Argument(help: "Addresses or partial prefixes. Omit (or use -) to read stdin.")
    var addresses: [String] = []

    @OptionGroup var output: FormatOptions

    func run() throws {
        let registry = try Resources.loadRegistry()
        if addresses.isEmpty || addresses == ["-"] {
            bulkLookup(registry: registry)
        } else {
            for text in addresses { print(describe(text, registry: registry)) }
        }
    }

    func describe(_ text: String, registry: Registry) -> String {
        let formatter = output.formatter
        if let address = MACAddress(text) {
            var notes: [String] = []
            if address.isMulticast { notes.append("multicast") }
            if address.isLocallyAdministered { notes.append("locally administered") }
            let suffix = notes.isEmpty ? "" : "  [\(notes.joined(separator: ", "))]"
            guard let entry = registry.lookup(address) else {
                return "\(formatter.string(address))\t(unknown)\(suffix)"
            }
            return "\(formatter.string(address))\t\(registry.vendorName(entry.vendorID))\t\(entry.kind) \(entry.prefix)\(suffix)"
        }
        if let prefix = MACPrefix(text) {
            guard let entry = registry.lookup(prefix: prefix) else { return "\(text)\t(unknown)" }
            return "\(text)\t\(registry.vendorName(entry.vendorID))\t\(entry.kind) \(entry.prefix)"
        }
        return "\(text)\t(invalid)"
    }

    /// Streams stdin -> stdout through fixed buffers, no String per line.
    func bulkLookup(registry: Registry) {
        let formatter = output.formatter
        var out = OutputBuffer()
        var input = [UInt8](repeating: 0, count: 1 << 16)
        var pending: [UInt8] = []    // partial line carried across reads
        let invalid = Array("\t(invalid)\n".utf8)

        registry.withView { view in
            func handle(_ line: UnsafeRawBufferPointer) {
                if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { return }
                if out.free < 256 + line.count { out.flush() }
                guard let address = MACAddress.parse(line) else {
                    out.append(line)
                    invalid.withUnsafeBytes { out.append($0) }
                    return
                }
                let name = view.vendorNameBytes(view.vendorID(for: address.rawValue))
                let used = out.used
                out.used += out.bytes.withUnsafeMutableBytes { bytes in
                    let p = bytes.baseAddress! + used
                    var n = formatter.write(address.rawValue, to: p)
                    p.storeBytes(of: UInt8(ascii: "\t"), toByteOffset: n, as: UInt8.self)
                    (p + n + 1).copyMemory(from: name.baseAddress!, byteCount: name.count)
                    n += 1 + name.count
                    p.storeBytes(of: UInt8(ascii: "\n"), toByteOffset: n, as: UInt8.self)
                    return n + 1
                }
            }

            while true {
                let n = input.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress!, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                input.withUnsafeBytes { raw in
                    let chunk = UnsafeRawBufferPointer(rebasing: raw[0..<n])
                    var lineStart = 0
                    while let newline = chunk[lineStart...].firstIndex(of: UInt8(ascii: "\n")) {
                        if pending.isEmpty {
                            handle(UnsafeRawBufferPointer(rebasing: chunk[lineStart..<newline]))
                        } else {
                            pending.append(contentsOf: chunk[lineStart..<newline])
                            pending.withUnsafeBytes { handle($0) }
                            pending.removeAll(keepingCapacity: true)
                        }
                        lineStart = newline + 1
                    }
                    pending.append(contentsOf: chunk[lineStart...])
                }
            }
            if !pending.isEmpty { pending.withUnsafeBytes { handle($0) } }
        }
        out.flush()
    }
}
