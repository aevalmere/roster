import SwiftUI
import AppKit
import UserNotifications

struct Session: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    let cwd: String
    let updated: Double
    var created: Double?
    /// Set for tools whose sessions belong to one account. Claude sessions are shared.
    var account: String?
    var date: Date { Date(timeIntervalSince1970: updated) }
    var folder: String { shortFolder(cwd) }
}
func shortFolder(_ cwd: String) -> String {
    cwd.contains("/scratch-workspaces/") || Scratch.contains(cwd) ? "No folder" : (cwd as NSString).abbreviatingWithTildeInPath
}
struct Limit: Codable, Hashable {
    let percent, resets: Double
    var resetDate: Date { Date(timeIntervalSince1970: resets) }
    var expired: Bool { resetDate <= .now }
    var tint: Color { percent >= 90 ? .red : percent >= 70 ? .orange : .accentColor }
    var text: String { "\(Int(percent.rounded()))%" }
}
struct Usage: Codable, Hashable {
    var five_hour, seven_day, fable: Limit?
    var checked, lastUsed: Double?
    var recent: Int
}
struct Running: Codable, Hashable {
    let pid: Int32
    let id: String?
    let status, cwd, title: String
    let account: String?
    let inClaudeApp, saved, limited: Bool
}
/// A coding tool other than Claude Code.
struct Tool: Codable, Hashable, Identifiable {
    let id, title, install: String
    let note: String?
    let installed, full, usage, existing: Bool
}
struct Live: Codable { var running: [Running]; var usage: [String: Usage] }
struct Snapshot: Codable { var accounts: [String]; var sessions: [Session]; var usage: [String: Usage]; var running: [Running]; var tools: [Tool]; var providers: [String: String] }
struct Failure: LocalizedError { let text: String; var errorDescription: String? { text } }

enum Backend {
    static let home = NSHomeDirectory()
    static let state = home + "/.local/share/roster"
    static let tool = Bundle.main.path(forResource: "roster", ofType: nil) ?? home + "/.local/bin/roster"

    @discardableResult static func run(_ args: [String]) throws -> Data {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure(text: msg.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return data
    }
    static func background(_ args: [String]) async throws -> Data { try await Task.detached { try run(args) }.value }

    /// Opens a Terminal window running the tool. The launch file deletes itself and holds no token.
    static func terminal(_ args: [String]) throws {
        let quoted = ([tool] + args).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString).command")
        try "#!/bin/zsh\nrm -f -- \"$0\"\nclear\nexec \(quoted.joined(separator: " "))\n"
            .write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        let app = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Tells you when Claude needs you while you are in another app.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let key = "notify"
    var onOpen: ((UUID) -> Void)?
    private var asked = false
    private var available: Bool { Bundle.main.bundleIdentifier != nil }

    func prepare() {
        guard available, !asked else { return }
        asked = true
        let c = UNUserNotificationCenter.current(); c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    func post(_ t: Tab, _ text: String) {
        guard available, !NSApp.isActive, UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true else { return }
        let c = UNMutableNotificationContent()
        c.title = t.title; c.body = text; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: t.id.uuidString, content: c, trigger: nil))
    }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard let id = UUID(uuidString: r.notification.request.identifier) else { return }
        await MainActor.run { NSApp.activate(); onOpen?(id) }
    }
}

struct SavedTab: Codable { let sid: String?; let account, title, cwd: String; var pane: Int?; var terminal: Bool?; var choice: Choice? }

/// What the main area shows.
enum Place: Hashable { case overview, pinned, archived, account(String), folder(UUID), category(UUID), tab(UUID) }

/// One part of the split view. It is empty until you pick a session for it.
struct Pane: Identifiable, Hashable { let id = UUID(); var tab: UUID? }
enum Arrangement: String, CaseIterable, Identifiable {
    case columns = "Side by Side", rows = "Stacked", grid = "Grid"
    var id: Self { self }
    var icon: String { switch self { case .columns: "rectangle.split.2x1"; case .rows: "rectangle.split.1x2"; case .grid: "rectangle.split.2x2" } }
}

