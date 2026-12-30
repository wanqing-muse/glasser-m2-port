//
//  dirtyZeroView.swift
//  lara
//
//  Created by lunginspector on 5/14/26.
//

import SwiftUI

struct dirtyZeroView: View {
    @EnvironmentObject private var mgr: laramgr
    @AppStorage("tweakArray") var tweakArray: [ZeroSection] = TweakArray.tweaks
    @AppStorage("enableRiskyTweaks") var enableRiskyTweaks: Bool = false
    
    var body: some View {
        NavigationStack {
            List {
                Section(header: HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver"), footer: Text("All tweaks are done in memory, so if something goes wrong, please reboot your device. Made with love by [jailbreak.party](https://jailbreak.party). This section of tweaks is also available as a [seperate app!](https://github.com/jailbreakdotparty/dirtyZero)")) {
                    Button("Apply Tweaks", action: {
                        applyTweaks()
                    })
                    Button("Respring", action: {
                        mgr.respring()
                    })
                    Toggle("Enable Risky Tweaks", isOn: $enableRiskyTweaks)
                }
                
                ListedTweaksSection
            }
            .navigationTitle("dirtyZero")
        }
    }
    
    private var ListedTweaksSection: some View {
        let ver = doubleSystemVersion()
        return ForEach($tweakArray) { $section in
            let visible = section.tweaks.filter {
                (ver >= $0.minSupportedVersion && ver <= $0.maxSupportedVersion) || weonadebugbuild_pjbweouttahereexclamationmark
            }
            if !visible.isEmpty && ((section.name == "Risky Tweaks" && enableRiskyTweaks) || section.name != "Risky Tweaks") {
                DisclosureGroup(isExpanded: $section.isExpanded) {
                    ForEach($section.tweaks) { $tweak in
                        if (ver >= tweak.minSupportedVersion && ver <= tweak.maxSupportedVersion) || weonadebugbuild_pjbweouttahereexclamationmark {
                            PlainToggle(text: tweak.name, icon: tweak.icon, isOn: $tweak.isOn)
                        }
                    }
                } label: {
                    HStack {
                        HeaderLabel(text: section.name, icon: section.icon)
                        Spacer()
                        Text("\(visible.count)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(.secondarySystemBackground), in: .capsule)
                    }
                }
            }
        }
    }
    
    func applyTweaks() {
        let tweaks = tweakArray.flatMap { $0.tweaks }.filter { $0.isOn }
        
        for tweak in tweaks {
            for path in tweak.paths {
                _ = mgr.vfszeropage(at: path, dumb: true)
            }
        }
        
        Alertinator.shared.alert(title: "Attempted to apply all tweaks!", body: "Please respring your device to see any changes. Zeroing files with kernel R/W is finicky, so you may have to apply multiple times!", actionLabel: "Respring", action: {
            mgr.respring()
        })
    }
}

// allows us to put arrays into AppStorage
extension Array: @retroactive RawRepresentable where Element: Codable {
    public init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let result = try? JSONDecoder().decode([Element].self, from: data)
        else {
            return nil
        }
        self = result
    }
    
    public var rawValue: String {
        guard let data = try? JSONEncoder().encode(self),
              let result = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return result
    }
}
