import Foundation
import SwiftUI

struct GPodderSettingsView: View {
    @Environment(GPodderSyncService.self) private var sync
    @Environment(LibraryStore.self) private var library

    @State private var viewModel = GPodderSettingsViewModel()

    var body: some View {
        Group {
            if sync.isConfigured, let configuration = sync.configuration, !viewModel.isEditingConnection {
                connectedView(configuration)
            } else {
                setupView
            }
        }
        .navigationTitle("gPodder Server")
        .navigationBarTitleDisplayMode(.large)
        .alert("gPodder Sync", isPresented: $viewModel.showingError, presenting: sync.errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .task(id: sync.isSyncingSubscriptions || sync.isSyncingPlayback) {
            await viewModel.refreshStatuses(from: library)
        }
    }


    private var setupView: some View {
        Form {
            if viewModel.isEditingConnection, let current = sync.configuration {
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
                    TextField("", text: $viewModel.serverURL, prompt: Text("https://podcasts.example.net"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("sync.serverURL")
                        .disabled(viewModel.isSetupBusy(sync: sync))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Username")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("", text: $viewModel.username, prompt: Text("Your username"))
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("sync.username")
                        .disabled(viewModel.isSetupBusy(sync: sync))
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
                    viewModel.testConnection(sync: sync)
                }
                .accessibilityIdentifier("sync.test")
                .buttonStyle(.bordered)
                .disabled(!viewModel.hasValidCredentials || viewModel.isSetupBusy(sync: sync))

                Button {
                    viewModel.connect(sync: sync, library: library)
                } label: {
                    Text("Connect to gPodder")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("sync.connect")
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.hasValidCredentials || viewModel.isSetupBusy(sync: sync))
                if viewModel.isEditingConnection {
                    Button("Keep Current Server") {
                        viewModel.isEditingConnection = false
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
            TextField("", text: $viewModel.secret, prompt: Text("Stored securely"))
                .accessibilityIdentifier("sync.secret")
                .disabled(viewModel.isSetupBusy(sync: sync))
        } else {
            secureSecretField
        }
#else
        secureSecretField
#endif
    }

    private var secureSecretField: some View {
        SecureField("", text: $viewModel.secret, prompt: Text("Stored securely"))
            .textContentType(.password)
            .accessibilityIdentifier("sync.secret")
            .disabled(viewModel.isSetupBusy(sync: sync))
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
                Text(viewModel.lastSuccessfulSyncStatus)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Sync Now") {
                    viewModel.syncNow(sync: sync, library: library)
                }
                .accessibilityIdentifier("sync.now")
                .buttonStyle(.bordered)
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)

                Text("Sync Now exchanges recent changes without downloading the full server history.")
                    .foregroundStyle(.secondary)

                Button("Full Repair") {
                    viewModel.repairNow(sync: sync, library: library)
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
                if let statusLoadError = viewModel.statusLoadError {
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
                    viewModel.changeServer(configuration)
                }
                .accessibilityIdentifier("sync.changeServer")
            }
            Section {
                Button("Disconnect", role: .destructive) {
                    viewModel.disconnect(sync: sync)
                }
                .accessibilityIdentifier("sync.disconnect")
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)
            }
        }
        .listSectionSpacing(.compact)
    }

    private func domainStatus(_ domain: GPodderSyncDomain, title: String) -> some View {
        let status = viewModel.status(for: domain)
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
        } else if let message = viewModel.healthError(sync: sync) {
            Text("Configured; sync unavailable: \(message)")
                .foregroundStyle(.red)
                .accessibilityIdentifier("sync.configured.offline")
        } else {
            Text("Configured for optional sync")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("sync.configured")
        }
    }


}

#if DEBUG
#Preview("Sync Settings") {
    PreviewHost { _ in
        NavigationStack {
            GPodderSettingsView()
        }
    }
}
#endif
