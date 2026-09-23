import Foundation
import SwiftUI

struct GPodderSettingsView: View {
    @Environment(GPodderSyncService.self) private var sync

    @State private var serverURL = ""
    @State private var username = ""
    @State private var showingError = false
    @State private var secret = ""
    @State private var showingConnectionStrategy = false

    var body: some View {
        Group {
            if sync.isConnected, let configuration = sync.configuration {
                connectedView(configuration)
            } else {
                setupView
            }
        }
        .navigationTitle("gPodder Server")
        .navigationBarTitleDisplayMode(.large)
        .alert("gPodder Sync", isPresented: $showingError, presenting: sync.errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .confirmationDialog("Choose Connection Strategy", isPresented: $showingConnectionStrategy) {
            Button("Use Server State", role: .destructive) {
                connect(strategy: .useServer)
            }
            Button("Merge With This iPhone") {
                connect(strategy: .merge)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Replace subscriptions and listening progress on this iPhone. Downloads and queue stay here.\n\n" +
                    "Keep subscriptions from both. Server listening progress wins where it exists."
            )
        }
    }

    private func connect(strategy: GPodderConnectionStrategy) {
        guard let url = validServerURL else { return }
        let enteredUsername = username
        let enteredSecret = secret
        Task {
            await sync.connect(
                serverURL: url,
                username: enteredUsername,
                secret: enteredSecret,
                strategy: strategy
            )
            showingError = !sync.isConnected && sync.errorMessage != nil
        }
    }

    private var setupView: some View {
        Form {
            Section {
                Text("Sync subscriptions, playback progress, and episode state with a gPodder-compatible server.")
                    .foregroundStyle(.secondary)
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Server URL")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("", text: $serverURL, prompt: Text("https://podcasts.example.net"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("sync.serverURL")
                        .disabled(isSetupBusy)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Username")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("", text: $username, prompt: Text("Your username"))
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("sync.username")
                        .disabled(isSetupBusy)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Password or app token")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    secretField
                }
            } footer: {
                Text("Credentials are stored securely in Keychain.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if sync.isConnecting {
                    ProgressView("Connecting…")
                }

                Button("Test Connection") {
                    guard let url = validServerURL else { return }
                    let enteredUsername = username
                    let enteredSecret = secret
                    Task {
                        await sync.testConnection(serverURL: url, username: enteredUsername, secret: enteredSecret)
                        showingError = !sync.isConnected && sync.errorMessage != nil
                    }
                }
                .accessibilityIdentifier("sync.test")
                .buttonStyle(.bordered)
                .disabled(!hasValidCredentials || isSetupBusy)

                Button {
                    showingConnectionStrategy = true
                } label: {
                    Text("Connect to gPodder")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("sync.connect")
                .buttonStyle(.borderedProminent)
                .disabled(!hasValidCredentials || isSetupBusy)
            }
        }
        .listSectionSpacing(.compact)
    }

    @ViewBuilder
    private var secretField: some View {
#if DEBUG
        if UITestFixtureCatalog.currentScenario != nil {
            TextField("", text: $secret, prompt: Text("Stored securely"))
                .accessibilityIdentifier("sync.secret")
                .disabled(isSetupBusy)
        } else {
            secureSecretField
        }
#else
        secureSecretField
#endif
    }

    private var secureSecretField: some View {
        SecureField("", text: $secret, prompt: Text("Stored securely"))
            .textContentType(.password)
            .accessibilityIdentifier("sync.secret")
            .disabled(isSetupBusy)
    }

    private func connectedView(_ configuration: GPodderConfiguration) -> some View {
        Form {
            Section {
                Text(configuration.serverURL.host ?? configuration.serverURL.absoluteString)
                Text("Connected as \(configuration.username)")
                    .foregroundStyle(.secondary)
                Text(
                    "Subscriptions and listening progress sync. Downloads, queue, playback "
                        + "settings, and files stay on this iPhone."
                )
                    .foregroundStyle(.secondary)
                syncHealth
                Text(lastSuccessfulSyncStatus)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Sync Now") {
                    Task { await sync.syncNow() }
                }
                .accessibilityIdentifier("sync.now")
                .buttonStyle(.bordered)
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)
            }

            Section("SYNC OPTIONS") {
                Text("Subscriptions")
                Text("Playback progress and episode state")
            }

            Section {
                Text("Downloads remain on this iPhone.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Disconnect", role: .destructive) {
                    Task {
                        await sync.disconnect()
                        secret = ""
                    }
                }
                .accessibilityIdentifier("sync.disconnect")
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)
            }
        }
        .listSectionSpacing(.compact)
    }

    private var isSetupBusy: Bool {
        sync.isConnecting || sync.isSyncingSubscriptions || sync.isSyncingPlayback
    }

    private var hasValidCredentials: Bool {
        validServerURL != nil && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var validServerURL: URL? {
        guard let url = URL(string: serverURL), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else {
            return nil
        }
        return url
    }

    @ViewBuilder
    private var syncHealth: some View {
        if sync.isConnecting {
            ProgressView("Connecting…")
                .accessibilityIdentifier("sync.connecting")
        } else if sync.isSyncingSubscriptions || sync.isSyncingPlayback {
            VStack(alignment: .leading) {
                if sync.isSyncingSubscriptions { Text("Syncing subscriptions…") }
                if sync.isSyncingPlayback { Text("Syncing listening progress…") }
            }
            .accessibilityIdentifier("sync.syncing")
        } else if let message = sync.errorMessage {
            Text(message)
                .foregroundStyle(.red)
                .accessibilityIdentifier("sync.failed")
        } else {
            Text("Connected")
                .foregroundStyle(.green)
                .accessibilityIdentifier("sync.connected")
        }
    }

    private var lastSuccessfulSyncStatus: String {
        guard let date = sync.lastSuccessfulSync else { return "Last successful sync: Never" }
        let day = Calendar.current.isDateInToday(date) ? "today" : date.formatted(date: .abbreviated, time: .omitted)
        return "Last successful sync: \(day) at \(date.formatted(date: .omitted, time: .shortened))"
    }

}
