import SwiftUI
import AppKit

struct LimitView: View {
    let title: String
    let limit: Limit?
    private var active: Limit? { limit.flatMap { $0.expired ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Text(active.map { "\(Int($0.percent.rounded()))% used" } ?? "—")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: min(active?.percent ?? 0, 100), total: 100).tint(active?.tint ?? .accentColor)
            Group {
                if let active { Text("Resets \(active.resetDate, format: .dateTime.weekday(.abbreviated).hour().minute())") }
                else { Text(limit == nil ? "Not checked yet" : "Has reset since the last check") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct UsageView: View {
    var canCheck = true
    let usage: Usage?
    let checking: Bool
    let check: () -> Void

    private var activity: String {
        guard let usage, usage.recent > 0 else { return "No sessions recorded yet" }
        return "\(usage.recent) session\(usage.recent == 1 ? "" : "s") used in the past 7 days"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 28) {
                LimitView(title: "5-hour limit", limit: usage?.five_hour)
                LimitView(title: "Weekly limit", limit: usage?.seven_day)
            }
            HStack(spacing: 6) {
                Text(activity)
                if let t = usage?.checked {
                    Text("·")
                    Text("Limits updated \(Date(timeIntervalSince1970: t), format: .relative(presentation: .named))")
                }
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                if canCheck { Button("Check Now", action: check).controlSize(.small).disabled(checking)
                    .help("Sends one tiny message. It uses a little of this account’s limit and can start its 5-hour window.") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}

struct Percent: View {
    let usage: Usage?
    var body: some View {
        if let l = usage?.five_hour, !l.expired {
            Text("\(Int(l.percent.rounded()))%").font(.caption.monospacedDigit())
                .foregroundStyle(l.percent >= 90 ? Color.red : Color.secondary)
                .help("5-hour limit used").accessibilityLabel("\(Int(l.percent.rounded())) percent of 5-hour limit used")
        }
    }
}

struct TabRow: View {
    @ObservedObject var tab: Tab
    let close: () -> Void
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch tab.phase {
                case .switching: ProgressView().controlSize(.mini)
                case .ended, .paused: Image(systemName: "circle").foregroundStyle(.secondary)
                case .running:
                    if tab.limited { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red) }
                    else if tab.status == "busy" { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "circle.fill").foregroundStyle(tab.status == "idle" ? Color.green : Color.orange) }
                }
            }
            .font(.system(size: 9)).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title).lineLimit(1)
                Text(tab.queued.map { "\(tab.account) → \($0)" } ?? tab.account + (tab.tool.map { " · \($0.title)" } ?? "")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark").font(.caption) }
                .buttonStyle(.borderless).opacity(hovering ? 1 : 0).accessibilityLabel("Close \(tab.title)")
        }
        .onHover { hovering = $0 }
    }
}

struct TerminalPane: View {
    @ObservedObject var tab: Tab
    @ObservedObject var model: Model
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var asking: String?
    private var others: [String] { model.accounts.filter { $0 != tab.account && model.tool($0) == nil } }

