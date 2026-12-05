import AppKit
import CoreGraphics
import Foundation

/// Recognises Windows installers and finds the windows Wine opens for them.
enum Installers {
    /// Markers that setup tools leave in their executables (Inno Setup, NSIS, InstallShield,
    /// WiX bundles and 7-Zip self-extracting installers).
    private static let signatures = ["JR.Inno.Setup", "Inno Setup Setup Data", "Nullsoft.NSIS.exehead",
                                     "NullsoftInst", "InstallShield", "WixBundleManifest", ";!@Install@!UTF-8!"]

    /// True for .msi files and for executables that look like a setup program
    /// (by name, or by the markers setup tools leave inside).
    static func looksLikeInstaller(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "msi" { return true }
        guard ext == "exe" else { return false }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        if ["setup", "install", "instalar", "instalador"].contains(where: name.contains) { return true }
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 4 * 1024 * 1024) else { return false }
        return signatures.contains { head.range(of: Data($0.utf8)) != nil }
    }

    /// True when the file starts like a Windows program (the "MZ" header).
    static func isWindowsExecutable(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 2)) == Data("MZ".utf8)
    }

    /// A readable name for an installer: "PetitPlanet_install_ua_460f.exe" → "Petit Planet".
    static func displayName(for url: URL) -> String {
        var base = url.deletingPathExtension().lastPathComponent
        // GOG style: "setup_hollow_knight_1.5.78_(64bit)_(12345)" → "hollow_knight_1.5.78"
        for prefix in ["setup_", "setup-", "install_", "install-"] where base.lowercased().hasPrefix(prefix) {
            base = String(base.dropFirst(prefix.count))
        }
        if let r = base.range(of: "_(") { base = String(base[..<r.lowerBound]) }
        for cut in ["_install", "-install", " install", "_setup", "-setup", " setup", "setup_", "setup-", "install_", "install-"] {
            if let r = base.range(of: cut, options: .caseInsensitive), r.lowerBound > base.startIndex {
                base = String(base[..<r.lowerBound])
                break
            }
        }
        base = base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let guessed = AppModel.guessName(for: URL(fileURLWithPath: "/x/\(base).exe"))
        return guessed.isEmpty ? url.lastPathComponent : guessed
    }

    // MARK: windows

    struct Window: Hashable, Sendable {
        let id: Int
        let pid: Int32
    }

    /// Visible windows that belong to Wine processes (installers, games, Steam…).
    static func wineWindows() -> [Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            let owner = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            guard owner.contains("wine"), (w[kCGWindowLayer as String] as? Int ?? 1) == 0,
                  let id = w[kCGWindowNumber as String] as? Int,
                  let pid = w[kCGWindowOwnerPID as String] as? Int else { return nil }
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let width = b["Width"] as? Double ?? 0, height = b["Height"] as? Double ?? 0
            guard width >= 160, height >= 100 else { return nil }
            return Window(id: id, pid: Int32(pid))
        }
    }

    /// Brings a Wine process's windows in front of everything else.
    @MainActor
    static func bringToFront(pid: Int32) {
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
}

/// What existed before an installer ran, to tell what it added.
struct InstallerSnapshot: Sendable {
    let executables: Set<URL>
    let windows: Set<Int>
    let pids: Set<Int32>
    let started: Date

    static func take(paths: CiderPaths) -> InstallerSnapshot {
        InstallerSnapshot(executables: AppModel.installedExecutables(in: paths),
                          windows: Set(Installers.wineWindows().map(\.id)),
                          pids: Set(ProcessScanner.allWindowsProcesses().map(\.pid)),
                          started: Date())
    }

    /// Executables the installer created (or replaced, when reinstalling), likeliest game first.
    func newExecutables(paths: CiderPaths) -> [URL] {
        let threshold = started.addingTimeInterval(-5)
        var sized: [(url: URL, size: Int)] = []
        for exe in AppModel.installedExecutables(in: paths) {
            let name = exe.lastPathComponent.lowercased()
            if GraphicsProbe.ignoredExecutables.contains(where: { name.contains($0) }) { continue }
            let values = try? exe.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            let created: Date = values?.creationDate ?? .distantPast
            guard !executables.contains(exe) || created > threshold else { continue }
            sized.append((exe, values?.fileSize ?? 0))
        }
        sized.sort { a, b in a.size != b.size ? a.size > b.size : a.url.path < b.url.path }
        return sized.map(\.url)
    }

