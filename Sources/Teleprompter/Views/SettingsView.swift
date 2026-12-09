import SwiftUI

struct SettingsView: View {
    @Bindable var model: PrompterModel
    let bindings: [HotkeyBinding]

    var body: some View {
        Form {
            Section("Appearance") {
                LabeledContent("Font size") {
                    Slider(value: $model.fontSize, in: 18...72, step: 1)
                    Text("\(Int(model.fontSize)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                LabeledContent("Width") {
                    Slider(value: $model.panelWidth, in: 280...900, step: 10)
                    Text("\(Int(model.panelWidth)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                Stepper("Lines visible: \(model.linesVisible)", value: $model.linesVisible, in: 3...5)
                LabeledContent("Opacity") {
                    Slider(value: $model.opacity, in: 0.2...1)
                    Text("\(Int(model.opacity * 100))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                Toggle("Mirror text", isOn: $model.mirror)
                Toggle("Click-through (\u{2303}\u{2325}C turns it off)", isOn: $model.clickThrough)
            }
            Section("Speech") {
                LabeledContent("Language", value: "\(Locale.current.identifier) (system, on-device)")
                Picker("Follow mode", selection: $model.voiceStrategy) {
                    ForEach(VoiceStrategy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if model.voiceStrategy == .auto {
                    LabeledContent("Using", value: model.effectiveStrategy.title)
                }
                LabeledContent("Script", value: model.scriptLanguageDiffers
                               ? "Detected: other language" : "Detected: matches recognizer")
                LabeledContent("Voice sensitivity") {
                    HStack {
                        Text("Low").font(.caption)
                        // Right = more sensitive = smaller margin above the noise floor.
                        Slider(value: Binding(get: { 0.45 - model.voiceSensitivity },
                                              set: { model.voiceSensitivity = 0.45 - $0 }), in: 0.05...0.4)
                        Text("High").font(.caption)
                    }
                }
                Text("Pace + snap follows your speaking pace and snaps to the script when the recognizer hears matching English phrases. Higher sensitivity picks up quieter speech but may react to noise.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Hotkeys") {
                ForEach(bindings, id: \.action) { b in
                    LabeledContent(b.action.title) {
                        HStack {
                            Text(b.display).monospaced()
                            if model.hotkeyUnavailable.contains(b.action) {
                                Text("hotkey unavailable").foregroundStyle(.red).font(.caption)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 680)
    }
}
