import Foundation
import Combine

/// Only declarative, loader-local settings live here. File imports are copied
/// into Application Support, so the original document is never edited.
@MainActor
final class LaraRecipeStore: ObservableObject {
    enum Input { case recipe, theme, options }

    @Published private(set) var library = LaraRecipeLibrary()
    @Published private(set) var custom: LaraRecipeIconTheme?
    @Published private(set) var base = LaraIconOptions()
    @Published private(set) var busy = false
    @Published var error: String?

    private let directory: URL
    private var classic = LaraRecipeIconTheme(name: "Cyanide Classic", images: [:])
    private(set) var example = ""

    var icons: LaraRecipeIconTheme { custom ?? classic }
    var output: [LaraRecipeSetting: String] { library.output }
    var options: LaraIconOptions { base.applying(output) }
    var columns: Int { Int(output[.columns].flatMap(Double.init) ?? 4) }

    init(bundle: Bundle = .main, directory: URL = URL.applicationSupportDirectory.appendingPathComponent("LaraRecipes")) {
        self.directory = directory

        func resource(_ name: String, _ ext: String) throws -> Data {
            guard let url = bundle.url(forResource: name, withExtension: ext) else {
                throw LaraRecipeError("Missing \(name).\(ext) in the app bundle.")
            }
            return try Data(contentsOf: url)
        }

        perform {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let builtins = try LaraRecipe.catalog(resource("LaraRecipes", "json"))
            library = try LaraRecipeLibrary(bundled: builtins)
            if let saved = try read("Library.json") {
                library = try LaraRecipeLibrary(bundled: builtins, saved: saved)
            }
        }
        perform { example = String(decoding: try resource("LaraInk", "json"), as: UTF8.self) }
        perform {
            let images = try PropertyListDecoder().decode([String: Data].self, from: resource("Themes-iOS6", "plist"))
            classic = LaraRecipeIconTheme(name: "Cyanide Classic", images: images)
        }
        perform {
            if let prefs = try read("Options.plist") { base = try LaraIconOptions(plist: prefs) }
        }
        perform {
            if let theme = try read("Theme.plist") {
                custom = try PropertyListDecoder().decode(LaraRecipeIconTheme.self, from: theme)
            }
        }
    }

    private func read(_ file: String) throws -> Data? {
        let url = directory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
    }

    func update(_ change: (inout LaraRecipeLibrary) throws -> Void) throws {
        var next = library
        try change(&next)
        try next.saved().write(to: directory.appendingPathComponent("Library.json"), options: .atomic)
        library = next
    }

    func perform(_ action: () throws -> Void) {
        do { try action() }
        catch CocoaError.userCancelled {}
        catch { self.error = error.localizedDescription }
    }

    func restoreClassic() throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent("Theme.plist"))
        custom = nil
    }

    func save(_ options: LaraIconOptions) throws {
        try options.plist().write(to: directory.appendingPathComponent("Options.plist"), options: .atomic)
        base = options
    }

    func load(_ result: Result<URL, Error>, as input: Input) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            switch input {
            case .theme:
                let file = directory.appendingPathComponent("Theme.plist")
                custom = try await Task.detached(priority: .userInitiated) {
                    let theme = try LaraRecipeIconTheme.load(url)
                    try PropertyListEncoder().encode(theme).write(to: file, options: .atomic)
                    return theme
                }.value
            case .recipe, .options:
                let limit = input == .recipe ? 32768 : 262144
                let data = try await Task.detached(priority: .userInitiated) {
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    return try file.read(upToCount: limit + 1) ?? Data()
                }.value
                if input == .options { try save(LaraIconOptions(plist: data)) }
                else { try update { try $0.install(LaraRecipe(data: data)) } }
            }
        } catch CocoaError.userCancelled {
        } catch { self.error = error.localizedDescription }
    }
}