    /// Windows programs started since the snapshot, other than Wine's own services and Steam.
    func newProcesses() -> [ProcessScanner.WinProcess] {
        ProcessScanner.allWindowsProcesses().filter { p in
            let cmd = p.lowercased
            let system = cmd.contains("\\windows\\system32\\") || cmd.contains("\\windows\\syswow64\\")
                || cmd.contains("steam.exe") || cmd.contains("steamwebhelper") || cmd.contains("steamservice")
            return !pids.contains(p.pid) && !system
        }
    }
}

/// Copies an installer into Cider's own folder before running it, when it sits somewhere
/// macOS protects.
///
/// Wine reading straight from Downloads, Desktop, Documents, iCloud Drive or an external disk
/// makes macOS ask "Cider wants to access…", and the installer hangs silently until someone
/// answers (the prompt is easy to miss, and with ad-hoc signed builds it comes back after every
/// update). Cider itself may read the file the user picked, so it copies it into its own folder
/// first. On the same disk the copy is an APFS clone: instant and without using extra space.
enum InstallerStaging {
    struct Staged: Sendable {
        let installer: URL
        /// Cider's copy, deleted when the installer is done (nil: it runs where it is).
        let folder: URL?
    }

    /// The protected folder `dir` is in (Downloads, Desktop, Documents, iCloud Drive, a disk).
    private static func protectedRoot(of dir: URL) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let p = dir.standardizedFileURL.resolvingSymlinksInPath().path
        let roots = ["Downloads", "Desktop", "Documents", "Library/Mobile Documents"].map { home + "/" + $0 }
        if let r = roots.first(where: { p == $0 || p.hasPrefix($0 + "/") }) { return r }
        let parts = p.split(separator: "/")
        if parts.count >= 2 && parts[0] == "Volumes" { return "/Volumes/" + parts[1] }
        return nil
    }

    static func stage(_ url: URL, into root: URL) throws -> Staged {
        let fm = FileManager.default
        let source = url.deletingLastPathComponent()
        guard let protected = protectedRoot(of: source) else {
            return Staged(installer: url, folder: nil)
        }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let isLoose = source.standardizedFileURL.resolvingSymlinksInPath().path == protected
            || protected.hasPrefix("/Volumes/") && source.pathComponents.count <= 3
        if !isLoose, folderIsSmall(source) {
            // In a folder of its own (an unzipped installer): copy it whole, data files included.
            // macOS may ask once here, and the banner says so.
            let dest = folder.appendingPathComponent(source.lastPathComponent, isDirectory: true)
            do {
                try fm.copyItem(at: source, to: dest)
                return Staged(installer: dest.appendingPathComponent(url.lastPathComponent), folder: folder)
            } catch {
                try? fm.removeItem(at: dest)   // Not allowed: fall back to the installer alone.
            }
        }
        // Loose in Downloads (the usual browser download): only the file the user picked, which
        // Cider may read without asking. GOG installers come with numbered "-1.bin" parts.
        let installer = folder.appendingPathComponent(url.lastPathComponent)
        try fm.copyItem(at: url, to: installer)
        let base = url.deletingPathExtension().lastPathComponent
        if base.lowercased().hasPrefix("setup_") {
            for n in 1...20 {
                let part = source.appendingPathComponent("\(base)-\(n).bin")
                guard fm.fileExists(atPath: part.path) else { break }
                try? fm.copyItem(at: part, to: folder.appendingPathComponent(part.lastPathComponent))
            }
        }
        return Staged(installer: installer, folder: folder)
    }

    /// Under 30 GB and 20 000 files: small enough to copy as a whole.
    private static func folderIsSmall(_ dir: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return false }
        var bytes = 0, count = 0
        for case let f as URL in e {
            count += 1
            bytes += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if count > 20_000 || bytes > 30_000_000_000 { return false }
        }
        return count > 0
    }
}
