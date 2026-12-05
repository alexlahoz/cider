import Foundation

/// Epic Games Store and GOG libraries, through the open-source tools Heroic uses on Linux:
/// legendary (Epic) and gogdl (GOG), bundled in Cider.app/Contents/Resources/tools.
enum StoreKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case epic, gog
    var id: String { rawValue }
    var name: String { self == .epic ? "Epic Games" : "GOG" }
}

/// Which store game a library entry is.
struct StoreRef: Codable, Hashable, Sendable {
    var kind: StoreKind
    /// Epic's app name or GOG's product id.
    var id: String
}

/// A game in the user's store library.
struct StoreGame: Identifiable, Hashable, Sendable {
    var id: String { "\(kind.rawValue):\(storeID)" }
    let kind: StoreKind
    let storeID: String
    let title: String
    /// Vertical cover art, when the store has it.
    let cover: URL?
    /// Wide art, used when there's no vertical cover.
    let banner: URL?
}

/// How to start an installed store game.
struct StoreLaunch: Sendable {
    var exe: URL
    var arguments: [String]
    var workingDirectory: URL?
}

struct StoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class StoreClient: @unchecked Sendable {
    let paths: CiderPaths
    let kind: StoreKind

    init(_ kind: StoreKind, paths: CiderPaths = .shared) {
        self.kind = kind
        self.paths = paths
    }

    // MARK: locations

