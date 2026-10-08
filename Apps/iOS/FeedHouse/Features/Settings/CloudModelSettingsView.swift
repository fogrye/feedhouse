import AuthenticationServices
import SwiftUI

/// Settings' row for the cloud model, with its state; a leaf so its stored values don't redraw Settings.
struct CloudModelSettingsRow: View {
    @AppStorage(CloudModelPreferences.kindKey) private var kind = ""
    @AppStorage(CloudModelPreferences.modelKey) private var model = ""

    var body: some View {
        NavigationLink(value: SettingsRoute.cloudModel) {
            VStack(alignment: .leading) {
                Text("Cloud Model")
                Text(kind.isEmpty ? "Off" : model.isEmpty ? "Choose a model" : model)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("settings.cloudModel")
    }
}

/// Connects a cloud model that makes chapters when this iPhone can't: Sign in with ChatGPT, or a key for any
/// OpenAI-compatible server.
struct CloudModelSettingsView: View {
    @Environment(TranscriptService.self) private var transcripts
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @AppStorage(CloudModelPreferences.kindKey) private var kind = ""
    @AppStorage(CloudModelPreferences.baseURLKey) private var baseURL = ""
    @AppStorage(CloudModelPreferences.modelKey) private var model = ""
    @AppStorage(CloudModelPreferences.alwaysUseKey) private var alwaysUse = false

    @State private var serverURL = ""
    @State private var apiKey = ""
    @State private var models: [String] = []
    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            if let kindValue = CloudModelKind(rawValue: kind) {
                connected(kindValue)
            } else {
                setup
            }
        }
        .disabled(isBusy)
        .navigationTitle("Cloud Model")
        .alert("Cloud Model", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task(id: kind) { await loadModels() }
    }

    @ViewBuilder private func connected(_ kindValue: CloudModelKind) -> some View {
        Section {
            LabeledContent("Connected to", value: kindValue == .chatGPT ? "ChatGPT"
                           : URL(string: baseURL)?.host() ?? baseURL)
            if models.isEmpty {
                TextField("Model", text: $model, prompt: Text("Model name"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("cloudModel.modelName")
            } else {
                Picker("Model", selection: $model) {
                    if !models.contains(model) { Text("Choose…").tag(model) }
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("cloudModel.model")
            }
            Toggle("Always Use the Cloud Model", isOn: $alwaysUse)
                .accessibilityIdentifier("cloudModel.alwaysUse")
        } footer: {
            Text(alwaysUse
                 ? "Chapters for episodes whose feeds have none are made by this model."
                 : "Chapters are made on this iPhone when it can. This model makes them for languages this iPhone "
                   + "can’t title or doesn’t understand, or when Apple Intelligence isn’t available.")
            + Text(" The episode’s transcript is sent to \(kindValue == .chatGPT ? "OpenAI" : "this server").")
        }

        Section {
            Button("Disconnect", role: .destructive) {
                Task {
                    do { try await client?.disconnect() } catch { errorMessage = error.localizedDescription }
                    models = []
                }
            }
            .accessibilityIdentifier("cloudModel.disconnect")
        }
    }

    @ViewBuilder private var setup: some View {
        Section {
            Button("Sign in with ChatGPT") { Task { await signInWithChatGPT() } }
                .accessibilityIdentifier("cloudModel.signInChatGPT")
        } footer: {
            Text("Uses your ChatGPT Plus or Pro plan; no API key needed.")
        }

        Section {
            TextField("Server", text: $serverURL, prompt: Text("https://openrouter.ai/api/v1"))
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("cloudModel.serverURL")
            SecureField("API Key", text: $apiKey)
                .accessibilityIdentifier("cloudModel.apiKey")
            Button("Connect") { Task { await connectAPIKey() } }
                .disabled(URL(string: serverURL)?.host() == nil || apiKey.isEmpty)
                .accessibilityIdentifier("cloudModel.connect")
        } header: {
            Text("API Key")
        } footer: {
            Text("Any OpenAI-compatible server, such as OpenAI, OpenRouter or one on your network. The key stays in "
                 + "Keychain.")
        }

        Section {
            Text("Without a cloud model, chapters are made only on this iPhone. An episode’s transcript is sent to "
                 + "the cloud model only when it makes that episode’s chapters.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var client: CloudModelClient? { transcripts.cloud }

    private func signInWithChatGPT() async {
        guard let client else { return }
        isBusy = true
        defer { isBusy = false }
        var attempt: ChatGPTSignIn?
        do {
            let signIn = try await ChatGPTSignIn.begin(client: client)
            attempt = signIn
            _ = try await webAuthenticationSession.authenticate(
                using: signIn.url, callback: .customScheme(ChatGPTSignIn.callbackScheme), additionalHeaderFields: [:]
            )
            try await signIn.finish(client: client)
        } catch ASWebAuthenticationSessionError.canceledLogin {
            attempt?.cancel()
        } catch {
            attempt?.cancel()
            errorMessage = error.localizedDescription
        }
    }

    private func connectAPIKey() async {
        guard let client, let url = URL(string: serverURL.trimmingCharacters(in: .whitespaces)) else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await client.connectAPIKey(baseURL: url, key: apiKey.trimmingCharacters(in: .whitespaces))
            apiKey = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadModels() async {
        guard let client, let kindValue = CloudModelKind(rawValue: kind) else { return }
        let base = kindValue == .chatGPT ? CloudModelPreferences.chatGPTBaseURL : URL(string: baseURL)
        guard let base else { return }
        do {
            models = try await client.listModels(kind: kindValue, baseURL: base)
        } catch {
            // A server without a model list still works; the model is typed instead.
            models = []
            if let error = error as? CloudModelError, error == .unauthorized {
                errorMessage = error.localizedDescription
            }
        }
    }
}