@MainActor @Observable final class Model {
    static let carryOn = "Continue from where you left off."
    var accounts: [String] = []
    /// Every session, with your own names for them.
    private(set) var sessions: [Session] = []
    @ObservationIgnored private var found: [Session] = [] { didSet { nameSessions() } }
    @ObservationIgnored private var byID: [String: Session] = [:]
    var library = Library.load() { didSet { if library != oldValue { library.save(); if library.names != oldValue.names { nameSessions() } } } }
    var naming: Naming?
    var usage: [String: Usage] = [:]
    private(set) var running: [Running] = [] { didSet { runningByID = Dictionary(running.compactMap { r in r.id.map { ($0, r) } }) { a, _ in a } } }
    private(set) var runningByID: [String: Running] = [:]
    var tools: [Tool] = []
    var providers: [String: String] = [:]
    var checking: Set<String> = []
    var moving: Set<String> = []
    var tabs: [Tab] = []
    var error: String?
    var loaded = false
    var place: Place? { didSet { if place != oldValue { moved() } } }
    /// The account that opens Claude sessions.
    var account: String? { didSet { if let account { UserDefaults.standard.set(account, forKey: "account") } } }
    static let maxPanes = 4
    private(set) var panes: [Pane] = []
    /// The pane you are typing in.
    private(set) var focus: UUID?
    var arrangement = Arrangement(rawValue: UserDefaults.standard.string(forKey: "arrangement") ?? "") ?? .columns {
        didSet { UserDefaults.standard.set(arrangement.rawValue, forKey: "arrangement") }
    }
    var closing: Tab?
    var addingAfterInstall = false
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var changed: Set<Change> = []
    @ObservationIgnored private var lastLive = Date.distantPast
    @ObservationIgnored private var lastRefresh = Date.distantPast
    private enum Change { case status, usage, sessions }

    var tab: Tab? { if case .tab(let id) = place { return tabs.first { $0.id == id } } else { return nil } }

    /// The tool an account belongs to; nil for Claude Code.
    func tool(_ name: String?) -> Tool? { name.flatMap { providers[$0] }.flatMap { id in tools.first { $0.id == id } } }
    /// The sessions that belong in a place, newest first. Archived ones only show up in the archive.
    func sessions(in place: Place?) -> [Session] {
        if place == .archived { return sessions.filter { library.archived.contains($0.id) } }
        let owner: String?? = if case .account(let a) = place { .some(tool(a) == nil ? nil : a) } else { .none }
        return sessions.filter { s in
            guard !library.archived.contains(s.id) else { return false }
            switch place {
            case .account: return s.account == owner!
            case .pinned: return library.pinned.contains(s.id)
            case .folder(let f): return library.filed[s.id] == f
            case .category(let c): return library.tagged[s.id]?.contains(c) == true
            default: return true
            }
        }
    }
    func session(_ sid: String?) -> Session? { sid.flatMap { byID[$0] } }
    private func nameSessions() {
        let list = found.map { s in
            guard let n = library.names[s.id] else { return s }
            var s = s; s.title = n; return s
        }
        byID = Dictionary(list.map { ($0.id, $0) }) { a, _ in a }
        if sessions != list { sessions = list }
        for t in tabs { if let sid = t.sid, let n = library.names[sid] ?? byID[sid]?.title, t.title != n { t.title = n } }
    }

    // MARK: Naming and sorting sessions

