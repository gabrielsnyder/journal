import SwiftUI
import AppKit
import Carbon.HIToolbox

@main
struct JournalMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let env = AppEnvironment.shared

    var body: some Scene {
        WindowGroup("Journal") {
            MacRootView()
                .environment(env.store)
                .environment(env.player)
                .modelContainer(env.store.container)
        }

        MenuBarExtra("Journal", systemImage: "book.closed") {
            Button("New Entry") { QuickCaptureController.shared.show() }
                .keyboardShortcut("j", modifiers: [.command, .option])
            Divider()
            Button("Quit Journal") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }

        Settings {
            NavigationStack { SettingsView() }
                .environment(env.store)
                .modelContainer(env.store.container)
                .frame(width: 520, height: 600)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { QuickCaptureController.shared.registerHotKey() }
    }
}

/// The full journal: timeline on the left, the open entry on the right.
struct MacRootView: View {
    @State private var session = AppEnvironment.shared.newSession()

    var body: some View {
        NavigationSplitView {
            TimelineView(selectedID: session.record?.entryID) { record in
                guard record.entryID != session.record?.entryID else { return }
                session.finish()
                session = AppEnvironment.shared.newSession(for: record)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
            .toolbar {
                Button {
                    session.finish()
                    session = AppEnvironment.shared.newSession()
                } label: {
                    Label("New Entry", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n")
            }
        } detail: {
            EditorView(session: session)
                .id(session.id)
                .frame(minWidth: 420, minHeight: 360)
        }
    }
}

// MARK: - Quick capture

/// ⌥⌘J from anywhere opens a small floating page. Type, then press Esc to
/// tuck it away (it's already saved) or ⌘↩ to finish the entry so the next
/// open starts fresh.
@MainActor
final class QuickCaptureController: NSObject, NSWindowDelegate {
    static let shared = QuickCaptureController()

    private var panel: NSPanel?
    private var session: EditorSession?
    private var hotKey: HotKey?

    func registerHotKey() {
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in
            self?.toggle()
        }
    }

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    func show() {
        let env = AppEnvironment.shared
        // Keep the page you were on if you were just writing in it.
        if let session, session.record != nil,
           EntryRules.shouldContinue(lastEdited: session.lastEdited, now: .now) {
            // continue
        } else {
            session?.finish()
            session = env.newSession()
        }
        guard let session else { return }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let root = QuickCaptureView(session: session,
                                    onHide: { [weak self] in self?.hide() },
                                    onDone: { [weak self] in self?.done() })
            .environment(env.store)
            .environment(env.player)
        panel.contentView = NSHostingView(rootView: root)
        if !panel.isVisible { panel.center() }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        session?.saveNow()
        panel?.orderOut(nil)
    }

    func done() {
        session?.finish()
        session = nil
        panel?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        session?.saveNow()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "New Entry"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        return panel
    }
}

struct QuickCaptureView: View {
    let session: EditorSession
    let onHide: () -> Void
    let onDone: () -> Void

    var body: some View {
        EditorView(session: session)
            .padding(.top, 20)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text("Esc to hide · ⌘↩ to finish")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("Finish", action: onDone)
                        .keyboardShortcut(.return, modifiers: .command)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .onExitCommand(perform: onHide)
    }
}

// MARK: - Global hot key

/// A system-wide shortcut via Carbon's RegisterEventHotKey, which needs no
/// Accessibility permission (unlike an event tap).
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: @MainActor () -> Void

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { hotKey.action() } }
            return noErr
        }, 1, &eventType, context, &handlerRef)

        let id = EventHotKeyID(signature: OSType(0x4A524E4C), id: 1)   // 'JRNL'
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
