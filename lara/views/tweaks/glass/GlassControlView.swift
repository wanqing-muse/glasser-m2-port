//
//  GlassControlView.swift
//  Glasser
//
//  Glasser's main screen: one place to tune the Liquid Glass materials the
//  app can reach on iOS 26/27.
//
//  What is adjustable, and how:
//   - Per-element glass recipes (Dock, Control Center background, Control
//     Center buttons, app folders, search backdrop) are edited through
//     CoreMaterial's override recipe bundle in SpringBoard's memory, the
//     same mechanism as SpringBoard Tools. Edge-to-edge blur, tint/opacity
//     and dimming are scaled relative to Apple's stock recipe, so anything
//     left at stock stays byte-for-byte Apple's.
//   - Global Liquid Glass switches verified for iOS 27 (reflections,
//     refraction, borders, classic Dock bar) are written to preferences.
//   - Elements that are not included are never touched.
//   - Recipe changes live in SpringBoard's memory until respring; the
//     global switches persist until Reset to Defaults.
//

import SwiftUI

private let glassControlConfigKey = "GlasserGlassControlConfig"

// MARK: - Model

struct GlassElementState: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    let experimental: Bool
    var included = true
    var custom = false
    var blur = 100.0
    var transparency = 100.0
    var dimming = 0.0
}

struct GlassControlConfig: Equatable {
    var blur = 100.0
    var transparency = 100.0
    var dimming = 0.0
    var reflections = true
    var refraction = true
    var borders = true
    var dockDisabler = false
    var elements: [GlassElementState] = GlassControlConfig.defaultElements

    static let defaultElements: [GlassElementState] = [
        GlassElementState(id: "dock", title: "Dock", icon: "dock.rectangle", experimental: false),
        GlassElementState(id: "ccBackground", title: "Control Center Background", icon: "square.on.square", experimental: false),
        GlassElementState(id: "ccButtons", title: "Control Center Buttons", icon: "switch.2", experimental: false),
        GlassElementState(id: "folders", title: "App Folders", icon: "folder", experimental: false),
        GlassElementState(id: "appLibrary", title: "App Library", icon: "square.grid.2x2", experimental: false),
        GlassElementState(id: "searchPill", title: "Search Pill", icon: "magnifyingglass", experimental: true),
    ]

    init() {}

    init(dictionary: [String: Any]) {
        let g = dictionary["global"] as? [String: Any] ?? [:]
        blur = Self.pct(g["blur"], 100)
        transparency = Self.pct(g["transparency"], 100)
        dimming = Self.pct(g["dimming"], 0)
        reflections = (g["reflections"] as? Bool) ?? true
        refraction = (g["refraction"] as? Bool) ?? true
        borders = (g["borders"] as? Bool) ?? true
        dockDisabler = (dictionary["dockDisabler"] as? Bool) ?? false
        let saved = dictionary["elements"] as? [String: [String: Any]] ?? [:]
        elements = Self.defaultElements.map { base in
            var e = base
            if let c = saved[base.id] {
                if let v = c["included"] as? Bool { e.included = v }
                if let v = c["custom"] as? Bool { e.custom = v }
                e.blur = Self.pct(c["blur"], e.blur)
                e.transparency = Self.pct(c["transparency"], e.transparency)
                e.dimming = Self.pct(c["dimming"], e.dimming)
            }
            return e
        }
    }

    static func pct(_ v: Any?, _ fallback: Double) -> Double {
        let d: Double
        if let n = v as? NSNumber {
            d = n.doubleValue
        } else if let n = v as? Double {
            d = n
        } else {
            d = fallback
        }
        return min(max(d.isFinite ? d : fallback, 0), 100)
    }

    func dictionary() -> [String: Any] {
        var els: [String: Any] = [:]
        for e in elements {
            els[e.id] = [
                "included": e.included,
                "custom": e.custom,
                "blur": e.blur,
                "transparency": e.transparency,
                "dimming": e.dimming,
            ]
        }
        return [
            "global": [
                "blur": blur,
                "transparency": transparency,
                "dimming": dimming,
                "reflections": reflections,
                "refraction": refraction,
                "borders": borders,
            ],
            "elements": els,
            "dockDisabler": dockDisabler,
        ]
    }

    /// Effective (blur, transparency, dimming) for one element.
    func effective(_ id: String) -> (blur: Double, transparency: Double, dimming: Double) {
        guard let e = elements.first(where: { $0.id == id }) else {
            return (blur, transparency, dimming)
        }
        guard e.included else { return (100, 100, 0) }
        if e.custom { return (e.blur, e.transparency, e.dimming) }
        return (blur, transparency, dimming)
    }

