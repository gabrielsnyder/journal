import SwiftUI

@main
struct JournalApp: App {
    private let env = AppEnvironment.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(env.store)
                .environment(env.player)
                .modelContainer(env.store.container)
        }
    }
}

/// Launching the app is starting to write: the root is the editor itself.
/// The timeline and settings are one tap away, never in the way.
struct RootView: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var session = AppEnvironment.shared.continuingSession()
    @State private var voice = VoiceCapture()
    @State private var showTimeline = false

    var body: some View {
        NavigationStack {
            EditorView(session: session,
                       onRetryClip: { clipID in
                           Task { await voice.retry(clipID: clipID, session: session, store: store) }
                       },
                       accessory: { VoiceControls(voice: voice, session: session) })
                .id(session.id)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showTimeline = true } label: {
                            Image(systemName: "list.bullet")
                        }
                        .accessibilityLabel("Entries")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { startNewEntry() } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel("New entry")
                        .disabled(session.content.isEmpty || voice.phase != .idle)
                    }
                }
        }
        .sheet(isPresented: $showTimeline) {
            NavigationStack {
                TimelineView(selectedID: session.record?.entryID) { record in
                    open(record)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink { SettingsView() } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showTimeline = false }
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                // Pick up a key that iCloud Keychain delivered while away.
                store.reloadKeys()
                // Coming back after a while gets a fresh page; coming back
                // quickly continues where you were.
                if session.record != nil, voice.phase == .idle,
                   !EntryRules.shouldContinue(lastEdited: session.lastEdited, now: .now) {
                    startNewEntry()
                }
            case .inactive, .background:
                session.saveNow()
            @unknown default:
                break
            }
        }
    }

    private func startNewEntry() {
        session.finish()
        session = AppEnvironment.shared.newSession()
    }

    private func open(_ record: EntryRecord) {
        showTimeline = false
        guard record.entryID != session.record?.entryID else { return }
        session.finish()
        session = AppEnvironment.shared.newSession(for: record)
    }
}
