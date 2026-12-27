import SwiftUI

/// A flat bar: one solid color, no shading.
struct Bar: View {
    let limit: Limit?
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.1))
                if let limit { RoundedRectangle(cornerRadius: 2).fill(limit.tint).frame(width: g.size.width * min(max(limit.percent, 0), 100) / 100) }
            }
        }
        .frame(height: 4).accessibilityHidden(true)
    }
}

struct LimitView: View {
    let title: String
    let limit: Limit?
    var missing = "Not checked yet"
    private var active: Limit? { limit.flatMap { $0.expired ? nil : $0 } }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline)
                Spacer(minLength: 4)
                Text(active?.text ?? "–").font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(active.map { $0.percent >= 70 ? $0.textColor : .primary } ?? .secondary)
            }
            Bar(limit: active)
            Text(active.map { $0.resetText.prefix(1).uppercased() + $0.resetText.dropFirst() } ?? (limit == nil ? missing : "Has reset since the last check"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct CheckButton: View {
    let model: Model
    let name: String
    var body: some View {
        let checking = model.checking.contains(name)
        Button { Task { await model.check(name) } } label: { if checking { ProgressView().controlSize(.mini) } else { Text("Check Now") } }
            .controlSize(.small).disabled(checking)
            .help("Sends one tiny message. It uses a little of this account’s limit and can start its 5-hour window.")
    }
}

/// The usage shown above an account's sessions.
struct UsageView: View {
    let model: Model
    let name: String
    private var usage: Usage? { model.usage[name] }
    private var activity: String {
        guard let usage, usage.recent > 0 else { return "No sessions recorded yet" }
        return "\(usage.recent) session\(usage.recent == 1 ? "" : "s") used in the past 7 days"
    }
    var body: some View {
        let claude = model.tool(name) == nil
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 24) {
                LimitView(title: "Session (5 hours)", limit: usage?.five_hour)
                LimitView(title: "Week", limit: usage?.seven_day)
                if claude { LimitView(title: "Week on Fable", limit: usage?.fable) }
            }
            HStack(spacing: 6) {
                Text(activity)
                if let t = usage?.checked { Text("·"); Text("Updated \(Date(timeIntervalSince1970: t), format: .relative(presentation: .named))") }
                Spacer()
                if claude { CheckButton(model: model, name: name) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}

struct Overview: View {
    let model: Model
    let open: (Session) -> Void

    /// Sessions running in Terminal or the Claude app.
    private var elsewhere: [Running] {
        let mine = Set(model.tabs.filter(\.isRunning).map(\.pid))
        return model.running.filter { !mine.contains($0.pid) && $0.id != nil }
    }

    var body: some View {
        let all = model.sessions(in: .overview)
        let pinned = all.filter { model.library.pinned.contains($0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                block("Usage") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 420), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                        ForEach(model.accounts, id: \.self) { card($0) }
                    }
                } trailing: {
                    Button("Check All") { Task { await model.checkAll() } }.controlSize(.small).disabled(!model.checking.isEmpty)
                        .help("Sends one tiny message with each Claude account. It uses a little of each limit and can start a 5-hour window.")
                }
                if !model.tabs.isEmpty || !elsewhere.isEmpty {
                    block("Open now") {
                        rows {
                            ForEach(model.tabs) { t in
                                line(title: t.title, detail: "\(t.account) · \(shortFolder(t.cwd))", button: "Show") { StatusDot(tab: t) } action: { model.place = .tab(t.id) }
                            }
                            ForEach(elsewhere, id: \.pid) { r in
                                let s = model.session(r.id)
                                line(title: s?.title ?? r.title, detail: (r.inClaudeApp ? "In the Claude app" : "In Terminal") + (r.account.map { " as \($0)" } ?? "") + " · \(shortFolder(r.cwd))",
                                     button: s == nil ? nil : r.inClaudeApp ? "Open" : "Bring Here") {
                                    Image(systemName: "circle.fill").font(.system(size: 9)).frame(width: 14)
                                        .foregroundStyle(r.limited ? Color.red : r.status == "idle" ? .green : .orange)
                                } action: { if let s { open(s) } }
                            }
                        }
                    }
                }
                if !pinned.isEmpty { block("Pinned") { rows { ForEach(pinned.prefix(8)) { session($0, "pin") } } } }
                block("Recent") {
                    if all.isEmpty { Text("No sessions yet").foregroundStyle(.secondary) }
                    else { rows { ForEach(all.filter { !model.library.pinned.contains($0.id) && model.process($0.id) == nil && model.openTab($0.id) == nil }.prefix(8)) { session($0, "bubble.left") } } }
                }
            }
            .padding(20).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func block(_ title: String, @ViewBuilder _ content: () -> some View, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(title).font(.headline); Spacer(); trailing() }
            content()
        }
    }
    private func rows(@ViewBuilder _ content: () -> some View) -> some View { VStack(spacing: 0) { content() }.padding(.vertical, 4).card() }
    private func session(_ s: Session, _ icon: String) -> some View {
        line(title: s.title, detail: [s.account, s.folder].compactMap { $0 }.joined(separator: " · "), date: s.date, button: model.openTab(s.id) == nil ? "Open" : "Show") {
            Image(systemName: icon).font(.caption).foregroundStyle(.secondary).frame(width: 14)
        } action: { open(s) }
            .contextMenu { OrganizeMenu(model: model, ids: [s.id]) }
    }
    private func line(title: String, detail: String, date: Date? = nil, button: String?, @ViewBuilder icon: () -> some View, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            icon()
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let date { Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary) }
            if let button { Button(button, action: action).controlSize(.small).accessibilityLabel("\(button) \(title)") }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
    private func card(_ name: String) -> some View {
        let u = model.usage[name], tool = model.tool(name)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(name).fontWeight(.semibold).lineLimit(1)
                Text(tool?.title ?? "Claude Code").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if tool == nil { CheckButton(model: model, name: name) }
            }
            if let tool, !tool.usage {
                Text("\(tool.title) doesn’t share its limits.").font(.caption).foregroundStyle(.secondary)
            } else {
                LimitView(title: "Session (5 hours)", limit: u?.five_hour)
                LimitView(title: "Week", limit: u?.seven_day)
                if tool == nil { LimitView(title: "Week on Fable", limit: u?.fable) }
            }
        }
        .padding(14).card()
    }
}

extension View {
    func card() -> some View { background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08))) }
}
