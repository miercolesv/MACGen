import Foundation
import Testing
@testable import MACGenCore

@Suite("Popular brands")
struct BrandTests {
    let registry = Fixtures.registry
    let catalog = Fixtures.catalog

    /// Every distinct IEEE organization name, normalized.
    static let names: [(name: String, normalized: [UInt8])] = {
        let registry = Fixtures.registry
        return (0..<UInt32(registry.vendorCount)).map {
            let name = registry.vendorName($0)
            return (name, BrandCatalog.normalize(Array(name.utf8)))
        }
    }()

    /// Words a matched name must contain, when they differ from the brand name itself.
    static let expectedWords: [String: [String]] = [
        "HP": ["hp", "hewlett packard"],
        "Nokia (HMD)": ["hmd", "nokia"],
        "Philips TV": ["tp vision"],
        "Philips Hue": ["signify", "philips lighting"],
        "Amazfit": ["huami"],
        "LIFX": ["lifi labs"],
        "MSI": ["micro star"],
        "AVM FRITZ!": ["avm", "fritz"],
        "Google": ["google", "nest labs"],
        "Meta": ["meta platforms", "oculus"],
    ]

    /// Words that identify enterprise, industrial or component arms.
    static let excludedWords = [
        "enterprise", "industrial", "industries", "semiconductor", "medical", "healthcare", "automotive",
        "data center", "research", "memory division", "electro mechanics", "innotek", "display",
        "robotics", "symantec", "solutions", "procurve", "emc", "techwin", "heavy", "artik",
        "appliances group", "air conditioning", "networks gmbh", "bell", "tektronix",
    ]

    func matches(_ pattern: BrandPattern, _ normalized: [UInt8]) -> Bool {
        normalized.withUnsafeBufferPointer { pattern.matches($0) }
    }

    func brands(matching normalized: [UInt8]) -> [Brand] {
        normalized.withUnsafeBufferPointer { name in catalog.brands.filter { $0.matches(name) } }
    }

    @Test func catalogCoversAllCategories() {
        #expect(catalog.brands.count >= 50)
        for category in BrandCategory.allCases {
            #expect(catalog.brands(in: category).count >= 5, "\(category)")
        }
    }

    @Test func everyPatternMatchesSomething() {
        for brand in catalog.brands {
            for pattern in brand.patterns {
                #expect(Self.names.contains { matches(pattern, $0.normalized) }, "\(brand.name): '\(pattern)' matches no IEEE name")
            }
        }
    }

    @Test func everyBrandMatchesOnlyNamesContainingItsWords() {
        for (index, brand) in catalog.brands.enumerated() {
            let words = Self.expectedWords[brand.name] ?? [String(decoding: BrandCatalog.normalize(Array(brand.name.utf8)), as: UTF8.self)]
            let matched = Fixtures.brandIndex.vendorIDs(ofBrand: index).map { registry.vendorName($0) }
            #expect(!matched.isEmpty, "\(brand.name) matches nothing")
            for name in matched {
                let normalized = String(decoding: BrandCatalog.normalize(Array(name.utf8)), as: UTF8.self)
                #expect(words.contains { normalized.contains($0) }, "\(brand.name) matched unrelated '\(name)'")
                for word in Self.excludedWords {
                    #expect(!(" " + normalized + " ").contains(" " + word + " "), "\(brand.name) matched '\(name)' (contains '\(word)')")
                }
            }
        }
    }

    @Test func noNameBelongsToTwoBrands() {
        for entry in Self.names {
            let owners = brands(matching: entry.normalized)
            #expect(owners.count <= 1, "'\(entry.name)' matches \(owners.map(\.name))")
        }
    }

