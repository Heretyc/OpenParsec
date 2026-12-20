import SwiftUI

struct DesktopCanvas<Primary: View>: View {
    @ObservedObject private var workspace = DesktopWorkspace.shared
    @State private var divisions: [CGRect] = []
    @State private var dragStart: CGFloat?
    @ViewBuilder let primary: () -> Primary

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let layout = DesktopLayout(size: proxy.size, arrangement: workspace.arrangement,
                                       fraction: workspace.fraction, divisions: divisions)
            let main = workspace.split == nil ? bounds : (workspace.swapped ? layout.second : layout.first)
            let other = workspace.swapped ? layout.first : layout.second
            ZStack(alignment: .topLeading) {
                primary()
                    .overlay {
                        if workspace.focus != nil {
                            Color.clear.contentShape(Rectangle()).onTapGesture { workspace.focus = nil }
                                .accessibilityLabel("Focus main desktop")
                        }
                    }
                    .desktopFrame(main, clip: workspace.split != nil, selected: workspace.split != nil && workspace.focus == nil)
                if let host = workspace.split {
                    CompanionPane(host: host, focused: workspace.focus == DesktopWorkspace.splitID,
                                  onFocus: { workspace.focus = DesktopWorkspace.splitID },
                                  onClose: { workspace.closeSplit() })
                        .id(host.id)
                        .desktopFrame(other, selected: workspace.focus == DesktopWorkspace.splitID)
                    if !layout.fixed { divider(layout, size: proxy.size) }
                    menu
                        .position(x: main.maxX - 25, y: main.minY + 25)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .background(DivisionReader(divisions: $divisions))
        }
        .ignoresSafeArea(.keyboard, edges: (workspace.primaryID != nil && workspace.focus == nil)
            || (workspace.focus == DesktopWorkspace.splitID && workspace.adaptiveSplit) ? .bottom : [])
        .background(Color.black.ignoresSafeArea())
        .alert("Window unavailable", isPresented: Binding(get: { workspace.notice != nil }, set: {
            if !$0 { workspace.notice = nil }
        })) { Button("OK", role: .cancel) {} } message: { Text(workspace.notice ?? "") }
    }

    private var menu: some View {
        Menu {
            Picker("Arrange", selection: $workspace.arrangement) {
                ForEach(DesktopArrangement.allCases, id: \.rawValue) { mode in Text(mode.rawValue).tag(mode) }
            }
            Button { workspace.swapped.toggle() } label: { Label("Swap Desktops", systemImage: "arrow.left.arrow.right") }
            Button { workspace.fraction = 0.5 } label: { Label("Equal Sizes", systemImage: "equal") }
            Button(role: .destructive) { workspace.closeSplit() } label: {
                Label("Close Second Desktop", systemImage: "xmark.rectangle")
            }
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Arrange desktops")
    }

    private func divider(_ layout: DesktopLayout, size: CGSize) -> some View {
        let row = layout.stacked
        return Capsule().fill(Color.secondary)
            .frame(width: row ? 44 : 5, height: row ? 5 : 44)
            .frame(width: row ? 90 : 32, height: row ? 32 : 90)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? workspace.fraction
                    dragStart = start
                    let delta = row ? drag.translation.height : drag.translation.width
                    let length = row ? size.height : size.width
                    workspace.fraction = min(0.75, max(0.25, start + delta / max(1, length - 12)))
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityLabel("Resize desktops")
            .accessibilityAdjustableAction { direction in
                workspace.fraction = min(0.75, max(0.25, workspace.fraction + (direction == .increment ? 0.05 : -0.05)))
            }
            .position(x: layout.divider.midX, y: layout.divider.midY)
    }
}

private extension View {
    func desktopFrame(_ rect: CGRect, clip: Bool = true, selected: Bool) -> some View {
        frame(width: rect.width, height: rect.height)
            .clipShape(Rectangle().inset(by: clip ? 0 : -1000))
            .overlay(Rectangle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2).allowsHitTesting(false))
            .position(x: rect.midX, y: rect.midY)
    }
}

private struct DivisionReader: UIViewRepresentable {
    @Binding var divisions: [CGRect]
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.report = { divisions = $0 }
        return view
    }
    func updateUIView(_ view: Probe, context: Context) { view.report = { divisions = $0 } }

    final class Probe: UIView {
        var report: (([CGRect]) -> Void)?
        private var last: [CGRect] = []
        override class var requiresConstraintBasedLayout: Bool { true }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsUpdateConstraints()
        }
        override var bounds: CGRect {
            didSet { if oldValue != bounds { setNeedsUpdateConstraints() } }
        }
        override func updateConstraints() {
            #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                let frames = reservedRegions(kind: .division).map(\.frame)
                if frames != last {
                    last = frames
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.last == frames else { return }
                        self.report?(frames)
                    }
                }
            }
            #endif
            super.updateConstraints()
        }
    }
}
