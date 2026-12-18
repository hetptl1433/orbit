import Foundation
import SwiftData
import SwiftUI

/// Connection status for each external service the app can integrate with.
struct ConnectionStatus: Equatable {
    var googleConnected = false
    var gmailConnected = false
    var outlookConnected = false
    var calendarConnected = false
    var appleCalendarConnected = false
    var googleCalendarConnected = false
    var outlookCalendarConnected = false
    var healthConnected = false
    var aiConnected = false

    var emailConnected: Bool { gmailConnected || outlookConnected }
}

/// A user-facing alert message.
struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var actionTitle: String?
    var actionURL: URL?

    init(
        title: String = AppConfig.appName,
        message: String,
        actionTitle: String? = nil,
        actionURL: URL? = nil
    ) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.actionURL = actionURL
    }

    init(_ error: Error) {
        self.title = "Something went wrong"
        self.message = error.localizedDescription
        self.actionTitle = nil
        self.actionURL = nil
    }
}

/// The single coherent source of application + session state. The root view
/// routes purely off `phase`; individual screens read the service objects.
@MainActor
final class AppState: ObservableObject {
    enum Tab: Hashable { case home, tasks, inbox, jobs, finance, health, more }
    enum AssistantLaunch: String, Identifiable {
        case chat
        case voice
        var id: String { rawValue }
    }
    enum Phase: Equatable {
        case launching
        case signedOut
        case authenticating
        case needsSetup
        case authenticated
    }

    @Published private(set) var phase: Phase = .launching
    @Published var selectedTab: Tab = .home
    @Published var financePath: [FinanceRoute] = []
    @Published var assistantLaunch: AssistantLaunch?
    @Published var assistantInitialPrompt: String?
    @Published var quickTaskCaptureRequested = false
    /// The single signed-in identity (one email).
    @Published private(set) var user: UserSession?
    /// Connected mailboxes. `user` remains the one primary Orbit identity while
    /// any number of Gmail and Microsoft mail sources can be authorized.
    @Published private(set) var emailAccounts: [EmailAccount] = []
    var gmailAccounts: [EmailAccount] { emailAccounts.filter { $0.provider == .gmail } }
    var outlookAccounts: [EmailAccount] { emailAccounts.filter { $0.provider == .outlook } }
    @Published private(set) var connections = ConnectionStatus()
    @Published var alert: AppAlert?
    /// Where typed Orbit Chat runs. On-device is the default, so chat works
    /// without an OpenAI key; explicit public web searches use a separate provider.
    @Published var assistantEngine: AssistantEngine {
        didSet {
            UserDefaults.standard.set(assistantEngine.rawValue, forKey: AppConfig.assistantEnginePreferenceKey)
        }
    }

    // Email → AI → dashboard pipeline
    @Published private(set) var detectedJobUpdates: [DetectedJobUpdate] = []
    @Published private(set) var isSyncing = false
    @Published private(set) var syncStageMessage: String?
    @Published private(set) var lastSyncSummary: String?
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var calendarState: LoadState<[CalendarEvent]> = .disconnected
    private var emailScanGeneration = 0
    private var isBootstrapping = false
    /// Launch and Home appearing both refresh calendars. Within this window
    /// they share one read instead of refetching every provider.
    private var lastCalendarRefreshAt: Date?
    private static let automaticRefreshInterval: TimeInterval = 120

    // Service layer
    let auth: AuthenticationManager
    let api: APIClient
    let jobs: JobRepository
    let inbox: EmailRepository
    let tasks: TaskRepository
    let calendar: CalendarRepository
    let finance: FinanceRepository
    let localModel: LocalModelManager
    private let onDeviceAssistant: AssistantService
    private let cloudAssistant: AssistantService
    let assistantMemory: AssistantMemoryRepository
    let emailScanHistory: EmailScanHistoryStore
    let health: HealthRepository
    let automations: AutomationService
    let notifications = NotificationManager.shared
    private let gmailAPI = GmailAPIClient()
    private let calendarAPI = GoogleCalendarAPIClient()
    private let outlookMailAPI = OutlookMailService()
    private let appleCalendarAPI = AppleCalendarService()
    private let microsoftAuth = MicrosoftAuthService()

    private enum Keys {
        static let setupComplete = "orbit.setupComplete"
        static let calendar = "orbit.conn.calendar"
        static let health = "orbit.conn.health"
        static let gmailAccounts = "orbit.gmailAccounts"
        static let emailAccounts = "orbit.emailAccounts.v2"
        static let calendarProviders = "orbit.calendarProviders.v2"
        static let gmailDisabled = "orbit.conn.gmailDisabled"
    }

    init(modelContext: ModelContext) {
        let api = APIClient()
        let financeAPI = APIClient(baseURL: AppConfig.financeAPIBaseURL)
        let auth = AuthenticationManager()
        self.api = api
        self.auth = auth
        self.jobs = JobRepository(api: api, context: modelContext)
        self.inbox = EmailRepository()
        self.tasks = TaskRepository()
        self.calendar = CalendarRepository()
        self.finance = FinanceRepository(api: financeAPI, auth: auth)
        let localModel = LocalModelManager()
        self.localModel = localModel
        self.onDeviceAssistant = LocalAssistantService(model: localModel)
        self.cloudAssistant = LiveAssistantService()
        self.assistantEngine = AssistantEngine(
            rawValue: UserDefaults.standard.string(forKey: AppConfig.assistantEnginePreferenceKey) ?? ""
        ) ?? .onDevice
        self.assistantMemory = AssistantMemoryRepository()
        self.emailScanHistory = EmailScanHistoryStore()
        self.health = HealthRepository()
        self.automations = AutomationService()

        WatchTaskSyncService.shared.onVoiceBootstrapRequested = { [weak self] request in
            guard let self else {
                return .failure(WatchVoiceFailure(
                    requestID: request.requestID,
                    code: .phoneNotReady,
                    message: "Open Orbit on your iPhone, then try again."
                ))
            }
            return await self.makeWatchVoiceBootstrap(for: request)
        }

        // OpenIntent writes this app-group value before the process is brought
        // forward, so a cold widget launch can choose its lightweight UI before
        // normal account and service restoration starts.
        consumePendingLaunchRequest()
    }

