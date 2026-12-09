import AppKit

enum PanelPlacement {
    /// The notched built-in display if present, else the first screen (menu bar screen).
    static func targetScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first
    }

    /// Un-offset frame: horizontally centered on the notch, top edge at the bottom of the notch.
    /// No notch: centered at the top of the visible frame.
    static func baseFrame(size: CGSize, on screen: NSScreen) -> NSRect {
        let centerX: CGFloat
        let topY: CGFloat
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            centerX = (left.maxX + right.minX) / 2
            topY = screen.frame.maxY - screen.safeAreaInsets.top
        } else {
            centerX = screen.visibleFrame.midX
            topY = screen.visibleFrame.maxY
        }
        return NSRect(x: centerX - size.width / 2, y: topY - size.height, width: size.width, height: size.height)
    }

    static func frame(size: CGSize, offset: CGSize) -> NSRect? {
        guard let screen = targetScreen() else { return nil }
        var f = baseFrame(size: size, on: screen)
        f.origin.x += offset.width
        f.origin.y += offset.height
        return f
    }

    static func offset(of frame: NSRect, size: CGSize) -> CGSize? {
        guard let screen = targetScreen() else { return nil }
        let base = baseFrame(size: size, on: screen)
        return CGSize(width: frame.origin.x - base.origin.x, height: frame.origin.y - base.origin.y)
    }
}

/// Owns the panel: sizing, placement, visibility, click-through, drag-offset persistence.
@MainActor
final class PanelController {
    let panel = PrompterPanel()
    private let model: PrompterModel
    private var placing = false
    private var observers: [NSObjectProtocol] = []

    init(model: PrompterModel, content: NSView) {
        self.model = model
        panel.contentView = content
        apply()
        observe()

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.place() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.panelMoved() } })
    }

    private func observe() {
        withObservationTracking {
            _ = model.panelSize
            _ = model.clickThrough
            _ = model.panelVisible
            _ = model.panelOffset
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.apply()
                self?.observe()
            }
        }
    }

    private func apply() {
        panel.ignoresMouseEvents = model.clickThrough
        place()
        if model.panelVisible {
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else {
            panel.orderOut(nil)
        }
    }

    func place() {
        guard let frame = PanelPlacement.frame(size: model.panelSize, offset: model.panelOffset) else { return }
        placing = true
        panel.setFrame(frame, display: true)
        placing = false
    }

    private func panelMoved() {
        guard !placing, let off = PanelPlacement.offset(of: panel.frame, size: model.panelSize) else { return }
        if off != model.panelOffset { model.panelOffset = off }
    }
}
