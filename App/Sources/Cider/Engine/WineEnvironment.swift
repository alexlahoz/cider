import Foundation

/// Runs Wine commands against Cider's private prefix.
///
/// Processes are spawned directly with `Process` (never through `nohup`, `env` or other
/// SIP-protected binaries, which would strip the `DYLD_*` variables Wine relies on).
final class WineEnvironment: @unchecked Sendable {
    let paths: CiderPaths

    init(paths: CiderPaths = .shared) {
        self.paths = paths
    }

    struct Options: Sendable {
        var msync = true
        var fpsHUD = false
        var resizableWindows = true
        /// Windows sees the screen this many times smaller; macOS scales windows up (patched winemac).
        var renderScale: Double?
        var extra: [String: String] = [:]
        /// Which Wine runs it (nil: the one the prefix is already running on).
        var engine: WineEngine?
    }

    // MARK: engines

    private var engineMarker: URL { paths.prefix.appendingPathComponent(".cider-engine") }

    /// The engine the prefix's programs run on (or last ran on).
    var currentEngine: WineEngine {
        (try? String(contentsOf: engineMarker, encoding: .utf8)).flatMap { WineEngine(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? .standard
    }

    /// The engine that will actually run: the DirectX 12 one only when it is installed.
    func resolve(_ engine: WineEngine?) -> WineEngine {
        let e = engine ?? currentEngine
        return e == .dx12 && !DX12Engine.isInstalled(paths) ? .standard : e
    }

    func wineRoot(_ engine: WineEngine) -> URL { engine == .dx12 ? DX12Engine.wineRoot(paths) : paths.wineRoot }
    func wineBinary(_ engine: WineEngine) -> URL { wineRoot(engine).appendingPathComponent("bin/wine") }
    func wineserverBinary(_ engine: WineEngine) -> URL { wineRoot(engine).appendingPathComponent("bin/wineserver") }

    /// Gets the prefix ready for `engine`. Both engines share it, but only one can run at a time
    /// (each has its own wineserver), and each would otherwise "update" the prefix to its own
    /// Wine version every time the other one had used it.
    func prepare(_ engine: WineEngine) {
        guard paths.prefixExists else { return }
        let fm = FileManager.default
        let previous = currentEngine
        if previous != engine {
            // Stop whatever runs on the other engine (a no-op when nothing does).
            let p = Process()
            p.executableURL = wineserverBinary(previous)
            p.arguments = ["-k"]
            p.environment = ["WINEPREFIX": paths.prefix.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                let deadline = Date().addingTimeInterval(15)
                while p.isRunning && Date() < deadline { usleep(100_000) }
            }
            usleep(500_000)
            try? engine.rawValue.write(to: engineMarker, atomically: true, encoding: .utf8)
            appendLog("Engine: \(previous.rawValue) → \(engine.rawValue)")
        }
        let stamp = paths.prefix.appendingPathComponent(".update-timestamp")
        let saved = paths.prefix.appendingPathComponent(".cider-update-timestamp")
        let content = (try? String(contentsOf: stamp, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if engine == .dx12 {
            // The DirectX 12 engine never updates the prefix: Cider's own Wine owns it.
            if content != "disable" {
                try? (content ?? "").write(to: saved, atomically: true, encoding: .utf8)
                try? "disable\n".write(to: stamp, atomically: true, encoding: .utf8)
            }
            // CrossOver keeps the Windows user's files in C:\users\crossover: make that the same
            // folder, so Steam's login, settings and saves are the same on both engines.
            let users = paths.driveC.appendingPathComponent("users", isDirectory: true)
            let link = users.appendingPathComponent("crossover")
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != NSUserName() {
                if fm.fileExists(atPath: link.path) {
                    let old = users.appendingPathComponent("crossover-\(Int(Date().timeIntervalSince1970))")
                    if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil { try? fm.removeItem(at: link) }
                    else { try? fm.moveItem(at: link, to: old) }
                }
                try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: NSUserName())
            }
        } else if content == "disable" {
            let previousStamp = (try? String(contentsOf: saved, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let previousStamp, !previousStamp.isEmpty {
                try? (previousStamp + "\n").write(to: stamp, atomically: true, encoding: .utf8)
            } else {
                try? fm.removeItem(at: stamp)
            }
        }
    }

    func environment(_ options: Options = Options()) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // Keep the inherited environment small and predictable.
        for key in env.keys where key.hasPrefix("WINE") || key.hasPrefix("DXMT") || key.hasPrefix("MTL_") || key.hasPrefix("CIDER_RESIZABLE") || key.hasPrefix("CIDER_RENDER") {
            env.removeValue(forKey: key)
        }
        // Windows programs see the Mac's environment. This one (set by some shells and developer
        // tools) stops programs from being found in the current folder, which installers rely on
        // when they unpack a helper (HoYoPlay's 7z.exe) and run it by name.
        env.removeValue(forKey: "NoDefaultCurrentDirectoryInExePath")
        env["WINEPREFIX"] = paths.prefix.path
        env["WINEDEBUG"] = "-all"
        env["WINEMSYNC"] = options.msync ? "1" : "0"
        env["DXMT_LOG_PATH"] = paths.logs.path
        env["MTL_HUD_ENABLED"] = options.fpsHUD ? "1" : "0"
        env["CIDER_RESIZABLE_WINDOWS"] = options.resizableWindows ? "1" : "0"
        if let scale = options.renderScale, scale > 1 {
            env["CIDER_RENDER_SCALE"] = String(scale)
        }
        let engine = resolve(options.engine)
        env["PATH"] = wineRoot(engine).appendingPathComponent("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        if engine == .dx12 {
            // CrossOver's Wine reports the user as "crossover" unless told otherwise, which would
            // change Windows' per-user encryption keys (and log Steam out).
            env["CX_REPORT_REAL_USERNAME"] = "1"
        }
        for (k, v) in options.extra { env[k] = v }
        // winemenubuilder turns Windows shortcuts into Mac apps and menu entries: never wanted.
        // Wine Mono and Gecko are not shipped: without this, a prefix update stops on a dialog
        // offering to download them.
        let overrides = [env["WINEDLLOVERRIDES"], "winemenubuilder.exe=d", "mscoree,mshtml="].compactMap { $0 }.filter { !$0.isEmpty }
        env["WINEDLLOVERRIDES"] = overrides.joined(separator: ";")
        return env
    }

    /// The shared log, opened in append mode so Wine processes and Cider never overwrite each other.
    private func logHandle() -> FileHandle? {
        paths.ensureDirectories()
        let fd = open(paths.wineLog.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func appendLog(_ line: String) {
        guard let h = logHandle() else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        h.write("[cider \(stamp)] \(line)\n".data(using: .utf8)!)
        try? h.close()
    }

    /// Starts `wine <args>` and returns the running process. Output goes to the Wine log.
    @discardableResult
    func spawn(_ args: [String], options: Options = Options(), cwd: URL? = nil,
               onExit: (@Sendable (Int32) -> Void)? = nil) throws -> Process {
        let engine = resolve(options.engine)
        prepare(engine)
        var opts = options
        opts.engine = engine
        return try launch(executable: wineBinary(engine), args: args, options: opts, cwd: cwd, onExit: onExit)
    }

    @discardableResult
    func launch(executable: URL, args: [String], options: Options = Options(), cwd: URL? = nil,
                onExit: (@Sendable (Int32) -> Void)? = nil) throws -> Process {
        let p = Process()
        p.executableURL = executable
        p.arguments = args
        p.environment = environment(options)
        p.currentDirectoryURL = cwd ?? paths.data
        let log = logHandle()
        p.standardOutput = log ?? FileHandle.nullDevice
        p.standardError = log ?? FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        if let onExit {
            p.terminationHandler = { proc in onExit(proc.terminationStatus) }
        }
        appendLog("$ \(executable.lastPathComponent) \(Self.redacted(args).joined(separator: " "))")
        try p.run()
        try? log?.close()
        return p
    }

    /// Runs `wine <args>` and waits for it to finish.
    @discardableResult
    func run(_ args: [String], options: Options = Options(), timeout: TimeInterval? = nil) async throws -> Int32 {
        let engine = resolve(options.engine)
        prepare(engine)
        var opts = options
        opts.engine = engine
        return try await runExecutable(wineBinary(engine), args: args, options: opts, timeout: timeout)
    }

    @discardableResult
    func runExecutable(_ exe: URL, args: [String], options: Options = Options(), timeout: TimeInterval? = nil) async throws -> Int32 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
            do {
                let once = OnceFlag()
                let p = try launch(executable: exe, args: args, options: options) { status in
                    if once.take() { cont.resume(returning: status) }
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if p.isRunning { p.terminate() }
                    }
                }
            } catch {
                cont.resume(throwing: error)
            }
        }
    }

    /// Captures stdout of `wine <args>` (used for `reg query`).
    func capture(_ args: [String], timeout: TimeInterval = 20) async -> String {
        await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let p = Process()
            p.executableURL = wineBinary(resolve(nil))
            p.arguments = args
            p.environment = environment()
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            let once = OnceFlag()
            p.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if once.take() { cont.resume(returning: String(decoding: data, as: UTF8.self)) }
            }
            do { try p.run() } catch {
                if once.take() { cont.resume(returning: "") }
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if p.isRunning { p.terminate() }
            }
        }
    }

    // MARK: user folders

    /// Wine links the Windows user's Desktop, Documents, Downloads, Music, Pictures and Videos
    /// to the Mac's own folders. macOS protects those, so the first time a program writes there
    /// (an installer creating a desktop shortcut, a game saving to Documents) macOS asks for
    /// permission and the program waits, frozen, until someone answers. Each becomes a normal
    /// folder inside Cider's Windows instead. The placeholder file keeps Wine from turning an
    /// empty folder back into a link when it updates the prefix.
    func isolateUserFolders() {
        let fm = FileManager.default
        let home = paths.driveC.appendingPathComponent("users/\(NSUserName())", isDirectory: true)
        for name in ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"] {
            let url = home.appendingPathComponent(name, isDirectory: true)
            let isLink = (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
            if isLink { try? fm.removeItem(at: url) }
            guard isLink || !fm.fileExists(atPath: url.path) else { continue }
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            fm.createFile(atPath: url.appendingPathComponent("desktop.ini").path, contents: Data("[.ShellClassInfo]\r\n".utf8))
            appendLog("User folder \(name) is now inside Cider's Windows")
        }
    }

    // MARK: wineserver

    func killAll() async {
        _ = try? await runExecutable(paths.wineserver, args: ["-k"], timeout: 20)
        if DX12Engine.isInstalled(paths) {
            _ = try? await runExecutable(wineserverBinary(.dx12), args: ["-k"], timeout: 20)
        }
    }

    func waitForServer(timeout: TimeInterval = 300) async {
        _ = try? await runExecutable(wineserverBinary(resolve(nil)), args: ["-w"], timeout: timeout)
    }

    // MARK: registry

    /// Imports registry content (REGEDIT4 syntax, without the header) in one go.
    func importRegistry(_ body: String) async throws {
        let file = paths.data.appendingPathComponent("cider-import.reg")
        let text = "REGEDIT4\r\n\r\n" + body.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
        try text.data(using: .utf8)!.write(to: file)
        try await run(["regedit", "/S", Self.windowsPath(file)], timeout: 60)
        try? FileManager.default.removeItem(at: file)
    }

    /// Arguments as written to the log: sign-in codes and tokens (Epic's -AUTH_PASSWORD…) hidden.
    static func redacted(_ args: [String]) -> [String] {
        args.map { a in
            let lower = a.lowercased()
            guard let eq = a.firstIndex(of: "="),
                  ["password", "token", "epicovt", "auth_login", "epicuserid", "epicusername"].contains(where: lower.contains)
            else { return a }
            return String(a[...eq]) + "…"
        }
    }

    /// Unix path as seen from Windows through the Z: drive.
    static func windowsPath(_ url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    static func regEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Thread-safe one-shot flag used to resume continuations exactly once.
final class OnceFlag: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
