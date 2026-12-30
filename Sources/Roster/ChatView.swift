import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The conversation, with the message box below it.
struct ChatView: View {
    let tab: Tab
    let chat: Chat
    let model: Model
    let focused: Bool
    @State private var shown = 40
    /// Fixed while you read earlier messages, so the text does not move under you.
    @State private var start: Int?
    @AppStorage(ClaudeTerminal.sizeKey) private var saved = 13.0
    /// Whether to stay at the newest message as more arrives.
    @State private var following = true
    @State private var spot = Spot()
    @State private var settling: Task<Void, Never>?
    private static let width: CGFloat = 760

    var body: some View {
        GeometryReader { pane in VStack(spacing: 0) {
            if chat.isEmpty { welcome } else { conversation }
            VStack(spacing: 8) {
                ForEach(chat.asks.prefix(1)) { AskCard(chat: chat, ask: $0, room: max(60, pane.size.height * 0.62 - 150)).id($0.id) }
                Composer(tab: tab, chat: chat, model: model, focused: focused)
            }
            .frame(maxWidth: Self.width).padding(.horizontal, 16).padding(.bottom, 14).padding(.top, 4)
        } }
        .environment(\.chatSize, saved >= 9 ? saved : 13).font(.system(size: saved >= 9 ? saved : 13))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.openURL, OpenURLAction { open($0) })
        .onAppear { if let s = tab.sid, tab.phase != .running { chat.load(s) } }
    }
    private var welcome: some View {
        VStack(spacing: 6) {
            Spacer()
            Text("What should Claude work on?").font(.title2.weight(.semibold))
            Text("As \(tab.account)").foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
    private var conversation: some View {
        let blocks = chat.talk.blocks, last = blocks.last?.id, from = min(start ?? .max, max(0, blocks.count - shown))
        return GeometryReader { area in ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if chat.loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                    if from > 0 {
                        Button("Show earlier messages") { shown += 60; if start != nil { start = max(0, from - 60) } }.buttonStyle(.link).frame(maxWidth: .infinity)
                    } else if chat.partial {
                        Button("Load the whole conversation") { if let s = tab.sid { chat.load(s, all: true) } }
                            .buttonStyle(.link).disabled(chat.busy || chat.loading).frame(maxWidth: .infinity)
                    }
                    ForEach(blocks[from...]) { b in BlockView(block: b, live: chat.busy && b.id == last).equatable() }
                    LiveView(chat: chat)
                    ForEach(chat.waiting) { w in Bubble(text: w.shown, images: 0).opacity(0.55).help("Claude reads this next") }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: Self.width - 16, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 20).frame(maxWidth: .infinity)
                .background { GeometryReader { g in Color.clear.preference(key: Spot.Key.self, value: Spot(length: g.size.height, bottom: g.frame(in: .named("talk")).maxY, view: area.size.height)) } }
            }
            .coordinateSpace(.named("talk"))
            .defaultScrollAnchor(.bottom)
            .onPreferenceChange(Spot.Key.self) { new in
                let resized = new.length != spot.length || new.view != spot.view
                spot = new
                if !resized {  // You scrolled.
                    let now = new.bottom - new.view < 60
                    if now != following { following = now; start = now ? nil : from }
                }
                else if following { stay(scroll) }
            }
            .onChange(of: chat.waiting.count) { old, new in if new > old { following = true; start = nil; scroll.scrollTo("end", anchor: .bottom) } }
            .overlay(alignment: .bottom) {
                if !following {
                    Button { following = true; start = nil; scroll.scrollTo("end", anchor: .bottom) } label: { Label("Latest", systemImage: "arrow.down") }
                        .controlSize(.small).padding(.bottom, 8)
                }
            }
        } }
    }
    /// The first try can come before the new layout is ready, so look once more right after.
    private func stay(_ scroll: ScrollViewProxy) {
        DispatchQueue.main.async { scroll.scrollTo("end", anchor: .bottom) }
        settling?.cancel()
        settling = Task { try? await Task.sleep(for: .milliseconds(60)); if !Task.isCancelled, following { scroll.scrollTo("end", anchor: .bottom) } }
    }
    /// Where the conversation is scrolled to.
    private struct Spot: Equatable {
        var length: CGFloat = 0, bottom: CGFloat = 0, view: CGFloat = 0
        struct Key: PreferenceKey { static let defaultValue = Spot(); static func reduce(value: inout Spot, nextValue: () -> Spot) { let n = nextValue(); if n != defaultValue { value = n } } }
    }
    /// Web links open in the browser. Files are only shown in Finder, never opened or run.
    private func open(_ url: URL) -> OpenURLAction.Result {
        if ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") { return .systemAction }
        guard url.scheme == nil || url.isFileURL else { return .discarded }
        let raw = (url.path.isEmpty ? url.relativeString : url.path).replacingOccurrences(of: #":\d+(-\d+)?$"#, with: "", options: .regularExpression)
        let path = (raw as NSString).expandingTildeInPath
        let full = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: tab.cwd).appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: full.path) { NSWorkspace.shared.activateFileViewerSelecting([full]) }
        return .handled
    }
}

