import Foundation
import SwiftUI

struct GPodderSettingsView: View {
    @Environment(GPodderSyncService.self) private var sync

    @State private var serverURL = ""
    @State private var username = ""
    @State private var secret = ""
    @State private var showingError = false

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
                    SecureField("", text: $secret, prompt: Text("Stored securely"))
                        .textContentType(.password)
                        .accessibilityIdentifier("sync.secret")
                        .disabled(isSetupBusy)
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
                    guard let url = validServerURL else { return }
                    let enteredUsername = username
                    let enteredSecret = secret
                    Task {
                        await sync.connect(serverURL: url, username: enteredUsername, secret: enteredSecret)
                        showingError = !sync.isConnected && sync.errorMessage != nil
                    }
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

    private func connectedView(_ configuration: GPodderConfiguration) -> some View {
        Form {
            Section {
                Text(configuration.serverURL.host ?? configuration.serverURL.absoluteString)
                Text("Connected as \(configuration.username)")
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
                .disabled(sync.isSyncing)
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
                .disabled(sync.isSyncing)
            }
        }
        .listSectionSpacing(.compact)
    }

    private var isSetupBusy: Bool {
        sync.isConnecting || sync.isSyncing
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
        } else if sync.isSyncing {
            ProgressView("Syncing…")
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
