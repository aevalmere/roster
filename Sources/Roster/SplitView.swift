import SwiftUI
import AppKit

/// Where each pane goes. Dividers sit at fractions of the width or height.
struct PaneLayout: Equatable {
    struct Divider: Identifiable, Equatable { let id: Int; let vertical: Bool; let frame: CGRect }
    static let least: CGFloat = 120
    var cuts: [CGFloat]
    let count: Int
    let arrangement: Arrangement

    init(count: Int, arrangement: Arrangement) {
        self.count = count
        self.arrangement = arrangement == .grid && count < 3 ? .columns : arrangement
        cuts = self.arrangement == .grid ? [0.5, 0.5] : (1..<max(count, 1)).map { CGFloat($0) / CGFloat(max(count, 1)) }
    }
    func frames(_ size: CGSize) -> [CGRect] {
        switch arrangement {
        case .columns, .rows:
            let ends = [0] + cuts + [1], across = arrangement == .columns
            return (0..<count).map { i in
                let a = ends[i], b = ends[i + 1]
                return across ? CGRect(x: size.width * a, y: 0, width: size.width * (b - a), height: size.height)
                    : CGRect(x: 0, y: size.height * a, width: size.width, height: size.height * (b - a))
            }
        case .grid:
            let x = size.width * cuts[0], y = size.height * cuts[1]
            let top = [CGRect(x: 0, y: 0, width: x, height: y), CGRect(x: x, y: 0, width: size.width - x, height: y)]
            let low = count == 3 ? [CGRect(x: 0, y: y, width: size.width, height: size.height - y)]
                : [CGRect(x: 0, y: y, width: x, height: size.height - y), CGRect(x: x, y: y, width: size.width - x, height: size.height - y)]
            return top + low
        }
    }
    func dividers(_ size: CGSize) -> [Divider] {
        cuts.enumerated().map { i, c in
            let vertical = arrangement == .columns || arrangement == .grid && i == 0
            let long = arrangement == .grid && i == 0 && count == 3 ? size.height * cuts[1] : size.height
            return Divider(id: i, vertical: vertical, frame: vertical ? CGRect(x: size.width * c, y: 0, width: 1, height: long) : CGRect(x: 0, y: size.height * c, width: size.width, height: 1))
        }
    }
    /// Moves one divider, leaving room for the panes on both sides.
    mutating func move(_ i: Int, to point: CGPoint, in size: CGSize) {
        let vertical = arrangement == .columns || arrangement == .grid && i == 0
        let length = vertical ? size.width : size.height
        guard length > 0 else { return }
        let gap = Self.least / length, line = arrangement != .grid
        let low = (line && i > 0 ? cuts[i - 1] : 0) + gap, high = (line && i < cuts.count - 1 ? cuts[i + 1] : 1) - gap
        if low < high { cuts[i] = min(max((vertical ? point.x : point.y) / length, low), high) }
    }
}

/// Up to four sessions at once. Terminals stay in place when the arrangement changes.
struct SplitArea: View {
    let model: Model
    @State private var layout = PaneLayout(count: 1, arrangement: .columns)
    var body: some View {
        let panes = model.panes, wanted = PaneLayout(count: panes.count, arrangement: model.arrangement)
        let now = layout.count == wanted.count && layout.arrangement == wanted.arrangement ? layout : wanted
        GeometryReader { g in
            let frames = now.frames(g.size)
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(panes, frames)), id: \.0.id) { p, f in
                    pane(p, split: panes.count > 1).frame(width: f.width, height: f.height).clipped().offset(x: f.minX, y: f.minY)
                }
                ForEach(now.dividers(g.size)) { d in
                    Rectangle().fill(Color(nsColor: .separatorColor))
                        .frame(width: d.frame.width, height: d.frame.height)
                        .padding(d.vertical ? .horizontal : .vertical, 4).contentShape(.rect)
                        .onHover { inside in if inside { (d.vertical ? NSCursor.resizeLeftRight : .resizeUpDown).push() } else { NSCursor.pop() } }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("split")).onChanged { v in
                            var l = now; l.move(d.id, to: v.location, in: g.size); layout = l
                        })
                        .offset(x: d.frame.minX - (d.vertical ? 4 : 0), y: d.frame.minY - (d.vertical ? 0 : 4))
                        .accessibilityHidden(true)
                }
            }
            .coordinateSpace(.named("split"))
        }
    }
    @ViewBuilder private func pane(_ p: Pane, split: Bool) -> some View {
        if let t = model.tab(in: p) {
            TerminalPane(tab: t, model: model, pane: split ? p : nil) { model.requestClose(t) }.id(t.id)
        } else { PanePicker(model: model, pane: p) }
    }
}

/// An empty pane: pick what goes in it.
struct PanePicker: View {
    let model: Model
    let pane: Pane
    var body: some View {
        let shown = Set(model.panes.compactMap(\.tab)), waiting = model.tabs.filter { !shown.contains($0.id) }
        let recent = model.sessions(in: model.account.map { .account($0) }).filter { model.process($0.id) == nil && model.openTab($0.id) == nil }.prefix(8)
        VStack(spacing: 0) {
            HStack {
                Text("Choose a session").font(.caption.weight(.medium)).frame(minHeight: 20)
                Spacer()
                Button { model.closePane(pane) } label: { Image(systemName: "xmark").font(.caption) }.buttonStyle(.borderless).accessibilityLabel("Close pane")
            }
            .padding(.horizontal, 12).padding(.vertical, 6).background(Color(nsColor: .windowBackgroundColor))
            Divider()
            List {
                Button { model.focus(pane); model.newSession() } label: { Label("New Session", systemImage: "square.and.pencil") }
                if !waiting.isEmpty {
                    Section("Open") { ForEach(waiting) { t in Button { model.focus(pane); model.place = .tab(t.id) } label: { HStack { StatusDot(tab: t); Text(t.title).lineLimit(1) } } } }
                }
                Section("Recent") {
                    ForEach(recent) { s in Button { model.focus(pane); Task { await model.open(s) } } label: { Label(s.title, systemImage: "bubble.left").lineLimit(1) } }
                }
            }
            .buttonStyle(.plain)
        }
        .overlay(alignment: .top) { if model.focus == pane.id { Rectangle().fill(Color.accentColor).frame(height: 2) } }
    }
}

/// Marks the area of a pane, so a click in it can be matched to its session.
struct PaneMark: NSViewRepresentable {
    let tab: UUID
    final class Mark: NSView { var tab: UUID?; override func hitTest(_ p: NSPoint) -> NSView? { nil } }
    @MainActor private static let marks = NSHashTable<Mark>.weakObjects()
    func makeNSView(context: Context) -> Mark { let m = Mark(); Self.marks.add(m); return m }
    func updateNSView(_ m: Mark, context: Context) { m.tab = tab }
    @MainActor static func tab(at e: NSEvent) -> UUID? {
        marks.allObjects.first { $0.window != nil && $0.window === e.window && $0.bounds.contains($0.convert(e.locationInWindow, from: nil)) }?.tab
    }
}