    /// The Dock's Liquid Glass style has to be switched to the classic frosted
    /// bar before recipe edits can change it on iOS 26/27.
    var dockNeedsClassicBar: Bool {
        if dockDisabler { return true }
        guard let d = elements.first(where: { $0.id == "dock" }), d.included else { return false }
        let e = effective("dock")
        return e.blur < 99.5 || e.transparency < 99.5 || e.dimming > 0.5
    }

    /// Global preference keys. nil value = remove the key (Apple default).
    func globalPreferenceChanges() -> [String: Any?] {
        var c: [String: Any?] = [:]
        let off: Any? = true
        c.updateValue(reflections ? nil : off, forKey: "SBDisableSpecularEverywhere")
        c.updateValue(reflections ? nil : off, forKey: "SBDisableSpecularEverywhereUsingLSSAssertion")
        c.updateValue(refraction ? nil : off, forKey: "SolariumDisableOuterRefraction")
        if borders {
            c.updateValue(nil, forKey: "UISolariumFloatingContentViewUnfocusedBorderOpacity")
        } else {
            c.updateValue(NSNumber(value: 0.0), forKey: "UISolariumFloatingContentViewUnfocusedBorderOpacity")
        }
        c.updateValue(dockNeedsClassicBar ? true : nil, forKey: "SBDisableGlassDock")
        return c
    }
}

enum GlassPresetID: String, CaseIterable, Identifiable {
    case stock, minimalGlass, classic, ios26Beta1

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stock: return "Stock"
        case .minimalGlass: return "Minimal Glass"
        case .classic: return "Classic (iOS 18-inspired)"
        case .ios26Beta1: return "iOS 26 Beta 1"
        }
    }

    var blurb: String {
        switch self {
        case .stock: return "Apple's recipes and preferences, nothing changed."
        case .minimalGlass: return "Lighter blur, less shine and fewer reflections everywhere."
        case .classic: return "Frosted, more opaque surfaces with a soft dim."
        case .ios26Beta1: return "Barely blurred Control Center background, stock elsewhere."
        }
    }

    var icon: String {
        switch self {
        case .stock: return "arrow.uturn.backward.circle"
        case .minimalGlass: return "circle.dotted"
        case .classic: return "square.stack.3d.up"
        case .ios26Beta1: return "clock.arrow.circlepath"
        }
    }
}

extension GlassControlConfig {
    mutating func apply(_ preset: GlassPresetID) {
        self = GlassControlConfig()
        func customize(_ id: String, blur b: Double, transparency t: Double, dimming d: Double) {
            guard let i = elements.firstIndex(where: { $0.id == id }) else { return }
            elements[i].custom = true
            elements[i].blur = b
            elements[i].transparency = t
            elements[i].dimming = d
        }
        switch preset {
        case .stock:
            break
        case .minimalGlass:
            blur = 35
            transparency = 90
            dimming = 0
            reflections = false
            refraction = false
            borders = true
            customize("dock", blur: 30, transparency: 88, dimming: 0)
            customize("ccBackground", blur: 25, transparency: 92, dimming: 0)
            customize("ccButtons", blur: 30, transparency: 92, dimming: 0)
            customize("folders", blur: 35, transparency: 90, dimming: 0)
            customize("appLibrary", blur: 35, transparency: 90, dimming: 0)
            customize("searchPill", blur: 25, transparency: 90, dimming: 0)
        case .classic:
            blur = 75
            transparency = 30
            dimming = 20
            reflections = false
            refraction = false
            borders = true
            customize("dock", blur: 75, transparency: 25, dimming: 12)
            customize("ccBackground", blur: 75, transparency: 30, dimming: 20)
            customize("ccButtons", blur: 70, transparency: 30, dimming: 12)
            customize("folders", blur: 75, transparency: 30, dimming: 15)
            customize("appLibrary", blur: 75, transparency: 30, dimming: 15)
            customize("searchPill", blur: 70, transparency: 35, dimming: 10)
        case .ios26Beta1:
            blur = 85
            transparency = 100
            dimming = 0
            reflections = true
            refraction = true
            borders = true
            customize("ccBackground", blur: 8, transparency: 100, dimming: 0)
        }
    }
}

// MARK: - View

