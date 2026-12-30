import SwiftUI
import AppKit

/// One thing Claude did: ran a command, changed a file, searched.
struct Step: Identifiable, Equatable, Sendable {
    let id, name, title: String
    var icon = "wrench.adjustable"
    var detail = ""
    /// The text before and after, when a file was changed.
    var old: String?, new: String?
    var result: String?
    var failed = false

    static let longest = 20_000
    static func short(_ s: String) -> String { s.count > longest ? s.prefix(longest) + "\n… (shortened)" : s }

    /// The settings the usual summary leaves out. They matter when you decide whether to allow it.
    private(set) var extras = ""
    private static let summarized: [String: Set<String>] = [
        "Bash": ["command", "description"], "PowerShell": ["command", "description"], "Read": ["file_path"], "Edit": ["file_path", "old_string", "new_string"], "Write": ["file_path", "content"],
        "NotebookEdit": ["notebook_path", "new_source"], "Grep": ["pattern", "path"], "Glob": ["pattern", "path"], "WebSearch": ["query"], "WebFetch": ["url"],
        "Task": ["description", "prompt"], "Agent": ["description", "prompt"], "Workflow": ["script"], "Skill": ["skill"], "ExitPlanMode": ["plan"], "AskUserQuestion": ["questions"]]

    /// `full` keeps everything, for a request you are about to approve.
    init(id: String, name: String, input: [String: Any], full: Bool = false) {
        func short(_ s: String) -> String { full ? s : Self.short(s) }
        self.id = id; self.name = name
        func text(_ k: String) -> String { input[k] as? String ?? "" }
        let file = (text("file_path").isEmpty ? text("notebook_path") : text("file_path")) as NSString, leaf = file.lastPathComponent
        switch name {
        case "Bash", "PowerShell":
            title = text("description").isEmpty ? "Ran a command" : text("description"); icon = "terminal"; detail = text("command")
        case "Read": title = "Read \(leaf)"; icon = "doc.text"; detail = file as String
        case "Edit": title = "Edited \(leaf)"; icon = "pencil"; detail = file as String; old = short(text("old_string")); new = short(text("new_string"))
        case "Write": title = "Wrote \(leaf)"; icon = "square.and.pencil"; detail = file as String; new = short(text("content"))
        case "NotebookEdit": title = "Edited \(leaf)"; icon = "pencil"; detail = file as String; new = short(text("new_source"))
        case "Grep": title = "Searched for “\(text("pattern"))”"; icon = "magnifyingglass"; detail = text("path")
        case "Glob": title = "Looked for \(text("pattern"))"; icon = "magnifyingglass"; detail = text("path")
        case "WebSearch": title = "Searched the web for “\(text("query"))”"; icon = "globe"
        case "WebFetch": title = "Read \(URL(string: text("url"))?.host() ?? "a web page")"; icon = "globe"; detail = text("url")
        case "Task", "Agent": title = "Agent: \(text("description"))"; icon = "person.2"; detail = text("prompt")
        case "Workflow": title = "Ran a workflow"; icon = "person.3"; detail = text("script")
        case "Skill": title = "Used the \(text("skill")) skill"; icon = "book"
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet": title = "Updated the task list"; icon = "checklist"
        case "AskUserQuestion":
            title = "Asked you a question"; icon = "questionmark.bubble"
            detail = (input["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }.joined(separator: "\n")
        case "ExitPlanMode": title = "Suggested a plan"; icon = "list.bullet.clipboard"; detail = text("plan")
        default:
            let parts = name.components(separatedBy: "__")
            title = parts.count >= 3 && parts[0] == "mcp" ? "\(parts[2...].joined(separator: " ").replacingOccurrences(of: "_", with: " ")) (\(parts[1]))" : name
            if !input.isEmpty, let d = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) { detail = String(decoding: d, as: UTF8.self) }
        }
        detail = short(detail)
        guard full else { return }
        if let known = Self.summarized[name] {
            extras = input.filter { !known.contains($0.key) && ($0.value as? Bool) != false && ($0.value as? String) != "" }
                .map { "\($0.key): \(($0.value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true ? "yes" : "\($0.value)")" }.sorted().joined(separator: "\n")
        } else if name.hasPrefix("Todo") || name.hasPrefix("Task") { extras = input.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n") }
        if name == "Write", text("content").isEmpty { extras += (extras.isEmpty ? "" : "\n") + "The file will be empty." }
    }
}

/// One part of the conversation, from top to bottom.
struct Block: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case you(String, images: Int), claude(String), work([Step]), note(String), problem(String) }
    let id: String
    var kind: Kind
}

