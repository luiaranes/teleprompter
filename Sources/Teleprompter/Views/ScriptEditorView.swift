import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ScriptEditorView: View {
    @Bindable var model: PrompterModel
    @State private var text = ""
    /// Debounced apply: avoids rebuilding the script, resetting to the top and writing to disk on every keystroke.
    @State private var pendingApply: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Open File\u{2026}") { openFile() }
                Text("Paste or type your script below, or drop a .txt / .md file here.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text("\(text.split(whereSeparator: \.isWhitespace).count) words")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TextEditor(text: $text)
                .font(.system(size: 14))
                .border(Color.secondary.opacity(0.3))
        }
        .padding(12)
        .frame(minWidth: 480, minHeight: 360)
        .onAppear { text = model.scriptText }
        .onChange(of: text) { _, new in
            pendingApply?.cancel()
            pendingApply = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                model.setScript(new)
            }
        }
        .onDisappear {
            pendingApply?.cancel()
            pendingApply = nil
            model.setScript(text)
            model.scriptSettled()
        }
        .onChange(of: model.scriptText) { _, new in if new != text { text = new } }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.loadFile(url) }
            }
            return true
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.plainText, .text]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.loadFile(url) }
    }
}