/// The reply as it is written, kept apart so the rest is not drawn again.
private struct LiveView: View {
    let chat: Chat
    var body: some View {
        if !chat.draft.isEmpty { MarkdownView(text: chat.draft).equatable() }
        if chat.busy && chat.asks.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(chat.stopping ? "Stopping…" : chat.compacting ? "Summarizing earlier messages…" : "Working…").foregroundStyle(.secondary)
            }
            .font(.callout)
        }
        if let p = chat.problem { ProblemView(text: p) }
    }
}

struct BlockView: View, Equatable {
    let block: Block
    /// The last block while Claude works.
    let live: Bool
    var body: some View {
        switch block.kind {
        case .you(let s, let images): Bubble(text: s, images: images)
        case .claude(let s): MarkdownView(text: s).equatable()
        case .work(let steps): WorkView(steps: steps, live: live)
        case .note(let s):
            if s.contains("\n") { Text(s).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            else { Text(s).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: .infinity) }
        case .problem(let s): ProblemView(text: s)
        }
    }
}

private struct ProblemView: View {
    let text: String
    var body: some View {
        Label { Text(text).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.red.opacity(0.08), in: .rect(cornerRadius: 8))
    }
}

/// Something you said.
private struct Bubble: View {
    let text: String
    let images: Int
    @State private var open = false
    private var long: Bool { text.count > 1500 || text.reduce(0, { $1 == "\n" ? $0 + 1 : $0 }) > 20 }
    var body: some View {
        HStack {
            Spacer(minLength: 60)
            VStack(alignment: .leading, spacing: 6) {
                if images > 0 { Label(images == 1 ? "1 picture" : "\(images) pictures", systemImage: "photo").font(.caption).foregroundStyle(.secondary) }
                if !text.isEmpty { Text(text).lineLimit(long && !open ? 12 : nil).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if long { Button(open ? "Show less" : "Show all") { open.toggle() }.buttonStyle(.link).font(.caption) }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 14))
        }
        .accessibilityElement(children: .combine).accessibilityLabel("You: \(text)")
    }
}

/// Steps in a row fold into one line, like “Ran 3 commands, edited 2 files”.
struct WorkView: View {
    @Environment(\.chatSize) private var size
    let steps: [Step]
    let live: Bool
    @State private var open = false

    static func summary(_ steps: [Step]) -> String {
        if steps.count == 1 { return steps[0].title }
        var order: [String] = [], n: [String: Int] = [:]
        for s in steps {
            let k = switch s.name {
            case "Bash", "PowerShell": "ran|command"
            case "Read": "read|file"
            case "Edit", "Write", "NotebookEdit": "changed|file"
            case "Grep", "Glob": "searched|time"
            case "WebSearch", "WebFetch": "looked up|page"
            case "Task", "Agent": "used|agent"
            default: "took|other step"
            }
            if n[k] == nil { order.append(k) }
            n[k, default: 0] += 1
        }
        let s = order.map { k in
            let p = k.components(separatedBy: "|"), c = n[k]!
            return "\(p[0]) \(c) \(p[1])\(c == 1 ? "" : "s")"
        }.joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    var body: some View {
        let failed = steps.filter(\.failed).count, now = live ? steps.last { $0.result == nil } : nil
        VStack(alignment: .leading, spacing: 0) {
            if steps.count == 1 { StepView(step: steps[0], live: live) } else {
                Button { open.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
                        Text(now?.title ?? Self.summary(steps)).lineLimit(1)
                        if failed > 0 { Text("\(failed) failed").font(.caption).foregroundStyle(.red) }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHint(open ? "Hides the steps" : "Shows the steps")
                if open {
                    VStack(alignment: .leading, spacing: 8) { ForEach(steps) { StepView(step: $0, live: live) } }.padding(.leading, 20).padding(.top, 10)
                }
            }
        }
        .font(.system(size: size - 1))
    }
}

private struct StepView: View {
    let step: Step
    let live: Bool
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: step.icon).frame(width: 16)
                    Text(step.title).lineLimit(1)
                    if step.failed { Text("Failed").font(.caption).foregroundStyle(.red) }
                    if live && step.result == nil { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary).contentShape(.rect)
            }
            .buttonStyle(.plain)
            if open { StepDetail(step: step).padding(.leading, 24) }
        }
    }
}