    private var tool: URL {
        let env = ProcessInfo.processInfo.environment
        let dir = env["CIDER_TOOLS"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.resourceURL!.appendingPathComponent("tools", isDirectory: true)
        return dir.appendingPathComponent(kind == .epic ? "legendary" : "gogdl")
    }

    private var configDir: URL { paths.data.appendingPathComponent("stores/\(kind.rawValue)", isDirectory: true) }
    private var gogAuthFile: URL { configDir.appendingPathComponent("auth.json") }

    /// Where its games are installed, inside Cider's Windows.
    var installBase: URL {
        paths.driveC.appendingPathComponent(kind == .epic ? "Epic Games" : "GOG Games", isDirectory: true)
    }

    var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool.path) }

    // MARK: running the tools

    struct Output: Sendable {
        let status: Int32
        let text: String
    }

    /// Runs the tool; `onLine` gets each line of output as it comes (progress).
    @discardableResult
    func run(_ args: [String], onLine: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = tool
        var allArgs = args
        if kind == .gog { allArgs = ["--auth-config-path", gogAuthFile.path] + args }
        p.arguments = allArgs
        var env = ProcessInfo.processInfo.environment
        env["LEGENDARY_CONFIG_PATH"] = configDir.path
        env["GOGDL_CONFIG_PATH"] = configDir.path
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        p.currentDirectoryURL = configDir
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let collector = LineCollector(onLine: onLine)
        out.fileHandleForReading.readabilityHandler = { h in collector.add(h.availableData, stdout: true) }
        err.fileHandleForReading.readabilityHandler = { h in collector.add(h.availableData, stdout: false) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Output, Error>) in
                p.terminationHandler = { proc in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    collector.add(out.fileHandleForReading.readDataToEndOfFile(), stdout: true)
                    collector.add(err.fileHandleForReading.readDataToEndOfFile(), stdout: false)
                    cont.resume(returning: Output(status: proc.terminationStatus, text: collector.stdout))
                }
                do { try p.run() } catch { cont.resume(throwing: error) }
            }
        } onCancel: {
            if p.isRunning { p.interrupt() }
        }
    }

    private func checked(_ out: Output, _ what: String) throws -> Output {
        guard out.status == 0 else { throw StoreError(message: String(localized: "\(kind.name): \(what) failed.")) }
        return out
    }

    private func json(_ text: String) -> Any? {
        // The tools may log before the JSON: take from the first { or [.
        guard let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...].utf8))
    }

    // MARK: account

    /// The signed-in account's name, or nil when signed out.
    func account() -> String? {
        switch kind {
        case .epic:
            let file = configDir.appendingPathComponent("user.json")
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return obj["displayName"] as? String ?? "Epic Games"
        case .gog:
            guard let data = try? Data(contentsOf: gogAuthFile),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], !obj.isEmpty else { return nil }
            return (obj.values.first as? [String: Any])?["user_id"].map { _ in "GOG" } ?? "GOG"
        }
    }

    /// Finishes signing in with the code the store's login page gave.
    func signIn(code: String) async throws {
        switch kind {
        case .epic: try checked(try await run(["auth", "--code", code]), String(localized: "Signing in"))
        case .gog: try checked(try await run(["auth", "--code", code]), String(localized: "Signing in"))
        }
        guard account() != nil else { throw StoreError(message: String(localized: "\(kind.name): signing in failed.")) }
    }

    func signOut() async {
        switch kind {
        case .epic: _ = try? await run(["auth", "--delete"])
        case .gog: try? FileManager.default.removeItem(at: gogAuthFile)
        }
    }

    /// The store's login page and how to spot the code in it.
    static func loginURL(_ kind: StoreKind) -> URL {
        switch kind {
        case .epic:
            let redirect = "https://www.epicgames.com/id/api/redirect?clientId=34a02cf8f4414e29b15921876da36f9a&responseType=code"
            return URL(string: "https://www.epicgames.com/id/login?redirectUrl=" + redirect.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)!
        case .gog:
            return URL(string: "https://auth.gog.com/auth?client_id=46899977096215655&redirect_uri=https%3A%2F%2Fembed.gog.com%2Fon_login_success%3Forigin%3Dclient&response_type=code&layout=galaxy")!
        }
    }

    // MARK: library

    func library() async throws -> [StoreGame] {
        switch kind {
        case .epic: return try await epicLibrary()
        case .gog: return try await gogLibrary()
        }
    }

    private func epicLibrary() async throws -> [StoreGame] {
        let out = try checked(try await run(["list", "--platform", "Windows", "--json"]), String(localized: "Loading the library"))
        guard let list = json(out.text) as? [[String: Any]] else { return [] }
        return list.compactMap { g in
            guard let app = g["app_name"] as? String, let title = g["app_title"] as? String else { return nil }
            let images = (g["metadata"] as? [String: Any])?["keyImages"] as? [[String: Any]] ?? []
            func image(_ type: String) -> URL? {
                (images.first { $0["type"] as? String == type }?["url"] as? String).flatMap(URL.init(string:))
            }
            return StoreGame(kind: .epic, storeID: app, title: title,
                             cover: image("DieselGameBoxTall") ?? image("OfferImageTall"),
                             banner: image("DieselGameBox") ?? image("OfferImageWide"))
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// GOG's access token (gogdl refreshes it when needed).
    private func gogToken() async throws -> String {
        let out = try checked(try await run(["auth"]), String(localized: "Signing in"))
        guard let obj = json(out.text) as? [String: Any], let token = obj["access_token"] as? String else {
            throw StoreError(message: String(localized: "GOG: sign in again."))
        }
        return token
    }

    private func gogLibrary() async throws -> [StoreGame] {
        let token = try await gogToken()
        var games: [StoreGame] = []
        var page = 1, pages = 1
        repeat {
            var req = URLRequest(url: URL(string: "https://embed.gog.com/account/getFilteredProducts?mediaType=1&page=\(page)")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { break }
            pages = obj["totalPages"] as? Int ?? 1
            for p in obj["products"] as? [[String: Any]] ?? [] {
                guard let id = (p["id"] as? Int).map(String.init) ?? p["id"] as? String,
                      let title = p["title"] as? String,
                      (p["worksOn"] as? [String: Any])?["Windows"] as? Bool ?? true else { continue }
                let image = (p["image"] as? String).flatMap { URL(string: "https:\($0)_product_card_v2_mobile_slider_639.jpg") }
                games.append(StoreGame(kind: .gog, storeID: id, title: title, cover: nil, banner: image))
            }
            page += 1
        } while page <= pages
        return games.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// GOG's vertical cover (from its games database), for the library.
    static func gogCover(_ id: String) async -> URL? {
        guard let url = URL(string: "https://gamesdb.gog.com/platforms/gog/external_releases/\(id)"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let game = obj["game"] as? [String: Any],
              let format = (game["vertical_cover"] as? [String: Any])?["url_format"] as? String else { return nil }
        return URL(string: format.replacingOccurrences(of: "{formatter}", with: "").replacingOccurrences(of: "{ext}", with: "jpg"))
    }

    // MARK: installing

    /// Downloads and installs a game. `progress` gets 0…1. Returns the game's folder.
    func install(_ game: StoreGame, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try FileManager.default.createDirectory(at: installBase, withIntermediateDirectories: true)
        let onLine: @Sendable (String) -> Void = { line in
            if let r = line.range(of: #"Progress: ([0-9]+(?:\.[0-9]+)?)"#, options: .regularExpression) {
                let number = line[r].dropFirst("Progress: ".count)
                if let v = Double(number) { progress(min(1, v / 100)) }
            }
        }
        switch kind {
        case .epic:
            let out = try await run(["-y", "install", game.storeID, "--base-path", installBase.path,
                                     "--platform", "Windows", "--skip-sdl", "--skip-dlcs"], onLine: onLine)
            try checked(out, String(localized: "Installing \(game.title)"))
            guard let folder = epicInstallPath(game.storeID) else {
                throw StoreError(message: String(localized: "\(game.title) was downloaded but Cider can't find it."))
            }
            return folder
        case .gog:
            let out = try await run(["download", game.storeID, "--platform", "windows", "--path", installBase.path,
                                     "--lang", Self.gogLanguage, "--skip-dlcs"], onLine: onLine)
            try checked(out, String(localized: "Installing \(game.title)"))
            guard let folder = gogFolder(game.storeID) else {
                throw StoreError(message: String(localized: "\(game.title) was downloaded but Cider can't find it."))
            }
            return folder
        }
    }

    private static var gogLanguage: String {
        let lang = Locale.preferredLanguages.first ?? "en-US"
        return lang.hasPrefix("es") ? "es-ES" : (lang.contains("-") ? lang : "en-US")
    }

    private func epicInstalled() -> [String: [String: Any]] {
        let file = configDir.appendingPathComponent("installed.json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
        return obj
    }

    private func epicInstallPath(_ app: String) -> URL? {
        (epicInstalled()[app]?["install_path"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// The folder gogdl installed a game into: the one with its goggame-<id>.info.
    func gogFolder(_ id: String) -> URL? {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: installBase, includingPropertiesForKeys: nil)) ?? []
        where fm.fileExists(atPath: dir.appendingPathComponent("goggame-\(id).info").path) {
            return dir
        }
        return nil
    }

    // MARK: launching

    func launchInfo(_ ref: StoreRef) async throws -> StoreLaunch {
        switch kind {
        case .epic:
            // legendary signs in to Epic and returns the game's command line (with its auth arguments).
            // --no-wine: Cider runs the game itself; without it legendary looks for CrossOver on macOS.
            let out = try checked(try await run(["launch", ref.id, "--json", "--skip-version-check", "--no-wine"]), String(localized: "Starting the game"))
            guard let obj = json(out.text) as? [String: Any], let exe = obj["game_executable"] as? String else {
                throw StoreError(message: String(localized: "Epic Games: the game couldn't be started."))
            }
            let dir = obj["game_directory"] as? String ?? epicInstallPath(ref.id)?.path ?? ""
            let exeURL = exe.hasPrefix("/") ? URL(fileURLWithPath: exe) : URL(fileURLWithPath: dir).appendingPathComponent(exe)
            var args: [String] = []
            for key in ["game_parameters", "egl_parameters", "user_parameters"] { args += obj[key] as? [String] ?? [] }
            let cwd = (obj["working_directory"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            return StoreLaunch(exe: exeURL, arguments: args, workingDirectory: cwd ?? exeURL.deletingLastPathComponent())
        case .gog:
            guard let folder = gogFolder(ref.id) else { throw StoreError(message: String(localized: "GOG: the game isn't installed.")) }
            return try Self.gogPlayTask(folder: folder, id: ref.id)
        }
    }

    /// The main "play task" in a GOG game's goggame-<id>.info.
    static func gogPlayTask(folder: URL, id: String) throws -> StoreLaunch {
        let info = folder.appendingPathComponent("goggame-\(id).info")
        guard let data = try? Data(contentsOf: info),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StoreError(message: String(localized: "GOG: the game's information is missing."))
        }
        let tasks = obj["playTasks"] as? [[String: Any]] ?? []
        guard let task = tasks.first(where: { $0["isPrimary"] as? Bool == true && $0["type"] as? String == "FileTask" })
                ?? tasks.first(where: { $0["type"] as? String == "FileTask" }),
              let path = task["path"] as? String else {
            throw StoreError(message: String(localized: "GOG: Cider can't find how to start the game."))
        }
        func unix(_ p: String) -> URL { folder.appendingPathComponent(p.replacingOccurrences(of: "\\", with: "/")) }
        let args = (task["arguments"] as? String).map(splitArguments) ?? []
        let cwd = (task["workingDir"] as? String).map(unix)
        let exe = unix(path)
        return StoreLaunch(exe: exe, arguments: args, workingDirectory: cwd ?? exe.deletingLastPathComponent())
    }

    /// Splits a Windows command line into arguments (double quotes group words).
    static func splitArguments(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        for ch in s {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == " " && !quoted { if !cur.isEmpty { out.append(cur); cur = "" }; continue }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The program a store game starts (for the library entry).
    func mainExecutable(_ game: StoreGame, folder: URL) -> URL? {
        switch kind {
        case .epic:
            guard let exe = epicInstalled()[game.storeID]?["executable"] as? String else { return nil }
            return folder.appendingPathComponent(exe.replacingOccurrences(of: "\\", with: "/"))
        case .gog:
            return try? Self.gogPlayTask(folder: folder, id: game.storeID).exe
        }
    }

    /// Forgets an Epic game in legendary's records (Cider deletes the files itself).
    func forget(_ ref: StoreRef) async {
        if kind == .epic { _ = try? await run(["-y", "uninstall", ref.id, "--keep-files"]) }
    }
}

/// Collects a process's output and passes each complete line on.
private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = ""
    private(set) var stdout = ""
    let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    func add(_ data: Data, stdout isStdout: Bool) {
        guard !data.isEmpty else { return }
        let text = String(decoding: data, as: UTF8.self)
        var lines: [String] = []
        lock.withLock {
            if isStdout { stdout += text }
            pending += text
            while let r = pending.rangeOfCharacter(from: CharacterSet(charactersIn: "\n\r")) {
                lines.append(String(pending[..<r.lowerBound]))
                pending = String(pending[r.upperBound...])
            }
        }
        for line in lines where !line.isEmpty { onLine?(line) }
    }
}
