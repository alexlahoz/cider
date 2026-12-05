import AppKit
import SwiftUI

/// A store game being downloaded (one at a time), shown in the download banner.
struct StoreDownload: Equatable {
    let game: StoreGame
    var progress: Double = 0
    var finishing = false
}

extension AppModel {
    /// The library entry for a store game, when it's installed.
    func installedEntry(_ game: StoreGame) -> CustomGame? {
        (state.customGames ?? []).first { $0.store == StoreRef(kind: game.kind, id: game.storeID) }
    }

    /// Reads the account and loads the library (when signed in).
    func refreshStore(_ kind: StoreKind) {
        let client = StoreClient(kind, paths: paths)
        guard client.isAvailable else {
            storeErrors[kind] = String(localized: "This copy of Cider doesn't include the \(kind.name) tools.")
            return
        }
        storeAccounts[kind] = client.account()
        guard storeAccounts[kind] != nil, !storeLoading.contains(kind) else { return }
        storeLoading.insert(kind)
        storeErrors[kind] = nil
        Task {
            do {
                storeLibraries[kind] = try await client.library()
            } catch {
                storeErrors[kind] = error.localizedDescription
            }
            storeLoading.remove(kind)
        }
    }

    /// Called by the login page with the code it captured.
    func finishStoreLogin(_ kind: StoreKind, code: String) {
        storeLogin = nil
        storeLoading.insert(kind)
        Task {
            do {
                try await StoreClient(kind, paths: paths).signIn(code: code)
                storeLoading.remove(kind)
                showToast(String(localized: "Signed in to \(kind.name)."))
                refreshStore(kind)
            } catch {
                storeLoading.remove(kind)
                showToast(error.localizedDescription, error: true)
            }
        }
    }

    func signOutStore(_ kind: StoreKind) {
        Task {
            await StoreClient(kind, paths: paths).signOut()
            storeAccounts[kind] = nil
            storeLibraries[kind] = nil
        }
    }

    func installStoreGame(_ game: StoreGame) {
        guard storeDownload == nil else {
            showToast(String(localized: "Another download is in progress. Wait for it to finish."), error: true); return
        }
        let client = StoreClient(game.kind, paths: paths)
        storeDownload = StoreDownload(game: game)
        wine.appendLog("\(game.kind.name): installing \(game.title) (\(game.storeID))")
        storeTask = Task {
            do {
                let folder = try await client.install(game) { p in
                    Task { @MainActor in self.storeDownload?.progress = p }
                }
                storeDownload?.finishing = true
                guard let exe = client.mainExecutable(game, folder: folder),
                      FileManager.default.fileExists(atPath: exe.path) else {
                    throw StoreError(message: String(localized: "\(game.title) was downloaded but Cider can't find its program."))
                }
                storeDownload = nil
                addCustomGame(exe: exe, name: game.title)
                if var list = state.customGames, let i = list.firstIndex(where: { $0.exePath == exe.path }) {
                    list[i].store = StoreRef(kind: game.kind, id: game.storeID)
                    state.customGames = list
                    let id = list[i].numericID
                    Task { await self.downloadStoreCover(game, gameID: id) }
                }
                showToast(String(localized: "\(game.title) is installed."))
            } catch {
                storeDownload = nil
                if error is CancellationError || Task.isCancelled {
                    showToast(String(localized: "Download stopped. Install it again to continue where it stopped."))
                } else {
                    wine.appendLog("\(game.kind.name): \(game.title) failed: \(error)")
                    showToast(String(localized: "\(game.title) couldn't be installed: \(error.localizedDescription)"), error: true)
                }
            }
            storeTask = nil
        }
    }

    func cancelStoreDownload() { storeTask?.cancel() }

    /// Uses the store's cover art as the game's cover.
    private func downloadStoreCover(_ game: StoreGame, gameID: Int) async {
        var url = game.cover
        if url == nil, game.kind == .gog { url = await StoreClient.gogCover(game.storeID) }
        guard let url = url ?? game.banner,
              let (data, _) = try? await URLSession.shared.data(from: url), NSImage(data: data) != nil else { return }
        let name = "\(gameID)-\(game.kind.rawValue).\(url.pathExtension.isEmpty ? "jpg" : url.pathExtension)"
        try? FileManager.default.createDirectory(at: paths.covers, withIntermediateDirectories: true)
        guard (try? data.write(to: paths.covers.appendingPathComponent(name))) != nil else { return }
        var covers = state.covers ?? [:]
        covers[String(gameID)] = name
        state.covers = covers
    }
}