struct StepDetail: View {
    let step: Step
    /// Shows all of it, with nothing hidden, in a request you are about to approve.
    var asking = false
    @Environment(\.chatSize) private var size
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !step.detail.isEmpty {
                if step.name == "ExitPlanMode" { MarkdownView(text: step.detail).equatable().padding(12) }
                else { box(step.detail, .clear) }
            }
            if let old = step.old, !old.isEmpty { box(old, .red.opacity(0.1), mark: "−") }
            if let new = step.new, !new.isEmpty { box(new, .green.opacity(0.1), mark: "+") }
            if asking, !step.extras.isEmpty { Divider(); box(step.extras, .orange.opacity(0.1)) }
            if let r = step.result, !r.isEmpty, step.old == nil, step.new == nil || step.failed { Divider(); box(r, .clear, dim: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).card()
    }
    private func box(_ s: String, _ color: Color, mark: String? = nil, dim: Bool = false) -> some View {
        let text = HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let mark { Text(mark).accessibilityLabel(mark == "+" ? "After" : "Before") }
            Text(asking ? s.honest : s).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: size - 2, design: .monospaced)).foregroundStyle(dim ? .secondary : .primary).padding(.horizontal, 12).padding(.vertical, 8)
        return Group { if asking { text } else { ScrollView { text }.frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true) } }.background(color)
    }
}

/// Claude needs an answer before it goes on.
struct AskCard: View {
    let chat: Chat
    let ask: Ask
    /// The most height its details may take, so the buttons always stay on screen.
    let room: CGFloat
    /// A second click meant for the last card must not answer this one.
    @State private var armed = false
    @State private var picked: [Int: Set<String>] = [:]
    @State private var other: [Int: String] = [:]
    @State private var changes = ""