struct GlassControlView: View {
    @ObservedObject var mgr: laramgr
    @State private var config = GlassControlConfig()
    @State private var running = false
    @State private var status = ""
    @State private var loaded = false
    @State private var fetchingProfile = false

    var body: some View {
        List {
            setupSection

            Section(header: HeaderLabel(text: "Apply", icon: "checkmark"),
                    footer: Text("Glass recipes are applied to SpringBoard in memory and last until respring. The Glass style switches (Reflections, Refraction, Borders) and Dock classic-bar switch are saved to preferences; Reset to Defaults removes them. Only included elements are edited.")) {
                CyanideHomeRunButton(title: "Apply Glass Control", systemImage: "paintbrush",
                                     disabled: !mgr.rcready || running, running: running) {
                    apply(reset: false)
                }
                Button {
                    apply(reset: true)
                } label: {
                    Label(L("Reset to Defaults"), systemImage: "arrow.counterclockwise")
                }
                .disabled(running)
                Button {
                    mgr.respring()
                } label: {
                    Label(L("Respring"), systemImage: "arrow.clockwise")
                }
                .disabled(!mgr.dsready)
                if !status.isEmpty {
                    Text(status)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }

            Section(header: HeaderLabel(text: "Preview", icon: "eye")) {
                GlassLivePreview(config: config)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            }

            Section(header: HeaderLabel(text: "Presets", icon: "wand.and.stars"),
                    footer: Text("Presets only fill in the controls below — tap Apply Glass Control to use one. Stock restores Apple's recipes and removes the Glass preference keys.")) {
                ForEach(GlassPresetID.allCases) { preset in
                    Button {
                        config.apply(preset)
                        status = String(format: L("Preset selected: %@. Tap Apply Glass Control."), L(preset.title))
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: preset.icon)
                                .frame(width: 24)
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L(preset.title))
                                    .foregroundColor(.primary)
                                Text(L(preset.blurb))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            Section(header: HeaderLabel(text: "Appearance", icon: "circle.lefthalf.filled"),
                    footer: Text("Blur, Transparency and Background Dimming apply to every included element unless that element has Custom settings. 100% Transparency is Apple's stock glass; lower values make it more opaque. Background Dimming adds a dark overlay. Reflections, Refraction and Borders are system-wide Liquid Glass switches.")) {
                GlassPercentSlider(title: "Background Blur", value: $config.blur)
                GlassPercentSlider(title: "Transparency", value: $config.transparency)
                GlassPercentSlider(title: "Background Dimming", value: $config.dimming)
                Toggle(L("Reflections"), isOn: $config.reflections)
                Toggle(L("Glass Borders"), isOn: $config.borders)
                Toggle(L("Refraction (Experimental)"), isOn: $config.refraction)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                    Text(L("Refraction is experimental: it has no visible effect on some iOS versions. Reflections and Borders are verified on iOS 27."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: "Dock Background", icon: "dock.rectangle"),
                    footer: Text("Independent of the Dock sliders below. Hides the Dock background and its shadow while keeping app icons visible. On iOS 26/27 the Dock uses Liquid Glass, which does not read CoreMaterial recipes — Glasser switches it to the classic blur bar for Dock changes, so respring, then tap Apply again to restyle or hide the bar.")) {
                Toggle(L("Dock Background Disabler"), isOn: $config.dockDisabler)
            }

            Section(header: HeaderLabel(text: "Individual Controls", icon: "slider.horizontal.3"),
                    footer: Text("Turn off Apply for an element to leave it untouched (Apple's stock recipe). Custom lets one element use its own Blur, Transparency and Dimming instead of the Appearance values. Elements without a badge are supported on iOS 27. Experimental elements target recipes that are not confirmed on every iOS version.")) {
                ForEach($config.elements) { $element in
                    GlassElementEditor(element: $element)
                }
            }

            Section(header: HeaderLabel(text: "About", icon: "info.circle")) {
                NavigationLink {
                    CreditsView()
                } label: {
                    Label(L("Credits"), systemImage: "heart.fill")
                }
            }
        }
        .navigationTitle("Glasser")
        .onAppear {
            CyanideHomeRuntime.bootstrap()
            loadConfig()
            prepareProfileIfNeeded()
        }
    }

    // MARK: Setup

    @ViewBuilder
    private var setupSection: some View {
        Section(header: HeaderLabel(text: "Setup", icon: "bolt.fill"),
                footer: Text("Glasser uses the ANE kernel read/write engine ported from lara-f2 to reach SpringBoard. Run the exploit, then initialize RemoteCall on SpringBoard. This is only needed once per app launch; a respring or reboot requires running it again.")) {
            if mgr.rcready {
                Label(L("Ready — SpringBoard RemoteCall is connected"), systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
            } else {
                if mgr.dsrunning {
                    HStack {
                        Text(String(format: L("Running exploit… %d%%"), Int(mgr.dsprogress * 100)))
                        Spacer()
                        ProgressView()
                    }
                } else if mgr.rcrunning {
                    HStack {
                        Text(L("Initializing RemoteCall…"))
                        Spacer()
                        ProgressView()
                    }
                } else {
                    Label(mgr.dsready ? L("Exploit ready — RemoteCall not initialized") : L("Exploit not running"),
                          systemImage: mgr.dsready ? "checkmark.circle" : "circle")
                        .foregroundColor(.secondary)
                }

                if !mgr.profileReady && !mgr.dsrunning && !mgr.dsready {
                    Text(L("Unsupported device or iOS build: no signed profile available"))
                        .font(.footnote)
                        .foregroundColor(.red)
                    Text(String(format: "%@ / %@", String(cString: lara_profile_current_machine()), String(cString: lara_profile_current_build())))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospaced()
                    Button {
                        prepareProfileIfNeeded()
                    } label: {
                        if fetchingProfile {
                            HStack { Text(L("Fetching Signed Profile...")); ProgressView() }
                        } else {
                            Text(L("Fetch Signed Profile"))
                        }
                    }
                    .disabled(fetchingProfile)
                }

                Button {
                    offsets_init()
                    mgr.profileReady = lara_profile_ready()
                    mgr.run()
                } label: {
                    Label((mgr.dsattempted && mgr.dsfailed) ? L("Retry Exploit") : L("Run Exploit"),
                          systemImage: "bolt.fill")
                }
                .disabled(mgr.dsready || mgr.dsrunning || isdebugged() || !mgr.profileReady)

                if mgr.dsready && !mgr.rcready {
                    Button {
                        mgr.rcinit(process: "SpringBoard", migbypass: false) { success in
                            if success {
                                mgr.logmsg("rc init succeeded!")
                            } else {
                                mgr.rcfailed = true
                            }
                        }
                    } label: {
                        Label(L("Initialize RemoteCall"), systemImage: "syringe")
                    }
                    .disabled(mgr.rcrunning || isdebugged())
                }
            }
        }
    }

    private func prepareProfileIfNeeded() {
        guard !mgr.profileReady, !fetchingProfile, !mgr.dsrunning, !mgr.dsready else { return }
        fetchingProfile = true
        RemoteProfileUpdater.shared.refreshProfile { ok, _ in
            DispatchQueue.main.async {
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                fetchingProfile = false
                print("[profileui] fetch result=\(ok ? 1 : 0) ready=\(mgr.profileReady ? 1 : 0)")
                fflush(stdout)
            }
        }
    }

    private func loadConfig() {
        guard !loaded else { return }
        loaded = true
        if let dict = UserDefaults.standard.dictionary(forKey: glassControlConfigKey) {
            config = GlassControlConfig(dictionary: dict)
        }
    }

    private func apply(reset: Bool) {
        guard !running else { return }
        running = true
        status = L("Applying Glass Control…")

        if reset {
            config = GlassControlConfig()
            UserDefaults.standard.removeObject(forKey: glassControlConfigKey)
        } else {
            UserDefaults.standard.set(config.dictionary(), forKey: glassControlConfigKey)
        }
        UserDefaults.standard.synchronize()

        let changes = config.globalPreferenceChanges()
        let needsDockBar = config.dockNeedsClassicBar
        let resetFlag = reset
        let mgrRef = mgr
        let currentConfig = config

        DispatchQueue.global(qos: .userInitiated).async {
            let store = PreferenceStore.shared
            // On iOS 27 SpringBoard reads the SB* Glass switches from
            // .GlobalPreferences; the com.apple.springboard plist is not
            // writable there. Older releases also mirror SB* keys.
            let globalResult = store.write(changes: changes, to: .globalPreferences, mgr: mgrRef, saveOriginals: !resetFlag)
            if globalResult.ok {
                // Drop cfprefsd's cached copy so it does not write stale
                // values back over the file after a respring.
                lara_flush_cfprefsd()
            }
            let prefsOK = globalResult.ok
            let prefsNote = globalResult.ok ? "" : globalResult.message

            DispatchQueue.main.async {
                CyanideHomeRuntime.runSpringBoard(mgrRef, name: "Glass Control") {
                    var why = [CChar](repeating: 0, count: 512)
                    let ok = ch_glass_apply_saved(&why, why.count)
                    if !ok {
                        let msg = String(cString: why)
                        if !msg.isEmpty {
                            DispatchQueue.main.async {
                                self.status = msg
                                self.running = false
                            }
                        }
                    }
                    return ok
                } completion: { ok in
                    self.running = false
                    guard ok else {
                        if !prefsOK {
                            self.status = L("Preferences: ") + prefsNote
                        }
                        return
                    }
                    if resetFlag {
                        self.status = L("Glass Control reset to Apple's defaults. Respring if anything still looks changed.")
                    } else {
                        var msg = L("Glass Control applied.")
                        if !prefsOK {
                            msg += " " + L("Preferences: ") + prefsNote
                        }
                        if needsDockBar {
                            msg += " " + L("Dock: respring to load the classic blur bar, then tap Apply again.")
                        } else if currentConfig.reflections == false || currentConfig.refraction == false || currentConfig.borders == false {
                            msg += " " + L("Respring to refresh the system-wide Glass style switches.")
                        }
                        self.status = msg
                    }
                }
            }
        }
    }
}

// MARK: - Controls

private struct GlassPercentSlider: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L(title))
                Spacer()
                Text("\(Int(value.rounded()))%")
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            Slider(value: $value, in: 0...100, step: 1)
        }
    }
}

