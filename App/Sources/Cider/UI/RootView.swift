import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            if model.showOnboarding {
                OnboardingView()
                    .transition(.asymmetric(insertion: .opacity, removal: .scale(scale: 1.08).combined(with: .opacity)))
                    .zIndex(1)
            } else {
                MainView()
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                if let toast = model.toast {
                    ToastView(toast: toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let job = model.installer, !model.showOnboarding {
                    InstallerBanner(job: job)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let install = model.dx12Install, !model.showOnboarding {
                    DX12InstallBanner(install: install)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let found = model.foundGame, !model.showOnboarding {
                    FoundGameBanner(found: found)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 28)
            .animation(.spring(duration: 0.45), value: model.installer)
            .animation(.spring(duration: 0.45), value: model.foundGame)
            .animation(.spring(duration: 0.45), value: model.dx12Install == nil)
        }
        .overlay {
            if let busy = model.busyMessage {
                BusyOverlay(message: busy)
                    .transition(.opacity)
            }
        }
        .animation(.spring(duration: 0.4), value: model.busyMessage != nil)
        .sheet(isPresented: $model.showAbout) { AboutView() }
        .sheet(item: $model.pendingUninstall) { plan in UninstallSheet(plan: plan) }
        .sheet(item: $model.dx12Prompt) { game in DX12PromptSheet(game: game) }
        .sheet(item: $model.storeLogin) { kind in StoreLoginSheet(kind: kind) }
        .alert("Is this an installer?", isPresented: Binding(get: { model.pendingInstallerChoice != nil },
                                                              set: { if !$0 { model.pendingInstallerChoice = nil } })) {
            Button("Install") {
                if let url = model.pendingInstallerChoice { model.runInstaller(url) }
                model.pendingInstallerChoice = nil
            }
            Button("Add as a Game") {
                if let url = model.pendingInstallerChoice { model.addCustomGame(exe: url) }
                model.pendingInstallerChoice = nil
            }
            Button("Cancel", role: .cancel) { model.pendingInstallerChoice = nil }
        } message: {
            Text("\(model.pendingInstallerChoice?.lastPathComponent ?? "") looks like an installer. Cider can run it to install the game, and then add the game to your library.")
        }
        .sheet(isPresented: Binding(get: { model.updater.showSheet }, set: { model.updater.showSheet = $0 })) {
            UpdateSheet()
        }
        .tint(.cider)
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columnVisibility) {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            Group {
                switch model.selection {
                case .library: LibraryView()
                case .steam: SteamView()
                case .epic: StoreView(kind: .epic)
                case .gog: StoreView(kind: .gog)
                case .settings: SettingsView()
                case .diagnostics: DiagnosticsView()
                }
            }
            .frame(minWidth: 700, minHeight: 520)
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding(get: { model.selection }, set: { if let v = $0 { model.selection = v; model.selectedGameID = nil } })) {
            Section {
                ForEach([SidebarItem.library, .steam, .epic, .gog]) { item in
                    row(item)
                }
            }
            if !model.recentlyPlayed.isEmpty {
                Section("Recent") {
                    ForEach(model.recentlyPlayed.prefix(4)) { game in
                        Button {
                            model.selection = .library
                            withAnimation(.spring(duration: 0.55, bounce: 0.15)) { model.selectedGameID = game.appID }
                        } label: {
                            HStack(spacing: 10) {
                                CoverArt(game: game, compact: true)
                                    .frame(width: 22, height: 33)
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                Text(game.name).lineLimit(1)
                                Spacer(minLength: 0)
                                if model.activity[game.appID] == .running {
                                    Circle().fill(.green).frame(width: 7, height: 7)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section {
                ForEach([SidebarItem.settings, .diagnostics]) { item in
                    row(item)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                AppIconView(size: 30)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "Cider").font(.headline.weight(.heavy))
                    Text("PC games on your Mac").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let release = model.updater.availableRelease {
                    UpdateBanner(version: release.version)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                SteamStatusFooter()
            }
            .padding(12)
            .animation(.spring(duration: 0.5), value: model.updater.availableRelease?.version)
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.symbol)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            // The list doesn't report a click on the row that's already selected, so "Library"
            // wouldn't leave a game's page: handle that click here.
            .onTapGesture {
                model.selection = item
                if model.selectedGameID != nil {
                    withAnimation(.spring(duration: 0.5, bounce: 0.12)) { model.selectedGameID = nil }
                }
            }
            .tag(item)
    }
}

struct SteamStatusFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.selection = .steam
            model.selectedGameID = nil
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(red: 0.11, green: 0.16, blue: 0.27), Color(red: 0.06, green: 0.32, blue: 0.55)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text(initial).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white)
                }
                .frame(width: 30, height: 30)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(model.steamRunning ? .green : .gray).frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(!model.steamAvailable ? "Steam not installed" : (model.steamRunning ? "Steam open" : "Steam closed"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .glassSurface(cornerRadius: 14)
        }
        .buttonStyle(.plain)
    }

    private var name: String {
        guard let u = model.steamUser else {
            return model.steamAvailable ? String(localized: "Signed out") : String(localized: "No Steam")
        }
        return u.personaName.isEmpty ? u.accountName : u.personaName
    }

    private var initial: String {
        guard let u = model.steamUser else { return "?" }
        return String((u.personaName.isEmpty ? u.accountName : u.personaName).prefix(1)).uppercased()
    }
}

struct ToastView: View {
    let toast: AppModel.Toast
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? .orange : .green)
            Text(toast.message).font(.callout.weight(.medium))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassSurface(cornerRadius: 18)
        .frame(maxWidth: 560)
    }
}

struct BusyOverlay: View {
    let message: LocalizedStringKey
    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text(message).font(.headline)
            }
            .padding(30)
            .glassSurface(cornerRadius: 24)
        }
    }
}

