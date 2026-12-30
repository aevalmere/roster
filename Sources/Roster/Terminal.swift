import SwiftUI
import AppKit
import SwiftTerm

/// The terminal view, plus dropping files in to paste their paths.
final class ClaudeTerminal: LocalProcessTerminalView {
    static let sizeKey = "fontSize"
    static var fontSize: CGFloat {
        let s = UserDefaults.standard.double(forKey: sizeKey)
        return s >= 9 ? s : 13
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .monospacedSystemFont(ofSize: Self.fontSize, weight: .regular)
        registerForDraggedTypes([.fileURL])
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }
    static func isDark(_ a: NSAppearance) -> Bool { a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    static func background(dark: Bool) -> NSColor { dark ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1) : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) }
    private func applyColors() {
        let dark = Self.isDark(effectiveAppearance)
        nativeBackgroundColor = Self.background(dark: dark)
        nativeForegroundColor = dark ? NSColor(srgbRed: 0.92, green: 0.92, blue: 0.93, alpha: 1) : NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1)
        caretColor = nativeForegroundColor
    }

    private func paths(_ info: NSDraggingInfo) -> [String] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { paths(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = paths(sender)
        guard !p.isEmpty else { return false }
        let special = CharacterSet(charactersIn: " \\'\"()[]{}&;|<>*?$`!#")
        send(txt: p.map { $0.unicodeScalars.map { special.contains($0) ? "\\\($0)" : "\($0)" }.joined() }.joined(separator: " ") + " ")
        window?.makeFirstResponder(self)
        return true
    }
}

/// One open session. The account can change while the tab stays put.
@MainActor @Observable final class Tab: NSObject, Identifiable, LocalProcessTerminalViewDelegate {
    enum Kind { case session, signIn, install }
    enum Phase: Equatable { case running, switching, paused, ended(Int32?) }
    nonisolated let id = UUID()
    let kind: Kind
    private(set) var cwd: String
    /// Which tool this runs; nil for Claude Code.
    let tool: Tool?
    @ObservationIgnored var started = Date.now
    var account: String
    var title: String
    var sid: String?
    var status = "idle"
    var limited = false
    /// Switch to this account once Claude finishes its current step.
    var queued: String?
    /// Waiting for a browser sign-in to this account, started with /login.
    var signingIn: String?
    @ObservationIgnored var busySince: Date?
    /// The folder this new session was started in.
    @ObservationIgnored var folder: UUID?
    var phase: Phase = .running
    var view: ClaudeTerminal
    /// The conversation view. Nil while this session is shown as a terminal, and for sign-ins and other tools.
    private(set) var chat: Chat?
    @ObservationIgnored var onEnd: ((Tab, Int32?) -> Void)?

    init(kind: Kind = .session, account: String, title: String, sid: String?, cwd: String, tool: Tool? = nil, terminal: Bool = false) {
        self.kind = kind; self.account = account; self.title = title; self.sid = sid; self.cwd = cwd; self.tool = tool
        view = ClaudeTerminal(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        super.init()
        if kind == .session, tool == nil, !terminal { useChat(true) }
    }
    /// The chat this terminal replaced, kept for its draft and settings.
    @ObservationIgnored private var hidden: Chat?
    /// Shows the same session as a chat or as a terminal. Start it again afterwards.
    func useChat(_ on: Bool) {
        guard on != (chat != nil) else { return }
        if let chat { chat.giveBack(); hidden = chat }
        chat = on ? Chat() : nil
        guard let chat else { return }
        if let hidden { chat.adopt(hidden) }
        hidden = nil
        chat.onEnd = { [weak self, weak chat] code in
            guard let self, self.chat === chat, self.phase != .switching else { return }
            chat?.giveBack()
            self.phase = .ended(code); self.onEnd?(self, code)
        }
    }
    func startChat(resume id: String?, say first: String? = nil) {
        queued = nil; signingIn = nil; busySince = nil; started = .now
        phase = .running; limited = false; status = "idle"
        chat?.start(account: account, cwd: cwd, resume: id, say: first)
    }
    /// Only before anything has been said.
    func move(to path: String) { cwd = path }

    var pid: pid_t { chat?.pid ?? view.process.shellPid }
    var isRunning: Bool { phase == .running }

    /// Runs the switcher through a login shell, so Claude gets the same PATH as in Terminal.
    /// Each step replaces the last, so the process stays the same one all the way to Claude.
    func start(_ args: [String], fresh: Bool = false) {
        queued = nil; signingIn = nil; busySince = nil; started = .now
        if fresh {
            let old = view
            old.processDelegate = nil
            view = ClaudeTerminal(frame: old.frame)
        }
        view.processDelegate = self
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_") }
        env["TERM"] = "xterm-256color"; env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["COLORFGBG"] = ClaudeTerminal.isDark(NSApp.effectiveAppearance) ? "15;0" : "0;15"
        env["TERM_PROGRAM"] = nil; env["TERM_PROGRAM_VERSION"] = nil
        phase = .running; limited = false; status = "idle"
        view.startProcess(executable: "/bin/zsh", args: ["-lic", "exec \"$0\" \"$@\"", Backend.tool] + args,
                          environment: env.map { "\($0.key)=\($0.value)" }, execName: nil, currentDirectory: Backend.home)
    }

    /// Asks the session to finish and waits for it. The conversation is already saved.
    func finish() async -> Bool {
        let p = pid
        guard p > 0, kill(p, 0) == 0 else { return true }
        kill(p, SIGTERM); chat?.hangUp()
        for i in 1...100 {
            if case .ended = phase { return true }
            if kill(p, 0) != 0 { return true }
            if i % 20 == 0 { kill(p, SIGTERM) }  // A login shell that is still starting ignores the first one.
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    nonisolated func processTerminated(source: SwiftTerm.TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            guard source === self.view else { return }
            if self.phase == .switching { return }
            self.phase = .ended(exitCode)
            self.onEnd?(self, exitCode)
        }
    }
}

/// Shows a terminal, and gives it the keyboard when its pane becomes the one in use.
struct TerminalHost: NSViewRepresentable {
    let view: ClaudeTerminal
    var focused = true

    /// Holds the terminal while it is on screen. A host that is going away must not take it back.
    final class Host: NSView {
        var terminal: ClaudeTerminal?
        var focused = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); claim() }
        func claim() {
            guard let t = terminal, window != nil, t.superview !== self else { return }
            subviews.forEach { $0.removeFromSuperview() }
            t.translatesAutoresizingMaskIntoConstraints = false
            addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: leadingAnchor), t.trailingAnchor.constraint(equalTo: trailingAnchor),
                                         t.topAnchor.constraint(equalTo: topAnchor), t.bottomAnchor.constraint(equalTo: bottomAnchor)])
            if focused { takeKeyboard() }
        }
        func takeKeyboard() { DispatchQueue.main.async { [weak self] in if let self, focused, let t = terminal, t.superview === self { window?.makeFirstResponder(t) } } }
    }
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) {
        let gained = focused && !host.focused
        host.focused = focused
        if host.terminal !== view { host.terminal = view; host.claim() }
        if gained { host.takeKeyboard() }
    }
}
