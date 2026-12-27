import SwiftUI
import AppKit
import UserNotifications

struct Session: Codable, Identifiable, Hashable {
    let id, title, cwd: String
    let updated: Double
    var created: Double?
    /// Set for tools whose sessions belong to one account. Claude sessions are shared.
    var account: String?
    var date: Date { Date(timeIntervalSince1970: updated) }
    var folder: String { shortFolder(cwd) }
}
func shortFolder(_ cwd: String) -> String {
    cwd.contains("/scratch-workspaces/") ? "No folder" : (cwd as NSString).abbreviatingWithTildeInPath
}
struct Limit: Codable, Hashable {
    let percent, resets: Double
    var resetDate: Date { Date(timeIntervalSince1970: resets) }
    var expired: Bool { resetDate <= .now }
    var tint: Color { percent >= 90 ? .red : percent >= 70 ? .orange : .accentColor }
}
struct Usage: Codable, Hashable {
    var five_hour, seven_day: Limit?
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

struct SavedTab: Codable { let sid: String?; let account, title, cwd: String }

enum Place: Hashable { case account(String), tab(UUID) }

@MainActor final class Model: ObservableObject {
    static let carryOn = "Continue from where you left off."
    @Published var accounts: [String] = []
    @Published var sessions: [Session] = []
    @Published var usage: [String: Usage] = [:]
    @Published var running: [Running] = []
    @Published var tools: [Tool] = []
    @Published var providers: [String: String] = [:]
    @Published var checking: Set<String> = []
    @Published var moving: Set<String> = []
    @Published var tabs: [Tab] = []
    @Published var error: String?
    @Published var loaded = false
    @AppStorage("account") var saved = ""
    @Published var place: Place? { didSet { if case .account(let a) = place { account = a } } }
    @Published var account: String? { didSet { if let account { saved = account } } }
    @Published var closing: Tab?
    @Published var addingAfterInstall = false
    let notifier = Notifier()
    private var refreshing = false
    private var restored = false

    var tab: Tab? { if case .tab(let id) = place { return tabs.first { $0.id == id } } else { return nil } }

    /// The tool an account belongs to; nil for Claude Code.
    func tool(_ name: String?) -> Tool? { name.flatMap { providers[$0] }.flatMap { id in tools.first { $0.id == id } } }
    /// What the selected account can open.
    var listed: [Session] { sessions.filter { tool(account) == nil ? $0.account == nil : $0.account == account } }

    // MARK: Keeping up to date