    private var answers: [String: String]? {
        var out: [String: String] = [:]
        for q in ask.questions {
            let typed = (other[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let all = q.options.map(\.label).filter { picked[q.id]?.contains($0) == true } + (typed.isEmpty ? [] : [typed])
            if all.isEmpty { return nil }
            out[q.text] = all.joined(separator: ", ")
        }
        return out
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if chat.asks.count > 1 { Text("1 of \(chat.asks.count) requests").font(.caption).foregroundStyle(.secondary) }
            if !ask.questions.isEmpty { questions } else if ask.tool == "ExitPlanMode" { plan } else { permission }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.6)))
        .task { try? await Task.sleep(for: .milliseconds(600)); armed = true }
    }
    private func ifArmed(_ act: () -> Void) { if armed { act() } }
    /// Everything you are deciding about, with a line below when there is more to scroll to.
    private func details(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView { content().frame(maxWidth: .infinity, alignment: .leading) }.scrollIndicators(.visible).frame(maxHeight: room).fixedSize(horizontal: false, vertical: true)
    }
    private var lines: Int { [ask.step.detail, ask.step.old ?? "", ask.step.new ?? ""].joined(separator: "\n").split(separator: "\n", omittingEmptySubsequences: false).count }
    private var permission: some View {
        Group {
            Text("Allow Claude to use \(ask.step.name.components(separatedBy: "__").last ?? "this tool")?").fontWeight(.semibold)
            details {
                VStack(alignment: .leading, spacing: 10) {
                    if !ask.about.isEmpty { Text(ask.about.honest).foregroundStyle(.secondary) }
                    StepDetail(step: ask.step, asking: true)
                    if !ask.reason.isEmpty { Text(ask.reason.honest).font(.caption).foregroundStyle(.secondary) }
                    if !ask.always.isEmpty { Text("“Always Allow” will: \(ask.alwaysText.honest.replacingOccurrences(of: "\n", with: "; "))").font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
            if lines > 12 { Text("\(lines) lines. Scroll to read all of it.").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Don’t Allow") { ifArmed { chat.deny(ask) } }
                Spacer()
                if !ask.always.isEmpty { Button("Always Allow") { ifArmed { chat.allow(ask, always: true) } } }
                Button("Allow Once") { ifArmed { chat.allow(ask) } }.buttonStyle(.borderedProminent)
            }
        }
    }
    private var plan: some View {
        Group {
            Text("Claude suggests this plan").fontWeight(.semibold)
            details { StepDetail(step: ask.step, asking: true) }
            TextField("What should change?", text: $changes, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
            HStack {
                Button("Keep Planning") { chat.deny(ask, changes.isEmpty ? "The user wants to keep planning. Ask what they would like to change." : "The user wants changes to the plan: \(changes)") }
                Spacer()
                Button("Start") { ifArmed { chat.allow(ask) } }.buttonStyle(.borderedProminent).disabled(!changes.isEmpty)
            }
        }
    }
    private var questions: some View {
        Group {
            details {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(ask.questions) { q in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(q.text).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                            ForEach(q.options, id: \.label) { o in
                                let on = picked[q.id]?.contains(o.label) == true
                                Button {
                                    if q.many { picked[q.id, default: []].formSymmetricDifference([o.label]) } else { picked[q.id] = [o.label]; other[q.id] = nil }
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Image(systemName: q.many ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle")).foregroundStyle(on ? Color.accentColor : .secondary)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(o.label)
                                            if !o.note.isEmpty { Text(o.note).font(.caption).foregroundStyle(.secondary) }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(8).contentShape(.rect).background(Color.primary.opacity(on ? 0.08 : 0.03), in: .rect(cornerRadius: 8))
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                            }
                            TextField("Something else", text: Binding(get: { other[q.id] ?? "" }, set: { other[q.id] = $0; if !q.many, !$0.isEmpty { picked[q.id] = nil } })).textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }
            HStack {
                Button("Skip") { chat.deny(ask, "The user skipped this question. Use your best judgment.") }
                Spacer()
                Button("Answer") { if let answers { chat.allow(ask, answers: answers) } }.buttonStyle(.borderedProminent).disabled(answers == nil)
            }
        }
    }
}

/// The message box: text, files, and what Claude should use.
struct Composer: View {
    let tab: Tab
    @Bindable var chat: Chat
    let model: Model
    let focused: Bool
    @State private var height: CGFloat = 22
    @State private var highlighted = 0
    @State private var importing = false
    @State private var dismissed = ""
    @Environment(\.chatSize) private var size

    private var suggestions: [Command] {
        guard chat.typed.hasPrefix("/"), !chat.typed.contains(where: \.isWhitespace), chat.typed != dismissed else { return [] }
        let q = chat.typed.dropFirst().lowercased()
        let starts = chat.commands.filter { $0.name.lowercased().hasPrefix(q) }
        return Array((starts + chat.commands.filter { !$0.name.lowercased().hasPrefix(q) && $0.name.lowercased().contains(q) && !q.isEmpty }).prefix(8))
    }
    private var canSend: Bool { (!chat.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !chat.attached.isEmpty) && tab.phase != .switching }
    private func send() {
        guard canSend else { return }
        let text = chat.typed.trimmingCharacters(in: .whitespacesAndNewlines), files = chat.attached
        chat.typed = ""; chat.attached = []
        Task { await model.say(tab, text, files) }
    }
    private func fill(_ c: Command) { chat.typed = "/" + c.name + " "; highlighted = 0 }
    /// Keys the message box leaves to us. True when we used one.
    private func key(_ k: ComposerText.Key) -> Bool {
        let list = suggestions
        switch k {
        case .send:
            if !list.isEmpty, "/" + list[min(highlighted, list.count - 1)].name != chat.typed { fill(list[min(highlighted, list.count - 1)]) } else { send() }
            return true
        case .up where !list.isEmpty: highlighted = max(0, highlighted - 1); return true
        case .down where !list.isEmpty: highlighted = min(list.count - 1, highlighted + 1); return true
        case .tab where !list.isEmpty: fill(list[min(highlighted, list.count - 1)]); return true
        case .escape: if !list.isEmpty { dismissed = chat.typed } else { chat.stop() }; return true
        default: return false
        }
    }
    private func attach(_ urls: [URL]) {
        for u in urls {
            if let type = UTType(filenameExtension: u.pathExtension), type.conforms(to: .image), let d = try? Data(contentsOf: u), let p = Self.picture(d) {
                chat.attached.append(Attachment(name: u.lastPathComponent, image: p.0, type: p.1, path: nil))
            } else { chat.attached.append(Attachment(name: u.lastPathComponent, image: nil, type: "", path: u.path)) }
        }
    }
    /// Claude takes PNG, JPEG, GIF and WebP up to a few megabytes; anything else is converted.
    static func picture(_ d: Data) -> (Data, String)? {
        let known: [([UInt8], String)] = [([0x89, 0x50], "image/png"), ([0xFF, 0xD8], "image/jpeg"), ([0x47, 0x49, 0x46], "image/gif")]
        guard let r = NSBitmapImageRep(data: d) else { return nil }
        if d.count < 3_500_000, max(r.pixelsWide, r.pixelsHigh) <= 2000, let k = known.first(where: { d.starts(with: $0.0) }) { return (d, k.1) }
        let scale = min(1, 2000 / CGFloat(max(r.pixelsWide, r.pixelsHigh, 1)))
        let size = NSSize(width: max(1, (CGFloat(r.pixelsWide) * scale).rounded()), height: max(1, (CGFloat(r.pixelsHigh) * scale).rounded()))
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        r.draw(in: NSRect(origin: .zero, size: size))
        return out.representation(using: .jpeg, properties: [.compressionFactor: 0.85]).map { ($0, "image/jpeg") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !suggestions.isEmpty { commandList }
            VStack(alignment: .leading, spacing: 10) {
                if !chat.attached.isEmpty { files }
                ZStack(alignment: .topLeading) {
                    if chat.typed.isEmpty { Text(chat.busy ? "Add to this while Claude works" : "Message Claude, or type / for commands").foregroundStyle(.tertiary).allowsHitTesting(false).accessibilityHidden(true) }
                    ComposerText(text: $chat.typed, height: $height, focused: focused, size: size, key: key, files: attach) { d in
                        if let p = Self.picture(d) { chat.attached.append(Attachment(name: "Picture", image: p.0, type: p.1, path: nil)) }
                    }
                    .frame(height: min(max(height, 20), 200))
                }
                bar
            }
            .padding(12).background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(focused ? 0.22 : 0.12)))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let u) = $0 { attach(u) } }
        .onChange(of: chat.typed) { highlighted = 0 }
    }
    private var commandList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, c in
                Button { fill(c) } label: {
                    HStack(spacing: 10) {
                        Text("/" + c.name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                        Text(c.note).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.callout).padding(.horizontal, 10).padding(.vertical, 6).contentShape(.rect)
                    .background(i == highlighted ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
    }
    private var files: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chat.attached) { a in
                    HStack(spacing: 6) {
                        if let d = a.image, let i = NSImage(data: d) { Image(nsImage: i).resizable().scaledToFill().frame(width: 26, height: 26).clipShape(.rect(cornerRadius: 4)) } else { Image(systemName: "doc") }
                        Text(a.name).lineLimit(1).frame(maxWidth: 160)
                        Button { chat.attached.removeAll { $0.id == a.id } } label: { Image(systemName: "xmark").font(.caption2) }.buttonStyle(.borderless).accessibilityLabel("Remove \(a.name)")
                    }
                    .font(.caption).padding(.horizontal, 8).padding(.vertical, 5).background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 7))
                }
            }
        }
    }
    /// Narrow panes get shorter labels, so Send and Stop always fit.
    private var bar: some View {
        HStack(spacing: 10) {
            Button { importing = true } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("Add files or pictures").accessibilityLabel("Add files or pictures")
            ViewThatFits(in: .horizontal) { choices(0); choices(1); choices(2); choices(3); Color.clear.frame(height: 1) }.frame(maxWidth: .infinity)
            if chat.busy {
                Button { chat.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }.buttonStyle(.borderless).disabled(chat.stopping).help("Stop (Esc)").accessibilityLabel("Stop")
            }
            if !chat.busy || canSend {
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2).foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5)) }
                    .buttonStyle(.borderless).disabled(!canSend).help("Send (Return)").accessibilityLabel("Send")
            }
        }
    }
    private func choices(_ short: Int) -> some View {
        HStack(spacing: short >= 2 ? 4 : 10) {
            if chat.isEmpty { folderMenu(iconOnly: short >= 2) }
            ModeMenu(chat: chat, iconOnly: short >= 2)
            Spacer(minLength: 0)
            if short == 0, let c = chat.context { Text("\(Int(c.rounded()))% full").font(.caption.monospacedDigit()).foregroundStyle(c >= 80 ? Color.orange : .secondary).fixedSize().help("How much of Claude’s memory for this conversation is in use. It summarizes earlier messages when this fills up.") }
            ModelMenu(chat: chat, short: short)
        }
    }
    private func folderMenu(iconOnly: Bool) -> some View {
        Menu {
            Button("No Folder") { Task { await model.move(tab, to: nil) } }
            Button("Choose Folder…") { if let u = Model.askFolder() { Task { await model.move(tab, to: u.path) } } }
            let recent = model.recentFolders
            if !recent.isEmpty { Section("Recent") { ForEach(recent, id: \.self) { f in Button(shortFolder(f)) { Task { await model.move(tab, to: f) } } } } }
        } label: { if iconOnly { Image(systemName: "folder").accessibilityLabel("Folder") } else { Label(Scratch.contains(tab.cwd) ? "No folder" : (tab.cwd as NSString).lastPathComponent, systemImage: "folder") } }
            .menuStyle(.borderlessButton).fixedSize().font(.callout).disabled(tab.phase == .switching)
            .help(Scratch.contains(tab.cwd) ? "This session isn’t tied to a project. Files Claude makes are kept with the session." : tab.cwd)
    }
}

