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
@MainActor final class Tab: NSObject, ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    enum Kind { case session, signIn, install }
    enum Phase: Equatable { case running, switching, paused, ended(Int32?) }
    nonisolated let id = UUID()
    let kind: Kind
    let cwd: String
    /// Which tool this runs; nil for Claude Code.
    let tool: Tool?
    var started = Date.now
    @Published var account: String
    @Published var title: String
    @Published var sid: String?
    @Published var status = "idle"
    @Published var limited = false
    /// Switch to this account once Claude finishes its current step.
    @Published var queued: String?
    /// Waiting for a browser sign-in to this account, started with /login.
    @Published var signingIn: String?
    var busySince: Date?
    @Published var phase: Phase = .running
    @Published var view: ClaudeTerminal
    var onEnd: ((Tab, Int32?) -> Void)?

    init(kind: Kind = .session, account: String, title: String, sid: String?, cwd: String, tool: Tool? = nil) {
        self.kind = kind; self.account = account; self.title = title; self.sid = sid; self.cwd = cwd; self.tool = tool
        view = ClaudeTerminal(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        super.init()
    }

    var pid: pid_t { view.process.shellPid }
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
        kill(p, SIGTERM)
        for _ in 0..<100 {
            if case .ended = phase { return true }
            if kill(p, 0) != 0 { return true }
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

struct TerminalHost: NSViewRepresentable {
    let view: ClaudeTerminal
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ host: NSView, context: Context) {
        guard view.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor), view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor), view.bottomAnchor.constraint(equalTo: host.bottomAnchor)])
        DispatchQueue.main.async { [weak view] in if let view { view.window?.makeFirstResponder(view) } }
    }
}