    func refresh(quiet: Bool = false) async {
        do {
            let s = try JSONDecoder().decode(Snapshot.self, from: try await Backend.background(["json"]))
            if accounts != s.accounts { accounts = s.accounts }
            if sessions != s.sessions { sessions = s.sessions }
            if tools != s.tools { tools = s.tools }
            if providers != s.providers { providers = s.providers }
            for t in tabs where t.tool != nil && t.kind == .session { identify(t) }
            apply(Live(running: s.running, usage: s.usage))
            if account == nil || !accounts.contains(account!) {
                account = accounts.contains(saved) ? saved : accounts.first
            }
            if place == nil, let account { place = .account(account) }
            if case .account(let a) = place, !accounts.contains(a) { place = account.map { .account($0) } }
            if !restored { restored = true; restore() }
        } catch { if !quiet { self.error = error.localizedDescription } }
        if !loaded { loaded = true }
    }
    func live() async {
        guard !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        if let d = try? await Backend.background(["live"]), let l = try? JSONDecoder().decode(Live.self, from: d) { apply(l) }
    }
    private func apply(_ l: Live) {
        if usage != l.usage { usage = l.usage }
        if running != l.running { running = l.running }
        for t in tabs where t.isRunning && t.kind == .session && t.tool == nil {
            guard let r = l.running.first(where: { $0.pid == t.pid }) else { continue }
            if t.sid != r.id { t.sid = r.id }
            follow(t, r)
            let name = sessions.first { $0.id == r.id }?.title ?? r.title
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
        if let s = sessions.first(where: { $0.id == t.sid }), t.title != s.title { t.title = s.title }
    }
    private func follow(_ t: Tab, _ r: Running) {
        if let a = r.account, t.account != a { t.account = a }  // Changed with /login.
        if t.signingIn != nil, t.signingIn == t.account { t.signingIn = nil }
        let old = t.status
        if old != r.status { t.status = r.status }
        if r.limited && !t.limited { notifier.post(t, "\(t.account) has reached its limit.") }
        if t.limited != r.limited { t.limited = r.limited }
        if r.status == "busy" { if t.busySince == nil { t.busySince = .now } }
        else {
            if old != r.status, !r.limited {
                if r.status != "idle" { notifier.post(t, "Claude needs your answer.") }
                else if let b = t.busySince, Date.now.timeIntervalSince(b) > 10 { notifier.post(t, "Claude has finished.") }
            }
            t.busySince = nil
            if r.status == "idle", let q = t.queued { t.queued = nil; Task { await change(t, to: q) } }
        }
    }

    // MARK: Remembering open sessions

    private func save() {
        guard restored else { return }
        let list = tabs.compactMap { t in t.kind == .session && (t.sid != nil || t.tool != nil) ? SavedTab(sid: t.sid, account: t.account, title: t.title, cwd: t.cwd) : nil }
        let data = try? JSONEncoder().encode(list)
        if data != UserDefaults.standard.data(forKey: "tabs") { UserDefaults.standard.set(data, forKey: "tabs") }
    }
    private func restore() {
        notifier.onOpen = { [weak self] id in if self?.tabs.contains(where: { $0.id == id }) == true { self?.place = .tab(id) } }
        guard let d = UserDefaults.standard.data(forKey: "tabs"), let list = try? JSONDecoder().decode([SavedTab].self, from: d) else { return }
        for s in list where accounts.contains(s.account) {
            let tool = tool(s.account)
            if let sid = s.sid { guard process(sid) == nil, sessions.contains(where: { $0.id == sid }) else { continue } }
            else if tool == nil { continue }
            let t = Tab(account: s.account, title: s.title, sid: s.sid, cwd: s.cwd, tool: tool)
            t.phase = .paused; t.onEnd = { [weak self] t, code in self?.ended(t, code) }
            tabs.append(t)
        }
    }
    func watch() async {
        await refresh()
        var n = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3)); n += 1
            if n % 10 == 0 { await refresh(quiet: true) }
            else if tabs.contains(where: \.isRunning) || NSApp.isActive { await live() }
        }
    }
    func check(_ name: String) async {
        guard checking.insert(name).inserted else { return }
        do { _ = try await Backend.background(["usage", name]) } catch { self.error = error.localizedDescription }
        checking.remove(name)
        await live()
    }

    // MARK: Sessions

    func process(_ sid: String) -> Running? { running.first { $0.id == sid } }
    func openTab(_ sid: String) -> Tab? { tabs.first { $0.sid == sid && ($0.isRunning || $0.phase == .switching) } }

    private func add(_ t: Tab, _ args: [String]) {
        t.onEnd = { [weak self] t, code in self?.ended(t, code) }
        tabs.append(t); place = .tab(t.id)
        notifier.prepare()
        t.start(args)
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
        var args = ["resume", name, s.id]
        if let r = process(s.id) {
            if r.inClaudeApp {
                guard r.status == "idle" else { error = "The Claude app is working on “\(s.title)” right now. Stop it there, then open it here."; return }
            } else {
                if r.status == "busy" || r.limited { args.append(Self.carryOn) }
                do { _ = try await Backend.background(["stop", s.id]) } catch { self.error = error.localizedDescription; return }
            }
        }
        tabs.removeAll { $0.sid == s.id && !$0.isRunning }
        add(Tab(account: name, title: s.title, sid: s.id, cwd: s.cwd, tool: tool(name)), args)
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
        if let sid = t.sid, r?.saved ?? sessions.contains(where: { $0.id == sid }) {
            t.start(["resume", name, sid] + (carryOn ? [Self.carryOn] : []), fresh: true)
        } else if t.tool != nil, !t.view.getTerminal().getBufferAsData().isEmpty || before == .paused {
            t.start(["continue", name, t.cwd], fresh: true)
        } else {
            t.start(["new", name, t.cwd], fresh: true)  // Nothing has been said yet.
        }
    }

    /// Uses Claude Code's own /login, so the session and its background tasks carry on.
    func changeLive(_ t: Tab, to name: String) async {
        guard t.isRunning, t.kind == .session, t.tool == nil, t.status != "busy" else { return }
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

    func newSession() {
        guard let account else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "Choose the folder Claude should work in"; panel.prompt = "Start"
        if panel.runModal() == .OK, let url = panel.url {
            add(Tab(account: account, title: "New session", sid: nil, cwd: url.path, tool: tool(account)), ["new", account, url.path])
        }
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
        if t.isRunning && (t.status == "busy" || t.tool != nil) { closing = t }  // Other tools do not say if they are busy. else { Task { await close(t) } }
    }
    func step(_ by: Int) {
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex { $0.id == tab?.id } ?? (by > 0 ? -1 : 0)
        place = .tab(tabs[(i + by + tabs.count) % tabs.count].id)
    }
    func remove(_ t: Tab) {
        tabs.removeAll { $0.id == t.id }
        if case .tab(let id) = place, id == t.id { place = tabs.last.map { .tab($0.id) } ?? account.map { .account($0) } }
    }
    func close(_ t: Tab) async {
        t.onEnd = nil
        guard await t.finish() else { error = "The session did not stop. Type /exit in it, then try again."; return }
        remove(t); save(); await refresh(quiet: true)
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