/// How much Claude may do without asking.
struct ModeMenu: View {
    let chat: Chat
    var iconOnly = false
    var body: some View {
        Menu {
            Picker("Permissions", selection: Binding(get: { chat.mode == "manual" ? "default" : chat.mode }, set: { chat.pick(mode: $0) })) {
                ForEach(Chat.modes, id: \.self) { m in Text(Chat.modeName(m)).tag(m) }
                if !Chat.modes.contains(chat.mode), chat.mode != "manual" { Text(Chat.modeName(chat.mode)).tag(chat.mode) }
            }
            .pickerStyle(.inline)
        } label: { if iconOnly { Image(systemName: "hand.raised").accessibilityLabel("Permissions: " + Chat.modeName(chat.mode)) } else { Text(Chat.modeName(chat.mode)) } }
            .menuStyle(.borderlessButton).fixedSize().font(.callout).disabled(!chat.ready)
            .help("Ask first: checks with you before changing things. Accept edits: changes files without asking. Plan only: looks but doesn’t change anything. Auto: Claude Code decides what is safe.")
    }
}

/// The model, how hard it thinks, and Ultracode, always in view.
struct ModelMenu: View {
    let chat: Chat
    /// 0 shows everything, 1 and 2 the model, 3 an icon.
    var short = 0
    var body: some View {
        Menu {
            Picker("Model", selection: Binding(get: { chat.current?.value ?? "" }, set: { chat.pick(model: $0) })) {
                ForEach(chat.models) { m in Text(m.name).tag(m.value) }
            }
            .pickerStyle(.inline)
            if let e = chat.current?.efforts, !e.isEmpty {
                Picker("Effort", selection: Binding(get: { chat.effort }, set: { chat.pick(effort: $0) })) {
                    ForEach(e, id: \.self) { Text(Chat.effortName($0)).tag($0) }
                }
                .pickerStyle(.inline)
            }
            if chat.ultracodeAvailable || chat.ultracode {
                Divider()
                Toggle("Ultracode", isOn: Binding(get: { chat.ultracode }, set: { chat.pick(ultracode: $0) }))
            }
        } label: {
            if short == 3 { Image(systemName: "cpu").accessibilityLabel(chat.summary) }
            else { Text(chat.summary.isEmpty ? "Model" : short >= 1 ? chat.modelName : chat.summary) }
        }
            .menuStyle(.borderlessButton).fixedSize().font(.callout).disabled(!chat.ready)
            .help((chat.summary.isEmpty ? "" : chat.summary + "\n") + "Model and effort. Ultracode lets Claude run many agents on one task, which uses your limits much faster.")
    }
}