/// Turns Claude Code's messages into blocks. Used for saved conversations and live ones alike.
struct Conversation: Equatable, Sendable {
    private(set) var blocks: [Block] = []
    private var places: [String: Int] = [:]
    private var count = 0

    mutating func add(_ kind: Block.Kind, id: String? = nil) {
        count += 1
        blocks.append(Block(id: id ?? "b\(count)", kind: kind))
    }
    mutating func add(_ step: Step) {
        guard places[step.id] == nil else { return }
        if let last = blocks.indices.last, case .work(var steps) = blocks[last].kind { steps.append(step); blocks[last].kind = .work(steps) }
        else { add(.work([step]), id: "w" + step.id) }
        places[step.id] = blocks.count - 1
    }
    mutating func finish(_ id: String, _ result: String, failed: Bool) {
        guard let i = places[id], case .work(var steps) = blocks[i].kind, let j = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[j].result = Step.short(result); steps[j].failed = failed
        blocks[i].kind = .work(steps)
    }

    static func text(_ content: Any?) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { b in b["type"] as? String == "image" ? "[Image]" : b["text"] as? String }.joined(separator: "\n")
    }
    private static func between(_ s: String, _ tag: String) -> String? {
        guard let a = s.range(of: "<\(tag)>"), let b = s.range(of: "</\(tag)>", range: a.upperBound..<s.endIndex) else { return nil }
        return String(s[a.upperBound..<b.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{1b}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression) }

    /// Something you said, a command you ran, or the result of a step.
    mutating func addUser(_ d: [String: Any]) {
        let content = (d["message"] as? [String: Any])?["content"]
        var images = 0, said: [String] = []
        if let s = content as? String { said = [s] }
        for b in content as? [[String: Any]] ?? [] {
            switch b["type"] as? String {
            case "tool_result": finish(b["tool_use_id"] as? String ?? "", Self.text(b["content"]), failed: b["is_error"] as? Bool ?? false)
            case "text": said.append(b["text"] as? String ?? "")
            case "image": images += 1
            default: break
            }
        }
        guard d["isMeta"] as? Bool != true, d["isSynthetic"] as? Bool != true, d["isCompactSummary"] as? Bool != true else { return }
        let s = said.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("[Request interrupted") { add(.note("Stopped")); return }
        if s.hasPrefix("<") {
            if let c = Self.between(s, "command-name") {
                let name = c.hasPrefix("/") ? c : "/" + c
                add(.you([name, Self.between(s, "command-args") ?? ""].filter { !$0.isEmpty }.joined(separator: " "), images: 0)); return
            }
            if let out = Self.between(s, "local-command-stdout") ?? Self.between(s, "local-command-stderr") { if !out.isEmpty { add(.note(Self.plain(out))) }; return }
            // Notes Claude Code writes to itself.
            for tag in ["task-notification", "system-reminder", "local-command-caveat", "bash-", "command-", "agent-message", "cross-session"] where s.hasPrefix("<" + tag) { return }
        }
        if !s.isEmpty || images > 0 { add(.you(s, images: images), id: d["uuid"] as? String) }
    }
    mutating func addClaude(_ d: [String: Any]) {
        let problem = d["isApiErrorMessage"] as? Bool == true || d["error"] is String
        for b in (d["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
            switch b["type"] as? String {
            case "text":
                let s = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty, s != "No response requested." { add(problem ? .problem(s) : .claude(s)) }
            case "tool_use": add(Step(id: b["id"] as? String ?? UUID().uuidString, name: b["name"] as? String ?? "", input: b["input"] as? [String: Any] ?? [:]))
            default: break
            }
        }
    }

    /// Reads a saved conversation. Long ones start partway unless everything is asked for.
    static func load(_ sid: String, all: Bool) -> (Conversation, partial: Bool) {
        let root = Backend.home + "/.claude/projects", fm = FileManager.default
        guard let path = (try? fm.contentsOfDirectory(atPath: root))?.lazy.map({ "\(root)/\($0)/\(sid).jsonl" }).first(where: { fm.fileExists(atPath: $0) }),
              let h = FileHandle(forReadingAtPath: path) else { return (Conversation(), false) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0, most: UInt64 = 6_000_000, partial = !all && size > most
        try? h.seek(toOffset: partial ? size - most : 0)
        let data = (try? h.readToEnd()) ?? Data()
        return (read(data), partial)
    }
    static func read(_ data: Data) -> Conversation {
        var lines: [[String: Any]] = []
        for l in data.split(separator: 10) {
            guard let d = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any], d["isSidechain"] as? Bool != true, d["uuid"] is String else { continue }
            lines.append(d)
        }
        // Going back to an earlier message leaves the old branch in the file. Follow the latest one.
        func parent(_ d: [String: Any]) -> String? { d["parentUuid"] as? String ?? d["logicalParentUuid"] as? String }
        let byID = Dictionary(lines.map { ($0["uuid"] as! String, $0) }) { a, _ in a }
        var chain: Set<String> = [], at = lines.last { ["user", "assistant"].contains($0["type"] as? String) }?["uuid"] as? String
        while let id = at, chain.insert(id).inserted { at = byID[id].flatMap(parent) }
        var left: Set<String> = [], c = Conversation()
        for d in lines {
            let id = d["uuid"] as! String, up = parent(d), type = d["type"] as? String
            let prompt = type == "user" && !(((d["message"] as? [String: Any])?["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } ?? false)
            if let up, left.contains(up) || prompt && !chain.contains(id) && chain.contains(up) && d["isMeta"] as? Bool != true { left.insert(id); continue }
            switch type {
            case "user": c.addUser(d)
            case "assistant": c.addClaude(d)
            case "attachment":  // Something you added while Claude was working.
                if let a = d["attachment"] as? [String: Any], a["type"] as? String == "queued_command", a["commandMode"] as? String == "prompt", a["isMeta"] as? Bool != true, let said = a["prompt"] {
                    c.addUser(["uuid": a["source_uuid"] as? String ?? id, "message": ["content": said]])
                }
            case "system" where d["subtype"] as? String == "compact_boundary": c.add(.note("Earlier messages were summarized to free up space"))
            case "system" where d["subtype"] as? String == "local_command": c.addUser(["message": ["content": d["content"] ?? ""]])
            default: break
            }
        }
        return c
    }
}

/// Claude is waiting for you: a permission, a question or a plan.
struct Ask: Identifiable {
    struct Question: Identifiable { let id: Int; let text: String; let options: [(label: String, note: String)]; let many: Bool }
    let id, tool: String
    let input: [String: Any]
    let step: Step
    let reason: String
    /// What "always allow" would save, in Claude Code's own terms.
    let always: [[String: Any]]
    var questions: [Question] {
        (tool == "AskUserQuestion" ? input["questions"] as? [[String: Any]] ?? [] : []).enumerated().map { i, q in
            Question(id: i, text: q["question"] as? String ?? "", options: (q["options"] as? [[String: Any]] ?? []).map { ($0["label"] as? String ?? "", $0["description"] as? String ?? "") },
                     many: q["multiSelect"] as? Bool ?? false)
        }
    }
    /// What Claude says it is for. The step's own title says what was done, which is wrong before you agree.
    var about: String {
        if let s = input["description"] as? String, !s.isEmpty { return s }
        return ["Bash", "PowerShell", "Read", "Edit", "Write", "NotebookEdit", step.name == step.title ? tool : ""].contains(tool) ? "" : step.title
    }
    var alwaysText: String {
        always.map { s in
            let place = switch s["destination"] as? String {
            case "session": "for this session"
            case "userSettings": "in every project"
            case "projectSettings": "in this project, for everyone who uses it"
            default: "in this project"
            }
            switch s["type"] as? String {
            case "addRules":
                let rules = (s["rules"] as? [[String: Any]] ?? []).map { r in (r["toolName"] as? String ?? "") + ((r["ruleContent"] as? String).map { "(\($0))" } ?? "") }
                let verb = switch s["behavior"] as? String { case "deny": "Never allow"; case "ask": "Always ask about"; default: "Always allow" }
                return "\(verb) \(rules.joined(separator: ", ")) \(place)"
            case "addDirectories": return "Allow work in \((s["directories"] as? [String] ?? []).map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")) \(place)"
            case "setMode": return "Switch to “\(Chat.modeName(s["mode"] as? String ?? ""))” \(place)"
            default: return "Change the permission settings"
            }
        }.joined(separator: "\n")
    }
}

struct ModelChoice: Codable, Equatable, Identifiable, Sendable {
    let value, name, note, resolved: String
    let efforts: [String]
    var id: String { value }
}
struct Command: Equatable, Identifiable, Sendable { let name, note: String; var id: String { name } }
struct Attachment: Identifiable, Equatable { let id = UUID(); let name: String; let image: Data?; let type: String; let path: String? }

/// What you picked for a session, so it survives a restart or an account change.
struct Choice: Codable, Equatable { var model, effort, mode: String?; var ultracode: Bool? }

/// A conversation with Claude Code, without the terminal. It runs the normal program and
/// talks to it through its own structured messages.
@MainActor @Observable final class Chat {
    private(set) var talk = Conversation()
    private(set) var partial = false
    private(set) var loading = false
    /// The reply being written right now.
    private(set) var draft = ""
    private(set) var busy = false
    private(set) var stopping = false
    private(set) var compacting = false
    private(set) var limited = false
    private(set) var asks: [Ask] = []
    /// Sent while Claude was working; it reads them next.
    private(set) var waiting: [Waiting] = []
    struct Waiting: Identifiable { let id, text: String; let files: [Attachment]; var shown: String { text.isEmpty ? files.map(\.name).joined(separator: ", ") : text } }
    private(set) var ready = false
    private(set) var commands: [Command] = []
    private(set) var models: [ModelChoice] = Chat.lastModels
    /// What is really in use, as Claude Code reports it.
    private(set) var model = ""
    private(set) var effort = ""
    private(set) var mode = "default"
    private(set) var ultracode = false
    private(set) var ultracodeAvailable = false
    private(set) var context: Double?
    private(set) var problem: String?
    var choice = Choice()
    /// What you are typing, kept while you look at another session.
    var typed = ""
    var attached: [Attachment] = []

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onID: ((String) -> Void)?
    @ObservationIgnored var onLimits: ((String) -> Void)?
    @ObservationIgnored var onEnd: ((Int32) -> Void)?
    @ObservationIgnored private(set) var pid: pid_t = 0
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var replies: [String: ([String: Any]?, String?) -> Void] = [:]
    @ObservationIgnored private var sid: String?
    @ObservationIgnored private var clearing = false
    /// Already in the conversation, so its echo is skipped.
    @ObservationIgnored private var placed: Set<String> = []
    @ObservationIgnored private var incoming = ""
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var history: Task<Void, Never>?
    @ObservationIgnored private let writer = DispatchQueue(label: "chat.write")

    private struct Line: @unchecked Sendable { let d: [String: Any] }
    private static var lastModels: [ModelChoice] {
        get { (UserDefaults.standard.data(forKey: "models")).flatMap { try? JSONDecoder().decode([ModelChoice].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "models") }
    }

    static let modes = ["default", "acceptEdits", "plan", "auto"]
    nonisolated static func modeName(_ m: String) -> String {
        switch m { case "default", "manual": "Ask first"; case "acceptEdits": "Accept edits"; case "plan": "Plan only"; case "auto": "Auto"; case "bypassPermissions": "Skip permissions"; case "dontAsk": "Don’t ask"; default: m }
    }
    nonisolated static func effortName(_ e: String) -> String { e == "xhigh" ? "Extra high" : e.prefix(1).uppercased() + e.dropFirst() }
    var current: ModelChoice? { let m = model.replacingOccurrences(of: "[1m]", with: ""); return models.first { $0.resolved == model } ?? models.first { $0.value == m || $0.resolved.replacingOccurrences(of: "[1m]", with: "") == m } }
    var modelName: String { current?.name ?? model.replacingOccurrences(of: "claude-", with: "") }
    /// Opus 5.6 · High · Ultracode
    var summary: String {
        model.isEmpty ? "" : ([modelName, effort.isEmpty ? nil : Self.effortName(effort), ultracode ? "Ultracode" : nil] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }
    var status: String { !asks.isEmpty ? "waiting" : busy ? "busy" : "idle" }
    var isEmpty: Bool { talk.blocks.isEmpty && waiting.isEmpty && !loading }
    var firstPrompt: String? {
        for b in talk.blocks { if case .you(let s, _) = b.kind, !s.isEmpty, !s.hasPrefix("/") { return String(s.split(separator: "\n").first ?? "").prefix(60) + "" } }
        return nil
    }

    // MARK: Starting and stopping

    /// Shows what was said before, without starting Claude.
    func load(_ id: String, all: Bool = false) {
        guard !loading, all || talk.blocks.isEmpty else { return }
        loading = true
        let count = talk.blocks.count
        history = Task {
            let (c, p) = await Task.detached { Conversation.load(id, all: all) }.value
            loading = false
            if all ? !busy && talk.blocks.count == count : talk.blocks.isEmpty { talk = c; partial = p }  // Never replace something newer.
        }
    }
    func start(account: String, cwd: String, resume id: String?, say first: String? = nil) {
        let unread = waiting  // Not read by the last process, so it goes to this one.
        generation += 1
        let mine = generation
        draft = ""; incoming = ""; asks = []; waiting = []; busy = false; stopping = false; compacting = false; limited = false; ready = false; problem = nil; replies = [:]; clearing = false; placed = []
        sid = id
        if let id { load(id) }
        let p = Process(), i = Pipe(), o = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lic", "exec \"$0\" \"$@\"", Backend.tool, "chat", account, cwd, id ?? "-", choice.model ?? "-", choice.effort ?? "-", choice.mode ?? "-"]
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_") }
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"; env["TERM"] = "dumb"; env["TERM_PROGRAM"] = nil; env["TERM_PROGRAM_VERSION"] = nil
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: Backend.home)
        p.standardInput = i; p.standardOutput = o; p.standardError = e
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)  // Writing to a program that has ended must not end this one.
        let (lines, feed) = AsyncStream.makeStream(of: Line.self)
        let errors = Tail()
        let out = o.fileHandleForReading, err = e.fileHandleForReading
        Thread.detachNewThread {
            var left = Data()
            while true {
                let part = out.availableData
                if part.isEmpty { break }
                left.append(part)
                while let n = left.firstIndex(of: 10) {
                    let l = left[left.startIndex..<n]
                    if l.first == 123, let d = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] { feed.yield(Line(d: d)) }
                    left = Data(left[(n + 1)...])
                }
            }
            feed.finish()
        }
        Thread.detachNewThread { while true { let d = err.availableData; if d.isEmpty { break }; errors.add(d) } }
        do { try p.run() } catch { problem = error.localizedDescription; onEnd?(1); return }
        process = p; pid = p.processIdentifier; input = i.fileHandleForWriting
        let history = history
        Task { [weak self] in
            await history?.value  // What was said before comes first.
            for await l in lines { guard let self, self.generation == mine else { break }; self.take(l.d) }
            let code = await Task.detached { p.waitUntilExit(); return p.terminationStatus }.value
            guard let self, self.generation == mine else { return }
            self.flush(); self.busy = false; self.stopping = false; self.asks = []; self.ready = false; self.input = nil
            if !self.draft.isEmpty { self.talk.add(.claude(self.draft)); self.draft = "" }
            let text = Conversation.plain(errors.text).trimmingCharacters(in: .whitespacesAndNewlines)
            self.problem = code == 0 || code == 143 || code == 15 || text.isEmpty ? nil : String(text.suffix(600))
            self.onEnd?(code)
        }
        request(["subtype": "initialize"]) { [weak self] r, failure in
            guard let self else { return }
            if let r { self.introduce(r) } else if let failure { self.problem = failure }
        }
        if choice.ultracode == true { request(["subtype": "apply_flag_settings", "settings": ["ultracode": true]]) }
        askSettings()
        if let first { send(first) }
        for w in unread { send(w.text, w.files) }
    }
    /// Takes over what was typed and chosen in another view of the same session.
    func adopt(_ old: Chat) { choice = old.choice; typed = old.typed; attached = old.attached }
    /// Marks the conversation as one of ours. The script lists only marked ones, because other programs run Claude Code this way too.
    static func mark(_ id: String) {
        let folder = Backend.state + "/chats"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !FileManager.default.fileExists(atPath: "\(folder)/\(id)") { FileManager.default.createFile(atPath: "\(folder)/\(id)", contents: nil) }
    }
    /// Lets it finish: with nothing more to read, Claude Code ends by itself.
    func hangUp() { let i = input; input = nil; writer.async { try? i?.close() } }
    /// Puts messages that were never read back in the message box.
    func giveBack() {
        guard !waiting.isEmpty else { return }
        typed = (waiting.map(\.text) + [typed]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        attached = waiting.flatMap(\.files) + attached
        waiting = []
    }
    private final class Tail: @unchecked Sendable {
        private var d = Data(); private let lock = NSLock()
        func add(_ x: Data) { lock.lock(); d.append(x); if d.count > 8000 { d = Data(d.suffix(4000)) }; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: d, as: UTF8.self) }
    }
    private func introduce(_ r: [String: Any]) {
        ready = true
        commands = (r["commands"] as? [[String: Any]] ?? []).compactMap { c in (c["name"] as? String).map { Command(name: $0, note: c["description"] as? String ?? "") } }
        let list = (r["models"] as? [[String: Any]] ?? []).compactMap { m -> ModelChoice? in
            guard let v = m["value"] as? String, v != "default", let n = m["displayName"] as? String else { return nil }
            return ModelChoice(value: v, name: n, note: m["description"] as? String ?? "", resolved: m["resolvedModel"] as? String ?? v,
                               efforts: m["supportsEffort"] as? Bool == true ? m["supportedEffortLevels"] as? [String] ?? [] : [])
        }
        if !list.isEmpty { models = list; if Self.lastModels != list { Self.lastModels = list } }
        if let m = r["current_permission_mode"] as? String { mode = m }
    }

    // MARK: Talking to it

    private func write(_ d: [String: Any]) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: d) else { return }
        data.append(10)
        writer.async { try? input.write(contentsOf: data) }  // A picture can be bigger than the pipe holds.
    }
    private func request(_ r: [String: Any], then: (([String: Any]?, String?) -> Void)? = nil) {
        let id = UUID().uuidString
        if let then { replies[id] = then }
        write(["type": "control_request", "request_id": id, "request": r])
    }
    private func answer(_ id: String, _ r: [String: Any]) {
        write(["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": r]])
    }

    func send(_ text: String, _ files: [Attachment] = []) {
        let paths = files.compactMap(\.path).map { $0.contains(" ") ? "@\"\($0)\"" : "@\($0)" }
        let said = ([text] + paths).filter { !$0.isEmpty }.joined(separator: "\n")
        let pictures: [[String: Any]] = files.compactMap { f in f.image.map { ["type": "image", "source": ["type": "base64", "media_type": f.type, "data": $0.base64EncodedString()]] } }
        guard !said.isEmpty || !pictures.isEmpty else { return }
        let id = UUID().uuidString.lowercased()
        clearing = ["/clear", "/reset", "/new"].contains(said)
        waiting.append(Waiting(id: id, text: text, files: files))
        busy = true; limited = false; problem = nil
        write(["type": "user", "uuid": id, "message": ["role": "user", "content": pictures + (said.isEmpty ? [] : [["type": "text", "text": said]])], "parent_tool_use_id": NSNull()])
        onChange?()
    }
    func stop() {
        guard busy, !stopping else { return }
        stopping = true
        request(["subtype": "interrupt"])
    }
    func pick(model m: String) {
        choice.model = m
        request(["subtype": "set_model", "model": m]) { [weak self] _, e in self?.settled(e) }
    }
    func pick(effort e: String) {
        choice.effort = e
        request(["subtype": "apply_flag_settings", "settings": ["effortLevel": e]]) { [weak self] _, e in self?.settled(e) }
    }
    func pick(ultracode on: Bool) {
        choice.ultracode = on
        request(["subtype": "apply_flag_settings", "settings": ["ultracode": on]]) { [weak self] _, e in self?.settled(e) }
    }
    func pick(mode m: String) {
        request(["subtype": "set_permission_mode", "mode": m]) { [weak self] r, e in
            if e == nil { self?.choice.mode = m; self?.mode = r?["mode"] as? String ?? m; self?.onChange?() } else { self?.settled(e) }
        }
    }
    private func settled(_ failure: String?) {
        if let failure { talk.add(.problem(failure)) }
        askSettings(); onChange?()
    }
    /// Shows what is really in use, not just what was picked.
    private func askSettings() {
        request(["subtype": "get_settings"]) { [weak self] r, _ in
            guard let self, let a = r?["applied"] as? [String: Any] else { return }
            model = a["model"] as? String ?? model; effort = a["effort"] as? String ?? ""
            ultracode = a["ultracode"] as? Bool ?? false; ultracodeAvailable = a["ultracodeAvailable"] as? Bool ?? false
        }
    }
    private func askContext() {
        request(["subtype": "get_context_usage"]) { [weak self] r, _ in self?.context = (r?["percentage"] as? NSNumber)?.doubleValue }
    }

    func allow(_ a: Ask, always: Bool = false, answers: [String: String]? = nil) {
        var i = a.input
        if let answers { i["answers"] = answers }
        var r: [String: Any] = ["behavior": "allow", "updatedInput": i]
        if always { r["updatedPermissions"] = a.always }
        close(a, r)
    }
    func deny(_ a: Ask, _ why: String = "") {
        if why.isEmpty { stopping = true }
        close(a, ["behavior": "deny", "message": why.isEmpty ? "The user said no. Stop and wait for them to say what to do instead." : why, "interrupt": why.isEmpty])
    }
    private func close(_ a: Ask, _ r: [String: Any]) {
        guard asks.contains(where: { $0.id == a.id }) else { return }
        answer(a.id, r); asks.removeAll { $0.id == a.id }; onChange?()
    }

    // MARK: Listening

    private func flush() { if !incoming.isEmpty { draft += incoming; incoming = "" } }
    /// Words arrive many times a second; draw them a few at a time.
    private func hear(_ s: String) {
        incoming += s
        guard !flushing else { return }
        flushing = true
        Task { try? await Task.sleep(for: .milliseconds(70)); flushing = false; flush() }
    }

    func take(_ d: [String: Any]) {
        let before = (status, limited)
        let mine = !(d["parent_tool_use_id"] is String)  // Otherwise it belongs to a helper agent.
        if let id = d["session_id"] as? String, id != sid, mine, !id.isEmpty {
            if clearing { clearing = false; talk = Conversation(); waiting = []; partial = false; context = nil }
            sid = id; onID?(id)
        }
        switch d["type"] as? String {
        case "control_response":
            guard let r = d["response"] as? [String: Any], let id = r["request_id"] as? String, let then = replies.removeValue(forKey: id) else { break }
            if r["subtype"] as? String == "success" { then(r["response"] as? [String: Any] ?? [:], nil) } else { then(nil, r["error"] as? String ?? "Claude Code did not accept that.") }
        case "control_request":
            guard let id = d["request_id"] as? String, let r = d["request"] as? [String: Any] else { break }
            guard r["subtype"] as? String == "can_use_tool", let tool = r["tool_name"] as? String else {
                write(["type": "control_response", "response": ["subtype": "error", "request_id": id, "error": "Not supported here"]]); break
            }
            let i = r["input"] as? [String: Any] ?? [:]
            asks.append(Ask(id: id, tool: tool, input: i, step: Step(id: id, name: tool, input: i, full: true), reason: r["decision_reason"] as? String ?? "", always: r["permission_suggestions"] as? [[String: Any]] ?? []))
        case "control_cancel_request": asks.removeAll { $0.id == d["request_id"] as? String }
        case "system":
            switch d["subtype"] as? String {
            case "init": busy = true; if let m = d["model"] as? String { model = m }; if let m = d["permissionMode"] as? String { if m != mode, !mode.isEmpty { choice.mode = m == "manual" ? "default" : m }; mode = m }
            case "status":
                if let m = d["permissionMode"] as? String {
                    if m != mode, !mode.isEmpty { choice.mode = m == "manual" ? "default" : m }  // Such as after you approve a plan; a restart keeps it.
                    mode = m
                }
                compacting = d["status"] as? String == "compacting"
                if d["status"] is String { busy = true }
            case "compact_boundary": compacting = false; talk.add(.note("Earlier messages were summarized to free up space"))
            default: break
            }
        case "stream_event" where mine:
            guard let e = d["event"] as? [String: Any] else { break }
            if e["type"] as? String == "message_start" { busy = true; draft = ""; incoming = "" }
            if let x = e["delta"] as? [String: Any], x["type"] as? String == "text_delta", let s = x["text"] as? String { hear(s) }
        case "assistant" where mine:
            draft = ""; incoming = ""
            // The answer to a command like /context comes before the echo of the command itself.
            if (d["message"] as? [String: Any])?["model"] as? String == "<synthetic>", d["error"] == nil, let w = waiting.first, w.text.hasPrefix("/") {
                talk.add(.you(w.text, images: 0)); placed.insert(w.id); waiting.removeFirst()
            }
            talk.addClaude(d)
            limited = d["error"] as? String == "rate_limit"
        case "user" where mine:
            if d["isReplay"] as? Bool == true {
                let id = d["uuid"] as? String
                waiting.removeAll { $0.id == id }
                if let id, placed.remove(id) != nil { break }
                if (d["local_command_run"] as? [String: Any])?["command"] as? String == "model" { break }  // The model button already shows it.
            }
            talk.addUser(d)
        case "rate_limit_event":
            if let i = d["rate_limit_info"], let j = try? JSONSerialization.data(withJSONObject: i) { onLimits?(String(decoding: j, as: UTF8.self)) }
        case "result":
            flush()
            if !draft.isEmpty { talk.add(.claude(draft)); draft = "" }
            if d["is_error"] as? Bool == true, !stopping {
                let s = d["result"] as? String ?? (d["errors"] as? [String])?.filter { !$0.hasPrefix("[ede_") }.joined(separator: "\n") ?? ""
                var shown = false
                if case .problem = talk.blocks.last?.kind { shown = true }
                if !shown, !s.isEmpty { talk.add(.problem(s)) }
            }
            if stopping { asks = [] }  // Otherwise helper agents may still be waiting for an answer.
            busy = !waiting.isEmpty; stopping = false; compacting = false
            askContext(); askSettings()
        default: break
        }
        if before != (status, limited) { onChange?() }
    }
}