private struct GlassElementEditor: View {
    @Binding var element: GlassElementState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: element.icon)
                    .frame(width: 24)
                    .foregroundColor(.accentColor)
                Text(L(element.title))
                    .font(.headline)
                Spacer()
                if element.experimental {
                    Text(L("EXPERIMENTAL"))
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(Capsule())
                }
            }
            Toggle(L("Apply"), isOn: $element.included)
            if element.included {
                Toggle(L("Custom settings"), isOn: $element.custom)
                if element.custom {
                    GlassPercentSlider(title: "Blur", value: $element.blur)
                    GlassPercentSlider(title: "Transparency", value: $element.transparency)
                    GlassPercentSlider(title: "Dimming", value: $element.dimming)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Live preview

private struct GlassLivePreview: View {
    let config: GlassControlConfig

    private let iconColors: [Color] = [.yellow, .blue, .green, .orange]

    var body: some View {
        let panel = config.effective("ccBackground")
        let dock = config.effective("dock")
        let panelWhite = (1 - panel.transparency / 100) * 0.55
        let panelDim = panel.dimming / 100 * 0.6
        let dockWhite = (1 - dock.transparency / 100) * 0.55
        let dockDim = dock.dimming / 100 * 0.6

        return ZStack {
            LinearGradient(colors: [.purple, .blue, .cyan, .orange],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.yellow.opacity(0.9)).frame(width: 110).offset(x: -110, y: -55)
            Circle().fill(Color.pink.opacity(0.9)).frame(width: 90).offset(x: 105, y: -60)
            Circle().fill(Color.green.opacity(0.9)).frame(width: 80).offset(x: 15, y: 5)
            Circle().fill(Color.white.opacity(0.7)).frame(width: 60).offset(x: -60, y: 55)

            VStack(spacing: 12) {
                // Control Center mock panel
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .fill(Color.white.opacity(panelWhite))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .fill(Color.black.opacity(panelDim))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(config.borders ? Color.white.opacity(0.5) : Color.clear,
                                              lineWidth: 1)
                        )
                        .overlay(
                            config.reflections
                                ? LinearGradient(colors: [.white.opacity(0.4), .clear, .white.opacity(0.1)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing)
                                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                                : nil
                        )
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            miniButton("wifi")
                            miniButton("antenna.radiowaves.left.and.right")
                            miniButton("moon.fill")
                        }
                        HStack(spacing: 8) {
                            miniButton("sun.max.fill")
                            miniButton("speaker.wave.2.fill")
                        }
                    }
                    .padding(12)
                }
                .frame(height: 98)

                // Dock mock
                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(iconColors[i])
                            .frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background {
                    if !config.dockDisabler {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Color.white.opacity(dockWhite))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Color.black.opacity(dockDim))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .strokeBorder(config.borders ? Color.white.opacity(0.45) : Color.clear,
                                                  lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(14)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .accessibilityLabel(L("Glass Control preview"))
    }

    private func miniButton(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 34, height: 34)
            .background(Color.white.opacity(0.16))
            .clipShape(Circle())
    }
}
