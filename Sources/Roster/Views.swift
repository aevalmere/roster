import SwiftUI
import AppKit

struct TerminalPane: View {
    let tab: Tab
    let model: Model
    /// Set when this is one of several panes.
    var pane: Pane?
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var asking: String?
    private var others: [String] { model.accounts.filter { $0 != tab.account && model.tool($0) == nil } }

    private func short(_ name: String) -> String {
        guard let l = model.usage[name]?.five_hour, !l.expired else { return name }
        return "\(name) (\(l.text) used)"
    }
    private var focused: Bool { pane == nil || model.focus == pane?.id }
    private func change(_ name: String) { Task { await model.change(tab, to: name) } }
    private func changeLive(_ name: String) { Task { await model.changeLive(tab, to: name) } }
    /// Switching restarts Claude, so ask first when that would cut off work.
    private func choose(_ name: String) {
        Task {
            await model.live()  // It may have started working since the last look.
            if tab.isRunning && tab.status == "busy" { asking = name } else { change(name) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if tab.kind == .session || pane != nil {
                HStack(spacing: 10) {
                    if pane != nil {
                        StatusDot(tab: tab)
                        Text(tab.title).font(.caption.weight(.medium)).lineLimit(1).help(shortFolder(tab.cwd))
                    } else { Text(shortFolder(tab.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                    if tab.kind == .session { ViewThatFits(in: .horizontal) { UsageStrip(usage: model.usage[tab.account]); Color.clear.frame(width: 0, height: 0) }.layoutPriority(-1) }
                    if tab.kind != .session { EmptyView() } else if let tool = tab.tool {
                        Label("\(tab.account) · \(tool.title)", systemImage: "person.crop.circle").font(.caption)
                    } else { Menu {
                        Section("Switch to") {
                            ForEach(others, id: \.self) { n in Button(short(n)) { choose(n) } }
                        }
                        if tab.chat == nil {
                            Section("Switch without restarting") {
                                ForEach(others, id: \.self) { n in Button("\(n), using the browser…") { changeLive(n) } }
                            }
                            .disabled(!tab.isRunning || tab.status == "busy")
                        }
                    } label: { Label(tab.account, systemImage: "person.crop.circle") }
                        .fixedSize().controlSize(.small).disabled(others.isEmpty || tab.phase == .switching)
                        .help("Switch this session to another account")
                    }
                    if tab.kind == .session, tab.tool == nil {
                        Menu {
                            Button(tab.chat == nil ? "Show as Chat" : "Show as Terminal") { Task { await model.show(tab, asChat: tab.chat == nil) } }
                                .disabled(tab.status != "idle" || tab.phase == .switching)
                            if !Scratch.contains(tab.cwd) || tab.chat?.isEmpty == false { Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: tab.cwd)) } }
                            if let sid = tab.sid { Divider(); OrganizeMenu(model: model, ids: [sid]) }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Session options")
                    }
                    if let pane {
                        Button { model.closePane(pane) } label: { Image(systemName: "xmark").font(.caption) }
                            .buttonStyle(.borderless).help("Close this pane. The session stays open.").accessibilityLabel("Close pane")
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6).background(Color(nsColor: .windowBackgroundColor))
                Divider()
            }
            if model.isFull(tab) {
                HStack {
                    Label("\(tab.account) has reached its limit.", systemImage: "exclamationmark.circle.fill")
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(Color.red.opacity(0.12))
            }
            if let n = tab.queued {
                notice("Switches to \(n) when Claude finishes this step.", "clock", "Cancel") { tab.queued = nil }
            }
            if let n = tab.signingIn {
                notice("Follow the sign-in steps below and approve \(n) in your browser. The account shown here updates after Claude’s next reply.",
                       "person.badge.key", "Dismiss") { tab.signingIn = nil }
            }
            Group {
                if let chat = tab.chat { ChatView(tab: tab, chat: chat, model: model, focused: focused) }
                else {
                    TerminalHost(view: tab.view, focused: focused)
                        .padding(.leading, 8).padding(.top, 6)
                        .background(Color(nsColor: ClaudeTerminal.background(dark: scheme == .dark)))
                }
            }
                .overlay { if tab.phase == .switching { ProgressView("Restarting Claude…").padding(24).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 8)) } }
            if tab.phase == .paused, tab.chat == nil {
                notice("This session was open last time.", "clock.arrow.circlepath", "Close", close) {
                    Button("Reopen as \(tab.account)") { Task { await model.reopen(tab) } }.buttonStyle(.borderedProminent)
                }
            }
            if case .ended(let code) = tab.phase, tab.chat == nil || tab.chat?.problem != nil {
                HStack {
                    Text(tab.kind == .install ? "The install did not finish." : tab.kind == .signIn ? "Sign-in did not finish." : code == 0 ? "This session has ended." : "This session stopped.")
                    Spacer()
                    if tab.kind == .install { Button("Try Again") { tab.start(["install", tab.tool?.id ?? ""], fresh: true) } }
                    else if tab.kind == .signIn { Button("Try Again") { tab.start(["add", tab.account] + (tab.tool.map { [$0.id] } ?? []), fresh: true) } }
                    else { Button("Reopen") { Task { await model.reopen(tab) } } }
                    Button("Close", action: close)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .background { PaneMark(tab: tab.id) }
        .overlay(alignment: .top) { if pane != nil && focused { Rectangle().fill(Color.accentColor).frame(height: 2) } }
        .confirmationDialog("Claude is still working", isPresented: .init(
            get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { n in
            Button("Switch When Finished") { tab.queued = n }
            Button("Switch Now") { change(n) }
        } message: { n in
            Text("Switching to \(n) restarts Claude, which stops its current step and any background tasks. The conversation is kept.")
        }
    }
    private func notice(_ text: String, _ icon: String, _ button: String, _ action: @escaping () -> Void,
                        @ViewBuilder more: () -> some View = { EmptyView() }) -> some View {
        HStack {
            Label(text, systemImage: icon).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(button, action: action)
            more()
        }
        .padding(.horizontal, 12).padding(.vertical, 8).background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ContentView: View {
    @Bindable var model: Model
    @State private var adding = false
    @State private var removing: String?
    @State private var bringing: Session?
    @State private var typed = ""

    private func requestOpen(_ s: Session, _ name: String? = nil) {
        if model.openTab(s.id) == nil, let r = model.process(s.id), !r.inClaudeApp, r.status == "busy" { bringing = s }
        else { Task { await model.open(s, as: name) } }
    }
    private var title: String {
        switch model.place {
        case .tab: model.tab?.title ?? ""
        case .account(let a): a
        case .pinned: "Pinned"
        case .archived: "Archived"
        case .folder(let id): model.library.folders.first { $0.id == id }?.name ?? "Folder"
        case .category(let id): model.library.categories.first { $0.id == id }?.name ?? "Category"
        default: "Overview"
        }
    }

    var body: some View { withDialogs(withNaming(window)) }

    private var window: some View {
        NavigationSplitView {
            Sidebar(model: model, adding: $adding, removing: $removing) { requestOpen($0) }.navigationSplitViewColumnWidth(min: 200, ideal: 270, max: 380)
        } detail: {
            Group {
                if model.tab != nil { SplitArea(model: model) }
                else if !model.loaded { ProgressView() }
                else if model.accounts.isEmpty {
                    ContentUnavailableView {
                        Label("Add your first account", systemImage: "person.crop.circle.badge.plus")
                    } description: { Text("Then open any of your \(model.sessions.count) sessions with it.") } actions: {
                        Button("Add Account") { adding = true }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                else if model.place == .overview || model.place == nil { Overview(model: model) { requestOpen($0) } }
                else { SessionList(model: model, open: requestOpen).id(model.place) }
            }
            .navigationTitle(title)
            .toolbar {
                if model.tab != nil {
                    Menu {
                        Button("Add Pane") { model.split() }.disabled(model.panes.count >= Model.maxPanes)
                        Picker("Arrangement", selection: $model.arrangement) {
                            ForEach(Arrangement.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: { Label("Split View", systemImage: model.arrangement.icon) } primaryAction: { model.split() }
                        .help("Show another session beside this one")
                }
                Menu {
                    Button("In a Folder…") { model.newSessionInFolder() }
                    Section("As") { ForEach(model.accounts, id: \.self) { a in Button(a) { model.newSession(as: a) } } }
                } label: { Label("New Session", systemImage: "square.and.pencil") } primaryAction: { model.newSession() }
                    .disabled(model.account == nil).help("Start a new session as \(model.account ?? "")")
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }
    private func withNaming(_ v: some View) -> some View {
        v.onChange(of: model.naming) { if let n = model.naming { typed = model.currentName(n) } }
        .alert(model.naming?.title ?? "", isPresented: .init(get: { model.naming != nil }, set: { if !$0 { model.naming = nil } }), presenting: model.naming) { n in
            TextField("Name", text: $typed)
            Button("Save") { model.finish(n, as: typed) }
            Button("Cancel", role: .cancel) {}
        } message: { n in
            if case .session = n { Text("The name is only used in this app. Leave it empty to use the original title.") }
        }
    }
    private func withDialogs(_ v: some View) -> some View {
        v.sheet(isPresented: $adding) { AddAccount(model: model) }
        .onChange(of: model.addingAfterInstall) { if model.addingAfterInstall { model.addingAfterInstall = false; adding = true } }
        .confirmationDialog("Remove “\(removing ?? "")”?", isPresented: .init(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { name in
            Button("Remove", role: .destructive) { Task { await model.forget(name) } }
        } message: { name in
            Text(model.tool(name).map { "It disappears from this list. \($0.title) keeps its own sign-in and history on this Mac." }
                 ?? "This deletes its saved token from this Mac. Your sessions are kept.")
        }
        .confirmationDialog(model.closing?.tool == nil ? "Claude is still working" : "Close this session?", isPresented: .init(
            get: { model.closing != nil }, set: { if !$0 { model.closing = nil } }), presenting: model.closing) { t in
            Button("Stop and Close", role: .destructive) { Task { await model.close(t) } }
        } message: { _ in Text("Anything it is doing right now will stop. The conversation is kept, so you can reopen it later.") }
        .confirmationDialog("Bring this session here?", isPresented: .init(
            get: { bringing != nil }, set: { if !$0 { bringing = nil } }), presenting: bringing) { s in
            Button("Bring Here as \(model.account ?? "")") { Task { await model.open(s) } }
        } message: { _ in
            Text("Claude is working on it in Terminal. That copy closes, which stops its current step and any background tasks, and Claude carries on here.")
        }
        .alert("Something went wrong", isPresented: .init(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }
}

/// The sessions of an account, folder or category.
struct SessionList: View {
    let model: Model
    let open: (Session, String?) -> Void
    @State private var search = ""
    @State private var selection: Set<String> = []
    @AppStorage("grouped") private var grouped = false

    var body: some View {
        let everything = model.sessions(in: model.place)
        let shown = search.isEmpty ? everything : everything.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.folder.localizedCaseInsensitiveContains(search)
        }
        VStack(spacing: 0) {
            if case .account(let name) = model.place {
                if let t = model.tool(name), !t.usage {
                    Text("\(t.title) doesn’t share its limits with other apps." + (t.id == "antigravity" || t.id == "freebuff" ? " Use New Session to start, or its own history to go back." : ""))
                        .font(.callout).foregroundStyle(.secondary).padding(14)
                } else { UsageView(model: model, name: name) }
                Divider()
            }
            List(selection: $selection) {
                if grouped {
                    let groups = Dictionary(grouping: shown, by: \.folder)
                    ForEach(groups.keys.sorted { groups[$0]![0].updated > groups[$1]![0].updated }, id: \.self) { k in Section(k) { ForEach(groups[k]!) { row($0) } } }
                } else if case .account = model.place, shown.contains(where: { model.library.pinned.contains($0.id) }) {
                    Section("Pinned") { ForEach(shown.filter { model.library.pinned.contains($0.id) }) { row($0) } }
                    Section("Recent") { ForEach(shown.filter { !model.library.pinned.contains($0.id) }) { row($0) } }
                } else { ForEach(shown) { row($0) } }
            }
            .contextMenu(forSelectionType: String.self) { ids in menu(ids) } primaryAction: { ids in
                if ids.count == 1, let s = model.session(ids.first) { open(s, nil) }
            }
            .overlay { if shown.isEmpty { empty } }
            .searchable(text: $search, prompt: "Search sessions")
        }
        .navigationSubtitle("\(everything.count) session\(everything.count == 1 ? "" : "s")")
        .toolbar { Toggle(isOn: $grouped) { Label("Group by Project", systemImage: "list.bullet.indent") }.help("Group sessions by the project folder they work in") }
    }

    @ViewBuilder private var empty: some View {
        if !search.isEmpty { ContentUnavailableView("No sessions found", systemImage: "magnifyingglass") }
        else {
            switch model.place {
            case .folder, .category, .pinned: ContentUnavailableView("Nothing here yet", systemImage: "tray", description: Text("Right-click any session to add it."))
            case .archived: ContentUnavailableView("Nothing archived", systemImage: "archivebox")
            default: ContentUnavailableView("No sessions yet", systemImage: "bubble.left")
            }
        }
    }
    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        if ids.count == 1, let s = model.session(ids.first) {
            Button("Open") { open(s, nil) }
            if s.account == nil, model.openTab(s.id) == nil {
                Menu("Open As") { ForEach(model.accounts.filter { model.tool($0) == nil }, id: \.self) { a in Button(a) { open(s, a) } } }
            }
            Button("Open in Terminal") { model.inTerminal(s) }.disabled(model.process(s.id) != nil)
            Divider()
        }
        if !ids.isEmpty { OrganizeMenu(model: model, ids: ids) }
    }
    private func row(_ s: Session) -> some View {
        SessionRow(session: s, running: model.process(s.id), here: model.openTab(s.id) != nil, moving: model.moving.contains(s.id),
                   pinned: model.library.pinned.contains(s.id), categories: model.library.categories(of: s.id),
                   open: { open(s, nil) }, menu: { AnyView(menu([s.id])) })
    }
}

/// Only drawn again when something it shows has changed.
struct SessionRow: View {
    let session: Session
    let running: Running?
    let here, moving, pinned: Bool
    let categories: [Library.Category]
    let open: () -> Void
    let menu: () -> AnyView

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(session.title).lineLimit(1)
                    if pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                }
                HStack(spacing: 6) {
                    Text(session.folder).lineLimit(1).truncationMode(.middle)
                    ForEach(categories) { c in
                        HStack(spacing: 3) { Circle().fill(c.tint).frame(width: 6, height: 6); Text(c.name).lineLimit(1) }
                    }
                    if let r = running {
                        Text("·")
                        Text(here ? "Open here as \(r.account ?? "")" : r.inClaudeApp ? "Open in the Claude app"
                             : "Open in Terminal" + (r.account.map { " as \($0)" } ?? ""))
                            .foregroundStyle(r.limited ? Color.red : r.status == "busy" ? Color.orange : Color.green)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(session.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
            if moving { ProgressView().controlSize(.small) }
            Button(here ? "Show" : running.map { !$0.inClaudeApp } == true ? "Bring Here" : "Open", action: open)
                .controlSize(.small).disabled(moving).accessibilityLabel("Open \(session.title)")
            Menu { menu() } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(session.title)")
        }
        .padding(.vertical, 5)
    }
}

struct AddAccount: View {
    let model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var pick = ""
    @State private var existing = false

    private var tool: Tool? { model.tools.first { $0.id == pick } }
    private var validName: Bool { name.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil }
    private var taken: Bool { model.accounts.contains(name) && model.providers[name] != tool?.id }
    private var ready: Bool { validName && !taken && tool?.installed != false && tool?.full != true }
    private var problem: Bool { !name.isEmpty && (!validName || taken) }
    private var hint: String {
        if !name.isEmpty && !validName { return "Use letters, numbers, - or _." }
        if taken { return "That name is already in use." }
        if model.accounts.contains(name) { return "This replaces the saved sign-in for “\(name)”." }
        guard let tool else { return "Your browser opens so you can approve the account. It’s then saved in your Mac’s Keychain." }
        if existing { return "This uses the sign-in and history \(tool.title) already has on this Mac." }
        return "\(tool.title) handles the sign-in itself and keeps it on this Mac."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Account").font(.title2.bold())
            Picker("Tool", selection: $pick) {
                Text("Claude Code").tag("")
                ForEach(model.tools) { Text($0.title).tag($0.id) }
            }
            .onChange(of: pick) { existing = false }
            if let tool, tool.full {
                Text(tool.note ?? "Only one account is possible.").foregroundStyle(.secondary)
            } else if let tool, !tool.installed {
                Text("\(tool.title) isn’t installed yet. This installs it:").foregroundStyle(.secondary)
                Text(tool.install).font(.callout.monospaced()).textSelection(.enabled)
            } else {
                TextField("Name", text: $name, prompt: Text("Name, like work or personal")).textFieldStyle(.roundedBorder)
                if tool?.existing == true { Toggle("Use my existing sign-in", isOn: $existing) }
                Text(hint).font(.callout).foregroundStyle(problem ? Color.red : Color.secondary)
                if let note = tool?.note { Text(note).font(.callout).foregroundStyle(.secondary) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let tool, !tool.installed {
                    Button("Install") { model.install(tool); dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(existing ? "Add" : "Sign In…") { model.signIn(name, tool: tool, existing: existing); dismiss() }
                        .keyboardShortcut(.defaultAction).disabled(!ready)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 420)
    }
}
