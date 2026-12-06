import SwiftUI

struct SettingsView: View {
    @Environment(JournalStore.self) private var store
    @State private var showRecoveryKey = false
    @State private var importText = ""
    @State private var importMessage: String?

    var body: some View {
        Form {
            Section {
                NavigationLink("Import From Another App") { ImportView() }
            }

            Section {
                LabeledContent("Storage", value: store.syncMode.label)
            } header: {
                Text("Sync")
            } footer: {
                Text("Entries sync through your private iCloud database. They are encrypted on this device first, so iCloud stores only ciphertext.")
            }

            Section {
                LabeledContent("Keys on this device", value: "\(store.keyring.count)")
                if let problem = store.keyProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
                Button(showRecoveryKey ? "Hide Recovery Key" : "Show Recovery Key") {
                    showRecoveryKey.toggle()
                }
                if showRecoveryKey {
                    ForEach(store.keyring.all, id: \.id) { key in
                        Text(key.recoveryString)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Encryption")
            } footer: {
                Text("The key lives in iCloud Keychain, which keeps it on your devices only. Save the recovery key in your password manager: if every copy of the key is lost, the journal cannot be read by anyone, including you.")
            }

            Section {
                TextField("jk1-…", text: $importText)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Add Key") {
                    do {
                        try store.importRecoveryKey(importText)
                        importText = ""
                        importMessage = "Key added."
                    } catch {
                        importMessage = error.localizedDescription
                    }
                }
                .disabled(importText.isEmpty)
                if let importMessage {
                    Text(importMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Restore From Recovery Key")
            }

            Section("Weather") {
                Link(destination: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!) {
                    Label("Weather data from Apple Weather", systemImage: "cloud.sun")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}
