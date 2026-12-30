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
                    LabeledContent("Current", value: "\(current.username) @ \(current.serverURL.host ?? current.serverURL.absoluteString)")
                        .accessibilityIdentifier("sync.currentServer")
                }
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
                Text("Syncs subscriptions and listening progress with a gPodder-compatible server. Credentials stay in Keychain.")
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
                LabeledContent("Server", value: configuration.serverURL.host ?? configuration.serverURL.absoluteString)
                LabeledContent("Account", value: configuration.username)
                syncHealth
            }

            Section {
                domainStatus(.subscriptions, title: "Subscriptions")
                domainStatus(.playback, title: "Listening")
                if let statusLoadError = viewModel.statusLoadError {
                    Text(statusLoadError)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button("Sync Now") {
                    viewModel.syncNow(sync: sync, library: library)
                }
                .accessibilityIdentifier("sync.now")
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)

                Button("Full Repair") {
                    viewModel.repairNow(sync: sync, library: library)
                }
                .accessibilityIdentifier("sync.repair")
                .disabled(sync.isSyncingSubscriptions || sync.isSyncingPlayback)
            } footer: {
                Text("Full Repair re-reads the whole server history. It also runs automatically while charging.")
            }

            if sync.queueSync.isOwner == false {
                Section {
                    Button("Use This iPhone’s Up Next") {
                        Task { await sync.queueSync.takeOver() }
                    }
                    .accessibilityIdentifier("sync.queue.takeOver")
                    .disabled(sync.queueSync.isTakingOver)
                } footer: {
                    Text(sync.queueSync.takeoverFailed
                        ? "Couldn’t reach the server. Try again."
                        : "The web player shows Up Next from another device. Switch it to this iPhone’s.")
                }
            }

            Section {
                Button("Change Server") {
                    viewModel.changeServer(configuration)
                }
                .accessibilityIdentifier("sync.changeServer")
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
        return VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title, value: viewModel.workSummary(for: status))
                .accessibilityIdentifier("sync.\(domain.rawValue).work")
            if let error = status?.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("sync.\(domain.rawValue).error")
            }
        }
    }

    @ViewBuilder
    private var syncHealth: some View {
        if sync.isConnecting {
            ProgressView("Connecting…")
                .accessibilityIdentifier("sync.connecting")
        } else if sync.isSyncingSubscriptions || sync.isSyncingPlayback {
            LabeledContent("Status") { ProgressView() }
                .accessibilityIdentifier("sync.syncing")
        } else if let message = viewModel.healthError(sync: sync) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityIdentifier("sync.configured.offline")
        } else {
            LabeledContent("Last Synced", value: viewModel.lastSuccessfulSyncStatus)
                .accessibilityIdentifier("sync.configured")
            if let capabilities = sync.feedHouseServer?.capabilities {
                LabeledContent("FeedHouse Server", value: Self.featureSummary(capabilities))
                    .accessibilityIdentifier("sync.feedhouse")
            }
        }
    }

    private static func featureSummary(_ capabilities: Set<String>) -> String {
        let names = [("transcripts", "Transcripts"), ("chapters", "Chapters"), ("segments", "Ads"), ("queue", "Up Next")]
            .filter { capabilities.contains($0.0) }
            .map(\.1)
        return names.isEmpty ? "Connected" : names.joined(separator: ", ")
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
