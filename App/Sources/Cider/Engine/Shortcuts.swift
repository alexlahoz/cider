import Foundation

/// Windows shortcuts (.lnk) that installers and launchers create in Cider's Windows: on the
/// desktop and in the Start menu. They say which program is "the" game or launcher, which is
/// how Cider finds what an installer installed, and the games a launcher installs later.
enum Shortcuts {
    struct Shortcut: Hashable, Sendable {
        /// The .lnk file.
        let file: URL
        /// Its name, as Windows shows it ("Petit Planet").
        let name: String
        /// The program it opens, as a Mac path.
        let target: URL
    }

    /// Folders where shortcuts are created (current user and all users).
    static func folders(_ paths: CiderPaths) -> [URL] {
        let c = paths.driveC
        let user = NSUserName()
        return [
            "users/\(user)/Desktop",
            "users/Public/Desktop",
            "users/\(user)/AppData/Roaming/Microsoft/Windows/Start Menu/Programs",
            "ProgramData/Microsoft/Windows/Start Menu/Programs",
        ].map { c.appendingPathComponent($0, isDirectory: true) }
    }

    /// Every .lnk file in those folders, with its modification date.
    static func files(_ paths: CiderPaths) -> [(url: URL, modified: Date)] {
        var out: [(URL, Date)] = []
        for dir in folders(paths) {
            guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                         options: [.skipsHiddenFiles]) else { continue }
            for case let f as URL in e {
                if e.level > 4 { e.skipDescendants(); continue }
                guard f.pathExtension.lowercased() == "lnk" else { continue }
                let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                out.append((f, date))
            }
        }
        return out
    }

    /// Shortcuts that open an existing Windows program inside Cider's Windows (not Steam's,
    /// not uninstallers and other helpers).
    static func resolve(_ files: [URL], paths: CiderPaths) -> [Shortcut] {
        let steam = ProcessScanner.canonicalPath(paths.steam.path).lowercased()
        var seen = Set<String>()
        var out: [Shortcut] = []
        for file in files {
            guard let data = try? Data(contentsOf: file), let win = target(of: data),
                  let url = paths.unixPath(forWindowsPath: win) else { continue }
            let real = ProcessScanner.canonicalPath(url.path)
            let name = url.lastPathComponent.lowercased()
            guard name.hasSuffix(".exe"), FileManager.default.fileExists(atPath: real),
                  !real.lowercased().hasPrefix(steam),
                  !GraphicsProbe.ignoredExecutables.contains(where: name.contains),
                  seen.insert(real.lowercased()).inserted else { continue }
            out.append(Shortcut(file: file, name: file.deletingPathExtension().lastPathComponent,
                                target: URL(fileURLWithPath: real)))
        }
        return out
    }

    // MARK: .lnk format

    private static func u16(_ d: [UInt8], _ i: Int) -> Int { i + 1 < d.count ? Int(d[i]) | Int(d[i + 1]) << 8 : 0 }
    private static func u32(_ d: [UInt8], _ i: Int) -> Int { i + 3 < d.count ? u16(d, i) | u16(d, i + 2) << 16 : 0 }

    private static func cString(_ d: [UInt8], _ i: Int) -> String? {
        guard i > 0, i < d.count, let end = d[i...].firstIndex(of: 0) else { return nil }
        return String(bytes: d[i..<end], encoding: .windowsCP1252)
    }

    private static func wString(_ d: [UInt8], _ i: Int) -> String? {
        guard i > 0, i < d.count else { return nil }
        var units: [UInt16] = []
        var j = i
        while j + 1 < d.count {
            let u = UInt16(d[j]) | UInt16(d[j + 1]) << 8
            if u == 0 { break }
            units.append(u); j += 2
        }
        return units.isEmpty ? nil : String(decoding: units, as: UTF16.self)
    }

    /// The Windows path a shortcut points to ("C:\Program Files\Game\game.exe").
    static func target(of data: Data) -> String? {
        let d = [UInt8](data)
        guard d.count > 0x4C, u32(d, 0) == 0x4C else { return nil }
        let flags = u32(d, 0x14)
        var offset = 0x4C
        if flags & 0x1 != 0 { offset += 2 + u16(d, offset) }      // HasLinkTargetIDList
        if flags & 0x2 != 0 {                                      // HasLinkInfo
            let info = offset
            let headerSize = u32(d, info + 4)
            let infoFlags = u32(d, info + 8)
            if infoFlags & 0x1 != 0 {                              // VolumeIDAndLocalBasePath
                if headerSize >= 0x24, let w = wString(d, info + u32(d, info + 28)) { return w }
                if let a = cString(d, info + u32(d, info + 16)), !a.isEmpty { return a }
            }
        }
        // Fallback: the first "X:\...exe" in the file, in UTF-16 or ANSI.
        for candidate in [String(decoding: data, as: UTF8.self),
                          String(decoding: stride(from: 0, to: d.count - 1, by: 2).map { UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8 },
                                 as: UTF16.self)] {
            if let r = candidate.range(of: #"[A-Za-z]:\\[^\x00-\x1f"<>|*?]+?\.[eE][xX][eE]"#, options: .regularExpression) {
                return String(candidate[r])
            }
        }
        return nil
    }
}
