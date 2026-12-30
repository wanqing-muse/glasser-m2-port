import SwiftUI
import UniformTypeIdentifiers

struct LaraRecipeIcon: View {
    @ObservedObject var store: LaraRecipeStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String
    let size: CGFloat
    @State private var lifted = false
    private static let titles = ["MobileSMS": "Messages", "mobilesafari": "Safari", "camera": "Camera",
                                 "mobilemail": "Mail", "mobileslideshow": "Photos", "mobilecal": "Calendar",
                                 "Preferences": "Settings", "mobilephone": "Phone", "mobiletimer": "Clock",
                                 "mobilenotes": "Notes", "MobileAddressBook": "Contacts", "AppStore": "App Store"]
    var body: some View {
        let options = store.options
        let key = String(id.split(separator: ".").last ?? "")
        let name = Self.titles[key] ?? key.prefix(1).uppercased() + key.dropFirst()
        let side = size * (options.scale ?? 1)
        let bounce = store.output[.bounce] == "true" && !reduceMotion
        VStack(spacing: 6) {
            if let data = store.icons.images[id], let image = UIImage(data: data) {
                Image(uiImage: image).resizable().frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * (options.radius ?? 13.5) / 60, style: .continuous))
                    .saturation(store.output[.grayscale] == "true" ? 0 : 1)
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                    .offset(y: lifted ? -10 : 0)
            }
            if !options.hideLabels { Text(name).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.65) }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore).accessibilityLabel(name)
        .onTapGesture {
            guard bounce, !lifted else { return }
            withAnimation(.easeOut(duration: 0.12)) { lifted = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { lifted = false }
            }
        }
    }
}

struct LaraRecipePreview: View {
    @ObservedObject var store: LaraRecipeStore
    var body: some View {
        let count = store.columns
        let width = CGFloat(310 / count)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(store.icons.name, systemImage: "square.stack.3d.up.fill").font(.subheadline.bold()).lineLimit(1)
                Spacer()
                Text("In-app preview").font(.caption.weight(.medium))
            }
            HStack(alignment: .top, spacing: 4) {
                ForEach(store.icons.keys.prefix(count), id: \.self) { key in
                    LaraRecipeIcon(store: store, id: key, size: min(54, width * 0.68))
                }
            }
        }
        .foregroundStyle(.white).padding(18).frame(maxWidth: .infinity)
        .background {
            Color.indigo
                .overlay { Image("solarium").resizable().scaledToFill() }
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.56), .black.opacity(0.14), .black.opacity(0.56)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }
}

struct LaraRecipeThemes: View {
    @ObservedObject var store: LaraRecipeStore
    @State private var importing = false
    @State private var folder = false
    @State private var exporting = false
    @State private var restoring = false
    @State private var replacing = false
    @State private var file: LaraRecipeFile?
    @State private var search = ""

    var body: some View {
        let icons = store.icons
        let keys = icons.keys.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        let count = store.columns
        List {
            if search.isEmpty {
                Section {
                    Button {
                        if store.custom != nil { replacing = true } else { openFolder() }
                    } label: { Label("Import icon folder", systemImage: "folder.badge.plus") }
                    .confirmationDialog("Replace your imported theme?", isPresented: $replacing, titleVisibility: .visible) {
                        Button("Choose replacement") { openFolder() }
                    }
                    if store.custom != nil {
                        Button("Restore Cyanide Classic", role: .destructive) { restoring = true }
                            .confirmationDialog("Remove the imported theme?", isPresented: $restoring, titleVisibility: .visible) {
                                Button("Restore", role: .destructive) { store.perform { try store.restoreClassic() } }
                            }
                    }
                } footer: { Text("Choose a .theme folder or its IconBundles directory. Icons appear only in lara-f2.") }
                Section {
                    Button { folder = false; importing = true } label: { Label("Import icon settings", systemImage: "square.and.arrow.down") }
                    Button {
                        store.perform { file = LaraRecipeFile(try store.options.plist()); exporting = true }
                    } label: { Label("Export icon settings", systemImage: "square.and.arrow.up") }
                    if store.base != LaraIconOptions() {
                        Button("Reset imported settings") { store.perform { try store.save(LaraIconOptions()) } }
                    }
                } header: { Text("SnowBoard 2.0") }
                  footer: { Text("Reads and writes radius, scale and label visibility in a separate plist. Enabled tweaks override imported values.") }
            }
            Section("\(icons.name) · \(keys.count) icons") {
                if keys.isEmpty { Text("No matches for “\(search)”").foregroundStyle(.secondary) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: count), spacing: 18) {
                    ForEach(keys, id: \.self) { key in
                        LaraRecipeIcon(store: store, id: key, size: min(54, CGFloat(300 / count) * 0.66))
                            .contextMenu { Text(key); Button("Copy ID") { UIPasteboard.general.string = key } }
                    }
                }.padding(.vertical, 10)
            }
        }
        .recipePresentation(store)
        .navigationTitle("Themes")
        .searchable(text: $search, prompt: "Bundle ID")
        .fileImporter(isPresented: $importing, allowedContentTypes: folder ? [.folder] : [.propertyList]) { result in
            Task { await store.load(result, as: folder ? .theme : .options) }
        }
        .fileExporter(isPresented: $exporting, document: file, contentType: .propertyList, defaultFilename: "IconOptions") { result in
            store.perform { _ = try result.get() }
        }
    }

    private func openFolder() { folder = true; importing = true }
}