    // MARK: Launch

    func bootstrap() async {
        guard phase == .launching, !isBootstrapping else { return }
        consumePendingLaunchRequest()

        // The task repository is already restored synchronously. Keep the
        // launch screen lightweight while the user captures a title, then do
        // Google, inbox, calendar, health, and finance restoration afterward.
        guard !isPrioritizingQuickTaskCapture else { return }

        isBootstrapping = true
        defer { isBootstrapping = false }
        loadPersistedState()
        // The saved profile is enough to open Orbit. Refreshing it with Google
        // is a network round trip, longer on a weak connection, so it finishes
        // behind the main screen. Google API calls refresh their own tokens.
        let cached = UserSession.restore()
        var restored = cached
        if restored == nil { restored = await auth.restoreSession() }
        if let session = restored {
            apply(session)
            phase = isSetupComplete ? .authenticated : .needsSetup
            await refreshCalendarIfStale()
            await refreshHealthIfStale()
            // Google Calendar has usually refreshed the token by now, so this
            // rarely needs another network request.
            if let cached { await refreshRestoredSession(from: cached) }
        } else {
            phase = .signedOut
        }
        consumePendingLaunchRequest()
    }

    /// Applies Google's refreshed profile and scopes when they differ from the
    /// saved ones Orbit opened with.
    private func refreshRestoredSession(from cached: UserSession) async {
        guard let session = await auth.restoreSession(),
              session != cached,
              session.userID == user?.userID else { return }
        apply(session)
    }

    /// A cached profile is the same local fallback `restoreSession()` already
    /// uses. Requiring setup completion prevents a signed-out or unfinished
    /// account from writing through the fast path.
    var canPresentQuickTaskCapture: Bool {
        guard quickTaskCaptureRequested else { return false }
        if phase == .authenticated { return true }
        return phase == .launching && isSetupComplete && UserSession.restore() != nil
    }

    var isPrioritizingQuickTaskCapture: Bool {
        phase == .launching && canPresentQuickTaskCapture
    }

    func setQuickTaskCapturePresented(_ presented: Bool) {
        quickTaskCaptureRequested = presented
        guard !presented, phase == .launching else { return }
        Task { [weak self] in
            // Let the capture dismissal finish its frame before hydrating the
            // rest of Orbit on the main actor.
            await Task.yield()
            await self?.bootstrap()
        }
    }

    /// System launch intents run outside the main app process. Consume their
    /// app-group request after state restoration and on every foreground entry.
    func consumePendingLaunchRequest() {
        guard let target = OrbitPendingLaunchStore.consume() else { return }
        switch target {
        case .voice:
            selectedTab = .home
            assistantLaunch = .voice
        case .quickTaskCapture:
            assistantLaunch = nil
            tasks.createTaskRequested = false
            quickTaskCaptureRequested = true
        }
    }

    func openAssistant(prompt: String? = nil) {
        assistantInitialPrompt = prompt
        assistantLaunch = .chat
    }

    /// The service answering typed Orbit Chat.
    var assistant: AssistantService {
        assistantEngine == .onDevice ? onDeviceAssistant : cloudAssistant
    }

    /// Whether typed Orbit Chat can answer with the selected engine. Views
    /// that depend on the on-device model also observe `localModel`.
    var isAssistantChatReady: Bool {
        switch assistantEngine {
        case .onDevice: localModel.isReady
        case .openAI: connections.aiConnected
        }
    }

    // MARK: Authentication (single identity)

    func signInWithGoogle() async {
        phase = .authenticating
        do {
            // Gmail is the core data source, so request its read-only scope in
            // the initial Google flow instead of forcing a second OAuth prompt.
            let session = try await auth.signIn(requiredScopes: [GoogleScopes.gmailReadonly])
            UserDefaults.standard.set(false, forKey: Keys.gmailDisabled)
            apply(session)
            phase = isSetupComplete ? .authenticated : .needsSetup
        } catch AuthError.cancelled {
            phase = .signedOut
        } catch {
            alert = AppAlert(error)
            phase = .signedOut
        }
    }

    func signOut() {
        let historyErased = emailScanHistory.eraseOwnerData()
        let inboxErased = inbox.eraseStoredSnapshot()
        guard historyErased, inboxErased else {
            alert = AppAlert(
                title: "Couldn't clear local email data",
                message: "Orbit signed you out, but couldn't remove every protected email file. Sign in to the same account and try again."
            )
            emailScanGeneration += 1
            isSyncing = false
            syncStageMessage = nil
            gmailAccounts.forEach { auth.forgetGoogleAccount($0.userID) }
            outlookAccounts.forEach { microsoftAuth.removeAccount($0.providerAccountID) }
            if let user { auth.forgetGoogleAccount(user.userID) }
            auth.signOut()
            resetSignedOut(clearSetup: false)
            return
        }
        emailScanGeneration += 1
        isSyncing = false
        syncStageMessage = nil
        gmailAccounts.forEach { auth.forgetGoogleAccount($0.userID) }
        outlookAccounts.forEach { microsoftAuth.removeAccount($0.providerAccountID) }
        if let user { auth.forgetGoogleAccount(user.userID) }
        auth.signOut()
        resetSignedOut(clearSetup: false)
    }

    func disconnectAccount() async {
        let memoryErased = assistantMemory.eraseOwnerData()
        let historyErased = emailScanHistory.eraseOwnerData()
        let inboxErased = inbox.eraseStoredSnapshot()
        guard memoryErased, historyErased, inboxErased else {
            alert = AppAlert(
                title: "Couldn't delete local AI data",
                message: "Orbit signed you out, but couldn't remove every protected memory or email file. Sign in to the same account and try Disconnect Account again."
            )
            gmailAccounts.forEach { auth.forgetGoogleAccount($0.userID) }
            outlookAccounts.forEach { microsoftAuth.removeAccount($0.providerAccountID) }
            if let user { auth.forgetGoogleAccount(user.userID) }
            auth.signOut()
            resetSignedOut(clearSetup: false)
            return
        }
        emailScanGeneration += 1
        isSyncing = false
        syncStageMessage = nil
        gmailAccounts.forEach { auth.forgetGoogleAccount($0.userID) }
        outlookAccounts.forEach { microsoftAuth.removeAccount($0.providerAccountID) }
        if let user { auth.forgetGoogleAccount(user.userID) }
        await auth.disconnect()
        resetSignedOut(clearSetup: true)
    }