/// A text box that grows. Return sends, Shift Return starts a new line.
struct ComposerText: NSViewRepresentable {
    enum Key { case send, up, down, tab, escape }
    @Binding var text: String
    @Binding var height: CGFloat
    let focused: Bool
    let size: Double
    let key: (Key) -> Bool
    let files: ([URL]) -> Void
    let picture: (Data) -> Void

    final class Box: NSTextView {
        var files: (([URL]) -> Void)?, picture: ((Data) -> Void)?, resized: (() -> Void)?
        override func setFrameSize(_ s: NSSize) { let before = frame.width; super.setFrameSize(s); if abs(before - s.width) > 0.5 { resized?() } }
        private func urls(_ p: NSPasteboard) -> [URL] { p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [] }
        override func paste(_ sender: Any?) {
            let p = NSPasteboard.general, u = urls(p)
            if !u.isEmpty { files?(u) }
            else if p.string(forType: .string) == nil, let d = p.data(forType: .png) ?? p.data(forType: .tiff) { picture?(d) }
            else { pasteAsPlainText(sender) }
        }
        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)) { return isEditable && !(NSPasteboard.general.types ?? []).isEmpty }
            return super.validateUserInterfaceItem(item)
        }
        override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { urls(s.draggingPasteboard).isEmpty ? super.draggingEntered(s) : .copy }
        override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { urls(s.draggingPasteboard).isEmpty ? super.draggingUpdated(s) : .copy }
        override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
            let u = urls(s.draggingPasteboard)
            if u.isEmpty { return super.performDragOperation(s) }
            files?(u); return true
        }
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerText
        var wasFocused = false
        let undo = UndoManager()
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        init(_ p: ComposerText) { parent = p }
        func measure(_ v: NSTextView) {
            guard let l = v.layoutManager, let c = v.textContainer else { return }
            l.ensureLayout(for: c)
            let h = ceil(l.usedRect(for: c).height)
            if abs(h - parent.height) > 0.5 { DispatchQueue.main.async { self.parent.height = h } }
        }
        func textDidChange(_ n: Notification) {
            guard let v = n.object as? NSTextView else { return }
            parent.text = v.string; measure(v)
        }
        func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
            switch s {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { v.insertNewlineIgnoringFieldEditor(nil); return true }
                return parent.key(.send)
            case #selector(NSResponder.moveUp(_:)): return parent.key(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.key(.down)
            case #selector(NSResponder.insertTab(_:)): return parent.key(.tab)
            case #selector(NSResponder.cancelOperation(_:)): return parent.key(.escape)
            default: return false
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSScrollView(), v = Box(usingTextLayoutManager: false)
        s.drawsBackground = false; s.hasVerticalScroller = true; s.autohidesScrollers = true; s.scrollerStyle = .overlay
        v.delegate = context.coordinator; v.isRichText = false; v.drawsBackground = false; v.allowsUndo = true
        v.font = .systemFont(ofSize: NSFont.systemFontSize); v.textColor = .labelColor
        v.textContainerInset = .zero; v.textContainer?.lineFragmentPadding = 0; v.textContainer?.widthTracksTextView = true
        v.isVerticallyResizable = true; v.isHorizontallyResizable = false; v.autoresizingMask = [.width]; v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false; v.isAutomaticTextReplacementEnabled = false
        v.setAccessibilityLabel("Message")
        v.registerForDraggedTypes([.fileURL])
        s.documentView = v
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let v = s.documentView as? Box else { return }
        v.files = files; v.picture = picture
        v.resized = { [weak c, weak v] in if let c, let v { c.measure(v) } }
        if v.font?.pointSize != CGFloat(size) { v.font = .systemFont(ofSize: size) }
        if text.isEmpty, v.hasMarkedText() { v.inputContext?.discardMarkedText(); v.unmarkText() }  // Sent with the mouse while still composing.
        if v.string != text, !v.hasMarkedText() {
            v.string = text; v.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            c.undo.removeAllActions()  // Those steps belong to the old text.
        }
        c.measure(v)
        if focused, !c.wasFocused { DispatchQueue.main.async { [weak v] in v?.window?.makeFirstResponder(v) } }
        c.wasFocused = focused
    }
}

private struct ChatSizeKey: EnvironmentKey { static let defaultValue = 13.0 }
extension EnvironmentValues {
    /// The text size from the View menu.
    var chatSize: Double { get { self[ChatSizeKey.self] } set { self[ChatSizeKey.self] = newValue } }
}