/// Follows an installer running inside Cider until it closes.
struct InstallerBanner: View {
    @Environment(AppModel.self) private var model
    let job: AppModel.InstallerJob
    @State private var confirmCancel = false

    var body: some View {
        HStack(spacing: 14) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Installing \(job.name)").font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if job.windowPID != nil && job.phase == .waiting {
                Button("Show Installer") { model.showInstaller() }
                    .buttonStyle(.glassyCompact)
            }
            if job.phase != .finishing {
                Button("Cancel") { confirmCancel = true }
                    .buttonStyle(.glassyCompact)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 620)
        .glassSurface(cornerRadius: 18)
        .confirmationDialog(Text("Cancel the installation of \(job.name)?"), isPresented: $confirmCancel) {
            Button("Cancel Installation", role: .destructive) { model.cancelInstaller() }
            Button("Keep Installing", role: .cancel) {}
        } message: {
            Text("Cider closes the installer. Whatever it already copied may stay on disk.")
        }
    }

    private var detail: LocalizedStringKey {
        switch job.phase {
        case .starting:
            return job.slow ? "Still opening… If macOS asks for permission, click Allow. The window may also be behind other windows or on another screen."
                            : "Opening the installer. The first time it can take up to a minute."
        case .waiting:
            return job.windowPID == nil ? "The installer is still working. Cider will look for the game when it finishes."
                                        : "Follow the steps in the installer's window. Cider will add the game when it finishes."
        case .finishing:
            return "Looking for the game it installed…"
        }
    }
}