    // MARK: Gmail

    /// Connect the signed-in Google identity as the Gmail data source.
    func connectGmailAccount() async {
        do {
            let session = try await auth.requestScopes([GoogleScopes.gmailReadonly])
            user = session
            UserDefaults.standard.set(false, forKey: Keys.gmailDisabled)
            addGmailAccount(userID: session.userID, email: session.email, fullName: session.fullName)
        } catch AuthError.cancelled {
        } catch {
            alert = AppAlert(error)
        }
    }

    /// Opens Google's account chooser and links another mailbox without
    /// changing the primary Orbit profile.
    func connectAdditionalGmailAccount() async {
        do {
            let account = try await auth.connectAdditionalGmail()
            let alreadyConnected = gmailAccounts.contains { $0.userID == account.userID || $0.email.caseInsensitiveCompare(account.email) == .orderedSame }
            addGmailAccount(userID: account.userID, email: account.email, fullName: account.fullName)
            if alreadyConnected {
                alert = AppAlert(title: "Gmail already connected", message: "\(account.email) is already one of your Gmail sources.")
            }
        } catch AuthError.cancelled {
        } catch {
            alert = AppAlert(error)
        }
    }

    private func addGmailAccount(userID: String, email: String, fullName: String) {
        guard !email.isEmpty else { return }
        let account = EmailAccount(
            provider: .gmail,
            providerAccountID: userID,
            email: email,
            displayName: fullName,
            isPrimaryIdentity: userID == user?.userID
        )
        if let index = emailAccounts.firstIndex(where: {
            $0.provider == .gmail && ($0.userID == userID || $0.email.caseInsensitiveCompare(email) == .orderedSame)
        }) {
            emailAccounts[index] = account
        } else {
            emailAccounts.append(account)
        }
        persistEmailAccounts()
        updateEmailConnectionState()
    }

    func removeGmailAccount(_ account: EmailAccount) {
        emailScanGeneration += 1
        isSyncing = false
        syncStageMessage = nil
        let historyCleanupSaved = emailScanHistory.removeAccount(account)
        let inboxCleanupSaved = inbox.removeMessages(for: account)
        guard historyCleanupSaved, inboxCleanupSaved else {
            alert = AppAlert(
                title: "Couldn't disconnect mailbox",
                message: "Orbit couldn't durably clear this mailbox's local email data. The account remains connected so you can try again."
            )
            return
        }
        emailAccounts.removeAll { $0.provider == .gmail && $0.userID == account.userID }
        if account.userID == user?.userID {
            // The Google identity remains signed in; only Gmail reading is off.
            UserDefaults.standard.set(true, forKey: Keys.gmailDisabled)
        } else {
            auth.forgetGoogleAccount(account.userID)
        }
        persistEmailAccounts()
        rebuildTaskSuggestions()
        updateEmailConnectionState()
    }

    // MARK: Outlook / Microsoft 365

    func connectOutlookAccount() async {
        do {
            let account = try await microsoftAuth.connectAccount()
            let duplicate = emailAccounts.contains { $0.provider == .outlook && $0.providerAccountID == account.providerAccountID }
            if let index = emailAccounts.firstIndex(where: { $0.provider == .outlook && $0.providerAccountID == account.providerAccountID }) {
                emailAccounts[index] = account
            } else {
                emailAccounts.append(account)
            }
            persistEmailAccounts()
            updateEmailConnectionState()
            if duplicate {
                alert = AppAlert(title: "Outlook already connected", message: "\(account.email) is already one of your email sources.")
            }
        } catch MicrosoftAuthError.cancelled {
        } catch {
            alert = AppAlert(title: "Connect Outlook", message: error.localizedDescription)
        }
    }

    func removeOutlookAccount(_ account: EmailAccount) {
        emailScanGeneration += 1
        isSyncing = false
        syncStageMessage = nil
        let historyCleanupSaved = emailScanHistory.removeAccount(account)
        let inboxCleanupSaved = inbox.removeMessages(for: account)
        guard historyCleanupSaved, inboxCleanupSaved else {
            alert = AppAlert(
                title: "Couldn't disconnect mailbox",
                message: "Orbit couldn't durably clear this mailbox's local email data. The account remains connected so you can try again."
            )
            return
        }
        microsoftAuth.removeAccount(account.providerAccountID)
        emailAccounts.removeAll { $0.provider == .outlook && $0.providerAccountID == account.providerAccountID }
        persistEmailAccounts()
        rebuildTaskSuggestions()
        updateEmailConnectionState()
        if outlookAccounts.isEmpty { disconnectCalendarProvider(.outlook) }
    }

    // MARK: Calendar

    func connectCalendar() async {
        do {
            let session = try await auth.requestScopes([GoogleScopes.calendarReadonly])
            user = session
            calendar.setConnected(.google, true)
            persistCalendarProviders()
            updateCalendarConnectionState()
            await refreshCalendar()
        } catch AuthError.cancelled {
        } catch let error as GoogleCalendarAPIError {
            calendarState = .failed(error.localizedDescription)
            alert = AppAlert(
                title: "Enable Google Calendar API",
                message: error.localizedDescription,
                actionTitle: "Open Google Cloud",
                actionURL: error.recoveryURL
            )
        } catch {
            alert = AppAlert(error)
        }
    }

    func connectAppleCalendar() async {
        do {
            try await appleCalendarAPI.requestAccess()
            calendar.setConnected(.apple, true)
            tasks.setAppleCalendarSyncEnabled(true)
            persistCalendarProviders()
            updateCalendarConnectionState()
            await refreshCalendar()
        } catch {
            alert = AppAlert(title: "Connect Apple Calendar", message: error.localizedDescription)
        }
    }

