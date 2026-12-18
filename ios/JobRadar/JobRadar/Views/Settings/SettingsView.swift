import AppIntents
import ReplayKit
import SwiftUI
import UniformTypeIdentifiers

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    static let storageKey = "orbit.appearance"
}

/// Clean, native Settings / profile area.
struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    @AppStorage("dailyBriefEnabled") private var dailyBriefEnabled = true
    @AppStorage(AppConfig.openAIModelPreferenceKey)
    private var selectedTextModel = AppConfig.bundledOpenAIModel
    @AppStorage(AppConfig.openAIRealtimeModelPreferenceKey)
    private var selectedRealtimeModel = AppConfig.bundledOpenAIRealtimeModel
    @AppStorage("orbit.ai.healthContextEnabled") private var shareHealthWithAssistant = false
    @State private var adminPassword = ""
    @State private var webSearchKey = ""
    @State private var webSearchStatus = ""
    @State private var showDisconnectConfirm = false
    @State private var showChatGPTSheet = false
    @ObservedObject private var carPlayVideos = OrbitCarPlayVideoLibrary.shared
    @State private var showCarPlayVideoImporter = false
    @State private var carPlayVideoURL = ""
    @State private var carPlayVideoError = ""
    @State private var showCarPlayVideoError = false
    /// False beside the iPad sidebar, where Settings isn't a sheet.
    var showsDoneButton = true

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                emailSection
                servicesSection
                if !DeviceProfile.isPad {
                    carPlaySection
                    carPlayVideoSection
                }
                chatSection
                aiSection
                siriSection
                notificationsSection
                appearanceSection
                serverSection
                privacySection
                aboutSection
                dangerSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .sheet(isPresented: $showChatGPTSheet) { ConnectChatGPTView().environmentObject(app) }
            .fileImporter(isPresented: $showCarPlayVideoImporter, allowedContentTypes: [.movie]) { result in
                do {
                    try carPlayVideos.addFile(result.get())
                } catch let error as CocoaError where error.code == .userCancelled {
                    // Closing Files without choosing a video is not an error.
                } catch {
                    showVideoError(error)
                }
            }
            .alert("CarPlay Videos", isPresented: $showCarPlayVideoError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(carPlayVideoError)
            }
            .onAppear {
                adminPassword = KeychainStore.get(KeychainKeys.adminPassword) ?? ""
                webSearchKey = ""
                webSearchStatus = KeychainStore.get(OrbitWebSearch.keychainKey) == nil ? "Not configured" : "Key saved on this device"
                if selectedTextModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selectedTextModel = AppConfig.bundledOpenAIModel
                }
                if selectedRealtimeModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selectedRealtimeModel = AppConfig.bundledOpenAIRealtimeModel
                }
            }
            .confirmationDialog("Disconnect account?", isPresented: $showDisconnectConfirm, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    Task { await app.disconnectAccount(); dismiss() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes connected accounts and local credentials from this \(DeviceProfile.name), then signs you out of \(AppConfig.appName).")
            }
        }
    }

    // MARK: Account

    private var accountSection: some View {
        Section("Account") {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(AppTheme.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.user?.fullName.isEmpty == false ? app.user!.fullName : "Signed in")
                        .font(.headline)
                    Text(app.user?.email ?? "").font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }
            LabeledContent("Signed in with", value: "Google")
        }
    }

    // MARK: Email accounts

    private var emailSection: some View {
        Section("Email Accounts") {
            ForEach(app.emailAccounts) { account in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(account.email, systemImage: account.provider.systemImage).foregroundStyle(AppTheme.primaryText)
                        .font(.subheadline)
                        Text(account.isPrimaryIdentity ? "Primary identity · \(account.provider.label)" : account.provider.label)
                            .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        if account.provider == .gmail { app.removeGmailAccount(account) }
                        else { app.removeOutlookAccount(account) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                }
            }
            if !app.gmailAccounts.contains(where: { $0.userID == app.user?.userID }) {
                Button { Task { await app.connectGmailAccount() } } label: {
                    Label("Connect primary Gmail", systemImage: "person.crop.circle.badge.checkmark")
                }
            }
            Button { Task { await app.connectAdditionalGmailAccount() } } label: {
                Label("Add another Gmail", systemImage: "person.crop.circle.badge.plus")
            }
            Button { Task { await app.connectOutlookAccount() } } label: {
                Label("Add Outlook / Microsoft 365", systemImage: "building.2")
            }
            Text("Orbit scans every connected inbox through one read-only pipeline. Adding Gmail or Outlook never changes your main Orbit identity.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            if AppConfig.microsoftClientID == nil {
                Label("Outlook setup requires a Microsoft Entra public-client ID in project.yml.", systemImage: "wrench.and.screwdriver")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
    }

    // MARK: Connected services

    private var servicesSection: some View {
        Section("Connected Services") {
            HStack {
                Label("Banks & credit cards", systemImage: "creditcard").foregroundStyle(AppTheme.primaryText)
                Spacer()
                Button(financeStatusTitle) {
                    app.selectedTab = .finance
                    dismiss()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(app.finance.isConnected ? AppTheme.success : AppTheme.primaryText)
            }
            Text("Connect multiple institutions through Plaid, then view balances, card debt, inflow and outflow in Finance.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            serviceRow("Google Calendar", systemImage: "g.circle", connected: app.connections.googleCalendarConnected,
                       connect: { await app.connectCalendar() }, disconnect: { app.disconnectCalendarProvider(.google) })
            serviceRow("Apple Calendar", systemImage: "apple.logo", connected: app.connections.appleCalendarConnected,
                       connect: { await app.connectAppleCalendar() }, disconnect: { app.disconnectCalendarProvider(.apple) })
            serviceRow("Outlook Calendar", systemImage: "building.2", connected: app.connections.outlookCalendarConnected,
                       connect: { await app.connectOutlookCalendar() }, disconnect: { app.disconnectCalendarProvider(.outlook) })
            Text("To Do is now one list: items without a date stay local, while items with a date and time create a linked Apple Calendar event and sync edits both ways.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            serviceRow("Apple Health", systemImage: "heart", connected: app.connections.healthConnected,
                       connect: { await app.connectHealth() }, disconnect: { app.disconnectHealth() })
            Text("On your \(DeviceProfile.name), approve the Health categories you want Orbit to read. Orbit never writes health data.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
        }
    }

    private var financeStatusTitle: String {
        if app.finance.isConnected { return "Connected" }
        return app.finance.isBackendConfigured ? "Connect" : "Setup needed"
    }

    private func serviceRow(_ title: String, systemImage: String, connected: Bool,
                            connect: @escaping () async -> Void, disconnect: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: systemImage).foregroundStyle(AppTheme.primaryText)
            Spacer()
            if connected {
                Menu {
                    Button("Disconnect", role: .destructive, action: disconnect)
                } label: {
                    Text("Connected").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.success)
                }
            } else {
                Button("Connect") { Task { await connect() } }
                    .font(.caption.weight(.semibold))
            }
        }
    }

    // MARK: CarPlay screen mirror

    private var carPlaySection: some View {
        Section {
            HStack(spacing: AppTheme.Spacing.md) {
                Label("Screen broadcast", systemImage: "rectangle.on.rectangle")
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                OrbitScreenBroadcastPicker()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Start or stop Orbit Screen Broadcast")
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                LabeledContent("Status", value: mirrorStatus)
                    .font(.caption)
            }
        } header: {
            Text("CarPlay Screen Mirror")
        } footer: {
            Text("Connect CarPlay, tap the broadcast button and choose Orbit Screen Broadcast. Then open Orbit Video on the car display and choose Mirror iPhone Screen. The image fills the car display without stretching; portrait screens are cropped at the top and bottom. iOS requires screen-capture approval. Protected video may appear black.")
        }
    }

    private var mirrorStatus: String {
        if OrbitMirrorShared.isBroadcastPaused { return "Paused" }
        if OrbitMirrorShared.isBroadcastActive { return "Broadcasting" }
        return "Off"
    }

    private var carPlayVideoSection: some View {
        Section {
            Button {
                showCarPlayVideoImporter = true
            } label: {
                Label("Import video from Files", systemImage: "square.and.arrow.down")
            }

            TextField("HTTPS HLS/MP4 or local HTTP URL", text: $carPlayVideoURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save video link") {
                do {
                    try carPlayVideos.addStream(carPlayVideoURL)
                    carPlayVideoURL = ""
                } catch {
                    showVideoError(error)
                }
            }
            .disabled(carPlayVideoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            ForEach(carPlayVideos.videos) { video in
                HStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: video.isImportedFile ? "film" : "link")
                        .foregroundStyle(AppTheme.secondaryText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).lineLimit(1)
                        Text(video.isImportedFile ? "On this iPhone" : (video.playbackURL.host ?? "Video link"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        carPlayVideos.remove(video)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(video.title)")
                }
            }
            if let error = carPlayVideos.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(AppTheme.destructive)
            }
        } header: {
            Text("CarPlay Videos")
        } footer: {
            Text("Choose an imported video or direct media link in Orbit Video on CarPlay. Landscape videos fill the car display when CarPlay video is available; webpage links will not play.")
        }
    }

    private func showVideoError(_ error: Error) {
        carPlayVideoError = error.localizedDescription
        showCarPlayVideoError = true
    }

    // MARK: Orbit Chat

    private var chatSection: some View {
        Section {
            NavigationLink {
                ChatModelSettingsView()
            } label: {
                LabeledContent("Model") {
                    ChatModelSummary(localModel: app.localModel)
                }
            }
            SecureField("Brave Search API key", text: $webSearchKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save web search key") {
                let key = webSearchKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { return }
                if KeychainStore.set(key, for: OrbitWebSearch.keychainKey) {
                    webSearchKey = ""
                    webSearchStatus = "Key saved on this device"
                } else {
                    webSearchStatus = "Could not save key"
                }
            }
            .disabled(webSearchKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Remove web search key", role: .destructive) {
                KeychainStore.remove(OrbitWebSearch.keychainKey)
                webSearchKey = ""
                webSearchStatus = "Not configured"
            }
            Text(webSearchStatus).font(.caption)
            Link("Get a Brave Search API key", destination: URL(string: "https://api-dashboard.search.brave.com/")!)
            Text("Use /search followed by a public query in local chat. The query goes to Brave; don't include personal information. Your Orbit data and chat history are not sent to Brave.")
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
        } header: {
            Text("Orbit Chat")
        } footer: {
            Text(app.assistantEngine == .onDevice
                ? "Typed chat runs on this \(DeviceProfile.name) with an open model. Your Orbit data and ordinary chat stay on-device. Explicit web searches require internet access and send the public query to Brave. Live voice still uses OpenAI."
                : "Typed chat uses your OpenAI key. Choose its model and how long it thinks here or from the chat.")
        }
    }

    // MARK: AI

    private var aiSection: some View {
        Section("AI") {
            HStack {
                Label("OpenAI processing", systemImage: "sparkles").foregroundStyle(AppTheme.primaryText)
                Spacer()
                if app.connections.aiConnected {
                    Menu {
                        Button("Reconnect") { showChatGPTSheet = true }
                        Button("Disconnect", role: .destructive) { app.disconnectChatGPT() }
                    } label: {
                        Text("Connected").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.success)
                    }
                } else {
                    Button("Connect") { showChatGPTSheet = true }
                        .font(.caption.weight(.semibold))
                }
            }
            Picker("Email scanning model", selection: $selectedTextModel) {
                ForEach(AppConfig.textModelChoices(including: selectedTextModel)) { choice in
                    Text(choice.name + (choice.isRecommended ? " · Recommended" : ""))
                        .tag(choice.id)
                }
            }
            Text(selectedTextModelChoice.detail)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
            Picker("Live voice model", selection: $selectedRealtimeModel) {
                ForEach(AppConfig.realtimeModelChoices(including: selectedRealtimeModel)) { choice in
                    Text(choice.name + (choice.isRecommended ? " · Recommended" : ""))
                        .tag(choice.id)
                }
            }
            Text(selectedRealtimeModelChoice.detail)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
            Toggle(isOn: $shareHealthWithAssistant) {
                Label("Share Health summaries with Orbit AI", systemImage: "heart.text.square")
            }
            Text("Off by default. When enabled, Orbit Chat can use derived health summaries and trends—not raw HealthKit samples—when you ask about Health. On-device chat keeps them on this \(DeviceProfile.name); OpenAI chat and live voice send them to your OpenAI account.")
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
            AssistantMemorySettingsSummary(memory: app.assistantMemory)
            Text("Personal development mode. The key is validated, stored in Keychain, and never logged. Use a backend-held key before distributing the app.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            Text("The email scanner uses the selected text model. Orbit Chat has its own model choice, which starts out the same. Live voice changes apply the next time you start a session. Model availability and API charges depend on your OpenAI project.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            Text("Personal Memory is stored on this \(DeviceProfile.name). Orbit saves explicit requests immediately; optional chat suggestions require your approval. It is context—not training—and can be reviewed or deleted anytime.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
        }
    }

    private var selectedTextModelChoice: AIModelChoice {
        AppConfig.textModelChoices(including: selectedTextModel)
            .first { $0.id == selectedTextModel }
            ?? AIModelChoice(id: selectedTextModel, name: selectedTextModel, detail: selectedTextModel)
    }

    private var selectedRealtimeModelChoice: AIModelChoice {
        AppConfig.realtimeModelChoices(including: selectedRealtimeModel)
            .first { $0.id == selectedRealtimeModel }
            ?? AIModelChoice(id: selectedRealtimeModel, name: selectedRealtimeModel, detail: selectedRealtimeModel)
    }

    // MARK: Siri and widgets

    private var siriSection: some View {
        Section("Siri & Widgets") {
            ShortcutsLink()
            Text("Say “Siri, set a task in Orbit,” then answer “washing at 5 PM.” Orbit extracts the time, uses Alarm by default, and syncs that To Do to Apple Calendar.")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            Label("Add Orbit To Do, Orbit Scheduled, and Ask Orbit from the widget gallery for readable tasks, quick actions, chat, and live voice.", systemImage: "rectangle.3.group")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        Section("Notifications") {
            Toggle("Morning brief", isOn: $dailyBriefEnabled)
                .tint(AppTheme.brand)
                .onChange(of: dailyBriefEnabled) { _, enabled in
                    Task {
                        if enabled { await app.notifications.scheduleDailyDigest(hour: 6) }
                        else { app.notifications.cancelDailyDigest() }
                    }
                }
            Button("Enable notifications") { Task { await app.notifications.requestAuthorization() } }
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Theme", selection: $appearanceRaw) {
                ForEach(AppearanceMode.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: Server access (existing tracker backend)

    private var serverSection: some View {
        Section("Server access") {
            if app.api.isConfigured {
                LabeledContent("Tracker URL", value: app.api.baseURL?.host ?? "Configured")
                SecureField("Backend admin password", text: $adminPassword)
                Button("Save to Keychain") {
                    KeychainStore.set(adminPassword, for: KeychainKeys.adminPassword)
                    app.alert = AppAlert(message: "Saved securely on this device.")
                }
                Text("Used only for optional remote tracker sync. Stored in the iOS Keychain.")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            } else {
                Label("Local-only tracker", systemImage: "iphone")
                Text("Jobs are saved on this \(DeviceProfile.name). Add a valid APIBaseURL in project.yml only when your tracker backend is deployed.")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
    }

    // MARK: Privacy

    private var privacySection: some View {
        Section("Privacy & Data") {
            Label("Tokens are stored in the Keychain, never in plain storage.", systemImage: "lock.shield")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            Label("Only the Google scopes you approve are requested.", systemImage: "hand.raised")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            Label("Bank credentials stay in Plaid Hosted Link. Plaid secrets and access tokens stay on Orbit's backend.", systemImage: "building.columns")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("App", value: AppConfig.appName)
            LabeledContent("Minimum iOS", value: AppConfig.minimumOS)
        }
    }

    // MARK: Danger zone

    private var dangerSection: some View {
        Section {
            Button("Sign Out") { app.signOut(); dismiss() }
            Button("Disconnect Account", role: .destructive) { showDisconnectConfirm = true }
        }
    }
}

private struct OrbitScreenBroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: .zero)
        picker.preferredExtension = OrbitMirrorShared.broadcastExtensionIdentifier
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        uiView.preferredExtension = OrbitMirrorShared.broadcastExtensionIdentifier
        uiView.showsMicrophoneButton = false
    }
}

private struct AssistantMemorySettingsSummary: View {
    @ObservedObject var memory: AssistantMemoryRepository

    var body: some View {
        Toggle("Personal memory", isOn: Binding(
            get: { memory.isEnabled },
            set: { _ = memory.setEnabled($0) }
        ))
        .tint(AppTheme.brand)
        NavigationLink {
            AssistantMemorySettingsView()
        } label: {
            LabeledContent(
                "What Orbit remembers",
                value: memory.pendingSuggestions.isEmpty
                    ? "\(memory.memories.count)"
                    : "\(memory.memories.count) saved · \(memory.pendingSuggestions.count) suggested"
            )
        }
    }
}

struct AssistantMemorySettingsView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        AssistantMemorySettingsContent(memory: app.assistantMemory)
            .navigationTitle("Personal Memory")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AssistantMemorySettingsContent: View {
    @ObservedObject var memory: AssistantMemoryRepository
    @State private var draft = ""
    @State private var validationMessage: String?
    @State private var showClearConfirmation = false

    var body: some View {
        Form {
            Section {
                Toggle("Use Personal Memory", isOn: Binding(
                    get: { memory.isEnabled },
                    set: { _ = memory.setEnabled($0) }
                ))
                .tint(AppTheme.brand)
                Toggle("Suggest memories from chats", isOn: Binding(
                    get: { memory.suggestionsEnabled },
                    set: { _ = memory.setSuggestionsEnabled($0) }
                ))
                .tint(AppTheme.brand)
                .disabled(!memory.isEnabled)
            } footer: {
                Text("Relevant approved memories are included with future assistant requests. Suggestions are found locally from direct statements such as “I prefer…” and stay pending until you approve them.")
            }

            Section("Add a memory") {
                TextField("Example: I prefer short, direct answers", text: $draft, axis: .vertical)
                    .lineLimit(2...4)
                Button("Remember this") { saveDraft() }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !memory.isEnabled)
                if let validationMessage {
                    Text(validationMessage)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section("Saved · \(memory.memories.count)") {
                if memory.memories.isEmpty {
                    Text("Nothing saved yet. In Chat, you can also say “Remember that I prefer…”")
                        .foregroundStyle(AppTheme.secondaryText)
                } else {
                    ForEach(memory.memories) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.text)
                            Text(item.category.rawValue.capitalized)
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { memory.delete(item) }
                        }
                    }
                }
            }

            if !memory.pendingSuggestions.isEmpty {
                Section("Suggested · \(memory.pendingSuggestions.count)") {
                    ForEach(memory.pendingSuggestions) { suggestion in
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            Text(suggestion.text)
                            HStack {
                                Button("Not now") {
                                    _ = memory.dismissSuggestion(suggestion)
                                }
                                .buttonStyle(.bordered)
                                Button("Remember") {
                                    _ = memory.acceptSuggestion(suggestion)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }
            }

            if !memory.memories.isEmpty {
                Section {
                    Button("Delete All Memories", role: .destructive) {
                        showClearConfirmation = true
                    }
                }
            }

            Section("Privacy") {
                Text("Orbit stores these entries in an owner-scoped, Data-Protected file on this \(DeviceProfile.name). Raw email and chat transcripts are not copied into Personal Memory. Orbit blocks common password, key, PIN, and long identity or financial-number patterns.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
        .confirmationDialog(
            "Delete every saved memory?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) { memory.deleteAll() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func saveDraft() {
        switch memory.remember(draft) {
        case .saved:
            draft = ""
            validationMessage = nil
        case .duplicate:
            validationMessage = "That memory is already saved."
        case .disabled:
            validationMessage = "Turn on Personal Memory first."
        case .rejected(let reason):
            validationMessage = reason
        case .failed(let reason):
            validationMessage = reason
        }
    }
}

/// Sheet for connecting ChatGPT by pasting an OpenAI API key. The key is stored
/// only in the Keychain.
struct ConnectChatGPTView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("sk-…", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(AppTheme.destructive)
                    }
                } header: {
                    Text("OpenAI API key")
                } footer: {
                    Text("Create a key at platform.openai.com → API keys. API usage is billed separately from ChatGPT Plus. Orbit validates the key before saving it.")
                }

                Section {
                    Label("For personal development only. A production mobile app must route OpenAI requests through a secure backend.", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }
            .navigationTitle("Connect ChatGPT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let candidate = key
                        isConnecting = true
                        errorMessage = nil
                        Task {
                            do {
                                try await app.connectChatGPT(apiKey: candidate)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                                isConnecting = false
                            }
                        }
                    } label: {
                        if isConnecting { ProgressView() } else { Text("Connect") }
                    }
                    .fontWeight(.semibold)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isConnecting)
                }
            }
            .interactiveDismissDisabled(isConnecting)
        }
    }
}

#Preview {
    SettingsView().environmentObject(PreviewSupport.appState())
}
