import PrompterCore
import SwiftUI
import UniformTypeIdentifiers

struct PrompterView: View {
    @Bindable var model: PrompterModel
    private let readingLine = UnitPoint(x: 0.5, y: 0.3)

    var body: some View {
        VStack(spacing: 0) {
            scriptArea
            footer
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(width: model.panelSize.width, height: model.panelSize.height)
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18)
                .fill(Color.black.opacity(model.opacity))
        )
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.loadFile(url) }
            }
            return true
        }
    }

    private var scriptArea: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 6) {
                        if model.doc.lines.isEmpty {
                            Text("No script \u{2014} choose Edit Script\u{2026} from the menu bar icon")
                                .font(.system(size: 18))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        ForEach(model.doc.lines, id: \.index) { line in
                            LineView(text: line.text,
                                     state: state(of: line.index),
                                     fontSize: model.fontSize,
                                     extraTop: line.startsParagraph ? model.fontSize * 0.35 : 0)
                                .id(line.index)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, geo.size.height * 0.3)
                    .padding(.bottom, geo.size.height * 0.7)
                }
                .scrollDisabled(true)
                .scrollIndicators(.hidden)
                .scaleEffect(x: model.mirror ? -1 : 1, y: 1)
                .onAppear { proxy.scrollTo(model.cursorLine, anchor: readingLine) }
                .onChange(of: model.cursorLine) { _, new in
                    withAnimation(.spring(duration: 0.25, bounce: 0.05)) {
                        proxy.scrollTo(new, anchor: readingLine)
                    }
                }
                .onChange(of: model.layoutRevision) {
                    proxy.scrollTo(model.cursorLine, anchor: readingLine)
                }
            }
        }
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black, location: 0.12),
                                   .init(color: .black, location: 0.85),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private var footer: some View { FooterView(model: model) }

    private func state(of index: Int) -> LineView.Emphasis {
        index < model.cursorLine ? .spoken : (index == model.cursorLine ? .current : .upcoming)
    }
}

private struct LineView: View {
    enum Emphasis { case spoken, current, upcoming }
    let text: String
    let state: Emphasis
    let fontSize: Double
    let extraTop: Double

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .padding(.top, extraTop)
    }

    private var color: Color {
        switch state {
        case .spoken: .white.opacity(0.3)
        case .current: .white
        case .upcoming: .white.opacity(0.72)
        }
    }
}

/// Own subview so `micLevel` updates do not re-evaluate the line list.
private struct FooterView: View {
    let model: PrompterModel

    var body: some View {
        HStack(spacing: 8) {
            MicDot(model: model)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .frame(height: PrompterModel.footerHeight)
    }

    private var text: String {
        if model.debugVoice, model.voiceState == .listening { return model.debugFooterText }
        return model.footerText
    }
}

private struct MicDot: View {
    let model: PrompterModel

    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }

    private var color: Color {
        if model.lastFailure != nil { return .red }
        guard model.mode == .voice, model.voiceState == .listening else { return .gray.opacity(0.6) }
        return model.micLevel > 0.25 ? .green : .green.opacity(0.35)
    }
}
