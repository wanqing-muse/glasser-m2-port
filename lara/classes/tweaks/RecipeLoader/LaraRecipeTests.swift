// Compile with LARA_RECIPE_TESTS in an isolated XCTest bundle containing
// LaraRecipes.json, LaraInk.json and Themes-iOS6.plist. No app host required.
#if LARA_RECIPE_TESTS
import Foundation
import XCTest

final class LaraRecipeTests: XCTestCase {
    private var resources: Bundle { Bundle(for: LaraRecipeTests.self) }

    private func recipe(_ id: String, _ params: [String], version: Int = 1) throws -> LaraRecipe {
        let dict: [String: Any] = ["id": id, "name": "Example", "author": "Author",
            "summary": "Sample", "version": version, "params": params]
        return try LaraRecipe(data: JSONSerialization.data(withJSONObject: dict))
    }
    let radius = "@param:slider|radius|Corners|14.5"

    func testLoadOrderAndPersistence() throws {
        let base = try recipe("base.test", [radius, "@param:switch|compact|Compact|true"])
        let other = try recipe("base.other", ["@param:color|accent|Tint|#112233"])
        let custom = try recipe("demo.new", ["@param:slider|radius|Corner|30"])
        var lib = try LaraRecipeLibrary(bundled: [base, other])
        lib.enable(base.id, true)
        try lib.set(base.id, .radius, "5")
        try lib.install(custom)
        XCTAssertEqual(lib.output[.radius], "5")
        lib.enable(custom.id, true)
        XCTAssertEqual(lib.output[.radius], "30")
        XCTAssertEqual(lib.output[.compact], "true")
        try lib.set(custom.id, .radius, "0")
        let data = try lib.saved()
        lib = try LaraRecipeLibrary(bundled: [other, base], saved: data)
        XCTAssertEqual(lib.output[.radius], "0")
        XCTAssertEqual(lib.entries.map(\.enabled), [false, true, true])
        lib.reset(custom.id)
        XCTAssertEqual(lib.output[.radius], "30")
        lib.enable(custom.id, false)
        XCTAssertEqual(lib.output[.radius], "5")
        lib.remove(base.id)
        lib.remove(custom.id)
        XCTAssertEqual(lib.entries.count, 2)
    }

    func testValidation() throws {
        for input in ["", "@param:text|radius|Corners|12", "@param:slider|scale|Size|nan",
                      "@param:slider|radius|Corner|31", "@param:switch|dark|Mode|1",
                      "@param:slider|columns|Count|2.3", "@param:color|accent|Tint|red",
                      "@param:slider|foo|Name|5", radius + "\n" + radius] {
            XCTAssertThrowsError(try recipe("demo.test", [input]), input)
        }
        XCTAssertThrowsError(try recipe("demo.test", [radius, radius]))
        XCTAssertThrowsError(try recipe("../test", [radius]))
        XCTAssertThrowsError(try recipe("demo.test", [radius], version: 2))
        XCTAssertThrowsError(try LaraRecipe(data: Data(repeating: 32, count: 32769)))
        let base = try recipe("demo.test", [radius])
        var lib = try LaraRecipeLibrary(bundled: [base])
        XCTAssertThrowsError(try lib.install(base))
        XCTAssertThrowsError(try lib.set(base.id, .dark, "true"))
        XCTAssertThrowsError(try lib.set(base.id, .radius, "-5"))
        XCTAssertThrowsError(try LaraRecipeLibrary(bundled: [], saved: Data("invalid".utf8)))
    }