    func connectOutlookCalendar() async {
        if outlookAccounts.isEmpty { await connectOutlookAccount() }
        guard !outlookAccounts.isEmpty else { return }
        calendar.setConnected(.outlook, true)
        persistCalendarProviders()
        updateCalendarConnectionState()
        await refreshCalendar()
    }

    func refreshCalendar(presentErrors: Bool = true) async {
        let providers = calendar.connectedProviders
        guard !providers.isEmpty else {
            calendarState = .disconnected
            return
        }
        lastCalendarRefreshAt = .now
        let previousState: LoadState<[CalendarEvent]>
        if case .failed = calendarState { previousState = .empty }
        else { previousState = calendarState }
        if presentErrors {
            calendar.beginLoading()
            calendarState = .loading
        }
        var succeeded = 0
        var failures: [String] = []

        if providers.contains(.apple) {
            do {
                try appleCalendarAPI.requireFullAccess()
                tasks.reconcileWithAppleCalendar()
                calendar.setEvents(try await appleCalendarAPI.upcomingEvents(), for: .apple)
                succeeded += 1
            } catch { failures.append("Apple Calendar: \(error.localizedDescription)") }
        }

        if providers.contains(.google) {
            do {
                guard let primary = user ?? UserSession.restore(),
                      let token = await auth.googleAccessToken(for: primary.userID) else {
                    throw APIError.server(status: 401, message: "Reconnect Google Calendar.")
                }
                calendar.setEvents(try await calendarAPI.upcomingEvents(token: token), for: .google)
                succeeded += 1
            } catch let error as GoogleCalendarAPIError {
                failures.append("Google Calendar: \(error.localizedDescription)")
                if presentErrors {
                    alert = AppAlert(
                        title: "Enable Google Calendar API",
                        message: error.localizedDescription,
                        actionTitle: "Open Google Cloud",
                        actionURL: error.recoveryURL
                    )
                }
            } catch { failures.append("Google Calendar: \(error.localizedDescription)") }
        }

        if providers.contains(.outlook) {
            var outlookEvents: [UnifiedCalendarEvent] = []
            var outlookSucceeded = false
            for account in outlookAccounts {
                guard let token = await microsoftAuth.accessToken(
                    for: account.providerAccountID,
                    scopes: MicrosoftAuthService.calendarScopes
                ) else {
                    failures.append("\(account.email) calendar: reconnect required")
                    continue
                }
                do {
                    outlookEvents += try await OutlookCalendarService(account: account).upcomingEvents(token: token)
                    outlookSucceeded = true
                } catch { failures.append("\(account.email) calendar: \(error.localizedDescription)") }
            }
            if outlookSucceeded {
                calendar.setEvents(outlookEvents.sorted { $0.start < $1.start }, for: .outlook)
                succeeded += 1
            }
        }

        if succeeded == 0 {
            calendarState = presentErrors
                ? .failed(failures.first ?? "Calendar refresh failed.")
                : previousState
        } else {
            calendarState = calendar.state
            if let events = calendarState.value { tasks.mergeLinkedCalendarEvents(events) }
            if presentErrors, !failures.isEmpty, alert == nil {
                alert = AppAlert(title: "Some calendars need attention", message: failures.joined(separator: "\n"))
            }
        }
    }

    func disconnectCalendar() {
        calendar.disconnectAll()
        tasks.setAppleCalendarSyncEnabled(false)
        persistCalendarProviders()
        updateCalendarConnectionState()
        calendarState = .disconnected
    }

    func disconnectCalendarProvider(_ provider: CalendarProviderType) {
        calendar.setConnected(provider, false)
        if provider == .apple {
            tasks.setAppleCalendarSyncEnabled(false)
        }
        persistCalendarProviders()
        updateCalendarConnectionState()
        calendarState = calendar.state
    }

    // MARK: Apple Health

    /// Request any HealthKit categories that still need a decision, then load
    /// the summary. HealthKit does not re-prompt for categories already decided.
    func connectHealth() async {
        let connected = await health.connect()
        connections.healthConnected = connected
        UserDefaults.standard.set(connected, forKey: Keys.health)
        if !connected, case .failed(let message) = health.state {
            alert = AppAlert(title: "Apple Health", message: message)
        }
    }

    func disconnectHealth() {
        connections.healthConnected = false
        UserDefaults.standard.set(false, forKey: Keys.health)
        health.disconnect()
    }

    // MARK: OpenAI processing (personal-development credential)

    var isChatGPTConnected: Bool {
        !(KeychainStore.get(KeychainKeys.openAIKey) ?? "").isEmpty
    }