/// Confirms an uninstall, saying exactly what gets deleted.
struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let plan: Uninstaller.Plan

    var body: some View {
        let live = model.pendingUninstall?.id == plan.id ? model.pendingUninstall! : plan
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                CoverArt(game: plan.game, compact: true)
                    .frame(width: 64, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.15)))
                VStack(alignment: .leading, spacing: 6) {
                    Text(live.keepsFiles ? "Remove \(plan.game.name) from Cider?" : "Uninstall \(plan.game.name)?")
                        .font(.title2.weight(.bold))
                    Text(summary(live)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let folder = live.mainFolder {
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(displayPath(folder)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let size = live.size, size > 0 {
                        Text(Fmt.size(size)).font(.caption.weight(.semibold))
                    } else if live.size == nil {
                        ProgressView().controlSize(.mini)
                    }
                }
                .padding(10)
                .glassSurface(cornerRadius: 12)
            }
            if live.closesSteam {
                Label("Steam will close for a moment so it doesn't put the game back.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.pendingUninstall = nil; dismiss() }
                    .buttonStyle(.glassy)
                    .keyboardShortcut(.cancelAction)
                Button(live.keepsFiles ? "Remove" : "Uninstall") { model.uninstall(live) }
                    .buttonStyle(ProminentButtonStyle(destructive: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func summary(_ plan: Uninstaller.Plan) -> String {
        if plan.keepsFiles {
            return String(localized: "Its files are outside Cider, so they stay where they are. You can add it again any time.")
        }
        if plan.game.isCustom {
            return String(localized: "Deletes the folder its installer created inside Cider, with everything in it. Saved games kept in that folder are deleted too.")
        }
        return String(localized: "Deletes the game's files from Cider's Steam library. You can install it again from Steam; your cloud saves stay in your account.")
    }

    private func displayPath(_ url: URL) -> String {
        let c = model.paths.driveC.resolvingSymlinksInPath().path
        let p = url.resolvingSymlinksInPath().path
        if p.hasPrefix(c) { return "C:" + p.dropFirst(c.count).replacingOccurrences(of: "/", with: "\\") }
        return p.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// A game a launcher installed (found through the shortcut it created): add it to the library?
struct FoundGameBanner: View {
    @Environment(AppModel.self) private var model
    let found: AppModel.FoundGame

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: "sparkles", color: .ciderDeep, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("New game found: \(found.name)").font(.callout.weight(.semibold))
                Text("It was installed in Cider's Windows. Add it to your library to play it from here.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Not Now") { model.dismissFoundGame() }
                .buttonStyle(.glassyCompact)
            Button("Add") { model.addFoundGame() }
                .buttonStyle(.prominent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 620)
        .glassSurface(cornerRadius: 18)
    }
}

/// A DirectX 12 game was started without the DirectX 12 engine: offer to download it.
struct DX12PromptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let game: Game

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                IconBadge(symbol: "cube.transparent", color: .purple, size: 44)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(game.name) uses DirectX 12").font(.title2.weight(.bold))
                    Text("Cider runs DirectX 12 games with Apple's D3DMetal, in a second engine that shares your Steam, games and saves. It's downloaded once.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text("Download: \(Fmt.size(DX12Engine.downloadSize)) · On disk: \(Fmt.size(DX12Engine.installedSize))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Play Without It") {
                    model.updateSettings(for: game) { $0.engine = .standard }
                    dismiss()
                    model.play(game)
                }
                .buttonStyle(.glassy)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glassy)
                    .keyboardShortcut(.cancelAction)
                Button("Download and Play") { model.installDX12(thenPlay: game) }
                    .buttonStyle(.prominent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540)
    }
}

/// Follows the DirectX 12 engine download.
struct DX12InstallBanner: View {
    let install: AppModel.DX12Install

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: "cube.transparent", color: .purple, size: 32)
            VStack(alignment: .leading, spacing: 6) {
                Text("Installing DirectX 12").font(.callout.weight(.semibold))
                if install.phase == .unpacking {
                    ProgressView().progressViewStyle(.linear).tint(.cider)
                    Text("Unpacking…").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: install.progress).tint(.cider)
                    Text("\(Fmt.size(Int64(install.progress * Double(DX12Engine.downloadSize)))) of \(Fmt.size(DX12Engine.downloadSize))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 620)
        .glassSurface(cornerRadius: 18)
    }
}
