import Foundation

/// Works out which files belong to a game and deletes them.
///
/// Deleting is permanent, so every path is checked against where it must live: Steam games
/// inside a library's `steamapps`, games added from outside Steam inside Cider's `drive_c`.
enum Uninstaller {
    struct Plan: Identifiable, Sendable {
        var id: Int { game.appID }
        let game: Game
        /// Files and folders that will be deleted (empty: only removed from the library).
        let targets: [URL]
        /// The folder shown to the user as "the game's folder".
        let mainFolder: URL?
        /// Steam has to be closed first (it rewrites its manifests while it runs).
        let closesSteam: Bool
        /// Bytes that deleting `targets` frees (nil while it's being measured).
        var size: Int64?

        /// A game from outside Steam whose files live outside Cider: only removed from the library.
        var keepsFiles: Bool { targets.isEmpty }
    }

    // MARK: Steam games

    /// The game folder, its manifest and the caches Steam keeps per game.
    static func steamTargets(for game: Game) -> [URL] {
        let dir = game.installDir.standardizedFileURL
        let common = dir.deletingLastPathComponent()
        let steamapps = common.deletingLastPathComponent()
        guard !game.isCustom, game.appID > 0,
              common.lastPathComponent.lowercased() == "common",
              steamapps.lastPathComponent.lowercased() == "steamapps",
              !dir.lastPathComponent.isEmpty, dir.lastPathComponent.lowercased() != "common" else { return [] }
        let id = String(game.appID)
        let candidates = [
            dir,
            steamapps.appendingPathComponent("appmanifest_\(id).acf"),
            steamapps.appendingPathComponent("shadercache/\(id)", isDirectory: true),
            steamapps.appendingPathComponent("workshop/content/\(id)", isDirectory: true),
            steamapps.appendingPathComponent("workshop/appworkshop_\(id).acf"),
            steamapps.appendingPathComponent("downloading/\(id)", isDirectory: true),
            steamapps.appendingPathComponent("temp/\(id)", isDirectory: true),
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: games from outside Steam

    /// Folders that hold more than one program: never deleted, Cider looks one level deeper.
    private static func isShared(_ name: String) -> Bool {
        let shared: Set<String> = [
            "windows", "users", "programdata", "program files", "program files (x86)", "common files",
            "microsoft", "windows nt", "internet explorer", "windows media player", "steam", "temp",
            "public", "appdata", "local", "locallow", "roaming", "programs", "desktop", "documents",
            "downloads", "games", "gog games", "epic games", "steamapps", "common", "my games", "saved games", "start menu",
            NSUserName().lowercased(),
        ]
        return shared.contains(name.lowercased())
    }

    /// The folder an installer created for this game inside Cider's `drive_c`
    /// (`C:\Program Files\Studio\Game\game.exe` → `C:\Program Files\Studio`), or nil when the
    /// executable lives outside Cider or Cider can't tell its folder apart from other programs.
    static func installFolder(of exe: URL, driveC: URL, otherExecutables: [URL]) -> URL? {
        let c = ProcessScanner.canonicalPath(driveC.path)
        let e = ProcessScanner.canonicalPath(exe.path)
        guard e.hasPrefix(c + "/") else { return nil }
        let others = otherExecutables.map { ProcessScanner.canonicalPath($0.path) }.filter { $0 != e }
        let parts = e.dropFirst(c.count + 1).split(separator: "/").map(String.init)
        // Inside a Steam library: those files are Steam's, never deleted as a custom game.
        if parts.contains(where: { $0.lowercased() == "steamapps" }) { return nil }
        // The last part is the .exe itself: the folder is at most its parent.
        var i = 0
        while i < parts.count - 1 {
            let candidate = c + "/" + parts[0...i].joined(separator: "/")
            let holdsOtherGames = others.contains { $0.hasPrefix(candidate + "/") }
            if isShared(parts[i]) || holdsOtherGames {
                i += 1
                continue
            }
            return URL(fileURLWithPath: candidate, isDirectory: true)
        }
        return nil
    }

    // MARK: deleting

    /// Deletes every target. Returns the ones that couldn't be deleted.
    static func delete(_ targets: [URL]) -> [URL] {
        var failed: [URL] = []
        for url in targets where FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.removeItem(at: url) } catch { failed.append(url) }
        }
        return failed
    }

    static func size(of targets: [URL]) -> Int64 {
        targets.reduce(0) { total, url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return total }
            if isDir.boolValue { return total + AppModel.folderSize(url, limitDepth: 64) }
            let bytes = (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0
            return total + Int64(bytes)
        }
    }
}