extension String {
    /// Shows characters that would otherwise be invisible or reorder the text around them.
    var honest: String {
        guard unicodeScalars.contains(where: Self.hidden) else { return self }
        return unicodeScalars.map { Self.hidden($0) ? "⟨U+\(String($0.value, radix: 16, uppercase: true))⟩" : String($0) }.joined()
    }
    private static func hidden(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 9, 10: false
        case 0..<32, 0x7F..<0xA0, 0x200B, 0x200E, 0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF, 0xE0000...0xE007F: true
        default: false
        }
    }
}

/// A folder of its own for a session that does not belong to a project.
enum Scratch {
    static let root = Backend.state + "/scratch"
    static func make() throws -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let path = "\(root)/\(f.string(from: .now))-\(UUID().uuidString.prefix(6).lowercased())"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return path
    }
    static func contains(_ path: String) -> Bool { path.hasPrefix(root + "/") }
    /// Removes it again if it is empty and no saved conversation belongs to it: without its folder, a conversation can't be opened.
    static func tidy(_ path: String) {
        guard contains(path) else { return }
        let name = String(path.unicodeScalars.map { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) ? Character($0) : "-" })
        let saved = (try? FileManager.default.contentsOfDirectory(atPath: Backend.home + "/.claude/projects/" + name)) ?? []
        if !saved.contains(where: { $0.hasSuffix(".jsonl") }) { rmdir(path) }
    }
}
