import Foundation
import PackagePlugin

/// Converts the IEEE CSVs in `Registry/` into one compact binary resource
/// (`registry.macgen`) that MACGenCore memory-maps at launch.
@main
struct OUIRegistryPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let registryDirectory = context.package.directoryURL.appending(path: "Registry")
        let inputs = ["oui.csv", "mam.csv", "oui36.csv"].map { registryDirectory.appending(path: $0) }
        let output = context.pluginWorkDirectoryURL.appending(path: "registry.macgen")
        let builder = try context.tool(named: "OUIRegistryBuilder")

        return [
            .buildCommand(
                displayName: "Building IEEE OUI registry",
                executable: builder.url,
                arguments: [output.path(percentEncoded: false)] + inputs.map { $0.path(percentEncoded: false) },
                inputFiles: inputs,
                outputFiles: [output]
            ),
        ]
    }
}
