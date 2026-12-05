import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case library, steam, epic, gog, settings, diagnostics
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .library: return "Library"
        case .steam: return "Steam"
        case .epic: return "Epic Games"
        case .gog: return "GOG"
        case .settings: return "Settings"
        case .diagnostics: return "Diagnostics"
        }
    }

    var symbol: String {
        switch self {
        case .library: return "square.grid.2x2.fill"
        case .steam: return "bag.fill"
        case .epic: return "e.square.fill"
        case .gog: return "g.square.fill"
        case .settings: return "gearshape.fill"
        case .diagnostics: return "stethoscope"
        }
    }
}

enum GameActivity: Equatable {
    case idle, launching, running
}

@Observable
@MainActor
final class AppModel {
    let paths = CiderPaths.shared
    let wine: WineEnvironment
    let steam: SteamManager
    let launcher: GameLauncher
    let library: SteamLibrary
    let setup: SetupModel
    let updater = Updater()

    var state: PersistentState { didSet { if !demoMode { state.save(to: paths.stateFile) } } }
    var games: [Game] = []
    var activity: [Int: GameActivity] = [:]
    /// Games being closed from Cider ("Close Game").
    var closing: Set<Int> = []
    var steamRunning = false
    var steamUser: SteamManager.SteamUser?
    var selection: SidebarItem = .library
    var selectedGameID: Int?
    var showOnboarding: Bool
    var showAbout = false
    var toast: Toast?
    var busyMessage: LocalizedStringKey?
    var demoMode = false