    func connectChatGPT(apiKey: String) async throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw APIError.notConfigured("Enter an OpenAI API key.")
        }
        try await OpenAIClient(apiKey: trimmed).validateCredential()
        guard KeychainStore.set(trimmed, for: KeychainKeys.openAIKey) else {
            throw APIError.notConfigured("The key could not be saved to the iOS Keychain.")
        }
        connections.aiConnected = true
    }

    func disconnectChatGPT() {
        emailScanGeneration += 1
        isSyncing = false
        syncStageMessage = nil
        finance.cancelAutomaticAIOrganization()
        KeychainStore.remove(KeychainKeys.openAIKey)
        connections.aiConnected = false
    }

    /// Creates a preconfigured, short-lived Realtime credential for the paired
    /// Watch. The owner's long-lived key remains in the iPhone Keychain and the
    /// privacy-filtered assistant context is bound to the credential before it
    /// crosses WatchConnectivity.
    private func makeWatchVoiceBootstrap(
        for request: WatchVoiceRequest
    ) async -> Result<WatchVoiceBootstrap, WatchVoiceFailure> {
        guard let key = KeychainStore.get(KeychainKeys.openAIKey), !key.isEmpty else {
            return .failure(WatchVoiceFailure(
                requestID: request.requestID,
                code: .phoneNotReady,
                message: "Connect ChatGPT in Orbit Settings on your iPhone first."
            ))
        }

        let context = AssistantContextBuilder(
            app: self,
            inbox: inbox,
            jobs: jobs.allApplications(),
            shareFinance: UserDefaults.standard.bool(
                forKey: "orbit.ai.financeContextEnabled"
            ),
            shareHealth: UserDefaults.standard.bool(
                forKey: "orbit.ai.healthContextEnabled"
            )
        ).liveContext()
        let instructions = AssistantPrompt.realtimeInstructions(
            context: context,
            history: AssistantConversationStore.load()
        )
        let model = AppConfig.openAIRealtimeModel

        do {
            let credential = try await RealtimeClientSecretProvider(apiKey: key)
                .mintCredential(model: model, instructions: instructions)
            guard let expiresAt = credential.expiresAt else {
                throw RealtimeClientSecretProviderError.invalidResponse
            }
            let bootstrap = WatchVoiceBootstrap(
                clientSecretValue: credential.value,
                expiresAt: expiresAt,
                model: model,
                requestID: request.requestID
            )
            guard bootstrap.isUsable() else {
                return .failure(WatchVoiceFailure(
                    requestID: request.requestID,
                    code: .credentialExpired,
                    message: "The voice credential expired before it reached your Watch. Try again."
                ))
            }
            return .success(bootstrap)
        } catch {
            return .failure(WatchVoiceFailure(
                requestID: request.requestID,
                code: .bootstrapFailed,
                message: error.localizedDescription
            ))
        }
    }

    // MARK: Email → AI → dashboard pipeline

    /// Pull recent mail from every provider, let OpenAI process it, and surface results:
    /// classified inbox + proposed job updates the user can accept.
    func syncEmail(presentErrors: Bool = true) async {
        guard !isSyncing else { return }
        guard connections.emailConnected else {
            if presentErrors {
                alert = AppAlert(title: "Connect email", message: "Connect Gmail or Outlook first so Orbit can find job updates.")
            }
            return
        }
        guard let key = KeychainStore.get(KeychainKeys.openAIKey), !key.isEmpty else {
            if presentErrors {
                alert = AppAlert(title: "Connect AI processing", message: "Connect an OpenAI API key in Settings so Orbit can turn email into job updates.")
            }
            return
        }

        guard let scanOwnerID = user?.userID else { return }
        emailScanGeneration += 1
        let scanGeneration = emailScanGeneration
        let scannedAccountIDs = Set(emailAccounts.map(\.id))
        func scanIsCurrent(_ accountID: String? = nil) -> Bool {
            guard emailScanGeneration == scanGeneration,
                  user?.userID == scanOwnerID else { return false }
            guard let accountID else { return true }
            return scannedAccountIDs.contains(accountID)
                && emailAccounts.contains(where: { $0.id == accountID })
        }

        let isInitialLoad = inbox.needsInitialLoad
        isSyncing = true
        syncStageMessage = "Finding job-related email…"
        if presentErrors || isInitialLoad { inbox.beginLoading() }
        defer {
            if emailScanGeneration == scanGeneration {
                isSyncing = false
                syncStageMessage = nil
            }
        }
        do {
            var analyzedCount = 0
            var newImportantCount = 0
            var newJobUpdateCount = 0
            var completedMailboxes = 0
            var backloggedMailboxes = 0
            var failures: [String] = []
            var gmailConfigurationError: GmailAPIError?

            for (index, account) in emailAccounts.enumerated() {
                syncStageMessage = "Scanning \(index + 1) of \(emailAccounts.count): \(account.email)…"
                let token: String?
                switch account.provider {
                case .gmail:
                    token = await auth.googleAccessToken(for: account.userID)
                case .outlook:
                    token = await microsoftAuth.accessToken(
                        for: account.providerAccountID,
                        scopes: MicrosoftAuthService.mailScopes
                    )
                }
                guard let token else {
                    failures.append("\(account.email): reconnect required")
                    continue
                }
                guard scanIsCurrent(account.id) else { return }

                let scanStartedAt = Date()
                let batch: EmailFetchBatch
                do {
                    let receivedAfter = emailScanHistory.receivedAfter(for: account.id)
                    let processedIDs = emailScanHistory.processedMessageIDs(for: account.id)
                    switch account.provider {
                    case .gmail:
                        batch = try await gmailAPI.recentMessageBatch(
                            account: account,
                            maxResults: 40,
                            token: token,
                            receivedAfter: receivedAfter,
                            excludingMessageIDs: processedIDs
                        )
                    case .outlook:
                        batch = try await outlookMailAPI.recentMessageBatch(
                            account: account,
                            maxResults: 40,
                            token: token,
                            receivedAfter: receivedAfter,
                            excludingMessageIDs: processedIDs
                        )
                    }
                } catch let configuration as GmailAPIError {
                    gmailConfigurationError = configuration
                    failures.append("\(account.email): \(configuration.localizedDescription)")
                    continue
                } catch {
                    failures.append("\(account.email): \(error.localizedDescription)")
                    continue
                }
                guard scanIsCurrent(account.id) else { return }

                let emails = batch.messages
                guard !emails.isEmpty else {
                    guard !batch.hasMore else {
                        failures.append("\(account.email): email paging couldn't make progress")
                        continue
                    }
                    guard inbox.finishRefreshWithoutChanges(now: scanStartedAt),
                          emailScanHistory.recordSuccessfulEmptyScan(
                            accountID: account.id,
                            cursorDate: scanStartedAt
                          ) else {
                        failures.append("\(account.email): Orbit couldn't save scan progress")
                        continue
                    }
                    completedMailboxes += 1
                    continue
                }
                syncStageMessage = "Analyzing job email from \(account.email)…"
                do {
                    let output = try await EmailIntelligence(apiKey: key).analyze(emails)
                    guard scanIsCurrent(account.id) else { return }
                    // Save app-facing summaries before marking provider messages
                    // processed. A crash can cause harmless re-analysis, never a
                    // permanently skipped result.
                    guard inbox.mergeMessages(output.inbox, now: scanStartedAt) else {
                        throw APIError.server(
                            status: -1,
                            message: "Orbit couldn't save the filtered Inbox on this device."
                        )
                    }
                    guard emailScanHistory.recordSuccessfulAnalysis(
                        accountID: account.id,
                        messages: emails,
                        jobUpdates: output.jobUpdates,
                        cursorDate: batch.hasMore ? nil : scanStartedAt
                    ) else {
                        throw APIError.server(
                            status: -1,
                            message: "Orbit couldn't save email scan progress on this device."
                        )
                    }
                    analyzedCount += emails.count
                    newImportantCount += output.inbox.count
                    newJobUpdateCount += output.jobUpdates.count
                    completedMailboxes += 1
                    if batch.hasMore { backloggedMailboxes += 1 }
                } catch {
                    failures.append("\(account.email): \(error.localizedDescription)")
                }
            }

            guard scanIsCurrent() else { return }

            guard completedMailboxes > 0 else {
                if let gmailConfigurationError { throw gmailConfigurationError }
                throw APIError.server(status: 401, message: failures.first ?? "Reconnect your email accounts and try again.")
            }

            detectedJobUpdates = emailScanHistory.pendingJobUpdates
            rebuildTaskSuggestions()
            lastSyncedAt = .now
            if analyzedCount == 0 {
                lastSyncSummary = "Up to date across \(completedMailboxes) inbox\(completedMailboxes == 1 ? "" : "es")"
            } else {
                let backlogSuffix = backloggedMailboxes > 0 ? " · more queued" : ""
                lastSyncSummary = "\(analyzedCount) new analyzed · \(newJobUpdateCount) job update\(newJobUpdateCount == 1 ? "" : "s") · \(newImportantCount) important\(backlogSuffix)"
            }
            if presentErrors, !failures.isEmpty {
                if let gmailConfigurationError {
                    alert = AppAlert(
                        title: "Scan completed with skipped accounts",
                        message: failures.joined(separator: "\n"),
                        actionTitle: "Open Google Cloud",
                        actionURL: gmailConfigurationError.recoveryURL
                    )
                } else {
                    alert = AppAlert(title: "Scan completed with skipped accounts", message: failures.joined(separator: "\n"))
                }
            }
        } catch let error as GmailAPIError {
            if presentErrors {
                inbox.setFailure(error.localizedDescription)
                alert = AppAlert(
                    title: "Enable Gmail API",
                    message: error.localizedDescription,
                    actionTitle: "Open Google Cloud",
                    actionURL: error.recoveryURL
                )
            } else if isInitialLoad {
                inbox.setFailure(error.localizedDescription)
            }
        } catch {
            if presentErrors {
                inbox.setFailure(error.localizedDescription)
                alert = AppAlert(title: "Sync failed", message: error.localizedDescription)
            } else if isInitialLoad {
                inbox.setFailure(error.localizedDescription)
            }
        }
    }

    /// Restore the protected Inbox snapshot immediately, then perform one
    /// silent provider refresh when Inbox opens.
    func loadInboxIfNeeded() async {
        guard inbox.needsInitialLoad else { return }
        guard connections.emailConnected else {
            inbox.markConnected(false)
            return
        }
        guard connections.aiConnected else {
            inbox.setFailure("Connect AI processing in Settings to build your important Inbox.")
            return
        }
        await syncEmail(presentErrors: false)
    }

    /// Pull-to-refresh should never nag about services the user has not set up.
    /// Explicit toolbar sync buttons still surface actionable connection errors.
    func refreshDashboard() async {
        _ = await jobs.refresh()
        tasks.reload()
        inbox.clearTransientFailure()
        if connections.emailConnected && connections.aiConnected {
            await syncEmail(presentErrors: false)
        }
        if connections.calendarConnected { await refreshCalendar(presentErrors: false) }
        if connections.healthConnected { await health.refresh() }
    }

    /// Home refreshes its sources each time it appears. They load side by side,
    /// and any refreshed in the last couple of minutes, by launch or before a
    /// quick trip to another tab, is reused. Pull to refresh reloads everything.
    func refreshHomeIfStale() async {
        async let jobsRefresh = jobs.refreshIfStale()
        async let calendarRefresh: Void = refreshCalendarIfStale()
        async let healthRefresh: Void = refreshHealthIfStale()
        async let financeRefresh: Void = refreshFinanceIfConfigured()
        _ = await (jobsRefresh, calendarRefresh, healthRefresh, financeRefresh)
    }

    func refreshCalendarIfStale() async {
        guard connections.calendarConnected else { return }
        if let lastCalendarRefreshAt,
           Date.now.timeIntervalSince(lastCalendarRefreshAt) < Self.automaticRefreshInterval {
            return
        }
        await refreshCalendar(presentErrors: false)
    }

    private func refreshHealthIfStale() async {
        guard connections.healthConnected else { return }
        await health.refreshIfStale()
    }

    /// Finance applies its own two-minute window to automatic loads.
    private func refreshFinanceIfConfigured() async {
        guard finance.isBackendConfigured else { return }
        await finance.load(showLoading: false)
    }

    func refreshJobs() async {
        _ = await jobs.refresh()
        inbox.clearTransientFailure()
        if connections.emailConnected && connections.aiConnected {
            await syncEmail(presentErrors: false)
        }
    }

    func refreshTasks() async {
        tasks.reload()
        inbox.clearTransientFailure()
        if connections.calendarConnected { await refreshCalendar(presentErrors: false) }
        if connections.emailConnected && connections.aiConnected {
            await syncEmail(presentErrors: false)
        }
    }

    func refreshInbox() async {
        inbox.clearTransientFailure()
        guard connections.emailConnected && connections.aiConnected else { return }
        await syncEmail(presentErrors: false)
    }

    /// Confirm a detected update — writes it to the job store.
    func acceptJobUpdate(_ update: DetectedJobUpdate) {
        guard jobs.applyDetected(update) else {
            alert = AppAlert(title: "Couldn't save job update", message: "The suggestion is still waiting for review. Try again.")
            return
        }
        guard emailScanHistory.recordJobDecision(.accepted, for: update) else {
            alert = AppAlert(title: "Job saved", message: "Orbit couldn't save the email decision, so this suggestion may remain visible until the next scan.")
            return
        }
        detectedJobUpdates = emailScanHistory.pendingJobUpdates
        rebuildTaskSuggestions()
    }

    func dismissJobUpdate(_ update: DetectedJobUpdate) {
        guard emailScanHistory.recordJobDecision(.dismissed, for: update) else {
            alert = AppAlert(title: "Couldn't dismiss suggestion", message: "Orbit couldn't save that decision on this device. Try again.")
            return
        }
        detectedJobUpdates = emailScanHistory.pendingJobUpdates
        rebuildTaskSuggestions()
    }

    func acceptAllJobUpdates() {
        let updates = detectedJobUpdates
        var failed = 0
        for update in updates {
            guard jobs.applyDetected(update),
                  emailScanHistory.recordJobDecision(.accepted, for: update) else {
                failed += 1
                continue
            }
        }
        detectedJobUpdates = emailScanHistory.pendingJobUpdates
        rebuildTaskSuggestions()
        if failed > 0 {
            alert = AppAlert(
                title: "Some updates need another try",
                message: "\(failed) job update\(failed == 1 ? " was" : "s were") left waiting because Orbit couldn't save every change."
            )
        }
    }

    func acceptTaskSuggestion(_ item: TaskItem) {
        guard tasks.acceptSuggestion(item) else {
            alert = AppAlert(title: "Couldn't save To Do", message: "The suggestion is still waiting for review. Try again.")
            return
        }
        guard emailScanHistory.recordTaskDecision(
            .accepted,
            sourceMessageID: item.relatedEmailID
        ) else {
            alert = AppAlert(title: "To Do saved", message: "Orbit couldn't save the email decision, so this suggestion may remain visible until the next scan.")
            return
        }
        rebuildTaskSuggestions()
    }

    func dismissTaskSuggestion(_ item: TaskItem) {
        guard emailScanHistory.recordTaskDecision(
            .dismissed,
            sourceMessageID: item.relatedEmailID
        ) else {
            alert = AppAlert(title: "Couldn't dismiss To Do", message: "Orbit couldn't save that decision on this device. Try again.")
            return
        }
        tasks.dismissSuggestion(item)
        rebuildTaskSuggestions()
    }

    func addCalendarEventToTasks(_ event: UnifiedCalendarEvent) {
        guard !tasks.tasks.contains(where: { $0.relatedCalendarEventID == event.id }) else { return }
        var details = event.provider.label
        if let notes = event.notes, !notes.isEmpty { details += " · \(notes)" }
        tasks.add(TaskItem(
            title: event.title,
            notes: details,
            dueDate: event.start,
            priority: event.isImportant ? .high : .normal,
            source: .calendar,
            relatedCalendarEventID: event.id
        ))
    }

    /// Adds an Inbox message to To Do when the user asks. It stays undated
    /// until they schedule it, and it settles any suggestion for that message.
    func addEmailToTasks(_ message: InboxMessage) {
        guard !tasks.tasks.contains(where: { $0.relatedEmailID == message.id }) else { return }
        let subject = message.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tasks.add(TaskItem(
            title: subject.isEmpty ? "Respond: \(message.sender)" : subject,
            notes: [message.sender, message.aiSummary].filter { !$0.isEmpty }.joined(separator: " · "),
            priority: message.importance == .high ? .high : .normal,
            source: .email,
            relatedEmailID: message.id
        )) else {
            alert = AppAlert(title: "Couldn't save To Do", message: "Orbit couldn't add this email to To Do. Try again.")
            return
        }
        emailScanHistory.recordTaskDecision(.accepted, sourceMessageID: message.id)
        rebuildTaskSuggestions()
    }

    // MARK: Setup completion

    var isSetupComplete: Bool { UserDefaults.standard.bool(forKey: Keys.setupComplete) }

    func completeSetup() {
        UserDefaults.standard.set(true, forKey: Keys.setupComplete)
        phase = .authenticated
    }

    // MARK: Background refresh

    func backgroundRefresh() async -> Bool {
        await jobs.refresh()
    }

    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        if url.scheme == "orbit", url.host == "assistant" {
            selectedTab = .home
            assistantLaunch = .chat
            return true
        }
        if url.scheme == "orbit", url.host == "voice" {
            selectedTab = .home
            assistantLaunch = .voice
            return true
        }
        if url.scheme == "orbit", url.host == "finance" {
            let routeComponents = url.pathComponents.dropFirst()
            let requestedPath: [FinanceRoute]
            if let component = routeComponents.first {
                guard routeComponents.count == 1,
                      let route = FinanceRoute(rawValue: component.lowercased()) else { return false }
                requestedPath = [route]
            } else {
                requestedPath = []
            }
            selectedTab = .finance
            financePath = requestedPath
            Task { await finance.resumeHostedLinkIfNeeded() }
            return true
        }
        if url.scheme == "orbit", url.host == "home" {
            selectedTab = .home
            return true
        }
        if url.scheme == "orbit", url.host == "health" {
            selectedTab = .health
            return true
        }
        if url.scheme == "orbit", url.host == "jobs" {
            selectedTab = .jobs
            return true
        }
        if url.scheme == "orbit", url.host == "inbox" {
            selectedTab = .inbox
            return true
        }
        if url.scheme == "orbit", url.host == "more" {
            selectedTab = .more
            return true
        }
        if url.scheme == "orbit", url.host == "tasks" {
            if let value = url.pathComponents.dropFirst().first,
               value == "new" || value == "quick-add" {
                assistantLaunch = nil
                tasks.createTaskRequested = false
                quickTaskCaptureRequested = true
                return true
            }
            selectedTab = .tasks
            if let value = url.pathComponents.dropFirst().first {
                if let id = UUID(uuidString: value) { tasks.openTaskID = id }
            }
            return true
        }
        if url.scheme == "orbit", url.host == "reminders" {
            // Backward compatibility for old widgets and Calendar event URLs:
            // migrated reminders retain their UUID in the unified To Do store.
            if let value = url.pathComponents.dropFirst().first,
               value == "new" || value == "quick-add" {
                assistantLaunch = nil
                tasks.createTaskRequested = false
                quickTaskCaptureRequested = true
                return true
            }
            selectedTab = .tasks
            if let value = url.pathComponents.dropFirst().first {
                if let id = UUID(uuidString: value) { tasks.openTaskID = id }
            }
            return true
        }
        if microsoftAuth.handle(url) { return true }
        return auth.handleRedirect(url)
    }

    // MARK: Helpers

    private func apply(_ session: UserSession) {
        user = session
        assistantMemory.load(ownerID: session.userID)
        emailScanHistory.load(ownerID: session.userID)
        if emailScanHistory.hasProcessedMessages, !inbox.hasStoredSnapshot {
            _ = emailScanHistory.resetProcessingStateKeepingDecisions()
        }
        detectedJobUpdates = emailScanHistory.pendingJobUpdates
        connections.googleConnected = true
        // If the login identity granted Gmail/Calendar during auth, reflect it.
        if session.grantedScopes.contains(GoogleScopes.gmailReadonly),
           !UserDefaults.standard.bool(forKey: Keys.gmailDisabled) {
            addGmailAccount(userID: session.userID, email: session.email, fullName: session.fullName)
        }
        if session.grantedScopes.contains(GoogleScopes.calendarReadonly) {
            calendar.setConnected(.google, true)
            persistCalendarProviders()
            updateCalendarConnectionState()
        }
        connections.aiConnected = isChatGPTConnected
        updateEmailConnectionState()
        rebuildTaskSuggestions()
    }

    private func loadPersistedState() {
        let defaults = UserDefaults.standard
        let restoredOwnerID = UserSession.restore()?.userID
        assistantMemory.load(ownerID: restoredOwnerID)
        emailScanHistory.load(ownerID: restoredOwnerID)
        if emailScanHistory.hasProcessedMessages, !inbox.hasStoredSnapshot {
            _ = emailScanHistory.resetProcessingStateKeepingDecisions()
        }
        detectedJobUpdates = emailScanHistory.pendingJobUpdates
        connections.healthConnected = defaults.bool(forKey: Keys.health)
        connections.aiConnected = isChatGPTConnected
        let storedEmailData = defaults.data(forKey: Keys.emailAccounts) ?? defaults.data(forKey: Keys.gmailAccounts)
        if let data = storedEmailData,
           let decoded = try? JSONDecoder().decode([EmailAccount].self, from: data) {
            let primaryID = UserSession.restore()?.userID
            let primaryGmailDisabled = defaults.bool(forKey: Keys.gmailDisabled)
            emailAccounts = decoded.filter {
                !(primaryGmailDisabled && $0.provider == .gmail && $0.userID == primaryID)
            }
        }
        let providerNames = defaults.stringArray(forKey: Keys.calendarProviders)
            ?? (defaults.bool(forKey: Keys.calendar) ? [CalendarProviderType.google.rawValue] : [])
        for name in providerNames {
            if let provider = CalendarProviderType(rawValue: name) { calendar.setConnected(provider, true) }
        }
        updateEmailConnectionState()
        updateCalendarConnectionState()
        tasks.reload()
        tasks.setAppleCalendarSyncEnabled(calendar.connectedProviders.contains(.apple))
        rebuildTaskSuggestions()
    }

    private func persistEmailAccounts() {
        if let data = try? JSONEncoder().encode(emailAccounts) {
            UserDefaults.standard.set(data, forKey: Keys.emailAccounts)
        }
    }

    private func persistCalendarProviders() {
        let names = calendar.connectedProviders.map(\.rawValue).sorted()
        UserDefaults.standard.set(names, forKey: Keys.calendarProviders)
        UserDefaults.standard.set(calendar.connectedProviders.contains(.google), forKey: Keys.calendar)
    }

    private func updateEmailConnectionState() {
        connections.gmailConnected = !gmailAccounts.isEmpty
        connections.outlookConnected = !outlookAccounts.isEmpty
        inbox.markConnected(connections.emailConnected)
    }

    private func updateCalendarConnectionState() {
        connections.appleCalendarConnected = calendar.connectedProviders.contains(.apple)
        connections.googleCalendarConnected = calendar.connectedProviders.contains(.google)
        connections.outlookCalendarConnected = calendar.connectedProviders.contains(.outlook)
        connections.calendarConnected = !calendar.connectedProviders.isEmpty
    }

    private func rebuildTaskSuggestions() {
        tasks.propose(
            from: inbox.allMessages,
            updates: emailScanHistory.pendingJobUpdates,
            excludingResolvedEmailIDs: emailScanHistory.resolvedTaskMessageIDs
        )
    }

    private func resetSignedOut(clearSetup: Bool) {
        user = nil
        emailAccounts = []
        connections = ConnectionStatus()
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: Keys.calendar)
        defaults.set(false, forKey: Keys.health)
        defaults.removeObject(forKey: Keys.gmailAccounts)
        defaults.removeObject(forKey: Keys.emailAccounts)
        defaults.removeObject(forKey: Keys.calendarProviders)
        KeychainStore.remove(OrbitWebSearch.keychainKey)
        defaults.removeObject(forKey: "orbit.ai.financeContextEnabled")
        if clearSetup {
            defaults.set(false, forKey: Keys.setupComplete)
            defaults.removeObject(forKey: Keys.gmailDisabled)
            KeychainStore.remove(KeychainKeys.openAIKey)
            KeychainStore.remove(KeychainKeys.adminPassword)
        }
        inbox.markConnected(false)
        calendar.disconnectAll()
        tasks.setAppleCalendarSyncEnabled(false)
        calendarState = .disconnected
        lastCalendarRefreshAt = nil
        health.disconnect()
        finance.clear()
        AssistantConversationStore.clear()
        assistantMemory.unload()
        emailScanHistory.unload()
        assistantLaunch = nil
        assistantInitialPrompt = nil
        quickTaskCaptureRequested = false
        financePath = []
        phase = .signedOut
    }
}
