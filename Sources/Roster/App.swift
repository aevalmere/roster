import SwiftUI
import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: Model?
    private var clicks: Any?
    /// Clicking anywhere in a pane makes it the one in use.
    func watchClicks() {
        guard clicks == nil else { return }
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            guard let model = self?.model, model.panes.count > 1 else { return e }
            if let id = PaneMark.tab(at: e), model.tab?.id != id { model.place = .tab(id) }
            return e
        }
    }
    // Closing the window keeps sessions going; quitting ends them.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        let open = model.tabs.filter(\.isRunning)
        guard !open.isEmpty else { return .terminateNow }
        let a = NSAlert()
        a.messageText = open.count == 1 ? "Quit and close your open session?" : "Quit and close \(open.count) open sessions?"
        a.informativeText = "Anything Claude is doing right now stops. The conversations are kept, and they will be waiting here next time."
        a.addButton(withTitle: "Quit"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            open.forEach { $0.onEnd = nil }
            for t in open { _ = await t.finish() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main struct RosterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = Model()
    @AppStorage(Notifier.key) private var notify = true
    var body: some Scene {
        Window("Roster", id: "main") {
            ContentView(model: model)
                .onAppear { delegate.model = model; delegate.watchClicks() }
                .task { await model.watch() }
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession() }.keyboardShortcut("n").disabled(model.account == nil)
                Button("New Session in Folder…") { model.newSessionInFolder() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.account == nil)
                Button("Refresh") { Task { await model.refresh() } }.keyboardShortcut("r")
            }
            CommandGroup(replacing: .saveItem) {
                Button(model.tab == nil ? "Close Window" : "Close Session") {
                    if let t = model.tab { model.requestClose(t) } else { NSApp.keyWindow?.performClose(nil) }
                }
                .keyboardShortcut("w")
            }
            CommandMenu("Session") {
                Button("Next Session") { model.step(1) }.keyboardShortcut("]", modifiers: [.command, .shift]).disabled(model.tabs.isEmpty)
                Button("Previous Session") { model.step(-1) }.keyboardShortcut("[", modifiers: [.command, .shift]).disabled(model.tabs.isEmpty)
                Button("Overview") { model.place = .overview }.keyboardShortcut("l")
                Divider()
                Button(model.tab?.chat == nil ? "Show as Chat" : "Show as Terminal") { if let t = model.tab { Task { await model.show(t, asChat: t.chat == nil) } } }
                    .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(model.tab?.kind != .session || model.tab?.tool != nil || model.tab?.status != "idle")
                Button("Rename Session…") { if let s = model.tab?.sid { model.naming = .session(s) } }.disabled(model.tab?.sid == nil)
                Button("Pin or Unpin Session") { if let s = model.tab?.sid { model.library.togglePin([s]) } }.disabled(model.tab?.sid == nil)
                Divider()
                ForEach(Array(model.tabs.prefix(9).enumerated()), id: \.element.id) { i, t in
                    Button(t.title) { model.place = .tab(t.id) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
                Divider()
                Toggle("Notify Me When Claude Needs Me", isOn: $notify)
            }
            CommandGroup(before: .toolbar) {
                Button("Add Pane") { model.split() }.keyboardShortcut("d").disabled(model.tab == nil || model.panes.count >= Model.maxPanes)
                Button("Close Pane") { if let p = model.panes.first(where: { $0.id == model.focus }) { model.closePane(p) } }
                    .keyboardShortcut("d", modifiers: [.command, .shift]).disabled(model.panes.count < 2)
                Button("Next Pane") { model.stepPane(1) }.keyboardShortcut("]", modifiers: [.command, .option]).disabled(model.panes.count < 2)
                Button("Previous Pane") { model.stepPane(-1) }.keyboardShortcut("[", modifiers: [.command, .option]).disabled(model.panes.count < 2)
                Picker("Arrange Panes", selection: $model.arrangement) { ForEach(Arrangement.allCases) { Text($0.rawValue).tag($0) } }
                Divider()
                Button("Bigger Text") { model.zoom(1) }.keyboardShortcut("+")
                Button("Smaller Text") { model.zoom(-1) }.keyboardShortcut("-")
                Button("Default Text Size") { model.zoom(nil) }.keyboardShortcut("0")
                Divider()
            }
        }
    }
}
