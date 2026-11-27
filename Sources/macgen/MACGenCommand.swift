import ArgumentParser
import MACGenCore

@main
struct MACGenCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "macgen",
        abstract: "Generate and look up MAC addresses using the full IEEE registry (MA-L, MA-M, MA-S).",
        subcommands: [Generate.self, Lookup.self, Brands.self, Vendors.self, Bench.self],
        defaultSubcommand: Generate.self
    )
}
