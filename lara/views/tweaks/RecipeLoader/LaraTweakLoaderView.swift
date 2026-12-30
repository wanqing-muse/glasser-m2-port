import SwiftUI
import UniformTypeIdentifiers

struct LaraRecipeFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .propertyList] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct LaraTweakLoaderView: View {
    @StateObject private var store = LaraRecipeStore()
    @State private var importing = false
    @State private var writing = false
    @State private var search = ""

    var body: some View {
        let entries = store.library.entries
        let filtered = entries.filter { search.isEmpty || $0.recipe.name.localizedCaseInsensitiveContains(search) || $0.recipe.author.localizedCaseInsensitiveContains(search) }
        List {
            if search.isEmpty {
                LaraRecipePreview(store: store)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if search.isEmpty {
                NavigationLink {
                    LaraRecipeThemes(store: store)
                } label: {
                    Label("Themes & icon settings", systemImage: "square.grid.2x2.fill")
                }
            }
            if filtered.isEmpty { Text("No matches for “\(search)”").foregroundStyle(.secondary) }
            ForEach([true, false], id: \.self) { bundled in
                let group = filtered.filter { $0.bundled == bundled }
                if !group.isEmpty {
                    Section {
                        ForEach(group) { entry in
                            HStack(spacing: 12) {
                                NavigationLink {
                                    LaraRecipeDetail(store: store, id: entry.id)
                                } label: {
                                    LaraRecipeRow(store: store, entry: entry)
                                }
                                Toggle(entry.recipe.name, isOn: Binding(get: { entry.enabled }, set: { on in
                                    store.perform { try store.update { $0.enable(entry.id, on) } }
                                })).labelsHidden().fixedSize().tint(store.tint)
                            }
                        }
                    } header: {
                        HStack {
                            Text(bundled ? "Built-in" : "Imported")
                            Spacer()
                            Text("\(group.filter(\.enabled).count) of \(group.count) active")
                        }
                    }
                }
            }
            Section {
                Button { importing = true } label: { Label("Import tweak", systemImage: "square.and.arrow.down") }
                Button { writing = true } label: { Label("Write a tweak", systemImage: "chevron.left.forwardslash.chevron.right") }
            } footer: {
                Text("Recipes affect this loader and its preview only. Later enabled recipes override earlier settings.")
            }
        }
        .recipePresentation(store)
        .navigationTitle("Tweak Loader")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Name or author")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { importing = true } label: { Label("Import tweak", systemImage: "square.and.arrow.down") }
                    Button { writing = true } label: { Label("Write a tweak", systemImage: "chevron.left.forwardslash.chevron.right") }
                } label: { Label("Add tweak", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $writing) { LaraRecipeEditor(store: store, source: store.example) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            Task { await store.load(result, as: .recipe) }
        }
    }
}

struct LaraRecipeRow: View {
    @ObservedObject var store: LaraRecipeStore
    let entry: LaraRecipeEntry
    private var badge: (String, Color) {
        switch entry.id {
        case "lara.shapes": return ("app.dashed", .indigo)
        case "lara.palette": return ("paintpalette.fill", .pink)
        case "lara.grid": return ("rectangle.grid.3x2.fill", .teal)
        case "lara.bounce": return ("arrow.up.and.down", .orange)
        default: return ("puzzlepiece.extension.fill", store.tint)
        }
    }
    var body: some View {
        let compact = store.output[.compact] == "true"
        HStack(spacing: 12) {
            Image(systemName: badge.0).font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).background(badge.1.gradient, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.recipe.name).font(.headline)
                if !compact { Text(entry.recipe.summary).font(.footnote).foregroundStyle(.secondary) }
            }
        }.padding(.vertical, compact ? 0 : 5)
    }
}

extension LaraRecipeStore {
    var tint: Color { output[.accent].map { Color(recipeHex: $0) } ?? Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemTeal : .systemIndigo
    }) }
    var scheme: ColorScheme? { output[.dark].map { $0 == "true" ? .dark : .light } }
}

extension Color {
    init(recipeHex hex: String) {
        let n = Int(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double(n >> 16) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
    }

    var recipeHex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", [r,g,b].map { Int((min(1, max(0, $0)) * 255).rounded()) })
    }
}

private struct LaraRecipePresentation: ViewModifier {
    @ObservedObject var store: LaraRecipeStore
    @Environment(\.colorScheme) private var inheritedScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, store.scheme ?? inheritedScheme)
            .tint(store.tint)
            .disabled(store.busy)
            .overlay {
                if store.busy {
                    ProgressView("Importing…").padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .alert("Tweak Loader", isPresented: Binding(
                get: { store.error != nil }, set: { _ in store.error = nil }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(store.error ?? "") }
    }
}

extension View {
    func recipePresentation(_ store: LaraRecipeStore) -> some View {
        modifier(LaraRecipePresentation(store: store))
    }
}

#if DEBUG
struct LaraTweakLoaderPreviews: PreviewProvider {
    static var previews: some View {
        NavigationStack { LaraTweakLoaderView() }
    }
}
#endif
