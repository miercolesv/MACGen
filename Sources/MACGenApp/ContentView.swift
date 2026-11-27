import MACGenCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var selection = Set<Int>()
    @State private var exportDocument: TextFile?
    @State private var isExporting = false

    var body: some View {
        HStack(spacing: 0) {
            FiltersView(model: model)
                .frame(width: 320)
            Divider()
            VStack(spacing: 0) {
                LookupBar(model: model)
                Divider()
                ResultsTable(model: model, selection: $selection)
                Divider()
                StatusBar(model: model)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Copy All", systemImage: "doc.on.doc") {
                    Task { await model.copyToClipboard() }
                }
                .disabled(model.batch.count == 0)
                Button("Export…", systemImage: "square.and.arrow.up") {
                    Task {
                        exportDocument = TextFile(data: await model.text())
                        isExporting = true
                    }
                }
                .disabled(model.batch.count == 0)
            }
        }
        .fileExporter(isPresented: $isExporting, document: exportDocument, contentType: .plainText,
                      defaultFilename: "mac-addresses.txt") { _ in
            exportDocument = nil
        }
        .task { await model.load() }
        .alert("Could not load the IEEE registry", isPresented: .constant(model.loadError != nil)) {
            Button("Quit") { NSApp.terminate(nil) }
        } message: {
            Text(model.loadError ?? "")
        }
    }
}

// MARK: - Filters

private struct FiltersView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Brands") {
                    Toggle("Popular brands only", isOn: $model.popularOnly)
                    Picker("Category", selection: $model.category) {
                        Text("Any").tag(BrandCategory?.none)
                        ForEach(BrandCategory.allCases, id: \.self) { category in
                            Text(category.displayName).tag(Optional(category))
                        }
                    }
                    .disabled(!model.popularOnly)
                    Picker("Brand", selection: $model.brandName) {
                        Text("Any").tag(String?.none)
                        ForEach(model.availableBrands) { brand in
                            Text(brand.name).tag(Optional(brand.name))
                        }
                    }
                    .disabled(!model.popularOnly)
                }

                Section("Registry") {
                    ForEach(RegistryKind.allCases, id: \.self) { kind in
                        Toggle(registryLabel(kind), isOn: registryBinding(kind))
                    }
                }
                .disabled(model.locallyAdministered)

                Section("More Filters") {
                    TextField("Vendor contains", text: $model.vendorFilter, prompt: Text("e.g. Cisco"))
                    TextField("Fixed prefix", text: $model.prefixText, prompt: Text("e.g. 00:1A:2B"))
                    Toggle("Exclude “Private” blocks", isOn: $model.excludePrivate)
                    Toggle("Every address equally likely", isOn: $model.perAddress)
                        .help("By default every prefix (block) is equally likely.")
                    Toggle("Locally administered", isOn: $model.locallyAdministered)
                    TextField("Seed", text: $model.seedText, prompt: Text("random"))
                        .disabled(model.secure)
                    Toggle("Secure random numbers", isOn: $model.secure)
                }

                Section("Output") {
                    TextField("Count", value: $model.count, format: .number)
                    Picker("Format", selection: $model.format) {
                        ForEach(MACFormat.allCases, id: \.self) { format in
                            Text(format.example).tag(format)
                        }
                    }
                    Toggle("Lowercase", isOn: $model.lowercase)
                }
            }
            .formStyle(.grouped)
            .onChange(of: model.category) {
                if let name = model.brandName, !model.availableBrands.contains(where: { $0.name == name }) {
                    model.brandName = nil
                }
            }

            GenerateButton(model: model)
                .padding()
        }
    }

    private func registryLabel(_ kind: RegistryKind) -> String {
        let blocks = model.registry?.count(of: kind).formatted() ?? "–"
        switch kind {
        case .maL: return "MA-L (/24) · \(blocks)"
        case .maM: return "MA-M (/28) · \(blocks)"
        case .maS: return "MA-S (/36) · \(blocks)"
        }
    }

    private func registryBinding(_ kind: RegistryKind) -> Binding<Bool> {
        Binding(
            get: { model.registries.contains(kind) },
            set: { isOn in
                if isOn { model.registries.insert(kind) } else { model.registries.remove(kind) }
            }
        )
    }
}

private struct GenerateButton: View {
    let model: AppModel

    var body: some View {
        if model.isGenerating {
            HStack {
                ProgressView(value: model.progress)
                Button("Cancel", role: .cancel) { model.cancel() }
            }
        } else {
            Button {
                model.generate()
            } label: {
                Text("Generate").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.registry == nil)
        }
    }
}

// MARK: - Lookup

private struct LookupBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Look up a MAC address or prefix", text: $model.lookupText)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .frame(maxWidth: 260)
            Text(model.lookupResult)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
    }
}

// MARK: - Results

/// A lightweight row: strings are only produced for the cells that are drawn.
struct ResultRow: Identifiable {
    let id: Int
    let address: UInt64
    let vendorID: UInt32
}

/// Random-access view over the batch, so the table never materializes all rows.
struct ResultRows: RandomAccessCollection {
    let batch: MACBatch
    let count: Int

    init(batch: MACBatch, limit: Int) {
        self.batch = batch
        self.count = Swift.min(batch.count, limit)
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }
    subscript(position: Int) -> ResultRow {
        ResultRow(id: position, address: batch.addresses[position], vendorID: batch.vendorIDs[position])
    }
}

private struct ResultsTable: View {
    let model: AppModel
    @Binding var selection: Set<Int>

    var body: some View {
        Table(ResultRows(batch: model.batch, limit: AppModel.maxDisplayedRows), selection: $selection) {
            TableColumn("#") { row in
                Text("\(row.id + 1)").foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 40, ideal: 60, max: 90)
            TableColumn("MAC Address") { row in
                Text(model.addressString(row.address)).font(.body.monospaced())
            }
            .width(min: 150, ideal: 170)
            TableColumn("Vendor") { row in
                Text(model.vendorName(row.vendorID))
            }
        }
        .contextMenu(forSelectionType: Int.self) { rows in
            Button("Copy") { Task { await model.copyToClipboard(rows: rows) } }
                .disabled(rows.isEmpty)
        }
        .overlay {
            if model.batch.count == 0 {
                ContentUnavailableView("No Addresses", systemImage: "network",
                                       description: Text("Choose filters and press Generate (⌘↩)."))
            }
        }
    }
}

private struct StatusBar: View {
    let model: AppModel

    var body: some View {
        HStack {
            Text(model.status)
            Spacer()
            if model.batch.count > AppModel.maxDisplayedRows {
                Text("Showing first \(AppModel.maxDisplayedRows.formatted()) of \(model.batch.count.formatted()); copy and export include all.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// Plain-text document for `.fileExporter`.
struct TextFile: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }

    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