    @Test(arguments: [
        ("Apple, Inc.", "Apple"),
        ("Samsung Electronics Co.,Ltd", "Samsung"),
        ("HUAWEI TECHNOLOGIES CO.,LTD", "Huawei"),
        ("Sony Interactive Entertainment Inc.", "Sony"),
        ("LG Electronics (Mobile Communications)", "LG"),
        ("Motorola Mobility LLC, a Lenovo Company", "Motorola"),
        ("TP-LINK TECHNOLOGIES CO.,LTD.", "TP-Link"),
        ("Cisco-Linksys, LLC", "Linksys"),
        ("Nest Labs Inc.", "Google"),
        ("HP Inc.", "HP"),
        ("Hewlett Packard", "HP"),
        ("D-Link （Shanghai）Limited Corp.", "D-Link"),
    ])
    func intendedNamesMatch(name: String, brand: String) {
        #expect(catalog.brandIndex(forOrganization: name).map { catalog.brands[$0].name } == brand)
    }

    @Test(arguments: [
        "Samsung Electro-Mechanics(Thailand)", "SAMSUNG ELECTRO MECHANICS CO., LTD.",
        "Samsung Electronics Co., Ltd., Memory Division", "Samsung Electronics Co., Ltd. ARTIK",
        "SAMSUNG TECHWIN CO.,LTD", "Samsung Semiconductor Inc.", "SAMSUNG HEAVY INDUSTRIES CO., LTD.",
        "Hewlett Packard Enterprise", "ProCurve Networking by HP", "Dell EMC", "Dell Technologies",
        "Lenovo Data Center Group", "Huawei Symantec Technologies Co.,Ltd.", "SONY TEKTRONIX CORP.",
        "Sony Honda Mobility Inc.", "LG Innotek", "LG Display", "LG CNS", "Motorola Solutions Inc.",
        "Nokia Solutions and Networks GmbH & Co. KG", "Nokia Shanghai Bell Co., Ltd.", "Nokia",
        "Microsoft Research", "OPPO Digital, Inc.", "Amazon Robotics MTAC Matrix NPI",
        "Philips Medical Systems - Cardiac and Monitoring Systems (CM", "Xiaomi EV Technology Co., Ltd.",
        "Panasonic Automotive Systems Co.,Ltd", "TCL Networks Equipment Co., Ltd.",
        "Hisense Home Appliances Group Co.,Ltd.Qingdao Branch", "Transom Post OpCo LLC dba Bose Professional",
        "Applied Materials", "Pineapple Technology", "Ring Solutions", "Blink Services AB",
        "Fossil Power Systems Inc", "AVM ELECTRONICS PTE LTD", "Cisco Systems, Inc", "Intel Corporate",
    ])
    func unintendedNamesDoNotMatch(name: String) {
        #expect(catalog.brandIndex(forOrganization: name) == nil)
    }

    @Test func normalization() {
        #expect(String(decoding: BrandCatalog.normalize(Array("Samsung Electronics Co.,Ltd".utf8)), as: UTF8.self) == "samsung electronics co ltd")
        #expect(String(decoding: BrandCatalog.normalize(Array("  TP-LINK  (x) ".utf8)), as: UTF8.self) == "tp link x")
    }

    @Test func syntaxErrorsAreReported() {
        #expect(throws: BrandCatalogError.self) { try BrandCatalog(text: "Apple | phones") }
        #expect(throws: BrandCatalogError.self) { try BrandCatalog(text: "Apple | toasters | apple inc") }
        #expect(throws: BrandCatalogError.self) { try BrandCatalog(text: "Apple | phones | !apple inc") }
        #expect(throws: BrandCatalogError.self) { try BrandCatalog(text: "A | phones | a\nA | phones | b") }
        #expect((try? BrandCatalog(text: "# comment\n\nApple | phones, tv | apple inc; =apple"))?.brands.count == 1)
    }

    @Test func categoryAndBrandSelection() throws {
        var options = GenerationOptions()
        options.categories = [.wearables]
        options.brands = ["Garmin", "Apple", "Netatmo"]
        let selected = try CandidatePool.selectedBrands(options: options, catalog: catalog)
        #expect(Set(selected.map { catalog.brands[$0].name }) == ["Garmin", "Apple"])
    }
}