    private var sessionStarts: [Int: Date] = [:]
    private var hiddenForGame = false
    private var launchDeadline: [Int: Date] = [:]
    private var monitorTask: Task<Void, Never>?
    private var lastLibraryStamp: Date?

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        var isError = false
    }

    /// The live model, for AppKit callbacks (Finder "Open with").
    static weak var current: AppModel?

    init() {
        let wine = WineEnvironment()
        let steam = SteamManager(wine: wine)
        self.wine = wine
        self.steam = steam
        self.launcher = GameLauncher(wine: wine, steam: steam)
        self.library = SteamLibrary(paths: .shared)
        let state = PersistentState.load(from: CiderPaths.shared.stateFile)
        self.state = state
        let defaults = UserDefaults.standard
        self.demoMode = defaults.bool(forKey: "CiderDemo")
        self.showOnboarding = !state.onboardingComplete || defaults.string(forKey: "CiderOnboardingPreview") != nil
        self.setup = SetupModel()
        setup.model = self
        if let s = defaults.string(forKey: "CiderSection"), let item = SidebarItem(rawValue: s) { selection = item }
        if demoMode {
            loadDemo()
            showOnboarding = defaults.string(forKey: "CiderOnboardingPreview") != nil
        } else {
            reloadLibrary()
            steamUser = steam.currentUser
        }
        if defaults.integer(forKey: "CiderDetail") != 0 { selectedGameID = defaults.integer(forKey: "CiderDetail") }
        if let preview = defaults.string(forKey: "CiderOnboardingPreview") {
            setup.preview(preview)
        }
        startMonitor()
        Self.current = self
        refreshDX12()
        if !demoMode { updater.checkOnLaunch() }
        if !demoMode, paths.prefixExists {
            let wine = wine
            Task.detached(priority: .utility) { wine.isolateUserFolders() }
        }
    }

    // MARK: settings

    var language: String { state.settings.steamLanguage.steamName }

    func settings(for game: Game) -> GameSettings { state.games[String(game.appID)] ?? GameSettings() }

    func updateSettings(for game: Game, _ change: (inout GameSettings) -> Void) {
        var s = settings(for: game)
        change(&s)
        state.games[String(game.appID)] = s
    }

    func effectiveDisplay(for game: Game) -> DisplayMode { (settings(for: game).display ?? state.settings.defaultDisplay).normalized }

    func session(for game: Game?) -> SteamSession {
        let s = game.map { settings(for: $0) } ?? GameSettings()
        let display = game.map { effectiveDisplay(for: $0) } ?? state.settings.defaultDisplay.normalized
        let engine = game.map { effectiveEngine(for: $0) } ?? .standard
        return SteamSession(desktop: display.desktopSize,
                            fpsHUD: s.fpsHUD ?? state.settings.fpsHUD,
                            msync: s.msync ?? state.settings.msync,
                            resizable: state.settings.resizableWindows ?? true,
                            renderScale: (s.renderScale ?? 1) > 1 ? s.renderScale : nil,
                            engine: engine == .standard ? nil : engine)
    }

    // MARK: DirectX 12

    /// A download of the DirectX 12 engine in progress.
    struct DX12Install: Equatable {
        var progress: Double = 0
        var phase: Phase = .downloading
        enum Phase: Equatable { case downloading, unpacking }
    }

    var dx12Installed: Bool { dx12EngineVersion != nil }
    /// Re-read after installs/removals so SwiftUI refreshes.
    var dx12EngineVersion: String?
    var dx12Install: DX12Install?
    /// A DirectX 12 game the user tried to play without the engine: offer to download it.
    var dx12Prompt: Game?

    func refreshDX12() { dx12EngineVersion = DX12Engine.isInstalled(paths) ? DX12Engine.version : nil }

    /// The Wine a game runs on: what the user chose, or the DirectX 12 engine for DirectX 12 games.
    func effectiveEngine(for game: Game) -> WineEngine {
        let chosen = settings(for: game).engine ?? (graphics(for: game)?.api == .dx12 ? .dx12 : .standard)
        return chosen == .dx12 && dx12Installed ? .dx12 : .standard
    }

    func installDX12(thenPlay game: Game? = nil) {
        guard dx12Install == nil else { return }
        guard DX12Engine.isSupported else {
            showToast(String(localized: "DirectX 12 needs macOS 26 or later."), error: true); return
        }
        dx12Prompt = nil
        dx12Install = DX12Install()
        let paths = paths
        Task {
            do {
                try await DX12Engine.install(paths) { p in
                    Task { @MainActor in
                        self.dx12Install?.progress = p
                        if p >= 1 { self.dx12Install?.phase = .unpacking }
                    }
                }
                dx12Install = nil
                refreshDX12()
                wine.appendLog("DirectX 12 engine \(DX12Engine.version) installed")
                showToast(String(localized: "DirectX 12 is ready."))
                if let game { play(game) }
            } catch {
                dx12Install = nil
                refreshDX12()
                if !(error is CancellationError) {
                    showToast(String(localized: "The DirectX 12 engine couldn't be installed: \(error.localizedDescription)"), error: true)
                }
            }
        }
    }

    func removeDX12() {
        Task {
            if wine.currentEngine == .dx12 {
                busyMessage = "Closing Steam…"
                try? await steam.shutdown()
                steamRunning = false
                busyMessage = nil
            }
            await wine.killAll()
            DX12Engine.remove(paths)
            refreshDX12()
            showToast(String(localized: "DirectX 12 engine removed."))
        }
    }

    var hasAntiCheatFreeMode: (Game) -> Bool { { GameLauncher.antiCheatFree[$0.appID] != nil } }

    /// Known games default to windowed when they run as normal macOS windows.
    func opensWindowed(_ game: Game) -> Bool {
        settings(for: game).windowed ?? (effectiveDisplay(for: game) == .native)
    }

    func skipsAntiCheat(_ game: Game) -> Bool {
        hasAntiCheatFreeMode(game) && (settings(for: game).skipAntiCheat ?? true)
    }

    func stats(for game: Game) -> PlayStats { state.stats[String(game.appID)] ?? PlayStats() }

    func lastPlayed(_ game: Game) -> Date? {
        [game.lastPlayed, stats(for: game).lastPlayed].compactMap { $0 }.max()
    }

    func playtimeMinutes(_ game: Game) -> Int {
        max(game.playtimeMinutes ?? 0, Int(stats(for: game).totalSeconds / 60))
    }

    func graphics(for game: Game) -> GraphicsInfo? { state.graphics[String(game.appID)] }

    var recentlyPlayed: [Game] {
        games.filter { lastPlayed($0) != nil }.sorted { lastPlayed($0)! > lastPlayed($1)! }
    }

    // MARK: library

    func reloadLibrary() {
        guard !demoMode else { return }
        let lib = library
        let custom = (state.customGames ?? []).map(\.asGame)
        Task.detached(priority: .utility) {
            let found = (lib.games() + custom).sorted { $0.sortName < $1.sortName }
            await MainActor.run {
                self.games = found
                self.probeGraphics()
            }
        }
    }

    private func probeGraphics() {
        let missing = games.filter { state.graphics[String($0.appID)] == nil && $0.isInstalled }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .background) {
            var found: [Int: GraphicsInfo] = [:]
            for g in missing {
                let info = g.customExe.flatMap { GraphicsProbe.inspect($0) } ?? GraphicsProbe.probe(gameDir: g.installDir)
                if let info { found[g.appID] = info }
            }
            await MainActor.run {
                for (id, info) in found { self.state.graphics[String(id)] = info }
            }
        }
    }

    private var libraryStamp: Date? {
        library.libraryFolders().compactMap {
            try? $0.appendingPathComponent("steamapps").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
    }

    // MARK: monitoring

    private func startMonitor() {
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    private func tick() async {
        guard !demoMode else { return }
        let data = paths.data
        let all = await Task.detached(priority: .utility) { ProcessScanner.allWindowsProcesses() }.value
        let root = ProcessScanner.canonicalPath(data.path)
        let procs = all.filter { $0.cwd?.hasPrefix(root) == true }
        let running = steam.isSteamRunning(procs)
        if running != steamRunning { steamRunning = running }
        let user = steam.currentUser
        if user != steamUser { steamUser = user }
        let now = Date()
        for game in games {
            let isUp = GameLauncher.isRunning(game, in: game.isCustom ? all : procs)
            let current = activity[game.appID] ?? .idle
            if isUp {
                if current != .running {
                    activity[game.appID] = .running
                    sessionStarts[game.appID] = now
                    launchDeadline[game.appID] = nil
                    // Step aside so the game gets the whole Mac (no glass window to composite).
                    if state.settings.hideWhilePlaying ?? true, NSApp.isActive || current == .launching {
                        hiddenForGame = true
                        NSApp.hide(nil)
                    }
                }
            } else if current == .running {
                activity[game.appID] = .idle
                closing.remove(game.appID)
                recordSession(game, end: now)
                if hiddenForGame && !activity.values.contains(.running) {
                    hiddenForGame = false
                    NSApp.unhide(nil)
                }
            } else if current == .launching, let deadline = launchDeadline[game.appID], now > deadline {
                activity[game.appID] = .idle
                launchDeadline[game.appID] = nil
                showToast(game.isCustom ? String(localized: "\(game.name) didn't open.")
                                        : String(localized: "\(game.name) didn't open. Check the Steam window."), error: true)
            }
        }
        scanCounter += 1
        if scanCounter % 4 == 0 { await scanForNewGames() }
        if let stamp = libraryStamp, stamp != lastLibraryStamp {
            lastLibraryStamp = stamp
            reloadLibrary()
        }
    }

    private func recordSession(_ game: Game, end: Date) {
        guard let start = sessionStarts.removeValue(forKey: game.appID) else { return }
        var s = stats(for: game)
        s.totalSeconds += end.timeIntervalSince(start)
        s.lastPlayed = end
        state.stats[String(game.appID)] = s
    }

    // MARK: actions

    func play(_ game: Game) {
        guard activity[game.appID, default: .idle] == .idle else { return }
        if demoMode {
            activity[game.appID] = .launching
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                activity[game.appID] = .running
            }
            return
        }
        if graphics(for: game)?.api == .dx12 && settings(for: game).engine != .standard && !dx12Installed {
            if DX12Engine.isSupported {
                // Offer the DirectX 12 engine; the game starts once it's installed.
                dx12Prompt = game
                return
            }
            showToast(String(localized: "\(game.name) uses DirectX 12, which needs macOS 26 or later. It may not start."), error: true)
        }
        if let ac = GameLauncher.antiCheatFree[game.appID] == nil ? GameLauncher.antiCheat(in: game.installDir) : nil {
            showToast(String(localized: "\(game.name) uses \(ac), which doesn't run on a Mac. It will probably not start or close at once."), error: true)
        }
        activity[game.appID] = .launching
        // Games outside Steam open quickly: if nothing shows up within a minute, say so.
        launchDeadline[game.appID] = Date().addingTimeInterval(game.isCustom ? 60 : 240)
        let session = session(for: game)
        let current = state.lastSession
        var args = settings(for: game).extraArguments.split(separator: " ").map(String.init)
        let language = language
        let direct = skipsAntiCheat(game) ? GameLauncher.antiCheatFree[game.appID] : nil
        let windowed = opensWindowed(game)
        if GameWindowConfig.isSupported(game.appID) {
            // Games whose settings file Cider knows: set the mode there.
            GameWindowConfig.apply(appID: game.appID, windowed: windowed, prefix: paths)
        } else if windowed {
            // Everyone else: ask the engine (Unity / Unreal / Source) on the command line.
            let extra = GameWindowConfig.windowedArguments(for: GameWindowConfig.engine(of: game.installDir))
            if !extra.isEmpty && !args.contains(extra[0]) { args += extra }
        }
        if game.isCustom {
            let store = customGame(for: game)?.store
            Task {
                do {
                    if let store {
                        // Epic and GOG games start through their store's tool (Epic adds its sign-in arguments).
                        let info = try await StoreClient(store.kind, paths: paths).launchInfo(store)
                        try await launcher.launchCustom(game, session: session, current: current, extraArgs: info.arguments + args,
                                                        executable: info.exe, workingDirectory: info.workingDirectory)
                        return
                    }
                    try await launcher.launchCustom(game, session: session, current: current, extraArgs: args)
                } catch {
                    activity[game.appID] = .idle
                    showToast(error.localizedDescription, error: true)
                }
            }
            return
        }
        Task {
            do {
                let used = try await launcher.launch(game, session: session, current: current, language: language,
                                                     extraArgs: args, direct: direct)
                state.lastSession = used
            } catch {
                activity[game.appID] = .idle
                showToast(error.localizedDescription, error: true)
            }
        }
    }

    private var openingSteam = false

    // MARK: games from outside Steam

    /// Files opened with Cider (Finder "Open With"): installers run, executables are added.
    func handleOpen(_ urls: [URL]) {
        selection = .library
        selectedGameID = nil
        NSApp.activate(ignoringOtherApps: true)
        for url in urls { addFromFile(url) }
    }

    /// A Windows installer running inside Cider, shown in the installer banner.
    struct InstallerJob: Equatable {
        enum Phase: Equatable {
            /// Wine is starting the installer (the first time can take a minute).
            case starting
            /// The installer's window is open: the user follows its steps.
            case waiting
            /// The installer closed: Cider is looking for what it installed.
            case finishing
        }
        let name: String
        var phase: Phase = .starting
        /// The process that owns the installer's window ("Show Installer").
        var windowPID: Int32?
        /// Still no window after a long while.
        var slow = false
    }

    var installer: InstallerJob?
    var installerRunning: Bool { installer != nil }
    /// Executables an installer just created, offered to the user to add.
    var installerResults: [URL]? = nil
    /// Names of the installer's shortcuts, for the programs they open.
    var installerNames: [URL: String] = [:]
    /// A game a launcher installed, offered in a banner.
    var foundGame: FoundGame?
    private var scanCounter = 0
    /// How the last installer ended, for the results sheet.
    var installerOutcome = InstallerOutcome(name: "", exitCode: 0)
    /// A file the user picked that looks like an installer: install it, or add it as a game?
    var pendingInstallerChoice: URL?
    /// The uninstall waiting for the user's confirmation.
    var pendingUninstall: Uninstaller.Plan?

    // Epic Games and GOG (see AppModel+Stores.swift)
    var storeAccounts: [StoreKind: String] = [:]
    var storeLibraries: [StoreKind: [StoreGame]] = [:]
    var storeLoading: Set<StoreKind> = []
    var storeErrors: [StoreKind: String] = [:]
    var storeDownload: StoreDownload?
    var storeLogin: StoreKind?
    var storeTask: Task<Void, Never>?

    struct InstallerOutcome: Equatable {
        var name: String
        var exitCode: Int32
    }

    private var installerProcess: Process?
    private var installerSnapshot: InstallerSnapshot?
    private var installerCancelled = false
    /// Cider's copy of the running installer, deleted when it's done.
    private var installerStaging: URL?

    private func finishInstallerCleanup() {
        guard let folder = installerStaging else { return }
        installerStaging = nil
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    func customGame(for game: Game) -> CustomGame? {
        (state.customGames ?? []).first { $0.numericID == game.appID }
    }

    /// An .exe or .msi the user picked or dropped: installers are offered to run, games are added.
    func addFromFile(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "msi":
            runInstaller(url)
        case "exe":
            if Installers.looksLikeInstaller(url) { pendingInstallerChoice = url } else { addCustomGame(exe: url) }
        default:
            showToast(String(localized: "Choose the game's .exe file, or an installer (.exe, .msi)."), error: true)
        }
    }

    /// Adds a Windows executable to the library (name guessed, artwork looked up on Steam)
    /// and opens its page.
    func addCustomGame(exe: URL, name: String? = nil) {
        guard exe.pathExtension.lowercased() == "exe" else {
            showToast(String(localized: "Choose the game's .exe file."), error: true); return
        }
        guard FileManager.default.isReadableFile(atPath: exe.path) else {
            showToast(String(localized: "Cider can't read \(exe.lastPathComponent)."), error: true); return
        }
        guard Installers.isWindowsExecutable(exe) else {
            showToast(String(localized: "\(exe.lastPathComponent) isn't a Windows program."), error: true); return
        }
        selection = .library
        if let existing = (state.customGames ?? []).first(where: { $0.exePath == exe.path }) {
            showToast(String(localized: "That game is already in your library."))
            withAnimation(.spring(duration: 0.55, bounce: 0.15)) { selectedGameID = existing.numericID }
            return
        }
        let game = CustomGame(name: name ?? Self.guessName(for: exe), exePath: exe.path)
        state.customGames = (state.customGames ?? []) + [game]
        games = (games + [game.asGame]).sorted { $0.sortName < $1.sortName }
        reloadLibrary()
        withAnimation(.spring(duration: 0.55, bounce: 0.15)) { selectedGameID = game.numericID }
        showToast(String(localized: "\(game.name) added to your library."))
        let id = game.id, name = game.name
        let dir = exe.deletingLastPathComponent()
        Task {
            let size = await Task.detached(priority: .utility) { Self.folderSize(dir, limitDepth: 6) }.value
            if var list = state.customGames, let i = list.firstIndex(where: { $0.id == id }) {
                list[i].sizeBytes = size
                state.customGames = list
            }
            if let match = await StoreSearch.bestMatch(for: name) { setArtwork(id: id, appID: match) } else { reloadLibrary() }
        }
    }

    func setArtwork(id: UUID, appID: Int?) {
        guard var list = state.customGames, let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].artworkAppID = appID
        state.customGames = list
        state.graphics[String(list[i].numericID)] = nil
        reloadLibrary()
    }

    func refreshArtwork(_ game: Game) {
        guard let c = customGame(for: game) else { return }
        Task {
            let match = await StoreSearch.bestMatch(for: c.name)
            setArtwork(id: c.id, appID: match)
            showToast(match == nil ? String(localized: "Couldn't find \(c.name) on Steam.") : String(localized: "Artwork updated."),
                      error: match == nil)
        }
    }

    func renameCustomGame(_ game: Game, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var list = state.customGames,
              let i = list.firstIndex(where: { $0.numericID == game.appID }) else { return }
        list[i].name = trimmed
        state.customGames = list
        reloadLibrary()
        refreshArtwork(list[i].asGame)
    }

    /// Removes a game from outside Steam from the library. Its files stay where they are.
    func removeCustomGame(_ game: Game) {
        forget(game)
        showToast(String(localized: "\(game.name) removed from Cider. Its files are still on your Mac."))
    }

    /// Drops everything Cider keeps about a game (library entry, settings, cover).
    private func forget(_ game: Game) {
        let key = String(game.appID)
        if game.isCustom { state.customGames = (state.customGames ?? []).filter { $0.numericID != game.appID } }
        state.games[key] = nil
        state.graphics[key] = nil
        if let cover = coverURL(for: game) { try? FileManager.default.removeItem(at: cover) }
        state.covers?[key] = nil
        if selectedGameID == game.appID {
            withAnimation(.spring(duration: 0.5, bounce: 0.12)) { selectedGameID = nil }
        }
        games.removeAll { $0.appID == game.appID }
        reloadLibrary()
    }

    // MARK: uninstalling

    /// Games from outside Steam can only be deleted when an installer put them inside Cider.
    func installFolder(of game: Game) -> URL? {
        guard let exe = game.customExe else { return nil }
        let others = (state.customGames ?? []).filter { $0.numericID != game.appID }.map(\.exeURL)
        return Uninstaller.installFolder(of: exe, driveC: paths.driveC, otherExecutables: others)
    }

    /// True when "Uninstall" deletes the game's files (Steam games, and games installed inside Cider).
    func canUninstall(_ game: Game) -> Bool { !game.isCustom || installFolder(of: game) != nil }

    /// Opens the uninstall confirmation, measuring how much space it frees.
    func askToUninstall(_ game: Game) {
        guard activity[game.appID, default: .idle] == .idle else {
            showToast(String(localized: "Close \(game.name) before uninstalling it."), error: true); return
        }
        let plan: Uninstaller.Plan
        if game.isCustom {
            let folder = installFolder(of: game)
            plan = Uninstaller.Plan(game: game, targets: folder.map { [$0] } ?? [],
                                    mainFolder: folder ?? game.customExe?.deletingLastPathComponent(),
                                    closesSteam: false, size: folder == nil ? 0 : nil)
        } else {
            let targets = Uninstaller.steamTargets(for: game)
            guard !targets.isEmpty else {
                showToast(String(localized: "Cider couldn't find \(game.name)'s files."), error: true); return
            }
            plan = Uninstaller.Plan(game: game, targets: targets, mainFolder: game.installDir,
                                    closesSteam: steam.isSteamRunning(), size: nil)
        }
        pendingUninstall = plan
        guard plan.size == nil else { return }
        let targets = plan.targets
        Task {
            let size = await Task.detached(priority: .userInitiated) { Uninstaller.size(of: targets) }.value
            if pendingUninstall?.id == plan.id { pendingUninstall?.size = size }
        }
    }

    /// Deletes the game's files (closing Steam first for Steam games) and forgets it.
    func uninstall(_ plan: Uninstaller.Plan) {
        pendingUninstall = nil
        let game = plan.game
        guard activity[game.appID, default: .idle] == .idle else { return }
        if plan.keepsFiles { removeCustomGame(game); return }
        Task {
            if !game.isCustom && steam.isSteamRunning() {
                // Steam rewrites its manifests while it runs: close it so the game stays uninstalled.
                busyMessage = "Closing Steam…"
                try? await steam.shutdown()
                steamRunning = false
            }
            busyMessage = "Uninstalling \(game.name)…"
            wine.appendLog("Uninstalling \(game.name): \(plan.targets.map(\.path).joined(separator: ", "))")
            let targets = plan.targets
            let failed = await Task.detached(priority: .userInitiated) { Uninstaller.delete(targets) }.value
            if let store = customGame(for: game)?.store { await StoreClient(store.kind, paths: paths).forget(store) }
            forget(game)
            busyMessage = nil
            if failed.isEmpty {
                let freed = plan.size.map { Fmt.size($0) }
                showToast(freed.map { String(localized: "\(game.name) uninstalled. \($0) freed.") }
                          ?? String(localized: "\(game.name) uninstalled."))
            } else {
                showToast(String(localized: "Some of \(game.name)'s files couldn't be deleted."), error: true)
                if let first = failed.first { reveal(first) }
            }
        }
    }

    // MARK: covers

    /// The cover image the user picked for this game, if any.
    func coverURL(for game: Game) -> URL? {
        guard let name = state.covers?[String(game.appID)] else { return nil }
        return paths.covers.appendingPathComponent(name)
    }

    func chooseCover(for game: Game) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a cover for \(game.name)")
        panel.message = String(localized: "A vertical image works best (for example 600 × 900).")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { setCover(for: game, from: url) }
    }

    /// Copies an image into Cider's covers folder and uses it as the game's cover.
    func setCover(for game: Game, from url: URL) {
        guard let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0 else {
            showToast(String(localized: "That file isn't an image Cider can open."), error: true); return
        }
        let key = String(game.appID)
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
        let name = "\(key)-\(Int(Date().timeIntervalSince1970)).\(ext)"
        let dest = paths.covers.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: paths.covers, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            showToast(String(localized: "The cover couldn't be saved: \(error.localizedDescription)"), error: true); return
        }
        if let old = coverURL(for: game) { try? FileManager.default.removeItem(at: old) }
        var covers = state.covers ?? [:]
        covers[key] = name
        state.covers = covers
        showToast(String(localized: "Cover updated."))
    }

    func removeCover(for game: Game) {
        if let old = coverURL(for: game) { try? FileManager.default.removeItem(at: old) }
        state.covers?[String(game.appID)] = nil
    }

    // MARK: installers

    /// Runs an installer (.exe / .msi) inside Cider's Windows. A banner follows it until it
    /// closes; then Cider offers the executables it created.
    func runInstaller(_ url: URL) {
        guard installer == nil else {
            showToast(String(localized: "Another installer is running. Finish it first."), error: true); return
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            showToast(String(localized: "Cider can't read \(url.lastPathComponent)."), error: true); return
        }
        let ext = url.pathExtension.lowercased()
        if ext == "exe" && !Installers.isWindowsExecutable(url) {
            showToast(String(localized: "\(url.lastPathComponent) isn't a Windows program."), error: true); return
        }
        let name = Installers.displayName(for: url)
        installer = InstallerJob(name: name)
        installerCancelled = false
        selection = .library
        selectedGameID = nil
        let paths = paths
        let stagingRoot = paths.downloads.appendingPathComponent("installers", isDirectory: true)
        Task {
            let prepared = await Task.detached(priority: .userInitiated) { () -> (InstallerSnapshot, Result<InstallerStaging.Staged, Error>) in
                (InstallerSnapshot.take(paths: paths), Result { try InstallerStaging.stage(url, into: stagingRoot) })
            }.value
            let snapshot = prepared.0
            installerSnapshot = snapshot
            let staged: InstallerStaging.Staged
            switch prepared.1 {
            case .success(let s): staged = s
            case .failure(let error):
                installer = nil
                showToast(String(localized: "The installer couldn't start: \(error.localizedDescription)"), error: true)
                return
            }
            installerStaging = staged.folder
            guard installer != nil, !installerCancelled else { finishInstallerCleanup(); installer = nil; return }
            let args = ext == "msi" ? ["msiexec", "/i", WineEnvironment.windowsPath(staged.installer)] : [staged.installer.path]
            do {
                installerProcess = try wine.spawn(args, cwd: staged.installer.deletingLastPathComponent()) { status in
                    Task { @MainActor in await self.installerExited(status: status) }
                }
            } catch {
                finishInstallerCleanup()
                installer = nil
                showToast(String(localized: "The installer couldn't start: \(error.localizedDescription)"), error: true)
                return
            }
            watchInstallerWindows(known: snapshot.windows)
        }
    }

    /// Follows the installer's windows: brings the first one to the front and remembers
    /// which process owns it (the banner's "Show Installer").
    private func watchInstallerWindows(known: Set<Int>) {
        Task {
            var waited = 0
            var broughtToFront = false
            while installer != nil, installer?.phase != .finishing {
                let windows = await Task.detached(priority: .utility) { Installers.wineWindows() }.value
                if let w = windows.last(where: { !known.contains($0.id) }) {
                    installer?.windowPID = w.pid
                    installer?.slow = false
                    if installer?.phase == .starting { installer?.phase = .waiting }
                    if !broughtToFront {
                        broughtToFront = true
                        Installers.bringToFront(pid: w.pid)
                    }
                } else if installer?.windowPID == nil && waited >= 75 {
                    installer?.slow = true
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                waited += 1
            }
        }
    }

    func showInstaller() {
        guard let pid = installer?.windowPID else { return }
        Installers.bringToFront(pid: pid)
    }

    /// Stops the installer and anything it started.
    func cancelInstaller() {
        guard installer != nil else { return }
        installerCancelled = true
        installerProcess?.terminate()
        if let snapshot = installerSnapshot {
            Task.detached(priority: .userInitiated) {
                for p in snapshot.newProcesses() { kill(p.pid, SIGTERM) }
            }
        }
        if installerProcess == nil && installer?.phase == .starting {
            // Still copying: the start-up task sees the flag and stops.
            installer = nil
            showToast(String(localized: "Installation cancelled."))
        }
    }

    private func installerExited(status: Int32) async {
        installerProcess = nil
        guard let job = installer, let snapshot = installerSnapshot else { return }
        if installerCancelled {
            installer = nil
            finishInstallerCleanup()
            showToast(String(localized: "Installation cancelled."))
            return
        }
        installer?.phase = .finishing
        wine.appendLog("Installer \(job.name) exited with code \(status)")
        let paths = paths
        let deadline = Date().addingTimeInterval(3 * 3600)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        var found: [URL] = []
        var shortcuts: [Shortcuts.Shortcut] = []
        var createdLinks: [URL] = []
        while true {
            let (new, helpers, links, created) = await Task.detached(priority: .utility) {
                let created = Shortcuts.files(paths).filter { $0.modified >= snapshot.started.addingTimeInterval(-5) }.map(\.url)
                return (snapshot.newExecutables(paths: paths), snapshot.newProcesses(), Shortcuts.resolve(created, paths: paths), created)
            }.value
            // What the installer's shortcuts open comes first: that's the game or its launcher.
            shortcuts = links
            createdLinks = created
            let linked = links.map(\.target)
            found = linked + new.filter { exe in !linked.contains { $0.path.lowercased() == exe.resolvingSymlinksInPath().path.lowercased() } }
            // Some installers hand over to another setup program and close: wait for it.
            if !new.isEmpty || helpers.isEmpty || installerCancelled || Date() > deadline { break }
            installer?.phase = .waiting
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        // The installer's own shortcuts are covered by the results sheet, not offered again.
        markShortcutsSeen(createdLinks)
        installer = nil
        installerSnapshot = nil
        finishInstallerCleanup()
        if installerCancelled {
            showToast(String(localized: "Installation cancelled."))
            return
        }
        installerOutcome = InstallerOutcome(name: job.name, exitCode: status)
        installerNames = Dictionary(shortcuts.map { ($0.target, $0.name) }, uniquingKeysWith: { a, _ in a })
        installerResults = found
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: games installed by launchers

    /// A program a launcher (or anything else) installed, found through the shortcut it created.
    struct FoundGame: Identifiable, Equatable {
        var id: URL { shortcut }
        let name: String
        let exe: URL
        let shortcut: URL
    }

    func markShortcutsSeen(_ files: [URL]) {
        var seen = Set(state.seenShortcuts ?? [])
        let before = seen.count
        for f in files { seen.insert(f.path.lowercased()) }
        if seen.count != before || state.seenShortcuts == nil { state.seenShortcuts = Array(seen).sorted() }
    }

    /// Looks for new shortcuts in Cider's Windows (desktop, Start menu). The first time, the
    /// ones already there are only remembered.
    func scanForNewGames() async {
        guard installer == nil, installerResults == nil, foundGame == nil, !showOnboarding else { return }
        let paths = paths
        let seen = Set(state.seenShortcuts ?? [])
        let firstScan = state.seenShortcuts == nil
        let files = await Task.detached(priority: .utility) { Shortcuts.files(paths).map(\.url) }.value
        let new = files.filter { !seen.contains($0.path.lowercased()) }
        guard !new.isEmpty else { if firstScan { state.seenShortcuts = [] }; return }
        if firstScan { markShortcutsSeen(new); return }
        let resolved = await Task.detached(priority: .utility) { Shortcuts.resolve(new, paths: paths) }.value
        let library = Set(games.compactMap { $0.customExe.map { ProcessScanner.canonicalPath($0.path).lowercased() } })
        // Shortcuts to programs not installed yet (a launcher still downloading) wait for later.
        let pending = new.filter { file in !resolved.contains { $0.file == file } && Self.shortcutTargetMissing(file, paths: paths) }
        markShortcutsSeen(new.filter { !pending.contains($0) })
        guard let first = resolved.first(where: { !library.contains($0.target.path.lowercased()) }) else { return }
        foundGame = FoundGame(name: first.name, exe: first.target, shortcut: first.file)
    }

    private nonisolated static func shortcutTargetMissing(_ file: URL, paths: CiderPaths) -> Bool {
        guard let data = try? Data(contentsOf: file), let win = Shortcuts.target(of: data),
              let url = paths.unixPath(forWindowsPath: win) else { return false }
        return url.pathExtension.lowercased() == "exe" && !FileManager.default.fileExists(atPath: url.path)
    }

    func addFoundGame() {
        guard let g = foundGame else { return }
        foundGame = nil
        addCustomGame(exe: g.exe, name: g.name)
    }

    func dismissFoundGame() { foundGame = nil }

    nonisolated static func installedExecutables(in paths: CiderPaths) -> Set<URL> {
        let c = paths.driveC
        let user = NSUserName()
        let roots = ["Program Files", "Program Files (x86)", "Games", "GOG Games",
                     "users/\(user)/AppData/Local", "users/\(user)/AppData/Roaming", "users/\(user)/Desktop",
                     "users/Public/Desktop"]
        let skipped: Set<String> = ["steam", "temp", "microsoft", "cef", "common files", "internet explorer",
                                    "windows media player", "windows nt", "easyanticheat_eos", "packages"]
        var out = Set<URL>()
        for r in roots {
            let dir = c.appendingPathComponent(r, isDirectory: true)
            guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let f as URL in e {
                if e.level > 6 { e.skipDescendants(); continue }
                if e.level == 1 && skipped.contains(f.lastPathComponent.lowercased()) { e.skipDescendants(); continue }
                if f.pathExtension.lowercased() == "exe" { out.insert(f.standardizedFileURL) }
            }
        }
        // Folders some installers create straight in C:\ (C:\MyGame).
        let standard: Set<String> = ["windows", "users", "programdata", "program files", "program files (x86)", "games", "gog games"]
        for top in (try? FileManager.default.contentsOfDirectory(at: c, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        where !standard.contains(top.lastPathComponent.lowercased()) {
            guard let e = FileManager.default.enumerator(at: top, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let f as URL in e {
                if e.level > 5 { e.skipDescendants(); continue }
                if f.pathExtension.lowercased() == "exe" { out.insert(f.standardizedFileURL) }
            }
        }
        return out
    }

    nonisolated static func guessName(for exe: URL) -> String {
        let generic: Set<String> = ["launcher", "game", "start", "play", "setup", "main", "client", "app", "run", "bin",
                                    "binaries", "win64", "win32", "x64", "x86", "64", "32", "release", "shipping"]
        var base = exe.deletingPathExtension().lastPathComponent
        base = base.replacingOccurrences(of: "-Win64-Shipping", with: "").replacingOccurrences(of: "_", with: " ")
        if generic.contains(base.lowercased()) || base.count <= 2 {
            var dir = exe.deletingLastPathComponent()
            while generic.contains(dir.lastPathComponent.lowercased()) && dir.pathComponents.count > 2 {
                dir = dir.deletingLastPathComponent()
            }
            base = dir.lastPathComponent
        }
        // "MyCoolGame" -> "My Cool Game"
        var out = ""
        for (i, ch) in base.enumerated() {
            if i > 0, ch.isUppercase, let prev = out.last, prev.isLowercase { out.append(" ") }
            out.append(ch)
        }
        out = out.trimmingCharacters(in: .whitespaces)
        // "hollow knight" -> "Hollow Knight"
        if out == out.lowercased() { out = out.capitalized }
        return out
    }

    nonisolated static func folderSize(_ dir: URL, limitDepth: Int) -> Int64 {
        var total: Int64 = 0
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        for case let f as URL in e {
            if e.level > limitDepth { e.skipDescendants(); continue }
            total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// Before an update replaces the app: quit Steam and any game (they run from inside the bundle).
    func prepareForUpdate() async {
        try? await steam.shutdown()
        await wine.killAll()
    }

    /// Steam is optional: true once its client is installed and up to date.
    var steamAvailable: Bool { demoMode || (steam.isInstalled && steam.isBootstrapped) }

    /// Runs the Steam part of the first-run assistant (when it was skipped).
    func installSteam() {
        setup.reset()
        withAnimation(.spring(duration: 0.6)) { showOnboarding = true }
        setup.start()
    }

    func openSteam(_ uri: String? = nil) {
        guard !demoMode, !openingSteam else { return }
        guard steamAvailable else {
            selection = .steam
            selectedGameID = nil
            return
        }
        openingSteam = true
        Task {
            defer { openingSteam = false }
            do {
                if steam.isSteamRunning() {
                    try steam.send(uri.map { [$0] } ?? ["steam://open/main"], language: language)
                } else {
                    let session = session(for: nil)
                    try await steam.start(session: session, language: language, extra: uri.map { [$0] } ?? [])
                    state.lastSession = session
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                bringWineToFront()
            } catch {
                showToast(error.localizedDescription, error: true)
            }
        }
    }

    /// Steam's windows belong to Wine processes: bring them in front of Cider.
    func bringWineToFront() {
        let procs = steam.processes()
        let preferred = procs.filter { $0.lowercased.contains("explorer.exe /desktop") } + procs.filter { $0.lowercased.contains("steamwebhelper") }
        for p in preferred {
            if let app = NSRunningApplication(processIdentifier: p.pid), app.activationPolicy != .prohibited {
                app.activate()
                return
            }
        }
    }

    func quitSteam() {
        Task {
            busyMessage = "Quitting Steam…"
            try? await steam.shutdown()
            busyMessage = nil
            steamRunning = false
        }
    }

    /// Closes a running game (the "Playing" button's "Close Game"). Steam stays open.
    func stopGame(_ game: Game) {
        guard activity[game.appID] == .running, !closing.contains(game.appID) else { return }
        closing.insert(game.appID)
        if demoMode {
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                activity[game.appID] = .idle
                closing.remove(game.appID)
            }
            return
        }
        let dataDir = paths.data
        wine.appendLog("Closing \(game.name) from Cider")
        Task {
            let closed = await GameLauncher.stop(game, dataDir: dataDir)
            await tick()
            closing.remove(game.appID)
            if !closed {
                showToast(String(localized: "\(game.name) couldn't be closed."), error: true)
            }
        }
    }

    func killEverything() {
        Task {
            busyMessage = "Closing everything…"
            await wine.killAll()
            for (id, a) in activity where a != .idle {
                if let g = games.first(where: { $0.appID == id }) { recordSession(g, end: Date()) }
                activity[id] = .idle
            }
            busyMessage = nil
            steamRunning = false
            showToast(String(localized: "Steam and all games have been closed."))
        }
    }

    func repairEnvironment() {
        Task {
            busyMessage = "Repairing the environment…"
            await wine.killAll()
            var opts = WineEnvironment.Options()
            opts.engine = .standard
            _ = try? await wine.run(["wineboot", "-u"], options: opts, timeout: 600)
            await wine.waitForServer(timeout: 120)
            try? await steam.applyPrefixDefaults(language: language)
            steam.patchWebhelper()
            try? await steam.installService()
            await wine.killAll()
            state.graphics = [:]
            reloadLibrary()
            busyMessage = nil
            showToast(String(localized: "Environment repaired."))
        }
    }

    func resetEverything() {
        Task {
            busyMessage = "Deleting game data…"
            await wine.killAll()
            try? FileManager.default.removeItem(at: paths.prefix)
            var s = PersistentState()
            s.settings = state.settings
            state = s
            games = []
            busyMessage = nil
            setup.reset()
            withAnimation(.spring(duration: 0.6)) { showOnboarding = true }
        }
    }

    func finishOnboarding() {
        state.onboardingComplete = true
        reloadLibrary()
        steamUser = steam.currentUser
        withAnimation(.spring(duration: 0.7, bounce: 0.15)) { showOnboarding = false }
    }

    func showToast(_ message: String, error: Bool = false) {
        withAnimation(.spring) { toast = Toast(message: message, isError: error) }
        let id = toast?.id
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if toast?.id == id { withAnimation(.easeOut) { toast = nil } }
        }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: demo data (screenshots / design review only)

    private func loadDemo() {
        let sample: [(Int, String, Int, Int)] = [
            (459220, "Halo Wars: Definitive Edition", 2_710, 10_077_325_749),
            (1145360, "Hades", 3_900, 15_000_000_000),
            (413150, "Stardew Valley", 12_400, 650_000_000),
            (367520, "Hollow Knight", 5_200, 9_000_000_000),
            (504230, "Celeste", 900, 1_200_000_000),
            (292030, "The Witcher 3: Wild Hunt", 0, 50_000_000_000),
            (620, "Portal 2", 640, 12_000_000_000),
            (646570, "Slay the Spire", 1_800, 1_000_000_000),
        ]
        games = sample.enumerated().map { i, s in
            Game(appID: s.0, name: s.1, installDir: URL(fileURLWithPath: "/tmp/\(s.0)"), sizeOnDisk: Int64(s.3),
                 stateFlags: i == 5 ? 6 : 4,
                 lastPlayed: s.2 > 0 ? Date().addingTimeInterval(-Double(i * 86_400 + 3_600 * (i + 1))) : nil,
                 playtimeMinutes: s.2)
        }
        activity[1145360] = .running
        steamRunning = true
        steamUser = .init(steamID: "1", accountName: "demo", personaName: String(localized: "Player"), mostRecent: true)
        for g in games {
            state.graphics[String(g.appID)] = GraphicsInfo(api: g.appID == 620 ? .dx9 : .dx11, is64Bit: true, executable: "game.exe")
        }
    }
}