    func currentName(_ n: Naming) -> String {
        switch n {
        case .folder(let id): library.folders.first { $0.id == id }?.name ?? ""
        case .section(let id): library.sections.first { $0.id == id }?.name ?? ""
        case .category(let id): library.categories.first { $0.id == id }?.name ?? ""
        case .session(let id): session(id)?.title ?? tabs.first { $0.sid == id }?.title ?? ""
        default: ""
        }
    }
    func finish(_ n: Naming, as typed: String) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .session(let id) = n { library.rename(id, name); return }
        guard !name.isEmpty else { return }
        var l = library
        switch n {
        case .newFolder(let section, let ids): let f = Library.Folder(name: name, section: section); l.folders.append(f); l.file(ids, in: f.id)
        case .newSection: l.sections.append(.init(name: name))
        case .newCategory(let ids): let c = Library.Category(name: name, color: l.categories.count); l.categories.append(c); if !ids.isEmpty { l.toggle(c.id, on: ids) }
        case .folder(let id): if let i = l.folders.firstIndex(where: { $0.id == id }) { l.folders[i].name = name }
        case .section(let id): if let i = l.sections.firstIndex(where: { $0.id == id }) { l.sections[i].name = name }
        case .category(let id): if let i = l.categories.firstIndex(where: { $0.id == id }) { l.categories[i].name = name }
        case .session: break
        }
        library = l
    }
    func removeFolder(_ id: UUID) { library.removeFolder(id); if place == .folder(id) { place = .overview } }
    func removeCategory(_ id: UUID) { library.removeCategory(id); if place == .category(id) { place = .overview } }

    // MARK: Split view

    /// Keeps the panes in step with what you pick in the sidebar.
    private func moved() {
        if case .account(let a) = place { account = a }
        guard case .tab(let id) = place else { return }
        if let p = panes.first(where: { $0.tab == id }) { focus = p.id }
        else if let i = panes.firstIndex(where: { $0.id == focus }) { panes[i].tab = id }
        else { let p = Pane(tab: id); panes = [p]; focus = p.id }
        save()
    }
    func tab(in p: Pane) -> Tab? { p.tab.flatMap { id in tabs.first { $0.id == id } } }
    func focus(_ p: Pane) { focus = p.id; if let t = p.tab { place = .tab(t) } }
    /// Adds a pane beside the current one: with this session, or empty so you can pick.
    func split(_ t: Tab? = nil) {
        if let t, panes.contains(where: { $0.tab == t.id }) { place = .tab(t.id); return }
        guard !panes.isEmpty, panes.count < Self.maxPanes else { if let t { place = .tab(t.id) }; return }
        let p = Pane(tab: t?.id)
        panes.insert(p, at: (panes.firstIndex { $0.id == focus } ?? panes.count - 1) + 1); focus = p.id
        if let t { place = .tab(t.id) } else if tab == nil, let first = panes.first(where: { $0.tab != nil })?.tab { place = .tab(first); focus = p.id }
        save()
    }
    /// Takes a pane away. Its session stays open in the sidebar.
    func closePane(_ p: Pane) {
        guard let i = panes.firstIndex(where: { $0.id == p.id }) else { return }
        panes.remove(at: i)
        if focus == p.id || tab == nil { settle(near: i) }
        save()
    }
    private func settle(near i: Int) {
        let next = panes.isEmpty ? nil : panes[min(i, panes.count - 1)]
        if let p = next?.tab != nil ? next : panes.first(where: { $0.tab != nil }) { focus(p) }
        else { panes = []; focus = nil; place = .overview }
    }
    func stepPane(_ by: Int) {
        guard panes.count > 1, let i = panes.firstIndex(where: { $0.id == focus }) else { return }
        focus(panes[(i + by + panes.count) % panes.count])
    }

    // MARK: Keeping up to date

    func refresh(quiet: Bool = false) async {
        do {
            changed.remove(.sessions); lastRefresh = .now; lastLive = .now
            let s = try await Task.detached { try JSONDecoder().decode(Snapshot.self, from: Backend.run(["json"])) }.value
            if accounts != s.accounts { accounts = s.accounts }
            if found != s.sessions { found = s.sessions }
            if tools != s.tools { tools = s.tools }
            if providers != s.providers { providers = s.providers }
            for t in tabs where t.tool != nil && t.kind == .session { identify(t) }
            apply(Live(running: s.running, usage: s.usage))
            if account == nil || !accounts.contains(account!) {
                let saved = UserDefaults.standard.string(forKey: "account") ?? ""
                account = accounts.contains(saved) ? saved : accounts.first
            }
            if place == nil { place = .overview }
            if case .account(let a) = place, !accounts.contains(a) { place = .overview }
            if !restored { restored = true; restore() }
        } catch { if !quiet { self.error = error.localizedDescription } }
        if !loaded { loaded = true }
    }
    func live() async {
        guard !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        changed.subtract([.status, .usage]); lastLive = .now
        if let l = try? await Task.detached(operation: { try JSONDecoder().decode(Live.self, from: Backend.run(["live"])) }).value { apply(l) }
    }
    private func apply(_ l: Live) {
        if usage != l.usage { usage = l.usage }
        if running != l.running { running = l.running }
        for t in tabs where t.isRunning && t.kind == .session && t.tool == nil {
            guard let r = l.running.first(where: { $0.pid == t.pid }) else { continue }
            if t.sid != r.id { t.sid = r.id }
            fileNew(t)
            if t.chat == nil { follow(t, r) }  // A chat already told us.
            let name = r.id.flatMap { library.names[$0] } ?? session(r.id)?.title ?? (t.chat == nil ? r.title : t.chat?.firstPrompt ?? t.title)
            if t.title != name { t.title = name }
        }
        save()
    }
    /// Other tools do not say which session is open, so match the one that began in this folder.
    private func identify(_ t: Tab) {
        if t.sid == nil {
            let taken = Set(tabs.compactMap(\.sid)), cwd = URL(fileURLWithPath: t.cwd).resolvingSymlinksInPath().path
            t.sid = sessions.filter {
                $0.account == t.account && !taken.contains($0.id) && ($0.created ?? 0) >= t.started.timeIntervalSince1970 - 2
                    && URL(fileURLWithPath: $0.cwd).resolvingSymlinksInPath().path == cwd
            }.min { ($0.created ?? 0) < ($1.created ?? 0) }?.id
        }
        fileNew(t)
        if let s = session(t.sid), t.title != s.title { t.title = s.title }
    }
    /// A session started from inside a folder goes into it as soon as it has an ID.
    private func fileNew(_ t: Tab) {
        guard let f = t.folder, let sid = t.sid else { return }
        t.folder = nil
        if library.folders.contains(where: { $0.id == f }) { library.file([sid], in: f) }
    }
    /// Before starting over without a conversation: the next one goes in the same folder.
    private func startOver(_ t: Tab) {
        if let sid = t.sid, let f = library.filed[sid] { library.file([sid], in: nil); t.folder = f }
        t.sid = nil
    }
    private func follow(_ t: Tab, _ r: Running) {
        if let a = r.account, t.account != a { t.account = a }  // Changed with /login.
        if t.signingIn != nil, t.signingIn == t.account { t.signingIn = nil }
        follow(t, status: r.status, limited: r.limited)
    }
    private func follow(_ t: Tab, status: String, limited: Bool) {
        let old = t.status
        if old != status { t.status = status }
        if limited && !t.limited { notifier.post(t, "\(t.account) has reached its limit.") }
        if t.limited != limited { t.limited = limited }
        if status == "busy" { if t.busySince == nil { t.busySince = .now } }
        else {
            if old != status, !limited {
                if status != "idle" { notifier.post(t, "Claude needs your answer.") }
                else if let b = t.busySince, Date.now.timeIntervalSince(b) > 10 { notifier.post(t, "Claude has finished.") }
            }
            t.busySince = nil
            if status == "idle", let q = t.queued { t.queued = nil; Task { await change(t, to: q) } }
        }
    }

    /// Connects a session to the rest of the app.
    private func connect(_ t: Tab) {
        t.onEnd = { [weak self] t, code in self?.ended(t, code) }
        guard let chat = t.chat else { return }
        chat.onChange = { [weak self, weak t, weak chat] in
            guard let self, let t, let chat, t.phase == .running else { return }
            self.follow(t, status: chat.status, limited: chat.limited)
            self.save()
        }
        chat.onID = { [weak self, weak t] id in
            guard let self, let t else { return }
            Chat.mark(id); t.sid = id; self.fileNew(t); self.save()
        }
        chat.onLimits = { [weak self, weak t] info in
            guard let self, let t, self.reported[t.account] != info else { return }
            self.reported[t.account] = info
            let account = t.account, sid = t.sid ?? "-"
            Task { _ = try? await Backend.background(["limits", account, sid, info]) }
        }
    }
    @ObservationIgnored private var reported: [String: String] = [:]
    /// Starts Claude in a tab, carrying on with its conversation when there is one.
    private func begin(_ t: Tab, _ sid: String?, carryOn: Bool = false) {
        if t.chat != nil {
            t.startChat(resume: sid, say: carryOn ? Self.carryOn : nil)
        } else if let sid { t.start(["resume", t.account, sid] + (carryOn ? [Self.carryOn] : []), fresh: true) }
        else { t.start(["new", t.account, t.cwd], fresh: true) }
    }
    /// Sends a message, starting the session first if it is not running.
    func say(_ t: Tab, _ text: String, _ files: [Attachment] = []) async {
        guard let chat = t.chat else { return }
        if !t.isRunning { await reopen(t) }
        guard t.isRunning else { chat.typed = text; chat.attached = files; return }
        chat.send(text, files)
        if t.title == "New session", let p = chat.waiting.last?.shown.split(separator: "\n").first { t.title = String(p.prefix(60)) }
    }
    /// The same session as a chat or as a terminal.
    func show(_ t: Tab, asChat: Bool) async {
        guard t.kind == .session, t.tool == nil, (t.chat != nil) != asChat, t.status == "idle", t.phase != .switching else { return }
        await live()
        let saved = t.sid.flatMap { sid in process(sid)?.saved == true || session(sid) != nil || t.chat?.isEmpty == false ? sid : nil }, ran = t.isRunning, before = t.phase
        t.phase = .switching
        guard await t.finish() else { t.phase = before; error = "The session did not stop, so the view was not changed."; return }
        t.useChat(asChat); connect(t)
        if ran || !asChat { begin(t, saved) } else { t.phase = .paused }
        save()
    }

    // MARK: Remembering open sessions

    private func save() {
        guard restored else { return }
        let list = tabs.compactMap { t in t.kind == .session && (t.sid != nil || t.tool != nil) ? SavedTab(sid: t.sid, account: t.account, title: t.title, cwd: t.cwd, pane: panes.count > 1 ? panes.firstIndex { $0.tab == t.id } : nil,
                                                                                                              terminal: t.tool == nil && t.chat == nil ? true : nil, choice: t.chat?.choice) : nil }
        let data = try? JSONEncoder().encode(list)
        if data != UserDefaults.standard.data(forKey: "tabs") { UserDefaults.standard.set(data, forKey: "tabs") }
    }
    private func restore() {
        notifier.onOpen = { [weak self] id in if self?.tabs.contains(where: { $0.id == id }) == true { self?.place = .tab(id) } }
        guard let d = UserDefaults.standard.data(forKey: "tabs"), let list = try? JSONDecoder().decode([SavedTab].self, from: d) else { return }
        var shown: [(Int, UUID)] = []
        for s in list where accounts.contains(s.account) {
            let tool = tool(s.account)
            if let sid = s.sid { guard process(sid) == nil, session(sid) != nil else { continue } }
            else if tool == nil { continue }
            let t = Tab(account: s.account, title: s.title, sid: s.sid, cwd: s.cwd, tool: tool, terminal: s.terminal == true)
            t.phase = .paused; connect(t)
            if let c = s.choice { t.chat?.choice = c }
            tabs.append(t)
            if let p = s.pane { shown.append((p, t.id)) }
        }
        if shown.count > 1 { panes = shown.sorted { $0.0 < $1.0 }.map { Pane(tab: $0.1) }; focus = panes.first?.id }
    }
    func watch() async {
        await refresh()
        let state = (Backend.state as NSString)
        watcher = Watcher([Backend.home + "/.claude/sessions", Backend.home + "/.claude/projects",
                           state.appendingPathComponent("usage"), state.appendingPathComponent("homes")]) { [weak self] paths in
            MainActor.assumeIsolated {
                for p in paths where !p.hasSuffix("/.lock") {
                    self?.changed.insert(p.contains("/.claude/sessions/") ? .status : p.contains("/usage/") ? .usage : .sessions)
                }
            }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await look()
        }
    }
    /// Reads again only when something changed, with an occasional look in case a change was missed.
    private func look() async {
        let open = tabs.contains(where: \.isRunning), active = NSApp.isActive
        guard open || active else { return }
        let sinceLive = -lastLive.timeIntervalSinceNow, sinceRefresh = -lastRefresh.timeIntervalSinceNow
        if sinceRefresh > 300 || changed.contains(.sessions) && sinceRefresh > (active ? 15 : 60) { await refresh(quiet: true) }
        else if changed.contains(.status) && sinceLive > 1 || changed.contains(.usage) && sinceLive > 5 || sinceLive > 20 { await live() }
    }
    func checkAll() async {
        await withTaskGroup(of: Void.self) { g in for a in accounts where tool(a) == nil { g.addTask { await self.check(a) } } }
    }
    func check(_ name: String) async {
        guard checking.insert(name).inserted else { return }
        do { _ = try await Backend.background(["usage", name]) } catch { self.error = error.localizedDescription }
        checking.remove(name)
        await live()
    }

    // MARK: Sessions

    func process(_ sid: String) -> Running? { runningByID[sid] }
    func openTab(_ sid: String) -> Tab? { tabs.first { $0.sid == sid && ($0.isRunning || $0.phase == .switching) } }

    private func add(_ t: Tab, _ args: [String] = [], carryOn: Bool = false) {
        connect(t)
        if case .folder(let f) = place, t.kind == .session, t.sid == nil { t.folder = f }
        tabs.append(t); place = .tab(t.id)
        notifier.prepare()
        if t.chat != nil { begin(t, t.sid, carryOn: carryOn) } else { t.start(args) }
    }
    private func ended(_ t: Tab, _ code: Int32?) {
        Task {
            await refresh(quiet: true)
            guard code == 0 else { return }
            if t.kind == .signIn { place = .account(t.account); remove(t) }
            if t.kind == .install { remove(t); addingAfterInstall = true }
        }
    }

    /// Opens a session here. One already open in Terminal is closed there first, then picked up.
    func open(_ s: Session, as name: String? = nil) async {
        if let t = openTab(s.id) { place = .tab(t.id); return }
        guard let name = s.account ?? name ?? account, moving.insert(s.id).inserted else { return }
        defer { moving.remove(s.id) }
        await live()
        var carryOn = false
        if let r = process(s.id) {
            if r.inClaudeApp {
                guard r.status == "idle" else { error = "The Claude app is working on “\(s.title)” right now. Stop it there, then open it here."; return }
            } else {
                carryOn = r.status == "busy" || r.limited
                do { _ = try await Backend.background(["stop", s.id]) } catch { self.error = error.localizedDescription; return }
            }
        }
        var draft: Chat?, terminal = false
        for old in tabs where old.sid == s.id && !old.isRunning {  // Take its place, also in a split.
            draft = old.chat; terminal = old.kind == .session && old.tool == nil && old.chat == nil
            tabs.removeAll { $0.id == old.id }
            if let i = panes.firstIndex(where: { $0.tab == old.id }) { panes[i].tab = nil; focus = panes[i].id }
        }
        let t = Tab(account: name, title: s.title, sid: s.id, cwd: s.cwd, tool: tool(name), terminal: terminal)
        if let draft { t.chat?.adopt(draft) }
        add(t, ["resume", name, s.id] + (carryOn ? [Self.carryOn] : []), carryOn: carryOn)
    }

    /// Same tab, same conversation, different account.
    func change(_ t: Tab, to name: String) async {
        guard t.phase != .switching, t.kind == .session, t.tool == nil || name == t.account else { return }
        await live()
        let r = running.first { $0.pid == t.pid }
        let carryOn = t.isRunning && (t.status == "busy" || t.limited)
        let before = t.phase
        t.phase = .switching
        guard await t.finish() else {
            t.phase = before
            error = "The session did not stop, so the account was not changed."; return
        }
        t.account = name
        if let sid = t.sid, r?.saved == true || session(sid) != nil || t.chat?.isEmpty == false {
            begin(t, sid, carryOn: carryOn)
        } else if t.tool != nil, !t.view.getTerminal().getBufferAsData().isEmpty || before == .paused {
            t.start(["continue", name, t.cwd], fresh: true)
        } else {
            startOver(t); begin(t, nil)  // Nothing has been said yet.
        }
    }

    /// Uses Claude Code's own /login, so the session and its background tasks carry on.
    func changeLive(_ t: Tab, to name: String) async {
        guard t.isRunning, t.kind == .session, t.tool == nil, t.chat == nil, t.status != "busy" else { return }
        t.queued = nil; t.signingIn = name
        // The weekly reset time tells the accounts apart afterwards, so it has to be known.
        if usage[name]?.seven_day.map(\.expired) ?? true { await check(name) }
        guard t.isRunning, t.signingIn == name else { return }
        t.view.send(txt: "\u{15}/login")  // Clear the line first, so a draft is not sent.
        try? await Task.sleep(for: .milliseconds(600))
        t.view.send(txt: "\r")
        t.view.window?.makeFirstResponder(t.view)
    }
    func reopen(_ t: Tab) async {
        await live()
        if let sid = t.sid, let r = process(sid), r.pid != t.pid {
            error = r.inClaudeApp ? "This session is open in the Claude app. Close it there first." : "This session is open in Terminal. Use Bring Here in the session list."
            return
        }
        notifier.prepare()
        await change(t, to: t.account)
    }

    func isFull(_ t: Tab) -> Bool { t.isRunning && t.kind == .session && t.limited }

    /// Starts right away. Without a folder, the session gets a private one of its own.
    func newSession(as name: String? = nil, in folder: String? = nil) {
        guard let account = name ?? account else { return }
        do {
            let path = try folder ?? Scratch.make()
            add(Tab(account: account, title: "New session", sid: nil, cwd: path, tool: tool(account)), ["new", account, path])
        } catch { self.error = "Could not make a place for the session. \(error.localizedDescription)" }
    }
    func newSessionInFolder(as name: String? = nil) { if let u = Self.askFolder() { newSession(as: name, in: u.path) } }
    static func askFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "Choose the folder Claude should work in. Pick only folders you trust, since a project can include its own settings for Claude."; panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }
    /// Project folders you worked in lately.
    var recentFolders: [String] {
        var seen: Set<String> = []
        return Array(sessions.lazy.map(\.cwd).filter { shortFolder($0) != "No folder" && $0 != Backend.home && seen.insert($0).inserted }.prefix(8))
    }
    /// Changes where a session works, before anything has been said in it.
    func move(_ t: Tab, to path: String?) async {
        guard let chat = t.chat, chat.isEmpty, t.phase != .switching, path != t.cwd, path != nil || !Scratch.contains(t.cwd) else { return }
        let before = t.phase, old = t.cwd
        do {
            let new = try path ?? Scratch.make()
            t.phase = .switching
            guard await t.finish() else { t.phase = before; error = "The session did not stop, so the folder was not changed."; return }
            t.move(to: new); startOver(t); begin(t, nil); Scratch.tidy(old)
        } catch { self.error = "Could not change the folder. \(error.localizedDescription)" }
    }
    func signIn(_ name: String, tool: Tool? = nil, existing: Bool = false) {
        add(Tab(kind: .signIn, account: name, title: "Sign in: \(name)", sid: nil, cwd: Backend.home, tool: tool),
            ["add", name] + (tool.map { [$0.id] } ?? []) + (existing ? ["existing"] : []))
    }
    func install(_ tool: Tool) {
        add(Tab(kind: .install, account: tool.title, title: "Install \(tool.title)", sid: nil, cwd: Backend.home, tool: tool), ["install", tool.id])
    }
    func inTerminal(_ s: Session) {
        guard let account = s.account ?? account else { return }
        do { try Backend.terminal(["resume", account, s.id]) } catch { self.error = error.localizedDescription }
    }
    func requestClose(_ t: Tab) {
        if t.isRunning && (t.status == "busy" || t.tool != nil) { closing = t }  // Other tools do not say if they are busy.
        else { Task { await close(t) } }
    }
    func step(_ by: Int) {
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex { $0.id == tab?.id } ?? (by > 0 ? -1 : 0)
        place = .tab(tabs[(i + by + tabs.count) % tabs.count].id)
    }
    func remove(_ t: Tab) {
        let shown = place == .tab(t.id)
        tabs.removeAll { $0.id == t.id }
        if let i = panes.firstIndex(where: { $0.tab == t.id }) {
            panes.remove(at: i)
            if shown { settle(near: i) } else if !panes.contains(where: { $0.id == focus }) { focus = panes.first?.id }
        } else if shown { place = .overview }
        if shown, panes.isEmpty, let t = tabs.last { place = .tab(t.id) }
    }
    func close(_ t: Tab) async {
        t.onEnd = nil
        guard await t.finish() else { connect(t); error = "The session did not stop. Try again in a moment."; return }
        remove(t); save()
        if t.chat?.isEmpty == true { Scratch.tidy(t.cwd) }
        await refresh(quiet: true)
    }
    func forget(_ name: String) async {
        do { _ = try await Backend.background(["remove", name]) } catch { self.error = error.localizedDescription }
        await refresh()
    }
    func zoom(_ step: CGFloat?) {
        let size = step.map { min(28, max(9, ClaudeTerminal.fontSize + $0)) } ?? 13
        UserDefaults.standard.set(Double(size), forKey: ClaudeTerminal.sizeKey)
        tabs.forEach { $0.view.font = .monospacedSystemFont(ofSize: size, weight: .regular) }
    }
}