    func testSnowBoard() throws {
        for options in [LaraIconOptions(), LaraIconOptions(radius: 0, scale: 0.3, hideLabels: true),
                        LaraIconOptions(radius: 30, scale: 1.5)] {
            XCTAssertEqual(try LaraIconOptions(plist: options.plist()), options)
        }
        func decode(_ dict: [String: Any]) throws -> LaraIconOptions {
            try LaraIconOptions(plist: PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0))
        }
        XCTAssertEqual(try decode(["CustomCornerRadiusEnabled": true, "HideLabels": false]).radius, 13.5)
        XCTAssertThrowsError(try decode(["HideLabels": "false"]))
        XCTAssertThrowsError(try decode(["CustomIconSizeEnabled": true, "CustomIconSize": 5]))
        XCTAssertThrowsError(try decode(["Hello": true]))
        XCTAssertEqual(LaraIconOptions(radius: 12).applying([.scale: "0.5", .hideLabels: "true"]),
                       LaraIconOptions(radius: 12, scale: 0.5, hideLabels: true))
    }

    func testIconResolution() {
        let paths = ["test.app.png", "test.app@3x.png", "test.app-large.png", "bad.txt", "test.two@2x.png", "test.two.png"]
        let icons = LaraIconBundles.selected(paths.map { URL(fileURLWithPath: $0) })
        XCTAssertEqual(icons.count, 2)
        XCTAssertEqual(icons["test.app"]?.lastPathComponent, "test.app-large.png")
        XCTAssertEqual(icons["test.two"]?.lastPathComponent, "test.two@2x.png")
    }

    func testShippedDocuments() throws {
        let catalog = try XCTUnwrap(resources.url(forResource: "LaraRecipes", withExtension: "json"))
        let builtins = try LaraRecipe.catalog(Data(contentsOf: catalog))
        var lib = try LaraRecipeLibrary(bundled: builtins)
        let example = try XCTUnwrap(resources.url(forResource: "LaraInk", withExtension: "json"))
        let ink = try LaraRecipe(data: Data(contentsOf: example))
        try lib.install(ink)
        for entry in lib.entries { lib.enable(entry.id, true) }
        XCTAssertEqual(Set(lib.output.keys), Set(LaraRecipeSetting.allCases))
        XCTAssertEqual(lib.output[.accent], "#4262DB")
    }
}

extension LaraRecipeTests {
    func testThemeImport() throws {
        let theme = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".theme")
        let folder = theme.appendingPathComponent("IconBundles")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: theme) }
        try Data("invalid".utf8).write(to: folder.appendingPathComponent("fake.png"))
        XCTAssertThrowsError(try LaraRecipeIconTheme.load(folder))
        let artwork = try XCTUnwrap(resources.url(forResource: "Themes-iOS6", withExtension: "plist"))
        let images = try PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: artwork))
        let png = try XCTUnwrap(images.values.first)
        let file = folder.appendingPathComponent("demo.app-large.png")
        try png.write(to: file)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: file)
        let imported = try LaraRecipeIconTheme.load(theme)
        XCTAssertEqual(imported.keys, ["demo.app"])
        XCTAssertEqual(imported.name, theme.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(try LaraRecipeIconTheme.load(folder).keys, imported.keys)
        XCTAssertTrue(try XCTUnwrap(imported.images["demo.app"]).starts(with: [137, 80, 78, 71]))
    }
}
extension LaraRecipeTests {
    @MainActor func testFileImportsAndRestore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LaraRecipeStore(bundle: resources, directory: directory)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.icons.images.isEmpty)
        let recipe = try XCTUnwrap(resources.url(forResource: "LaraInk", withExtension: "json"))
        await store.load(.success(recipe), as: .recipe)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.library.entries.last?.enabled, false)
        try store.update { $0.enable("example.ink", true) }
        let options = LaraIconOptions(radius: 8, scale: 0.85, hideLabels: true)
        let file = directory.appendingPathComponent("incoming.plist")
        try options.plist().write(to: file)
        await store.load(.success(file), as: .options)
        XCTAssertEqual(store.options, options)

        let folder = directory.appendingPathComponent("Paper.theme/IconBundles")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(store.icons.images.values.first).write(to: folder.appendingPathComponent("example.app@3x.png"))
        await store.load(.success(folder), as: .theme)
        XCTAssertNil(store.error)
        let restored = LaraRecipeStore(bundle: resources, directory: directory)
        XCTAssertNil(restored.error)
        XCTAssertEqual(restored.icons.keys, ["example.app"])
        XCTAssertEqual(restored.output[.grayscale], "true")
        XCTAssertEqual(restored.options, options)
        await restored.load(.success(recipe), as: .recipe)
        XCTAssertNotNil(restored.error)
        XCTAssertEqual(restored.library.entries.count, 5)
        try restored.restoreClassic()
        XCTAssertNil(restored.custom)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }
}
#endif
