import Foundation

nonisolated struct LaraRecipeError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Each setting is also the key used in a Cyanide @param declaration.
nonisolated enum LaraRecipeSetting: String, CaseIterable, Codable, Sendable {
    case accent, compact, dark, radius, scale, hideLabels, grayscale, columns, bounce

    enum Control: Equatable, Sendable {
        case toggle, color, slider(ClosedRange<Double>, Double)
    }

    var control: Control {
        switch self {
        case .accent: return .color
        case .radius: return .slider(0...30, 0.5)
        case .scale: return .slider(0.3...1.5, 0.05)
        case .columns: return .slider(2...6, 1)
        default: return .toggle
        }
    }

    func validate(_ input: String) throws {
        switch control {
        case .toggle:
            if ["true", "false"].contains(input) { return }
        case .color:
            if input.range(of: "^#[A-Fa-f0-9]{6}$", options: .regularExpression) != nil,
               input.utf8.count == 7 { return }
        case .slider(let range, _):
            if let n = Double(input), range.contains(n), self != .columns || n.rounded() == n { return }
        }
        throw LaraRecipeError("Invalid value for \(rawValue). Check the SDK limits.")
    }
}

nonisolated struct LaraRecipeParameter: Identifiable, Sendable {
    let id: LaraRecipeSetting
    let label: String
    let initial: String

    init(_ line: String) throws {
        let fields = line.components(separatedBy: "|")
        guard fields.count == 4, line.hasPrefix("@param:"), !line.contains(where: \.isNewline),
              let p = JSTweakParams.parse(line).first, let key = LaraRecipeSetting(rawValue: p.name),
              p.label.count <= 48, p.defaultValue.utf8.count <= 32 else {
            throw LaraRecipeError("Invalid control declaration: \(line.prefix(72))")
        }
        switch (key.control, p.type) {
        case (.color, .color), (.toggle, .toggle), (.slider, .slider): break
        default: throw LaraRecipeError("Wrong control type for \(p.name).")
        }
        try key.validate(p.defaultValue)
        id = key
        label = p.label
        initial = p.defaultValue
    }
}

nonisolated struct LaraRecipe: Identifiable, Encodable, Sendable {
    let version: Int
    let id: String
    let name: String
    let author: String
    let summary: String
    let params: [String]
    let controls: [LaraRecipeParameter]

    private enum CodingKeys: String, CodingKey { case version, id, name, author, summary, params }
    private struct Document: Decodable {
        let version: Int
        let id, name, author, summary: String
        let params: [String]
    }

    static func catalog(_ data: Data) throws -> [Self] {
        let documents = try JSONDecoder().decode([Document].self, from: data)
        return try documents.map { try Self(document: $0) }
    }

    init(data: Data) throws {
        guard data.count <= 32768 else { throw LaraRecipeError("Tweak files are limited to 32 KB.") }
        try self.init(document: JSONDecoder().decode(Document.self, from: data))
    }

    private init(document doc: Document) throws {
        guard doc.version == 1 else { throw LaraRecipeError("Only recipe version 1 is supported.") }
        guard doc.id.utf8.count <= 96, !doc.id.contains(where: \.isNewline),
              doc.id.range(of: "^[a-z0-9]+([.-][a-z0-9]+)+$", options: .regularExpression) != nil,
              [doc.name, doc.author, doc.summary].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains(where: \.isNewline)
              }), doc.name.count <= 48, doc.author.count <= 48, doc.summary.count <= 160,
              (1...LaraRecipeSetting.allCases.count).contains(doc.params.count) else {
            throw LaraRecipeError("Check the tweak ID, name, author, summary and control count.")
        }
        let parsed = try doc.params.map(LaraRecipeParameter.init)
        guard Set(parsed.map(\.id)).count == parsed.count else { throw LaraRecipeError("Duplicate setting.") }
        version = doc.version
        id = doc.id
        name = doc.name
        author = doc.author
        summary = doc.summary
        params = doc.params
        controls = parsed
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= 32768 else { throw LaraRecipeError("Formatted recipe exceeds 32 KB.") }
        return data
    }
}

nonisolated struct LaraRecipeEntry: Identifiable, Sendable {
    let recipe: LaraRecipe
    var id: String { recipe.id }
    let bundled: Bool
    fileprivate(set) var enabled: Bool
    fileprivate var values: [String: String] = [:]

    func value(_ parameter: LaraRecipeParameter) -> String {
        values[parameter.id.rawValue] ?? parameter.initial
    }
}

nonisolated struct LaraRecipeLibrary: Sendable {
    private(set) var entries: [LaraRecipeEntry] = []
    init() {}

    private struct Record: Codable {
        let id: String
        let source: Data?
        let enabled: Bool
        let values: [String: String]
    }

    init(bundled: [LaraRecipe], saved: Data? = nil) throws {
        let records = try saved.map { try JSONDecoder().decode([Record].self, from: $0) } ?? []
        var byID = [String: Record]()
        var imported = [LaraRecipe]()
        for record in records {
            guard byID.updateValue(record, forKey: record.id) == nil else { throw LaraRecipeError("Duplicate saved ID.") }
            if let data = record.source {
                let recipe = try LaraRecipe(data: data)
                guard record.id == recipe.id else { throw LaraRecipeError("Mismatched saved ID.") }
                imported.append(recipe)
            }
        }
        let all = bundled + imported
        guard all.count <= 100 else { throw LaraRecipeError("The library holds up to 100 tweaks.") }
        guard Set(all.map(\.id)).count == all.count else { throw LaraRecipeError("Duplicate tweak ID.") }
        for recipe in all {
            let record = byID[recipe.id]
            let builtIn = entries.count < bundled.count
            entries.append(LaraRecipeEntry(recipe: recipe, bundled: builtIn, enabled: record?.enabled ?? false))
            for (key, value) in record?.values ?? [:] {
                guard let setting = LaraRecipeSetting(rawValue: key) else { throw LaraRecipeError("Unknown saved setting.") }
                try set(recipe.id, setting, value)
            }
        }
    }

    func saved() throws -> Data {
        try JSONEncoder().encode(entries.map {
            Record(id: $0.id, source: $0.bundled ? nil : try $0.recipe.encoded(), enabled: $0.enabled, values: $0.values)
        })
    }

    mutating func install(_ recipe: LaraRecipe) throws {
        guard !entries.contains(where: { $0.id == recipe.id }) else {
            throw LaraRecipeError("That ID is installed. Remove the existing copy or change the ID.")
        }
        guard entries.count < 100 else { throw LaraRecipeError("The library holds up to 100 tweaks.") }
        entries.append(LaraRecipeEntry(recipe: recipe, bundled: false, enabled: false))
    }

    mutating func remove(_ id: String) {
        entries.removeAll { $0.id == id && !$0.bundled }
    }

    mutating func enable(_ id: String, _ on: Bool) {
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].enabled = on }
    }

    mutating func reset(_ id: String) {
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].values = [:] }
    }

    mutating func set(_ id: String, _ key: LaraRecipeSetting, _ input: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].recipe.controls.contains(where: { $0.id == key }) else {
            throw LaraRecipeError("Undeclared setting.")
        }
        try key.validate(input)
        entries[index].values[key.rawValue] = input
    }

    /// Later enabled entries override only the settings they declare.
    var output: [LaraRecipeSetting: String] {
        var result = [LaraRecipeSetting: String]()
        for entry in entries where entry.enabled {
            for p in entry.recipe.controls { result[p.id] = entry.value(p) }
        }
        return result
    }
}
