import Foundation
import SwiftUI

struct GPodderSettingsView: View {
    @Environment(GPodderSyncService.self) private var sync
    @Environment(LibraryStore.self) private var library

    @State private var serverURL = ""
    @State private var username = ""
    @State private var showingError = false
    @State private var secret = ""
    @State private var domainStatuses: [SyncDomainStatus] = []
    @State private var statusLoadError: String?
    @State private var isEditingConnection = false

    var body: some View {
        Group {
            if sync.isConfigured, let configuration = sync.configuration, !isEditingConnection {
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
        .task(id: sync.isSyncingSubscriptions || sync.isSyncingPlayback) {
            await refreshStatuses()
        }
    }

    private func refreshStatuses() async {
        do {
            domainStatuses = try await library.syncDomainStatuses()
            statusLoadError = nil
        } catch {
            statusLoadError = error.localizedDescription
        }
    }

    private func connect() {
        guard let url = validServerURL else { return }
        let enteredUsername = username
        let enteredSecret = secret
        Task {
            await sync.connect(serverURL: url, username: enteredUsername, secret: enteredSecret)
            await refreshStatuses()
            showingError = sync.errorMessage != nil
            if sync.errorMessage == nil {
                isEditingConnection = false
            }
        }
    }

    private var setupView: some View {
        Form {
            if isEditingConnection, let current = sync.configuration {
                Section {
                    Text("Current server: \(current.username) at \(current.serverURL.host ?? current.serverURL.absoluteString)")
                        .accessibilityIdentifier("sync.currentServer")
                    Text("If a new connection fails, this account and the local library remain available.")
                        .foregroundStyle(.secondary)
                }
            }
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
                        showingError = sync.errorMessage != nil
                    }
                }
                .accessibilityIdentifier("sync.test")
                .buttonStyle(.bordered)
                .disabled(!hasValidCredentials || isSetupBusy)

                Button(action: connect) {
                    Text("Connect to gPodder")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("sync.connect")
                .buttonStyle(.borderedProminent)
                .disabled(!hasValidCredentials || isSetupBusy)
                if isEditingConnection {
                    Button("Keep Current Server") {
                        isEditingConnection = false
                    }
                    .accessibilityIdentifier("sync.keepCurrent")
                }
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
                Text("Configured as \(configuration.username)")
                    .foregroundStyle(.secondary)
                Text(
                    "Subscriptions and listening progress sync when the server is available. Downloads, "
                        + "queue, playback settings, and files stay on this iPhone."
                )
                    .foregroundStyle(.secondary)
                syncHealth
                Text(lastSuccessfulSyncStatus)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Sync Now") {
                    Task {
                        await sync.syncNow()
                        await refreshStatuses()
                    }
                }
                .accessibilityIdentifier("sync.now")
                .buttonStyle(.bordered)
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)

                Text("Sync Now exchanges recent changes without downloading the full server history.")
                    .foregroundStyle(.secondary)

                Button("Full Repair") {
                    Task {
                        await sync.repairNow()
                        await refreshStatuses()
                    }
                }
                .accessibilityIdentifier("sync.repair")
                .buttonStyle(.bordered)
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)

                Text("Full Repair checks complete subscriptions and listening history. It may use more battery and data; automatic repairs wait for external power.")
                    .foregroundStyle(.secondary)
            }

            Section("SYNC STATUS") {
                domainStatus(.subscriptions, title: "Subscriptions")
                domainStatus(.playback, title: "Listening")
                if let statusLoadError {
                    Text("Could not load sync status: \(statusLoadError)")
                        .foregroundStyle(.red)
                }
            }

            Section {
                Text("Downloads remain on this iPhone.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Change Server") {
                    serverURL = configuration.serverURL.absoluteString
                    username = configuration.username
                    secret = ""
                    isEditingConnection = true
                }
                .accessibilityIdentifier("sync.changeServer")
            }
            Section {
                Button("Disconnect", role: .destructive) {
                    Task {
                        await sync.disconnect()
                        domainStatuses = []
                        secret = ""
                    }
                }
                .accessibilityIdentifier("sync.disconnect")
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)
            }
        }
        .listSectionSpacing(.compact)
    }

    private func domainStatus(_ domain: GPodderSyncDomain, title: String) -> some View {
        let status = domainStatuses.first { $0.domain == domain }
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
            if let status {
                Text("Pending: \(status.pendingCount) · Blocked: \(status.blockedCount)")
                    .accessibilityIdentifier("sync.\(domain.rawValue).work")
                if let error = status.errorMessage {
                    Text(error)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("sync.\(domain.rawValue).error")
                }
                if let retry = status.retryAt {
                    Text("Next retry: \(retry.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                if let last = status.lastSuccessfulAt {
                    Text("Last exchange: \(last.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Last exchange: Never")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Status unavailable")
                    .foregroundStyle(.secondary)
            }
        }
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
              ["http", "https"].contains(scheme), url.host != nil,
              url.user == nil, url.password == nil else {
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
        } else if let message = sync.errorMessage ?? domainStatuses.compactMap(\.errorMessage).first {
            Text("Configured; sync unavailable: \(message)")
                .foregroundStyle(.red)
                .accessibilityIdentifier("sync.configured.offline")
        } else {
            Text("Configured for optional sync")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("sync.configured")
        }
    }

    private var lastSuccessfulSyncStatus: String {
        guard domainStatuses.count == 2,
              let subscription = domainStatuses.first(where: { $0.domain == .subscriptions })?.lastSuccessfulAt,
              let playback = domainStatuses.first(where: { $0.domain == .playback })?.lastSuccessfulAt else {
            return "Last successful exchange of both domains: Never"
        }
        let date = min(subscription, playback)
        return "Last successful exchange of both domains: \(date.formatted(date: .abbreviated, time: .shortened))"
    }

}
