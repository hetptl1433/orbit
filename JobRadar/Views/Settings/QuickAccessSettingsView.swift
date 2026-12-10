import SwiftUI

/// Settings > Quick access: which screens sit in the bottom bar and in what
/// order, the goals that suggest them, and a way back into setup.
struct QuickAccessSettingsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OrbitPersonalization.dockKey) private var dockRaw = ""
    @AppStorage(OrbitPersonalization.goalsKey) private var goalsRaw = ""
    @AppStorage(OrbitPersonalization.goalsAskedKey) private var goalsAsked = false
    @State private var showSetup = false
    /// Opened from setup's last page: a Done button, and no way into setup.
    var isInSetup = false

    private var dock: [DockTab] { OrbitDock.decode(dockRaw) }
    private var goals: [OrbitGoal] { OrbitPersonalization.decodeGoals(goalsRaw) }
    private var suggested: [DockTab] { OrbitDock.suggested(for: goals) }
    private var moreTabs: [DockTab] { OrbitDock.moreTabs(excluding: dock) }
    private var isFull: Bool { dock.count >= OrbitDock.capacity }

    var body: some View {
        List {
            Section {
                DockPreview(tabs: dock)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
            } footer: {
                Text(DeviceProfile.isPad
                     ? "Orbit and More always stay in the bar. On iPad, these also lead the sidebar."
                     : "Orbit and More always stay in the bar.")
            }

            Section {
                ForEach(dock) { tab in
                    HStack(spacing: AppTheme.Spacing.md) {
                        rowButton(
                            symbol: "minus.circle.fill",
                            tint: AppTheme.destructive,
                            label: "Move \(tab.title) to More",
                            isEnabled: dock.count > 1
                        ) { remove(tab) }
                        Label(tab.title, systemImage: tab.symbol)
                            .foregroundStyle(Color.primary)
                    }
                }
                .onMove(perform: move)
            } header: {
                Text("In your bar")
            } footer: {
                Text(dock.count > 1
                     ? "Drag to reorder. Up to \(OrbitDock.capacity) fit beside Orbit and More."
                     : "Keep at least one screen in your bar.")
            }

            if !moreTabs.isEmpty {
                Section {
                    ForEach(moreTabs) { tab in
                        HStack(spacing: AppTheme.Spacing.md) {
                            rowButton(
                                symbol: "plus.circle.fill",
                                tint: AppTheme.success,
                                label: "Add \(tab.title) to your bar",
                                isEnabled: !isFull
                            ) { add(tab) }
                            Label(tab.title, systemImage: tab.symbol)
                                .foregroundStyle(Color.primary)
                        }
                    }
                } header: {
                    Text("In More")
                } footer: {
                    Text(isFull
                         ? "Your bar is full. Remove one above to add another."
                         : "Anything not in your bar is one tap away in More.")
                }
            }

            Section {
                ForEach(OrbitGoal.allCases) { goal in
                    Toggle(isOn: binding(for: goal)) {
                        Label(goal.title, systemImage: goal.symbol)
                            .foregroundStyle(Color.primary)
                    }
                }
                if dock != suggested {
                    Button("Use the bar for these goals") {
                        update { dockRaw = OrbitDock.encode(suggested) }
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Your goals")
            } footer: {
                Text("Goals suggest your bar and decide which setup pages Orbit shows.")
            }

            if !isInSetup {
                Section {
                    Button("Run setup again") { showSetup = true }
                        .buttonStyle(.borderless)
                } footer: {
                    Text("Go through goals and connections again. Anything already connected stays connected.")
                }
            }
        }
        // Drag handles are always showing, without an extra Edit tap. In
        // edit mode a row's own tap is off, so every button here is
        // borderless and takes taps by itself.
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Quick access")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isInSetup {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: dockRaw)
        .fullScreenCover(isPresented: $showSetup) {
            SetupServicesView(mode: .revisit) { showSetup = false }
                .environmentObject(app)
        }
    }

    private func binding(for goal: OrbitGoal) -> Binding<Bool> {
        Binding(
            get: { goals.contains(goal) },
            set: { isOn in
                var updated = goals
                if isOn, !updated.contains(goal) {
                    updated.append(goal)
                } else if !isOn {
                    updated.removeAll { $0 == goal }
                }
                // Changing goals here leaves a hand-tuned bar alone; the
                // button above offers the suggested one.
                if dockRaw.isEmpty { dockRaw = OrbitDock.encode(dock) }
                goalsRaw = OrbitPersonalization.encode(updated)
                goalsAsked = true
            }
        )
    }

    private func move(from source: IndexSet, to destination: Int) {
        var tabs = dock
        tabs.move(fromOffsets: source, toOffset: destination)
        update { dockRaw = OrbitDock.encode(tabs) }
    }

    private func remove(_ tab: DockTab) {
        let tabs = dock.filter { $0 != tab }
        guard !tabs.isEmpty else { return }
        update { dockRaw = OrbitDock.encode(tabs) }
    }

    /// The round + or − at the start of a row.
    private func rowButton(
        symbol: String,
        tint: Color,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, isEnabled ? tint : Color.secondary.opacity(0.5))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    private func add(_ tab: DockTab) {
        guard !isFull, !dock.contains(tab) else { return }
        update { dockRaw = OrbitDock.encode(dock + [tab]) }
    }

    private func update(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25), change)
    }
}

/// A small picture of the bottom bar: the chosen screens around the Orbit
/// button, with More at the end, laid out the way the real bar is.
struct DockPreview: View {
    let tabs: [DockTab]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var leading: [DockTab] { Array(tabs.prefix(OrbitDock.leadingCount(for: tabs))) }
    private var trailing: [DockTab] { Array(tabs.dropFirst(OrbitDock.leadingCount(for: tabs))) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(leading) { item(symbol: $0.symbol, title: $0.title) }
            orbit
            ForEach(trailing) { item(symbol: $0.symbol, title: $0.title) }
            item(symbol: "square.grid.2x2", title: "More")
        }
        .padding(.vertical, AppTheme.Spacing.sm)
        .padding(.horizontal, AppTheme.Spacing.xs)
        .frame(maxWidth: .infinity)
        .background(
            AppTheme.primarySurface,
            in: RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .strokeBorder(AppTheme.separator, lineWidth: 1)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: tabs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let names = leading.map(\.title) + ["Orbit"] + trailing.map(\.title) + ["More"]
        return "Quick access bar: " + names.formatted(.list(type: .and))
    }

    private var orbit: some View {
        VStack(spacing: 3) {
            Circle()
                .fill(AppTheme.brandGradient)
                .frame(width: 32, height: 32)
                .overlay {
                    Image(systemName: "waveform")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
            Text("Orbit")
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.coral)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func item(symbol: String, title: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .frame(height: 28)
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(AppTheme.secondaryText)
        .frame(maxWidth: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.85)))
    }
}
