import SwiftUI

struct MainTabView: View {

    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var gameViewModel: GameViewModel
    @StateObject private var soundManager: SoundManager
    @StateObject private var gameEditorViewModel: GameEditorViewModel
    @StateObject private var historyViewModel: HistoryViewModel
    @StateObject private var proAccess: ProAccessViewModel
    @StateObject private var templateSync: TemplateCloudSyncEngine
    @StateObject private var historySync: HistoryCloudSyncEngine
    @StateObject private var ubiquitousSettingsStore: UbiquitousSettingsStore

    @State private var selectedTab = 0

    private let templateLibrary: TemplateLibraryStore
    private let quickTimerStore: QuickTimerStore
    private var timerViewModel: TimerViewModel { gameViewModel.timerViewModel }

    init() {
#if DEBUG
        let documentsDirectory = DesignCouncilFixture.current?.documentsDirectory ?? Self.uiTestStateDirectory
        _selectedTab = State(initialValue: DesignCouncilFixture.current?.initialTab ?? 0)
#else
        let documentsDirectory: URL? = nil
#endif
        let tvm = TimerViewModel()
        let settingsStore = UbiquitousSettingsStore()
        let templateLibrary = TemplateLibraryStore(documentsDirectory: documentsDirectory)
        let historyStore = HistoryStore(documentsDirectory: documentsDirectory)
        let syncEngine = TemplateCloudSyncEngine(templateLibrary: templateLibrary)
        let historySyncEngine = HistoryCloudSyncEngine(historyStore: historyStore)
        let historyViewModel = HistoryViewModel(store: historyStore)
        let sm = SoundManager(ubiquitousSettingsStore: settingsStore)
        historyViewModel.onRecordDeleted = { [weak historySyncEngine] id in
            Task { @MainActor in
                historySyncEngine?.queueDeletedHistory(id: id)
            }
        }
        self.templateLibrary = templateLibrary
        _soundManager = StateObject(wrappedValue: sm)
        let gameViewModel = GameViewModel(
            timerViewModel: tvm,
            soundManager: sm,
            historyStore: historyStore,
            onHistoryRecordSaved: { [weak historyViewModel] record in
                historyViewModel?.recordSaved(record)
            }
        )
        gameViewModel.autoEnd = { SessionAutoEnd.saved() }
        gameViewModel.onHistoryRecordDeleted = { [weak historyViewModel] id in
            historyViewModel?.deleteRecord(id: id)
        }
        gameViewModel.sessionStore = ActiveSessionStore(directory: documentsDirectory)
        quickTimerStore = QuickTimerStore(directory: documentsDirectory)
        _ = gameViewModel.restoreSavedSession()
        // Before the timer ticks: a session left alone ends at the time it went quiet.
        gameViewModel.endSessionIfAway()
#if DEBUG
        if DesignCouncilFixture.current == nil {
            gameViewModel.enableLiveSync(directory: documentsDirectory)
        }
#else
        gameViewModel.enableLiveSync(directory: documentsDirectory)
#endif
        gameViewModel.updateAwayEndedOffer()
        _gameViewModel = StateObject(wrappedValue: gameViewModel)
        _gameEditorViewModel = StateObject(wrappedValue: GameEditorViewModel(templateLibrary: templateLibrary, draftDirectory: documentsDirectory))
        _historyViewModel = StateObject(wrappedValue: historyViewModel)
        _proAccess = StateObject(wrappedValue: ProAccessViewModel())
        _templateSync = StateObject(wrappedValue: syncEngine)
        _historySync = StateObject(wrappedValue: historySyncEngine)
        _ubiquitousSettingsStore = StateObject(wrappedValue: settingsStore)
    }

#if DEBUG
    /// `-resetPersistedState YES` (UI tests): a fresh folder for saved
    /// sessions, quick timers, drafts, templates and history, so no state from
    /// an earlier run is restored.
    private static let uiTestStateDirectory: URL? = {
        guard UserDefaults.standard.bool(forKey: "resetPersistedState") else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UITestState", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()
#endif

    var body: some View {
        TabView(selection: $selectedTab) {
            GamePlaybackView(
                timerViewModel: timerViewModel,
                gameViewModel: gameViewModel,
                soundManager: soundManager,
                proAccess: proAccess,
                templateSync: templateSync,
                historySync: historySync,
                onTimerStateChange: { [quickTimerStore, gameViewModel] in
                    if gameViewModel.hasActiveGame {
                        quickTimerStore.clear()
                    } else {
                        quickTimerStore.save(gameViewModel.timerViewModel)
                    }
                }
            )
            .tabItem {
                Label(Theme.Tab.timerTabTitle, systemImage: Theme.Tab.timerTabSymbol)
            }
            .tag(0)

            GameEditorView(
                editor: gameEditorViewModel,
                proAccess: proAccess,
                templateSync: templateSync,
                soundManager: soundManager,
                onPlayGame: { game in
                    gameViewModel.loadGame(game)
                    gameViewModel.startGame()
                    selectedTab = 0
                }
            )
            .tabItem {
                Label(Theme.Tab.editorTabTitle, systemImage: Theme.Tab.editorTabSymbol)
            }
            .tag(1)

            HistoryView(history: historyViewModel, proAccess: proAccess, onBrowseTemplates: { selectedTab = 1 })
                .tabItem {
                    Label(Theme.Tab.historyTabTitle, systemImage: Theme.Tab.historyTabSymbol)
                }
                .tag(2)
        }
        .onOpenURL(perform: handleOpenURL)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                gameViewModel.live?.activate()
                timerViewModel.refreshCountdown()
                WatchTemplateConnectivity.shared.retryLatestSnapshot()
            }
        }
        // App-wide, not per window: on iPad the app is away only when every
        // window is. Foreground arrives before the scene turns active.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            gameViewModel.appWentAway()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            gameViewModel.appReturned()
        }
        .task {
            // On screen means in use, also on a launch that skips the phase change.
            gameViewModel.appReturned()
            WatchTemplateConnectivity.shared.activate()
            gameEditorViewModel.refreshSavedTemplates()
            if gameViewModel.restoreSavedSession() {
                selectedTab = 0
            } else if !gameViewModel.hasActiveGame {
                quickTimerStore.restore(into: timerViewModel)
            }
#if DEBUG
            DesignCouncilFixture.current?.apply(to: gameViewModel)
#endif
        }
        .task(id: proAccess.isProUnlocked) {
            gameEditorViewModel.setWidgetPublishingEnabled(proAccess.isProUnlocked)
            await templateSync.setEnabled(proAccess.isProUnlocked)
            await historySync.setEnabled(proAccess.isProUnlocked)
        }
        .onChange(of: gameEditorViewModel.savedTemplates) { _, templates in
            guard proAccess.isProUnlocked else { return }
            templateSync.queueLocalTemplates(templates)
        }
        .onChange(of: historyViewModel.records) { _, records in
            guard proAccess.isProUnlocked else { return }
            historySync.queueLocalHistory(records)
        }
        .onChange(of: templateSync.changeRevision) { _, _ in
            gameEditorViewModel.refreshSavedTemplates()
        }
        .onChange(of: historySync.changeRevision) { _, _ in
            historyViewModel.loadRecords()
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard let deepLink = TurnTimerDeepLink(url: url) else { return }

        switch deepLink {
        case .template(let id):
            startSavedTemplate(id: id)
        case .starter(let id):
            startStarterTemplate(id: id)
        }
    }

    private func startSavedTemplate(id: UUID) {
        guard let document = try? templateLibrary.loadDocument(id: id) else { return }
        startGame(document.game)
    }

    private func startStarterTemplate(id: String) {
        guard let template = StarterTemplateLibrary.template(id: id) else { return }
        startGame(template.game)
    }

    private func startGame(_ game: GameSequence) {
        // A cold-launch deep link can arrive before the launch restore runs.
        // Restore first, so the saved session reaches History, not oblivion.
        gameViewModel.restoreSavedSession()
        gameViewModel.loadGame(game)
        gameViewModel.startGame()
        selectedTab = 0
    }
}
