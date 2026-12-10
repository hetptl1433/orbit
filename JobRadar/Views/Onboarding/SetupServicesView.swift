import AVFoundation
import AlarmKit
import AuthenticationServices
import CoreLocation
import EventKit
import Speech
import SwiftUI
import UserNotifications

/// Setup after Google sign-in. It asks for the owner's goals first, which set
/// up the quick access bar, then shows one short page for each area those
/// goals need, asking for access in context. Every page can be skipped, and so
/// can setup itself.
///
/// Settings and the Home card open it again as a `.revisit`, which leaves out
/// pages that have nothing left to connect and closes instead of finishing.
struct SetupServicesView: View {
    enum Mode { case firstRun, revisit }

    @EnvironmentObject private var app: AppState
    var mode: Mode = .firstRun
    /// Closes a revisit. A first run finishes by opening Orbit instead.
    var onClose: () -> Void = {}

    var body: some View {
        SetupFlow(
            finance: app.finance,
            localModel: app.localModel,
            weather: MorningWeatherService.shared,
            mode: mode,
            onClose: onClose
        )
    }
}

private struct SetupFlow: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var finance: FinanceRepository
    @ObservedObject var localModel: LocalModelManager
    @ObservedObject var weather: MorningWeatherService
    let mode: SetupServicesView.Mode
    let onClose: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var titleFocused: Bool
    @AppStorage(OrbitPersonalization.dockKey) private var dockRaw = ""
    @StateObject private var permissions = SetupPermissions()
    @State private var goals: [OrbitGoal] = OrbitPersonalization.savedGoals()
    /// Fixed when the goals are confirmed, so pages don't come and go while
    /// the owner connects things.
    @State private var steps: [SetupStep] = [.goals]
    @State private var stepIndex = 0
    @State private var working: SetupItem?
    @State private var showAIConnect = false
    @State private var showBarEditor = false
    @State private var bankSession: SetupBankLinkSession?
    @State private var bankError: String?

    private var step: SetupStep { steps[min(stepIndex, steps.count - 1)] }

    /// While goals are being picked, the dots preview the pages they'll bring.
    private var progressSteps: [SetupStep] { step == .goals ? plannedSteps() : steps }

    /// What the main button asks for. Optional extras keep their own button.
    private var pending: [SetupItem] {
        items(for: step).filter { !$0.isOptional && state(of: $0) == .needed }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Stays usable while a system prompt is pending, so the owner can
            // always leave setup.
            topBar

            ScrollView {
                // Overlaps the outgoing and incoming pages while they fade.
                ZStack(alignment: .top) {
                    page
                        .id(step)
                        .transition(.opacity)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .disabled(working != nil)

            bottomBar
                .disabled(working != nil)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(AppTheme.background.ignoresSafeArea())
        .sheet(isPresented: $showAIConnect) {
            ConnectChatGPTView().environmentObject(app)
        }
        .sheet(isPresented: $showBarEditor) {
            NavigationStack {
                QuickAccessSettingsView(isInSetup: true)
            }
            .environmentObject(app)
            // Matches setup's black canvas whatever the system appearance.
            .environment(\.colorScheme, .dark)
        }
        .task { await permissions.refresh() }
        .task(id: step) {
            titleFocused = true
            // A bank linked before signing out is still on Orbit's backend.
            if step == .finance, !finance.isConnected { await finance.load(showLoading: false) }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            localModel.refreshAvailability()
            Task { await permissions.refresh() }
        }
    }

    // MARK: Layout

    private var topBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button(action: goBack) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(stepIndex == 0 ? 0 : 1)
            .disabled(stepIndex == 0 || working != nil)
            .accessibilityLabel("Back")
            .accessibilityHidden(stepIndex == 0)

            HStack(spacing: AppTheme.Spacing.xs) {
                ForEach(progressSteps.indices, id: \.self) { index in
                    Capsule()
                        .fill(index <= stepIndex ? AppTheme.brand : AppTheme.border)
                        .frame(height: 4)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progressSteps.count)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(stepIndex + 1) of \(progressSteps.count)")

            Button(mode == .firstRun ? "Skip all" : "Close", action: finish)
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .opacity(step == .done ? 0 : 1)
                .disabled(step == .done)
                .accessibilityHidden(step == .done)
                .accessibilityHint(mode == .firstRun
                    ? "Opens Orbit without connecting anything else"
                    : "Closes setup. Anything you connected stays connected.")
                .accessibilityIdentifier("setup.skipAll")
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            Image(systemName: step.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.coral)
                .frame(width: 44, height: 44)
                .background(
                    AppTheme.brand.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(title(for: step))
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                Text(message(for: step))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch step {
            case .goals:
                goalList
                barPreview(
                    OrbitPersonalization.dockAfterApplying(goals: goals),
                    note: "Everything else stays one tap away in More."
                )
            case .done:
                summary
                barPreview(OrbitDock.decode(dockRaw), note: nil)
                Button {
                    showBarEditor = true
                } label: {
                    Label("Customize quick access", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.coral)
            default:
                itemList
                pageFooter
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Goals

    private var goalList: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            ForEach(OrbitGoal.allCases) { goal in
                goalRow(goal)
            }
        }
        .sensoryFeedback(.selection, trigger: goals)
    }

    private func goalRow(_ goal: OrbitGoal) -> some View {
        let isOn = goals.contains(goal)
        let shape = RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                if let index = goals.firstIndex(of: goal) {
                    goals.remove(at: index)
                } else {
                    goals.append(goal)
                }
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: goal.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isOn ? AppTheme.coral : AppTheme.primaryText)
                    .frame(width: 36, height: 36)
                    .background(
                        isOn ? AppTheme.brand.opacity(0.14) : AppTheme.secondarySurface,
                        in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(goal.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text(goal.detail)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: AppTheme.Spacing.sm)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isOn ? AppTheme.coral : AppTheme.tertiaryText)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.primarySurface, in: shape)
            .overlay { shape.strokeBorder(isOn ? AppTheme.coral.opacity(0.55) : AppTheme.separator, lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(OrbitPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("setup.goal.\(goal.rawValue)")
    }

    private func barPreview(_ tabs: [DockTab], note: String?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(DeviceProfile.isPad ? "Your quick access" : "Your quick access bar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
            DockPreview(tabs: tabs)
            if let note {
                Text(DeviceProfile.isPad ? "\(note) On iPad, these lead the sidebar." : note)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, AppTheme.Spacing.xs)
    }

    // MARK: Connection pages

    private var itemList: some View {
        let items = items(for: step)
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                if index > 0 {
                    Divider().overlay(AppTheme.separator).padding(.leading, 56)
                }
                row(item, showsAction: item.isOptional || items.count > 1)
            }
        }
        .background(
            AppTheme.primarySurface,
            in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .strokeBorder(AppTheme.separator, lineWidth: 1)
        }
    }

    private func row(_ item: SetupItem, showsAction: Bool) -> some View {
        let state = state(of: item)
        return HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: item.symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(AppTheme.primaryText)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text(detail(for: item, state: state))
                    .font(.caption)
                    .foregroundStyle(state == .off ? AppTheme.warning : AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            trailing(for: item, state: state, showsAction: showsAction)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(minHeight: 60)
    }

    @ViewBuilder
    private func trailing(for item: SetupItem, state: SetupItemState, showsAction: Bool) -> some View {
        if working == item || (item == .bank && finance.isConnecting) {
            ProgressView()
                .accessibilityLabel("Connecting \(item.title)")
        } else {
            switch state {
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.success)
                    .accessibilityLabel(item.isPermission ? "\(item.title) allowed" : "\(item.title) ready")
            case .inProgress(let fraction):
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.secondaryText)
                    .contentTransition(.numericText())
                    .accessibilityLabel("\(item.title) downloading")
            case .off:
                smallButton("Settings", label: "Open iOS Settings for \(item.title)") { openSystemSettings() }
            case .needed:
                if showsAction {
                    smallButton(item.rowAction, label: actionTitle(for: item)) { start([item]) }
                }
            }
        }
    }

    private func smallButton(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, 6)
                .background(AppTheme.secondarySurface, in: Capsule())
                .overlay { Capsule().strokeBorder(AppTheme.border, lineWidth: 1) }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var pageFooter: some View {
        switch step {
        case .ai:
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                if let error = localModelError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if hasLocalModel {
                    Text("The download keeps going while you finish setup. Wi-Fi is best, and keep Orbit open until it's done. You can also download it later in Settings.")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .email:
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Button {
                    start([.anotherGmail])
                } label: {
                    Label("Add another Gmail account", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.coral)

                if mode == .firstRun, let email = app.user?.email {
                    Text("Signed in as \(email)")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondaryText)
                    Button("Use a different account") { app.signOut() }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                }
            }
        case .finance:
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let message = bankError ?? finance.hostedLinkNotice {
                    Label(message, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Rather not link a bank? You can log cash spending anytime with the + in Finance.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .alerts:
            Text("Weather uses your approximate location, rounded to about a kilometer, and only for your morning brief.")
                .font(.footnote)
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }

    /// False where the on-device model can't run, such as older devices and
    /// the Simulator; the AI page then offers only an OpenAI key.
    private var hasLocalModel: Bool { items(for: .ai).contains(.localModel) }

    private func title(for step: SetupStep) -> String {
        step == .ai && !hasLocalModel ? "AI" : step.title
    }

    private func message(for step: SetupStep) -> String {
        guard step == .ai, !hasLocalModel else { return step.message }
        return "This \(DeviceProfile.name) can't run Orbit's on-device model. You can add your own OpenAI key for Orbit Chat and email scanning, or skip this."
    }

    private var localModelError: String? {
        guard let error = localModel.downloadError,
              localModel.downloadErrorOptionID == nil || localModel.downloadErrorOptionID == localModel.option?.id
        else { return nil }
        return error
    }

    private var summary: some View {
        let shown = steps.flatMap { items(for: $0) }.filter { !$0.isOptional || state(of: $0) == .done }
        let ready = shown.filter { state(of: $0) == .done }
        let downloading = shown.filter { state(of: $0).isInProgress }
        let skipped = shown.filter { !ready.contains($0) && !downloading.contains($0) }
        return Group {
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    if !ready.isEmpty {
                        summaryLine("Ready", items: ready, symbol: "checkmark.circle.fill", tint: AppTheme.success)
                    }
                    if !downloading.isEmpty {
                        summaryLine("Still downloading", items: downloading, symbol: "arrow.down.circle", tint: AppTheme.coral)
                    }
                    if !skipped.isEmpty {
                        summaryLine("Skipped", items: skipped, symbol: "minus.circle", tint: AppTheme.tertiaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(padding: AppTheme.Spacing.md, radius: AppTheme.Radius.md)
            }
        }
    }

    private func summaryLine(_ title: String, items: [SetupItem], symbol: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text(items.map(\.title).formatted(.list(type: .and)))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var bottomBar: some View {
        VStack(spacing: AppTheme.Spacing.xs) {
            Button(primaryTitle, action: primaryAction)
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier(step == .done ? "setup.finish" : "setup.primary")

            if step == .done {
                Text("You can change any of this in Settings.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(minHeight: 44)
            } else {
                // Kept in the layout when hidden so the main button stays put.
                let showsSkip = step != .goals && !pending.isEmpty
                Button("Skip", action: advance)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .opacity(showsSkip ? 1 : 0)
                    .disabled(!showsSkip)
                    .accessibilityHidden(!showsSkip)
                    .accessibilityIdentifier("setup.skip")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.sm)
    }

    // MARK: Steps

    private var primaryTitle: String {
        switch step {
        case .goals: return "Continue"
        case .done: return mode == .firstRun ? "Start using Orbit" : "Done"
        default: break
        }
        switch pending.count {
        case 0: return "Continue"
        case 1: return actionTitle(for: pending[0])
        default: return pending.allSatisfy(\.isPermission) ? "Allow all" : "Connect all"
        }
    }

    private func primaryAction() {
        switch step {
        case .goals:
            confirmGoals()
        case .done:
            finish()
        default:
            if pending.isEmpty { advance() } else { start(pending) }
        }
    }

    /// Saves the goals, sets up the bar from them, and picks the pages to show.
    private func confirmGoals() {
        OrbitPersonalization.apply(goals: goals)
        steps = plannedSteps()
        advance()
    }

    private func plannedSteps() -> [SetupStep] {
        SetupStep.allCases.filter { step in
            switch step {
            case .goals, .done:
                return true
            default:
                guard step.isWanted(for: goals) else { return false }
                let items = items(for: step)
                guard !items.isEmpty else { return false }
                // A revisit only shows pages with something left to do.
                guard mode == .revisit else { return true }
                return items.contains { !$0.isOptional && state(of: $0) == .needed }
            }
        }
    }

    private func advance() {
        if step == .alerts { recordAlertChoices() }
        guard stepIndex < steps.count - 1 else { return }
        bankError = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { stepIndex += 1 }
    }

    private func goBack() {
        guard stepIndex > 0 else { return }
        bankError = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { stepIndex -= 1 }
    }

    private func finish() {
        // Leaving from the alerts page or later counts as answering it.
        if steps.prefix(stepIndex + 1).contains(.alerts) { recordAlertChoices() }
        UserDefaults.standard.set(true, forKey: OrbitPersonalization.goalsAskedKey)
        switch mode {
        case .firstRun: app.completeSetup()
        case .revisit: onClose()
        }
    }

    /// A skipped notification or weather question isn't asked again on its
    /// own later. Settings can still turn either on.
    private func recordAlertChoices() {
        UserDefaults.standard.set(
            permissions.notifications == .needed,
            forKey: OrbitPersonalization.skippedNotificationsKey
        )
        if state(of: .weather) == .needed { weather.markLocationQuestionAnswered() }
    }

    private func items(for step: SetupStep) -> [SetupItem] {
        switch step {
        case .goals, .done:
            return []
        case .ai:
            if case .unsupported = localModel.availability { return [.openAI] }
            return localModel.option == nil ? [.openAI] : [.localModel, .openAI]
        case .email:
            return AppConfig.microsoftClientID == nil ? [.gmail] : [.gmail, .outlook]
        case .calendar:
            return app.connections.outlookConnected
                ? [.googleCalendar, .appleCalendar, .outlookCalendar]
                : [.googleCalendar, .appleCalendar]
        case .finance:
            return finance.isBackendConfigured ? [.bank] : []
        case .health:
            return app.health.isAvailable ? [.health] : []
        case .alerts:
            if #available(iOS 26.0, *) { return [.notifications, .alarms, .weather] }
            return [.notifications, .weather]
        case .voice:
            return [.voice]
        }
    }

    private func state(of item: SetupItem) -> SetupItemState {
        let connections = app.connections
        switch item {
        case .localModel:
            switch localModel.availability {
            case .downloaded: return .done
            case .downloading(let fraction): return .inProgress(fraction)
            case .notDownloaded, .unsupported: return .needed
            }
        case .openAI: return connections.aiConnected ? .done : .needed
        case .gmail: return connections.gmailConnected ? .done : .needed
        case .anotherGmail: return .needed
        case .outlook: return connections.outlookConnected ? .done : .needed
        case .googleCalendar: return connections.googleCalendarConnected ? .done : .needed
        case .appleCalendar:
            if connections.appleCalendarConnected { return .done }
            return permissions.appleCalendarOff ? .off : .needed
        case .outlookCalendar: return connections.outlookCalendarConnected ? .done : .needed
        case .bank: return finance.isConnected ? .done : .needed
        case .health: return connections.healthConnected ? .done : .needed
        case .notifications: return permissions.notifications
        case .alarms: return permissions.alarms
        case .weather:
            switch weather.authorization {
            case .notDetermined: return .needed
            case .denied, .restricted: return .off
            default: return .done
            }
        case .voice: return permissions.voice
        }
    }

    private func detail(for item: SetupItem, state: SetupItemState) -> String {
        if state == .off { return "Off. Turn it on in iOS Settings." }
        switch item {
        case .localModel:
            guard let option = localModel.option else { return item.detail }
            switch state {
            case .done: return "\(option.name) is ready"
            case .inProgress: return "Downloading \(option.name)"
            default: return "\(option.name) · \(option.downloadSizeText). Runs on this \(DeviceProfile.name)."
            }
        case .gmail where state == .done:
            return app.gmailAccounts.map(\.email).joined(separator: ", ")
        case .outlook where state == .done:
            return app.outlookAccounts.map(\.email).joined(separator: ", ")
        default:
            return item.detail
        }
    }

    /// The main button's label when this is the only thing left on the page.
    private func actionTitle(for item: SetupItem) -> String {
        if item == .localModel, let option = localModel.option {
            return "Download (\(option.downloadSizeText))"
        }
        return item.actionTitle
    }

    // MARK: Connecting

    /// Asks for each item in turn, then moves on once nothing on the page
    /// still needs an answer. Cancelling one leaves the page open.
    private func start(_ items: [SetupItem]) {
        guard working == nil, items.first != nil else { return }
        let page = step
        Task {
            for item in items { await run(item) }
            // Optional extras never move the page on their own.
            guard step == page, !items.allSatisfy(\.isOptional) else { return }
            if pending.isEmpty { advance() }
        }
    }

    private func run(_ item: SetupItem) async {
        switch item {
        case .localModel:
            // Runs on its own; the page moves on while it downloads.
            localModel.download()
            return
        case .openAI:
            showAIConnect = true
            return
        default:
            break
        }
        working = item
        defer { working = nil }
        switch item {
        case .gmail: await app.connectGmailAccount()
        case .anotherGmail: await app.connectAdditionalGmailAccount()
        case .outlook: await app.connectOutlookAccount()
        case .googleCalendar: await app.connectCalendar()
        case .appleCalendar:
            await app.connectAppleCalendar()
            await permissions.refresh()
        case .outlookCalendar: await app.connectOutlookCalendar()
        case .bank: await connectBank()
        case .health: await app.connectHealth()
        case .notifications: await permissions.requestNotifications()
        case .alarms: await permissions.requestAlarms()
        case .weather: await permissions.requestLocation(weather)
        case .voice: await permissions.requestVoice()
        case .localModel, .openAI: break
        }
    }

    /// Same Plaid Hosted Link flow as Finance, waited on so the page can move
    /// on once the bank shows up.
    private func connectBank() async {
        bankError = nil
        do {
            let launch = try await finance.createHostedLink()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var finished = false
                let finish = { (message: String?) in
                    guard !finished else { return }
                    finished = true
                    bankSession = nil
                    if let message { bankError = message }
                    continuation.resume()
                }
                let session = SetupBankLinkSession()
                bankSession = session
                let started = session.start(url: launch.hostedLinkURL) { _, error in
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    finish(cancelled ? nil : error?.localizedDescription)
                }
                if !started {
                    finish("Orbit couldn't open Plaid's secure sign-in window. Please try again.")
                }
            }
            // Plaid's signed webhook can land just after the callback.
            await finance.resumeHostedLinkIfNeeded()
        } catch {
            bankError = error.localizedDescription
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}

private enum SetupStep: CaseIterable {
    case goals, ai, email, calendar, finance, health, alerts, voice, done

    var title: String {
        switch self {
        case .goals: "What should Orbit help with?"
        case .ai: "On-device AI"
        case .email: "Email"
        case .calendar: "Calendar"
        case .finance: "Finance"
        case .health: "Health"
        case .alerts: "Notifications"
        case .voice: "Voice"
        case .done: "You're all set"
        }
    }

    var message: String {
        switch self {
        case .goals: "Pick as many as you like. Orbit sets up your quick access bar from these and only asks for what they need."
        case .ai: "Orbit summarizes your day with a model that runs on this device. Nothing you ask leaves it, and there's no subscription."
        case .email: "Bring job emails and important mail into Orbit. Access is read-only, and Orbit never sends email."
        case .calendar: "See your events next to your to-dos and in your morning brief."
        case .finance: "Link a bank or card through Plaid to see balances and spending."
        case .health: "See your activity, sleep and trends in Orbit."
        case .alerts: "Get your morning brief, to-do alerts and follow-ups, with today's weather."
        case .voice: "Hold the Orbit button to talk instead of type."
        case .done: "Here's what's connected and your quick access bar."
        }
    }

    var symbol: String {
        switch self {
        case .goals: "target"
        case .ai: "cpu"
        case .email: "envelope"
        case .calendar: "calendar"
        case .finance: "creditcard"
        case .health: "heart"
        case .alerts: "bell.badge"
        case .voice: "waveform"
        case .done: "checkmark.circle"
        }
    }

    /// Pages every goal needs are always shown. With no goals picked, every
    /// page is, since Orbit can't tell what matters.
    func isWanted(for goals: [OrbitGoal]) -> Bool {
        guard !goals.isEmpty else { return true }
        switch self {
        case .goals, .ai, .alerts, .voice, .done: return true
        case .email: return goals.contains(.jobSearch) || goals.contains(.email)
        case .calendar: return goals.contains(.organized) || goals.contains(.jobSearch)
        case .finance: return goals.contains(.money)
        case .health: return goals.contains(.fitness)
        }
    }
}

private enum SetupItem: Hashable {
    case localModel, openAI
    case gmail, anotherGmail, outlook
    case googleCalendar, appleCalendar, outlookCalendar
    case bank, health
    case notifications, alarms, weather
    case voice

    var title: String {
        switch self {
        case .localModel: "On-device model"
        case .openAI: "Your OpenAI key"
        case .gmail: "Gmail"
        case .anotherGmail: "Another Gmail account"
        case .outlook: "Outlook"
        case .googleCalendar: "Google Calendar"
        case .appleCalendar: "Apple Calendar"
        case .outlookCalendar: "Outlook Calendar"
        case .bank: "Banks & cards"
        case .health: "Apple Health"
        case .notifications: "Notifications"
        case .alarms: "Alarms"
        case .weather: "Weather"
        case .voice: "Microphone & speech"
        }
    }

    var detail: String {
        switch self {
        case .localModel: "Runs on this device"
        case .openAI: "Optional. For email scanning and cloud chat."
        case .gmail, .anotherGmail: "Read-only"
        case .outlook: "Optional. Microsoft 365 mail, read-only."
        case .googleCalendar, .outlookCalendar: "Read-only"
        case .appleCalendar: "Timed to-dos sync both ways"
        case .bank: "Secure link through Plaid"
        case .health: "Activity, sleep, heart and workouts"
        case .notifications: "Morning brief, to-do alerts and follow-ups"
        case .alarms: "Rings for timed to-dos"
        case .weather: "Today's forecast in your morning brief"
        case .voice: "Only while you're talking to Orbit"
        }
    }

    var symbol: String {
        switch self {
        case .localModel: "cpu"
        case .openAI: "key"
        case .gmail, .anotherGmail: "envelope"
        case .outlook: "building.2"
        case .googleCalendar: "calendar"
        case .appleCalendar: "apple.logo"
        case .outlookCalendar: "calendar.badge.clock"
        case .bank: "building.columns"
        case .health: "heart"
        case .notifications: "bell"
        case .alarms: "alarm"
        case .weather: "cloud.sun"
        case .voice: "mic"
        }
    }

    var actionTitle: String {
        switch self {
        case .localModel: "Download model"
        case .openAI: "Add OpenAI key"
        case .gmail: "Connect Gmail"
        case .anotherGmail: "Add another Gmail account"
        case .outlook: "Connect Outlook"
        case .googleCalendar: "Connect Google Calendar"
        case .appleCalendar: "Allow Apple Calendar"
        case .outlookCalendar: "Connect Outlook Calendar"
        case .bank: "Connect a bank"
        case .health: "Allow Apple Health"
        case .notifications: "Allow notifications"
        case .alarms: "Allow alarms"
        case .weather: "Allow weather"
        case .voice: "Allow microphone"
        }
    }

    var isPermission: Bool {
        switch self {
        case .appleCalendar, .health, .notifications, .alarms, .weather, .voice: true
        default: false
        }
    }

    var rowAction: String {
        switch self {
        case .localModel: "Get"
        case .openAI: "Add"
        default: isPermission ? "Allow" : "Connect"
        }
    }

    /// Extras keep their own button and aren't part of "Allow all".
    var isOptional: Bool {
        switch self {
        case .outlook, .anotherGmail, .openAI: true
        default: false
        }
    }
}

/// `off` means iOS won't ask again; only iOS Settings can turn it back on.
private enum SetupItemState: Equatable {
    case needed, done, off
    case inProgress(Double)

    var isInProgress: Bool {
        if case .inProgress = self { return true }
        return false
    }
}

/// System permissions setup asks for. They're read again whenever Orbit comes
/// back to the foreground, since the owner can change them in iOS Settings.
@MainActor
private final class SetupPermissions: ObservableObject {
    @Published private(set) var notifications = SetupItemState.needed
    @Published private(set) var alarms = SetupItemState.needed
    @Published private(set) var voice = SetupItemState.needed
    @Published private(set) var appleCalendarOff = false

    func refresh() async {
        let notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notifications = switch notificationStatus {
        case .notDetermined: .needed
        case .denied: .off
        default: .done
        }

        if #available(iOS 26.0, *) {
            alarms = switch AlarmManager.shared.authorizationState {
            case .notDetermined: .needed
            case .authorized: .done
            default: .off
            }
        }

        let microphone = AVAudioApplication.shared.recordPermission
        let speech = SFSpeechRecognizer.authorizationStatus()
        if microphone == .denied || speech == .denied || speech == .restricted {
            voice = .off
        } else {
            voice = microphone == .granted && speech == .authorized ? .done : .needed
        }

        let calendar = EKEventStore.authorizationStatus(for: .event)
        appleCalendarOff = calendar == .denied || calendar == .restricted
    }

    func requestNotifications() async {
        await NotificationManager.shared.requestAuthorization()
        await refresh()
    }

    func requestAlarms() async {
        if #available(iOS 26.0, *), AlarmManager.shared.authorizationState == .notDetermined {
            _ = try? await AlarmManager.shared.requestAuthorization()
        }
        await refresh()
    }

    func requestVoice() async {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
            }
        }
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        await refresh()
    }

    /// The answer arrives through the weather service's location delegate.
    /// Gives up after a minute so setup can't get stuck, for example when
    /// Location Services are off for the whole device.
    func requestLocation(_ weather: MorningWeatherService) async {
        guard weather.authorization == .notDetermined else { return }
        weather.requestLocationAccess()
        let deadline = Date.now.addingTimeInterval(60)
        while weather.authorization == .notDetermined, Date.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

/// Holds the system authentication session for Plaid Hosted Link until Plaid
/// returns to Orbit's URL scheme. Finance keeps its own copy.
@MainActor
private final class SetupBankLinkSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    @discardableResult
    func start(
        url: URL,
        completion: @escaping (_ callbackURL: URL?, _ error: Error?) -> Void
    ) -> Bool {
        let session = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: "orbit"
        ) { [weak self] callbackURL, error in
            Task { @MainActor in
                self?.session = nil
                completion(callbackURL, error)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        return session.start()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            if let window = scene.windows.first(where: \.isKeyWindow) { return window }
        }
        return ASPresentationAnchor()
    }
}

#if DEBUG
#Preview {
    SetupServicesView().environmentObject(PreviewSupport.appState())
}
#endif
