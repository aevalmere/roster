import SwiftUI

extension Limit {
    /// Plain unless it needs attention.
    var textColor: Color { percent >= 90 ? .red : percent >= 70 ? .orange : .secondary }
    var resetText: String { "resets \(resetDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" }
}

/// S 34%  W 38%  F 52%: this session's 5 hours, the week, and the week on Fable.
struct UsageStrip: View {
    let usage: Usage?
    private var parts: [(short: String, long: String, limit: Limit)] {
        [("S", "5-hour session limit", usage?.five_hour), ("W", "Weekly limit", usage?.seven_day), ("F", "Weekly Fable limit", usage?.fable)]
            .compactMap { p in p.2.map { (p.0, p.1, $0) } }
    }
    private var help: String {
        parts.map { "\($0.long): " + ($0.limit.expired ? "has reset since the last check" : "\($0.limit.text) used, \($0.limit.resetText)") }.joined(separator: "\n")
            + (usage?.fable == nil ? "" : "\nThe Fable number updates from chats, or when you use Check Now.")
    }
    var body: some View {
        if !parts.isEmpty {
            HStack(spacing: 7) {
                ForEach(parts, id: \.short) { p in
                    HStack(spacing: 2) {
                        Text(p.short).foregroundStyle(.tertiary)
                        Text(p.limit.expired ? "–" : p.limit.text).foregroundStyle(p.limit.expired ? Color.secondary : p.limit.textColor)
                    }
                }
            }
            .font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
            .help(help).accessibilityElement(children: .ignore).accessibilityLabel(help)
        }
    }
}

struct AccountRow: View {
    let name: String
    let tool: Tool?
    let usage: Usage?
    private var title: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).lineLimit(1)
            if let tool { Text(tool.title).font(.caption).foregroundStyle(.secondary) }
        }
    }
    var body: some View {
        Label {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { title.fixedSize(); Spacer(minLength: 0); UsageStrip(usage: usage) }
                VStack(alignment: .leading, spacing: 2) { title; UsageStrip(usage: usage) }
            }
        } icon: { Image(systemName: "person.crop.circle") }
    }
}

struct TabRow: View {
    let tab: Tab
    let inSplit: Bool
    let close: () -> Void
    @State private var hovering = false
    private var detail: String {
        if let q = tab.queued { return "\(tab.account) → \(q)" }
        return [tab.account, tab.tool?.title ?? tab.chat?.summary ?? "Terminal"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        HStack(spacing: 8) {
            StatusDot(tab: tab)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(detail)
            }
            Spacer(minLength: 0)
            if hovering {
                Button(action: close) { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.borderless).accessibilityLabel("Close \(tab.title)")
            } else if inSplit {
                Image(systemName: "rectangle.split.2x1").font(.caption).foregroundStyle(.tertiary).help("In the split view")
            }
        }
        .onHover { hovering = $0 }
    }
}

struct StatusDot: View {
    let tab: Tab
    private var look: (icon: String, color: Color, text: String)? {
        switch tab.phase {
        case .switching: nil
        case .ended, .paused: ("circle", .secondary, "Not running")
        case .running:
            tab.limited ? ("exclamationmark.circle.fill", .red, "Limit reached") : tab.status == "busy" ? nil
                : tab.status == "idle" ? ("circle.fill", .green, "Ready") : ("circle.fill", .orange, "Needs your answer")
        }
    }
    var body: some View {
        Group {
            if let look { Image(systemName: look.icon).foregroundStyle(look.color).help(look.text).accessibilityLabel(look.text) }
            else { ProgressView().controlSize(.mini).help("Working") }
        }
        .font(.system(size: 9)).frame(width: 14)
    }
}

struct Sidebar: View {
    @Bindable var model: Model
    @Binding var adding: Bool
    @Binding var removing: String?
    let open: (Session) -> Void