    private func short(_ name: String) -> String {
        guard let l = model.usage[name]?.five_hour, !l.expired else { return name }
        return "\(name) (\(Int(l.percent.rounded()))% used)"
    }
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
            if tab.kind == .session {
                HStack(spacing: 10) {
                    Text(shortFolder(tab.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let u = model.usage[tab.account] {
                        if let l = u.five_hour, !l.expired { meter("5h", l) }
                        if let l = u.seven_day, !l.expired { meter("Week", l) }
                    }
                    if let tool = tab.tool {
                        Label("\(tab.account) · \(tool.title)", systemImage: "person.crop.circle").font(.caption)
                    } else { Menu {
                        Section("Switch to") {
                            ForEach(others, id: \.self) { n in Button(short(n)) { choose(n) } }
                        }
                        Section("Switch without restarting") {
                            ForEach(others, id: \.self) { n in Button("\(n), using the browser…") { changeLive(n) } }
                        }
                        .disabled(!tab.isRunning || tab.status == "busy")
                    } label: { Label(tab.account, systemImage: "person.crop.circle") }
                        .fixedSize().controlSize(.small).disabled(others.isEmpty || tab.phase == .switching)
                        .help("Switch this session to another account")
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6).background(.bar)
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
            TerminalHost(view: tab.view)
                .padding(.leading, 8).padding(.top, 6)
                .background(Color(nsColor: ClaudeTerminal.background(dark: scheme == .dark)))
                .overlay { if tab.phase == .switching { ProgressView("Switching account…").padding(24).background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
            if tab.phase == .paused {
                notice("This session was open last time.", "clock.arrow.circlepath", "Close", close) {
                    Button("Reopen as \(tab.account)") { Task { await model.reopen(tab) } }.buttonStyle(.borderedProminent)
                }
            }
            if case .ended(let code) = tab.phase {
                HStack {
                    Text(tab.kind == .install ? "The install did not finish." : tab.kind == .signIn ? "Sign-in did not finish." : code == 0 ? "This session has ended." : "This session stopped.")
                    Spacer()
                    if tab.kind == .install { Button("Try Again") { tab.start(["install", tab.tool?.id ?? ""], fresh: true) } }
                    else if tab.kind == .signIn { Button("Try Again") { tab.start(["add", tab.account] + (tab.tool.map { [$0.id] } ?? []), fresh: true) } }
                    else { Button("Reopen") { Task { await model.reopen(tab) } } }
                    Button("Close", action: close)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(.bar)
            }
        }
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
        .padding(.horizontal, 12).padding(.vertical, 8).background(.bar)
    }
    private func meter(_ name: String, _ l: Limit) -> some View {
        Text("\(name) \(Int(l.percent.rounded()))%").font(.caption.monospacedDigit())
            .foregroundStyle(l.percent >= 90 ? Color.red : Color.secondary)
            .help("Resets \(l.resetDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
    }
}

struct ContentView: View {
    @ObservedObject var model: Model
    @State private var search = ""
    @State private var selection: String?
    @State private var adding = false
    @State private var removing: String?
    @State private var bringing: Session?

    private var shown: [Session] {
        search.isEmpty ? model.listed : model.listed.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.folder.localizedCaseInsensitiveContains(search)
        }
    }
    private func requestOpen(_ s: Session) {
        if model.openTab(s.id) == nil, let r = model.process(s.id), !r.inClaudeApp, r.status == "busy" { bringing = s }
        else { Task { await model.open(s) } }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.place) {
                Section("Accounts") {
                    ForEach(model.accounts, id: \.self) { name in
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(name)
                                    if let t = model.tool(name) { Text(t.title).font(.caption).foregroundStyle(.secondary) }
                                }
                            } icon: { Image(systemName: "person.crop.circle") }
                            Spacer(); Percent(usage: model.usage[name])
                        }
                            .tag(Place.account(name))
                            .contextMenu { Button("Remove…", role: .destructive) { removing = name } }
                    }
                }
                if !model.tabs.isEmpty {
                    Section("Open") {
                        ForEach(model.tabs) { t in TabRow(tab: t) { model.requestClose(t) }.tag(Place.tab(t.id)) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { adding = true } label: {
                    Label("Add Account", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless).padding(12)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 320)
        } detail: {
            Group {
                if let t = model.tab {
                    TerminalPane(tab: t, model: model) { model.requestClose(t) }.id(t.id)
                        .navigationTitle(t.title).navigationSubtitle("")
                } else {
                    home.navigationTitle(model.account ?? "Roster")
                        .navigationSubtitle(model.account == nil ? "" : "\(model.listed.count) \(model.tool(model.account) == nil ? "shared " : "")sessions")
                }
            }
            .toolbar {
                Button { model.newSession() } label: { Label("New Session", systemImage: "square.and.pencil") }
                    .disabled(model.account == nil).help("Start a new session as \(model.account ?? "")")
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .sheet(isPresented: $adding) { AddAccount(model: model) }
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

    @ViewBuilder private var home: some View {
        if !model.loaded {
            ProgressView()
        } else if model.accounts.isEmpty {
            ContentUnavailableView {
                Label("Add your first account", systemImage: "person.crop.circle.badge.plus")
            } description: { Text("Then open any of your \(model.sessions.count) sessions with it.") } actions: {
                Button("Add Account") { adding = true }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        } else {
            VStack(spacing: 0) {
                if let name = model.account, let t = model.tool(name), !t.usage {
                    Text("\(t.title) doesn’t share its limits with other apps." + (t.id == "antigravity" || t.id == "freebuff" ? " Use New Session to start, or its own history to go back." : ""))
                        .font(.callout).foregroundStyle(.secondary).padding(14)
                    Divider()
                } else if let name = model.account {
                    UsageView(canCheck: model.tool(name) == nil, usage: model.usage[name], checking: model.checking.contains(name)) { Task { await model.check(name) } }
                    Divider()
                }
                List(shown, selection: $selection) { s in row(s) }
                    .contextMenu(forSelectionType: String.self) { ids in
                        if let s = shown.first(where: { ids.contains($0.id) }) {
                            Button("Open") { requestOpen(s) }
                            Button("Open in Terminal") { model.inTerminal(s) }.disabled(model.process(s.id) != nil)
                        }
                    } primaryAction: { ids in
                        if let s = shown.first(where: { ids.contains($0.id) }) { requestOpen(s) }
                    }
                    .overlay { if shown.isEmpty { ContentUnavailableView(search.isEmpty ? "No sessions yet" : "No sessions found", systemImage: search.isEmpty ? "bubble.left" : "magnifyingglass") } }
                    .searchable(text: $search, prompt: "Search sessions")
            }
        }
    }

    private func row(_ s: Session) -> some View {
        let r = model.process(s.id), here = model.openTab(s.id) != nil
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title).lineLimit(1)
                HStack(spacing: 6) {
                    Text(s.folder).lineLimit(1).truncationMode(.middle)
                    if let r {
                        Text("·")
                        Text(here ? "Open here as \(r.account ?? "")" : r.inClaudeApp ? "Open in the Claude app"
                             : "Open in Terminal" + (r.account.map { " as \($0)" } ?? ""))
                            .foregroundStyle(r.limited ? Color.red : r.status == "busy" ? Color.orange : Color.green)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(s.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
            if model.moving.contains(s.id) { ProgressView().controlSize(.small) }
            Button(here ? "Show" : r.map { !$0.inClaudeApp } == true ? "Bring Here" : "Open") { requestOpen(s) }
                .controlSize(.small).disabled(model.moving.contains(s.id)).accessibilityLabel("Open \(s.title)")
        }
        .padding(.vertical, 5)
    }
}

struct AddAccount: View {
    @ObservedObject var model: Model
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
