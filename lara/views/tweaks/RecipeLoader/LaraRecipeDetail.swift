import SwiftUI
import UniformTypeIdentifiers

struct LaraRecipeDetail: View {
    @ObservedObject var store: LaraRecipeStore
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false
    @State private var file: LaraRecipeFile?
    @State private var exporting = false
    let id: String

    var body: some View {
        if let entry = store.library.entries.first(where: { $0.id == id }) {
            Form {
                LaraRecipePreview(store: store).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Section {
                    Toggle("Enabled", isOn: Binding(get: { entry.enabled }, set: { enabled in
                        store.perform { try store.update { $0.enable(id, enabled) } }
                    })).tint(store.tint)
                } footer: { Text("\(entry.recipe.summary) By \(entry.recipe.author).") }
                Section("Settings") {
                    ForEach(entry.recipe.controls) { param in
                        let value = entry.value(param)
                        control(param, value)
                        if entry.enabled && store.output[param.id] != value {
                            Label("Overridden by a later tweak", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("Reset settings") { store.perform { try store.update { $0.reset(id) } } }
                }
                Section {
                    Button {
                        store.perform {
                            file = LaraRecipeFile(try entry.recipe.encoded())
                            exporting = true
                        }
                    } label: { Label("Export source", systemImage: "square.and.arrow.up") }
                    if !entry.bundled {
                        Button("Remove tweak", role: .destructive) { removing = true }
                            .confirmationDialog("Remove this tweak and its settings?", isPresented: $removing, titleVisibility: .visible) {
                                Button("Remove", role: .destructive) {
                                    store.perform {
                                        try store.update { $0.remove(id) }
                                        dismiss()
                                    }
                                }
                            }
                    }
                } footer: { Text("Recipe v1 · \(id)") }
            }
            .navigationTitle(entry.recipe.name).navigationBarTitleDisplayMode(.inline)
            .recipePresentation(store)
            .fileExporter(isPresented: $exporting, document: file, contentType: .json, defaultFilename: id) { result in
                store.perform { _ = try result.get() }
            }
        }
    }

    private func change(_ key: LaraRecipeSetting, _ value: String) {
        store.perform { try store.update { try $0.set(id, key, value) } }
    }

    @ViewBuilder private func control(_ p: LaraRecipeParameter, _ value: String) -> some View {
        switch p.id.control {
        case .toggle:
            Toggle(p.label, isOn: Binding(get: { value == "true" }, set: { change(p.id, String($0)) }))
        case .color:
            ColorPicker(p.label, selection: Binding(get: { Color(recipeHex: value) }, set: { change(p.id, $0.recipeHex) }), supportsOpacity: false)
        case .slider(let range, let step):
            let number = Double(value) ?? range.lowerBound
            VStack {
                LabeledContent(p.label, value: number.formatted(.number.precision(.fractionLength(0...2))))
                Slider(value: Binding(get: { number }, set: { change(p.id, String($0)) }), in: range, step: step)
                    .accessibilityLabel(p.label)
            }
        }
    }
}

struct LaraRecipeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: LaraRecipeStore
    @State var source: String
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit the example and give it a unique ID. New tweaks start disabled.").font(.subheadline).foregroundStyle(.secondary)
                TextEditor(text: $source).font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .accessibilityLabel("Tweak JSON")
                DisclosureGroup("Control reference") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("@param:type|key|label|default").monospaced()
                            Text("switch · dark, compact, hideLabels, grayscale, bounce (true or false)")
                            Text("color · accent (#RRGGBB)")
                            Text("slider · radius (0–30), scale (0.3–1.5), columns (2–6)")
                        }.font(.footnote)
                    }.frame(maxHeight: 150)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }.padding()
            .navigationTitle("Write a tweak").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        do {
                            try store.update { try $0.install(LaraRecipe(data: Data(source.utf8))) }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}