    /// Accounts stay in view at the bottom, however long the list above gets.
    private var accounts: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(model.accounts, id: \.self) { name in
                let on = model.place == .account(name)
                Button { model.place = .account(name) } label: {
                    AccountRow(name: name, tool: model.tool(name), usage: model.usage[name])
                        .padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        .background(on ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: 6))
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                .contextMenu {
                    Button("New Session") { model.newSession(as: name) }
                    Button("New Session in Folder…") { model.newSessionInFolder(as: name) }
                    if model.tool(name) == nil { Button("Check Usage Now") { Task { await model.check(name) } } }
                    Divider()
                    Button("Remove…", role: .destructive) { removing = name }
                }
            }
        }
    }

    // The accounts sit below the list, not over it, so long lists cannot show through.
    var body: some View { VStack(spacing: 0) { list; footer } }

    private var list: some View {
        let library = model.library
        let recent = model.sessions(in: .overview).lazy.filter { model.openTab($0.id) == nil }.prefix(12)
        return List(selection: $model.place) {
            Button { model.newSession() } label: { Label("New Session", systemImage: "square.and.pencil").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                .buttonStyle(.plain).disabled(model.account == nil).help(model.account.map { "Starts a session as \($0)" } ?? "Add an account first")
            Label("Overview", systemImage: "square.grid.2x2").tag(Place.overview)
            if !model.tabs.isEmpty {
                Section("Open") {
                    ForEach(model.tabs) { t in
                        TabRow(tab: t, inSplit: model.panes.count > 1 && model.panes.contains { $0.tab == t.id }) { model.requestClose(t) }
                            .tag(Place.tab(t.id))
                            .contextMenu {
                                Button("Open in Split View") { model.split(t) }.disabled(model.panes.isEmpty || model.panes.contains { $0.tab == t.id })
                                if let sid = t.sid { Divider(); OrganizeMenu(model: model, ids: [sid]) }
                                Divider()
                                Button("Close Session") { model.requestClose(t) }
                            }
                    }
                }
            }
            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(Array(recent)) { s in
                        Button { open(s) } label: { Text(s.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                            .buttonStyle(.plain).disabled(model.moving.contains(s.id)).help(s.folder)
                            .contextMenu { OrganizeMenu(model: model, ids: [s.id]) }
                    }
                }
            }
            Section("Library") {
                Label("Pinned", systemImage: "pin").badge(library.pinned.subtracting(library.archived).count).tag(Place.pinned)
                Label("Archived", systemImage: "archivebox").badge(library.archived.count).tag(Place.archived)
            }
            if !library.folders(in: nil).isEmpty { Section("Folders") { folders(nil) } }
            ForEach(library.sections) { s in
                Section {
                    folders(s.id)
                } header: {
                    HStack {
                        Text(s.name)
                        Spacer()
                        Menu {
                            Button("New Folder…") { model.naming = .newFolder(section: s.id, sessions: []) }
                            Button("Rename…") { model.naming = .section(s.id) }
                            Divider()
                            Button("Remove Section") { model.library.removeSection(s.id) }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(s.name) options")
                    }
                }
            }
            if !library.categories.isEmpty {
                Section("Categories") {
                    ForEach(library.categories) { c in
                        Label { Text(c.name).lineLimit(1) } icon: { Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(c.tint) }
                            .tag(Place.category(c.id))
                            .contextMenu {
                                Button("Rename…") { model.naming = .category(c.id) }
                                Picker("Color", selection: Binding(get: { c.color % Library.Category.colors.count }, set: { n in
                                    if let i = model.library.categories.firstIndex(where: { $0.id == c.id }) { model.library.categories[i].color = n }
                                })) {
                                    ForEach(Library.Category.colors.indices, id: \.self) { Text(Library.Category.colors[$0].name).tag($0) }
                                }
                                Divider()
                                Button("Remove Category") { model.removeCategory(c.id) }
                            }
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if model.accounts.count > 5 { ScrollView { accounts }.frame(height: 190) } else { accounts }
            Menu {
                Button("Account…") { adding = true }
                Divider()
                Button("Folder…") { model.naming = .newFolder(section: nil, sessions: []) }
                Button("Section…") { model.naming = .newSection }
                Button("Category…") { model.naming = .newCategory(sessions: []) }
            } label: { Label("Add", systemImage: "plus") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 8)
        }
        .padding(.horizontal, 8)
    }

    private func folders(_ section: UUID?) -> some View {
        ForEach(model.library.folders(in: section)) { f in
            Label(f.name, systemImage: "folder").lineLimit(1).tag(Place.folder(f.id))
                .contextMenu {
                    Button("Rename…") { model.naming = .folder(f.id) }
                    Picker("Section", selection: Binding(get: { f.section }, set: { s in
                        if let i = model.library.folders.firstIndex(where: { $0.id == f.id }) { model.library.folders[i].section = s }
                    })) {
                        Text("None").tag(UUID?.none)
                        ForEach(model.library.sections) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Divider()
                    Button("Remove Folder") { model.removeFolder(f.id) }
                }
        }
    }
}

/// Rename, pin, file, categorize and archive: the same choices everywhere a session appears.
struct OrganizeMenu: View {
    let model: Model
    let ids: Set<String>
    var body: some View {
        let l = model.library
        if ids.count == 1, let id = ids.first { Button("Rename…") { model.naming = .session(id) } }
        Button(ids.isSubset(of: l.pinned) ? "Unpin" : "Pin") { model.library.togglePin(ids) }
        Menu("Move to Folder") {
            ForEach(l.folders(in: nil)) { f in folder(f) }
            ForEach(l.sections) { s in
                let inside = l.folders(in: s.id)
                if !inside.isEmpty { Section(s.name) { ForEach(inside) { f in folder(f) } } }
            }
            Divider()
            if ids.contains(where: { l.filed[$0] != nil }) { Button("Remove from Folder") { model.library.file(ids, in: nil) } }
            Button("New Folder…") { model.naming = .newFolder(section: nil, sessions: ids) }
        }
        Menu("Categories") {
            ForEach(l.categories) { c in
                Toggle(c.name, isOn: Binding(get: { ids.allSatisfy { l.tagged[$0]?.contains(c.id) == true } }, set: { _ in model.library.toggle(c.id, on: ids) }))
            }
            Divider()
            Button("New Category…") { model.naming = .newCategory(sessions: ids) }
        }
        Button(ids.isSubset(of: l.archived) ? "Unarchive" : "Archive") { model.library.toggleArchive(ids) }
    }
    private func folder(_ f: Library.Folder) -> some View {
        Toggle(f.name, isOn: Binding(get: { ids.allSatisfy { model.library.filed[$0] == f.id } }, set: { on in model.library.file(ids, in: on ? f.id : nil) }))
    }
}
